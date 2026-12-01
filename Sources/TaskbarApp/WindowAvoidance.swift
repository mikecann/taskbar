import ApplicationServices
import CoreGraphics
import Foundation

private let minimumClampedWindowHeight: CGFloat = 120
private let slowAccessibilityClampThreshold: TimeInterval = 0.15

struct WindowAdjustmentRequest: Equatable {
    let windowID: Int
    let pid: pid_t
    let originalFrame: CGRect
    let clampedFrame: CGRect
}

struct AccessibilityTrustState {
    private var hasPrompted = false

    mutating func isTrusted(
        isCurrentlyTrusted: () -> Bool = AXIsProcessTrusted,
        promptForTrust: () -> Bool = promptForAccessibilityTrust
    ) -> Bool {
        if isCurrentlyTrusted() {
            return true
        }

        guard !hasPrompted else {
            return false
        }

        hasPrompted = true
        return promptForTrust()
    }
}

private func promptForAccessibilityTrust() -> Bool {
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    return AXIsProcessTrustedWithOptions(options)
}

func clampedWindowFrame(_ frame: CGRect, screen: ScreenInfo, reservedBottomHeight: CGFloat) -> CGRect? {
    guard reservedBottomHeight > 0 else { return nil }

    let availableMaxY = screen.quartzFrame.maxY - reservedBottomHeight
    guard frame.maxY > availableMaxY + 1 else { return nil }

    var y = frame.minY
    var height = availableMaxY - y
    if height < minimumClampedWindowHeight {
        height = min(minimumClampedWindowHeight, screen.quartzFrame.height - reservedBottomHeight)
        y = max(screen.quartzFrame.minY, availableMaxY - height)
    }

    guard height > 0 else { return nil }
    return CGRect(x: frame.minX, y: y, width: frame.width, height: height)
}

func windowAdjustmentRequests(
    records: [WindowRecord],
    screens: [ScreenInfo],
    valuesByScreen: [UInt32: TaskbarSettingValues],
    currentPID: pid_t
) -> [WindowAdjustmentRequest] {
    let screensByID = screens.reduce(into: [UInt32: ScreenInfo]()) { result, screen in
        result[screen.id] = screen
    }
    var adjustedWindowIDs = Set<Int>()
    var requests: [WindowAdjustmentRequest] = []

    for record in records {
        guard record.pid != currentPID else { continue }
        guard record.layer == 0, record.isOnScreen else { continue }
        guard let screenID = record.screenID,
              let screen = screensByID[screenID],
              let values = valuesByScreen[screenID]
        else {
            continue
        }

        guard values.isVisible, values.avoidOverlappingWindows, !values.autoHide else { continue }
        // Fullscreen apps own the entire display. Leave their window alone and
        // let the taskbar hide instead of shrinking a game to make room.
        guard !(windowCoversScreen(record.bounds, screenBounds: screen.quartzFrame)
            && windowShouldObscureTaskbar(record))
        else { continue }
        guard let clamped = clampedWindowFrame(record.bounds, screen: screen, reservedBottomHeight: values.taskbarHeight) else { continue }
        guard !adjustedWindowIDs.contains(record.windowID) else { continue }

        requests.append(
            WindowAdjustmentRequest(
                windowID: record.windowID,
                pid: record.pid,
                originalFrame: record.bounds,
                clampedFrame: clamped
            )
        )
        adjustedWindowIDs.insert(record.windowID)
    }

    return requests
}

/// How many times each window has been asked to make room for the bar. Some apps won't
/// shrink (Wondershare Filmora sat over the bar for 29 hours and was resized every second,
/// 99,624 times, each costing it about 0.4 s on its own main thread), and some put
/// themselves straight back. Either way, after a few tries the window is left where it is
/// until it moves or the bar does.
struct WindowClampAttempts {
    // More than one, so a single AX timeout or a sample taken before the app caught up
    // doesn't count as a refusal.
    static let attemptsBeforeGivingUp = 3

    private var attempts: [Int: (request: WindowAdjustmentRequest, count: Int)] = [:]

    /// The requests still worth a try, counting each one it returns as a try. Windows that
    /// aren't over a bar this time are forgotten, so they get fresh tries if they come back.
    mutating func requestsWorthTrying(_ requests: [WindowAdjustmentRequest]) -> [WindowAdjustmentRequest] {
        var next: [Int: (request: WindowAdjustmentRequest, count: Int)] = [:]
        var worthTrying: [WindowAdjustmentRequest] = []
        for request in requests {
            var entry = (request: request, count: 0)
            if let previous = attempts[request.windowID], previous.request.asksForTheSameMove(as: request) {
                // Keep the first frame we saw, so slow drift still counts as moving.
                entry = previous
            }
            if entry.count < Self.attemptsBeforeGivingUp {
                worthTrying.append(request)
                entry.count += 1
            }
            next[request.windowID] = entry
        }
        attempts = next
        return worthTrying
    }
}

private extension WindowAdjustmentRequest {
    func asksForTheSameMove(as other: WindowAdjustmentRequest) -> Bool {
        pid == other.pid
            && windowFramesRoughlyMatch(originalFrame, other.originalFrame)
            && windowFramesRoughlyMatch(clampedFrame, other.clampedFrame)
    }
}

private func windowFramesRoughlyMatch(_ left: CGRect, _ right: CGRect) -> Bool {
    abs(left.minX - right.minX) < 4
        && abs(left.minY - right.minY) < 4
        && abs(left.width - right.width) < 4
        && abs(left.height - right.height) < 4
}

final class WindowAvoider {
    private let queue = DispatchQueue(label: "mikerosoft.taskbar.window-avoidance", qos: .userInitiated)
    private let stateLock = NSLock()
    private var hasLoggedMissingPermission = false
    private var accessibilityTrustState = AccessibilityTrustState()
    private var pendingRequests: [WindowAdjustmentRequest]?
    private var isPassRunning = false
    // Only touched on `queue`.
    private var clampAttempts = WindowClampAttempts()

    func keepWindowsAboveTaskbars(adjustments requests: [WindowAdjustmentRequest]) {
        stateLock.lock()
        pendingRequests = requests
        let shouldStartPass = !isPassRunning
        if shouldStartPass {
            isPassRunning = true
        }
        stateLock.unlock()

        guard shouldStartPass else { return }

        queue.async { [weak self] in
            self?.runPendingPasses()
        }
    }

    private func runPendingPasses() {
        while true {
            stateLock.lock()
            let requests = pendingRequests
            pendingRequests = nil
            if requests == nil {
                isPassRunning = false
            }
            stateLock.unlock()

            guard let requests else { return }
            guard !requests.isEmpty else {
                // Nothing over a bar, so every window starts over if it comes back.
                clampAttempts = WindowClampAttempts()
                continue
            }
            runAdjustmentPass(requests)
        }
    }

    private func runAdjustmentPass(_ requests: [WindowAdjustmentRequest]) {
        guard accessibilityTrustState.isTrusted() else {
            if !hasLoggedMissingPermission {
                hasLoggedMissingPermission = true
                log("window avoidance needs Accessibility permission before it can resize other apps")
            }
            return
        }

        for request in clampAttempts.requestsWorthTrying(requests) {
            let startedAt = DispatchTime.now()
            _ = clampAccessibilityWindow(pid: request.pid, matching: request.originalFrame, to: request.clampedFrame)
            TaskbarPerformanceDiagnostics.logIfSlow(
                "window-avoidance AX pid=\(request.pid) window=\(request.windowID)",
                startedAt: startedAt,
                threshold: slowAccessibilityClampThreshold
            )
        }
    }

    private func clampAccessibilityWindow(pid: pid_t, matching originalFrame: CGRect, to newFrame: CGRect) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        setTaskbarAccessibilityMessagingTimeout(app)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement]
        else {
            return false
        }

        for window in windows {
            setTaskbarAccessibilityMessagingTimeout(window)
            guard let frame = accessibilityFrame(for: window), windowFramesRoughlyMatch(frame, originalFrame) else {
                continue
            }

            setAccessibilityFrame(newFrame, for: window)
            return true
        }

        return false
    }

    private func accessibilityFrame(for window: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue,
              let sizeValue
        else {
            return nil
        }

        let positionAXValue = positionValue as! AXValue
        let sizeAXValue = sizeValue as! AXValue
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionAXValue, .cgPoint, &point)
        AXValueGetValue(sizeAXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    private func setAccessibilityFrame(_ frame: CGRect, for window: AXUIElement) {
        var point = frame.origin
        var size = frame.size
        if let position = AXValueCreate(.cgPoint, &point) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
        }
        if let axSize = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, axSize)
        }
    }
}

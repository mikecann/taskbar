import AppKit
import Foundation
import IOKit.ps

struct BatterySnapshot: Equatable {
    let percentage: Int
    let isCharging: Bool
    let isPluggedIn: Bool
    let isFullyCharged: Bool
    let isLowPowerMode: Bool
    let batteryPowerWatts: Double?
    let timeRemainingMinutes: Int?
    let name: String

    init(
        percentage: Int,
        isCharging: Bool,
        isPluggedIn: Bool,
        isFullyCharged: Bool = false,
        isLowPowerMode: Bool = false,
        batteryPowerWatts: Double? = nil,
        timeRemainingMinutes: Int?,
        name: String
    ) {
        self.percentage = min(100, max(0, percentage))
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        self.isFullyCharged = isFullyCharged
        self.isLowPowerMode = isLowPowerMode
        self.batteryPowerWatts = batteryPowerWatts
        self.timeRemainingMinutes = timeRemainingMinutes.flatMap { $0 >= 0 ? $0 : nil }
        self.name = name
    }

    init(details: BatteryDetails) {
        let remaining: Int?
        if details.isPluggedIn && details.isCharging {
            remaining = details.estimatedMinutesToFull
        } else if !details.isPluggedIn || (details.batteryPowerWatts.map { $0 < -1 } ?? !details.isFullyCharged) {
            remaining = details.estimatedMinutesToEmpty
        } else {
            remaining = nil
        }

        self.init(
            percentage: details.percentage,
            isCharging: details.isCharging,
            isPluggedIn: details.isPluggedIn,
            isFullyCharged: details.isFullyCharged,
            isLowPowerMode: details.isLowPowerMode,
            batteryPowerWatts: details.batteryPowerWatts,
            timeRemainingMinutes: remaining,
            name: "Battery"
        )
    }

    init?(powerSourceDescription description: [String: Any], isLowPowerMode: Bool = false) {
        guard batteryBool(description[kIOPSIsPresentKey]) != false,
              let currentCapacity = batteryInt(description[kIOPSCurrentCapacityKey]),
              let maximumCapacity = batteryInt(description[kIOPSMaxCapacityKey]),
              maximumCapacity > 0
        else {
            return nil
        }

        let charging = batteryBool(description[kIOPSIsChargingKey]) ?? false
        let sourceState = description[kIOPSPowerSourceStateKey] as? String
        let pluggedIn = sourceState == kIOPSACPowerValue
        let timeKey = charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
        let remaining = batteryInt(description[timeKey]).flatMap { $0 >= 0 ? $0 : nil }
        let percentage = Int((Double(currentCapacity) / Double(maximumCapacity) * 100).rounded())
        let fullyCharged = batteryBool(description[kIOPSIsChargedKey])
            ?? (pluggedIn && !charging && percentage >= 100 && (remaining ?? 0) == 0)

        self.init(
            percentage: percentage,
            isCharging: charging,
            isPluggedIn: pluggedIn,
            isFullyCharged: fullyCharged,
            isLowPowerMode: isLowPowerMode,
            batteryPowerWatts: nil,
            timeRemainingMinutes: remaining,
            name: description[kIOPSNameKey] as? String ?? "Battery"
        )
    }
}

private func batteryInt(_ value: Any?) -> Int? {
    if let value = value as? Int {
        return value
    }
    return (value as? NSNumber)?.intValue
}

private func batteryBool(_ value: Any?) -> Bool? {
    if let value = value as? Bool {
        return value
    }
    return (value as? NSNumber)?.boolValue
}

func currentMacBatterySnapshot() -> BatterySnapshot? {
    if let details = currentBatteryDetails(includePackAndCells: false) {
        return BatterySnapshot(details: details)
    }
    return currentPowerSourceBatterySnapshot()
}

private func currentPowerSourceBatterySnapshot() -> BatterySnapshot? {
    guard let infoReference = IOPSCopyPowerSourcesInfo() else { return nil }
    let info = infoReference.takeRetainedValue()
    guard let sourcesReference = IOPSCopyPowerSourcesList(info) else {
        return nil
    }
    let sources = sourcesReference.takeRetainedValue() as [CFTypeRef]
    let lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled

    for source in sources {
        guard let descriptionReference = IOPSGetPowerSourceDescription(info, source) else { continue }
        let description = descriptionReference.takeUnretainedValue() as NSDictionary
        guard description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
              let values = description as? [String: Any],
              let snapshot = BatterySnapshot(powerSourceDescription: values, isLowPowerMode: lowPowerMode)
        else {
            continue
        }
        return snapshot
    }
    return nil
}

struct BatteryMonitorState: Equatable {
    let snapshot: BatterySnapshot?
    let hasRefreshed: Bool
}

final class TaskbarBatteryMonitor {
    static let shared = TaskbarBatteryMonitor(
        refreshInterval: 5,
        backgroundQueue: DispatchQueue(label: "com.mikerosoft.taskbar.battery-monitor", qos: .utility)
    )

    private let refreshInterval: TimeInterval
    private let backgroundQueue: DispatchQueue?
    private let loader: () -> BatterySnapshot?
    private let lock = NSLock()
    private var hasRefreshed = false
    private var isRefreshing = false
    private var lastRefresh: Date?
    private var cachedSnapshot: BatterySnapshot?
    private var onChangeHandler: (() -> Void)?

    var onChange: (() -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return onChangeHandler
        }
        set {
            lock.lock()
            onChangeHandler = newValue
            lock.unlock()
        }
    }

    var currentState: BatteryMonitorState {
        lock.lock()
        defer { lock.unlock() }
        return BatteryMonitorState(snapshot: cachedSnapshot, hasRefreshed: hasRefreshed)
    }

    init(
        refreshInterval: TimeInterval = 5,
        backgroundQueue: DispatchQueue? = nil,
        loader: @escaping () -> BatterySnapshot? = currentMacBatterySnapshot
    ) {
        self.refreshInterval = refreshInterval
        self.backgroundQueue = backgroundQueue
        self.loader = loader
    }

    func snapshot(now: Date = Date()) -> BatterySnapshot? {
        snapshotState(now: now).snapshot
    }

    func snapshotState(now: Date = Date()) -> BatteryMonitorState {
        lock.lock()
        if hasRefreshed,
           let lastRefresh,
           now.timeIntervalSince(lastRefresh) < refreshInterval {
            let state = BatteryMonitorState(snapshot: cachedSnapshot, hasRefreshed: true)
            lock.unlock()
            return state
        }

        if let backgroundQueue {
            let state = BatteryMonitorState(snapshot: cachedSnapshot, hasRefreshed: hasRefreshed)
            let shouldRefresh = !isRefreshing
            if shouldRefresh {
                isRefreshing = true
            }
            lock.unlock()

            if shouldRefresh {
                backgroundQueue.async { [weak self] in
                    self?.completeBackgroundRefresh(startedAt: now)
                }
            }
            return state
        }

        defer { lock.unlock() }
        let loaded = loader()
        cachedSnapshot = loaded
        lastRefresh = now
        hasRefreshed = true
        return BatteryMonitorState(snapshot: loaded, hasRefreshed: true)
    }

    private func completeBackgroundRefresh(startedAt: Date) {
        let loaded = loader()
        lock.lock()
        let changed = !hasRefreshed || cachedSnapshot != loaded
        cachedSnapshot = loaded
        lastRefresh = startedAt
        hasRefreshed = true
        isRefreshing = false
        let callback = changed ? onChangeHandler : nil
        lock.unlock()

        if let callback {
            DispatchQueue.main.async(execute: callback)
        }
    }
}

enum BatteryVisualState: Equatable {
    case pluggedInDraining
    case charging
    case onHold
    case connectedToPower
    case full
    case lowBattery
    case lowPowerMode
    case onBattery
}

enum BatteryIconGlyph: Equatable {
    case none
    case bolt
    case plug
}

enum BatteryWidgetPalette {
    static let normal = NSColor(calibratedWhite: 0.92, alpha: 1)
    static let muted = NSColor(calibratedWhite: 0.60, alpha: 1)
    static let charging = NSColor(calibratedRed: 0.28, green: 0.84, blue: 0.39, alpha: 1)
    static let drainingOnPower = NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.25, alpha: 1)
    static let onHold = NSColor(calibratedRed: 0.40, green: 0.68, blue: 1.0, alpha: 1)
    static let lowPowerMode = NSColor(calibratedRed: 1.0, green: 0.84, blue: 0.04, alpha: 1)
    static let lowBattery = NSColor(calibratedRed: 1.0, green: 0.30, blue: 0.26, alpha: 1)
}

struct BatteryWidgetPresentation: Equatable {
    let state: BatteryVisualState
    let primaryText: String
    let subText: String?
    let glyph: BatteryIconGlyph
    let accentColor: NSColor
    let subTextColor: NSColor
}

func batteryVisualState(for snapshot: BatterySnapshot) -> BatteryVisualState {
    if snapshot.isPluggedIn {
        if snapshot.isCharging {
            return .charging
        }
        if let watts = snapshot.batteryPowerWatts {
            if watts < -1 {
                return .pluggedInDraining
            }
            if snapshot.isFullyCharged || snapshot.percentage >= 100 {
                return .full
            }
            return .onHold
        }
        if snapshot.isFullyCharged {
            return .full
        }
        if let minutes = snapshot.timeRemainingMinutes, minutes > 0 {
            return .pluggedInDraining
        }
        if snapshot.percentage >= 100 {
            return .full
        }
        return .connectedToPower
    }
    if snapshot.percentage <= 20 {
        return .lowBattery
    }
    if snapshot.isLowPowerMode {
        return .lowPowerMode
    }
    return .onBattery
}

private func roundedBatteryWatts(_ watts: Double) -> Int? {
    let rounded = Int(abs(watts).rounded())
    return rounded > 0 ? rounded : nil
}

func batteryWidgetPresentation(snapshot: BatterySnapshot) -> BatteryWidgetPresentation {
    let state = batteryVisualState(for: snapshot)
    let primaryText = batteryWidgetText(snapshot: snapshot)

    switch state {
    case .pluggedInDraining:
        let subText = snapshot.batteryPowerWatts
            .flatMap(roundedBatteryWatts)
            .map { "↓\($0)W" } ?? "DRAIN"
        return BatteryWidgetPresentation(
            state: state,
            primaryText: primaryText,
            subText: subText,
            glyph: .plug,
            accentColor: BatteryWidgetPalette.drainingOnPower,
            subTextColor: BatteryWidgetPalette.drainingOnPower
        )
    case .charging:
        let subText = snapshot.batteryPowerWatts
            .flatMap { $0 > 0.5 ? roundedBatteryWatts($0) : nil }
            .map { "↑\($0)W" } ?? "CHG"
        return BatteryWidgetPresentation(
            state: state,
            primaryText: primaryText,
            subText: subText,
            glyph: .bolt,
            accentColor: BatteryWidgetPalette.charging,
            subTextColor: BatteryWidgetPalette.charging
        )
    case .onHold:
        return BatteryWidgetPresentation(
            state: state,
            primaryText: primaryText,
            subText: "HOLD",
            glyph: .plug,
            accentColor: BatteryWidgetPalette.onHold,
            subTextColor: BatteryWidgetPalette.onHold
        )
    case .connectedToPower:
        return BatteryWidgetPresentation(
            state: state,
            primaryText: primaryText,
            subText: nil,
            glyph: .plug,
            accentColor: BatteryWidgetPalette.normal,
            subTextColor: BatteryWidgetPalette.muted
        )
    case .full:
        return BatteryWidgetPresentation(
            state: state,
            primaryText: primaryText,
            subText: "FULL",
            glyph: .plug,
            accentColor: BatteryWidgetPalette.charging,
            subTextColor: BatteryWidgetPalette.charging
        )
    case .lowBattery:
        let subText = snapshot.batteryPowerWatts
            .flatMap { $0 < -0.5 ? roundedBatteryWatts($0) : nil }
            .map { "-\($0)W" } ?? "LOW"
        return BatteryWidgetPresentation(
            state: state,
            primaryText: primaryText,
            subText: subText,
            glyph: .none,
            accentColor: BatteryWidgetPalette.lowBattery,
            subTextColor: BatteryWidgetPalette.lowBattery
        )
    case .lowPowerMode:
        return BatteryWidgetPresentation(
            state: state,
            primaryText: primaryText,
            subText: "LPM",
            glyph: .none,
            accentColor: BatteryWidgetPalette.lowPowerMode,
            subTextColor: BatteryWidgetPalette.lowPowerMode
        )
    case .onBattery:
        let subText = snapshot.batteryPowerWatts
            .flatMap { $0 < -0.5 ? roundedBatteryWatts($0) : nil }
            .map { "-\($0)W" }
        return BatteryWidgetPresentation(
            state: state,
            primaryText: primaryText,
            subText: subText,
            glyph: .none,
            accentColor: BatteryWidgetPalette.normal,
            subTextColor: BatteryWidgetPalette.muted
        )
    }
}

enum BatteryWidgetMetrics {
    static let horizontalPadding: CGFloat = 1
    static let iconTextGap: CGFloat = 4

    static func fontSize(forHeight height: CGFloat) -> CGFloat {
        min(13, max(10, height - 9))
    }

    static func primaryFontSize(forHeight height: CGFloat) -> CGFloat {
        min(11.5, max(9, floor((height - 8) * 0.5)))
    }

    static func subLabelFontSize(forHeight height: CGFloat) -> CGFloat {
        min(9, max(7.5, primaryFontSize(forHeight: height) - 2.5))
    }

    static func iconHeight(forHeight height: CGFloat) -> CGFloat {
        min(13, max(9, height - 10))
    }

    static func iconWidth(forHeight height: CGFloat) -> CGFloat {
        iconHeight(forHeight: height) * 1.92
    }

    static func width(forHeight height: CGFloat) -> CGFloat {
        let singleLineFont = NSFont.monospacedDigitSystemFont(ofSize: fontSize(forHeight: height), weight: .medium)
        let primaryFont = NSFont.monospacedDigitSystemFont(ofSize: primaryFontSize(forHeight: height), weight: .semibold)
        let subFont = NSFont.monospacedDigitSystemFont(ofSize: subLabelFontSize(forHeight: height), weight: .bold)
        let singleLineWidth = ceil(("100%" as NSString).size(withAttributes: [.font: singleLineFont]).width)
        let primaryWidth = ceil(("100%" as NSString).size(withAttributes: [.font: primaryFont]).width)
        let subWidth = max(
            ceil(("↓100W" as NSString).size(withAttributes: [.font: subFont]).width),
            ceil(("DRAIN" as NSString).size(withAttributes: [.font: subFont]).width)
        )
        let textWidth = max(singleLineWidth, primaryWidth, subWidth)
        return horizontalPadding + iconWidth(forHeight: height) + iconTextGap + textWidth + horizontalPadding
    }
}

struct BatteryIconGeometry: Equatable {
    let bodyRect: NSRect
    let terminalRect: NSRect
    let interiorRect: NSRect
    let fillRect: NSRect
}

func batteryIconGeometry(in bounds: NSRect, percentage: Int) -> BatteryIconGeometry {
    let terminalWidth = max(1.5, bounds.height * 0.14)
    let terminalGap = max(0.75, bounds.height * 0.07)
    let bodyWidth = max(0, bounds.width - terminalWidth - terminalGap)
    let bodyHeight = min(bounds.height, bodyWidth / 1.7)
    let bodyRect = NSRect(
        x: bounds.minX,
        y: bounds.midY - bodyHeight / 2,
        width: bodyWidth,
        height: bodyHeight
    )
    let terminalHeight = bodyHeight * 0.42
    let terminalRect = NSRect(
        x: bodyRect.maxX + terminalGap,
        y: bodyRect.midY - terminalHeight / 2,
        width: terminalWidth,
        height: terminalHeight
    )
    let interiorInset = max(1.75, bodyHeight * 0.18)
    let interiorRect = bodyRect.insetBy(dx: interiorInset, dy: interiorInset)
    let level = CGFloat(min(100, max(0, percentage))) / 100
    let fillRect = NSRect(
        x: interiorRect.minX,
        y: interiorRect.minY,
        width: interiorRect.width * level,
        height: interiorRect.height
    )
    return BatteryIconGeometry(
        bodyRect: bodyRect,
        terminalRect: terminalRect,
        interiorRect: interiorRect,
        fillRect: fillRect
    )
}

struct BatteryWidgetPlugin: TaskbarWidgetPlugin {
    let id: TaskbarWidgetID = .battery
    let title = "Battery"
    let symbolName = "battery.100"

    func isEnabled(in values: TaskbarSettingValues) -> Bool {
        values.batteryWidget.isEnabled
    }

    func minimumWidth(in values: TaskbarSettingValues, height: CGFloat) -> CGFloat {
        guard isEnabled(in: values) else { return 0 }
        return BatteryWidgetMetrics.width(forHeight: height)
    }

    func preferredWidth(in values: TaskbarSettingValues, height: CGFloat, availableWidth: CGFloat) -> CGFloat {
        min(minimumWidth(in: values, height: height), max(0, availableWidth))
    }

    func draw(in rect: NSRect, values: TaskbarSettingValues, date: Date = Date()) {
        guard values.batteryWidget.isEnabled else { return }
        let snapshot = TaskbarBatteryMonitor.shared.snapshot(now: date)
        drawBatteryWidget(snapshot: snapshot, in: rect)
    }
}

func drawBatteryWidget(snapshot: BatterySnapshot?, in rect: NSRect) {
    let presentation = snapshot.map(batteryWidgetPresentation)
    let primaryText = presentation?.primaryText ?? "--%"
    let accentColor = presentation?.accentColor ?? .secondaryLabelColor
    let glyph = presentation?.glyph ?? .none

    let iconHeight = min(BatteryWidgetMetrics.iconHeight(forHeight: rect.height), rect.height)
    let iconWidth = BatteryWidgetMetrics.iconWidth(forHeight: rect.height)
    let iconRect = NSRect(
        x: rect.minX + BatteryWidgetMetrics.horizontalPadding,
        y: rect.midY - iconHeight / 2,
        width: iconWidth,
        height: iconHeight
    )
    drawBatteryIcon(
        percentage: snapshot?.percentage ?? 0,
        glyph: glyph,
        color: accentColor,
        in: iconRect
    )

    let textX = iconRect.maxX + BatteryWidgetMetrics.iconTextGap
    let textWidth = max(0, rect.maxX - BatteryWidgetMetrics.horizontalPadding - textX)
    guard textWidth > 0 else { return }

    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .right
    paragraph.lineBreakMode = .byClipping

    if let subText = presentation?.subText, let subColor = presentation?.subTextColor {
        let primaryFont = NSFont.monospacedDigitSystemFont(
            ofSize: BatteryWidgetMetrics.primaryFontSize(forHeight: rect.height),
            weight: .semibold
        )
        let subFont = NSFont.monospacedDigitSystemFont(
            ofSize: BatteryWidgetMetrics.subLabelFontSize(forHeight: rect.height),
            weight: .bold
        )
        let primaryHeight = ceil(primaryFont.ascender - primaryFont.descender)
        let subHeight = ceil(subFont.ascender - subFont.descender)
        let lineGap: CGFloat = rect.height < 22 ? -1.5 : -1
        let totalHeight = primaryHeight + subHeight + lineGap
        let descenderBias = floor(-subFont.descender / 2)
        let bottomY = rect.midY - totalHeight / 2 - descenderBias

        let subRect = NSRect(x: textX, y: bottomY, width: textWidth, height: subHeight)
        let primaryRect = NSRect(x: textX, y: bottomY + subHeight + lineGap, width: textWidth, height: primaryHeight)

        (primaryText as NSString).draw(in: primaryRect, withAttributes: [
            .font: primaryFont,
            .foregroundColor: accentColor,
            .paragraphStyle: paragraph
        ])
        (subText as NSString).draw(in: subRect, withAttributes: [
            .font: subFont,
            .foregroundColor: subColor,
            .paragraphStyle: paragraph
        ])
    } else {
        let font = NSFont.monospacedDigitSystemFont(
            ofSize: BatteryWidgetMetrics.fontSize(forHeight: rect.height),
            weight: .medium
        )
        let textHeight = ceil(font.ascender - font.descender)
        let textRect = NSRect(
            x: textX,
            y: rect.midY - textHeight / 2 - 1,
            width: textWidth,
            height: textHeight + 2
        )
        (primaryText as NSString).draw(in: textRect, withAttributes: [
            .font: font,
            .foregroundColor: accentColor,
            .paragraphStyle: paragraph
        ])
    }
}

func batteryWidgetText(snapshot: BatterySnapshot) -> String {
    "\(snapshot.percentage)%"
}

func drawBatteryIcon(percentage: Int, glyph: BatteryIconGlyph, color: NSColor, in rect: NSRect) {
    let geometry = batteryIconGeometry(in: rect, percentage: percentage)
    let lineWidth: CGFloat = 1.25

    let bodyPath = NSBezierPath(
        roundedRect: geometry.bodyRect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2),
        xRadius: geometry.bodyRect.height * 0.22,
        yRadius: geometry.bodyRect.height * 0.22
    )
    bodyPath.lineWidth = lineWidth
    color.setStroke()
    bodyPath.stroke()

    let terminalPath = NSBezierPath(
        roundedRect: geometry.terminalRect,
        xRadius: geometry.terminalRect.width * 0.35,
        yRadius: geometry.terminalRect.width * 0.35
    )
    color.setFill()
    terminalPath.fill()

    if geometry.fillRect.width > 0 {
        let radius = min(geometry.interiorRect.height * 0.24, geometry.fillRect.width / 2)
        let fillPath = NSBezierPath(roundedRect: geometry.fillRect, xRadius: radius, yRadius: radius)
        color.setFill()
        fillPath.fill()
    }

    let flipped = NSGraphicsContext.current?.isFlipped ?? false
    switch glyph {
    case .none:
        break
    case .bolt:
        drawBatteryChargingBolt(in: geometry.bodyRect, flipped: flipped)
    case .plug:
        drawBatteryPowerPlug(in: geometry.bodyRect, flipped: flipped)
    }
}

private func batteryGlyphPoint(_ nx: CGFloat, _ ny: CGFloat, in rect: NSRect, flipped: Bool) -> NSPoint {
    NSPoint(
        x: rect.minX + nx * rect.width,
        y: flipped ? rect.minY + ny * rect.height : rect.maxY - ny * rect.height
    )
}

private func drawBatteryChargingBolt(in bodyRect: NSRect, flipped: Bool) {
    let path = NSBezierPath()
    path.move(to: batteryGlyphPoint(0.563, 0.083, in: bodyRect, flipped: flipped))
    path.line(to: batteryGlyphPoint(0.368, 0.561, in: bodyRect, flipped: flipped))
    path.line(to: batteryGlyphPoint(0.495, 0.561, in: bodyRect, flipped: flipped))
    path.line(to: batteryGlyphPoint(0.437, 0.917, in: bodyRect, flipped: flipped))
    path.line(to: batteryGlyphPoint(0.637, 0.439, in: bodyRect, flipped: flipped))
    path.line(to: batteryGlyphPoint(0.510, 0.439, in: bodyRect, flipped: flipped))
    path.close()
    path.lineJoinStyle = .round
    path.lineWidth = max(1.2, bodyRect.height * 0.14)

    let halo = NSColor(calibratedWhite: 0.06, alpha: 0.96)
    halo.setStroke()
    halo.setFill()
    path.stroke()
    path.fill()

    NSColor.white.setFill()
    path.fill()
}

private func drawBatteryPowerPlug(in bodyRect: NSRect, flipped: Bool) {
    func point(_ nx: CGFloat, _ ny: CGFloat) -> NSPoint {
        batteryGlyphPoint(nx, ny, in: bodyRect, flipped: flipped)
    }

    let cord = NSBezierPath()
    cord.move(to: point(0.235, 0.50))
    cord.line(to: point(0.370, 0.50))
    cord.lineCapStyle = .round

    let body = NSBezierPath()
    body.move(to: point(0.370, 0.30))
    body.line(to: point(0.515, 0.30))
    body.curve(
        to: point(0.612, 0.50),
        controlPoint1: point(0.578, 0.30),
        controlPoint2: point(0.612, 0.38)
    )
    body.curve(
        to: point(0.515, 0.70),
        controlPoint1: point(0.612, 0.62),
        controlPoint2: point(0.578, 0.70)
    )
    body.line(to: point(0.370, 0.70))
    body.close()
    body.lineJoinStyle = .round

    let prongs = NSBezierPath()
    prongs.move(to: point(0.610, 0.38))
    prongs.line(to: point(0.745, 0.38))
    prongs.move(to: point(0.610, 0.62))
    prongs.line(to: point(0.745, 0.62))
    prongs.lineCapStyle = .round

    let halo = NSColor(calibratedWhite: 0.06, alpha: 0.96)
    halo.setStroke()
    halo.setFill()
    cord.lineWidth = max(2.0, bodyRect.height * 0.21)
    cord.stroke()
    body.lineWidth = max(1.6, bodyRect.height * 0.16)
    body.stroke()
    body.fill()
    prongs.lineWidth = max(1.9, bodyRect.height * 0.19)
    prongs.stroke()

    NSColor.white.setStroke()
    NSColor.white.setFill()
    cord.lineWidth = max(1.15, bodyRect.height * 0.11)
    cord.stroke()
    body.fill()
    prongs.lineWidth = max(1.05, bodyRect.height * 0.10)
    prongs.stroke()
}

func batteryWidgetColor(snapshot: BatterySnapshot?) -> NSColor {
    guard let snapshot else { return .secondaryLabelColor }
    return batteryWidgetPresentation(snapshot: snapshot).accentColor
}

func batteryWidgetStatusText(snapshot: BatterySnapshot?, isLoading: Bool = false) -> String {
    guard let snapshot else {
        return isLoading ? "Reading battery..." : "No internal battery detected"
    }

    let state = batteryVisualState(for: snapshot)
    let stateLabel: String
    switch state {
    case .pluggedInDraining:
        stateLabel = "plugged in, still draining"
    case .charging:
        stateLabel = "charging"
    case .onHold:
        stateLabel = "plugged in, not charging"
    case .connectedToPower:
        stateLabel = "connected to power"
    case .full:
        stateLabel = "fully charged"
    case .lowBattery:
        stateLabel = snapshot.isLowPowerMode ? "low battery (Low Power Mode)" : "low battery"
    case .lowPowerMode:
        stateLabel = "on battery (Low Power Mode)"
    case .onBattery:
        stateLabel = "on battery"
    }

    guard state != .full,
          state != .onHold,
          let minutes = snapshot.timeRemainingMinutes,
          minutes > 0
    else {
        return "\(snapshot.percentage)% - \(stateLabel)"
    }
    let duration = formattedBatteryDuration(minutes: minutes)
    let suffix = state == .charging ? "until full" : "remaining"
    return "\(snapshot.percentage)% - \(stateLabel), \(duration) \(suffix)"
}

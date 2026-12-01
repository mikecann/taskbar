import AppKit
import Foundation

struct ControlCenterLightEndpoint: Equatable {
    let id: String
    let host: String
    let port: Int

    var lightsURL: URL {
        // Bonjour commonly returns a fully-qualified host with a trailing dot.
        // URL accepts that form and it avoids making our own DNS assumptions.
        URL(string: "http://\(host):\(port)/elgato/lights")!
    }
}

struct ControlCenterLightsSnapshot: Equatable {
    var discoveredCount = 0
    var reachableCount = 0
    var onCount = 0
    var isBusy = false

    var allReachableLightsAreOn: Bool {
        reachableCount > 0 && onCount == reachableCount
    }
}

private struct ControlCenterLightsResponse: Decodable {
    struct Light: Decodable {
        let on: Int
    }

    let lights: [Light]
}

private struct ControlCenterLightsPowerRequest: Encodable {
    struct Light: Encodable {
        let on: Int
    }

    let numberOfLights = 1
    let lights: [Light]
}

func controlCenterLightPowerState(from data: Data) throws -> Bool {
    let response = try JSONDecoder().decode(ControlCenterLightsResponse.self, from: data)
    guard let light = response.lights.first else {
        throw CocoaError(.coderReadCorrupt)
    }
    return light.on != 0
}

func controlCenterLightPowerRequestData(isOn: Bool) throws -> Data {
    try JSONEncoder().encode(
        ControlCenterLightsPowerRequest(lights: [.init(on: isOn ? 1 : 0)])
    )
}

func controlCenterLightsToggleTarget(for states: [Bool]) -> Bool? {
    guard !states.isEmpty else { return nil }
    return !states.allSatisfy { $0 }
}

/// Reads whether one light is on (nil when it doesn't answer).
typealias ControlCenterLightFetch = (ControlCenterLightEndpoint, @escaping (Bool?) -> Void) -> Void
/// Turns one light on or off (true when it took).
typealias ControlCenterLightSend = (ControlCenterLightEndpoint, Bool, @escaping (Bool) -> Void) -> Void

final class ControlCenterLightsController: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    static let shared = ControlCenterLightsController()

    private let browser = NetServiceBrowser()
    private let fetchLight: ControlCenterLightFetch
    private let sendLight: ControlCenterLightSend
    private let stateQueue = DispatchQueue(label: "com.mikerosoft.taskbar.control-center-lights")
    private var services: [String: NetService] = [:]
    private var endpoints: [String: ControlCenterLightEndpoint] = [:]
    private var powerStates: [String: Bool] = [:]
    private var isBusy = false
    // Goes up when a change starts and when it finishes, and when a light goes away. A read
    // that started before any of those knows less, so its answer is dropped.
    private var powerGeneration = 0
    private var isRefreshing = false
    private var hasStarted = false

    override convenience init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 3
        let session = URLSession(configuration: configuration)
        self.init(
            fetchLight: { endpoint, completion in
                fetchControlCenterLightPowerState(session: session, endpoint: endpoint, completion: completion)
            },
            sendLight: { endpoint, isOn, completion in
                sendControlCenterLightPowerState(session: session, endpoint: endpoint, isOn: isOn, completion: completion)
            }
        )
    }

    init(fetchLight: @escaping ControlCenterLightFetch, sendLight: @escaping ControlCenterLightSend) {
        self.fetchLight = fetchLight
        self.sendLight = sendLight
        super.init()
        browser.delegate = self
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        browser.searchForServices(ofType: "_elg._tcp.", inDomain: "local.")
        log("Control Center Lights discovery started")
    }

    func stop() {
        guard hasStarted else { return }
        browser.stop()
        hasStarted = false
    }

    func snapshot() -> ControlCenterLightsSnapshot {
        stateQueue.sync {
            ControlCenterLightsSnapshot(
                discoveredCount: endpoints.count,
                reachableCount: powerStates.count,
                onCount: powerStates.values.filter { $0 }.count,
                isBusy: isBusy
            )
        }
    }

    /// Re-reads every light. `completion` runs on a background queue once the result is in,
    /// never on the caller's thread or the controller's own queue, so it can read snapshot().
    func refresh(completion: @escaping () -> Void = {}) {
        let finish = { DispatchQueue.global(qos: .utility).async(execute: completion) }
        let read = stateQueue.sync { () -> (endpoints: [ControlCenterLightEndpoint], generation: Int)? in
            // One at a time, so an older read can't land after a newer one. None during a
            // change either: its answer would be thrown away, and it would hold up the next.
            guard !isRefreshing, !isBusy else { return nil }
            isRefreshing = true
            return (Array(endpoints.values), powerGeneration)
        }
        guard let read else {
            finish()
            return
        }
        fetchPowerStates(from: read.endpoints) { [weak self] states in
            guard let self else {
                finish()
                return
            }
            self.stateQueue.async {
                self.isRefreshing = false
                // A slow read used to land after Mike flipped the switch and flip it back.
                if self.readIsCurrent(read.generation) {
                    self.powerStates = states
                }
                finish()
            }
        }
    }

    /// Whether a read that started at `generation` still knows best. Call on `stateQueue`.
    private func readIsCurrent(_ generation: Int) -> Bool {
        !isBusy && powerGeneration == generation
    }

    func toggleAll(completion: @escaping (Bool?) -> Void = { _ in }) {
        applyPower(
            choosingTarget: { controlCenterLightsToggleTarget(for: Array($0.values)) },
            onTarget: completion
        )
    }

    /// Turns every reachable light on or off, whatever they are now. The hover
    /// panel uses this so its switch means "on", not "flip".
    func setAll(_ isOn: Bool, completion: @escaping (Bool) -> Void = { _ in }) {
        applyPower(
            choosingTarget: { $0.isEmpty ? nil : isOn },
            onTarget: { if $0 == nil { completion(false) } },
            onFinish: { completion(true) }
        )
    }

    private func applyPower(
        choosingTarget: @escaping ([String: Bool]) -> Bool?,
        onTarget: @escaping (Bool?) -> Void,
        onFinish: @escaping () -> Void = {}
    ) {
        let currentEndpoints = stateQueue.sync { () -> [ControlCenterLightEndpoint]? in
            // nil means another change is running; leave its busy flag alone.
            guard !isBusy else { return nil }
            guard !endpoints.isEmpty else { return [] }
            isBusy = true
            powerGeneration += 1
            return Array(endpoints.values)
        }
        guard let currentEndpoints else {
            log("Control Center Lights change skipped: another change is still running")
            onTarget(nil)
            return
        }
        guard !currentEndpoints.isEmpty else {
            log("Control Center Lights change skipped: no devices discovered")
            onTarget(nil)
            return
        }

        fetchPowerStates(from: currentEndpoints) { [weak self] states in
            guard let self else { return }
            guard let target = choosingTarget(states) else {
                self.stateQueue.async { self.isBusy = false }
                log("Control Center Lights change failed: no devices reachable")
                onTarget(nil)
                return
            }

            // The caller can apply the same intent to related studio hardware
            // while the independent light requests are in flight.
            onTarget(target)

            let reachableEndpoints = currentEndpoints.filter { states[$0.id] != nil }
            self.setPower(target, on: reachableEndpoints) { updatedIDs in
                self.stateQueue.async {
                    self.powerStates = states
                    for id in updatedIDs {
                        self.powerStates[id] = target
                    }
                    self.powerGeneration += 1
                    self.isBusy = false
                    onFinish()
                }
                log("Control Center Lights set \(updatedIDs.count)/\(reachableEndpoints.count) device(s) \(target ? "on" : "off")")
            }
        }
    }

    func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didFind service: NetService,
        moreComing: Bool
    ) {
        services[service.name] = service
        service.delegate = self
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didRemove service: NetService,
        moreComing: Bool
    ) {
        services.removeValue(forKey: service.name)
        stateQueue.async { [weak self] in
            self?.endpoints.removeValue(forKey: service.name)
            self?.powerStates.removeValue(forKey: service.name)
            // A read that's still out would put it back.
            self?.powerGeneration += 1
        }
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let host = sender.hostName, sender.port > 0 else { return }
        useEndpoint(ControlCenterLightEndpoint(id: sender.name, host: host, port: sender.port))
        log("Control Center Lights discovered \(sender.name) at \(host):\(sender.port)")
    }

    /// Adds a light found on the network and reads whether it's on.
    func useEndpoint(_ endpoint: ControlCenterLightEndpoint) {
        let generation = stateQueue.sync { () -> Int in
            endpoints[endpoint.id] = endpoint
            return powerGeneration
        }
        fetchLight(endpoint) { [weak self] state in
            guard let state else { return }
            self?.stateQueue.async {
                guard let self, self.readIsCurrent(generation) else { return }
                self.powerStates[endpoint.id] = state
            }
        }
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        log("Control Center Lights could not resolve \(sender.name): \(errorDict)")
    }

    private func fetchPowerStates(
        from endpoints: [ControlCenterLightEndpoint],
        completion: @escaping ([String: Bool]) -> Void
    ) {
        let group = DispatchGroup()
        let resultQueue = DispatchQueue(label: "com.mikerosoft.taskbar.control-center-lights.fetch")
        var states: [String: Bool] = [:]

        for endpoint in endpoints {
            group.enter()
            fetchLight(endpoint) { state in
                if let state {
                    resultQueue.sync { states[endpoint.id] = state }
                }
                group.leave()
            }
        }
        group.notify(queue: .global(qos: .userInitiated)) {
            completion(resultQueue.sync { states })
        }
    }

    private func setPower(
        _ isOn: Bool,
        on endpoints: [ControlCenterLightEndpoint],
        completion: @escaping (Set<String>) -> Void
    ) {
        let group = DispatchGroup()
        let resultQueue = DispatchQueue(label: "com.mikerosoft.taskbar.control-center-lights.put")
        var updatedIDs = Set<String>()
        for endpoint in endpoints {
            group.enter()
            sendLight(endpoint, isOn) { succeeded in
                if succeeded {
                    _ = resultQueue.sync { updatedIDs.insert(endpoint.id) }
                }
                group.leave()
            }
        }
        group.notify(queue: .global(qos: .userInitiated)) {
            completion(resultQueue.sync { updatedIDs })
        }
    }
}

private func fetchControlCenterLightPowerState(
    session: URLSession,
    endpoint: ControlCenterLightEndpoint,
    completion: @escaping (Bool?) -> Void
) {
    var request = URLRequest(url: endpoint.lightsURL)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    session.dataTask(with: request) { data, response, error in
        guard error == nil,
              let response = response as? HTTPURLResponse,
              response.statusCode == 200,
              let data,
              let state = try? controlCenterLightPowerState(from: data)
        else {
            completion(nil)
            return
        }
        completion(state)
    }.resume()
}

private func sendControlCenterLightPowerState(
    session: URLSession,
    endpoint: ControlCenterLightEndpoint,
    isOn: Bool,
    completion: @escaping (Bool) -> Void
) {
    guard let body = try? controlCenterLightPowerRequestData(isOn: isOn) else {
        completion(false)
        return
    }

    var request = URLRequest(url: endpoint.lightsURL)
    request.httpMethod = "PUT"
    request.httpBody = body
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    session.dataTask(with: request) { _, response, error in
        completion(
            error == nil
                && (response as? HTTPURLResponse)?.statusCode == 200
        )
    }.resume()
}

struct ControlCenterLightsWidgetPlugin: TaskbarWidgetPlugin {
    let id: TaskbarWidgetID = .controlCenterLights
    let title = "Control Center Lights"
    let symbolName = "lightbulb"

    func isEnabled(in values: TaskbarSettingValues) -> Bool {
        values.controlCenterLightsWidget.isEnabled
    }

    func minimumWidth(in values: TaskbarSettingValues, height: CGFloat) -> CGFloat {
        values.controlCenterLightsWidget.isEnabled ? min(36, max(28, height)) : 0
    }

    func preferredWidth(in values: TaskbarSettingValues, height: CGFloat, availableWidth: CGFloat) -> CGFloat {
        min(minimumWidth(in: values, height: height), availableWidth)
    }

    func draw(in rect: NSRect, values: TaskbarSettingValues, date: Date) {
        guard values.controlCenterLightsWidget.isEnabled else { return }
        let snapshot = ControlCenterLightsController.shared.snapshot()
        let isOn = snapshot.allReachableLightsAreOn
        let foreground = isOn
            ? NSColor(calibratedRed: 1.0, green: 0.70, blue: 0.32, alpha: 1)
            : NSColor(calibratedWhite: snapshot.reachableCount > 0 ? 0.86 : 0.48, alpha: 1)
        let fill = isOn
            ? NSColor(calibratedRed: 0.45, green: 0.28, blue: 0.08, alpha: 0.55)
            : NSColor(calibratedWhite: 1, alpha: 0.07)

        let buttonRect = rect.insetBy(dx: 3, dy: 5)
        fill.setFill()
        NSBezierPath(roundedRect: buttonRect, xRadius: 7, yRadius: 7).fill()

        let pointSize = min(17, max(12, buttonRect.height - 8))
        let baseConfiguration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        let colorConfiguration = NSImage.SymbolConfiguration(hierarchicalColor: foreground)
        let configuration = baseConfiguration.applying(colorConfiguration)
        guard let image = NSImage(systemSymbolName: "power", accessibilityDescription: "Toggle Control Center lights")?
            .withSymbolConfiguration(configuration)
        else { return }

        let imageRect = NSRect(
            x: rect.midX - image.size.width / 2,
            y: rect.midY - image.size.height / 2,
            width: image.size.width,
            height: image.size.height
        )
        image.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: snapshot.isBusy ? 0.45 : 1)
    }
}

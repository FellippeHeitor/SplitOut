import AppKit
import CoreAudio
import SwiftUI

struct BayApp: Identifiable, Equatable {
    let id: String               // AudioApp.key
    let name: String
    let path: String?
    let playing: Bool
    var route: Route?
    var status: String?          // why the route isn't active
    var dormant = false          // has a saved route, but to what is now the default output
}

struct BayDevice: Identifiable, Equatable {
    let id: String               // device UID
    let device: OutputDevice?    // nil when a saved route's device isn't connected
    let name: String
    let symbol: String
    let isVirtual: Bool
    var isDefault: Bool
    var volume: Float
    let canSetVolume: Bool
}

/// Live levels, apart from the model so that meters don't redraw the whole panel.
final class BayMeters: ObservableObject {
    @Published private(set) var apps: [String: Float] = [:]
    @Published private(set) var devices: [String: Float] = [:]
    /// Measured levels of each routed app, oldest first, unsmoothed. An app that isn't
    /// measured has no entry, which is different from one that is silent.
    @Published private(set) var history: [String: [Float]] = [:]
    static let historyLength = 6
    private var held: [String: Float]?

    func reset() {
        apps = [:]
        devices = [:]
        history = [:]
        held = nil
    }

    /// Two readings make one bar, or the bars would scroll too fast to follow.
    private func record(_ levels: [String: Float]) {
        guard let first = held else { held = levels; return }
        held = nil
        var new: [String: [Float]] = [:]
        for (key, level) in levels {
            let past = history[key] ?? Array(repeating: 0, count: Self.historyLength)
            new[key] = Array(past.dropFirst()) + [min(max(level, first[key] ?? 0), 1)]
        }
        if new != history { history = new }
    }

    func show(apps newApps: [String: Float], devices newDevices: [String: Float]) {
        record(newApps)
        let a = Self.settle(apps, newApps), d = Self.settle(devices, newDevices)
        if a != apps { apps = a }
        if d != devices { devices = d }
    }

    /// Jump up at once, fall back gradually.
    private static func settle(_ old: [String: Float], _ new: [String: Float]) -> [String: Float] {
        new.reduce(into: [:]) { result, entry in
            let value = max(min(entry.value, 1), (old[entry.key] ?? 0) * 0.82)
            result[entry.key] = value < 0.002 ? 0 : value
        }
    }
}

/// What the patch bay shows. Reads the system on a background queue, and only while open.
final class BayModel: ObservableObject {
    @Published private(set) var apps: [BayApp] = []          // playing or routed
    @Published private(set) var idleApps: [BayApp] = []
    @Published private(set) var devices: [BayDevice] = []
    @Published private(set) var permissionDenied = false
    @Published var showIdle = false
    @Published var showVirtual = UserDefaults.standard.bool(forKey: "showVirtualOutputs") {
        didSet {
            UserDefaults.standard.set(showVirtual, forKey: "showVirtualOutputs")
            reload()
        }
    }
    /// Set during a drag, so rows don't move under the pointer.
    var isDragging = false
    let meters = BayMeters()

    private let router: Router
    private let queue = DispatchQueue(label: "SplitOut.patchBay", qos: .userInitiated)
    private var timers: [Timer] = []
    private var reading = false
    private var readingLevels = false
    private var quietUntil = Date.distantPast     // what the user just set wins over older readings
    private var volumeBeforeMute: [String: Float] = [:]
    private var colorSlots = UserDefaults.standard.dictionary(forKey: "deviceColors") as? [String: Int] ?? [:]

    init(router: Router) { self.router = router }

    // MARK: Reading

    func start() {
        stop()
        isDragging = false
        quietUntil = .distantPast
        reload()
        timers = [
            Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in self?.reload() },
            Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.readLevels() },
        ]
        timers.forEach { RunLoop.main.add($0, forMode: .common) }
    }

    func stop() {
        timers.forEach { $0.invalidate() }
        timers = []
        meters.reset()
    }

    private func readLevels() {
        guard !readingLevels else { return }
        readingLevels = true
        router.takeLevels { [weak self] apps, devices in
            self?.readingLevels = false
            self?.meters.show(apps: apps, devices: devices)
        }
    }

    private struct Snapshot {
        var apps: [BayApp] = []
        var idle: [BayApp] = []
        var devices: [BayDevice] = []
        var denied = false
    }

    private func reload() {
        guard !reading else { return }
        reading = true
        let started = Date()
        let showVirtual = showVirtual
        queue.async {
            let snapshot = self.read(showVirtual: showVirtual)
            DispatchQueue.main.async {
                self.reading = false
                guard !self.isDragging, started >= self.quietUntil else { return }
                self.apply(snapshot)
            }
        }
    }

    private func apply(_ new: Snapshot) {
        if apps != new.apps { apps = new.apps }
        if idleApps != new.idle { idleApps = new.idle }
        if devices != new.devices { devices = new.devices }
        if permissionDenied != new.denied { permissionDenied = new.denied }
    }

    private func read(showVirtual: Bool) -> Snapshot {
        var result = Snapshot()
        let permission = CapturePermission.state
        result.denied = permission == .denied
        let permitted = [.granted, .unknown].contains(permission)
        let saved = router.routes, status = router.status
        let defaultID = OutputDevice.defaultID, defaultUID = OutputDevice.defaultUID
        let routes = saved.filter { $0.value.deviceUID != defaultUID }
        let inUse = Set(routes.values.map(\.deviceUID))

        let all = OutputDevice.all()
        result.devices = all.compactMap { device in
            let isVirtual = device.isVirtual
            guard showVirtual || !isVirtual || device.id == defaultID || inUse.contains(device.uid) else { return nil }
            return BayDevice(id: device.uid, device: device, name: device.name, symbol: device.symbolName,
                             isVirtual: isVirtual, isDefault: device.id == defaultID,
                             volume: router.volume(of: device),
                             canSetVolume: permitted || device.hasHardwareVolume)
        }
        // Saved routes to unplugged devices still need somewhere to point.
        let missing = Dictionary(routes.values.map { ($0.deviceUID, $0.deviceName) }, uniquingKeysWith: { a, _ in a })
            .filter { entry in !all.contains { $0.uid == entry.key } }
        for (uid, name) in missing.sorted(by: { $0.value < $1.value }) {
            result.devices.append(BayDevice(id: uid, device: nil, name: name, symbol: "bolt.horizontal.circle",
                                            isVirtual: false, isDefault: false, volume: 0, canSetVolume: false))
        }

        let running = AudioApp.all()
        var active: [BayApp] = []
        for app in running where app.isPlaying || app.isRegular || routes[app.key] != nil {
            let row = BayApp(id: app.key, name: app.name, path: app.path, playing: app.isPlaying,
                             route: routes[app.key], status: routes[app.key] == nil ? nil : status[app.key],
                             dormant: saved[app.key] != nil && routes[app.key] == nil)
            if app.isPlaying || row.route != nil { active.append(row) } else { result.idle.append(row) }
        }
        for (key, route) in routes where !running.contains(where: { $0.key == key }) {
            let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: key)?.path
            active.append(BayApp(id: key, name: route.appName, path: path, playing: false,
                                 route: route, status: status[key] ?? "not playing"))
        }
        result.apps = active.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return result
    }

    // MARK: Changing

    private func hold() { quietUntil = Date().addingTimeInterval(0.4) }

    func setRoute(of id: String, to device: BayDevice?) {
        guard let app = (apps + idleApps).first(where: { $0.id == id }) else { return }
        let route = device.flatMap { device in
            device.isDefault ? nil : Route(appName: app.name, deviceUID: device.id, deviceName: device.name)
        }
        guard app.route?.deviceUID != route?.deviceUID || app.dormant else { return }
        hold()
        router.setRoute(route, for: id)
        for list in [\BayModel.apps, \BayModel.idleApps] {
            guard let i = self[keyPath: list].firstIndex(where: { $0.id == id }) else { continue }
            self[keyPath: list][i].route = route
            self[keyPath: list][i].status = nil
            self[keyPath: list][i].dormant = false
        }
        if route != nil, CapturePermission.state == .notAsked {
            CapturePermission.request { [weak self] _ in self?.router.refresh() }
        }
    }

    func makeDefault(_ target: BayDevice) {
        guard let device = target.device, !target.isDefault else { return }
        hold()
        device.makeDefault()
        for i in devices.indices { devices[i].isDefault = devices[i].id == target.id }
    }

    func setVolume(_ volume: Float, of id: String) {
        guard let i = devices.firstIndex(where: { $0.id == id }), let device = devices[i].device,
              devices[i].canSetVolume else { return }
        hold()
        let volume = min(max(volume, 0), 1)
        devices[i].volume = volume
        router.setVolume(volume, of: device)
    }

    func toggleMute(_ device: BayDevice) {
        if device.volume > 0 {
            volumeBeforeMute[device.id] = device.volume
            setVolume(0, of: device.id)
        } else {
            setVolume(volumeBeforeMute[device.id] ?? 0.5, of: device.id)
        }
    }

    // MARK: Looks

    private static let palette: [Color] = [.teal, .purple, .orange, .pink, .blue, .green, .yellow, .red]

    /// Each device keeps its color for good, so it can be recognized by it.
    func color(of id: String) -> Color {
        if let slot = colorSlots[id] { return Self.palette[slot % Self.palette.count] }
        let slot = (0...colorSlots.count).first { !colorSlots.values.contains($0) } ?? 0
        colorSlots[id] = slot
        UserDefaults.standard.set(colorSlots, forKey: "deviceColors")
        return Self.palette[slot % Self.palette.count]
    }
}

// Moves an app's audio to another device: tap the app (which mutes its normal output),
// then play the tapped audio through a private aggregate device built on the target.
// Software volume, for devices that have none, works the same way: tap everything headed
// for the device and play it back on that same device, turned down.
import AppKit
import CoreAudio

// MARK: - One live route

final class RouteSession {
    let deviceUID: String
    private(set) var processes: [AudioObjectID]
    let sampleRate: Double
    private let deviceID: AudioObjectID
    private let tapDescription: CATapDescription
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    /// Shared with the audio thread.
    private struct Shared {
        var targetGain: Float
        var gain: Float          // audio thread only; glides to targetGain
        var frames: Int          // frames handled since I/O began flowing
        var silentFrames: Int    // frames since the tap last delivered a sound
        var peak: Float          // output level, for debugging
    }
    private let shared = UnsafeMutablePointer<Shared>.allocate(capacity: 1)

    /// Plays `app` on `device`.
    static func route(_ app: AudioApp, to device: OutputDevice, gain: Float) throws -> RouteSession {
        try RouteSession(name: app.name, tap: CATapDescription(stereoMixdownOfProcesses: app.processes),
                         processes: app.processes, device: device, gain: gain)
    }

    /// Turns down everything sent to `device`, except what `excluded` play.
    static func volume(of device: OutputDevice, excluding excluded: [AudioObjectID], gain: Float) throws -> RouteSession {
        try RouteSession(name: "\(device.name) volume",
                         tap: CATapDescription(excludingProcesses: excluded, deviceUID: device.uid, stream: 0),
                         processes: excluded, device: device, gain: gain)
    }

    private init(name: String, tap: CATapDescription, processes: [AudioObjectID],
                 device: OutputDevice, gain: Float) throws {
        self.deviceUID = device.uid
        self.deviceID = device.id
        self.processes = processes
        self.sampleRate = HAL.double(device.id, kAudioDevicePropertyNominalSampleRate) ?? 0
        shared.initialize(to: Shared(targetGain: gain, gain: gain, frames: 0, silentFrames: 0, peak: 0))

        tapDescription = tap
        tapDescription.name = "SplitOut – \(name)"
        tapDescription.isPrivate = true
        // Muted only while we are reading, so a stall or crash here gives the app its sound back.
        tapDescription.muteBehavior = .mutedWhenTapped

        do { try start(name: name, device: device) } catch { stop(); throw error }
    }

    private func start(name: String, device: OutputDevice) throws {
        try check(AudioHardwareCreateProcessTap(tapDescription, &tapID), "Create tap")

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SplitOut – \(name)",
            kAudioAggregateDeviceUIDKey: "SplitOut-" + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceMainSubDeviceKey: device.uid,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: device.uid]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapDescription.uuid.uuidString,
                // The app's clock and the target's clock differ; resample between them.
                kAudioSubTapDriftCompensationKey: true,
            ]],
            kAudioAggregateDeviceTapAutoStartKey: true,
        ]
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "Create device")

        // The aggregate needs a moment before its streams exist.
        for _ in 0..<40 where HAL.ids(aggregateID, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).isEmpty {
            usleep(25_000)
        }

        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil, Self.makeIOBlock(shared)), "Create I/O")
        disableMicrophoneStreams()
        try check(AudioDeviceStart(aggregateID, procID), "Start I/O")
    }

    /// If the target also has a microphone, its streams come before the tap's. Turn them off
    /// so we never open the mic (which would also drop Bluetooth headsets to call quality).
    private func disableMicrophoneStreams() {
        let count = HAL.ids(aggregateID, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).count
        guard count > 1, let procID else { return }
        let flagsOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!
        let size = flagsOffset + count * MemoryLayout<UInt32>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: max(size, MemoryLayout<AudioHardwareIOProcStreamUsage>.size),
                                                   alignment: 8)
        defer { raw.deallocate() }
        let usage = raw.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
        usage.pointee.mIOProc = unsafeBitCast(procID, to: UnsafeMutableRawPointer.self)
        usage.pointee.mNumberStreams = UInt32(count)
        let flags = (raw + flagsOffset).assumingMemoryBound(to: UInt32.self)
        for i in 0..<count { flags[i] = i == count - 1 ? 1 : 0 }
        var addr = HAL.address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        let status = AudioObjectSetPropertyData(aggregateID, &addr, 0, nil, UInt32(size), raw)
        if status != noErr { NSLog("SplitOut: %@", HALError(what: "Disable mic streams", status: status).description) }
    }

    /// Runs on the real-time audio thread: no allocation, locks or Objective-C in here.
    private static func makeIOBlock(_ shared: UnsafeMutablePointer<Shared>) -> AudioDeviceIOBlock {
        { _, inData, _, outData, _ in
            let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
            let outputs = UnsafeMutableAudioBufferListPointer(outData)
            for i in 0..<outputs.count {
                if let p = outputs[i].mData { memset(p, 0, Int(outputs[i].mDataByteSize)) }
            }
            guard inputs.count > 0 else { return }
            let tap = inputs[inputs.count - 1]
            let inChannels = Int(tap.mNumberChannels)
            guard let src = tap.mData?.assumingMemoryBound(to: Float.self), inChannels > 0 else { return }
            let inFrames = Int(tap.mDataByteSize) / (4 * inChannels)

            var totalOut = 0
            for i in 0..<outputs.count { totalOut += Int(outputs[i].mNumberChannels) }

            // Glide to a new volume over one buffer so moving the slider doesn't click.
            let startGain = shared.pointee.gain
            let endGain = shared.pointee.targetGain
            let gainStep = inFrames > 0 ? (endGain - startGain) / Float(inFrames) : 0
            shared.pointee.gain = endGain

            var level: Float = 0
            var silent = true
            var channel = 0          // running channel number across all output buffers
            for i in 0..<outputs.count {
                let outChannels = Int(outputs[i].mNumberChannels)
                guard outChannels > 0, let dst = outputs[i].mData?.assumingMemoryBound(to: Float.self) else {
                    channel += outChannels
                    continue
                }
                let frames = min(inFrames, Int(outputs[i].mDataByteSize) / (4 * outChannels))
                for c in 0..<outChannels where channel + c < max(inChannels, 2) {
                    let sourceChannel = min(channel + c, inChannels - 1)
                    for f in 0..<frames {
                        var s = src[f * inChannels + sourceChannel]
                        if totalOut == 1 && inChannels > 1 { s = (s + src[f * inChannels + 1]) * 0.5 }
                        if s != 0 { silent = false }
                        s *= startGain + gainStep * Float(f)
                        dst[f * outChannels + c] = s
                        level = max(level, abs(s))
                    }
                }
                channel += outChannels
            }
            shared.pointee.frames += inFrames
            shared.pointee.silentFrames = silent ? shared.pointee.silentFrames + inFrames : 0
            shared.pointee.peak = max(level, shared.pointee.peak)
        }
    }

    /// Changing a tap that is still waiting for its first sound stalls an app that is starting
    /// to play on that device for over ten seconds. Once sound has been flowing it is safe.
    var isFlowing: Bool { sampleRate > 0 && Double(shared.pointee.frames) > sampleRate }

    /// Follows helper processes coming and going without a gap in playback.
    func update(processes new: [AudioObjectID]) -> Bool {
        tapDescription.processes = new
        var addr = HAL.address(kAudioTapPropertyDescription)
        var value: CATapDescription = tapDescription
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectSetPropertyData(tapID, &addr, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0)
        }
        if status == noErr { processes = new }
        return status == noErr
    }

    func setGain(_ gain: Float) { shared.pointee.targetGain = gain }

    func takePeak() -> Float {
        defer { shared.pointee.peak = 0 }
        return shared.pointee.peak
    }

    /// Running I/O keeps the device and the Mac awake, and auto-start only waits for the first
    /// sound. Once everything tapped has stopped, go back to waiting.
    func releaseIfIdle(stillPlaying: () -> Bool) {
        guard let procID, sampleRate > 0, Double(shared.pointee.silentFrames) > 5 * sampleRate,
              !stillPlaying() else { return }
        AudioDeviceStop(aggregateID, procID)
        shared.pointee.silentFrames = 0
        shared.pointee.frames = 0
        let status = AudioDeviceStart(aggregateID, procID)
        if status != noErr { NSLog("SplitOut: %@", HALError(what: "Wait for audio", status: status).description) }
    }

    var isStale: Bool {
        HAL.double(deviceID, kAudioDevicePropertyNominalSampleRate) != sampleRate
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop(); shared.deallocate() }
}

// MARK: - Keeping live routes in line with the saved ones

struct Route: Codable, Equatable {
    var appName: String
    var deviceUID: String
    var deviceName: String
}

final class Router {
    private let queue = DispatchQueue(label: "SplitOut.router")
    private let hardwareQueue = DispatchQueue(label: "SplitOut.hardwareVolume", qos: .userInteractive)
    private let lock = NSLock()
    private var hardwareTargets: [String: Float] = [:]     // device UID -> volume still to be written
    private var storedRoutes: [String: Route] = [:]
    private var storedStatus: [String: String] = [:]
    private var storedVolumes: [String: Float] = [:]       // device UID -> software volume
    private var sessions: [String: RouteSession] = [:]     // only touched on `queue`
    private var volumeSessions: [String: RouteSession] = [:]   // by device UID, only touched on `queue`
    private var exclusionsChanged: [String: Date] = [:]        // by device UID, only touched on `queue`
    private var pending: DispatchWorkItem?                 // only touched on `queue`
    private let defaultsKey = "routes"
    private let volumesKey = "softwareVolumes"

    var routes: [String: Route] { lock.withLock { storedRoutes } }
    /// Why a saved route isn't active, for the menu.
    var status: [String: String] { lock.withLock { storedStatus } }

    init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let saved = try? JSONDecoder().decode([String: Route].self, from: data) {
            storedRoutes = saved
        }
        storedVolumes = (UserDefaults.standard.dictionary(forKey: volumesKey) as? [String: Double] ?? [:])
            .mapValues { Float($0) }
        for selector in [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDevices,
                         kAudioHardwarePropertyDefaultOutputDevice,
                         kAudioHardwarePropertyServiceRestarted] {
            var addr = HAL.address(selector)
            AudioObjectAddPropertyListenerBlock(HAL.system, &addr, queue) { [weak self] _, _ in
                self?.schedule(rebuild: selector == kAudioHardwarePropertyServiceRestarted)
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.schedule(rebuild: true) }
        }
        // Sample-rate changes and similar drift are rare; a slow check is enough.
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    /// Choosing the default output means playing with everything else, so it isn't kept as a route.
    func setRoute(_ chosen: Route?, for key: String) {
        let route = chosen?.deviceUID == OutputDevice.defaultUID ? nil : chosen
        lock.withLock { storedRoutes[key] = route }
        if let data = try? JSONEncoder().encode(routes) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
        refresh()
    }

    // MARK: Volume

    func volume(of device: OutputDevice) -> Float {
        if let target = lock.withLock({ hardwareTargets[device.uid] }) { return target }
        return device.hasHardwareVolume ? device.hardwareVolume ?? 0 : softwareVolume(device.uid)
    }

    func setVolume(_ volume: Float, of device: OutputDevice) {
        // Asking the device anything mid-write would wait for the write, so ask only between them.
        let writing = lock.withLock { hardwareTargets[device.uid] != nil }
        if writing || device.hasHardwareVolume { return setHardwareVolume(volume, of: device) }
        lock.withLock { storedVolumes[device.uid] = volume < 1 ? max(volume, 0) : nil }
        UserDefaults.standard.set(lock.withLock { storedVolumes.mapValues { Double($0) } }, forKey: volumesKey)
        queue.async {
            let gain = self.softwareGain(device.uid)
            self.volumeSessions[device.uid]?.setGain(gain)
            for session in self.sessions.values where session.deviceUID == device.uid { session.setGain(gain) }
            // Dragging along the slider only changes the gain; starting is the one thing left to do.
            if gain < 1, self.volumeSessions[device.uid] == nil { self.reconcile() }
        }
    }

    /// USB headphones can take over 20 ms per change, longer than the mouse takes to move again.
    /// Write in the background, skipping values that a newer one has already replaced.
    private func setHardwareVolume(_ volume: Float, of device: OutputDevice) {
        let idle = lock.withLock { hardwareTargets.updateValue(volume, forKey: device.uid) == nil }
        guard idle else { return }
        hardwareQueue.async {
            while let target = self.lock.withLock({ self.hardwareTargets[device.uid] }) {
                device.setHardwareVolume(target)
                self.lock.withLock {
                    if self.hardwareTargets[device.uid] == target { self.hardwareTargets[device.uid] = nil }
                }
            }
        }
    }

    private func softwareVolume(_ uid: String) -> Float { lock.withLock { storedVolumes[uid] ?? 1 } }

    /// Squared, so the slider sounds even along its length.
    private func softwareGain(_ uid: String) -> Float {
        let v = softwareVolume(uid)
        return v * v
    }

    // MARK: Levels

    /// Loudest output since the last call, by app and by device UID. Only what passes through
    /// SplitOut can be measured: routed apps, and devices with software volume below 100%.
    func takeLevels(_ done: @escaping (_ apps: [String: Float], _ devices: [String: Float]) -> Void) {
        queue.async {
            let apps = self.sessions.mapValues { $0.takePeak() }
            var devices = self.volumeSessions.mapValues { $0.takePeak() }
            for (key, session) in self.sessions {
                devices[session.deviceUID] = max(devices[session.deviceUID] ?? 0, apps[key] ?? 0)
            }
            DispatchQueue.main.async { done(apps, devices) }
        }
    }

    // MARK: Keeping up

    func refresh() { queue.async { self.reconcile() } }

    func shutDown() { queue.sync { self.dropAll() } }

    private func dropAll() {
        (Array(sessions.values) + Array(volumeSessions.values)).forEach { $0.stop() }
        sessions.removeAll()
        volumeSessions.removeAll()
    }

    private func schedule(rebuild: Bool) {
        pending?.cancel()
        if rebuild { dropAll() }
        let work = DispatchWorkItem { [weak self] in self?.reconcile() }
        pending = work
        queue.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func reconcile() {
        let wanted = routes
        let turnedDown = lock.withLock { storedVolumes }
        guard !(wanted.isEmpty && sessions.isEmpty && turnedDown.isEmpty && volumeSessions.isEmpty) else { return }
        var status: [String: String] = [:]
        let permitted = [.granted, .unknown].contains(CapturePermission.state)
        let apps = Dictionary(AudioApp.all().map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let devices = Dictionary(OutputDevice.all().map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })

        for key in sessions.keys where wanted[key] == nil { drop(key) }

        let defaultUID = OutputDevice.defaultUID
        for (key, route) in wanted {
            // The app plays there anyway. The route is kept for when the default changes.
            if route.deviceUID == defaultUID { drop(key); continue }
            guard permitted else { drop(key); status[key] = "needs permission"; continue }
            guard let device = devices[route.deviceUID] else {
                drop(key); status[key] = "\(route.deviceName) not connected"; continue
            }
            guard let app = apps[key] else { drop(key); status[key] = "not playing"; continue }

            if let session = sessions[key] {
                let sameTarget = session.deviceUID == route.deviceUID && !session.isStale
                if sameTarget && Set(session.processes) == Set(app.processes) {
                    session.releaseIfIdle { app.isPlaying }
                    continue
                }
                if sameTarget && session.update(processes: app.processes) { continue }
                drop(key)
            }
            do {
                sessions[key] = try .route(app, to: device, gain: gain(for: device))
                NSLog("SplitOut: %@ -> %@", app.name, device.name)
            } catch {
                status[key] = "\(error)"
                NSLog("SplitOut: %@: %@", app.name, "\(error)")
            }
        }
        reconcileVolumes(turnedDown, devices: permitted ? devices : [:])
        lock.withLock { storedStatus = status }
        if ProcessInfo.processInfo.environment["SPLITOUT_DEBUG"] != nil {
            for (key, session) in sessions.merging(volumeSessions, uniquingKeysWith: { a, _ in a }) {
                NSLog("SplitOut debug: %@ peak %.4f", key, session.takePeak())
            }
        }
    }

    private func reconcileVolumes(_ turnedDown: [String: Float], devices: [String: OutputDevice]) {
        for uid in volumeSessions.keys where turnedDown[uid] == nil || devices[uid] == nil {
            volumeSessions.removeValue(forKey: uid)?.stop()
        }
        for uid in turnedDown.keys {
            guard let device = devices[uid], !device.hasHardwareVolume else { continue }
            // Leave out our own playback, and routed apps, which would otherwise be heard here too.
            guard let own = AudioApp.ownProcess else { continue }
            let excluded = [own] + sessions.values.flatMap(\.processes)
            if let session = volumeSessions[uid] {
                if !session.isStale && Set(session.processes) == Set(excluded) {
                    exclusionsChanged[uid] = nil
                    session.releaseIfIdle { AudioApp.isAnything(playingOn: device, besides: excluded) }
                    continue
                }
                // See `isFlowing`. If nothing is flowing, give a starting app time to finish.
                let since = exclusionsChanged[uid] ?? Date()
                exclusionsChanged[uid] = since
                if !session.isStale, !session.isFlowing, Date().timeIntervalSince(since) < 2 {
                    queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.reconcile() }
                    continue
                }
                exclusionsChanged[uid] = nil
                if !session.isStale && session.update(processes: excluded) { continue }
                volumeSessions.removeValue(forKey: uid)?.stop()
            }
            do {
                volumeSessions[uid] = try .volume(of: device, excluding: excluded, gain: softwareGain(uid))
                NSLog("SplitOut: software volume on %@", device.name)
            } catch {
                NSLog("SplitOut: %@ volume: %@", device.name, "\(error)")
            }
        }
    }

    private func gain(for device: OutputDevice) -> Float {
        device.hasHardwareVolume ? 1 : softwareGain(device.uid)
    }

    private func drop(_ key: String) {
        sessions.removeValue(forKey: key)?.stop()
    }
}

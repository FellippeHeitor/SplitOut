// Moves an app's audio to another device: tap the app (which mutes its normal output),
// then play the tapped audio through a private aggregate device built on the target.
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
    /// Written by the audio thread, read for debugging only.
    let peak = UnsafeMutablePointer<Float>.allocate(capacity: 1)

    init(name: String, processes: [AudioObjectID], device: OutputDevice) throws {
        self.deviceUID = device.uid
        self.deviceID = device.id
        self.processes = processes
        self.sampleRate = HAL.double(device.id, kAudioDevicePropertyNominalSampleRate) ?? 0
        peak.initialize(to: 0)

        tapDescription = CATapDescription(stereoMixdownOfProcesses: processes)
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

        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil, Self.makeIOBlock(peak)), "Create I/O")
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
    private static func makeIOBlock(_ peak: UnsafeMutablePointer<Float>) -> AudioDeviceIOBlock {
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

            var level: Float = 0
            var channel = 0          // running channel number across all output buffers
            for i in 0..<outputs.count {
                let outChannels = Int(outputs[i].mNumberChannels)
                guard outChannels > 0, let dst = outputs[i].mData?.assumingMemoryBound(to: Float.self) else {
                    channel += outChannels
                    continue
                }
                let frames = min(inFrames, Int(outputs[i].mDataByteSize) / (4 * outChannels))
                for c in 0..<outChannels where channel + c < 2 {
                    let sourceChannel = min(channel + c, inChannels - 1)
                    for f in 0..<frames {
                        var s = src[f * inChannels + sourceChannel]
                        if totalOut == 1 && inChannels > 1 { s = (s + src[f * inChannels + 1]) * 0.5 }
                        dst[f * outChannels + c] = s
                        level = max(level, abs(s))
                    }
                }
                channel += outChannels
            }
            peak.pointee = max(level, peak.pointee)
        }
    }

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

    deinit { stop(); peak.deallocate() }
}

// MARK: - Keeping live routes in line with the saved ones

struct Route: Codable {
    var appName: String
    var deviceUID: String
    var deviceName: String
}

final class Router {
    private let queue = DispatchQueue(label: "SplitOut.router")
    private let lock = NSLock()
    private var storedRoutes: [String: Route] = [:]
    private var storedStatus: [String: String] = [:]
    private var sessions: [String: RouteSession] = [:]     // only touched on `queue`
    private var pending: DispatchWorkItem?                 // only touched on `queue`
    private let defaultsKey = "routes"

    var routes: [String: Route] { lock.withLock { storedRoutes } }
    /// Why a saved route isn't active, for the menu.
    var status: [String: String] { lock.withLock { storedStatus } }

    init() {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let saved = try? JSONDecoder().decode([String: Route].self, from: data) {
            storedRoutes = saved
        }
        for selector in [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDevices,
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

    func setRoute(_ route: Route?, for key: String) {
        lock.withLock { storedRoutes[key] = route }
        if let data = try? JSONEncoder().encode(routes) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
        refresh()
    }

    func refresh() { queue.async { self.reconcile() } }

    func shutDown() {
        queue.sync {
            sessions.values.forEach { $0.stop() }
            sessions.removeAll()
        }
    }

    private func schedule(rebuild: Bool) {
        pending?.cancel()
        if rebuild {
            sessions.values.forEach { $0.stop() }
            sessions.removeAll()
        }
        let work = DispatchWorkItem { [weak self] in self?.reconcile() }
        pending = work
        queue.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func reconcile() {
        let wanted = routes
        guard !wanted.isEmpty || !sessions.isEmpty else { return }
        var status: [String: String] = [:]
        let permitted = [.granted, .unknown].contains(CapturePermission.state)
        let apps = Dictionary(AudioApp.all().map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let devices = Dictionary(OutputDevice.all().map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })

        for key in sessions.keys where wanted[key] == nil { drop(key) }

        for (key, route) in wanted {
            guard permitted else { drop(key); status[key] = "needs permission"; continue }
            guard let device = devices[route.deviceUID] else {
                drop(key); status[key] = "\(route.deviceName) not connected"; continue
            }
            guard let app = apps[key] else { drop(key); status[key] = "not playing"; continue }

            if let session = sessions[key] {
                let sameTarget = session.deviceUID == route.deviceUID && !session.isStale
                if sameTarget && Set(session.processes) == Set(app.processes) { continue }
                if sameTarget && session.update(processes: app.processes) { continue }
                drop(key)
            }
            do {
                sessions[key] = try RouteSession(name: app.name, processes: app.processes, device: device)
                NSLog("SplitOut: %@ -> %@", app.name, device.name)
            } catch {
                status[key] = "\(error)"
                NSLog("SplitOut: %@: %@", app.name, "\(error)")
            }
        }
        lock.withLock { storedStatus = status }
        if ProcessInfo.processInfo.environment["SPLITOUT_DEBUG"] != nil {
            for (key, session) in sessions {
                NSLog("SplitOut debug: %@ peak %.4f", key, session.peak.pointee)
                session.peak.pointee = 0
            }
        }
    }

    private func drop(_ key: String) {
        sessions.removeValue(forKey: key)?.stop()
    }
}

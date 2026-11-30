// Thin helpers over the Core Audio HAL property API.
import AppKit
import AudioToolbox
import CoreAudio
import Darwin

struct HALError: Error, CustomStringConvertible {
    let what: String
    let status: OSStatus
    var description: String {
        let n = UInt32(bitPattern: status)
        let bytes = [24, 16, 8, 0].map { UInt8((n >> UInt32($0)) & 0xff) }
        let code = bytes.allSatisfy { $0 >= 32 && $0 < 127 }
            ? "'" + String(decoding: bytes, as: UTF8.self) + "'" : String(status)
        return "\(what) failed (\(code))"
    }
}

func check(_ status: OSStatus, _ what: String) throws {
    if status != noErr { throw HALError(what: what, status: status) }
}

enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func ids(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var addr = address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var out = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &out) == noErr else { return [] }
        return Array(out.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var addr = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func double(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Double? {
        var addr = address(selector)
        var value: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        return AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}

// MARK: - Output devices

struct OutputDevice: Equatable {
    let id: AudioObjectID
    let uid: String
    let name: String

    static func all() -> [OutputDevice] {
        HAL.ids(HAL.system, kAudioHardwarePropertyDevices).compactMap { id in
            // Aggregates can't be nested in our own aggregate, so they can't be targets.
            guard HAL.uint32(id, kAudioDevicePropertyTransportType) != kAudioDeviceTransportTypeAggregate,
                  !HAL.ids(id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput).isEmpty,
                  HAL.uint32(id, kAudioDevicePropertyIsHidden) != 1,
                  let uid = HAL.string(id, kAudioDevicePropertyDeviceUID),
                  let name = HAL.string(id, kAudioObjectPropertyName) else { return nil }
            return OutputDevice(id: id, uid: uid, name: name)
        }
    }

    var isVirtual: Bool {
        HAL.uint32(id, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeVirtual
    }

    /// An SF Symbol that resembles the device.
    var symbolName: String {
        let lower = name.lowercased()
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("earpods") { return "earpods" }
        if lower.contains("mac mini") { return "macmini.fill" }
        if lower.contains("imac") { return "desktopcomputer" }
        if ["headphone", "headset", "earbud", "buds"].contains(where: lower.contains) { return "headphones" }
        switch HAL.uint32(id, kAudioDevicePropertyTransportType) {
        case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "display"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        case kAudioDeviceTransportTypeVirtual: return "waveform"
        default: return "hifispeaker.fill"
        }
    }

    // MARK: Hardware volume

    /// Core Audio's "main" volume, which also covers devices that only have per-channel controls.
    private static let volumeAddress = HAL.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                                   kAudioObjectPropertyScopeOutput)
    private static let muteAddress = HAL.address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput)

    /// False for most HDMI and DisplayPort monitors.
    var hasHardwareVolume: Bool {
        var addr = Self.volumeAddress
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(id, &addr)
            && AudioObjectIsPropertySettable(id, &addr, &settable) == noErr && settable.boolValue
    }

    /// 0...1, reading a muted device as 0.
    var hardwareVolume: Float? {
        var addr = Self.muteAddress
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &muted) == noErr, muted != 0 { return 0 }
        addr = Self.volumeAddress
        var value: Float32 = 0
        size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr ? value : nil
    }

    func setHardwareVolume(_ volume: Float) {
        var addr = Self.volumeAddress
        var value: Float32 = min(max(volume, 0), 1)
        let status = AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
        if status != noErr { NSLog("SplitOut: %@", HALError(what: "Set volume", status: status).description) }
        if value > 0 {
            addr = Self.muteAddress
            var off: UInt32 = 0
            if AudioObjectHasProperty(id, &addr) {
                AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &off)
            }
        }
    }

    // MARK: Default output

    static var defaultID: AudioObjectID? {
        HAL.uint32(HAL.system, kAudioHardwarePropertyDefaultOutputDevice)
    }

    static var defaultUID: String? { defaultID.flatMap { HAL.string($0, kAudioDevicePropertyDeviceUID) } }

    /// Makes this the output for everything that isn't routed, alert sounds included.
    func makeDefault() {
        for selector in [kAudioHardwarePropertyDefaultOutputDevice,
                         kAudioHardwarePropertyDefaultSystemOutputDevice] {
            var addr = HAL.address(selector)
            var value = id
            let status = AudioObjectSetPropertyData(HAL.system, &addr, 0, nil,
                                                    UInt32(MemoryLayout<AudioObjectID>.size), &value)
            if status != noErr { NSLog("SplitOut: %@", HALError(what: "Set default output", status: status).description) }
        }
    }
}

// MARK: - Audio clients, grouped into apps

/// One app as the user sees it. A browser's audio comes from helper processes, so an
/// app can own several Core Audio process objects.
struct AudioApp {
    let key: String              // bundle ID, or executable path for command-line tools
    let name: String
    let path: String
    var processes: [AudioObjectID]
    var isPlaying: Bool
    let isRegular: Bool          // has a Dock icon

    static func all() -> [AudioApp] {
        var apps: [String: AudioApp] = [:]
        for object in HAL.ids(HAL.system, kAudioHardwarePropertyProcessObjectList) {
            guard let rawPID = HAL.uint32(object, kAudioProcessPropertyPID) else { continue }
            let pid = pid_t(bitPattern: rawPID)
            guard pid > 0, pid != getpid(), let owner = identify(pid, object) else { continue }
            let playing = HAL.uint32(object, kAudioProcessPropertyIsRunningOutput) == 1
            var app = apps[owner.key] ?? owner
            app.processes.append(object)
            app.isPlaying = app.isPlaying || playing
            apps[owner.key] = app
        }
        return apps.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Our own audio client, which device-wide taps must leave out or they would feed back.
    static var ownProcess: AudioObjectID? {
        var addr = HAL.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(HAL.system, &addr, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    static func isAnything(playingOn device: OutputDevice, besides excluded: [AudioObjectID]) -> Bool {
        HAL.ids(HAL.system, kAudioHardwarePropertyProcessObjectList).contains { object in
            !excluded.contains(object)
                && HAL.uint32(object, kAudioProcessPropertyIsRunningOutput) == 1
                && HAL.ids(object, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput).contains(device.id)
        }
    }

    private static func identify(_ pid: pid_t, _ object: AudioObjectID) -> AudioApp? {
        guard let path = executablePath(pid) else { return nil }

        // Safari and web views play through a shared WebKit process; ask who it works for.
        if path.contains("/WebKit.framework/") || path.contains("com.apple.WebKit"),
           let owner = responsiblePID(pid), owner != pid, let ownerPath = executablePath(owner) {
            return describe(ownerPath) 
        }
        return describe(path)
    }

    private static func describe(_ path: String) -> AudioApp {
        // Outermost bundle: ".../Chrome.app/.../Helper.app/..." belongs to Chrome.
        if let range = path.range(of: ".app/") {
            let bundlePath = String(path[..<range.lowerBound]) + ".app"
            if let bundle = Bundle(path: bundlePath), let id = bundle.bundleIdentifier {
                let running = NSRunningApplication.runningApplications(withBundleIdentifier: id)
                let name = running.first?.localizedName
                    ?? FileManager.default.displayName(atPath: bundlePath).replacingOccurrences(of: ".app", with: "")
                return AudioApp(key: id, name: name, path: bundlePath, processes: [], isPlaying: false,
                                isRegular: running.contains { $0.activationPolicy == .regular })
            }
        }
        return AudioApp(key: path, name: (path as NSString).lastPathComponent, path: path,
                        processes: [], isPlaying: false, isRegular: false)
    }

    private static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    // Not in the public SDK; looked up at run time so a missing symbol only loses the grouping.
    private static let responsibleFn: (@convention(c) (pid_t) -> pid_t)? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                              "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(sym, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    private static func responsiblePID(_ pid: pid_t) -> pid_t? {
        guard let fn = responsibleFn else { return nil }
        let owner = fn(pid)
        return owner > 0 ? owner : nil
    }
}

// MARK: - "System audio recording" permission

/// There is no public API to query this permission, and without it a tap delivers silence,
/// so routing unapproved would mute the app. These TCC calls are looked up at run time.
enum CapturePermission {
    enum State { case granted, denied, notAsked, unknown }

    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_NOW)
    private static let service = "kTCCServiceAudioCapture" as CFString

    static var state: State {
        typealias Fn = @convention(c) (CFString, CFDictionary?) -> Int32
        guard let tcc, let sym = dlsym(tcc, "TCCAccessPreflight") else { return .unknown }
        switch unsafeBitCast(sym, to: Fn.self)(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .notAsked
        }
    }

    static func request(_ done: @escaping (Bool) -> Void) {
        typealias Fn = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
        guard let tcc, let sym = dlsym(tcc, "TCCAccessRequest") else { return done(true) }
        unsafeBitCast(sym, to: Fn.self)(service, nil) { ok in DispatchQueue.main.async { done(ok) } }
    }
}

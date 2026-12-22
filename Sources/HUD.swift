import AppKit
import CoreAudio
import AudioToolbox

/// The default output's volume.
enum Volume {
    static func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    static func get<T>(_ id: AudioObjectID, _ a: AudioObjectPropertyAddress, _ initial: T) -> T? {
        var a = a, v = initial, n = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(id, &a, 0, nil, &n, $0) } == noErr ? v : nil
    }
    static func set<T>(_ id: AudioObjectID, _ a: AudioObjectPropertyAddress, _ value: T) -> Bool {
        var a = a, v = value, ok: DarwinBoolean = false
        guard AudioObjectHasProperty(id, &a), AudioObjectIsPropertySettable(id, &a, &ok) == noErr, ok.boolValue else { return false }
        return withUnsafePointer(to: &v) { AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<T>.size), $0) } == noErr
    }
    static func string(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> String? {
        get(id, address(s), nil as Unmanaged<CFString>?)??.takeRetainedValue() as String?
    }
    static var device: AudioObjectID { Volume.get(AudioObjectID(kAudioObjectSystemObject), address(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(0)) ?? 0 }
    private static let level = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
    private static let mute = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)

    static var value: Float { Volume.get(device, level, Float(0)) ?? 0 }
    static var isMuted: Bool { (Volume.get(device, mute, UInt32(0)) ?? 0) == 1 }
    static func change(by d: Float) -> Bool {
        _ = set(device, mute, UInt32(0))
        return set(device, level, min(1, max(0, value + d)))
    }
    static func toggleMute() -> Bool { set(device, mute, UInt32(isMuted ? 0 : 1)) }
}

enum Brightness {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private static let lib = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    private static var display: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8), n: UInt32 = 0
        CGGetOnlineDisplayList(8, &ids, &n)
        return ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) != 0 }
    }
    static var value: Float? {
        guard let d = display, let s = dlsym(lib, "DisplayServicesGetBrightness") else { return nil }
        var v: Float = 0
        return unsafeBitCast(s, to: Get.self)(d, &v) == 0 ? v : nil
    }
    static func change(by d: Float) -> Bool {
        guard let v = value, let id = display, let s = dlsym(lib, "DisplayServicesSetBrightness") else { return false }
        return unsafeBitCast(s, to: Set.self)(id, min(1, max(0, v + d))) == 0
    }
}

/// Takes over the volume and brightness keys, so the notch shows the level instead of the Mac's own pop-up.
/// A key is left alone when the change cannot be made here, for example on an HDMI display's speakers.
@MainActor
final class MediaKeys {
    var show: (Toast) -> Void = { _ in }
    private var tap: CFMachPort?

    func start() {
        let me = Unmanaged.passUnretained(self).toOpaque()
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: 1 << 14, callback: { _, type, event, ctx in
            let keys = Unmanaged<MediaKeys>.fromOpaque(ctx!).takeUnretainedValue()
            let swallow = MainActor.assumeIsolated { keys.handle(type, event) }
            return swallow ? nil : Unmanaged.passUnretained(event)
        }, userInfo: me)
        guard let tap else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { if let tap { CGEvent.tapEnable(tap: tap, enable: true) }; return false }
        guard Prefs.shared.hud, let e = NSEvent(cgEvent: event), e.type == .systemDefined, e.subtype.rawValue == 8 else { return false }
        let key = (e.data1 & 0xFFFF0000) >> 16, down = (e.data1 & 0xFF00) >> 8 == 0xA
        guard [0, 1, 2, 3, 7].contains(key) else { return false }
        // Option alone opens the matching settings page, as usual; with shift it means small steps.
        let f = e.modifierFlags
        if f.contains(.option), !f.contains(.shift) { return false }
        guard down else { return true }
        let step: Float = f.contains([.option, .shift]) ? 1 / 64 : 1 / 16
        switch key {
        case 0, 1: guard Volume.change(by: key == 0 ? step : -step) else { return false }
        case 7: guard Volume.toggleMute() else { return false }
        default: guard Brightness.change(by: key == 2 ? step : -step) else { return false }
        }
        if key == 2 || key == 3 { show(.level("sun.max.fill", Double(Brightness.value ?? 0))) }
        else {
            let v = Volume.isMuted ? 0 : Double(Volume.value)
            show(.level(v == 0 ? "speaker.slash.fill" : v < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill", v))
        }
        return true
    }
}

/// Announces Bluetooth headphones and speakers, with their battery level when macOS knows it.
@MainActor
final class Headphones {
    var show: (Toast) -> Void = { _ in }
    private var known = Set<String>()

    func start() {
        known = Set(connected().keys)
        var a = Volume.address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.changed() }
        }
    }
    private func connected() -> [String: String] {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        var a = Volume.address(kAudioHardwarePropertyDevices), n: UInt32 = 0
        AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &n)
        var ids = [AudioObjectID](repeating: 0, count: Int(n) / MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(sys, &a, 0, nil, &n, &ids)
        var out: [String: String] = [:]
        for id in ids {
            let t = Volume.get(id, Volume.address(kAudioDevicePropertyTransportType), UInt32(0))
            guard t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE,
                  let name = Volume.string(id, kAudioObjectPropertyName) else { continue }
            out[name] = name   // microphone and speaker are separate devices with one name
        }
        return out
    }
    private func changed() {
        let now = Set(connected().keys)
        defer { known = now }
        guard let name = now.subtracting(known).first else { return }
        let icon = name.localizedCaseInsensitiveContains("airpods") ? "airpods" : "headphones"
        show(.message(icon, name, "Connected"))
        Task {
            if let b = await Self.battery(name) { show(.message(icon, name, "\(b)")) }
        }
    }
    private nonisolated static func battery(_ name: String) async -> String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        p.arguments = ["SPBluetoothDataType", "-json"]
        p.standardOutput = out
        guard (try? p.run()) != nil else { return nil }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let l = (j["SPBluetoothDataType"] as? [[String: Any]])?.first,
              let on = l["device_connected"] as? [[String: [String: Any]]], let dev = on.compactMap({ $0[name] }).first else { return nil }
        let levels = ["device_batteryLevelMain", "device_batteryLevelLeft", "device_batteryLevelRight"].compactMap { dev[$0] as? String }
        return levels.compactMap { Int($0.filter(\.isNumber)) }.min().map { "\($0)%" }
    }
}

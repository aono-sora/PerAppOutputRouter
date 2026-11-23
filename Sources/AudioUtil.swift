import CoreAudio
import Foundation

struct OutputDevice {
    let id: AudioObjectID
    let uid: String
    let name: String
}

struct AudioProcess {
    let id: AudioObjectID
    let pid: pid_t
    let bundleID: String
}

enum CA {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func objectIDs(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var a = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var arr = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &arr) == noErr else { return [] }
        return arr
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var ref: Unmanaged<CFString>?
        let st = withUnsafeMutablePointer(to: &ref) { AudioObjectGetPropertyData(object, &a, 0, nil, &size, $0) }
        guard st == noErr, let ref else { return nil }
        return ref.takeRetainedValue() as String
    }

    static func outputChannelCount(_ device: AudioObjectID) -> Int {
        var a = address(kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &a, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func outputDevices() -> [OutputDevice] {
        objectIDs(system, kAudioHardwarePropertyDevices).compactMap { id in
            guard outputChannelCount(id) > 0,
                  let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            let name = string(id, kAudioObjectPropertyName) ?? uid
            return OutputDevice(id: id, uid: uid, name: name)
        }
    }

    static func audioProcesses() -> [AudioProcess] {
        objectIDs(system, kAudioHardwarePropertyProcessObjectList).compactMap { id in
            var a = address(kAudioProcessPropertyPID)
            var pid: pid_t = 0
            var size = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &pid) == noErr else { return nil }
            let bundle = string(id, kAudioProcessPropertyBundleID) ?? ""
            return AudioProcess(id: id, pid: pid, bundleID: bundle)
        }
    }
}

enum ProcessTree {
    private typealias RespFn = @convention(c) (pid_t) -> pid_t
    private static let responsibleFn: RespFn? = {
        guard let h = dlopen(nil, RTLD_NOW),
              let sym = dlsym(h, "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(sym, to: RespFn.self)
    }()

    static func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    /// `pid` が `root` 本体、またはその子孫・責任元プロセス配下か（Safari の WebKit GPU など別プロセス対策）
    static func isRelated(_ pid: pid_t, to root: pid_t) -> Bool {
        if pid == root { return true }
        if let f = responsibleFn, f(pid) == root { return true }
        var cur = pid
        for _ in 0..<16 {
            guard let p = parent(of: cur), p > 1 else { return false }
            if p == root { return true }
            cur = p
        }
        return false
    }
}

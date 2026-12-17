import AppKit
import AudioToolbox
import CoreAudio

/// 音量コントロール: 既定デバイスに音量制御があれば連動し、なければ音量キーを受け取る。
final class VolumeController: NSObject {
    private let defaults = UserDefaults.standard
    private var logic: VolumeLogic
    private(set) var keysMode = false
    private var sameDevice = false
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?

    var engine: () -> RouterEngine? = { nil }
    var onKey: (String) -> Void = { _ in }

    var enabled: Bool {
        get { defaults.bool(forKey: "volumeControl") }
        set { defaults.set(newValue, forKey: "volumeControl") }
    }

    override init() {
        let d = UserDefaults.standard
        logic = VolumeLogic(level: (d.object(forKey: "volumeLevel") as? NSNumber)?.floatValue ?? 1,
                            muted: d.bool(forKey: "volumeMuted"))
        super.init()
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.update() }
        RunLoop.main.add(t, forMode: .common)
    }

    /// これから outputUID へ流す経路に掛けるべきゲイン
    func gain(for outputUID: String) -> Float {
        refresh(outputUID: outputUID)
        return targetGain
    }

    private var targetGain: Float {
        if !enabled || sameDevice { return 1 }   // 同じデバイスなら音量はデバイス側で掛かる
        return VolumeLogic.gain(level: logic.level, muted: logic.muted)
    }

    func update() {
        guard let e = engine(), e.isRunning else { return }
        refresh(outputUID: e.outputUID)
        e.setGain(targetGain, upSeconds: enabled ? 0.05 : 2)
    }

    private func refresh(outputUID: String) {
        guard enabled else { keysMode = false; sameDevice = false; removeTap(); return }
        let before = (logic.level, logic.muted)
        var a = CA.address(kAudioHardwarePropertyDefaultOutputDevice)
        var dev = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(CA.system, &a, 0, nil, &size, &dev)

        var va = CA.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput)
        var vol: Float32 = 0
        var vsize = UInt32(MemoryLayout<Float32>.size)
        if dev != kAudioObjectUnknown, AudioObjectHasProperty(dev, &va),
           AudioObjectGetPropertyData(dev, &va, 0, nil, &vsize, &vol) == noErr {
            var ma = CA.address(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput)
            var m: UInt32 = 0
            var msize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectHasProperty(dev, &ma) { AudioObjectGetPropertyData(dev, &ma, 0, nil, &msize, &m) }
            keysMode = false
            sameDevice = CA.string(dev, kAudioDevicePropertyDeviceUID) == outputUID
            logic.update(.system(device: dev, volume: vol, muted: m != 0))
        } else {
            keysMode = true
            sameDevice = false
            logic.update(.keys)
        }
        if before != (logic.level, logic.muted) { save() }
        if keysMode, AXIsProcessTrusted() { installTap() }
    }

    private func save() {
        defaults.set(logic.level, forKey: "volumeLevel")
        defaults.set(logic.muted, forKey: "volumeMuted")
    }

    // MARK: - メニュー

    func addItems(to menu: NSMenu) {
        let toggle = NSMenuItem(title: "音量コントロール", action: #selector(toggle), keyEquivalent: "")
        toggle.target = self
        toggle.state = enabled ? .on : .off
        menu.addItem(toggle)
        guard enabled else { return }
        update()
        func note(_ s: String) {
            let i = NSMenuItem(title: s, action: nil, keyEquivalent: "")
            i.isEnabled = false
            i.indentationLevel = 1
            menu.addItem(i)
        }
        let pct = Int((logic.level * 100).rounded())
        guard engine()?.isRunning == true else { note("ルーティング中に有効になります"); return }
        if keysMode {
            note(logic.muted ? "ミュート中（\(pct)%）" : "音量: \(pct)%")
            let v = NSView(frame: NSRect(x: 0, y: 0, width: 230, height: 26))
            let s = NSSlider(value: Double(logic.level), minValue: 0, maxValue: 1, target: self, action: #selector(slide(_:)))
            s.frame = NSRect(x: 26, y: 3, width: 190, height: 20)
            s.isContinuous = true
            v.addSubview(s)
            let i = NSMenuItem()
            i.view = v
            menu.addItem(i)
            if !AXIsProcessTrusted() {
                let p = NSMenuItem(title: "音量キーを使うには、アクセシビリティを許可…", action: #selector(openAccessibility), keyEquivalent: "")
                p.target = self
                p.indentationLevel = 1
                menu.addItem(p)
            }
        } else if sameDevice {
            note("出力デバイス側の音量で調整されます")
        } else if logic.holding {
            note("音量: \(pct)%（システム音量をここまで下げると連動）")
        } else {
            note(logic.muted ? "システム音量に連動中: ミュート" : "システム音量に連動中: \(pct)%")
        }
    }

    @objc private func toggle() {
        enabled.toggle()
        update()
        if enabled, keysMode, !AXIsProcessTrusted() { promptAccessibility() }
    }

    @objc private func slide(_ s: NSSlider) {
        logic.muted = false
        logic.level = Float(s.doubleValue)
        save()
        update()
    }

    private func promptAccessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    @objc private func openAccessibility() {
        promptAccessibility()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    // MARK: - 音量キー

    private func installTap() {
        guard tap == nil else { return }
        let cb: CGEventTapCallBack = { _, type, event, refcon in
            let me = Unmanaged<VolumeController>.fromOpaque(refcon!).takeUnretainedValue()
            return me.handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: CGEventMask(1 << 14), callback: cb,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        tap = t
        tapSource = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
    }

    private func removeTap() {
        guard let t = tap else { return }
        CGEvent.tapEnable(tap: t, enable: false)
        if let s = tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        CFMachPortInvalidate(t)
        tap = nil
        tapSource = nil
    }

    /// true を返したイベントは macOS に渡さない
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return false
        }
        guard enabled, keysMode, engine()?.isRunning == true,
              let e = NSEvent(cgEvent: event), e.type == .systemDefined, e.subtype.rawValue == 8 else { return false }
        let key = (e.data1 & 0xFFFF0000) >> 16
        guard key == 0 || key == 1 || key == 7 else { return false }   // 音量+, 音量-, ミュート
        guard (e.data1 & 0xFF00) >> 8 == 0xA else { return true }      // キーを離したイベント
        let fine = e.modifierFlags.contains([.shift, .option])
        let d: Float = fine ? 1 / 64 : 1 / 16
        switch key {
        case 0: logic.step(d)
        case 1: logic.step(-d)
        default:
            if e.data1 & 1 == 0 { logic.muted.toggle() }               // 長押しのリピートでは反転しない
        }
        save()
        update()
        onKey(logic.muted ? "ミュート" : "\(Int((logic.level * 100).rounded()))%")
        return true
    }
}

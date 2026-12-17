import AppKit
import CoreAudio
import ServiceManagement

private let kBundleKey = "targetBundleID"
private let kDeviceKey = "outputDeviceUID"
private let kEnabledKey = "enabled"

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var engine = RouterEngine()
    private let volume = VolumeController()
    private var flashID = 0
    private var timer: Timer?
    private var status = "停止中"
    private let defaults = UserDefaults.standard

    private var targetBundleID: String {
        get { defaults.string(forKey: kBundleKey) ?? "com.apple.Safari" }
        set { defaults.set(newValue, forKey: kBundleKey) }
    }
    private var deviceUID: String? {
        get { defaults.string(forKey: kDeviceKey) }
        set { defaults.set(newValue, forKey: kDeviceKey) }
    }
    private var enabled: Bool {
        get { defaults.bool(forKey: kEnabledKey) }
        set { defaults.set(newValue, forKey: kEnabledKey) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if deviceUID == nil,
           let bh = CA.outputDevices().first(where: { $0.name.localizedCaseInsensitiveContains("BlackHole 2ch") }) {
            deviceUID = bh.uid
        }
        volume.engine = { [weak self] in self?.engine }
        volume.onKey = { [weak self] text in self?.flash(text) }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu

        for sel in [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDevices] {
            var addr = CA.address(sel)
            AudioObjectAddPropertyListenerBlock(CA.system, &addr, .main) { [weak self] _, _ in self?.tick() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
        tick()
    }

    func applicationWillTerminate(_ notification: Notification) { engine.stop() }

    // MARK: - ルーティング制御

    private func appName(for bundleID: String) -> String {
        NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == bundleID }?.localizedName ?? bundleID
    }

    private func tick() {
        defer { updateIcon() }
        guard enabled else { engine.stop(); status = "オフ"; return }
        guard let uid = deviceUID, let dev = CA.outputDevices().first(where: { $0.uid == uid }) else {
            engine.stop(); status = "出力デバイスが見つかりません（選び直してください）"; return
        }
        let name = appName(for: targetBundleID)
        let roots = NSRunningApplication.runningApplications(withBundleIdentifier: targetBundleID).map(\.processIdentifier)
        guard !roots.isEmpty else { engine.stop(); status = "\(name) が起動していません"; return }

        let me = getpid()
        let ids = CA.audioProcesses()
            .filter { proc in proc.pid != me && roots.contains { r in ProcessTree.isRelated(proc.pid, to: r) } }
            .map(\.id).sorted()
        guard !ids.isEmpty else { engine.stop(); status = "待機中: \(name) の音声プロセス待ち"; return }

        if engine.isRunning, engine.processIDs == ids, engine.outputUID == dev.uid {
            status = "ルーティング中: \(name) → \(dev.name)"
            return
        }
        // 新しい経路を先に作ってから古い経路を止める（切り替え中に元のデバイスから音が漏れないように）
        let old = engine
        let fresh = RouterEngine()
        do {
            try fresh.start(processIDs: ids, outputUID: dev.uid, gain: volume.gain(for: dev.uid))
            engine = fresh
            status = "ルーティング中: \(name) → \(dev.name)"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { old.stop() }
        } catch {
            old.stop()
            status = "エラー: \(error)"
        }
    }

    private func flash(_ text: String) {
        flashID += 1
        let id = flashID
        item.button?.imagePosition = .imageLeading
        item.button?.title = " " + text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.flashID == id else { return }
            self.item.button?.title = ""
        }
    }

    private func updateIcon() {
        let st: MenuIcon.State = engine.isRunning ? .routing : (enabled ? .waiting : .off)
        item.button?.image = MenuIcon.image(st)
    }

    // MARK: - メニュー

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let st = NSMenuItem(title: status, action: nil, keyEquivalent: "")
        st.isEnabled = false
        menu.addItem(st)
        menu.addItem(.separator())

        let toggle = NSMenuItem(title: "ルーティング", action: #selector(toggleEnabled), keyEquivalent: "")
        toggle.target = self
        toggle.state = enabled ? .on : .off
        menu.addItem(toggle)
        menu.addItem(.separator())

        // 対象アプリ
        let appMenu = NSMenu()
        var apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
        for a in apps {
            let mi = NSMenuItem(title: a.localizedName ?? a.bundleIdentifier!, action: #selector(pickApp(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = a.bundleIdentifier
            mi.state = a.bundleIdentifier == targetBundleID ? .on : .off
            if let icon = a.icon?.copy() as? NSImage { icon.size = NSSize(width: 16, height: 16); mi.image = icon }
            appMenu.addItem(mi)
        }
        apps.removeAll()
        if !appMenu.items.contains(where: { ($0.representedObject as? String) == targetBundleID }) {
            let mi = NSMenuItem(title: "\(targetBundleID)（未起動）", action: nil, keyEquivalent: "")
            mi.state = .on
            mi.isEnabled = false
            appMenu.insertItem(mi, at: 0)
        }
        let appItem = NSMenuItem(title: "対象アプリ: \(appName(for: targetBundleID))", action: nil, keyEquivalent: "")
        appItem.submenu = appMenu
        menu.addItem(appItem)

        // 出力デバイス
        let devMenu = NSMenu()
        let devices = CA.outputDevices()
        for d in devices {
            let mi = NSMenuItem(title: d.name, action: #selector(pickDevice(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = d.uid
            mi.state = d.uid == deviceUID ? .on : .off
            devMenu.addItem(mi)
        }
        let curName = devices.first { $0.uid == deviceUID }?.name ?? "未選択"
        let devItem = NSMenuItem(title: "出力デバイス: \(curName)", action: nil, keyEquivalent: "")
        devItem.submenu = devMenu
        menu.addItem(devItem)

        menu.addItem(.separator())
        volume.addItems(to: menu)

        menu.addItem(.separator())
        let login = NSMenuItem(title: "ログイン時に起動", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(NSMenuItem(title: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func toggleLogin() {
        let svc = SMAppService.mainApp
        do {
            if svc.status == .enabled { try svc.unregister() } else { try svc.register() }
        } catch {
            status = "ログイン項目の変更に失敗: \(error.localizedDescription)"
        }
    }
    @objc private func toggleEnabled() { enabled.toggle(); tick() }
    @objc private func pickApp(_ s: NSMenuItem) {
        if let b = s.representedObject as? String { targetBundleID = b; tick() }
    }
    @objc private func pickDevice(_ s: NSMenuItem) {
        if let u = s.representedObject as? String { deviceUID = u; tick() }
    }
}

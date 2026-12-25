//
//  AppDelegate.swift
//  DisplayTuner
//
//  Görev: Açılış: servisleri başlatır, status item'ı kurar, SMAppService kaydı.
//  Faz: 1  ·  Kararlar: D-07, D-08  (bkz. AGENT_BRIEF.md)
//

import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let settings = AppSettings()
    let dockWatcher = DockWatcher()
    let devices = DeviceRegistry()
    lazy var batteries = BatteryMonitor(registry: devices)
    let notifier = Notifier()
    let profiles = ProfileStore()
    lazy var services = AppServices(devices: devices, batteries: batteries, notifier: notifier, profiles: profiles)
    lazy var mainWindow = MainWindowController(services: services)
    lazy var automation = AutomationEngine(services: services)
    let hotkeys = HotkeyManager()
    let outputSwitcher = OutputSwitcher()
    lazy var colorGuard = ColorGuard(store: profiles)
    private var statusItem: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Testlerde uygulama test hostu olarak açılır; donanıma dokunmasın (D-132).
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        AppAppearance.apply()
        notifier.start()
        batteries.onThreshold = { [weak self] kind, name, percent, threshold in
            self?.notifier.batteryThreshold(kind: kind, name: name, percent: percent, threshold: threshold)
        }
        batteries.onFullyCharged = { [weak self] kind, name in
            self?.notifier.fullyCharged(kind: kind, name: name)
        }
        batteries.onPresenceChange = { [weak self] kind, present in
            guard let self, kind == .headset,
                  let output = self.outputSwitcher.headsetLinkChanged(isLinked: present) else { return }
            self.notifier.hud(symbol: present ? "headphones" : "speaker.wave.2.fill", text: output)
        }
        statusItem = StatusItemController(mainWindow: mainWindow, services: services)
        dockWatcher.onChange = { [weak self] docked in
            self?.automation.dockChanged(isDocked: docked)
        }
        automation.startMicMonitor()
        services.scrollReverser.startIfEnabled()
        services.mouseButtons.startIfEnabled()
        services.dockClick.startIfEnabled()
        services.eyeComfort.start()
        services.systemEQ.start()
        services.newFile.start()
        services.keyFix.start()
        services.bluetoothBattery.start { [services] in
            let output = services.systemEQ.output
            return (output?.isBluetooth == true, output?.name)
        }
        if UserDefaults.standard.object(forKey: "pointerSpeed") != nil { services.pointer.apply() }
        services.cursor.applySaved()
        if services.cursorAppearance.shape != .system { services.cursorAppearance.apply() }
        hotkeys.installDefaults(services: services)
        dockWatcher.start()
        batteries.start()
        profiles.load()
        colorGuard.start()   // Uygulama, renk yönetimi açılana kadar hiçbir şey yazmaz (R3, D-121).
        if let profile = profiles.active {
            Task { await profiles.apply(profile) }   // Açılışta bir kez tam uygulama (mod koşulsuz, D-127).
        }
        settings.applyDefaultsOnFirstLaunch()
        openPageFromLaunchArgument()
    }

    /// Geliştirme/ekran görüntüsü için: `open DisplayTuner.app --args -DTOpenPage mouse` ana pencereyi o sayfada açar.
    private func openPageFromLaunchArgument() {
        let name = UserDefaults.standard.string(forKey: "DTOpenPage") ?? ""
        let pages: [String: SidebarItem] = [
            "display": .display, "mouse": .mouse, "devices": .devices, "headset": .headset,
            "mouseDevice": .mouseDevice, "keyboard": .keyboard, "automation": .automation, "notifications": .notifications, "settings": .settings, "earbuds": .earbuds, "finder": .finder, "disk": .disk,
        ]
        if let item = pages[name] { mainWindow.show(item) }
        if let path = UserDefaults.standard.string(forKey: "DTDiskScan") { services.disk.scan(URL(fileURLWithPath: path)) }
        if let path = UserDefaults.standard.string(forKey: "DTSnapshot") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(Double(UserDefaults.standard.integer(forKey: "DTSnapshotDelay").clamped(6...60))))
                mainWindow.snapshot(to: path)
            }
        }
    }

    /// Dock'ta ikon yok (D-07); yeniden açılınca ana pencere gösterilir.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindow.show()
        return true
    }
}

private extension Int {
    func clamped(_ r: ClosedRange<Int>) -> Int { Swift.min(Swift.max(self == 0 ? r.lowerBound : self, r.lowerBound), r.upperBound) }
}

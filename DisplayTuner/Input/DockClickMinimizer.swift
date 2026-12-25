//
//  DockClickMinimizer.swift
//  DisplayTuner
//
//  Görev: Öndeki uygulamanın Dock simgesine tıklanınca pencerelerini küçültür, tekrar tıklanınca geri getirir.
//  Kararlar: D-174, D-170  (bkz. AGENT_BRIEF.md)
//
//  Tıklama yalnız dinlenir (listenOnly), hiçbir olay yutulmaz; Dock'un kendi davranışı aynen sürer.
//  Tap geri çağrısı sadece noktayı kuyruğa verir; bütün Erişilebilirlik sorguları `DockClickWorker` kuyruğunda yapılır.
//

import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import os

@MainActor
@Observable
final class DockClickMinimizer {
    private static let key = "dockClickMinimize.enabled"
    private let logger = Logger(subsystem: "com.muhammed.DisplayTuner", category: "DockClick")

    var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Self.key); isEnabled ? start() : stop() }
    }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var box: EventTapBox?
    private var watchdog: Task<Void, Never>?

    init() {
        isEnabled = UserDefaults.standard.bool(forKey: Self.key)
    }

    /// İzin gelir gelmez başlar (izin istemez; izin akışı Mouse sayfasında).
    func startIfEnabled() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.isEnabled, self.tap == nil { self.start() }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func start() {
        guard tap == nil, AXIsProcessTrusted() else { return }
        let mask = CGEventMask(1 << CGEventType.leftMouseDown.rawValue) | CGEventMask(1 << CGEventType.leftMouseUp.rawValue)
        let box = EventTapBox()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                          eventsOfInterest: mask, callback: dockClickTapCallback,
                                          userInfo: Unmanaged.passUnretained(box).toOpaque()) else {
            logger.error("Dock tıklama tap'i oluşturulamadı")
            return
        }
        box.port = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)!
        EventTapThread.shared.add(source)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.box = box
        self.tap = tap
        self.source = source
        logger.info("Dock simgesiyle küçültme açık")
    }

    private func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { EventTapThread.shared.remove(source) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        box = nil
        source = nil
    }
}

/// Tap iş parçacığında çalışır; beklemeden döner.
private func dockClickTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                  refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if EventTapBox.reenableIfNeeded(type, refcon) { return Unmanaged.passUnretained(event) }
    let click = DockClick(point: event.location, time: ProcessInfo.processInfo.systemUptime, flags: event.flags)
    if type == .leftMouseDown {
        DockClickWorker.shared.mouseDown(click)
    } else if type == .leftMouseUp {
        DockClickWorker.shared.mouseUp(click)
    }
    return Unmanaged.passUnretained(event)
}

struct DockClick: Sendable {
    let point: CGPoint
    let time: TimeInterval
    let flags: CGEventFlags

    /// Değiştirici tuşlu tıklama (⌘ = Finder'da göster, ⌥ = gizle, ⌃ = menü) Dock'a bırakılır.
    var isPlain: Bool {
        flags.isDisjoint(with: [.maskCommand, .maskAlternate, .maskControl, .maskShift])
    }

    /// Uzun basma (menü) ve sürükleme (simge taşıma) tıklama sayılmaz.
    func isClick(endingAt up: DockClick) -> Bool {
        up.time - time < 0.4 && hypot(up.point.x - point.x, up.point.y - point.y) < 6
    }
}

/// Bütün durum yalnız `queue` üzerinde okunur ve yazılır.
private final class DockClickWorker: @unchecked Sendable {
    static let shared = DockClickWorker()

    private struct SavedWindow: @unchecked Sendable { let element: AXUIElement; let wasFullScreen: Bool }
    private enum Action: @unchecked Sendable { case minimize([AXUIElement]), restore([SavedWindow]) }

    private let queue = DispatchQueue(label: "com.muhammed.DisplayTuner.dockClick", qos: .userInteractive)
    private struct Pending: Sendable { let click: DockClick; let pid: pid_t; let action: Action }
    private var pending: Pending?
    /// Bizim küçülttüğümüz pencereler. Dock tek pencereyi geri getirir; kalanları biz getiririz.
    private var saved: [pid_t: [SavedWindow]] = [:]
    private var generation = 0

    func mouseDown(_ click: DockClick) {
        queue.async { [self] in
            pending = nil
            // Karar basma anında verilir: Dock uygulamayı bırakma anında öne getirir.
            guard click.isPlain, let app = dockApp(at: click.point) else { return }
            let pid = app.processIdentifier
            let visible = windows(of: pid).filter { bool($0, kAXMinimizedAttribute) == false }
            if !visible.isEmpty {
                saved[pid] = nil
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, !app.isHidden else { return }
                pending = Pending(click: click, pid: pid, action: .minimize(visible))
            } else if let windows = saved[pid] {
                pending = Pending(click: click, pid: pid, action: .restore(windows))
            }
        }
    }

    func mouseUp(_ click: DockClick) {
        queue.async { [self] in
            guard let current = pending else { return }
            pending = nil
            guard current.click.isClick(endingAt: click) else { return }
            // Dock'un kendi "yeniden aç" isteği bitsin; yoksa küçülttüğümüz pencereyi hemen geri açar.
            queue.asyncAfter(deadline: .now() + 0.15) { [self] in
                switch current.action {
                case .minimize(let windows): minimize(windows, pid: current.pid)
                case .restore(let windows): restore(windows, pid: current.pid)
                }
            }
        }
    }

    private func minimize(_ windows: [AXUIElement], pid: pid_t) {
        let list = windows.map { SavedWindow(element: $0, wasFullScreen: bool($0, "AXFullScreen") == true) }
        saved[pid] = list
        for window in list where window.wasFullScreen { set(window.element, "AXFullScreen", false) }
        settle(list, minimized: true) { [self] in
            // Tam ekrandayken uygulamanın masaüstündeki diğer pencereleri listede görünmez; çıkınca onlar da küçülür.
            guard list.contains(where: \.wasFullScreen) else { return }
            let rest = self.windows(of: pid).filter { bool($0, kAXMinimizedAttribute) == false }
                .map { SavedWindow(element: $0, wasFullScreen: false) }
            guard !rest.isEmpty else { return }
            saved[pid] = list + rest
            settle(rest, minimized: true)
        }
    }

    private func restore(_ windows: [SavedWindow], pid: pid_t) {
        saved[pid] = nil
        settle(windows.reversed(), minimized: false)   // en öndeki en son açılsın
    }

    /// macOS, başka bir pencerenin küçülme ya da tam ekrandan çıkış animasyonu sürerken gelen isteği hata vermeden
    /// yok sayar; bu yüzden istek her pencere istenen duruma gelene kadar yinelenir (en çok ~5 sn).
    /// Yeni bir Dock tıklaması (`generation`) eski yinelemeyi durdurur.
    private func settle(_ windows: [SavedWindow], minimized: Bool, attempts: Int = 25, generation: Int? = nil,
                        completion: (@Sendable () -> Void)? = nil) {
        if generation == nil { self.generation += 1 }
        let current = generation ?? self.generation
        guard current == self.generation, attempts > 0 else { return }
        var remaining: [SavedWindow] = []
        for window in windows {
            guard let state = bool(window.element, kAXMinimizedAttribute) else { continue }   // pencere kapanmış
            if state != minimized {
                set(window.element, kAXMinimizedAttribute, minimized)
                remaining.append(window)
            } else if !minimized, window.wasFullScreen, bool(window.element, "AXFullScreen") == false {
                set(window.element, "AXFullScreen", true)
            }
        }
        guard !remaining.isEmpty else { completion?(); return }
        queue.asyncAfter(deadline: .now() + 0.2) { [self, remaining] in
            settle(remaining, minimized: minimized, attempts: attempts - 1, generation: current, completion: completion)
        }
    }

    // MARK: - Erişilebilirlik

    private func dockApp(at point: CGPoint) -> NSRunningApplication? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let root = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.3)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &hit) == .success, let hit,
              value(hit, kAXSubroleAttribute) as? String == "AXApplicationDockItem",
              let url = value(hit, kAXURLAttribute) as? URL else { return nil }
        let path = url.standardizedFileURL.path
        return NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL.path == path }
    }

    /// Açık normal pencereler. Küçültülmüş pencere `AXDialog` göründüğü için bu listeye girmez.
    private func windows(of pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        let all = value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        return all.filter { value($0, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole }
    }

    private func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
    }

    private func bool(_ element: AXUIElement, _ name: String) -> Bool? { value(element, name) as? Bool }

    private func set(_ element: AXUIElement, _ name: String, _ on: Bool) {
        AXUIElementSetAttributeValue(element, name as CFString, on as CFBoolean)
    }
}

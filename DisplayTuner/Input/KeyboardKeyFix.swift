//
//  KeyboardKeyFix.swift
//  DisplayTuner
//
//  Görev: PUSAT K3 Pro'da "< >" tuşu ile 1'in solundaki tuşu yer değiştirir (sadece bu klavyede).
//  Kararlar: D-172  (bkz. AGENT_BRIEF.md)
//
//  Windows (ISO) klavyede "< >" tuşu HID 0x64, 1'in solundaki tuş 0x35 gönderir; macOS bu klavyede ikisini
//  karıştırdığı için Türkçe Q'da "< >" basınca `"` yazıyordu. `hidutil --matching` eşlemesi yalnızca bu
//  klavyenin servisine uygulanır; Mac'in kendi klavyesi etkilenmez. Klavyeye hiçbir şey yazılmaz.
//  Eşleme klavye çıkarılıp takılınca ve yeniden başlatınca silinir; bu yüzden takılma bildirimiyle yeniden uygulanır.
//

import Foundation
import IOKit
import os

@MainActor
@Observable
final class KeyboardKeyFix {
    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "keyboard.isoKeyFix")
            apply()
        }
    }

    private let logger = Logger(subsystem: "com.muhammed.DisplayTuner", category: "KeyFix")
    private var notifyPort: IONotificationPortRef?
    fileprivate static weak var current: KeyboardKeyFix?

    /// HID kullanım kodları (sayfa 7): 0x64 = ISO "< >", 0x35 = 1'in solundaki tuş.
    private static let isoSection: Int64 = 0x7_0000_0064
    private static let grave: Int64 = 0x7_0000_0035

    init() {
        isEnabled = UserDefaults.standard.object(forKey: "keyboard.isoKeyFix") as? Bool ?? true
    }

    func start() {
        Self.current = self
        apply()
        watchPlugIn()
    }

    /// Ayara göre eşlemeyi kurar ya da kaldırır.
    func apply() {
        let mapping: [[String: Int64]] = isEnabled ? [
            ["HIDKeyboardModifierMappingSrc": Self.isoSection, "HIDKeyboardModifierMappingDst": Self.grave],
            ["HIDKeyboardModifierMappingSrc": Self.grave, "HIDKeyboardModifierMappingDst": Self.isoSection],
        ] : []
        let matching = "{\"VendorID\":\(K3Pro.vendorID),\"ProductID\":\(K3Pro.productID)}"
        guard let data = try? JSONSerialization.data(withJSONObject: ["UserKeyMapping": mapping]),
              let json = String(data: data, encoding: .utf8) else { return }
        let enabled = isEnabled
        let logger = logger
        Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
            process.arguments = ["property", "--matching", matching, "--set", json]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                logger.info("< > tuş düzeltmesi \(enabled ? "açık" : "kapalı", privacy: .public) (\(process.terminationStatus))")
            } catch {
                logger.error("hidutil çalışmadı: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Klavye her takıldığında eşlemeyi yeniden uygular (izin gerektirmez).
    private func watchPlugIn() {
        guard notifyPort == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .defaultMode)
        let matching = IOServiceMatching("IOHIDDevice") as NSMutableDictionary
        matching["VendorID"] = K3Pro.vendorID
        matching["ProductID"] = K3Pro.productID
        var iterator: io_iterator_t = 0
        IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, matching, keyboardPlugged, nil, &iterator)
        drain(iterator)   // ilk liste tüketilmeden bildirim gelmez
    }
}

private func drain(_ iterator: io_iterator_t) {
    var service = IOIteratorNext(iterator)
    while service != 0 {
        IOObjectRelease(service)
        service = IOIteratorNext(iterator)
    }
}

/// Takılma bildirimi (ana run loop'ta). Klavyenin olay servisi biraz sonra hazır olur; 1,5 sn beklenir.
private func keyboardPlugged(_ refcon: UnsafeMutableRawPointer?, _ iterator: io_iterator_t) {
    drain(iterator)
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
        MainActor.assumeIsolated { KeyboardKeyFix.current?.apply() }
    }
}

//
//  FinderTweaks.swift
//  DisplayTuner
//
//  Görev: Finder ayarları: simgeleri otomatik diz (silinen dosyanın yeri boş kalmasın), klasör boyutlarını
//         hesapla, durum/yol çubuğu. Ayarlar com.apple.finder tercihlerine yazılır, Finder yeniden başlatılır.
//  Kararlar: D-164  (bkz. AGENT_BRIEF.md)
//

import AppKit
import Foundation
import os

@MainActor
@Observable
final class FinderTweaks {
    enum Arrange: String, CaseIterable, Identifiable {
        case none, name, kind, dateAdded, dateModified, size, grid
        var id: String { rawValue }
        var title: String {
            switch self {
            case .none: String(localized: "Kapalı (boşluk kalır)")
            case .name: String(localized: "Ada göre")
            case .kind: String(localized: "Türe göre")
            case .dateAdded: String(localized: "Eklenme tarihine göre")
            case .dateModified: String(localized: "Değiştirilme tarihine göre")
            case .size: String(localized: "Boyuta göre")
            case .grid: String(localized: "Izgaraya hizala")
            }
        }
    }

    private static let domain = "com.apple.finder" as CFString
    private let logger = Logger(subsystem: "com.muhammed.DisplayTuner", category: "Finder")

    private(set) var arrange: Arrange = .none
    private(set) var calculateSizes = false
    private(set) var statusBar = false
    private(set) var pathBar = false
    /// Değişiklik yapıldı, Finder yeniden başlatılınca görünür.
    private(set) var needsRestart = false

    init() { reload() }

    func reload() {
        let standard = Self.dict("StandardViewSettings")
        let icon = standard["IconViewSettings"] as? [String: Any]
        arrange = Arrange(rawValue: icon?["arrangeBy"] as? String ?? "none") ?? .none
        let list = standard["ExtendedListViewSettingsV2"] as? [String: Any]
        calculateSizes = list?["calculateAllSizes"] as? Bool ?? false
        statusBar = Self.bool("ShowStatusBar")
        pathBar = Self.bool("ShowPathbar")
    }

    func setArrange(_ value: Arrange) {
        for key in ["StandardViewSettings", "FK_StandardViewSettings"] {
            Self.updateNested(key, "IconViewSettings") { $0["arrangeBy"] = value.rawValue }
        }
        arrange = value
        changed()
    }

    func setCalculateSizes(_ on: Bool) {
        for key in ["StandardViewSettings", "FK_StandardViewSettings"] {
            for sub in ["ExtendedListViewSettingsV2", "ListViewSettings"] {
                Self.updateNested(key, sub) { $0["calculateAllSizes"] = on }
            }
        }
        calculateSizes = on
        changed()
    }

    func setStatusBar(_ on: Bool) { Self.set("ShowStatusBar", on); statusBar = on; changed() }
    func setPathBar(_ on: Bool) { Self.set("ShowPathbar", on); pathBar = on; changed() }

    private func changed() {
        CFPreferencesAppSynchronize(Self.domain)
        needsRestart = true
    }

    /// Finder'ı yeniden başlatır (açık pencereler kısa süre kapanıp geri gelir).
    func restartFinder() {
        CFPreferencesAppSynchronize(Self.domain)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["Finder"]
        try? p.run()
        needsRestart = false
        logger.info("Finder yeniden başlatıldı")
    }

    /// Klasörlerin kendine özel görünüm ayarı (.DS_Store) varsa yeni varsayılan oralara uygulanmaz.
    /// Ev klasöründeki .DS_Store dosyaları silinir (Library hariç); sadece görünüm tercihleri kaybolur, dosyalar değil.
    func resetFolderViews() async -> Int {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let count = await Task.detached(priority: .utility) { Self.removeDSStores(under: home) }.value
        logger.info(".DS_Store silindi: \(count)")
        needsRestart = true
        return count
    }

    private nonisolated static func removeDSStores(under home: URL) -> Int {
        var removed = 0
        let skip: Set<String> = ["Library", ".Trash"]
        guard let e = FileManager.default.enumerator(at: home, includingPropertiesForKeys: [.isDirectoryKey],
                                                     options: [.skipsPackageDescendants]) else { return 0 }
        while let url = e.nextObject() as? URL {
            if url.deletingLastPathComponent() == home, skip.contains(url.lastPathComponent) { e.skipDescendants(); continue }
            if url.lastPathComponent == ".DS_Store", (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    // MARK: CFPreferences

    private static func dict(_ key: String) -> [String: Any] {
        CFPreferencesCopyAppValue(key as CFString, domain) as? [String: Any] ?? [:]
    }

    private static func bool(_ key: String) -> Bool {
        CFPreferencesCopyAppValue(key as CFString, domain) as? Bool ?? false
    }

    private static func set(_ key: String, _ value: Any) {
        CFPreferencesSetAppValue(key as CFString, value as CFPropertyList, domain)
    }

    private static func updateNested(_ key: String, _ sub: String, _ change: (inout [String: Any]) -> Void) {
        var top = dict(key)
        var inner = top[sub] as? [String: Any] ?? [:]
        change(&inner)
        top[sub] = inner
        set(key, top)
    }
}

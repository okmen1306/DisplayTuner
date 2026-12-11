//
//  NewFileService.swift
//  DisplayTuner
//
//  Görev: Finder eklentisinden gelen "Yeni Metin Belgesi" isteğini karşılar ve eklentiyi açıp kapatır (D-165).
//

import AppKit
import Foundation
import os

@MainActor
@Observable
final class NewFileService {
    nonisolated static let extensionID = "com.muhammed.DisplayTuner.FinderExtension"
    private static let notification = Notification.Name("com.muhammed.DisplayTuner.newTextDocument")
    private let logger = Logger(subsystem: "com.muhammed.DisplayTuner", category: "NewFile")

    private(set) var isEnabled = false

    func start() {
        DistributedNotificationCenter.default().addObserver(forName: Self.notification, object: nil, queue: .main) { [weak self] note in
            guard let path = note.object as? String else { return }
            MainActor.assumeIsolated { self?.createTextDocument(in: URL(fileURLWithPath: path)) }
        }
        refreshState()
        removeDuplicateExtension()
    }

    /// D-173: Güncellemeden sonra eklentinin iki kopyası birden çalışabiliyordu (kurulumda aynı saniyede iki süreç);
    /// Finder ikisinden de menü aldığı için sağ tıkta iki "Yeni Metin Belgesi" çıkıyordu. Açılışta bir kez kontrol
    /// edilir: birden fazla kopya varsa hepsi kapatılır ve eklenti yeniden yüklenir, Finder tek kopya açar.
    private func removeDuplicateExtension() {
        let logger = logger
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(8))
            let binary = "DisplayTunerFinder.appex/Contents/MacOS/DisplayTunerFinder"
            let count = Self.run("/usr/bin/pgrep", ["-f", binary]).split(separator: "\n").count
            guard count > 1 else { return }
            logger.info("Finder eklentisinin \(count) kopyası çalışıyordu; tek kopyaya indiriliyor")
            Self.run("/usr/bin/pkill", ["-f", binary])
            guard Self.pluginkit(["-m", "-i", Self.extensionID]).trimmingCharacters(in: .whitespaces).hasPrefix("+") else { return }
            try? await Task.sleep(for: .seconds(1))
            Self.pluginkit(["-e", "ignore", "-i", Self.extensionID])
            try? await Task.sleep(for: .seconds(2))
            Self.pluginkit(["-e", "use", "-i", Self.extensionID])
        }
    }

    /// "Adsız.txt", "Adsız 2.txt"… oluşturur ve Finder'da seçer.
    func createTextDocument(in folder: URL) {
        let base = String(localized: "Adsız")
        let fm = FileManager.default
        var url = folder.appendingPathComponent("\(base).txt")
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(n).txt")
            n += 1
        }
        guard fm.createFile(atPath: url.path, contents: Data()) else {
            logger.error("Dosya oluşturulamadı: \(url.path, privacy: .public)")
            NSSound.beep()
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        logger.info("Yeni metin belgesi: \(url.path, privacy: .public)")
    }

    // MARK: Eklentiyi aç / kapat (pluginkit)

    func setEnabled(_ on: Bool) {
        Self.pluginkit(["-e", on ? "use" : "ignore", "-i", Self.extensionID])
        if on {
            // Finder eklentiyi hemen yüklesin.
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            p.arguments = ["Finder"]
            try? p.run()
        }
        Task { try? await Task.sleep(for: .seconds(1)); refreshState() }
    }

    func refreshState() {
        let output = Self.pluginkit(["-m", "-i", Self.extensionID])
        isEnabled = output.trimmingCharacters(in: .whitespaces).hasPrefix("+")
    }

    @discardableResult
    private nonisolated static func pluginkit(_ args: [String]) -> String {
        run("/usr/bin/pluginkit", args)
    }

    @discardableResult
    private nonisolated static func run(_ tool: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

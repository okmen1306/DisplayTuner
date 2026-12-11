//
//  DiskScannerTests.swift
//  DisplayTunerTests
//
//  Görev: Disk taramasının bellekte sınırlı kaldığını ve artımlı taramanın alt klasörleri baştan taramadığını doğrular.
//  Kararlar: D-171  (bkz. AGENT_BRIEF.md)
//

import Foundation
import Testing
@testable import DisplayTuner

struct DiskScannerTests {
    /// a/b/c/d/e zinciri, her klasörde 5000 baytlık bir dosya.
    private func makeTree() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dt-scan-\(UUID().uuidString)", isDirectory: true)
        var dir = root
        for name in ["a", "b", "c", "d", "e"] {
            dir = dir.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(count: 5000).write(to: dir.appendingPathComponent("file.bin"))
        }
        return root
    }

    private func count(_ node: DiskNode) -> Int { 1 + node.children.reduce(0) { $0 + count($1) } }

    private func find(_ node: DiskNode, _ name: String) -> DiskNode? {
        if node.name == name { return node }
        for child in node.children { if let hit = find(child, name) { return hit } }
        return nil
    }

    @Test func derinlikSiniriAgaciKeser() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }

        let full = DiskScanner.scan(root, progress: ScanProgress(), levels: 10)
        let limited = DiskScanner.scan(root, progress: ScanProgress(), levels: 2)

        // Boyut derinlik sınırından etkilenmez.
        #expect(full.size > 0)
        #expect(limited.size == full.size)
        // Kök + a + (a/file, b): b'nin alt öğeleri saklanmaz ama boyutu tamdır.
        #expect(count(limited) < count(full))
        let b = try #require(find(limited, "b"))
        #expect(b.isTruncated)
        #expect(b.children.isEmpty)
        #expect(b.size == find(full, "b")?.size)
        #expect(find(limited, "c") == nil)
        #expect(find(full, "e")?.isTruncated == false)
    }

    @Test func yalnizBoyutTaramasiDugumSaklamaz() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }

        let full = DiskScanner.scan(root, progress: ScanProgress(), levels: 10)
        let sizeOnly = DiskScanner.scan(root, progress: ScanProgress(), levels: 0)
        #expect(sizeOnly.children.isEmpty)
        #expect(sizeOnly.size == full.size)
    }

    @Test func artimliTaramaBilinenKlasoruYenidenTaramaz() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a", isDirectory: true)

        let tree = DiskScanner.scan(a, progress: ScanProgress(), levels: 10)
        let oldB = try #require(tree.children.first { $0.name == "b" })
        let oldSize = tree.size

        // a'nın doğrudan içine yeni dosya; b'nin içi değişmedi.
        try Data(count: 50_000).write(to: a.appendingPathComponent("new.bin"))
        let progress = ScanProgress()
        let fresh = DiskScanner.scan(a, progress: progress, levels: 10, known: ["b": oldB.size])

        // b taranmadı: yalnız a'nın iki dosyası sayıldı, b yer tutucu olarak geldi.
        #expect(progress.files == 2)
        let stub = try #require(fresh.children.first { $0.name == "b" })
        #expect(stub.isStub)
        #expect(stub.size == oldB.size)

        fresh.adopt(["b": oldB])
        tree.replace(with: fresh)
        #expect(tree.children.contains { $0 === oldB })
        #expect(oldB.parent === tree)
        #expect(oldB.children.isEmpty == false)   // alt ağaç korundu
        #expect(tree.size > oldSize)
    }

    @Test func boyutDegisikligiUstlereYansir() throws {
        let leaf = DiskNode(name: "leaf", url: nil, isDirectory: true, size: 100)
        let mid = DiskNode(name: "mid", url: nil, isDirectory: true, size: 100, children: [leaf])
        let top = DiskNode(name: "top", url: nil, isDirectory: true, size: 100, children: [mid])
        leaf.setSize(250)
        #expect(mid.size == 250)
        #expect(top.size == 250)
        #expect(leaf.top === top)
    }
}

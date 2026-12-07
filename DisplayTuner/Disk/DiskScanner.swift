//
//  DiskScanner.swift
//  DisplayTuner
//
//  Görev: Klasör boyutlarını tarar (disk yönetimi sayfası için ağaç). Arka planda, iptal edilebilir.
//  Kararlar: D-167  (bkz. AGENT_BRIEF.md)
//
//  Her klasörde en büyük 30 öğe ayrı tutulur, kalanlar "Diğer" düğümünde toplanır (bellek sınırlı kalsın).
//  Uygulama paketleri (.app vb.) tek öğe sayılır; sembolik bağlantılar izlenmez.
//

import Foundation

final class DiskNode: Identifiable, @unchecked Sendable {
    let id = UUID()
    let name: String
    let url: URL?
    let isDirectory: Bool
    let isOther: Bool
    var size: Int64
    var children: [DiskNode]
    weak var parent: DiskNode?

    init(name: String, url: URL?, isDirectory: Bool, isOther: Bool = false, size: Int64 = 0, children: [DiskNode] = []) {
        self.name = name
        self.url = url
        self.isDirectory = isDirectory
        self.isOther = isOther
        self.size = size
        self.children = children
        for child in children { child.parent = self }
    }

    var path: [DiskNode] {
        var list: [DiskNode] = [self]
        var p = parent
        while let node = p { list.insert(node, at: 0); p = node.parent }
        return list
    }
}

/// Tarama ilerlemesi (ana iş parçacığı dışından güncellenir).
final class ScanProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var _files = 0
    private var _bytes: Int64 = 0
    private var _current = ""
    private var _cancelled = false

    var files: Int { lock.withLock { _files } }
    var bytes: Int64 { lock.withLock { _bytes } }
    var current: String { lock.withLock { _current } }
    var isCancelled: Bool { lock.withLock { _cancelled } }

    func cancel() { lock.withLock { _cancelled = true } }
    func add(files: Int, bytes: Int64) { lock.withLock { _files += files; _bytes += bytes } }
    func set(current: String) { lock.withLock { _current = current } }
}

enum DiskScanner {
    static let keep = 30
    private static let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey,
                                                 .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]

    static func scan(_ root: URL, progress: ScanProgress) -> DiskNode {
        let node = scanDirectory(root, name: root.lastPathComponent.isEmpty ? root.path : root.lastPathComponent,
                                 depth: 0, progress: progress, storeChildren: true)
        return node
    }

    private static func scanDirectory(_ url: URL, name: String, depth: Int, progress: ScanProgress, storeChildren: Bool) -> DiskNode {
        if depth < 3 { progress.set(current: url.path) }
        let fm = FileManager.default
        guard !progress.isCancelled,
              let items = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: []) else {
            return DiskNode(name: name, url: url, isDirectory: true)
        }
        var children: [DiskNode] = []
        var total: Int64 = 0
        var fileCount = 0
        var fileBytes: Int64 = 0
        for item in items {
            if progress.isCancelled { break }
            guard let v = try? item.resourceValues(forKeys: Set(keys)) else { continue }
            if v.isSymbolicLink == true { continue }
            if v.isDirectory == true {
                let isPackage = v.isPackage == true
                let child = scanDirectory(item, name: item.lastPathComponent, depth: depth + 1, progress: progress,
                                          storeChildren: storeChildren && !isPackage)
                if isPackage { child.children = [] }
                total += child.size
                if storeChildren { children.append(child) }
            } else {
                let size = Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
                total += size
                fileCount += 1
                fileBytes += size
                if storeChildren { children.append(DiskNode(name: item.lastPathComponent, url: item, isDirectory: false, size: size)) }
            }
        }
        progress.add(files: fileCount, bytes: fileBytes)
        children.sort { $0.size > $1.size }
        if children.count > keep {
            let rest = children[keep...]
            let other = DiskNode(name: String(localized: "Diğer (\(rest.count) öğe)"), url: nil, isDirectory: false, isOther: true,
                                 size: rest.reduce(0) { $0 + $1.size })
            children = Array(children.prefix(keep)) + [other]
        }
        return DiskNode(name: name, url: url, isDirectory: true, size: total, children: children.filter { $0.size > 0 })
    }

    /// Diskin toplam / kullanılabilir alanı.
    static func volume(for url: URL = URL(fileURLWithPath: "/")) -> (total: Int64, available: Int64, name: String)? {
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                                                        .volumeLocalizedNameKey]),
              let total = v.volumeTotalCapacity else { return nil }
        return (Int64(total), v.volumeAvailableCapacityForImportantUsage ?? 0, v.volumeLocalizedName ?? "Macintosh HD")
    }
}

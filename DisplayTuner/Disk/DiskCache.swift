//
//  DiskCache.swift
//  DisplayTuner
//
//  Görev: Disk taramasını hatırlamak ve canlı tutmak (D-168).
//  - Son tarama diske kaydedilir; Disk sayfası açılınca beklemeden gelir.
//  - FSEvents ile dosya değişiklikleri izlenir; sadece değişen klasör yeniden taranır, üstlerin boyutu güncellenir.
//

import CoreServices
import Foundation

/// Diske kaydedilen kısa biçim (anahtarlar kısa tutuldu, dosya küçük olsun).
struct CachedDiskNode: Codable, Sendable {
    var n: String          // ad
    var p: String?         // yol (Diğer düğümünde yok)
    var d: Bool            // klasör mü
    var o: Bool?           // "Diğer" mi
    var s: Int64           // boyut
    var t: Bool?           // alt öğeleri saklanmadı (D-171)
    var k: Bool?           // paket (tek öğe sayılan klasör)
    var c: [CachedDiskNode]?

    init(_ node: DiskNode, depth: Int) {
        n = node.name
        p = node.url?.path
        d = node.isDirectory
        o = node.isOther ? true : nil
        s = node.size
        k = node.isPackage ? true : nil
        let cut = depth <= 0 && !node.children.isEmpty
        t = node.isTruncated || cut ? true : nil
        c = cut || node.children.isEmpty ? nil : node.children.map { CachedDiskNode($0, depth: depth - 1) }
    }

    func node() -> DiskNode {
        let node = DiskNode(name: n, url: p.map { URL(fileURLWithPath: $0, isDirectory: d) }, isDirectory: d, isOther: o ?? false,
                            size: s, children: (c ?? []).map { $0.node() })
        node.isTruncated = t ?? false
        node.isPackage = k ?? false
        return node
    }
}

struct DiskCacheFile: Codable, Sendable {
    var rootPath: String
    var date: Date
    var tree: CachedDiskNode
}

enum DiskCache {
    /// Kaydedilecek derinlik (grafik 3 katman çiziyor; içine girildikçe daha derini gerekir).
    static let depth = 9

    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DisplayTuner", isDirectory: true)
    }

    static var url: URL {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("disk-cache.json")
    }

    /// Ağacın kaydedilecek kopyası. Ağaç ana iş parçacığında değiştiği için kopya da orada alınır (D-171).
    static func snapshot(_ root: DiskNode, rootPath: String) -> DiskCacheFile {
        DiskCacheFile(rootPath: rootPath, date: .now, tree: CachedDiskNode(root, depth: depth))
    }

    static func save(_ file: DiskCacheFile) {
        guard let data = try? JSONEncoder().encode(file) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func load() -> (DiskNode, String, Date)? {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(DiskCacheFile.self, from: data) else { return nil }
        return (file.tree.node(), file.rootPath, file.date)
    }
}

/// FSEvents ile bir klasörü izler; değişen klasör yollarını toplu bildirir. İkinci değer: olaylar birleştirildiği
/// için bir klasörün bütün alt ağacının yeniden taranması gerekiyor mu (`MustScanSubDirs`).
final class FolderWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let handler: @Sendable ([String], Bool) -> Void
    private let queue = DispatchQueue(label: "com.muhammed.DisplayTuner.fsevents", qos: .utility)

    init(path: String, latency: TimeInterval = 3, handler: @escaping @Sendable ([String], Bool) -> Void) {
        self.handler = handler
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let array = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            let deep = (0..<count).contains { flags[$0] & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0 }
            watcher.handler(Array(array.prefix(count)), deep)
        }
        stream = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, [path] as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
        }
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit { stop() }
}

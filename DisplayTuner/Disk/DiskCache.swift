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
struct CachedDiskNode: Codable {
    var n: String          // ad
    var p: String?         // yol (Diğer düğümünde yok)
    var d: Bool            // klasör mü
    var o: Bool?           // "Diğer" mi
    var s: Int64           // boyut
    var c: [CachedDiskNode]?

    init(_ node: DiskNode, depth: Int) {
        n = node.name
        p = node.url?.path
        d = node.isDirectory
        o = node.isOther ? true : nil
        s = node.size
        c = depth > 0 && !node.children.isEmpty ? node.children.map { CachedDiskNode($0, depth: depth - 1) } : nil
    }

    func node() -> DiskNode {
        DiskNode(name: n, url: p.map { URL(fileURLWithPath: $0, isDirectory: d) }, isDirectory: d, isOther: o ?? false,
                 size: s, children: (c ?? []).map { $0.node() })
    }
}

struct DiskCacheFile: Codable {
    var rootPath: String
    var date: Date
    var tree: CachedDiskNode
}

enum DiskCache {
    /// Kaydedilecek derinlik (grafik 3 katman çiziyor; içine girildikçe daha derini gerekir).
    static let depth = 9

    static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DisplayTuner", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("disk-cache.json")
    }

    static func save(_ root: DiskNode, rootPath: String) {
        let file = DiskCacheFile(rootPath: rootPath, date: .now, tree: CachedDiskNode(root, depth: depth))
        guard let data = try? JSONEncoder().encode(file) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func load() -> (DiskNode, String, Date)? {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(DiskCacheFile.self, from: data) else { return nil }
        return (file.tree.node(), file.rootPath, file.date)
    }
}

/// FSEvents ile bir klasörü izler; değişen klasör yollarını toplu bildirir.
final class FolderWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let handler: @Sendable ([String]) -> Void
    private let queue = DispatchQueue(label: "com.muhammed.DisplayTuner.fsevents", qos: .utility)

    init(path: String, latency: TimeInterval = 3, handler: @escaping @Sendable ([String]) -> Void) {
        self.handler = handler
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let array = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            watcher.handler(Array(array.prefix(count)))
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

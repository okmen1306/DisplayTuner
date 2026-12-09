//
//  DiskScanner.swift
//  DisplayTuner
//
//  Görev: Klasör boyutlarını tarar (disk yönetimi sayfası için ağaç). Arka planda, iptal edilebilir.
//  Kararlar: D-167, D-168  (bkz. AGENT_BRIEF.md)
//
//  D-168: Hızlı yol — `getattrlistbulk` ile bir klasördeki bütün öğelerin adı, türü ve diskte kapladığı alan
//  tek çağrıda okunur (dosya başına sistem çağrısı yok) ve üst seviyedeki klasörler paralel taranır.
//  Her klasörde en büyük 30 öğe ayrı tutulur, kalanlar "Diğer" düğümünde toplanır (bellek sınırlı kalsın).
//  Uygulama paketleri (.app vb.) tek öğe sayılır; sembolik bağlantılar izlenmez.
//

import Darwin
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

    /// Bu düğümü yeni taranmış haliyle değiştirir ve üstlerin boyutunu günceller (D-168, artımlı güncelleme).
    func replace(with fresh: DiskNode) {
        let delta = fresh.size - size
        size = fresh.size
        var old = fresh.children
        swap(&old, &children)
        Self.releaseInBackground(&old)
        for child in children { child.parent = self }
        var p = parent
        while let node = p {
            node.size += delta
            node.children.sort { $0.size > $1.size }
            p = node.parent
        }
    }

    /// D-170: Eski alt ağacı arka planda bırakır. Ev klasörü gibi büyük ağaçlarda milyonlarca düğümü ana iş
    /// parçacığında silmek uygulamayı dakikalarca kilitliyor, ters kaydırma da bu yüzden çalışmıyordu.
    static func releaseInBackground(_ nodes: inout [DiskNode]) {
        guard !nodes.isEmpty else { return }
        let box = Unmanaged.passRetained(NodeBox(nodes))
        nodes = []
        DispatchQueue.global(qos: .background).async { box.release() }
    }

    private final class NodeBox: @unchecked Sendable {
        let nodes: [DiskNode]
        init(_ nodes: [DiskNode]) { self.nodes = nodes }
    }

    /// Ağaçta yola göre en derin düğüm (yoksa en yakın ata).
    func deepest(for path: String) -> DiskNode {
        var node = self
        while let next = node.children.first(where: { child in
            guard child.isDirectory, let p = child.url?.path else { return false }
            return path == p || path.hasPrefix(p + "/")
        }) { node = next }
        return node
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
    /// Bu derinliğe kadar alt klasörler paralel taranır.
    private static let parallelDepth = 2
    private static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "kext", "appex", "xpc", "photoslibrary", "musiclibrary",
        "tvlibrary", "photolibrary", "fcpbundle", "logicx", "band", "xcarchive", "pkg", "mpkg", "rtfd", "pages",
        "numbers", "key", "playground", "xcodeproj", "xcworkspace", "sparsebundle", "dmgpart", "lpdf", "imovielibrary",
    ]

    static func scan(_ root: URL, progress: ScanProgress) -> DiskNode {
        let name = root.lastPathComponent.isEmpty ? root.path : root.lastPathComponent
        return scanDirectory(root.path, name: name, depth: 0, progress: progress, storeChildren: true)
    }

    // MARK: Hızlı klasör okuma

    private struct Entry { let name: String; let isDirectory: Bool; let isLink: Bool; let size: Int64 }

    /// Bir klasörün doğrudan içeriği, tek `getattrlistbulk` döngüsüyle.
    private static func listDirectory(_ path: String) -> [Entry]? {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var attrs = attrlist()
        attrs.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attrs.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE)
        attrs.fileattr = attrgroup_t(ATTR_FILE_ALLOCSIZE)

        let bufferSize = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        defer { buffer.deallocate() }
        var entries: [Entry] = []
        while true {
            let count = getattrlistbulk(fd, &attrs, buffer, bufferSize, UInt64(FSOPT_PACK_INVAL_ATTRS))
            if count <= 0 { break }
            var entry = buffer
            for _ in 0..<count {
                let length = Int(entry.load(as: UInt32.self))
                var field = entry + MemoryLayout<UInt32>.size
                let returned = field.load(as: attribute_set_t.self)
                field += MemoryLayout<attribute_set_t>.size
                // ATTR_CMN_NAME: attrreference (offset, length), offset bu alanın başına göre.
                var name = ""
                if returned.commonattr & attrgroup_t(ATTR_CMN_NAME) != 0 {
                    let ref = field.load(as: attrreference_t.self)
                    name = String(cString: (field + Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
                }
                field += MemoryLayout<attrreference_t>.size
                var type: UInt32 = 0
                if returned.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 { type = field.load(as: UInt32.self) }
                field += MemoryLayout<fsobj_type_t>.size
                var size: Int64 = 0
                if returned.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 {
                    size = field.loadUnaligned(as: off_t.self)
                }
                entries.append(Entry(name: name, isDirectory: type == VDIR.rawValue, isLink: type == VLNK.rawValue, size: size))
                entry += length
            }
        }
        return entries
    }

    // MARK: Ağaç

    private static func scanDirectory(_ path: String, name: String, depth: Int, progress: ScanProgress, storeChildren: Bool) -> DiskNode {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        if depth < 3 { progress.set(current: path) }
        guard !progress.isCancelled, let entries = listDirectory(path) else {
            return DiskNode(name: name, url: url, isDirectory: true)
        }
        var files: [DiskNode] = []
        var dirs: [(String, String, Bool)] = []   // (yol, ad, paket mi)
        var fileCount = 0
        var fileBytes: Int64 = 0
        for e in entries where !e.isLink {
            if e.isDirectory {
                let ext = (e.name as NSString).pathExtension.lowercased()
                dirs.append(((path as NSString).appendingPathComponent(e.name), e.name, packageExtensions.contains(ext)))
            } else {
                fileCount += 1
                fileBytes += e.size
                if storeChildren {
                    files.append(DiskNode(name: e.name, url: url.appendingPathComponent(e.name), isDirectory: false, size: e.size))
                }
            }
        }
        progress.add(files: fileCount, bytes: fileBytes)

        var dirNodes = [DiskNode?](repeating: nil, count: dirs.count)
        let work = { (i: Int) in
            let (p, n, isPackage) = dirs[i]
            let child = scanDirectory(p, name: n, depth: depth + 1, progress: progress, storeChildren: storeChildren && !isPackage)
            if isPackage { child.children = [] }
            dirNodes[i] = child
        }
        if depth < parallelDepth, dirs.count > 1 {
            // Paralel: her indeks yalnız kendi yuvasına yazar.
            dirNodes.withUnsafeMutableBufferPointer { slots in
                nonisolated(unsafe) let slots = slots
                DispatchQueue.concurrentPerform(iterations: dirs.count) { i in
                    let (p, n, isPackage) = dirs[i]
                    let child = scanDirectory(p, name: n, depth: depth + 1, progress: progress, storeChildren: storeChildren && !isPackage)
                    if isPackage { child.children = [] }
                    slots[i] = child
                }
            }
        } else {
            for i in dirs.indices { work(i) }
        }

        let subdirs = dirNodes.compactMap { $0 }
        let total = fileBytes + subdirs.reduce(0) { $0 + $1.size }
        guard storeChildren else { return DiskNode(name: name, url: url, isDirectory: true, size: total) }
        var children = files + subdirs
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

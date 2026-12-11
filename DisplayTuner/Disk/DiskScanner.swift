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
//  D-171: Ağaç bellekte sınırlıdır. Tarama kökünden itibaren yalnız `storeLevels` katman saklanır; daha derindeki
//  klasörlerin sadece boyutu tutulur (`isTruncated`) ve kullanıcı içine girince o klasör taranır. Önceden bütün
//  klasörler saklanıyordu; ev klasöründe bu milyonlarca düğüm (GB'larca bellek) demekti.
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
    /// D-171: Alt öğeleri saklanmadı (derinlik sınırı); içine girilince taranır.
    var isTruncated = false
    /// Uygulama paketi gibi tek öğe sayılan klasör (alt öğeleri bilerek saklanmaz).
    var isPackage = false
    /// D-171: Artımlı taramada yeniden taranmayan alt klasörün yer tutucusu (ağaçtaki eski düğümle değiştirilir).
    var isStub = false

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

    /// Ağacın kökü (düğüm ağaçtan koptuysa kendisi ya da kopan parçanın tepesi).
    var top: DiskNode {
        var node = self
        while let p = node.parent { node = p }
        return node
    }

    /// Bu düğümü yeni taranmış haliyle değiştirir ve üstlerin boyutunu günceller (D-168, artımlı güncelleme).
    func replace(with fresh: DiskNode) {
        var old = fresh.children
        swap(&old, &children)
        Self.releaseInBackground(&old)
        for child in children { child.parent = self }
        isTruncated = fresh.isTruncated
        setSize(fresh.size)
    }

    /// Boyutu değiştirir ve farkı üstlere yansıtır.
    func setSize(_ newSize: Int64) {
        let delta = newSize - size
        size = newSize
        guard delta != 0 else { return }
        var p = parent
        while let node = p {
            node.size += delta
            node.children.sort { $0.size > $1.size }
            p = node.parent
        }
    }

    /// D-171: Artımlı taramanın yer tutucularını ağaçtaki eski düğümlerle değiştirir (alt ağaçları korunur).
    func adopt(_ kept: [String: DiskNode]) {
        children = children.map { child in
            guard child.isStub else { return child }
            if let old = kept[child.name] { return old }
            child.isStub = false
            child.isTruncated = true
            return child
        }
    }

    /// D-170: Eski alt ağacı arka planda bırakır. Ev klasörü gibi büyük ağaçlarda milyonlarca düğümü ana iş
    /// parçacığında silmek uygulamayı dakikalarca kilitliyor, ters kaydırma da bu yüzden çalışmıyordu.
    static func releaseInBackground(_ nodes: inout [DiskNode]) {
        guard !nodes.isEmpty else { return }
        let box = Unmanaged.passRetained(NodeBox(nodes))
        nodes = []
        // .background değil: makine yüklüyken o kuyruk hiç sıra bulamıyor, silinecek ağaçlar birikiyordu (D-171).
        DispatchQueue.global(qos: .utility).async { box.release() }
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
    /// D-171: Tarama kökünün altında alt öğeleri saklanan katman sayısı (grafik 3 katman çizer).
    static let storeLevels = 6
    /// Bu derinliğe kadar alt klasörler paralel taranır.
    private static let parallelDepth = 2
    private static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "kext", "appex", "xpc", "photoslibrary", "musiclibrary",
        "tvlibrary", "photolibrary", "fcpbundle", "logicx", "band", "xcarchive", "pkg", "mpkg", "rtfd", "pages",
        "numbers", "key", "playground", "xcodeproj", "xcworkspace", "sparsebundle", "dmgpart", "lpdf", "imovielibrary",
    ]

    /// - Parameters:
    ///   - levels: Kökün altında saklanacak katman sayısı; 0 ise yalnız toplam boyut hesaplanır.
    ///   - known: Kökün doğrudan alt klasörlerinden yeniden taranmayacak olanlar (ad → bilinen boyut). FSEvents
    ///     değişen klasörü bildirir; alt klasörlerin kendi değişiklikleri ayrı bildirildiği için baştan taranmaz.
    static func scan(_ root: URL, progress: ScanProgress, levels: Int = storeLevels, known: [String: Int64] = [:]) -> DiskNode {
        let name = root.lastPathComponent.isEmpty ? root.path : root.lastPathComponent
        return scanDirectory(root.path, name: name, depth: 0, progress: progress, levels: levels, known: known)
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

    private static func scanDirectory(_ path: String, name: String, depth: Int, progress: ScanProgress, levels: Int,
                                      known: [String: Int64] = [:]) -> DiskNode {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let store = levels > 0
        if depth < 3 { progress.set(current: path) }
        guard !progress.isCancelled, let entries = listDirectory(path) else {
            return DiskNode(name: name, url: url, isDirectory: true)
        }
        var files: [(name: String, size: Int64)] = []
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
                if store { files.append((e.name, e.size)) }
            }
        }
        progress.add(files: fileCount, bytes: fileBytes)

        let dirList = dirs
        let scanChild: @Sendable (Int) -> DiskNode = { i in
            let (p, n, isPackage) = dirList[i]
            if let size = known[n] {
                let stub = DiskNode(name: n, url: URL(fileURLWithPath: p, isDirectory: true), isDirectory: true, size: size)
                stub.isStub = true
                return stub
            }
            let childLevels = isPackage ? 0 : max(levels - 1, 0)
            let child = scanDirectory(p, name: n, depth: depth + 1, progress: progress, levels: childLevels)
            child.isPackage = isPackage
            if isPackage { child.children = [] }
            if store, !isPackage, childLevels == 0, child.size > 0 { child.isTruncated = true }
            return child
        }
        var dirNodes = [DiskNode?](repeating: nil, count: dirs.count)
        if depth < parallelDepth, dirs.count > 1 {
            // Paralel: her indeks yalnız kendi yuvasına yazar.
            dirNodes.withUnsafeMutableBufferPointer { slots in
                nonisolated(unsafe) let slots = slots
                DispatchQueue.concurrentPerform(iterations: dirs.count) { i in slots[i] = scanChild(i) }
            }
        } else {
            for i in dirs.indices { dirNodes[i] = scanChild(i) }
        }

        let subdirs = dirNodes.compactMap { $0 }
        let total = fileBytes + subdirs.reduce(0) { $0 + $1.size }
        guard store else { return DiskNode(name: name, url: url, isDirectory: true, size: total) }
        // D-171: Düğüm yalnız listeye girebilecek dosyalar için oluşturulur (en büyük `keep` tanesi); eskiden her
        // dosya için bir düğüm + URL oluşturulup çoğu hemen atılıyordu.
        files.sort { $0.size > $1.size }
        let droppedFiles = files.dropFirst(keep)
        var children = files.prefix(keep).map {
            DiskNode(name: $0.name, url: url.appendingPathComponent($0.name), isDirectory: false, size: $0.size)
        } + subdirs
        children.sort { $0.size > $1.size }
        var restCount = droppedFiles.count
        var restSize = droppedFiles.reduce(Int64(0)) { $0 + $1.size }
        if children.count > keep {
            let rest = children[keep...]
            restCount += rest.count
            restSize += rest.reduce(0) { $0 + $1.size }
            children = Array(children.prefix(keep))
        }
        if restCount > 0 {
            children.append(DiskNode(name: String(localized: "Diğer (\(restCount) öğe)"), url: nil, isDirectory: false, isOther: true,
                                     size: restSize))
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

//
//  DiskPage.swift
//  DisplayTuner
//
//  Görev: Grafikli disk yönetimi: disk doluluk halkası, DaisyDisk tarzı katmanlı halka (sunburst),
//         en büyük öğeler listesi, Finder'da göster / Çöp Kutusu'na taşı.
//  Kararlar: D-167  (bkz. AGENT_BRIEF.md)
//

import AppKit
import SwiftUI

@MainActor
@Observable
final class DiskModel {
    private(set) var root: DiskNode?
    private(set) var focus: DiskNode?
    private(set) var isScanning = false
    private(set) var scannedFiles = 0
    private(set) var scannedBytes: Int64 = 0
    private(set) var currentPath = ""
    private(set) var volume: (total: Int64, available: Int64, name: String)?
    /// Ağaç değişince artar (çizimi yenilemek için).
    private(set) var revision = 0
    private var progress: ScanProgress?
    /// Taranan kök yol ve zamanı (D-168).
    private(set) var rootPath: String?
    private(set) var lastScan: Date?
    /// Arka planda sessiz güncelleme sürüyor.
    private(set) var isRefreshing = false

    // D-171: Arka plan işleri yalnız Disk sayfası görünürken çalışır; aynı anda tek tarama yürür.
    /// Disk sayfası ekranda mı.
    private(set) var isActive = false
    private var isLoading = false
    private var watcher: FolderWatcher?
    private var pendingPaths: Set<String> = []
    private var flushTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var refreshProgress: ScanProgress?
    private var flushProgress: ScanProgress?
    private var expandProgress: ScanProgress?
    /// Klasör yolu → en erken yeniden tarama zamanı (pahalı taramalar daha seyrek yinelenir).
    private var nextAllowed: [String: Date] = [:]
    /// Olaylar kaçtı ya da birleştirildi; ağacın tamamı tazelenmeli.
    private var needsFullRefresh = false
    private var lastFullRefresh: Date?
    /// Ağaç bellekten bırakılınca odak buradan geri kurulur.
    private var savedFocusPath: String?

    /// Sayfa kapandıktan bu kadar sonra ağaç bellekten bırakılır (önbellekten anında geri gelir).
    private static let idleUnload: Duration = .seconds(120)
    private static let maxPending = 4096

    init() {
        volume = DiskScanner.volume()
    }

    // MARK: Görünürlük (D-171)

    /// Disk sayfası görünür / gizli. Gizliyken izleme ve taramalar durur; bir süre sonra ağaç da bırakılır.
    /// Eskiden uygulama açılır açılmaz ev klasörü izlenip sürekli yeniden taranıyordu (bellek ve işlemci sızıntısı).
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            idleTask?.cancel()
            idleTask = nil
            volume = DiskScanner.volume()
            if root == nil {
                loadCache()
            } else if let rootPath {
                startWatching(rootPath)
                refreshIfStale()
            }
        } else {
            stopBackgroundWork()
            scheduleIdleUnload()
        }
    }

    private func loadCache() {
        guard !isLoading, !isScanning else { return }
        isLoading = true
        Task {
            let loaded = await Task.detached(priority: .utility) { DiskCache.load() }.value
            isLoading = false
            guard let (node, path, date) = loaded, root == nil, !isScanning else { return }
            root = node
            rootPath = path
            lastScan = date
            revision += 1
            guard isActive else {
                focus = node
                scheduleIdleUnload()
                return
            }
            startWatching(path)
            restoreFocus(savedFocusPath)
            refreshIfStale()
        }
    }

    private func stopBackgroundWork() {
        watcher?.stop()
        watcher = nil
        flushTask?.cancel()
        flushTask = nil
        pendingPaths.removeAll()
        nextAllowed.removeAll()
        for progress in [refreshProgress, flushProgress, expandProgress] { progress?.cancel() }
        refreshProgress = nil
        flushProgress = nil
        expandProgress = nil
        isRefreshing = false
    }

    private func scheduleIdleUnload() {
        idleTask?.cancel()
        idleTask = Task {
            try? await Task.sleep(for: Self.idleUnload)
            guard !Task.isCancelled, !isActive else { return }
            // Kullanıcının başlattığı tarama sürüyorsa bitmesini bekle.
            guard !isScanning else { scheduleIdleUnload(); return }
            unload()
        }
    }

    /// Ağacı bellekten bırakır; sayfa yeniden açılınca önbellekten yüklenir.
    private func unload() {
        guard let root else { return }
        if let rootPath, saveTask != nil {
            saveTask?.cancel()
            saveTask = nil
            let file = DiskCache.snapshot(root, rootPath: rootPath)
            Task.detached(priority: .utility) { DiskCache.save(file) }
        }
        savedFocusPath = focus?.url?.path
        var previous = [root]
        self.root = nil
        focus = nil
        DiskNode.releaseInBackground(&previous)
        revision += 1
    }

    // MARK: Tarama

    /// Kullanıcının başlattığı tarama (ilerleme gösterilir).
    func scan(_ url: URL) {
        progress?.cancel()
        for progress in [refreshProgress, expandProgress] { progress?.cancel() }
        refreshProgress = nil
        expandProgress = nil
        isRefreshing = false
        let progress = ScanProgress()
        self.progress = progress
        isScanning = true
        scannedFiles = 0
        scannedBytes = 0
        Task {
            while isScanning, !progress.isCancelled {
                scannedFiles = progress.files
                scannedBytes = progress.bytes
                currentPath = progress.current
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        Task {
            let node = await Task.detached(priority: .userInitiated) { DiskScanner.scan(url, progress: progress) }.value
            guard !progress.isCancelled else { return }
            install(node, path: url.path, focusPath: nil)
            isScanning = false
        }
    }

    /// Son tarama eskiyse (ya da olay kaçtıysa) ağacı arka planda tazeler.
    private func refreshIfStale() {
        if needsFullRefresh || lastScan.map({ Date.now.timeIntervalSince($0) > 300 }) ?? true {
            refreshInBackground()
        }
    }

    /// Önbellekten açıldıktan sonra ekranı bozmadan arka planda yeniden tarar.
    func refreshInBackground() {
        guard let path = rootPath, isActive, !isScanning, !isRefreshing else { return }
        isRefreshing = true
        needsFullRefresh = false
        lastFullRefresh = .now
        let progress = ScanProgress()
        refreshProgress = progress
        Task {
            let node = await Task.detached(priority: .utility) {
                DiskScanner.scan(URL(fileURLWithPath: path, isDirectory: true), progress: progress)
            }.value
            if refreshProgress === progress {
                refreshProgress = nil
                isRefreshing = false
            }
            guard !progress.isCancelled, !isScanning, rootPath == path else {
                var unused = [node]
                DiskNode.releaseInBackground(&unused)
                return
            }
            install(node, path: path, focusPath: focus?.url?.path)
        }
    }

    private func install(_ node: DiskNode, path: String, focusPath: String?) {
        // D-170: Eski ağaç arka planda silinir (büyük ağaçta ana iş parçacığını kilitliyordu).
        var previous = root.map { [$0] } ?? []
        root = nil
        focus = nil
        DiskNode.releaseInBackground(&previous)
        // Yeni ağaçla ilgisi kalmayan bekleyen işler.
        flushProgress?.cancel()
        expandProgress?.cancel()
        pendingPaths.removeAll()
        nextAllowed.removeAll()
        root = node
        rootPath = path
        lastScan = .now
        volume = DiskScanner.volume()
        revision += 1
        restoreFocus(focusPath)
        if isActive { startWatching(path) } else { scheduleIdleUnload() }
        scheduleSave()
    }

    // MARK: Odak ve derine inme (D-171)

    /// Bir klasörün içine girer. Alt öğeleri saklanmamışsa (derinlik sınırı) önce o klasörü tarar.
    func open(_ node: DiskNode) {
        guard node.isDirectory, !node.isOther, node.isTruncated || !node.children.isEmpty else { return }
        focus = node
        if node.isTruncated { expand(node) } else { expandIfShallow(node) }
    }

    /// Odağı yola göre kurar; yol saklanan derinliğin altındaysa adım adım tarayarak iner.
    private func restoreFocus(_ path: String?) {
        guard let root else { focus = nil; return }
        guard let path else { focus = root; return }
        let node = root.deepest(for: path)
        focus = node
        if node.isTruncated {
            expand(node, toward: node.url?.path == path ? nil : path)
        } else {
            expandIfShallow(node)
        }
    }

    /// Grafik odağın altında 3 katman çizer; o katmanlarda saklanmamış klasör varsa odağı yeniden tarar.
    private func expandIfShallow(_ node: DiskNode) {
        let shallow = node.children.contains { child in
            child.isTruncated || child.children.contains { $0.isTruncated }
        }
        if shallow { expand(node) }
    }

    private func expand(_ node: DiskNode, toward target: String? = nil) {
        guard let url = node.url, let root, isActive, !isScanning else { return }
        expandProgress?.cancel()
        let progress = ScanProgress()
        expandProgress = progress
        Task {
            let fresh = await Task.detached(priority: .userInitiated) { DiskScanner.scan(url, progress: progress) }.value
            if expandProgress === progress { expandProgress = nil }
            guard !progress.isCancelled, self.root === root, node.top === root else {
                var unused = [fresh]
                DiskNode.releaseInBackground(&unused)
                return
            }
            node.replace(with: fresh)
            revision += 1
            scheduleSave()
            if let target, focus === node { restoreFocus(target) }
        }
    }

    // MARK: Canlı güncelleme (FSEvents)

    private func startWatching(_ path: String) {
        watcher?.stop()
        watcher = FolderWatcher(path: path) { [weak self] paths, deep in
            Task { @MainActor in self?.queue(paths, deep: deep) }
        }
    }

    private func queue(_ paths: [String], deep: Bool) {
        guard isActive, root != nil else { return }
        if deep { needsFullRefresh = true }
        // Kendi önbellek dosyamızı yazmamız da bir değişikliktir; sayılırsa tarama → kayıt → tarama döngüsü olur.
        let own = DiskCache.directory.path
        for raw in paths {
            let path = raw.hasSuffix("/") && raw.count > 1 ? String(raw.dropLast()) : raw
            if path == own || path.hasPrefix(own + "/") { continue }
            pendingPaths.insert(path)
        }
        if pendingPaths.count > Self.maxPending {
            // Çok fazla değişiklik: tek tek izlemek yerine ağacın tamamı tazelenir.
            pendingPaths.removeAll()
            needsFullRefresh = true
        }
        guard flushTask == nil, !pendingPaths.isEmpty || needsFullRefresh else { return }
        // Tek görev: taramalar sırayla yürür, üst üste binmez (eskiden her olay yeni bir tarama başlatabiliyordu).
        flushTask = Task {
            var wait = 2.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(wait))
                if Task.isCancelled { return }
                guard let next = await flush() else { break }
                wait = next
            }
            if !Task.isCancelled { flushTask = nil }
        }
    }

    /// Değişen klasörleri yeniden tarar. Dönüş: bekleyen iş kaldıysa kaç saniye sonra yeniden bakılacağı.
    ///
    /// FSEvents değişen klasörün kendisini bildirir; bu yüzden klasörün yalnız doğrudan içeriği yeniden okunur,
    /// ağaçta zaten duran alt klasörler baştan taranmaz (D-171). Eskiden ev klasöründeki tek bir dosya değişince
    /// bütün ev klasörü baştan taranıyordu.
    private func flush() async -> Double? {
        guard let root, isActive else { pendingPaths.removeAll(); return nil }
        guard !isScanning, !isRefreshing else { return 5 }
        if needsFullRefresh, lastFullRefresh.map({ Date.now.timeIntervalSince($0) > 600 }) ?? true {
            pendingPaths.removeAll()
            refreshInBackground()
            return nil
        }

        let now = Date.now
        nextAllowed = nextAllowed.filter { $0.value > now }
        var targets: [DiskNode] = []
        var seen: Set<ObjectIdentifier> = []
        var deferred: Set<String> = []
        var soonest = Double.infinity
        for path in pendingPaths {
            let node = root.deepest(for: path)
            guard let p = node.url?.path else { continue }
            if let until = nextAllowed[p] {
                deferred.insert(p)
                soonest = min(soonest, until.timeIntervalSince(now))
            } else if seen.insert(ObjectIdentifier(node)).inserted {
                targets.append(node)
            }
        }
        pendingPaths = deferred

        let progress = ScanProgress()
        flushProgress = progress
        var changed = false
        let focusPath = focus?.url?.path
        for node in targets {
            guard !progress.isCancelled, isActive, self.root === root, !isScanning else { break }
            guard node.top === root, let url = node.url else { continue }
            // Alt öğeleri saklanmayan klasörde (derinlik sınırı, paket) yalnız boyut güncellenir.
            let sizeOnly = node.isTruncated || node.isPackage
            var kept: [String: DiskNode] = [:]
            if !sizeOnly { for child in node.children where child.isDirectory { kept[child.name] = child } }
            let known = kept.mapValues(\.size)
            let started = Date.now
            let fresh = await Task.detached(priority: .utility) {
                DiskScanner.scan(url, progress: progress, levels: sizeOnly ? 0 : DiskScanner.storeLevels, known: known)
            }.value
            let duration = Date.now.timeIntervalSince(started)
            guard !progress.isCancelled, self.root === root, node.top === root else {
                var unused = [fresh]
                DiskNode.releaseInBackground(&unused)
                continue
            }
            // Aynı klasör en fazla 20 sn'de bir; tarama pahalıysa süresinin 10 katı kadar beklenir.
            nextAllowed[url.path] = Date.now.addingTimeInterval(max(20, duration * 10))
            if sizeOnly {
                node.setSize(fresh.size)
            } else {
                fresh.adopt(kept)
                node.replace(with: fresh)
            }
            changed = true
        }
        if flushProgress === progress { flushProgress = nil }
        guard !progress.isCancelled, self.root === root else { return pendingPaths.isEmpty ? nil : 5 }
        if changed {
            if let focus, focus.top !== root { restoreFocus(focusPath) }
            lastScan = .now
            volume = DiskScanner.volume()
            revision += 1
            scheduleSave()
        }
        if needsFullRefresh { return 60 }
        return pendingPaths.isEmpty ? nil : max(2, min(soonest, 60))
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let root, let rootPath else { return }
            saveTask = nil
            // Kopya ana iş parçacığında alınır (ağaç burada değişiyor); yazma arka planda.
            let file = DiskCache.snapshot(root, rootPath: rootPath)
            await Task.detached(priority: .utility) { DiskCache.save(file) }.value
        }
    }

    func cancel() {
        progress?.cancel()
        isScanning = false
    }

    /// Bir üst klasöre döner (halkanın ortası, yol çubuğu).
    func focus(on node: DiskNode) {
        focus = node
    }

    /// Çöp Kutusu'na taşır (geri alınabilir) ve ağaçtaki boyutları günceller.
    func trash(_ node: DiskNode) async -> Bool {
        guard let url = node.url, !node.isOther else { return false }
        do {
            _ = try await NSWorkspace.shared.recycle([url])
        } catch {
            NSSound.beep()
            return false
        }
        var p = node.parent
        while let parent = p { parent.size -= node.size; p = parent.parent }
        node.parent?.children.removeAll { $0 === node }
        if focus === node { focus = node.parent }
        volume = DiskScanner.volume()
        revision += 1
        scheduleSave()
        return true
    }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct DiskPage: View {
    let model: DiskModel
    @State private var hovered: DiskNode?
    @State private var toTrash: DiskNode?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                volumeCard
                scanBar
                if model.isScanning {
                    scanningCard
                } else if let focus = model.focus {
                    breadcrumb(focus)
                    // Geniş pencerede yan yana, dar pencerede alt alta.
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: Theme.Spacing.l) {
                            chart(focus).frame(width: 360, height: 360)
                            itemList(focus).frame(minWidth: 320)
                        }
                        VStack(spacing: Theme.Spacing.l) {
                            chart(focus).frame(width: 340, height: 340).frame(maxWidth: .infinity)
                            itemList(focus)
                        }
                    }
                } else {
                    emptyState
                }
            }
            .padding(Theme.Spacing.l)
        }
        // D-171: izleme ve taramalar yalnız bu sayfa görünürken çalışır (kapanışı pencere/yan menü bildirir).
        .onAppear { model.setActive(true) }
        .alert("Çöp Kutusu'na taşınsın mı?", isPresented: Binding(get: { toTrash != nil }, set: { if !$0 { toTrash = nil } })) {
            Button("Çöp Kutusu'na Taşı", role: .destructive) {
                if let node = toTrash { Task { _ = await model.trash(node) } }
                toTrash = nil
            }
            Button("Vazgeç", role: .cancel) { toTrash = nil }
        } message: {
            if let node = toTrash {
                Text("\(node.name) (\(DiskModel.format(node.size))) Çöp Kutusu'na taşınacak. Çöp Kutusu'nu boşaltana kadar geri alabilirsin.")
            }
        }
    }

    // MARK: Disk doluluğu

    private var volumeCard: some View {
        HStack(spacing: 24) {
            if let v = model.volume {
                let used = v.total - v.available
                let fraction = v.total > 0 ? Double(used) / Double(v.total) : 0
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.1), lineWidth: 14)
                    Circle().trim(from: 0, to: fraction)
                        .stroke(AngularGradient(colors: [.indigo, .purple, .pink], center: .center),
                                style: StrokeStyle(lineWidth: 14, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        Text(String(localized: "%\(Int((fraction * 100).rounded()))"))
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                        Text("dolu").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 110, height: 110)
                VStack(alignment: .leading, spacing: 6) {
                    Text(v.name).font(.title2.weight(.bold))
                    Text("\(DiskModel.format(used)) kullanılıyor · \(DiskModel.format(v.available)) boş")
                        .foregroundStyle(.secondary)
                    Text("Toplam \(DiskModel.format(v.total))").font(.caption).foregroundStyle(.tertiary)
                }
                Spacer()
            }
        }
        .padding(20)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(LinearGradient(colors: [Color.indigo.opacity(0.25), Color.indigo.opacity(0.05)], startPoint: .topLeading, endPoint: .bottomTrailing)))
    }

    private var scanBar: some View {
        HStack(spacing: 10) {
            Button { model.scan(FileManager.default.homeDirectoryForCurrentUser) } label: {
                Label("Ev Klasörünü Tara", systemImage: "house.fill")
            }
            .buttonStyle(.borderedProminent)
            Button { chooseFolder() } label: { Label("Klasör Seç…", systemImage: "folder") }
            Button { model.scan(URL(fileURLWithPath: "/")) } label: { Label("Tüm Disk", systemImage: "internaldrive") }
            Spacer()
            if model.isScanning { Button("Durdur") { model.cancel() } }
        }
        .disabled(false)
    }

    private var scanningCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ProgressView().controlSize(.small)
                Text("Taranıyor… \(model.scannedFiles.formatted()) dosya · \(DiskModel.format(model.scannedBytes))")
                    .font(.headline)
            }
            Text(model.currentPath).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "chart.pie.fill").font(.system(size: 48)).foregroundStyle(.indigo)
            Text("Nerede ne kadar yer kaplandığını görmek için bir tarama başlat.").font(.headline)
            Text("macOS, Masaüstü / Belgeler / İndirilenler gibi klasörler için ilk taramada bir kez izin isteyebilir. Tüm diski sormadan taramak için DisplayTuner'a Tam Disk Erişimi verebilirsin.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
            Button("Tam Disk Erişimi Ayarlarını Aç") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
            }
            .buttonStyle(.link)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    private func breadcrumb(_ focus: DiskNode) -> some View {
        HStack(spacing: 4) {
            ForEach(focus.path) { node in
                Button(node.name) { withAnimation(.spring(duration: 0.4)) { model.focus(on: node) } }
                    .buttonStyle(.plain)
                    .font(.callout.weight(node === focus ? .semibold : .regular))
                    .foregroundStyle(node === focus ? .primary : .secondary)
                if node !== focus { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
            }
            Spacer()
            if model.isRefreshing {
                ProgressView().controlSize(.mini)
                Text("Güncelleniyor").font(.caption).foregroundStyle(.secondary)
            } else if let last = model.lastScan {
                Text("Güncel · \(last.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.tertiary)
            }
            Text(DiskModel.format(focus.size)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private func chart(_ focus: DiskNode) -> some View {
        SunburstView(focus: focus, revision: model.revision, hovered: $hovered) { node in
            withAnimation(.spring(duration: 0.4)) { model.open(node) }
        } onCenter: {
            if let parent = focus.parent { withAnimation(.spring(duration: 0.4)) { model.focus(on: parent) } }
        }
    }

    // MARK: Liste

    private func itemList(_ focus: DiskNode) -> some View {
        let items = Array(focus.children.prefix(18))
        let maxSize = max(items.first?.size ?? 1, 1)
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, node in
                let color = SunburstView.color(index: index, depth: 1)
                HStack(spacing: 8) {
                    icon(node).frame(width: 20, height: 20)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(node.name).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                            Spacer(minLength: 8)
                            Text(DiskModel.format(node.size)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                                .lineLimit(1).fixedSize()
                        }
                        GeometryReader { g in
                            Capsule().fill(color.opacity(0.85))
                                .frame(width: max(3, g.size.width * CGFloat(Double(node.size) / Double(maxSize))))
                        }
                        .frame(height: 4)
                    }
                }
                .padding(.vertical, 4).padding(.horizontal, 8)
                .background(RoundedRectangle(cornerRadius: 8).fill(hovered === node ? color.opacity(0.15) : .clear))
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    withAnimation { model.open(node) }
                }
                .contextMenu {
                    if let url = node.url {
                        Button("Finder'da Göster") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        Divider()
                        Button("Çöp Kutusu'na Taşı…", role: .destructive) { toTrash = node }
                    }
                }
                .onHover { hovered = $0 ? node : (hovered === node ? nil : hovered) }
            }
            if focus.children.count > items.count {
                Text("ve \(focus.children.count - items.count) öğe daha").font(.caption).foregroundStyle(.tertiary).padding(.leading, 8)
            }
            Text("Çift tık: klasöre gir · Sağ tık: Finder'da göster / Çöp Kutusu").font(.caption2).foregroundStyle(.tertiary)
                .padding(.top, 6).padding(.leading, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func icon(_ node: DiskNode) -> some View {
        if let url = node.url {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
        } else {
            Image(systemName: "ellipsis.circle.fill").foregroundStyle(.secondary)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { model.scan(url) }
    }
}

// MARK: - Katmanlı halka (sunburst)

struct SunburstView: View {
    let focus: DiskNode
    let revision: Int
    @Binding var hovered: DiskNode?
    var onSelect: (DiskNode) -> Void
    var onCenter: () -> Void

    private let rings = 3
    private let inner: CGFloat = 0.27   // yarıçapın oranı

    struct Arc { let node: DiskNode; let depth: Int; let start: Double; let end: Double; let color: Color }

    static func color(index: Int, depth: Int) -> Color {
        let hue = (Double(index) * 0.618_034).truncatingRemainder(dividingBy: 1)
        return Color(hue: hue, saturation: 0.62 - Double(depth - 1) * 0.12, brightness: 0.92 - Double(depth - 1) * 0.08)
    }

    private func arcs() -> [Arc] {
        var result: [Arc] = []
        func walk(_ node: DiskNode, depth: Int, start: Double, span: Double, baseIndex: Int?) {
            guard depth <= rings, node.size > 0 else { return }
            var angle = start
            for (i, child) in node.children.enumerated() {
                let s = span * Double(child.size) / Double(node.size)
                if s < 0.004 { angle += s; continue }   // çok küçük dilimler çizilmez
                let index = baseIndex ?? i
                result.append(Arc(node: child, depth: depth, start: angle, end: angle + s, color: Self.color(index: index, depth: depth)))
                if child.isDirectory { walk(child, depth: depth + 1, start: angle, span: s, baseIndex: index) }
                angle += s
            }
        }
        walk(focus, depth: 1, start: 0, span: 1, baseIndex: nil)
        return result
    }

    var body: some View {
        let all = arcs()
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let radius = size / 2
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            // Var olan katman sayısına göre halka kalınlığı (tek katmanda grafik küçük kalmasın).
            let depthUsed = max(all.map(\.depth).max() ?? 1, 1)
            let ringWidth = radius * (1 - inner) / CGFloat(depthUsed)
            ZStack {
                Canvas { ctx, _ in
                    for arc in all {
                        let r0 = radius * inner + ringWidth * CGFloat(arc.depth - 1) + 1
                        let r1 = r0 + ringWidth - 2
                        var path = Path()
                        let a0 = Angle(radians: arc.start * 2 * .pi - .pi / 2)
                        let a1 = Angle(radians: arc.end * 2 * .pi - .pi / 2)
                        path.addArc(center: center, radius: r1, startAngle: a0, endAngle: a1, clockwise: false)
                        path.addArc(center: center, radius: r0, startAngle: a1, endAngle: a0, clockwise: true)
                        path.closeSubpath()
                        let highlight = hovered.map { h in arc.node === h || arc.node.path.contains { $0 === h } } ?? false
                        let dim = hovered != nil && !highlight
                        ctx.fill(path, with: .color(arc.color.opacity(dim ? 0.35 : 1)))
                        ctx.stroke(path, with: .color(.black.opacity(0.25)), lineWidth: 0.6)
                    }
                }
                // Orta: odaktaki klasör ya da üzerine gelinen dilim
                Button(action: onCenter) {
                    VStack(spacing: 2) {
                        let shown = hovered ?? focus
                        Text(shown.name).font(.callout.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                        Text(DiskModel.format(shown.size)).font(.system(size: 18, weight: .bold, design: .rounded))
                        if hovered == nil, focus.parent != nil {
                            Label("Geri", systemImage: "arrow.uturn.backward").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: radius * inner * 1.8, height: radius * inner * 1.8)
                    .background(Circle().fill(.thinMaterial))
                }
                .buttonStyle(.plain)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hovered = hit(p, center: center, radius: radius, ringWidth: ringWidth, arcs: all)
                case .ended: hovered = nil
                }
            }
            .gesture(SpatialTapGesture().onEnded { e in
                if let node = hit(e.location, center: center, radius: radius, ringWidth: ringWidth, arcs: all) { onSelect(node) }
            })
        }
        .id(revision)
    }

    private func hit(_ p: CGPoint, center: CGPoint, radius: CGFloat, ringWidth: CGFloat, arcs: [Arc]) -> DiskNode? {
        let dx = p.x - center.x, dy = p.y - center.y
        let dist = hypot(dx, dy)
        guard dist > radius * inner, dist < radius else { return nil }
        let depth = Int((dist - radius * inner) / ringWidth) + 1
        var angle = atan2(dy, dx) + .pi / 2
        if angle < 0 { angle += 2 * .pi }
        let t = angle / (2 * .pi)
        return arcs.first { $0.depth == depth && t >= $0.start && t < $0.end }?.node
    }
}

//
//  FinderSync.swift
//  DisplayTunerFinder
//
//  Görev: Finder sağ tık menüsüne "Yeni Metin Belgesi" ekler (D-165).
//  Eklenti sandbox'ta çalıştığı için klasöre yazamaz; hedef klasörü DisplayTuner'a dağıtık bildirimle
//  gönderir, dosyayı DisplayTuner (sandbox'sız) oluşturur.
//

import Cocoa
import FinderSync

final class FinderSync: FIFinderSync {
    private static let notification = Notification.Name("com.muhammed.DisplayTuner.newTextDocument")

    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForContainer || menuKind == .contextualMenuForItems else { return nil }
        let turkish = Locale.preferredLanguages.first?.hasPrefix("tr") == true
        let menu = NSMenu(title: "")
        let item = NSMenuItem(title: turkish ? "Yeni Metin Belgesi" : "New Text Document",
                              action: #selector(newTextDocument(_:)), keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "doc.badge.plus", accessibilityDescription: nil)
        menu.addItem(item)
        return menu
    }

    @IBAction func newTextDocument(_ sender: AnyObject?) {
        let controller = FIFinderSyncController.default()
        var folder = controller.targetedURL()
        // Bir öğeye sağ tıklandıysa: klasörse içine, dosyaysa yanına.
        if let first = controller.selectedItemURLs()?.first {
            let isDir = (try? first.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            folder = isDir ? first : first.deletingLastPathComponent()
        }
        guard let folder else { return }
        DistributedNotificationCenter.default().postNotificationName(Self.notification, object: folder.path,
                                                                     userInfo: nil, deliverImmediately: true)
    }
}

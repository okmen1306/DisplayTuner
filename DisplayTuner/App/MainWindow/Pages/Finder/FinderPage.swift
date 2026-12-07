//
//  FinderPage.swift
//  DisplayTuner
//
//  Görev: Finder ayarları sayfası (D-164) ve sağ tık "Yeni Metin Belgesi" (D-165).
//

import SwiftUI

struct FinderPage: View {
    @Bindable var tweaks: FinderTweaks
    let newFile: NewFileService
    @State private var confirmReset = false
    @State private var resetResult: Int?

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { newFile.isEnabled }, set: { newFile.setEnabled($0) })) {
                    Label("Sağ tıkta \"Yeni Metin Belgesi\"", systemImage: "doc.badge.plus")
                }
            } header: {
                Text("Sağ tık menüsü")
            } footer: {
                Text("Bir klasörde boş alana ya da bir dosyaya sağ tıkla → \"Yeni Metin Belgesi\". Dosya oluşturulur ve Finder'da seçilir. Açınca Finder bir kez yeniden başlar.")
            }

            Section {
                Picker(selection: Binding(get: { tweaks.arrange }, set: { tweaks.setArrange($0) })) {
                    ForEach(FinderTweaks.Arrange.allCases) { Text($0.title).tag($0) }
                } label: {
                    Label("Simgeleri otomatik diz", systemImage: "square.grid.3x3.fill")
                }
                Button("Var olan klasörlere de uygula…") { confirmReset = true }
                if let resetResult {
                    Text("\(resetResult) klasörün eski görünüm ayarı sıfırlandı.").font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Simgeler")
            } footer: {
                Text("Açıkken bir dosyayı silince diğerleri kayar, boşluk kalmaz. Daha önce açtığın klasörler kendi ayarını saklar; \"Var olan klasörlere de uygula\" bu eski ayarları sıfırlar (dosyalarına dokunulmaz).")
            }

            Section {
                Toggle(isOn: Binding(get: { tweaks.calculateSizes }, set: { tweaks.setCalculateSizes($0) })) {
                    Label("Klasör boyutlarını hesapla", systemImage: "externaldrive.fill")
                }
                Toggle(isOn: Binding(get: { tweaks.statusBar }, set: { tweaks.setStatusBar($0) })) {
                    Label("Durum çubuğu (boş alan)", systemImage: "rectangle.bottomthird.inset.filled")
                }
                Toggle(isOn: Binding(get: { tweaks.pathBar }, set: { tweaks.setPathBar($0) })) {
                    Label("Yol çubuğu", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                }
            } header: {
                Text("Boyut ve bilgi")
            } footer: {
                Text("Liste görünümünde \"Boyut\" sütununda klasörlerin kaç GB olduğu görünür. Ayrıntılı ve grafikli görünüm için Disk sayfasına bak.")
            }

            if tweaks.needsRestart {
                Section {
                    HStack {
                        Label("Değişikliklerin görünmesi için Finder yeniden başlamalı.", systemImage: "arrow.clockwise.circle.fill")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Finder'ı Yeniden Başlat") { tweaks.restartFinder() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { tweaks.reload(); newFile.refreshState() }
        .alert("Var olan klasörlere uygulansın mı?", isPresented: $confirmReset) {
            Button("Uygula", role: .destructive) {
                Task { resetResult = await tweaks.resetFolderViews() }
            }
            Button("Vazgeç", role: .cancel) {}
        } message: {
            Text("Ev klasöründeki klasörlerin kendi görünüm ayarları (.DS_Store) silinir; böylece yeni dizme ayarı her yerde geçerli olur. Dosyalarına dokunulmaz, ama klasörlerdeki elle yaptığın simge yerleşimleri ve pencere boyutları sıfırlanır.")
        }
    }
}

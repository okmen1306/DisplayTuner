//
//  DisplayModeControls.swift
//  DisplayTuner
//
//  Görev: Monitör çözünürlüğü/ölçeği, desteklenen bütün Hz değerleri ve ana ekran (popover + Ekran sekmesi).
//  Faz: 5  ·  Kararlar: D-40, D-126, D-142, D-144  (bkz. AGENT_BRIEF.md)
//

import CoreGraphics
import SwiftUI

struct DisplayModeControls: View {
    let profiles: ProfileStore
    var compact = false
    /// D-150: nil → PR27R165QC; başka ekran seçilirse onun modları (profile kaydedilmez).
    var displayID: CGDirectDisplayID? = nil
    @State private var resolutions: [ModeService.Resolution] = []
    @State private var current: ModeService.Resolution?
    @State private var rates: [Int] = []
    @State private var currentRate: Int?
    @State private var isMain = false
    @State private var note: String?

    var body: some View {
        Group {
            if resolutions.isEmpty {
                Text("Monitör bağlı değil").foregroundStyle(.secondary)
            } else {
                Picker("Çözünürlük", selection: Binding(get: { current ?? resolutions[0] }, set: { r in
                    note = nil
                    apply(r, hz: currentRate ?? 60)
                    reload()
                })) {
                    ForEach(resolutions, id: \.self) { Text($0.label).tag($0) }
                }
                // D-144: monitörün sunduğu bütün Hz'ler; mevcut ölçekte yoksa uygun moda geçilir.
                Picker("Yenileme hızı", selection: Binding(get: { currentRate ?? rates.first ?? 60 }, set: select)) {
                    ForEach(rates, id: \.self) { Text("\($0) Hz").tag($0) }
                }
                .pickerStyle(.segmented)
                if let note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                // D-166: görünür düğme (eskiden küçük bir anahtardı, gözden kaçıyordu).
                LabeledContent("Ana ekran") {
                    if isMain {
                        Label("Bu ekran ana ekran", systemImage: "star.fill")
                            .foregroundStyle(.yellow)
                    } else {
                        Button {
                            if let target { ArrangementService.setMain(target, on: true) }
                            Task { try? await Task.sleep(for: .milliseconds(800)); reload() }
                        } label: {
                            Label("Ana Ekran Yap", systemImage: "star")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .onAppear(perform: reload)
        .onChange(of: displayID) { reload() }
    }

    private var target: CGDirectDisplayID? { displayID ?? ProfileStore.monitorDisplayID }
    private var isMonitor: Bool { target != nil && target == ProfileStore.monitorDisplayID }

    private func apply(_ r: ModeService.Resolution, hz: Int) {
        if isMonitor { profiles.setResolution(r, hz: hz) } else if let target { _ = ModeService.set(r, hz: hz, on: target) }
    }

    private func select(_ hz: Int) {
        guard let id = target, let current,
              let best = ModeService.bestResolution(for: hz, preferring: current, on: id) else { return }
        apply(best, hz: hz)
        note = best == current ? nil : String(localized: "\(hz) Hz için \(best.label) moduna geçildi.")
        reload()
    }

    private func reload() {
        guard let id = target else { resolutions = []; return }
        resolutions = ModeService.resolutions(id)
        current = ModeService.currentResolution(id)
        rates = ModeService.allRefreshRates(id)
        currentRate = ModeService.currentRefreshRate(id)
        isMain = ArrangementService.isMain(id)
    }
}

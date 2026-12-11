// Single reset window: you choose what to restore (factory settings, original Corsair logo, original EDID instead of
// the sharp picture fix), then the same window
// follows each step with its progress bar, until "Done". It cannot be closed during a step (the microcontroller
// would wait forever for the rest of a write).
import AppKit
import SwiftUI
import Combine

final class ReinitModel: ObservableObject {
    enum Phase { case choix, enCours, fini }
    enum EtatEtape: Equatable { case attente, enCours(Double?), fait, echec(String) }
    struct Etape: Identifiable { let id: String; let nom: String; var etat: EtatEtape }

    @Published var phase = Phase.choix
    @Published var reglages = true
    @Published var logo = false
    /// Remove the sharp picture fix (offered, and checked, only when the screen has it: a factory reset goes back to the
    /// original EDID). With the Corsair logo: in the same write; alone: the Sharp Picture removal (≈ 2 min).
    @Published var nettete = true
    @Published var etapes: [Etape] = []
    let edge: Model
    let logoModel = BootLogoModel.shared
    var logoDisponible: Bool { logoModel.baseLocale?.imageCorsair != nil }
    var fermer: () -> Void = {}
    private var abonnement: AnyCancellable?
    private var suiviEtat: AnyCancellable?
    let correctif = CorrectifFlouModel.shared
    /// The screen has the fix (read from the EDID it sends, so also when it was written from another computer).
    @Published private(set) var correctifPresent = false
    var retirerCorrectif: Bool { nettete && correctifPresent }
    var choixFait: Bool { reglages || (logo && logoDisponible) || retirerCorrectif }

    init(edge: Model) {
        self.edge = edge
        correctif.actualiser()
        suiviEtat = correctif.$etat.sink { [weak self] e in
            guard let self, self.phase == .choix else { return }
            self.correctifPresent = e == .corrige
        }
    }

    func lancer() {
        guard phase == .choix, choixFait else { return }
        let avecLogo = logo && logoDisponible
        etapes = (reglages ? [Etape(id: "reglages", nom: "Factory settings (colors, image)", etat: .attente)] : [])
            + (avecLogo ? [Etape(id: "logo", nom: retirerCorrectif ? "Corsair boot logo and original EDID" : "Corsair boot logo", etat: .attente)] : [])
            + (retirerCorrectif && !avecLogo ? [Etape(id: "nettete", nom: "Remove the sharp picture fix", etat: .attente)] : [])
        phase = .enCours
        suivante()
    }

    private func maj(_ id: String, _ e: EtatEtape) { if let i = etapes.firstIndex(where: { $0.id == id }) { etapes[i].etat = e } }

    /// Starts the first pending step; once all are finished: "Done".
    private func suivante() {
        guard let e = etapes.first(where: { $0.etat == .attente }) else {
            phase = .fini; return
        }
        switch e.id {
        case "reglages":
            maj("reglages", .enCours(nil))
            edge.factoryReset { [weak self] in self?.maj("reglages", .fait); self?.suivante() }
        case "logo":
            maj("logo", .enCours(0))
            abonnement = logoModel.$envoi.dropFirst().sink { [weak self] v in
                guard let self else { return }
                switch v {
                case .enCours(let e, let p):
                    let n = Double(BootLogoModel.EtapeEnvoi.allCases.count)
                    self.maj("logo", .enCours((Double(e.rawValue) + (p ?? 0)) / n))
                case .fini: self.maj("logo", .fait); self.abonnement = nil; DispatchQueue.main.async { self.suivante() }
                case .echec(let m): self.maj("logo", .echec(m)); self.abonnement = nil; DispatchQueue.main.async { self.suivante() }
                case .aucun: break
                }
            }
            if !logoModel.remettreCorsair(garderCorrectif: !retirerCorrectif) {
                abonnement = nil
                let m: String
                if case .echec(let e) = logoModel.envoi { m = e } else { m = "cannot write right now (is another operation in progress?)" }
                maj("logo", .echec(m)); suivante()
            }
        case "nettete":
            maj("nettete", .enCours(0))
            let n = Double(CorrectifFlouModel.Etape.allCases.count)
            abonnement = correctif.$operation.dropFirst().sink { [weak self] o in
                guard let self else { return }
                switch o {
                case .enCours(let e, let p): self.maj("nettete", .enCours((Double(e.rawValue) + (p ?? 0)) / n))
                case .fini: self.maj("nettete", .fait); self.abonnement = nil; DispatchQueue.main.async { self.suivante() }
                case .echec(_, let m): self.maj("nettete", .echec(m)); self.abonnement = nil; DispatchQueue.main.async { self.suivante() }
                case .aucune: break
                }
            }
            guard correctif.peutLancer else {
                abonnement = nil; maj("nettete", .echec("cannot write right now (is another operation in progress?)")); suivante(); return
            }
            correctif.lancer(retirer: true)
        default: break
        }
    }
}

struct ReinitView: View {
    @ObservedObject var r: ReinitModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.counterclockwise.circle.fill").font(.system(size: 28)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Display reset").font(.system(size: 14, weight: .semibold))
                    Text(r.phase == .choix ? "Choose what to restore to its original state." : r.phase == .enCours ? "Do not unplug the Edge." : "Done.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            if r.phase == .choix {
                Toggle(isOn: $r.reglages) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Factory settings").font(.system(size: 12))
                        Text("Mode, colors, brightness, contrast, sharpness. Presets P1–P3 are kept.").font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.toggleStyle(.checkbox)
                Toggle(isOn: $r.logo) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Corsair boot logo").font(.system(size: 12))
                        Text(r.logoDisponible ? "Reads the screen's image again, then rewrites it with the original logo (≈ 1 min 30; the Edge's picture goes off twice)."
                                              : "Unavailable: the app's base does not contain the original logo.")
                            .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.toggleStyle(.checkbox).disabled(!r.logoDisponible)
                if r.correctifPresent {
                    Toggle(isOn: $r.nettete) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Remove the sharp picture fix").font(.system(size: 12))
                            Text(r.logo && r.logoDisponible
                                 ? "Back to the original preferred mode (2560 × 720), in the same write as the logo."
                                 : "Back to the original preferred mode (2560 × 720). ≈ 2 min: the app reads the display chip, then rewrites it; the Edge's picture goes off several times. At your own risk.")
                                .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }.toggleStyle(.checkbox)
                }
                // Never part of a reset: the app contains no Corsair firmware for the touch panel, and the panel
                // cannot be read back. Shown so that nobody expects it.
                Toggle(isOn: .constant(false)) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Touch panel firmware" + (r.edge.versions?.dalle.map { " (now \($0))" } ?? "")).font(.system(size: 12))
                        Text("Not restored automatically: the app contains no Corsair firmware. To put Corsair's firmware back, you need its file: Touch panel › Firmware › Install… › Another firmware file….")
                            .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.toggleStyle(.checkbox).disabled(true)
            } else {
                ForEach(r.etapes) { e in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            switch e.etat {
                            case .attente: Image(systemName: "circle").foregroundStyle(.tertiary)
                            case .enCours: ProgressView().controlSize(.mini)
                            case .fait: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            case .echec: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                            }
                            Text(e.nom).font(.system(size: 12))
                            Spacer()
                            if case .enCours(let p?) = e.etat { Text("\(Int(p * 100)) %").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary) }
                        }
                        switch e.etat {
                        case .enCours(let p?): ProgressView(value: p)
                        case .enCours(nil): ProgressView().progressViewStyle(.linear)
                        case .fait: ProgressView(value: 1).tint(.green)
                        case .echec(let m): Text(m).font(.system(size: 10)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        case .attente: ProgressView(value: 0)
                        }
                    }
                }
                if r.phase == .fini, r.etapes.contains(where: { $0.id == "logo" && $0.etat == .fait }) {
                    Text("Unplug and replug the Edge to see the logo at startup.").font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                if r.phase == .choix {
                    Button("Cancel") { r.fermer() }.keyboardShortcut(.cancelAction)
                    Button("Reset") { r.lancer() }.keyboardShortcut(.defaultAction).disabled(!r.choixFait)
                } else {
                    Button("Close") { r.fermer() }.keyboardShortcut(.defaultAction).disabled(r.phase != .fini)
                }
            }
        }
        .padding(18)
        .frame(width: 380)
    }
}

final class ReinitWindow {
    static let shared = ReinitWindow()
    private var window: NSWindow?

    /// Sheet of the EdgeBar window. It closes only through its own buttons (Close is off during the reset).
    func show(edge: Model) {
        if window?.sheetParent != nil { FenetreEdge.shared.show(); return }
        let modele = ReinitModel(edge: edge)
        let w = NSWindow(contentViewController: NSHostingController(rootView: ReinitView(r: modele)))
        w.title = "Reset"
        w.isReleasedWhenClosed = false
        modele.fermer = { [weak w] in FenetreEdge.shared.fermerFeuille(w) }
        window = w
        FenetreEdge.shared.feuille(w) { [weak self] in if self?.window === w { self?.window = nil } }
    }
}

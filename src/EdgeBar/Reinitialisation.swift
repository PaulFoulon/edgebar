// Single reset window: you choose what to restore (factory settings, a firmware copy kept earlier, original Corsair logo,
// original EDID instead of the sharp picture fix), then the same window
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
    /// Put a kept firmware copy back (SauvegardeFirmware). Offered when there is one that fits this Edge, checked only when its file was chosen by hand. It
    /// brings its own boot logo and preferred mode: the two choices above are then off.
    @Published var firmware = false
    @Published private(set) var copies = SauvegardeFirmware.liste()
    @Published private(set) var copie: SauvegardeFirmware?
    @Published private(set) var copieErreur: String?
    var firmwareIndisponible: String? {
        copieErreur ?? copie?.empechement(affichage: edge.versions?.affichage, mcu: edge.versions?.microcontroleur)
    }
    var avecFirmware: Bool { firmware && copie != nil && firmwareIndisponible == nil }
    var avecLogo: Bool { logo && logoDisponible && !avecFirmware }

    func choisirCopie(_ u: URL) {
        do { copie = try SauvegardeFirmware.charger(u); copieErreur = nil } catch { copie = nil; copieErreur = "\(error)" }
        // a file from elsewhere is shown in the list too
        if !copies.contains(where: { $0.url == u }) {
            copies.insert(SauvegardeFirmware.Entree(url: u, version: copie?.version ?? "?", date: SauvegardeFirmware.entree(u)?.date ?? Date()), at: 0)
        }
        copieURL = u
    }
    @Published private(set) var copieURL: URL?

    @Published var etapes: [Etape] = []
    let edge: Model
    let logoModel = BootLogoModel.shared
    var logoDisponible: Bool { logoIndisponible == nil }
    /// Why the Corsair logo cannot be put back, or nil.
    var logoIndisponible: String? {
        guard let b = logoModel.baseLocale else {
            return "Unavailable: read the screen image first (Display chip › Boot logo)."
        }
        guard b.imageCorsair != nil else {
            return "Unavailable: the image read from this screen holds another logo, and no copy of the original one."
        }
        return b.empechement(mcu: edge.versions?.microcontroleur)
    }
    var fermer: () -> Void = {}
    private var abonnement: AnyCancellable?
    private var suiviEtat: AnyCancellable?, suiviVersions: AnyCancellable?
    let correctif = CorrectifFlouModel.shared
    /// The screen has the fix (read from the EDID it sends, so also when it was written from another computer).
    @Published private(set) var correctifPresent = false
    var retirerCorrectif: Bool { nettete && correctifPresent && !avecFirmware }
    var choixFait: Bool { reglages || avecFirmware || avecLogo || retirerCorrectif }

    /// Opened to put one given copy back (Firmware page): the window is only about it.
    let copieSeule: Bool
    /// Called once the firmware copy has been put back.
    var firmwareRemis: () -> Void = {}

    /// `copie`: the copy to put back, chosen by the user.
    init(edge: Model, copie: URL? = nil) {
        self.edge = edge
        copieSeule = copie != nil
        let origine = copies.first { $0.role == .premiere && $0.version == edge.versions?.affichage } ?? copies.first
        if let u = copie ?? origine?.url {
            choisirCopie(u)
            // checked only when the user chose the file: an ordinary reset must not bring a custom logo back by itself
            if copie != nil { firmware = copieErreur == nil; reglages = false; nettete = false }
        }
        correctif.actualiser()
        suiviVersions = edge.$versions.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.objectWillChange.send() }
        suiviEtat = correctif.$etat.sink { [weak self] e in
            guard let self, self.phase == .choix else { return }
            self.correctifPresent = e == .corrige
        }
    }

    func lancer() {
        guard phase == .choix, choixFait else { return }
        etapes = (reglages ? [Etape(id: "reglages", nom: "Factory settings (colors, image)", etat: .attente)] : [])
            + (avecFirmware ? [Etape(id: "firmware", nom: "Saved firmware", etat: .attente)] : [])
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
        case "firmware", "logo":
            let id = e.id
            maj(id, .enCours(0))
            abonnement = logoModel.$envoi.dropFirst().sink { [weak self] v in
                guard let self else { return }
                switch v {
                case .enCours(let e, let p):
                    let n = Double(BootLogoModel.EtapeEnvoi.allCases.count)
                    self.maj(id, .enCours((Double(e.rawValue) + (p ?? 0)) / n))
                case .fini:
                    self.maj(id, .fait); self.abonnement = nil
                    if id == "firmware" { self.edge.lireVersions(); self.firmwareRemis() }
                    DispatchQueue.main.async { self.suivante() }
                case .echec(let m): self.maj(id, .echec(m)); self.abonnement = nil; DispatchQueue.main.async { self.suivante() }
                case .aucun: break
                }
            }
            let lance = id == "logo" ? logoModel.remettreCorsair(garderCorrectif: !retirerCorrectif) : copie.map(logoModel.remettreSauvegarde) ?? false
            // refused before starting: the reason, unless the step has already reported it
            if !lance, abonnement != nil {
                abonnement = nil
                maj(id, .echec("cannot write right now (is another operation in progress?)")); suivante()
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
    @State private var empechement: String?
    /// A choice that writes to the display chip (factory settings do not).
    private var ecrit: Bool { r.avecFirmware || r.avecLogo || r.retirerCorrectif }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.counterclockwise.circle.fill").font(.system(size: 28)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.copieSeule ? "Put a firmware copy back" : "Display reset").font(.system(size: 14, weight: .semibold))
                    Text(r.phase == .choix ? (r.copieSeule ? "About 2 minutes." : "Choose what to restore to its original state.") : r.phase == .enCours ? "Do not unplug the Edge." : "Done.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            if r.phase == .choix, r.copieSeule {
                copieSeule
            } else if r.phase == .choix {
                Toggle(isOn: $r.reglages) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Factory settings").font(.system(size: 12))
                        Text("Mode, colors, brightness, contrast, sharpness. Presets P1–P3 are kept.").font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.toggleStyle(.checkbox)
                if r.copieURL != nil { firmware }
                Toggle(isOn: $r.logo) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Corsair boot logo").font(.system(size: 12))
                        Text(r.logoIndisponible ?? "Reads the screen's image again, then rewrites it with the original logo (≈ 1 min 30; the Edge's picture goes off twice).")
                            .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.toggleStyle(.checkbox).disabled(!r.logoDisponible || r.avecFirmware)
                if r.correctifPresent, !r.avecFirmware {
                    Toggle(isOn: $r.nettete) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Remove the sharp picture fix").font(.system(size: 12))
                            Text(r.avecLogo
                                 ? "Back to the original preferred mode (2560 × 720), in the same write as the logo."
                                 : "Back to the original preferred mode (2560 × 720). ≈ 2 min: the app reads the display chip, then rewrites it; the Edge's picture goes off several times. At your own risk.")
                                .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }.toggleStyle(.checkbox)
                }
                if ecrit { avertissementCable }
                // Never part of a reset: the app contains no Corsair firmware for the touch panel, and the panel
                // cannot be read back. Shown so that nobody expects it.
                Toggle(isOn: .constant(false)) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Touch panel firmware" + (r.edge.versions?.dalle.map { " (now \($0))" } ?? "")).font(.system(size: 12))
                        Text("Not restored automatically: the app contains no Corsair firmware. To put Corsair's firmware back, you need Corsair's updater: Firmware › Touch panel.")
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
            if r.phase == .choix, ecrit { AvisConditions(empechement: $empechement) }
            HStack {
                Spacer()
                if r.phase == .choix {
                    Button("Cancel") { r.fermer() }.keyboardShortcut(.cancelAction)
                    Button(r.copieSeule ? "Put back" : "Reset") { r.lancer() }.keyboardShortcut(r.copieSeule ? nil : .defaultAction).disabled(!r.choixFait || (ecrit && empechement != nil))
                } else {
                    Button("Close") { r.fermer() }.keyboardShortcut(.defaultAction).disabled(r.phase != .fini)
                }
            }
        }
        .padding(18)
        .frame(width: 380)
    }

    /// The only thing this window is about, when it was opened from the Firmware page.
    @ViewBuilder private var copieSeule: some View {
        DepuisVers(puce: .affichage, de: r.edge.versions?.affichage, vers: r.copie.map { $0.version + " (copy)" } ?? "—")
        if let e = r.firmwareIndisponible {
            Label(e, systemImage: "xmark.octagon.fill").font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("• \(r.copies.first { $0.url == r.copieURL }?.resume ?? "Copy"), with the boot logo it had then.")
                Text("• The current firmware is copied first. The Edge's picture goes off twice.")
                Text("• Do not unplug the Edge, and keep the Mac awake. At your own risk.")
            }
            .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
            avertissementCable
        }
    }

    @ViewBuilder private var avertissementCable: some View {
        if VoieEcriture.pour(EdgeFlasher.mcuLu) == .cableSeul {
            ConseilMiseAJour(taille: 10) { r.fermer() }
        }
    }

    /// The kept copy to put back: the first one of the installed version, another of the list, or a file.
    @ViewBuilder private var firmware: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle(isOn: Binding(get: { r.avecFirmware }, set: { r.firmware = $0 })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Saved display chip firmware").font(.system(size: 12))
                    Text(r.firmwareIndisponible
                         ?? "A copy kept by EdgeBar, with its own boot logo. ≈ 2 min, the Edge's picture goes off twice. At your own risk.")
                        .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.toggleStyle(.checkbox).disabled(r.firmwareIndisponible != nil)
            HStack(spacing: 6) {
                Picker("Copy", selection: Binding(get: { r.copieURL }, set: { if let u = $0 { r.choisirCopie(u) } })) {
                    ForEach(r.copies) { c in Text(c.nom).tag(Optional(c.url)) }
                }.labelsHidden()
                Button("Other…") {
                    if let u = MajCorsairWindow.choisirFichier("A firmware copy kept by EdgeBar (.bin).", types: ["bin"]) { r.choisirCopie(u); r.firmware = true }
                }
            }.controlSize(.small).padding(.leading, 20)
        }
    }
}

final class ReinitWindow {
    static let shared = ReinitWindow()
    private var window: NSWindow?

    /// Sheet of the EdgeBar window. It closes only through its own buttons (Close is off during the reset).
    /// `copie`: firmware copy chosen on the Firmware page, the only thing then put back.
    func show(edge: Model, copie: URL? = nil, firmwareRemis: @escaping () -> Void = {}) {
        if window?.sheetParent != nil { FenetreEdge.shared.show(); return }
        let modele = ReinitModel(edge: edge, copie: copie)
        modele.firmwareRemis = firmwareRemis
        let w = NSWindow(contentViewController: NSHostingController(rootView: ReinitView(r: modele)))
        w.title = "Reset"
        w.isReleasedWhenClosed = false
        modele.fermer = { [weak w] in FenetreEdge.shared.fermerFeuille(w) }
        window = w
        FenetreEdge.shared.feuille(w) { [weak self] in if self?.window === w { self?.window = nil } }
    }
}

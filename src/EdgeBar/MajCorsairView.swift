// "Corsair firmware" window: what Corsair's updater holds, one box per chip to choose what to install (ChoixCorsair.swift).
// Microcontroller and display chip: rehearsed on a simulated Edge (EdgeSimule.swift) with this very file, then written after a
// confirmation (ProtectionsMaj.swift); without a successful rehearsal, nothing is installed. Touch panel: afterwards, through its
// own installation (DalleTactileView.swift), and only if what comes before has succeeded.
import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

final class MajCorsairModel: ObservableObject {
    enum Phase: Equatable { case lecture, refuse(String), choix, confirmation, enCours, fini(ok: Bool, String) }
    /// A line of the progress: a step of Corsair's update, or the touch panel.
    enum Etape: Hashable {
        case copie, maj(MajCorsair.Etape), tactile
        var nom: String {
            switch self {
            case .copie: return "Copy the current firmware (picture off)"
            case .maj(let e): return e.nom
            case .tactile: return "Touch panel"
            }
        }
    }

    @Published var phase = Phase.lecture
    @Published private(set) var choix: ChoixCorsair
    @Published private(set) var etapes: [Etape] = []
    @Published private(set) var etape: Etape?
    @Published private(set) var progres: Double?
    /// Installation on the real Edge, not the test run.
    @Published private(set) var reel = false
    @Published var accord = false
    /// Why the installation cannot start now.
    @Published private(set) var empechement: String?
    /// The USB-C cable has to be unplugged and plugged back in.
    @Published private(set) var rebrancher = false
    /// The versions of the Edge are being read.
    @Published private(set) var lectureVersions = false

    let fichier: URL
    let interrompue = MilieuApp.interrompue
    private let edge: Model
    private let milieu: MilieuApp
    private var firmwares: ProgrammeCorsair.Firmwares?, tactile: [UInt8]?
    private var suivi: Set<AnyCancellable> = []
    /// Without a copy of the display chip nothing is written, unless the user then chooses to go on without.
    private var sansCopie = false
    var fermer: () -> Void = {}
    /// Called with the chips installed, and the version read back from the touch panel if it is one of them.
    var reussi: ([Puce], String?) -> Void = { _, _ in }

    init(fichier: URL, edge: Model) {
        self.fichier = fichier; self.edge = edge
        milieu = MilieuApp(edge: edge)
        choix = Self.choix(edge.versions)
        // read while the window is open: the boxes follow, until something is started
        edge.$versions.removeDuplicates().dropFirst().receive(on: DispatchQueue.main).sink { [weak self] v in
            guard let self, self.phase == .choix || self.phase == .lecture else { return }
            self.choix = Self.choix(v)
        }.store(in: &suivi)
        edge.$lectureVersions.receive(on: DispatchQueue.main).sink { [weak self] in self?.lectureVersions = $0 }.store(in: &suivi)
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { (try ProgrammeCorsair.lire(fichier), try ProgrammeCorsair.lireTactile(fichier)) }
            DispatchQueue.main.async {
                switch r {
                case .success(let f): self.firmwares = f.0; self.tactile = f.1; self.phase = .choix
                case .failure(let e): self.phase = .refuse("\(e)")
                }
            }
        }
    }

    private static func choix(_ v: FirmwareVersions?) -> ChoixCorsair {
        ChoixCorsair(versions: v ?? FirmwareVersions(), tactileSurChargeur: TouchFlasher.chargeurPresent, reprise: MilieuApp.reprise)
    }

    func basculer(_ p: Puce) { if phase == .choix { choix.basculer(p) } }

    /// Nothing of Corsair's update can be chosen: its test run is offered on its own.
    var essaiSeul: Bool { choix.plan.rien && !choix.lignes.contains { $0.puce != .dalle && $0.modifiable } }
    /// The display chip is written, and answers (not after an interrupted update): it is copied first.
    var copiePossible: Bool { choix.plan.affichage && !interrompue && edge.versions?.affichage != nil }
    var avecCopie: Bool { copiePossible && !sansCopie }
    /// The copy failed: nothing was written.
    var copieEchouee: Bool { if case .fini(false, _) = phase { return reel && etape == .copie }; return false }

    func continuerSansCopie() { sansCopie = true; confirmer() }

    /// The rehearsal first, when Corsair's update is part of the choice.
    func suite() { if choix.plan.rien { confirmer() } else { essayer(installer: true) } }

    func revenir() { sansCopie = false; phase = .choix; choix = Self.choix(edge.versions) }

    private func confirmer() { accord = false; reel = false; verifierConditions(); phase = .confirmation }

    func verifierConditions() {
        // a touch panel left on its bootloader can always be repaired
        let reparation = choix.plan.rien && TouchFlasher.chargeurPresent
        empechement = reparation ? (MisesAJour.puceOccupee ? ConditionsMaj(edgeOccupe: true).empechement : nil) : milieu.conditions().empechement
    }

    // MARK: Test run

    /// Always the whole update, from the original versions, whatever this Edge has. `installer`: once it has passed, the window
    /// asks for the confirmation at once.
    func essayer(installer: Bool = false) {
        guard let fw = firmwares, phase == .choix else { return }
        reel = false
        etapes = MajCorsair.Plan(mcu: true, affichage: true).etapes.map(Etape.maj)
        phase = .enCours; etape = etapes.first; progres = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let simule = EdgeSimule(mcu: MajCorsair.mcuAncien, affichage: MajCorsair.affichageAncien, image: fw.affichage)
            let maj = MajCorsair(liaison: simule, firmwares: fw)
            maj.rebrancher = { simule.rebrancher() }
            maj.progression = self.suivre()
            var ok = false, message: String
            do {
                try maj.executer()
                if let e = simule.ecart(fw) { message = "Test run failed: unexpected content (\(e))." }
                else {
                    ok = true
                    message = "Test run passed: \(simule.trames) messages sent to the simulated Edge, and both simulated chips hold the expected content. Nothing was sent to your Edge."
                }
            } catch { message = "Test run failed: \(error)" }
            DispatchQueue.main.async {
                if ok, installer { self.confirmer() } else { self.phase = .fini(ok: ok, message) }
            }
        }
    }

    // MARK: Installation

    func installer() {
        guard phase == .confirmation, accord, let fw = firmwares, let imageTactile = tactile else { return }
        let puces = choix.puces, plan = choix.plan, ecrire = BootLogoModel.journal()
        var parties: [(@escaping (String?) -> Void) -> Void] = [], versionTactile: String?
        verifierConditions()
        guard empechement == nil else { return }
        if !plan.rien {
            let s = SeanceMaj(milieu: milieu, firmwares: fw)
            s.mcuSeul = !plan.affichage
            do { try s.commencer(accord: accord) } catch { empechement = "\(error)"; return }
            parties.append { fini in self.executer(s, ecrire, fini) }
        }
        if choix.tactile {
            parties.append { fini in self.installerTactile(imageTactile, apresMaj: !plan.rien) { version, erreur in versionTactile = version; fini(erreur) } }
        }
        etapes = (avecCopie ? [.copie] : []) + plan.etapes.map(Etape.maj) + (choix.tactile ? [.tactile] : [])
        reel = true; phase = .enCours; etape = etapes.first; progres = nil
        ecrire("=== Corsair firmware: installation started (\(ChoixCorsair.noms(puces)))")
        ChoixCorsair.enchainer(parties) { faites, erreur in
            self.rebrancher = false
            if let erreur {
                ecrire("Corsair firmware: FAILED: \(erreur)")
                let avant = faites > 0 ? ChoixCorsair.noms(puces.filter { $0 != .dalle }) + ": installed.\nTouch panel: "
                    : self.choix.tactile && !plan.rien ? "The touch panel was not started.\n" : ""
                self.phase = .fini(ok: false, avant + erreur)
            } else {
                ecrire("=== Corsair firmware: done")
                self.phase = .fini(ok: true, "Done: \(ChoixCorsair.noms(puces)) installed."
                                   + (plan.affichage ? " A custom boot logo and the sharp picture fix can be written again from the EdgeBar window." : ""))
                self.reussi(puces, versionTactile)
            }
        }
    }

    /// Microcontroller, then display chip, on a thread of its own.
    private func executer(_ s: SeanceMaj, _ ecrire: @escaping (String) -> Void, _ fini: @escaping (String?) -> Void) {
        let version = edge.versions?.affichage
        s.journal = { ecrire("Corsair firmware: \($0)") }
        s.rebrancher = { DispatchQueue.main.async { self.rebrancher = true } }
        s.progression = suivre()
        if avecCopie {
            s.sauvegarder = {
                let u = try BootLogoModel.copierFirmware(journal: { ecrire("Corsair firmware: \($0)") }) { p in
                    DispatchQueue.main.async { if self.etape == .copie { self.progres = p } }
                }
                ecrire("Corsair firmware: copy of the current firmware kept: " + u.lastPathComponent)
                DispatchQueue.main.async { if self.etape == .copie { self.avancer(nil) } }
            }
        }
        Thread {
            var erreur: String?
            do {
                try autoreleasepool { try s.executer() }
                if !s.mcuSeul, let version { SauvegardeFirmware.epurer(version: version) }
            } catch let e { erreur = "\(e)" }
            DispatchQueue.main.async { s.finir(); fini(erreur) }
        }.start()
    }

    /// The touch panel, by its own installation. After Corsair's update the Edge has just restarted: waits for the panel to be
    /// there and for the versions to have been read, 60 s at most.
    private func installerTactile(_ image: [UInt8], apresMaj: Bool, _ fini: @escaping (_ version: String?, _ erreur: String?) -> Void) {
        etape = .tactile; progres = nil
        attendreTactile(jusqua: Date().addingTimeInterval(60), encore: apresMaj ? 5 : 0) { pret in
            guard pret else { return fini(nil, "the panel is not ready after the update. Nothing was written to it: install it from the Firmware page.") }
            DalleOperation.lancer(image: image, autoriserInconnue: false, edge: self.edge, etape: { self.suivre($0) }) { ok, msg, surChargeur in
                ok ? fini(msg, nil) : fini(nil, DalleOperation.echec(msg, surChargeur: surChargeur))
            }
        }
    }

    /// `encore`: seconds in a row during which everything must stay ready.
    private func attendreTactile(jusqua fin: Date, encore: Int, _ suite: @escaping (Bool) -> Void) {
        let pret = (TouchFlasher.applicationPresente || TouchFlasher.chargeurPresent) && !edge.lectureVersions && !MisesAJour.puceOccupee
        if pret, encore <= 0 { return suite(true) }
        guard Date() < fin else { return suite(false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.attendreTactile(jusqua: fin, encore: pret ? encore - 1 : 5, suite) }
    }

    // MARK: Progress

    /// The step after the current one.
    private func avancer(_ p: Double?) {
        if let i = etapes.firstIndex(where: { $0 == etape }), i + 1 < etapes.count { etape = etapes[i + 1]; progres = p }
    }

    private func suivre(_ e: TouchFlasher.Etape) {
        switch e {   // one write and two verifications of the same length
        case .ecriture(let p): progres = p / 3
        case .verification(let p): progres = (1 + p) / 3
        case .verificationFinale(let p): progres = (2 + p) / 3
        default: break
        }
    }

    /// Progress shown in the window, sent to the main thread only when it changes.
    private func suivre() -> (MajCorsair.Etape, Double?) -> Void {
        var affiche = (etape: MajCorsair.Etape?.none, pourcent: -1)
        return { e, p in
            let pc = p.map { Int($0 * 100) } ?? -1
            guard e != affiche.etape || pc != affiche.pourcent else { return }
            affiche = (e, pc)
            DispatchQueue.main.async { self.etape = .maj(e); self.progres = p; self.rebrancher = false }
        }
    }
}

struct MajCorsairView: View {
    @ObservedObject var d: MajCorsairModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.up.circle").font(.system(size: 26)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(d.phase == .choix ? "Choose what to install" : "Corsair firmware").font(.system(size: 14, weight: .semibold))
                    Text(d.fichier.lastPathComponent).font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            switch d.phase {
            case .lecture:
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking the file…").font(.system(size: 12)) }
            case .refuse(let motif):
                note("xmark.octagon.fill", .red, motif + " Nothing was sent to the Edge.")
            case .choix:
                if d.lectureVersions { HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Reading the versions…").font(.system(size: 11)) } }
                cases
                Text(d.choix.plan.rien ? "Nothing is written before you confirm." : "EdgeBar first rehearses the update on a simulated Edge, then asks you to confirm.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .confirmation:
                resume
                confirmation
            default: suivi
            }
            boutons
        }
        .padding(18)
        .frame(width: 440)
    }

    private var boutons: some View {
        HStack {
            if d.phase == .choix, d.essaiSeul {
                Button("Test run") { d.essayer() }.help("Rehearses the whole update on a simulated Edge. Nothing is written to yours.")
            }
            Spacer()
            switch d.phase {
            case .choix:
                Button("Cancel") { d.fermer() }.keyboardShortcut(.cancelAction)
                Button("Install…") { d.suite() }.keyboardShortcut(.defaultAction).disabled(d.choix.rien || d.lectureVersions)
            case .confirmation:
                Button("Back") { d.revenir() }
                Button("Cancel") { d.fermer() }.keyboardShortcut(.cancelAction)
                Button("Install") { d.installer() }.disabled(!d.accord || d.empechement != nil)   // no Return key
            default:
                if d.copieEchouee { Button("Install without a copy…") { d.continuerSansCopie() } }
                if case .fini = d.phase, !d.reel { Button("Back") { d.revenir() } }
                Button("Close") { d.fermer() }.keyboardShortcut(.defaultAction).disabled(d.phase == .enCours)
            }
        }
    }

    // MARK: Choice

    private var cases: some View {
        VStack(spacing: 0) {
            ForEach(d.choix.lignes, id: \.puce) { l in
                if l.puce != d.choix.lignes.first?.puce { Divider().padding(.leading, 36) }
                Toggle(isOn: Binding(get: { d.choix.coches.contains(l.puce) }, set: { _ in d.basculer(l.puce) })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(l.puce.nom).font(.system(size: 13))
                        Text(l.installee == l.nouvelle ? l.nouvelle : "\(l.installee ?? "not read") → \(l.nouvelle)").font(.system(size: 11, design: .monospaced))
                        if let n = l.note { Text(n).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }
                    .padding(.leading, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.checkbox)
                .disabled(!l.modifiable)
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
        }
        .background(FondGroupe())
    }

    // MARK: Confirmation

    private var resume: some View {
        VStack(spacing: 8) {
            ForEach(d.choix.lignes.filter { d.choix.coches.contains($0.puce) }, id: \.puce) { DepuisVers(puce: $0.puce, de: $0.installee, vers: $0.nouvelle) }
        }
    }

    @ViewBuilder private var confirmation: some View {
        let plan = d.choix.plan
        VStack(alignment: .leading, spacing: 6) {
            if !plan.rien {
                Text("• The Edge restarts several times. Do not unplug it unless asked, keep the Mac plugged in, open and awake.")
                if plan.affichage {
                    Text(d.avecCopie ? "• The current display chip firmware is first copied to this Mac (about 1 min). It can be put back from the Firmware page."
                                     : "• No copy of the current firmware will be kept.")
                    Text("• A custom logo and the sharp picture fix are erased.")
                }
                Text("• If it is cut, the Edge may stay black until you run it again with this file.")
            }
            if d.choix.tactile {
                Text("• Touch panel\(plan.rien ? "" : ", last"): about 1 minute, touch is off meanwhile and the picture may go off. Do not unplug the Edge.")
                Text("• Two-finger gestures do not work with Corsair's touch firmware. The current one cannot be copied; the open-source one can be installed again at any time.")
            }
        }
        .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
        Toggle(isOn: $d.accord) {
            Text("I understand: at my own risk, this is not Corsair's own method" + (plan.mcu ? ", and the previous microcontroller version cannot be brought back." : "."))
                .font(.system(size: 11, weight: .medium)).fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.checkbox)
        if let e = d.empechement { note("exclamationmark.triangle.fill", .orange, e) }
        Color.clear.frame(height: 0).onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in d.verifierConditions() }
    }

    // MARK: Progress

    @ViewBuilder private var suivi: some View {
        let rang = d.etapes.firstIndex { $0 == d.etape } ?? 0
        if !d.reel { Text("Test run on a simulated Edge").font(.system(size: 11)).foregroundStyle(.secondary) }
        ForEach(Array(d.etapes.enumerated()), id: \.element) { i, e in
            HStack(spacing: 6) {
                if case .fini(let ok, _) = d.phase, ok || i <= rang {
                    let bon = ok || i < rang
                    Image(systemName: bon ? "checkmark.circle.fill" : "xmark.octagon.fill").foregroundStyle(bon ? .green : .red)
                } else if i < rang {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                } else if i == rang, d.phase == .enCours {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "circle").foregroundStyle(.tertiary)
                }
                Text(e.nom).font(.system(size: 12))
                Spacer()
                if i == rang, d.phase == .enCours, let p = d.progres {
                    Text("\(Int(p * 100)) %").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        if d.rebrancher { note("cable.connector", .orange, "Unplug the Edge's USB-C cable, wait 10 seconds, then plug it back in.") }
        if case .fini(let ok, let m) = d.phase { note(ok ? "checkmark.seal.fill" : "xmark.octagon.fill", ok ? .green : .red, m) }
    }

    private func note(_ icone: String, _ couleur: Color, _ texte: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icone).foregroundStyle(couleur)
            Text(texte).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

final class MajCorsairWindow {
    static let shared = MajCorsairWindow()
    private var window: NSWindow?
    private weak var modele: MajCorsairModel?

    func show(_ fichier: URL, edge: Model, reussi: @escaping ([Puce], String?) -> Void) {
        guard !MilieuApp.enCours, modele?.phase != .enCours else { return FenetreEdge.shared.show() }
        if let w = window, w.sheetParent != nil { FenetreEdge.shared.fermerFeuille(w) }
        let d = MajCorsairModel(fichier: fichier, edge: edge)
        d.reussi = reussi
        let w = NSWindow(contentViewController: NSHostingController(rootView: MajCorsairView(d: d)))
        w.title = "Corsair Firmware"
        w.isReleasedWhenClosed = false
        d.fermer = { [weak w] in FenetreEdge.shared.fermerFeuille(w) }
        window = w; modele = d
        FenetreEdge.shared.feuille(w) { [weak self] in if self?.window === w { self?.window = nil } }
    }

    /// From the page of an Edge that is not detected: an interrupted update can leave it black until it is run again.
    static func reprendre(edge: Model) {
        guard let u = choisirFichier("Corsair's XENEON EDGE Firmware Updater (.exe, only read, never run).", types: ["exe"], copies: false) else { return }
        shared.show(u, edge: edge) { _, _ in }
    }

    static func choisirFichier(_ message: String, types: [String], copies: Bool = true) -> URL? {
        let p = NSOpenPanel()
        p.message = message
        p.prompt = "Choose"
        // no copy yet: the folder macOS remembers
        if copies, !SauvegardeFirmware.liste().isEmpty { p.directoryURL = SauvegardeFirmware.dossier }
        p.allowsMultipleSelection = false
        p.canChooseDirectories = false
        p.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) }
        NSApp.activate(ignoringOtherApps: true)
        return p.runModal() == .OK ? p.url : nil
    }
}

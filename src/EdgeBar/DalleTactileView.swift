// Touch panel firmware from the app:
//   - the open-source firmware (GPL-3.0), bundled with the app and verified by
//     hash; single-finger mouse without the app, multi-touch with the app;
//   - "Your own firmware": a file chosen in the Finder, installed AT THE USER'S OWN RISK
//     (for example to go back to a Corsair firmware they own). The app does not provide any Corsair firmware;
//   - Corsair's firmware: the one inside Corsair's own updater, which the user provides (ProgrammeCorsair.swift).
//     Only the image of the updater 1.0.0.14, recognized by its hash, is accepted.
// The panel cannot be read (its bootloader writes and compares, nothing else): the app keeps no copy of it and no longer
// modifies it with a patch. The write goes through TouchFlasher (full verifications, resumable after a stop), on
// a dedicated thread, in a window that follows each step.
import AppKit
import SwiftUI

final class DalleModel: ObservableObject {
    enum Source {
        case libre
        case fichier(nom: String, image: [UInt8])
        /// Corsair's firmware, taken from the updater `nom`.
        case corsair(nom: String, image: [UInt8])
    }
    enum EtatEtape: Equatable { case attente, enCours(Double?), fait, echec(String) }
    struct Etape: Identifiable { let id: String; let nom: String; var etat: EtatEtape }
    enum Phase { case confirmation, enCours, fini }

    @Published var phase = Phase.confirmation
    @Published var etapes: [Etape] = []
    @Published var resultat: String?
    @Published var risqueAccepte = false
    let source: Source
    let edge: Model
    var fermer: () -> Void = {}
    /// Called with the version read back from the panel once the installation has succeeded.
    var reussi: (String) -> Void = { _ in }
    static var ecritureEnCours = false

    init(source: Source, edge: Model) { self.source = source; self.edge = edge }

    var horsListe: Bool {
        if case .fichier(_, let img) = source { return TouchFlasher.identifier(img) == nil }
        return false
    }
    var titre: String {
        switch source {
        case .libre: return "Install open-source firmware"
        case .corsair: return "Install Corsair's touch firmware"
        case .fichier: return "Install another firmware"
        }
    }
    /// Version the panel will report, or the file's name.
    var vers: String {
        switch source {
        case .libre: return FirmwareLibre.version
        case .corsair(let nom, let img), .fichier(let nom, let img):
            return TouchFlasher.versionAttendue(img).flatMap { $0.isEmpty ? nil : $0 } ?? nom
        }
    }
    /// Description lines for the chosen file (name, size, hash, recognized or not).
    var descriptionFichier: [String] {
        guard case .fichier(let nom, let img) = source else { return [] }
        let h = TouchFlasher.sha256(img)
        return [nom,
                "\(img.count) bytes · SHA-256 \(h.prefix(16))…",
                TouchFlasher.identifier(img).map { "Recognized: \($0)" } ?? "Unknown to the app: its content cannot be verified."]
    }
    /// Both installations require the same checkbox: at your own risk, warranty lost, no way back without the file.
    var peutLancer: Bool {
        if case .libre = source { return risqueAccepte && FirmwareLibre.image() != nil }
        return risqueAccepte
    }

    func lancer() {
        guard phase == .confirmation, peutLancer else { return }
        let image: [UInt8], horsListe: Bool
        switch source {
        case .libre:
            guard let img = FirmwareLibre.image() else { return }
            image = img; horsListe = false
        case .fichier(_, let img):
            image = img; horsListe = self.horsListe
        case .corsair(_, let img):
            image = img; horsListe = false            // TouchFlasher refuses it if it is not in the allow list
        }
        etapes = [
            Etape(id: "entree", nom: "Switching the panel to its bootloader", etat: .attente),
            Etape(id: "effacement", nom: "Erase", etat: .attente),
            Etape(id: "ecriture", nom: "Write", etat: .attente),
            Etape(id: "verification", nom: "Verification", etat: .attente),
            Etape(id: "finale", nom: "Second verification", etat: .attente),
            Etape(id: "sortie", nom: "Restarting the panel", etat: .attente),
            Etape(id: "image", nom: "Edge display back on", etat: .attente),
        ]
        phase = .enCours
        DalleOperation.lancer(image: image, autoriserInconnue: horsListe, edge: edge, etape: { self.avancer($0) }) { ok, msg, surChargeur in
            self.terminer(ok: ok, msg: msg, surChargeur: surChargeur)
        }
    }

    /// Marks all steps before `id` as done, and `id` with the given state.
    private func jusqua(_ id: String, _ e: EtatEtape) {
        guard let k = etapes.firstIndex(where: { $0.id == id }) else { return }
        for i in 0..<k where etapes[i].etat != .fait { etapes[i].etat = .fait }
        etapes[k].etat = e
    }

    private func avancer(_ e: TouchFlasher.Etape) {
        switch e {
        case .entreeChargeur, .preuve: jusqua("entree", .enCours(nil))
        case .effacement: jusqua("effacement", .enCours(nil))
        case .ecriture(let p): jusqua("ecriture", .enCours(p))
        case .verification(let p): jusqua("verification", .enCours(p))
        case .verificationFinale(let p): jusqua("finale", .enCours(p))
        case .sortie: jusqua("sortie", .enCours(nil))
        case .retourApplication: jusqua("sortie", .fait)
        }
    }

    private func terminer(ok: Bool, msg: String, surChargeur: Bool) {
        if ok {
            jusqua("image", .fait)
            resultat = "Touch panel now on \(msg)."
            reussi(msg)
        } else {
            if let i = etapes.firstIndex(where: { if case .enCours = $0.etat { return true }; return false }) { etapes[i].etat = .echec(msg) }
            resultat = DalleOperation.echec(msg, surChargeur: surChargeur)
        }
        phase = .fini
    }
}

/// Installs an image on the panel, on a dedicated thread. If the panel stayed on its bootloader after a stop,
/// the installation resumes from the bootloader with the given image.
enum DalleOperation {
    static func echec(_ msg: String, surChargeur: Bool) -> String {
        surChargeur ? "Stopped: \(msg)\nThe panel stays on its bootloader: run the installation again to finish." : "\(msg)\nNothing was changed."
    }

    static func lancer(image: [UInt8], autoriserInconnue: Bool, edge: Model, etape: @escaping (TouchFlasher.Etape) -> Void,
                       fini: @escaping (_ ok: Bool, _ message: String, _ surChargeur: Bool) -> Void) {
        // it ends by putting the displays to sleep: never while another chip of the Edge is being read or written
        guard !MisesAJour.puceOccupee else {
            fini(false, "EdgeBar is already reading or writing the Edge: wait for it to finish.", false); return
        }
        let avant = edge.versions?.dalle ?? "unknown"
        let reprise = TouchFlasher.chargeurPresent
        // a panel left on its bootloader can always be repaired
        if !reprise, let e = MilieuApp.empechementEcriture { fini(false, e, false); return }
        DalleModel.ecritureEnCours = true
        let activite = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleDisplaySleepDisabled, .suddenTerminationDisabled, .automaticTerminationDisabled],
            reason: "Installing the XENEON EDGE touch panel firmware")
        edge.pauseTactile(true)                         // the app releases the panel during the write
        let journal = BootLogoModel.journal()
        Thread {
            let f = TouchFlasher()
            f.journal = { journal("touch panel: \($0)") }
            f.etape = { e in DispatchQueue.main.async { etape(e) } }
            var msg: String, ok = false, surChargeur = false, chargeurVisite = true
            do {
                journal("=== touch panel: installation from the app (installed: \(avant))\(reprise ? ", resuming from the bootloader" : "")\(autoriserInconnue ? ", image outside the allow list accepted by the user" : "")")
                msg = try reprise ? f.reprendreDepuisChargeur(image, autoriserInconnue: autoriserInconnue)
                                  : f.installer(image, autoriserInconnue: autoriserInconnue)
                ok = true
                journal("=== touch panel: done, version \(msg)")
            } catch let e as TouchFlasher.Erreur {
                msg = e.description; surChargeur = e.situation == .surChargeur
                chargeurVisite = reprise || e.situation != .rienTouche
                journal("FAILED touch panel: \(msg)")
            } catch { msg = "\(error)"; journal("FAILED touch panel: \(msg)") }
            DispatchQueue.main.async {
                DalleModel.ecritureEnCours = false
                ProcessInfo.processInfo.endActivity(activite)
                // Each pass through the bootloader can make the Edge lose its picture: put the displays to sleep, then wake them.
                if chargeurVisite && !surChargeur {
                    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset"); p.arguments = ["displaysleepnow"]; try? p.run()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    let w = Process(); w.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate"); w.arguments = ["-u", "-t", "2"]; try? w.run()
                    edge.pauseTactile(false)
                    edge.lireVersions()
                    fini(ok, msg, surChargeur)
                }
            }
        }.start()
    }
}

struct DalleView: View {
    @ObservedObject var d: DalleModel
    @State private var empechement: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "hand.tap.fill").font(.system(size: 26)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(d.titre).font(.system(size: 14, weight: .semibold))
                    Text(d.phase == .enCours ? "Do not unplug the Edge (≈ 1 min)." : d.phase == .fini ? "Done." : "About 1 minute.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            if d.phase == .confirmation {
                DepuisVers(puce: .dalle, de: d.edge.versions?.dalle, vers: d.vers)
                switch d.source {
                case .libre:
                    Text("Open-source firmware \(FirmwareLibre.version) (GPL-3.0 license), included with the app: single-finger mouse without the app, multi-touch (scrolling, zoom, two-finger right-click) with the app.")
                        .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                    if FirmwareLibre.image() == nil {
                        Text("The open-source firmware is missing from the app or has been altered: rebuild the app.").font(.system(size: 10)).foregroundStyle(.red)
                    }
                case .corsair(let nom, let img):
                    Text("Corsair's official touch firmware \(TouchFlasher.versionAttendue(img) ?? ""), read from \(nom). On the panel it was compared with, only the version number differs from the factory firmware v2.0.25.")
                        .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                    Text("Two-finger gestures stop working with it. You can install the open-source firmware again at any time.")
                        .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                case .fichier:
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(d.descriptionFichier, id: \.self) { Text($0).font(.system(size: 10).monospacedDigit()).fixedSize(horizontal: false, vertical: true) }
                    }
                }
                AvertissementFirmware(corsair: { if case .corsair = d.source { return true }; return false }(), fichierChoisi: { if case .fichier = d.source { return true }; return false }(), horsListe: d.horsListe)
                Toggle(isOn: $d.risqueAccepte) {
                    Text({ if case .corsair = d.source { return true }; return false }()
                         ? "I understand: this is not Corsair's own installation method, and I install this firmware at my own risk."
                         : "I understand: I install this firmware at my own risk, I lose the warranty, and without the file of my current firmware I cannot go back.")
                        .font(.system(size: 11, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(.checkbox)
                Text("During the write, touch stops responding and the Edge display may turn off; the app turns it back on at the end. If the process stops, the panel stays on its bootloader: just run the installation again.")
                    .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                AvisConditions(empechement: $empechement)
            } else {
                ForEach(d.etapes) { e in
                    VStack(alignment: .leading, spacing: 3) {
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
                        if case .enCours(let p?) = e.etat { ProgressView(value: p) }
                    }
                }
                if let r = d.resultat { Text(r).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true) }
            }
            HStack {
                Spacer()
                if d.phase == .confirmation {
                    Button("Cancel") { d.fermer() }.keyboardShortcut(.cancelAction)
                    Button("Install") { d.lancer() }.keyboardShortcut(.defaultAction).disabled(!d.peutLancer || (empechement != nil && !TouchFlasher.chargeurPresent))
                } else {
                    Button("Close") { d.fermer() }.keyboardShortcut(.defaultAction).disabled(d.phase != .fini)
                }
            }
        }
        .padding(18)
        .frame(width: 440)
    }
}

/// Warning shown before ANY change of the touch panel firmware, open-source firmware included.
struct AvertissementFirmware: View {
    var corsair = false
    let fichierChoisi: Bool
    let horsListe: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Text("Warning: proceed at your own risk").font(.system(size: 13, weight: .bold)).foregroundStyle(.red)
            }
            point("At your own risk.", corsair ? "The firmware is Corsair's, but EdgeBar installs it, not Corsair's program. Neither the app nor its authors can be held liable for a screen or touch panel that stops working."
                  : "This change is neither made nor supported by Corsair. Neither the app nor its authors can be held liable for a screen or touch panel that stops working.")
            if !corsair {
                point("You void the warranty.", "Replacing the touch panel firmware voids the Corsair warranty of the screen.")
                point("Going back needs Corsair's updater.", "The panel cannot be read back, and the app contains no Corsair firmware. EdgeBar can put Corsair's V2.0.26_RC19 back from Corsair's updater (Windows program, only read): download it BEFORE installing another firmware. Any other version needs its own file.")
            }
            if fichierChoisi {
                point(horsListe ? "File unknown to the app." : "Recognized file, but installed as is.",
                      "The app cannot know whether this file suits the touch panel. A wrong firmware can make touch unusable; if the panel no longer responds over USB, no firmware can be installed through the cable anymore and the screen will have to be opened.")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.red.opacity(0.6), lineWidth: 1))
    }

    private func point(_ titre: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("•").font(.system(size: 11, weight: .bold)).foregroundStyle(.red)
            Text({ () -> AttributedString in
                var t = AttributedString(titre + " "); t.font = .system(size: 11, weight: .bold)
                var d = AttributedString(detail); d.font = .system(size: 11)
                return t + d
            }()).fixedSize(horizontal: false, vertical: true)
        }
    }
}

final class DalleWindow {
    static let shared = DalleWindow()
    private var window: NSWindow?

    /// Sheet of the EdgeBar window. It closes only through its own buttons (Close is off during the installation).
    func show(_ source: DalleModel.Source, edge: Model, reussi: @escaping (String) -> Void) {
        if let w = window, w.sheetParent != nil {
            if DalleModel.ecritureEnCours { FenetreEdge.shared.show(); return }
            FenetreEdge.shared.fermerFeuille(w)
        }
        let m = DalleModel(source: source, edge: edge)
        m.reussi = reussi
        let w = NSWindow(contentViewController: NSHostingController(rootView: DalleView(d: m)))
        w.title = "Touch Panel"
        w.isReleasedWhenClosed = false
        m.fermer = { [weak w] in FenetreEdge.shared.fermerFeuille(w) }
        window = w
        FenetreEdge.shared.feuille(w) { [weak self] in if self?.window === w { self?.window = nil } }
    }
}

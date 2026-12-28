// Firmware page of the EdgeBar window: one group per chip, which opens on the versions it can take, and one place to choose a
// file, which EdgeBar recognizes by itself. What is shown is decided in CatalogueFirmware.swift; every installation opens its own
// window, with its warnings, its confirmation and its checks (DalleTactileView, MajCorsairView, Reinitialisation).
import AppKit
import SwiftUI

final class FirmwareModel: ObservableObject {
    static let shared = FirmwareModel()

    @Published var ouverte: Puce?
    @Published private(set) var raison: CatalogueFirmware.Raison?
    @Published private(set) var evenement: CatalogueFirmware.Evenement?
    /// Reading the file just chosen.
    @Published private(set) var lectureFichier = false
    /// Files recognized since EdgeBar was launched. Read again and checked again by the installation itself.
    @Published private(set) var programme: (url: URL, tactile: [UInt8])?
    @Published private var perso: (nom: String, image: [UInt8])?
    /// Copy chosen outside the folder of the copies.
    @Published private var autreCopie: SauvegardeFirmware.Entree?
    @Published private var copies: [SauvegardeFirmware.Entree] = []
    private let libre = FirmwareLibre.image() != nil

    func catalogue(_ m: Model) -> CatalogueFirmware {
        CatalogueFirmware(versions: m.versions ?? FirmwareVersions(), lecture: m.lectureVersions, copies: copies + [autreCopie].compactMap { $0 },
                          programme: programme != nil, perso: perso.map { ($0.nom, TouchFlasher.identifier($0.image)) },
                          libre: libre, chargeur: TouchFlasher.chargeurPresent, interrompue: MilieuApp.interrompue)
    }

    // MARK: Opening the page

    /// Starts afresh here rather than when leaving: the page would change while it goes away.
    func ouvrir(_ p: Puce? = nil, raison: CatalogueFirmware.Raison? = nil) {
        ouverte = p; self.raison = raison; evenement = nil
        Navigation.shared.aller(.firmware)
    }

    func actualiserCopies() {
        copies = SauvegardeFirmware.liste()
        if copies.contains(where: { $0.url == autreCopie?.url }) { autreCopie = nil }
    }

    // MARK: Actions

    func executer(_ a: CatalogueFirmware.Action, edge: Model) {
        evenement = nil
        switch a {
        case .choisirFichier: choisirFichier(edge)
        case .choisirCorsair(let p): choisirFichier(edge, pour: p)
        case .majCorsair:
            guard let programme else { return }
            MajCorsairWindow.shared.show(programme.url, edge: edge) { [weak self] puces, tactile in
                if let tactile { edge.versions?.dalle = tactile }          // read back from the panel by the installation
                self?.installe(ChoixCorsair.noms(puces) + " installed")
            }
        case .tactileLibre: installerTactile(.libre, edge)
        case .tactileCorsair:
            guard let programme else { return }
            installerTactile(.corsair(nom: programme.url.lastPathComponent, image: programme.tactile), edge)
        case .tactilePerso:
            guard let perso else { return }
            installerTactile(.fichier(nom: perso.nom, image: perso.image), edge)
        case .remettre(let u):
            ReinitWindow.shared.show(edge: edge, copie: u) { [weak self] in self?.installe("The copy is back on the display chip") }
        }
    }

    private func installerTactile(_ source: DalleModel.Source, _ edge: Model) {
        DalleWindow.shared.show(source, edge: edge) { [weak self] version in
            edge.versions?.dalle = version          // read back from the panel by the installation
            if self?.raison == .multipoint, FirmwareLibre.multipointALaDemande(version) { edge.multipoint = true }
            self?.installe("Touch panel: \(version) installed")
        }
    }

    private func installe(_ quoi: String) {
        actualiserCopies()
        evenement = .installe(quoi)
    }

    /// `pour`: chip whose Corsair firmware is asked for.
    private func choisirFichier(_ edge: Model, pour p: Puce? = nil) {
        guard !lectureFichier, let u = MajCorsairWindow.choisirFichier(p != nil
            ? "Corsair's XENEON EDGE Firmware Updater (.exe), downloaded from Corsair. It is only read, never run."
            : "Corsair's XENEON EDGE Firmware Updater (.exe, only read, never run), a touch panel firmware (.bin), or a copy made by EdgeBar (.bin).",
            types: p != nil ? ["exe"] : ["exe", "bin"], copies: false) else { return }
        lectureFichier = true
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { try FichierFirmware.reconnaitre(u) }
            DispatchQueue.main.async { self.recevoir(r, edge, pour: p) }
        }
    }

    private func recevoir(_ r: Result<FichierFirmware, Error>, _ edge: Model, pour p: Puce? = nil) {
        var suite: CatalogueFirmware.Action?
        withAnimation(.easeOut(duration: 0.2)) { suite = ranger(r, pour: p) }
        // chosen to be installed: its confirmation opens at once. Not possible now: its line in the list says why
        if let suite, Navigation.shared.page == .firmware, edge.connected, !MisesAJour.puceOccupee,
           suite == .majCorsair || catalogue(edge).propose(suite) {
            executer(suite, edge: edge)
        }
    }

    /// Adds the file to the lists. Returns what to open next.
    private func ranger(_ r: Result<FichierFirmware, Error>, pour p: Puce?) -> CatalogueFirmware.Action? {
        lectureFichier = false
        switch r {
        case .success(.corsair(let u, let tactile)):
            programme = (u, tactile)
            return p == .dalle ? .tactileCorsair : .majCorsair
        case .success(.tactile(let nom, let image)):
            perso = (nom, image); ouverte = .dalle
            return .tactilePerso
        case .success(.copie(let c)):
            let connue = copies.first { $0.url.standardizedFileURL == c.url.standardizedFileURL }
            if connue == nil { autreCopie = c }
            ouverte = .affichage
            return .remettre((connue ?? c).url)
        case .failure(let e): if Navigation.shared.page == .firmware { evenement = .refus("\(e)") }
        }
        return nil
    }
}

struct FirmwarePage: View {
    @ObservedObject var m: Model
    @ObservedObject var f = FirmwareModel.shared

    var body: some View {
        let c = f.catalogue(m)
        VStack(alignment: .leading, spacing: 12) {
            if let b = c.bandeau(raison: f.raison, evenement: f.evenement) { bandeau(b) }
            ForEach(Puce.allCases, id: \.self) { p in puce(p, c) }
            fichier(c)
        }
        .onAppear {
            f.actualiserCopies()
            if m.versions?.complet != true { m.lireVersions() }
        }
    }

    // MARK: Message at the top

    private func bandeau(_ b: CatalogueFirmware.Bandeau) -> some View {
        let teinte: Color = b.ton == .info ? .accentColor : b.ton == .succes ? .green : .red
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(b.titre).font(.system(size: 13, weight: .semibold))
                Text(b.detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let bouton = b.bouton {
                Button(bouton.nom) { f.executer(bouton.action, edge: m) }.buttonStyle(.borderedProminent)
                    .disabled(occupe(bouton.action))
            } else if b.ton == .succes {
                Button("Back to EdgeBar") { Navigation.shared.aller(.accueil) }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(teinte.opacity(0.14)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(teinte.opacity(0.35)))
    }

    // MARK: Chips

    private func puce(_ p: Puce, _ c: CatalogueFirmware) -> some View {
        let ouverte = f.ouverte == p, etat = c.etat(p)
        return VStack(spacing: 0) {
            Button { withAnimation(.easeOut(duration: 0.2)) { f.ouverte = ouverte ? nil : p } } label: {
                Ligne(icone: "cpu", teinte: .teal, titre: p.nom, sousTitre: "\(c.installee(p) ?? "—") · \(p.role)") {
                    HStack(spacing: 8) {
                        Text(etat.nom).font(.system(size: 12)).foregroundStyle(etat.aSignaler ? .orange : .secondary)
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(ouverte ? 90 : 0))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(ouverte ? "Hides the versions" : "Shows the versions")
            if ouverte {
                ForEach(c.versions(p)) { v in
                    Separateur()
                    version(v)
                }
            }
        }
        .background(FondGroupe())
    }

    private func version(_ v: CatalogueFirmware.Version) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(v.nom).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Text(v.detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if v.installee { Text("Installed").font(.system(size: 12)).foregroundStyle(.green) }
            if let b = v.bouton {
                Button(b.nom) { f.executer(b.action, edge: m) }.controlSize(.small).disabled(occupe(b.action))
            }
        }
        .padding(.leading, 44).padding(.trailing, 12).padding(.vertical, 7)
        .frame(minHeight: 40)
    }

    /// Nothing is installed while another operation uses the Edge.
    private func occupe(_ a: CatalogueFirmware.Action) -> Bool { a.demandeFichier ? f.lectureFichier : MisesAJour.puceOccupee }

    // MARK: File

    private func fichier(_ c: CatalogueFirmware) -> some View {
        Ligne(icone: "doc.fill", teinte: .blue, titre: c.programme ? "Corsair's updater" : "Firmware file",
              sousTitre: f.lectureFichier ? "Reading the file…" : c.programme ? "Recognized: its versions are in the lists above"
                : "Corsair's updater, your own touch firmware or a copy: EdgeBar recognizes it") {
            if f.lectureFichier { ProgressView().controlSize(.small) }
            if c.programme {
                Button("Install…") { f.executer(.majCorsair, edge: m) }.controlSize(.small).disabled(occupe(.majCorsair))
                    .help("Shows what this file holds, with a box per chip to choose what to install")
            }
            Button("Choose file…") { f.executer(.choisirFichier, edge: m) }.controlSize(.small).disabled(f.lectureFichier)
        }
        .background(FondGroupe())
        .help("EdgeBar contains no Corsair firmware and does not download any: you provide Corsair's updater (a Windows program, only read, never run).")
    }
}

/// What a confirmation is about: the chip, its version now and the one it will have.
struct DepuisVers: View {
    let puce: Puce
    let de: String?
    let vers: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(puce.nom).font(.system(size: 12, weight: .semibold))
            Text("\(de ?? "not read") → \(vers)").font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FondGroupe())
    }
}

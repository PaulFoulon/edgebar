// What the Firmware page shows (FirmwarePage.swift): for each chip of the Edge, its state and the versions that can be
// installed or put back; the message at the top of the page; and what a file chosen in the Finder is.
// Only decisions: nothing here talks to the Edge or writes anything. The installations themselves, with their confirmation and
// their checks, stay in DalleTactileView, MajCorsairView and Reinitialisation.
import Foundation

enum Puce: CaseIterable {
    case affichage, microcontroleur, dalle

    var nom: String {
        switch self {
        case .affichage: return "Display chip"
        case .microcontroleur: return "Microcontroller"
        case .dalle: return "Touch panel"
        }
    }
    var role: String {
        switch self {
        case .affichage: return "picture and boot logo"
        case .microcontroleur: return "sensor and Corsair channel"
        case .dalle: return "touch"
        }
    }
}

// MARK: - A file chosen in the Finder

/// Recognized by its content, never by its name.
enum FichierFirmware {
    /// Corsair's updater, with the touch panel firmware read from it.
    case corsair(URL, tactile: [UInt8])
    /// A firmware for the touch panel. Its shape is right; whether it suits the panel is not known.
    case tactile(nom: String, image: [UInt8])
    /// A copy of the display chip's firmware.
    case copie(SauvegardeFirmware.Entree)

    struct Inconnu: Error, CustomStringConvertible { let description: String }

    /// Reads the whole file: not on the main thread.
    static func reconnaitre(_ u: URL) throws -> FichierFirmware {
        guard let f = try? FileHandle(forReadingFrom: u) else { throw ProgrammeCorsair.Erreur.illisible }
        let debut = [UInt8]((try? f.read(upToCount: 2)) ?? Data())
        try? f.close()
        if debut == [0x4D, 0x5A] {                    // "MZ": a Windows program
            _ = try ProgrammeCorsair.lire(u)
            let image = try ProgrammeCorsair.lireTactile(u)
            guard TouchFlasher.formatAnormal(image) == nil, TouchFlasher.identifier(image) != nil else { throw ProgrammeCorsair.Erreur.autreVersion }
            return .corsair(u, tactile: image)
        }
        guard let taille = try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw ProgrammeCorsair.Erreur.illisible }
        if taille == BaseLocale.taille {              // larger than any touch panel firmware
            let s = try SauvegardeFirmware.charger(u)
            return .copie(.init(url: u, version: s.version, date: SauvegardeFirmware.entree(u)?.date ?? Date()))
        }
        guard taille <= TouchFlasher.tailleMax else { throw Inconnu(description: "It is neither Corsair's updater, nor a touch panel firmware, nor a copy made by EdgeBar.") }
        guard let d = try? Data(contentsOf: u) else { throw ProgrammeCorsair.Erreur.illisible }
        let image = [UInt8](d)
        if let e = TouchFlasher.formatAnormal(image) { throw Inconnu(description: e.prefix(1).uppercased() + e.dropFirst() + ".") }
        return .tactile(nom: u.lastPathComponent, image: image)
    }
}

// MARK: - The page

struct CatalogueFirmware {
    // MARK: What it depends on

    var versions = FirmwareVersions()
    /// The versions are being read: nothing is offered for a chip that has not answered yet.
    var lecture = false
    var copies: [SauvegardeFirmware.Entree] = []
    /// Corsair's updater has been chosen and recognized.
    var programme = false
    /// The user's own touch panel firmware: its name, and what EdgeBar knows it as.
    var perso: (nom: String, reconnu: String?)?
    /// The open-source firmware is in the app, intact.
    var libre = true
    /// The touch panel is on its bootloader (installation interrupted).
    var chargeur = false
    /// A Corsair update of this Edge was interrupted.
    var interrompue = false

    // MARK: Versions of a chip

    enum Action: Equatable {
        /// What Corsair's updater holds, with a box per chip.
        case majCorsair
        case tactileLibre, tactileCorsair, tactilePerso
        case remettre(URL)
        /// Asks for a file, which is then recognized.
        case choisirFichier
        /// Asks for Corsair's updater, to install this chip.
        case choisirCorsair(Puce)

        /// Only asks for a file.
        var demandeFichier: Bool { if case .choisirCorsair = self { return true }; return self == .choisirFichier }
    }
    struct Bouton: Equatable { let nom: String; let action: Action }
    struct Version: Identifiable, Equatable {
        let id: String
        let nom: String
        let detail: String
        var installee = false
        var bouton: Bouton?
    }

    private static func choisirCorsair(_ p: Puce) -> Bouton { Bouton(nom: "Choose Corsair's file…", action: .choisirCorsair(p)) }
    private func boutonCorsair(_ p: Puce) -> Bouton { programme ? Bouton(nom: "Install…", action: .majCorsair) : Self.choisirCorsair(p) }

    func installee(_ p: Puce) -> String? {
        switch p {
        case .affichage: return versions.affichage
        case .microcontroleur: return versions.microcontroleur
        case .dalle: return chargeur ? nil : versions.dalle
        }
    }

    /// What Corsair's update would write, or why it cannot.
    private var plan: Result<MajCorsair.Plan, Error> {
        Result { try MajCorsair.plan(affichage: versions.affichage, mcu: versions.microcontroleur) }
    }
    /// The same, once the versions have been read. Interrupted: the update is run again, and finds by itself what is left to write.
    var aMettreAJour: [Puce] {
        guard !lecture || (versions.affichage != nil && versions.microcontroleur != nil), case .success(let p) = plan else { return [] }
        return (p.mcu ? [.microcontroleur] : []) + (p.affichage ? [.affichage] : [])
    }

    func versions(_ p: Puce) -> [Version] {
        switch p {
        case .affichage: return versionsAffichage
        case .microcontroleur: return versionsMicro
        case .dalle: return versionsDalle
        }
    }

    /// The page has a button for this action now: the chip is there, read, and can take that version.
    func propose(_ a: Action) -> Bool { Puce.allCases.contains { versions($0).contains { $0.bouton?.action == a } } }

    private func enPlace(_ p: Puce, derniere: String, ancienne: String) -> Version {
        guard let v = installee(p) else { return Version(id: "installee", nom: "—", detail: lecture ? "Reading the version…" : "The version could not be read") }
        return Version(id: "installee", nom: v, detail: v == derniere ? "Corsair, latest known to EdgeBar" : v == ancienne ? "Corsair, older version" : "Unknown to EdgeBar", installee: true)
    }

    /// Corsair's latest version of the display chip or the microcontroller, when it is not the one installed.
    private func nouvelle(_ p: Puce, _ nom: String, detail: String) -> Version? {
        guard installee(p) != nom, !lecture || installee(p) != nil else { return nil }
        if !interrompue, case .failure(let e) = plan { return Version(id: "nouvelle", nom: nom, detail: "\(e)") }
        return Version(id: "nouvelle", nom: nom, detail: "Corsair, latest known to EdgeBar · " + detail, bouton: boutonCorsair(p))
    }

    private var versionsMicro: [Version] {
        let nouvelle = nouvelle(.microcontroleur, MajCorsair.mcuNouveau, detail: "no way back afterwards")
        return [enPlace(.microcontroleur, derniere: MajCorsair.mcuNouveau, ancienne: MajCorsair.mcuAncien),
                nouvelle ?? Version(id: "anciennes", nom: "Older versions", detail: "This chip cannot be copied or put back")]
    }

    private var versionsAffichage: [Version] {
        let avecMicro = aMettreAJour.contains(.microcontroleur)
        let nouvelle = nouvelle(.affichage, MajCorsair.affichageNouveau, detail: avecMicro ? "with the microcontroller" : "erases a custom logo")
        let l = copies.map { c -> Version in
            let id = "copie " + c.url.path
            // the exact reasons need the content of the copy: the window that puts it back gives them
            guard let v = versions.affichage else { return Version(id: id, nom: c.version, detail: c.resume) }
            guard v == c.version || VoieEcriture.pour(versions.microcontroleur) == .complete else {
                return Version(id: id, nom: c.version, detail: c.resume + " · this Edge's microcontroller cannot go back to it")
            }
            return Version(id: id, nom: c.version, detail: c.resume, bouton: Bouton(nom: "Put back…", action: .remettre(c.url)))
        }
        return [enPlace(.affichage, derniere: MajCorsair.affichageNouveau, ancienne: MajCorsair.affichageAncien)] + [nouvelle].compactMap { $0 }
            + (l.isEmpty ? [Version(id: "copies", nom: "Copies", detail: "None yet: EdgeBar makes one before each change to this chip")] : l)
    }

    private static let dalleUsine = "v2.0.25"

    private var versionsDalle: [Version] {
        let v = installee(.dalle)
        let presente = v != nil || chargeur          // without the panel, nothing can be installed
        func installer(_ a: Action, _ nom: String = "Install…") -> Bouton? { presente ? Bouton(nom: nom, action: a) : nil }

        var l: [Version] = []
        if chargeur {
            l.append(Version(id: "installee", nom: "—", detail: "Installation interrupted: install a firmware again to bring touch back"))
        } else if v != FirmwareLibre.version, v != ProgrammeCorsair.versionTactile {
            let detail = v == nil ? (lecture ? "Reading the version…" : "The version could not be read")
                : v == Self.dalleUsine ? "Corsair, factory version · EdgeBar cannot copy it"
                : FirmwareLibre.multipointALaDemande(v!) ? "Multi-touch · EdgeBar cannot copy it"
                : v!.hasSuffix("-mt") ? "Permanent multi-touch · EdgeBar cannot copy it" : "Unknown to EdgeBar, which cannot copy it"
            l.append(Version(id: "installee", nom: v ?? "—", detail: detail, installee: v != nil))
        }
        let libreEnPlace = v == FirmwareLibre.version, corsairEnPlace = v == ProgrammeCorsair.versionTactile
        l.append(Version(id: "libre", nom: FirmwareLibre.version,
                         detail: libre ? "Open source, shipped with EdgeBar · multi-touch" : "Missing from the app or altered: install EdgeBar again",
                         installee: libreEnPlace, bouton: libre ? installer(.tactileLibre, libreEnPlace ? "Reinstall…" : "Install…") : nil))
        l.append(Version(id: "corsair", nom: ProgrammeCorsair.versionTactile, detail: "Corsair, official · no multi-touch", installee: corsairEnPlace,
                         bouton: corsairEnPlace ? nil : programme ? installer(.tactileCorsair) : presente ? Self.choisirCorsair(.dalle) : nil))
        if let perso {
            l.append(Version(id: "perso", nom: perso.nom, detail: (perso.reconnu.map { "Your own file: \($0)" } ?? "Your own file") + " · at your own risk", bouton: installer(.tactilePerso)))
        } else {
            l.append(Version(id: "perso", nom: "Your own firmware", detail: "A .bin file for the touch panel · at your own risk", bouton: installer(.choisirFichier, "Choose file…")))
        }
        return l
    }

    // MARK: State of a chip

    enum Etat: Equatable {
        case lecture, nonLue, inconnue, interrompue, nouvelle
        /// Whose firmware it is. Never "up to date": EdgeBar does not ask Corsair, it only knows the versions it was made with.
        case libre, corsair, autre

        var nom: String {
            switch self {
            case .lecture: return "Reading…"
            case .nonLue: return "Not read"
            case .inconnue: return "Unknown version"
            case .interrompue: return "Interrupted"
            case .nouvelle: return "Update available"
            case .libre: return "Open source"
            case .corsair: return "Corsair"
            case .autre: return "Other"
            }
        }
        /// Something is waiting for the user: orange dot next to the version on the main page.
        var aSignaler: Bool { self == .nouvelle || self == .interrompue }
    }

    func etat(_ p: Puce) -> Etat {
        if p == .dalle ? chargeur : interrompue { return .interrompue }
        guard let v = installee(p) else { return lecture ? .lecture : .nonLue }
        switch p {
        case .affichage: return v == MajCorsair.affichageNouveau ? .corsair : v == MajCorsair.affichageAncien ? .nouvelle : .inconnue
        case .microcontroleur: return v == MajCorsair.mcuNouveau ? .corsair : v == MajCorsair.mcuAncien ? .nouvelle : .inconnue
        case .dalle:
            if v == FirmwareLibre.version { return .libre }
            if v.contains("-libre") { return .nouvelle }   // an earlier open-source firmware
            return v == ProgrammeCorsair.versionTactile || v == Self.dalleUsine ? .corsair : .autre
        }
    }

    // MARK: Multi-touch

    enum Multipoint { case possible, permanent, autreFirmware, interrompu, inconnu }
    var multipoint: Multipoint {
        if chargeur { return .interrompu }
        guard let v = versions.dalle else { return .inconnu }
        return FirmwareLibre.multipointALaDemande(v) ? .possible : v.hasSuffix("-mt") ? .permanent : .autreFirmware
    }

    // MARK: Message at the top of the page

    /// Why the page was opened.
    enum Raison { case multipoint }
    /// What happened last on the page.
    enum Evenement: Equatable { case refus(String), installe(String) }

    struct Bandeau: Equatable {
        enum Ton { case info, succes, erreur }
        let ton: Ton, titre: String, detail: String
        /// nil: back to the main page (`succes`), or nothing to do.
        var bouton: Bouton?
    }

    func bandeau(raison: Raison?, evenement: Evenement?) -> Bandeau? {
        switch evenement {
        case .refus(let motif): return Bandeau(ton: .erreur, titre: "This file cannot be used", detail: motif + " Nothing was written.")
        case .installe(let quoi):
            let detail = raison != .multipoint || multipoint == .inconnu ? "Checked on the Edge after the installation."
                : multipoint == .possible || multipoint == .permanent ? "Multi-touch is now on." : "EdgeBar knows no multi-touch in this firmware."
            return Bandeau(ton: .succes, titre: quoi, detail: detail)
        case nil: break
        }
        let installerLibre = libre ? Bouton(nom: "Install \(FirmwareLibre.version)…", action: .tactileLibre) : nil
        if chargeur {
            return Bandeau(ton: .info, titre: "The touch panel's installation was interrupted", detail: "Install a firmware again to bring touch back.", bouton: installerLibre)
        }
        if interrompue {
            return Bandeau(ton: .info, titre: "Corsair's update was interrupted", detail: "Run it again with the same file to finish it.",
                           bouton: programme ? Bouton(nom: "Update…", action: .majCorsair) : Self.choisirCorsair(.microcontroleur))
        }
        if raison == .multipoint, multipoint == .autreFirmware {
            return Bandeau(ton: .info, titre: "Multi-touch needs another touch firmware",
                           detail: "\(FirmwareLibre.version) is open source and shipped with EdgeBar. You can also choose your own file below.", bouton: installerLibre)
        }
        let puces = aMettreAJour
        guard programme, let premiere = puces.first else { return nil }
        return Bandeau(ton: .info, titre: puces.count > 1 ? "Two chips can be updated" : premiere.nom + " can be updated",
                       detail: (puces.count > 1 ? "Microcontroller, then display chip. " : "") + "The touch panel is left as it is.",
                       bouton: Bouton(nom: "Update…", action: .majCorsair))
    }
}

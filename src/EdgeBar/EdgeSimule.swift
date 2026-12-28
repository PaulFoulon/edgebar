// Simulated Edge for the test run and the tests of the Corsair update (MajCorsair.swift): no screen, nothing sent anywhere.
// Microcontroller bootloader reproduced from its code (image V1.00.23_RC19, 0x08000000–0x08003FFF): erased area, page
// order, page kept aside at 0x12800, validity marker written last. Display chip: the exchange described in EdgeFlasher.swift.
import Foundation

final class EdgeSimule: LiaisonMaj {
    /// What can go wrong (tests).
    struct Pannes {
        var reponsePerdue: Int?          // page whose reply is lost, once
        var pageRefusee: Int?            // page refused, once
        var toujoursRefuser = false
        var coupurePage: Int?            // power cut instead of this page
        var resetUSBManuel = false       // mode changes only after the cable is plugged in again (seen in a virtual machine)
        var resteEnChargeur = false      // never goes back to normal mode
        var affichageMuet: Int?          // the microcontroller stops asking from this position
        var demandePerdue: Int?          // the answer at this position is lost, once
    }
    var pannes = Pannes()

    static let marqueur: [UInt8] = [0x33, 0x77, 0xA5, 0x5A]
    static let posMarqueur = 0xBC00, posVersion = 0xBD1C, posValide = 0xBD50
    static let zoneAppli = 0x4000..<0x20000, zoneGardee = 0x12800..<0x12C00

    private(set) var mcu = [UInt8](repeating: 0xFF, count: 0x20000)
    private(set) var affichage = [UInt8](repeating: 0xFF, count: 1 << 20)
    private(set) var mode: MajCorsair.Mode = .normal
    private(set) var absent = false
    private(set) var heure: TimeInterval = 0
    private(set) var trames = 0
    private(set) var parasites = 0
    private let versionsAffichage: [(sha: String, version: String)]
    private var versionAffichage: String?
    private var enAttente: MajCorsair.Mode?
    private var file: [[UInt8]] = []
    private var page = 0, gardeMarqueur: [UInt8] = []
    private var ecriture: (taille: Int, pos: Int, prochaine: TimeInterval)?

    init(mcu version: String, affichage: String?, image: [UInt8]) {
        versionAffichage = affichage
        versionsAffichage = [(ProgrammeCorsair.sha256(image), MajCorsair.affichageNouveau)]
        poser(Array("SM32,01,SC,SQ,Coruscant LCD,\(version)".utf8) + [0], Self.posVersion)
        poser(Self.marqueur, Self.posMarqueur)
        poser([0xFF, 0xFF, 0xA5, 0x5A], Self.posValide)
        // landmarks, to check what the update must not touch
        poser([UInt8](repeating: 0xB0, count: 0x4000), 0)
        poser([UInt8](repeating: 0x5E, count: 0x400), Self.zoneGardee.lowerBound)
    }

    private func poser(_ d: [UInt8], _ a: Int) { mcu.replaceSubrange(a..<(a + d.count), with: d) }

    var firmwareValide: Bool {
        Array(mcu[Self.posMarqueur..<(Self.posMarqueur + 4)]) == Self.marqueur
            && Array(mcu[Self.posValide..<(Self.posValide + 4)]) == [0xFF, 0xFF, 0xA5, 0x5A]
    }

    /// Unplugged, then plugged back in.
    func rebrancher() {
        file = []; page = 0; ecriture = nil; absent = false
        if let m = enAttente { mode = m; enAttente = nil }
        if !firmwareValide || pannes.resteEnChargeur && mode == .chargeur { mode = .chargeur }
    }

    private func passer(_ m: MajCorsair.Mode) { enAttente = m; if !pannes.resetUSBManuel { rebrancher() } }

    // MARK: LiaisonMaj

    func attendre(_ m: MajCorsair.Mode, _ delai: TimeInterval) -> Bool {
        if !absent, mode == m { return true }
        heure += delai
        return false
    }

    func versions() -> (affichage: String?, mcu: String?) {
        guard !absent, mode == .normal, ecriture == nil else { return (nil, nil) }
        let t = mcu[Self.posVersion..<(Self.posVersion + 48)].prefix { $0 != 0 }
        return (versionAffichage, String(decoding: t, as: UTF8.self).split(separator: ",").last.map(String.init))
    }

    func recevoir(_ delai: TimeInterval) -> [UInt8]? {
        if !file.isEmpty { heure += 0.001; return file.removeFirst() }
        if !absent, let e = ecriture, e.pos < pannes.affichageMuet ?? .max, e.prochaine - heure <= delai {
            heure = max(heure, e.prochaine)
            ecriture!.prochaine = heure + 0.05   // asked again every 50 ms
            // 60 bytes at a time, up to the end of the 256-byte page
            let n = min(60, 256 - e.pos % 256)
            return MajCorsair.trame([0x01, 0x21, UInt8(n), 0] + (0..<4).map { UInt8(e.pos >> (8 * $0) & 0xFF) })
        }
        heure += delai
        return nil
    }

    func envoyer(_ r: [UInt8]) -> Bool {
        guard !absent, r.count == 64, r[0] == 0x01 else { return false }
        trames += 1
        if mode == .chargeur { if r[1] == 0x0C { recevoirPage(r) }; return true }
        if ecriture != nil { recevoirMorceau(r); return true }
        switch r[1] {
        case 0x0B: passer(.chargeur)
        case 0x20:
            let t = (0..<4).reduce(0) { $0 | Int(r[6 + $1]) << (8 * $1) }
            let efface = min((t + 0xFFFF) / 0x10000 * 0x10000, affichage.count)   // whole 64 KB blocks, before any data
            affichage.replaceSubrange(0..<efface, with: [UInt8](repeating: 0xFF, count: efface))
            versionAffichage = nil
            ecriture = (t, 0, heure + 0.05)
        default: break
        }
        return true
    }

    private func recevoirPage(_ r: [UInt8]) {
        let p = Int(r[3]) << 8 | Int(r[4]), n = max(0, min(58, Int(r[5]) - 2))
        if pannes.coupurePage == p { pannes.coupurePage = nil; absent = true; return }
        if p == 0xFFFF {
            if gardeMarqueur.count == 4 { poser(gardeMarqueur, Self.posMarqueur) }
            passer(.normal)
            return
        }
        let refusee = pannes.toujoursRefuser || pannes.pageRefusee == p || (p != 0 && p != page + 1)
        if refusee { if pannes.pageRefusee == p { pannes.pageRefusee = nil }; repondre(2); return }
        if p == 0 {
            for a in Self.zoneAppli where !Self.zoneGardee.contains(a) { mcu[a] = 0xFF }
            gardeMarqueur = []
        }
        page = p
        for i in 0..<n {
            let a = p * MajCorsair.taillePage + i, v = ~r[6 + i]
            guard Self.zoneAppli.contains(a), !Self.zoneGardee.contains(a) else { continue }
            if (Self.posMarqueur..<(Self.posMarqueur + 4)).contains(a) { gardeMarqueur.append(v) } else { mcu[a] = v }
        }
        if pannes.reponsePerdue == p { pannes.reponsePerdue = nil; return }
        repondre(0)
    }

    private func repondre(_ etat: UInt8) { file.append(MajCorsair.trame([0x01, 0x0C, etat])) }

    private func recevoirMorceau(_ r: [UInt8]) {
        guard var e = ecriture else { return }
        guard r[1] == 0x21 else { parasites += 1; return }
        if pannes.demandePerdue == e.pos { pannes.demandePerdue = nil; return }
        let n = min(Int(r[2]), 60, e.taille - e.pos)
        affichage.replaceSubrange(e.pos..<(e.pos + n), with: r[4..<(4 + n)])
        e.pos += n
        e.prochaine = heure + 0.004
        ecriture = e
        if e.pos >= e.taille {
            ecriture = nil
            let sha = ProgrammeCorsair.sha256(affichage[0..<e.taille])
            versionAffichage = versionsAffichage.first { $0.sha == sha }?.version
        }
    }

    // MARK: Check of the result

    /// Compares the simulated chips with the images. nil: exactly what is expected.
    func ecart(_ fw: ProgrammeCorsair.Firmwares) -> String? {
        for a in 0..<mcu.count {
            let voulu: UInt8 = a < 0x4000 ? 0xB0 : Self.zoneGardee.contains(a) ? 0x5E : a < fw.mcu.count ? fw.mcu[a] : 0xFF
            if mcu[a] != voulu { return String(format: "microcontroller, byte 0x%X", a) }
        }
        if Array(affichage[0..<fw.affichage.count]) != fw.affichage { return "display chip" }
        return nil
    }
}

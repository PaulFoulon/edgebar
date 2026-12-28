// Corsair firmware update from the Mac (microcontroller, then display chip), with the images of Corsair's own updater
// chosen by the user (ProgrammeCorsair.swift). The engine below talks to a LiaisonMaj: the simulated Edge
// (EdgeSimule.swift) for the test run, or a real one (LiaisonUSB.swift), protected by ProtectionsMaj.swift.
//
// Microcontroller, protocol read offline (Corsair's library for the sender, the bootloader's code for the receiver):
//   → 01 0B                                  normal mode (1B1C:1D0D): go to the bootloader (1B1C:1FFF)
//   → 01 0C 00 <page, big-endian> <n + 2> <n bytes, each inverted> <2 bytes the bootloader ignores>
//   ← 01 0C <0 accepted, 2 refused>
//   → 01 0C 00 FF FF 00                      end: validates the firmware and restarts, no reply
// Bootloader rules that make the update repeatable:
//   - it only erases and writes 0x08004000–0x0801FFFF: never itself, although the image contains a copy of it;
//   - page 0 erases that area and starts over, at any time; any other page must follow the previous one;
//   - the marker that makes the firmware valid is written only by the end frame. Interrupted before it, the
//     microcontroller stays on its bootloader, even after a power cut: the update can be run again;
//   - it checks NOTHING else: the end frame is accepted even if pages are missing. Hence: the end frame is only sent once
//     every page of one single pass has been accepted. A page without a reply is never sent again on its own (it may have
//     been written): the pass starts over from page 0.
// Display chip: same exchange as EdgeFlasher.swift.
import Foundation

/// Link to the Edge's microcontroller. Reports of 64 bytes, first byte 01.
protocol LiaisonMaj: AnyObject {
    func envoyer(_ rapport: [UInt8]) -> Bool
    /// Next report received, waiting at most `delai` seconds.
    func recevoir(_ delai: TimeInterval) -> [UInt8]?
    func attendre(_ mode: MajCorsair.Mode, _ delai: TimeInterval) -> Bool
    func versions() -> (affichage: String?, mcu: String?)
    /// Clock of the link, in seconds (the simulation does not really wait).
    var heure: TimeInterval { get }
}

final class MajCorsair {
    enum Mode { case normal, chargeur }
    enum Etape: Int, CaseIterable {
        case chargeur, mcu, redemarrage, affichage, controle
        var nom: String {
            switch self {
            case .chargeur: return "Switching the microcontroller to its bootloader"
            case .mcu: return "Microcontroller"
            case .redemarrage: return "Restarting the microcontroller"
            case .affichage: return "Display chip"
            case .controle: return "Reading the versions again"
            }
        }
    }
    struct Erreur: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }

    static let mcuAncien = "V1.00.20", mcuNouveau = "V1.00.23_RC19"
    static let affichageAncien = "20250714V1", affichageNouveau = "0501V_RC21"

    /// An update that was interrupted, and what it was writing: it is run again as it was chosen.
    enum Reprise: Equatable { case deuxPuces, mcuSeul }

    // MARK: What there is to do

    struct Plan: Equatable {
        let mcu: Bool, affichage: Bool
        var rien: Bool { !mcu && !affichage }
        var etapes: [Etape] {
            (mcu ? [.chargeur, .mcu, .redemarrage] : []) + (affichage ? [.affichage] : []) + (rien ? [] : [.controle])
        }
    }

    /// Only the known versions are accepted: never an unknown version, never a way back. A display chip without a version
    /// is one whose write was interrupted (no valid image, it does not start): repaired, through an up-to-date
    /// microcontroller only, which writes it without needing its firmware. An old one is updated first (black Edge after a
    /// logo write cut on a V1.00.20, see VoieEcriture), then the versions are read again.
    static func plan(affichage: String?, mcu: String?) throws -> Plan {
        if affichage == nil, mcu == mcuNouveau || mcu == mcuAncien { return Plan(mcu: mcu != mcuNouveau, affichage: true) }
        guard let affichage, let mcu else { throw Erreur("The versions of this Edge could not be read.") }
        guard [mcuAncien, mcuNouveau].contains(mcu) else { throw Erreur("Microcontroller \(mcu): version unknown to EdgeBar, no update possible.") }
        guard [affichageAncien, affichageNouveau].contains(affichage) else { throw Erreur("Display chip \(affichage): version unknown to EdgeBar, no update possible.") }
        return Plan(mcu: mcu != mcuNouveau, affichage: affichage != affichageNouveau)
    }

    // MARK: Frames

    static let taillePage = 48
    static let trameChargeur = trame([0x01, 0x0B])
    static let trameFin = trame([0x01, 0x0C, 0x00, 0xFF, 0xFF, 0x00])
    static func nombrePages(_ img: [UInt8]) -> Int { (img.count + taillePage - 1) / taillePage }

    static func trame(_ d: [UInt8]) -> [UInt8] { d + [UInt8](repeating: 0, count: 64 - d.count) }

    static func tramePage(_ img: [UInt8], _ page: Int) -> [UInt8] {
        let d = img[(page * taillePage)..<min(img.count, (page + 1) * taillePage)]
        return trame([0x01, 0x0C, 0x00, UInt8(page >> 8), UInt8(page & 0xFF), UInt8(d.count + 2)] + d.map { ~$0 }
                     + [.random(in: 1...254), .random(in: 1...254)])   // like Corsair's program
    }

    static func trameAffichage(_ taille: Int) -> [UInt8] {
        trame([0x01, 0x20, 0x44, 0x33, 0x22, 0x11] + (0..<4).map { UInt8(taille >> (8 * $0) & 0xFF) })
    }

    // MARK: Update

    private let l: LiaisonMaj
    private let fw: ProgrammeCorsair.Firmwares
    var journal: (String) -> Void = { _ in }
    var progression: (Etape, Double?) -> Void = { _, _ in }
    /// The USB-C cable must be unplugged and plugged back in (the microcontroller only changes mode on a USB reset).
    var rebrancher: () -> Void = {}
    /// Only the microcontroller: the display chip is left as it is.
    var mcuSeul = false
    static let passesMax = 3

    init(liaison: LiaisonMaj, firmwares: ProgrammeCorsair.Firmwares) { l = liaison; fw = firmwares }

    /// Whole update (or `mcuSeul`). Blocking.
    func executer() throws {
        guard fw.mcu.count == ProgrammeCorsair.imageMcu.taille, fw.affichage.count == ProgrammeCorsair.imageAffichage.taille else {
            throw Erreur("Unexpected image size.")
        }
        // Just plugged in, the Edge takes a moment to appear, in either mode: look for both until one is there.
        let limite = l.heure + 8
        var mode: Mode?
        while mode == nil, l.heure < limite {
            if l.attendre(.chargeur, 0) { mode = .chargeur } else if l.attendre(.normal, 1) { mode = .normal }
        }
        if mode == .chargeur {
            // Left there by an interrupted update: the versions cannot be read, but writing the microcontroller is the way out.
            journal("the microcontroller is already on its bootloader")
            try ecrireMcu()
        } else {
            guard mode == .normal else { throw Erreur("XENEON EDGE not found, or more than one connected. Nothing was written.") }
            let v = lireVersions()
            let p = try Self.plan(affichage: v.affichage, mcu: v.mcu)
            if p.mcu {
                progression(.chargeur, nil)
                // It may restart before confirming the frame: a send reported as failed is judged on what the Edge does.
                guard l.envoyer(Self.trameChargeur) || l.attendre(.chargeur, 5) else { throw Erreur("The Edge did not take the request. Nothing was written.") }
                guard basculer(.chargeur, 20) else {
                    throw Erreur("The microcontroller did not go to its bootloader. Nothing was written.")
                }
                try ecrireMcu()
            }
        }
        // Read again: the display chip is only written through a microcontroller in the version checked.
        var v = lireVersions()
        guard v.mcu == Self.mcuNouveau else { throw Erreur("Microcontroller \(v.mcu ?? "not read") instead of \(Self.mcuNouveau): the display chip was not written.") }
        if !mcuSeul, try Self.plan(affichage: v.affichage, mcu: v.mcu).affichage { try ecrireAffichage() }
        progression(.controle, nil)
        let fin = l.heure + 90
        repeat {
            v = l.versions()
            if mcuSeul || v.affichage == Self.affichageNouveau, v.mcu == Self.mcuNouveau { return }
            _ = l.recevoir(1)
        } while l.heure < fin
        throw Erreur("Everything was sent, but the Edge answers display chip \(v.affichage ?? "not read"), microcontroller \(v.mcu ?? "not read").")
    }

    /// Up to 5 reads, 1 s apart: a display chip that is just slow to start must not be taken for one without an image.
    private func lireVersions() -> (affichage: String?, mcu: String?) {
        var v = l.versions()
        for _ in 0..<4 where v.affichage == nil || v.mcu == nil { _ = l.recevoir(1); v = l.versions() }
        return v
    }

    private func basculer(_ m: Mode, _ delai: TimeInterval) -> Bool {
        if l.attendre(m, delai) { return true }
        rebrancher()
        return l.attendre(m, 180)
    }

    private func ecrireMcu() throws {
        let n = Self.nombrePages(fw.mcu)
        for passe in 1...Self.passesMax {
            if let motif = passeMcu(n) {
                journal("pass \(passe): \(motif)")
                guard l.attendre(.chargeur, 5) else { break }
                while l.recevoir(0.5) != nil {}   // a late reply must not be taken for that of the next pass
                continue
            }
            progression(.redemarrage, nil)
            guard l.envoyer(Self.trameFin) || l.attendre(.normal, 5) else {   // same as above
                journal("pass \(passe): end frame not sent")
                guard l.attendre(.chargeur, 5) else { break }
                continue
            }
            guard basculer(.normal, 30) else { break }
            return
        }
        throw Erreur("The microcontroller could not be written. It stays on its bootloader: unplug the Edge for 10 seconds, plug it back in, then run the update again.")
    }

    /// Sends every page once. nil: all accepted, in order.
    private func passeMcu(_ n: Int) -> String? {
        for page in 0..<n {
            guard l.envoyer(Self.tramePage(fw.mcu, page)) else { return "page \(page) not sent" }
            let fin = l.heure + 3
            var reponse: UInt8?
            while reponse == nil, l.heure < fin {
                guard let r = l.recevoir(fin - l.heure) else { break }
                if r.count > 2, r[0] == 0x01, r[1] == 0x0C { reponse = r[2] }
            }
            guard let reponse else { return "no reply to page \(page)" }
            guard reponse == 0 else { return "page \(page) refused" }
            progression(.mcu, Double(page + 1) / Double(n))
        }
        return nil
    }

    private func ecrireAffichage() throws {
        let img = fw.affichage
        let secours = "The Edge may stay black: unplug it for 10 seconds, plug it back in, then run the update again."
        progression(.affichage, 0)
        guard l.envoyer(Self.trameAffichage(img.count)) else { throw Erreur("The Edge did not take the request. The display chip was not written.") }
        // The microcontroller asks for each piece, again every 50 ms without a reply, and does not check which piece it gets:
        // a repeated request is answered again only after 250 ms, and only the next piece or the same one is ever sent.
        var suivant = 0, dernier: (pos: Int, quand: TimeInterval)?
        var avance = l.heure
        while true {
            guard l.heure - avance < 20 else { throw Erreur("The Edge stopped asking for data at \(suivant * 100 / img.count) %. " + secours) }
            guard let r = l.recevoir(1) else {
                if suivant >= img.count { return }   // all sent, and nothing asked again for a second
                continue
            }
            guard r.count >= 8, r[0] == 0x01, r[1] == 0x21 else { continue }
            let voulu = Int(r[2]) | Int(r[3]) << 8
            let pos = Int(r[4]) | Int(r[5]) << 8 | Int(r[6]) << 16 | Int(r[7]) << 24
            let repete = pos == dernier?.pos
            guard (1...60).contains(voulu), pos == suivant || repete else {
                throw Erreur("Unexpected request from the Edge. " + secours)
            }
            if repete, let d = dernier, l.heure - d.quand < 0.25 { continue }
            let n = min(voulu, img.count - pos)
            guard l.envoyer(Self.trame([0x01, 0x21, UInt8(n), 0] + img[pos..<(pos + n)])) else { continue }
            dernier = (pos, l.heure)
            if !repete { suivant = pos + n; avance = l.heure }
            progression(.affichage, Double(suivant) / Double(img.count))
        }
    }
}

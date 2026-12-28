// Writes the XENEON EDGE display chip (Realtek RTD2555, Zbit ZB25VQ80A flash) sector by sector OVER THE VIDEO CABLE
// (the chip's ISP on I²C address 0x4A, over DP AUX), without the microcontroller: only the 4 KB sectors that change are
// erased and programmed (logo: 4 sectors in ≈ 12 s; sharp picture fix: 1 sector), instead of the whole 512 KB image.
// Validated on the screen on 11 Dec 2026 with a research tool: one sector, then the whole logo rewritten identically, then
// the logo changed (rocket → Corsair), the rest of the flash unchanged each time.
//
// How, with the microcontroller V1.00.23_RC19's own sequences (read in its firmware):
//   - write protection (WP#) raised like the microcontroller: chip ID through the chip's internal register port (F4/F5),
//     then registers A and B of its chip table set to 1, and put back at the end;
//   - flash protection lifted in the VOLATILE status register only (50h + 01h = 00): the permanent register is never
//     written. The starting state is put back exactly: FC (set by the chip after it saves its settings) or 04 (left by
//     the microcontroller after its own writes); any other state: unavailable;
//   - erase 20h (command B8), program 32 bytes at a time (0x71, 0x64–0x66, queue 0x70, 0x6F = A0), read back + chip CRC,
//     up to 3 attempts per sector;
//   - before writing, the whole chip is compared with the image the app has just read in full (chip CRC of each 4 KB
//     sector); after, with the image written.
// Every register write goes through GardeSecteurs: an erase or a program is only possible in the "armed" sector, and only
// the sectors the caller allows can be armed (logo, EDID, backup copy of the Corsair logo).
// If the chip leaves ISP mode by itself (it restarted: bit 7 of 0x6F at 0, or 0x60 = 5E, the command its firmware
// leaves), nothing more is sent.
// The app falls back on the microcontroller (EdgeFlasher) whenever this path is unavailable or fails.
// Also the app's full read of the chip (RTDSecteurs.lireTout, read-only), with 1 KB reads: 512 KB in ≈ 45 s.
//
// No dependency on the rest of the app: the link to the chip is a protocol (LiaisonISP), real in LiaisonAV.swift,
// simulated in src/EdgeBar/Tests/EcritureSecteurs.
import Foundation

// MARK: Link to the chip

/// I²C link to the chip's ISP (address 0x4A): register reads and writes, and the 0x70 queue (flash data).
protocol LiaisonISP: AnyObject {
    func lire(_ r: UInt8) -> UInt8?
    func lireBloc(_ r: UInt8, _ n: Int) -> [UInt8]?
    func ecrire(_ r: UInt8, _ v: UInt8) -> Bool
    func ecrireBloc(_ r: UInt8, _ d: [UInt8]) -> Bool
    /// Waits `secondes` (the simulation does not wait).
    func pause(_ secondes: Double)
}

/// CRC-8 computed by the chip over its flash (polynomial 0x07, initial value 0).
func crc8Puce<S: Sequence>(_ d: S) -> UInt8 where S.Element == UInt8 {
    var c: UInt8 = 0
    for b in d { c ^= b; for _ in 0..<8 { c = c & 0x80 != 0 ? (c << 1) ^ 0x07 : c << 1 } }
    return c
}

// MARK: Chips, filters

/// Realtek chips of the microcontroller V1.00.23_RC19's table (initial data of its RAM, 0x2000025C; search 0x0800CC88;
/// registers set in 0x0800CB80): name, ID, register A (set to 1) and B (1 = WP# high). Entry 0 is its "unknown" default,
/// which this code refuses. The Edge's chip: RTD2555 (D004), A = 0x1012, B = 0xFE02.
enum PucesRealtek {
    static let table: [(nom: String, id: UInt16, a: UInt16, b: UInt16)] = [
        ("unknow", 0x0000, 0x102A, 0xFE1A), ("RTD2313", 0xCE22, 0x1029, 0xFE19), ("RTD2313E", 0xCE22, 0x1029, 0xFE19),
        ("RTD2483", 0xFF30, 0x10EE, 0xFFD7), ("RTD2513", 0xCF13, 0x102A, 0xFE1A), ("RTD2555", 0xD004, 0x1012, 0xFE02),
        ("RTD2556", 0xCE23, 0x1029, 0xFE19), ("RTD2556T", 0xCE23, 0x1029, 0xFE19), ("RTD2718", 0xD012, 0x100A, 0xFEE3),
        ("RTD2718Q", 0xD012, 0x100A, 0xFFE3), ("RTD2785", 0xCE23, 0x1029, 0xFE19), ("RTD2785T", 0xCE23, 0x1029, 0xFE19),
        ("RTD2788", 0xD002, 0x1012, 0xFE02), ("RTD2795", 0xCF23, 0x1036, 0xFE26), ("RTD2795T", 0xCF23, 0x1036, 0xFE26),
        ("RTD2796", 0xFF93, 0x1038, 0xFE28), ("RTD2797", 0xCE14, 0x1038, 0xFE28), ("RTD2513A", 0xCF13, 0x102A, 0xFE1A),
        ("RTD2525BA", 0xD500, 0x102D, 0xFE1D), ("RTD2522AR", 0xCF13, 0x102A, 0xFE1A), ("RTD2522R2", 0xCF12, 0x102A, 0xFE1A),
        ("2281CL", 0xFF71, 0x10B9, 0xFFE3),
    ]
    /// The entry the microcontroller would choose (the first with this ID), entry 0 excluded.
    static func puce(_ id: UInt16) -> (nom: String, a: UInt16, b: UInt16)? {
        guard let i = table.firstIndex(where: { $0.id == id }), i > 0 else { return nil }
        return (table[i].nom, table[i].a, table[i].b)
    }
}

/// Filter of the F4/F5 port. F4: only an address of `adresses`. F5 right after F4 = 0x9F: only a page of `pages`.
/// F5 right after another address: only a value of `valeurs[page × 256 + address]`. Every write to F5 must immediately
/// follow a write to F4.
struct FiltreInterne {
    var adresses: Set<UInt8> = [0x9F, 0x00, 0x0F]
    var pages: Set<UInt8> = [0x00]
    var valeurs: [UInt16: Set<UInt8>] = [:]
    private var adresse: UInt8? = nil, page: UInt8? = nil
    mutating func admet(_ r: UInt8, _ v: UInt8) -> Bool {
        switch r {
        case 0xF4:
            guard adresses.contains(v) else { return false }
            adresse = v
            return true
        case 0xF5:
            guard let a = adresse else { return false }
            adresse = nil
            if a == 0x9F {
                guard pages.contains(v) else { return false }
                page = v
                return true
            }
            guard let p = page, valeurs[UInt16(p) << 8 | UInt16(a)]?.contains(v) == true else { return false }
            return true
        default:
            return false
        }
    }
}

/// Every register write goes through `controle`, which returns nil if it is allowed (and follows the registers' state),
/// otherwise the reason for the refusal. Only operations possible on the flash:
///   - 4 KB erase (command B8, opcode 20h) at the exact start of the armed sector;
///   - program (0x6F = A0) of 16 or 32 aligned bytes, entirely within the armed sector;
///   - VOLATILE status register (command 88, prefix 50h, opcode 01h) to one of `srAdmis`;
/// the first two only once the chip's opcodes are checked (`opcodesVerifies`) and a sector is armed; only the sectors of
/// `autorises` can be armed. The address must have been written in full (0x64, 0x65, 0x66) since the last command.
/// Never a permanent status register write (commands 68 or 3x), never a block or chip erase.
struct GardeSecteurs {
    static let taille = 0x1000
    let autorises: Set<Int>
    var srAdmis: Set<UInt8> = [0x00, 0xBC, 0xFC]
    var opcodesVerifies = false
    var interne = FiltreInterne()
    private(set) var arme: Int? = nil
    private var prepare: UInt8 = 0, opcode: UInt8 = 0, longueur: UInt8 = 0
    private var a64: UInt8 = 0, a65: UInt8 = 0, a66: UInt8 = 0
    private var frais: Set<UInt8> = [], fifo = 0
    var adresse: Int { Int(a64) << 16 | Int(a65) << 8 | Int(a66) }

    init(autorises: Set<Int>) { self.autorises = autorises.filter { $0 % Self.taille == 0 } }

    mutating func armer(_ s: Int) -> Bool {
        guard autorises.contains(s) else { return false }
        arme = s
        return true
    }
    mutating func desarmer() { arme = nil }

    mutating func controle(_ r: UInt8, _ v: UInt8) -> String? {
        if let raison = refus(r, v) { return raison }
        switch r {
        case 0x60: prepare = v & 0xFE; if v & 1 == 1 { frais = [] }
        case 0x61: opcode = v
        case 0x64: a64 = v; frais.insert(r)
        case 0x65: a65 = v; frais.insert(r)
        case 0x66: a66 = v; frais.insert(r)
        case 0x6F: frais = []; fifo = 0
        case 0x71: longueur = v
        default: break
        }
        return nil
    }
    /// Data sent to the program queue (register 0x70): 32 bytes at most before each start.
    mutating func controleFIFO(_ n: Int) -> String? {
        guard n > 0, fifo + n <= 32 else { return "queue 0x70: more than 32 bytes before a start" }
        fifo += n
        return nil
    }

    private mutating func refus(_ r: UInt8, _ v: UInt8) -> String? {
        let adresseEntiere = frais == [0x64, 0x65, 0x66]
        switch r {
        case 0x6F:
            switch v {
            case 0x80, 0x84:
                return nil
            case 0xA0:
                let n = Int(longueur) + 1, a = adresse
                guard opcodesVerifies else { return "program before the opcodes are checked" }
                guard let s = arme else { return "program without an armed sector" }
                guard adresseEntiere else { return "program without a complete address" }
                guard n == 16 || n == 32, a % n == 0, a >= s, a + n <= s + Self.taille else {
                    return String(format: "program outside the armed sector (0x%05lX, %ld bytes)", a, n)
                }
                guard fifo == n else { return "queue 0x70: \(fifo) bytes for \(n)" }
                return nil
            default:
                return String(format: "0x6F = 0x%02X", v)
            }
        case 0x60:
            let type = v & 0xFE
            guard [0x42, 0x46, 0x20, 0x88, 0xB8].contains(type) else { return String(format: "command 0x%02X", v) }
            guard v & 1 == 1 else { return nil }
            guard type == prepare else { return "start of a command that was not prepared" }
            switch type {
            case 0x42: return [0x05, 0x35].contains(opcode) ? nil : "read of an unexpected register"
            case 0x46: return [0x9F, 0x03].contains(opcode) ? nil : "unexpected read"
            case 0x20: return [0x06, 0x04].contains(opcode) ? nil : "unexpected simple command"
            case 0x88: return opcode == 0x01 && srAdmis.contains(a64) ? nil : String(format: "volatile status register = 0x%02X", a64)
            default:   // 0xB8: erase
                guard opcodesVerifies else { return "erase before the opcodes are checked" }
                guard opcode == 0x20 else { return String(format: "erase with opcode 0x%02X (only 20h, 4 KB, is allowed)", opcode) }
                guard let s = arme else { return "erase without an armed sector" }
                guard adresseEntiere, adresse == s else { return String(format: "erase outside the armed sector (0x%05lX)", adresse) }
                return nil
            }
        case 0x61: return [0x9F, 0x05, 0x35, 0x06, 0x04, 0x01, 0x03, 0x20].contains(v) ? nil : String(format: "opcode 0x%02X", v)
        case 0x62: return v == 0x06 ? nil : "0x62 ≠ 06"
        case 0x63: return v == 0x50 ? nil : "0x63 ≠ 50"
        case 0x6D: return v == 0x02 ? nil : "0x6D ≠ 02"
        case 0x6E: return v == 0x05 ? nil : "0x6E ≠ 05"
        case 0x64, 0x65, 0x66, 0x72, 0x73, 0x74: return nil
        case 0x71: return v == 0x0F || v == 0x1F ? nil : "length 0x71"
        case 0xF4, 0xF5: return interne.admet(r, v) ? nil : String(format: "internal port 0x%02X = 0x%02X", r, v)
        default: return String(format: "register 0x%02X", r)
        }
    }
}

// MARK: Errors

enum ErreurSecteurs: Error, CustomStringConvertible {
    /// Nothing was written to the flash, or the previous image was put back: the microcontroller path can be used as before.
    case indisponible(String)
    /// The flash was written but could not be checked: the whole image must be written again (microcontroller).
    case echec(String)
    /// The chip left ISP mode by itself (it restarted): nothing more was sent. `ecritureCommencee`: a sector had been
    /// erased or programmed before.
    case perteISP(String, ecritureCommencee: Bool)

    var description: String {
        switch self {
        case .indisponible(let m): return "sector write unavailable: " + m
        case .echec(let m): return "sector write failed: " + m
        case .perteISP(let m, let e): return "the display chip left ISP mode by itself (\(m))" + (e ? ", during the write" : "")
        }
    }
    /// The flash may hold a partial write.
    var ecritureCommencee: Bool {
        switch self {
        case .indisponible: return false
        case .echec: return true
        case .perteISP(_, let e): return e
        }
    }
}

// MARK: ISP session

/// One ISP session (the Edge's picture is off, the chip restarts when it ends).
final class SessionISP {
    /// States of status register 1 that the chip and the microcontroller set themselves (observed on the screen):
    /// FC (all protected, register locked by WP#), 04 (top 64 KB protected only).
    static let etatsConnus: Set<UInt8> = [0xFC, 0x04]
    static let jedec: [UInt8] = [0x5E, 0x60, 0x14]

    private(set) var liaison: LiaisonISP
    var garde: GardeSecteurs
    var journal: (String) -> Void
    private(set) var sr1Origine: UInt8 = 0xFC
    /// Starting state of the last write session: put back by a second try that finds the protection still lifted (00),
    /// because the chip restarted by itself in the middle of the first one.
    private static var etatAvantCoupure: UInt8 = 0xFC
    private var sr1Trouve: UInt8 = 0xFC
    private var wpLevee = false
    private var aRemettre: [(adr: UInt16, v: UInt8)] = []
    private var pageInitiale: UInt8?
    private var enRemise = false
    /// A sector has been erased or programmed in this session.
    private(set) var ecritureCommencee = false

    /// Stop: `perte` = the chip left ISP mode by itself (nothing more is sent).
    struct Arret: Error { let message: String; let perte: Bool }

    init(liaison: LiaisonISP, autorises: Set<Int>, journal: @escaping (String) -> Void) {
        self.liaison = liaison
        self.garde = GardeSecteurs(autorises: autorises)
        self.journal = journal
    }

    /// After a failure in the middle of the sectors: writes `connue` back into `secteurs` BEFORE leaving ISP mode, so that
    /// the chip never restarts on a half-written image. The video link may be cut for a while: taken again
    /// (`reconnecter`), 8 tries. False: not put back; throws if the chip left ISP mode by itself.
    func annuler(_ secteurs: [Int], connue: [UInt8], reconnecter: () -> LiaisonISP?) throws -> Bool {
        for essai in 1...8 {
            liaison.pause(essai == 1 ? 0.5 : 2)
            if let n = reconnecter() { liaison = n }
            guard let v = liaison.lire(0x6F) else { continue }           // link still cut
            if v & 0x80 == 0 { throw perte("before putting the previous image back") }
            do {
                if try lireSR(0x05) != 0x00 {
                    _ = try srVolatil(0x00)
                    guard try lireSR(0x05) == 0x00 else { continue }
                }
                var tous = true
                for t in secteurs where try reecrire(t, Array(connue[t..<t + GardeSecteurs.taille])) == nil { tous = false }
                guard tous else { return false }                         // the flash itself refuses: no use insisting
                for t in stride(from: 0, to: connue.count, by: GardeSecteurs.taille)
                    where try crcObligatoire(t, t + GardeSecteurs.taille - 1) != crc8Puce(connue[t..<t + GardeSecteurs.taille]) { return false }
                return true
            } catch let a as Arret {
                if a.perte { throw a }
                journal("putting the previous image back, try \(essai): \(a.message)")
            }
        }
        return false
    }

    // MARK: Filtered access

    private func ecrire(_ r: UInt8, _ v: UInt8) throws {
        if let raison = garde.controle(r, v) { throw Arret(message: String(format: "write 0x%02X to 0x%02X refused: %@", v, r, raison), perte: false) }
        guard liaison.ecrire(r, v) else { throw Arret(message: String(format: "I²C write 0x%02X to 0x%02X failed", v, r), perte: false) }
    }
    private func ecrireFIFO(_ d: [UInt8]) throws {
        if let raison = garde.controleFIFO(d.count) { throw Arret(message: raison, perte: false) }
        guard liaison.ecrireBloc(0x70, d) else { throw Arret(message: "I²C write to the queue 0x70 failed", perte: false) }
    }
    private func perte(_ constat: String) -> Arret {
        Self.derniereSortie = Date()            // the chip restarted by itself
        return Arret(message: constat, perte: true)
    }

    /// Still in ISP mode? Bit 7 of 0x6F at 1, and 0x60 is not 5E (the firmware's command, never sent by this code).
    func controleISP(_ ou: String) throws {
        let c = liaison.lire(0x6F), p = liaison.lire(0x60)
        if let c, c & 0x80 == 0 { throw perte("\(ou): 0x6F = \(String(format: "%02X", c))") }
        if p == 0x5E { throw perte("\(ou): 0x60 = 5E, the firmware's command") }
    }
    /// Wait on 0x6F, which checks at each read that the chip is still in ISP mode (bit 7).
    private func attendre6F(_ masque: UInt8, actif: Bool, essais: Int, pause: Double = 0) throws -> Bool {
        for _ in 0..<essais {
            if let v = liaison.lire(0x6F) {
                if v & 0x80 == 0 { throw perte(String(format: "wait on 0x6F: 0x6F = %02X", v)) }
                if (v & masque != 0) == actif { return true }
            }
            if pause > 0 { liaison.pause(pause) }
        }
        return false
    }
    private func attendre(_ r: UInt8, _ masque: UInt8, actif: Bool, essais: Int) -> Bool {
        for _ in 0..<essais {
            if let v = liaison.lire(r), (v & masque != 0) == actif { return true }
            liaison.pause(0.002)
        }
        return false
    }
    private func lancer(_ c: UInt8, essais: Int = 50) throws -> Bool {
        try ecrire(0x60, c); try ecrire(0x60, c | 1)
        let fini = attendre(0x60, 0x01, actif: false, essais: essais)
        try controleISP(String(format: "command %02X", c))
        return fini
    }
    func lireSR(_ op: UInt8) throws -> UInt8? {
        try ecrire(0x60, 0x42); try ecrire(0x61, op)
        guard try lancer(0x42) else { return nil }
        return liaison.lire(0x67)
    }
    private func commandeSimple(_ op: UInt8) throws -> Bool { try ecrire(0x60, 0x20); try ecrire(0x61, op); return try lancer(0x20) }
    private func attendreFinFlash(essais: Int) throws -> Bool {
        for _ in 0..<essais { if let s = try lireSR(0x05), s & 1 == 0 { return true }; liaison.pause(0.002) }
        return false
    }
    private func srVolatil(_ v: UInt8) throws -> Bool {
        try ecrire(0x60, 0x88); try ecrire(0x61, 0x01); try ecrire(0x64, v)
        guard try lancer(0x88) else { return false }
        return try attendreFinFlash(essais: 50)
    }
    private func adresse(_ a: Int) throws {
        try ecrire(0x64, UInt8((a >> 16) & 0xFF)); try ecrire(0x65, UInt8((a >> 8) & 0xFF)); try ecrire(0x66, UInt8(a & 0xFF))
    }
    /// Reads `n` bytes of flash (1 KB windows of 32-byte reads: the read-backs of a sector write keep the way of reading
    /// used since the first tests; the full read uses 1 KB reads, RTDSecteurs.lireTout).
    func lireFlash(_ a: Int, _ n: Int) throws -> [UInt8]? {
        var out: [UInt8] = [], p = a
        while out.count < n {
            try ecrire(0x60, 0x46); try ecrire(0x61, 0x03); try adresse(p)
            guard try lancer(0x46) else { return nil }
            var recu = 0
            while recu < 1024 && out.count < n {
                guard let b = liaison.lireBloc(0x70, 32) else { return nil }
                out += b; recu += 32
            }
            p += 1024
        }
        return Array(out.prefix(n))
    }
    /// Chip CRC over [debut, fin]: session check before, short timeout (≈ 1.5 s); nil without an answer.
    func crcPuce(_ debut: Int, _ fin: Int) throws -> UInt8? {
        try controleISP(String(format: "checksum 0x%05lX", debut))
        try adresse(debut)
        try ecrire(0x72, UInt8((fin >> 16) & 0xFF)); try ecrire(0x73, UInt8((fin >> 8) & 0xFF)); try ecrire(0x74, UInt8(fin & 0xFF))
        try ecrire(0x6F, 0x84)
        guard try attendre6F(0x02, actif: true, essais: 250, pause: 0.002) else { return nil }
        return liaison.lire(0x75)
    }
    /// Required checksum: without an answer, stop.
    func crcObligatoire(_ debut: Int, _ fin: Int) throws -> UInt8 {
        guard let c = try crcPuce(debut, fin) else { throw Arret(message: String(format: "chip checksum without an answer on 0x%05lX–0x%05lX", debut, fin), perte: false) }
        return c
    }
    private func lireInterne(_ adr: UInt16) throws -> UInt8? {
        try ecrire(0xF4, 0x9F); try ecrire(0xF5, UInt8(adr >> 8)); try ecrire(0xF4, UInt8(adr & 0xFF))
        return liaison.lire(0xF5)
    }
    private func ecrireInterne(_ adr: UInt16, _ v: UInt8) throws {
        try ecrire(0xF4, 0x9F); try ecrire(0xF5, UInt8(adr >> 8)); try ecrire(0xF4, UInt8(adr & 0xFF)); try ecrire(0xF5, v)
    }
    private func lireIdPuce() throws -> UInt16? {
        try ecrire(0xF4, 0x9F); try ecrire(0xF5, 0x00); try ecrire(0xF4, 0x00)
        guard let h = liaison.lire(0xF5) else { return nil }
        try ecrire(0xF4, 0x0F)
        guard let l = liaison.lire(0xF5) else { return nil }
        return UInt16(h) << 8 | UInt16(l)
    }

    // MARK: Steps

    func entrer() throws {
        guard liaison.ecrire(0x6F, 0x80) else { throw Arret(message: "ISP mode: I²C write refused", perte: false) }
        _ = garde.controle(0x6F, 0x80)
        guard attendre(0x6F, 0x80, actif: true, essais: 50) else { throw Arret(message: "ISP mode not confirmed", perte: false) }
    }
    /// Last time a session left ISP mode, or found that the chip had left it by itself: the chip then restarts and the
    /// Edge's USB reconnects (the app waits before writing through the microcontroller).
    static var derniereSortie = Date.distantPast

    /// Leaves ISP mode (0x6F = 01, 2 s, 00): the chip restarts. If the video link is cut, tried again for ≈ 15 s: otherwise
    /// the Edge would stay black until it is unplugged.
    func sortir(reconnecter: () -> LiaisonISP? = { nil }) {
        for _ in 0..<10 {
            if liaison.ecrire(0x6F, 0x01) { break }
            liaison.pause(1.5)
            if let n = reconnecter() { liaison = n }
        }
        liaison.pause(2); _ = liaison.ecrire(0x6F, 0x00)
        Self.derniereSortie = Date()
    }

    /// Flash ID and status registers. For a write: known state 1 (kept to be put back exactly), state 2 without CMP or
    /// SRP1, command path (WREN/WRDI), program opcodes set and checked.
    /// `reprise`: second try after an interrupted write, state 00 (left by the first one) accepted too.
    func controles(ecriture: Bool, reprise: Bool = false) throws {
        try ecrire(0x60, 0x46); try ecrire(0x61, 0x9F)
        let jid: [UInt8?] = try lancer(0x46) ? [liaison.lire(0x67), liaison.lire(0x68), liaison.lire(0x69)] : [nil, nil, nil]
        let sr1 = try lireSR(0x05), sr2 = try lireSR(0x35)
        journal(String(format: "flash %@, status %@ / %@", jid.map { $0.map { String(format: "%02X", $0) } ?? "—" }.joined(separator: " "),
                       sr1.map { String(format: "%02X", $0) } ?? "—", sr2.map { String(format: "%02X", $0) } ?? "—"))
        guard jid.compactMap({ $0 }) == Self.jedec else { throw Arret(message: "unexpected flash (5E 60 14 expected)", perte: false) }
        guard ecriture else { return }
        guard let s1 = sr1, Self.etatsConnus.contains(s1) || (reprise && s1 == 0x00), let s2 = sr2, s2 & 0x41 == 0 else {
            throw Arret(message: "unexpected status registers for a write (FC or 04 expected)", perte: false)
        }
        sr1Trouve = s1
        sr1Origine = Self.etatsConnus.contains(s1) ? s1 : Self.etatAvantCoupure
        Self.etatAvantCoupure = sr1Origine
        garde.srAdmis = s1 & 0x80 != 0 ? [0x00, 0xBC, s1] : [0x00, sr1Origine]
        _ = try commandeSimple(0x06)
        let apresWren = try lireSR(0x05)
        _ = try commandeSimple(0x04)
        let apresWrdi = try lireSR(0x05)
        guard apresWren == s1 | 0x02, apresWrdi == s1 else { throw Arret(message: "unexpected command path (WREN/WRDI)", perte: false) }
        let attendus: [(UInt8, UInt8)] = [(0x62, 0x06), (0x63, 0x50), (0x6D, 0x02), (0x6E, 0x05)]
        for (r, v) in attendus where liaison.lire(r) != v { try ecrire(r, v) }
        guard attendus.allSatisfy({ liaison.lire($0.0) == $0.1 }) else { throw Arret(message: "chip opcodes not as expected", perte: false) }
        garde.opcodesVerifies = true
    }

    /// Control (if the status register is locked), WP# raised like the microcontroller, volatile status register to 00.
    func leverProtection() throws {
        try controleISP("before lifting the protection")
        guard liaison.lire(0x63) == 0x50 else { throw Arret(message: "0x63 ≠ 50h", perte: false) }
        if sr1Trouve & 0x80 != 0 {
            _ = try srVolatil(0xBC)
            let temoin = try lireSR(0x05)
            guard temoin == sr1Origine else {
                if temoin == 0xBC { _ = try srVolatil(sr1Origine) }
                throw Arret(message: "the protection should have been active before raising WP#", perte: false)
            }
        }
        try ecrire(0xF4, 0x9F)
        pageInitiale = liaison.lire(0xF5)
        if let pi = pageInitiale { garde.interne.pages.insert(pi) }
        let id1 = try lireIdPuce(), id2 = try lireIdPuce()
        guard let id = id1, id1 == id2, let p = PucesRealtek.puce(id) else { throw Arret(message: "chip ID unreadable, unstable or unknown", perte: false) }
        garde.interne.pages.formUnion([UInt8(p.a >> 8), UInt8(p.b >> 8)])
        garde.interne.adresses.formUnion([UInt8(p.a & 0xFF), UInt8(p.b & 0xFF)])
        guard let a0 = try lireInterne(p.a), let b0 = try lireInterne(p.b) else { throw Arret(message: "WP# registers unreadable", perte: false) }
        garde.interne.valeurs[p.a] = [0x01, a0]
        garde.interne.valeurs[p.b] = [0x01, b0]
        aRemettre = [(p.b, b0), (p.a, a0)]
        wpLevee = true
        try ecrireInterne(p.a, 0x01)
        try ecrireInterne(p.b, 0x01)
        liaison.pause(0.01)
        _ = try srVolatil(0x00)
        guard try lireSR(0x05) == 0x00 else { throw Arret(message: "the flash protection does not lift", perte: false) }
        journal("protection lifted (\(p.nom), starting state \(String(format: "%02X", sr1Trouve)))")
    }

    /// Erases the armed sector and waits for the end.
    private func effacerArme() throws -> Bool {
        guard let s = garde.arme else { return false }
        try adresse(s)
        try ecrire(0x60, 0xB8); try ecrire(0x61, 0x20)
        ecritureCommencee = true
        return try lancer(0xB8, essais: 1000) && attendreFinFlash(essais: 250)
    }
    /// Programs `d` (4 KB) into the armed sector, 32 bytes at a time; chunks entirely FF are skipped (erased sector).
    private func programmerArme(_ d: [UInt8]) throws -> Bool {
        guard let s = garde.arme, d.count == GardeSecteurs.taille else { return false }
        guard try attendre6F(0x10, actif: true, essais: 200) else { return false }
        try ecrire(0x71, 0x1F)
        var k = 0
        while k < GardeSecteurs.taille {
            let morceau = Array(d[k..<k + 32])
            if morceau.contains(where: { $0 != 0xFF }) {
                try adresse(s + k)
                try ecrireFIFO(morceau)
                try ecrire(0x6F, 0xA0)
                ecritureCommencee = true
                guard try attendre6F(0x20, actif: false, essais: 200) else { return false }
            }
            k += 32
        }
        return true
    }
    /// Rewrites one sector with `d`: erase, program, read back + CRC; up to 3 attempts. Returns the attempts made, or nil.
    func reecrire(_ s: Int, _ d: [UInt8]) throws -> Int? {
        try controleISP(String(format: "before sector 0x%05lX", s))
        guard garde.armer(s) else { throw Arret(message: String(format: "sector 0x%05lX not allowed", s), perte: false) }
        defer { garde.desarmer() }
        let vide = [UInt8](repeating: 0xFF, count: GardeSecteurs.taille)
        for essai in 1...3 {
            guard try effacerArme(), try crcPuce(s, s + GardeSecteurs.taille - 1) == crc8Puce(vide) else {
                journal(String(format: "sector 0x%05lX attempt %ld: erase not confirmed", s, essai)); continue
            }
            guard try programmerArme(d) else { journal(String(format: "sector 0x%05lX attempt %ld: program not finished", s, essai)); continue }
            if let relu = try lireFlash(s, GardeSecteurs.taille), relu == d, try crcPuce(s, s + GardeSecteurs.taille - 1) == crc8Puce(d) { return essai }
            journal(String(format: "sector 0x%05lX attempt %ld: read back different", s, essai))
        }
        return nil
    }

    /// Puts things back: volatile status register as found (while WP# is high), then registers B and A, then the port
    /// page. Never sends anything once the chip has left ISP mode. Does not throw.
    func remise() {
        guard !enRemise else { return }
        enRemise = true
        defer { enRemise = false }
        garde.desarmer()
        do {
            if wpLevee, try lireSR(0x05) != sr1Origine {
                _ = try srVolatil(sr1Origine)
                journal("volatile status register put back to \(String(format: "%02X", sr1Origine)): \((try? lireSR(0x05)).flatMap { $0 }.map { String(format: "%02X", $0) } ?? "—")")
            }
            for (adr, v) in aRemettre { try ecrireInterne(adr, v) }
            aRemettre = []
            wpLevee = false
            if let pi = pageInitiale { try ecrire(0xF4, 0x9F); try ecrire(0xF5, pi) }
        } catch {
            journal("put back interrupted: \(error)")
        }
    }
}

// MARK: Operations

enum RTDSecteurs {
    /// Sector writing enabled (default). Off: `defaults write <bundle id> ecritureParSecteurs -bool NO`.
    static var actif: Bool { UserDefaults.standard.object(forKey: "ecritureParSecteurs") as? Bool ?? true }

    static let taille = 0x80000

    /// Sectors (4 KB starts) covering `zones`.
    static func secteurs(_ zones: [Range<Int>]) -> Set<Int> {
        Set(zones.filter { !$0.isEmpty }.flatMap { z in stride(from: z.lowerBound & ~0xFFF, to: z.upperBound, by: 0x1000) })
    }

    // MARK: Full read

    /// Ways to read the flash, fastest first: bytes per read call, bytes per read command. Measured on the screen on
    /// 11 Dec 2026 with a research tool: a call costs ≈ 2.4 ms plus 68.6 µs per byte, so 1 KB reads
    /// read 512 KB in ≈ 40 s, against ≈ 84 s with the 32-byte reads in 1 KB windows used before (kept as the last way).
    static let modesLecture: [(paquet: Int, fenetre: Int)] = [(1024, 0x1000), (256, 0x1000), (32, 0x400)]

    struct ErreurLecture: Error, CustomStringConvertible { let description: String }

    /// Reads `taille` bytes from address 0 in one ISP session, READ-ONLY: the only writes are the ISP mode and the checksum
    /// (0x6F = 80/84/01/00), the read command (0x60 = 46/47, 0x61 = 03) and addresses (0x64–0x66, 0x72–0x74). Each 4 KB
    /// slice is checked by the chip's checksum and read again if needed; a slice that fails twice (read refused, or data
    /// not matching the checksum) moves to the next way of reading (`modesLecture`) for the rest of the session.
    /// In ISP mode the chip sends no picture: macOS may reset the video link and cut the I²C channel for a while
    /// (observed after 36 to 60 s), so after a failure the link is taken again (`reconnecter`) and the chip put back in
    /// ISP mode if it left it; a slice is given up after 20 s. Returns the image, the slices read again, the read size.
    static func lireTout(taille: Int, liaison: LiaisonISP, reconnecter: () -> LiaisonISP? = { nil },
                         journal: (String) -> Void = { _ in }, progression: (Double) -> Void = { _ in })
        throws -> (image: [UInt8], relectures: Int, paquet: Int) {
        guard taille > 0, taille <= 0x100000, taille % 0x1000 == 0 else { throw ErreurLecture(description: "read size refused") }
        var l = liaison
        func ecrire(_ r: UInt8, _ v: UInt8) -> Bool {
            let ok: Bool
            switch r {
            case 0x6F: ok = [0x80, 0x84, 0x01, 0x00].contains(v)
            case 0x60: ok = v == 0x46 || v == 0x47
            case 0x61: ok = v == 0x03
            case 0x64, 0x65, 0x66, 0x72, 0x73, 0x74: ok = true
            default: ok = false
            }
            return ok && l.ecrire(r, v)
        }
        func attendre(_ r: UInt8, _ masque: UInt8, actif: Bool, essais: Int = 50) -> Bool {
            for _ in 0..<essais {
                if let v = l.lire(r), (v & masque != 0) == actif { return true }
                l.pause(0.002)
            }
            return false
        }
        func adresse(_ base: UInt8, _ a: Int) -> Bool {
            ecrire(base, UInt8(a >> 16 & 0xFF)) && ecrire(base + 1, UInt8(a >> 8 & 0xFF)) && ecrire(base + 2, UInt8(a & 0xFF))
        }
        var mode = 0
        func lireTranche(_ a: Int) -> [UInt8]? {
            let m = modesLecture[mode]
            var out: [UInt8] = []
            out.reserveCapacity(0x1000)
            for f in stride(from: 0, to: 0x1000, by: m.fenetre) {
                guard ecrire(0x60, 0x46), ecrire(0x61, 0x03), adresse(0x64, a + f), ecrire(0x60, 0x47),
                      attendre(0x60, 0x01, actif: false) else { return nil }
                for _ in 0..<m.fenetre / m.paquet {
                    guard let b = l.lireBloc(0x70, m.paquet), b.count == m.paquet else { return nil }
                    out += b
                }
            }
            return out
        }
        func crcPuce(_ a: Int) -> UInt8? {
            guard adresse(0x64, a), adresse(0x72, a + 0xFFF), ecrire(0x6F, 0x84),
                  attendre(0x6F, 0x02, actif: true, essais: 500) else { return nil }
            let c = l.lire(0x75)
            _ = ecrire(0x6F, 0x80)                         // back to plain ISP mode
            return c
        }
        func sortir() { _ = ecrire(0x6F, 0x01); l.pause(2); _ = ecrire(0x6F, 0x00); SessionISP.derniereSortie = Date() }
        /// After a failure: wait, take the link again, make sure the chip is still in ISP mode (otherwise back to it).
        func reprendre() {
            l.pause(0.5)
            if let n = reconnecter() { l = n }
            if let v = l.lire(0x6F), v & 0x80 == 0 { _ = ecrire(0x6F, 0x80); _ = attendre(0x6F, 0x80, actif: true) }
        }

        guard ecrire(0x6F, 0x80), attendre(0x6F, 0x80, actif: true) else {
            sortir()
            throw ErreurLecture(description: "chip read mode not confirmed (if the picture does not come back: unplug/replug the Edge)")
        }
        defer { sortir() }
        var image: [UInt8] = []
        image.reserveCapacity(taille)
        var relectures = 0
        for a in stride(from: 0, to: taille, by: 0x1000) {
            var ok = false, motif = "", crcFaux = 0, echecs = 0, essais = 0
            let limite = Date().addingTimeInterval(20)
            /// A refused or wrong read; the second one for this slice moves to the next way of reading.
            func echec() {
                echecs += 1; relectures += 1
                guard echecs >= 2, mode + 1 < modesLecture.count else { return }
                mode += 1; echecs = 0; crcFaux = 0
                journal(String(format: "full read: reads failed twice at 0x%05lX, %ld-byte reads from now on", a, modesLecture[mode].paquet))
            }
            while !ok && Date() < limite && crcFaux < 3 && essais < 60 {
                essais += 1
                guard let t = lireTranche(a) else { motif = "read refused"; echec(); reprendre(); continue }
                guard let c = crcPuce(a) else { motif = "check without response"; relectures += 1; reprendre(); continue }
                if crc8Puce(t) == c { image += t; ok = true; break }
                crcFaux += 1
                motif = String(format: "CRC %02X ≠ %02X", crc8Puce(t), c)
                echec()
            }
            guard ok else { throw ErreurLecture(description: String(format: "cannot read at 0x%X (%@)", a, motif)) }
            progression(Double(a + 0x1000) / Double(taille))
        }
        return (image, relectures, modesLecture[mode].paquet)
    }

    // MARK: Sector write

    /// Writes `cible` over the video cable, sector by sector, the chip holding `connue` (read in full just before).
    /// Only the sectors that differ are written, and they must all be in `autorises` (otherwise unavailable, nothing
    /// written). Order: the sectors most fully rewritten first (logo: 0x64000, 0x63000, 0x65000, then 0x62000 which holds
    /// 2.4 KB of the chip's tables). Before: the whole chip must match `connue`; after: `cible`.
    /// `reprise`: second try after an interrupted write (`connue` read again in full since).
    /// Failure in the middle of the sectors: `connue` is put back before the chip restarts (then: unavailable, the screen
    /// holds the image it had).
    static func ecrire(cible: [UInt8], connue: [UInt8], autorises: Set<Int>, liaison: LiaisonISP, reprise: Bool = false,
                       reconnecter: () -> LiaisonISP? = { nil }, journal: @escaping (String) -> Void, progression: (Double) -> Void = { _ in }) throws -> String {
        guard cible.count == taille, connue.count == taille else { throw ErreurSecteurs.indisponible("images of an unexpected size") }
        var changes: [Int: Int] = [:]
        for i in 0..<taille where cible[i] != connue[i] { changes[i & ~0xFFF, default: 0] += 1 }
        guard !changes.isEmpty else { return "nothing to write: the screen already holds this image" }
        let hors = changes.keys.filter { !autorises.contains($0) }.sorted()
        guard hors.isEmpty else {
            throw ErreurSecteurs.indisponible("sector(s) outside the allowed ones: " + hors.map { String(format: "0x%05lX", $0) }.joined(separator: ", "))
        }
        let ordre = changes.keys.sorted { (changes[$0]!, $1) > (changes[$1]!, $0) }
        let t0 = Date()
        let s = SessionISP(liaison: liaison, autorises: Set(ordre), journal: journal)
        do {
            try s.entrer()
        } catch {
            s.sortir(reconnecter: reconnecter); throw ErreurSecteurs.indisponible("\(error)")
        }
        var entames: [Int] = [], secteursFinis = false
        do {
            try s.controles(ecriture: true, reprise: reprise)
            // 1. the chip must be exactly the known image (checked sector by sector), the second half noted
            for t in stride(from: 0, to: taille, by: 0x1000) {
                if try s.crcObligatoire(t, t + 0xFFF) != crc8Puce(connue[t..<t + 0x1000]) {
                    throw SessionISP.Arret(message: String(format: "the screen changed since it was read (sector 0x%05lX)", t), perte: false)
                }
            }
            let seconde = try (8..<16).map { b in try s.crcObligatoire(b * 0x10000, b * 0x10000 + 0xFFFF) }
            progression(0.1)
            // 2. protection, then the sectors
            try s.leverProtection()
            for (k, t) in ordre.enumerated() {
                entames.append(t)
                guard let essais = try s.reecrire(t, Array(cible[t..<t + 0x1000])) else {
                    throw SessionISP.Arret(message: String(format: "sector 0x%05lX not written after 3 attempts", t), perte: false)
                }
                journal(String(format: "sector 0x%05lX written and read back (%ld attempt(s))", t, essais))
                progression(0.1 + 0.8 * Double(k + 1) / Double(ordre.count))
            }
            secteursFinis = true
            s.remise()
            // 3. state put back, the whole chip = the image written, the second half unchanged
            let fin = try s.lireSR(0x05)
            guard fin == s.sr1Origine else { throw SessionISP.Arret(message: "status register not put back (\(fin.map { String(format: "%02X", $0) } ?? "—"))", perte: false) }
            for t in stride(from: 0, to: taille, by: 0x1000) {
                if try s.crcObligatoire(t, t + 0xFFF) != crc8Puce(cible[t..<t + 0x1000]) {
                    throw SessionISP.Arret(message: String(format: "sector 0x%05lX differs from the image written", t), perte: false)
                }
            }
            guard try (8..<16).map({ b in try s.crcObligatoire(b * 0x10000, b * 0x10000 + 0xFFFF) }) == seconde else {
                throw SessionISP.Arret(message: "the second half of the flash changed", perte: false)
            }
            progression(1)
            s.sortir(reconnecter: reconnecter)
            return String(format: "written over the video cable: %ld sector(s) (%@), %.1f s; the rest of the flash unchanged",
                          ordre.count, ordre.map { String(format: "0x%05lX", $0) }.joined(separator: ", "), Date().timeIntervalSince(t0))
        } catch let a as SessionISP.Arret {
            if a.perte { throw ErreurSecteurs.perteISP(a.message, ecritureCommencee: s.ecritureCommencee) }
            var annulee = false
            if s.ecritureCommencee, !secteursFinis {
                journal("\(a.message): putting the previous image back")
                do { annulee = try s.annuler(entames, connue: connue, reconnecter: reconnecter) }
                catch { throw ErreurSecteurs.perteISP(a.message, ecritureCommencee: true) }
            }
            s.remise()
            s.sortir(reconnecter: reconnecter)
            if annulee { throw ErreurSecteurs.indisponible(a.message + "; the previous image was put back") }
            throw s.ecritureCommencee ? ErreurSecteurs.echec(a.message) : ErreurSecteurs.indisponible(a.message)
        }
    }
}

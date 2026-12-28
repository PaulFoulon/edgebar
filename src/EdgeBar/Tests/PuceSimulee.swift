// Simulated display chip of the tests (EcritureSecteurs, LogoAncien): no screen, nothing sent anywhere.
import Foundation

/// RTD2555 (ID D004, A = 0x1012 = 01, B = 0xFE02 = 00), Zbit flash 1 MB, status registers `etat1` / 18. The volatile status
/// register can be changed when it is not locked (SRP0 = 0) or when WP# is high (A = B = 1). Protection by BP/TB/SEC:
/// BP = 000 nothing, BP = 001 with TB = SEC = 0 the top 64 KB, anything else everything.
final class PuceSimulee: LiaisonISP {
    var wpSuitB = true
    var regs = [UInt8](repeating: 0, count: 256)
    var page: UInt8 = 0
    var internes: [UInt16: UInt8] = [0x0000: 0xD0, 0x000F: 0x04, 0x1012: 0x01, 0xFE02: 0x00]
    var flash = [UInt8](repeating: 0xFF, count: 0x100000)
    var etat1: UInt8 = 0xFC, wel = false, isp = false, crcFait = false
    var fifo: [UInt8] = [], lecture = 0
    var programmations = 0, effacements = 0, ecrituresSR = 0, ecrituresApresRedemarrage = 0, sessions = 0
    /// Each program in this sector writes a wrong byte.
    var erreurPersistante: Int? = nil
    /// The chip restarts at the N-th checksum or program.
    var redemarrageA: Int? = nil
    private var evenements = 0
    /// Video link cut: from the a-th access of any kind, n accesses refused.
    var coupureLien: (a: Int, n: Int)? = nil
    private(set) var acces = 0
    private func lienCoupe() -> Bool {
        acces += 1
        guard let c = coupureLien else { return false }
        return acces >= c.a && acces < c.a + c.n
    }
    /// Full read: reads of more than `paquetMax` bytes refused (as macOS could), data wrong beyond `fenetreMax` bytes after
    /// a read command, `coupure`: from the a-th block read, n block reads refused (I²C channel cut for a while), chip
    /// leaving ISP mode by itself at the N-th block read.
    var paquetMax: Int? = nil, fenetreMax: Int? = nil, coupure: (a: Int, n: Int)? = nil, sortieISPA: Int? = nil
    var lecturesBloc = 0, depuisCommande = 0, taillesLues: Set<Int> = [], ecritures: Set<[UInt8]> = []

    init(image: [UInt8]) {
        flash.replaceSubrange(0..<image.count, with: image)
        for i in 0xBB000..<0xBD000 { flash[i] = UInt8(i & 0x7F) }    // settings
        regs[0x62] = 0x06; regs[0x63] = 0x50; regs[0x6A] = 0x03; regs[0x6B] = 0x0B; regs[0x6D] = 0xFF; regs[0x6E] = 0x05
        regs[0x60] = 0x5E
    }
    var wpHaute: Bool { wpSuitB && internes[0x1012] == 1 && internes[0xFE02] == 1 }
    var adresse: Int { Int(regs[0x64]) << 16 | Int(regs[0x65]) << 8 | Int(regs[0x66]) }
    func protegee(_ a: Int) -> Bool {
        let bp = (etat1 >> 2) & 7
        if bp == 0 { return false }
        if bp == 1 && etat1 & 0x60 == 0 { return a >= 0xF0000 }
        return true
    }
    private func redemarreMaintenant() -> Bool {
        evenements += 1
        guard evenements == redemarrageA else { return false }
        isp = false; crcFait = false; regs[0x60] = 0x5E; internes[0xFE02] = 0
        return true
    }

    func lire(_ r: UInt8) -> UInt8? {
        if lienCoupe() { return nil }
        switch r {
        case 0x6F: return isp ? 0x90 | (crcFait ? 0x02 : 0) : 0
        case 0xF5: return regs[0xF4] == 0x9F ? page : internes[UInt16(page) << 8 | UInt16(regs[0xF4]), default: 0]
        default: return regs[Int(r)]
        }
    }
    func lireBloc(_ r: UInt8, _ n: Int) -> [UInt8]? {
        guard r == 0x70, !lienCoupe() else { return nil }
        lecturesBloc += 1
        if let m = paquetMax, n > m { return nil }
        if let c = coupure, lecturesBloc >= c.a, lecturesBloc < c.a + c.n { return nil }
        if lecturesBloc == sortieISPA { isp = false; crcFait = false; regs[0x60] = 0x5E }
        taillesLues.insert(n)
        defer { lecture += n; depuisCommande += n }
        if isp && fenetreMax == nil { return Array(flash[lecture..<lecture + n]) }
        return (0..<n).map { k in !isp || depuisCommande + k >= fenetreMax ?? .max ? 0xFF : flash[lecture + k] }
    }
    func ecrire(_ r: UInt8, _ v: UInt8) -> Bool {
        if lienCoupe() { return false }
        ecritures.insert([r, v])
        if !isp && !(r == 0x6F && v == 0x80) { ecrituresApresRedemarrage += 1; return true }
        switch r {
        case 0x6F:
            crcFait = false
            switch v {
            case 0x80: if !isp { sessions += 1 }; isp = true   // a new session only when entering ISP mode
            case 0x84: crc()
            case 0xA0: programmer()
            default: isp = false
            }
        case 0x60:
            regs[0x60] = v & 0xFE
            if v & 1 == 1 { executer(v) }
        case 0xF5:
            if regs[0xF4] == 0x9F { page = v } else { internes[UInt16(page) << 8 | UInt16(regs[0xF4])] = v }
        default:
            regs[Int(r)] = v
        }
        return true
    }
    func ecrireBloc(_ r: UInt8, _ d: [UInt8]) -> Bool {
        if lienCoupe() { return false }
        if !isp { ecrituresApresRedemarrage += 1; return true }
        if r == 0x70 { fifo += d }
        return true
    }
    func pause(_ secondes: Double) {}

    private func executer(_ c: UInt8) {
        let op = regs[0x61]
        switch c >> 5 {
        case 2:
            if op == 0x9F { regs[0x67] = 0x5E; regs[0x68] = 0x60; regs[0x69] = 0x14 }
            if op == 0x05 { regs[0x67] = etat1 | (wel ? 0x02 : 0) }
            if op == 0x35 { regs[0x67] = 0x18 }
            if op == 0x03 { lecture = adresse; depuisCommande = 0 }
        case 1:
            if op == 0x06 { wel = true }
            if op == 0x04 { wel = false }
        case 4:
            if regs[0x63] == 0x50, op == 0x01, etat1 & 0x80 == 0 || wpHaute { etat1 = regs[0x64] & 0xFC; ecrituresSR += 1 }
        case 5:
            guard op == 0x20 else { return }
            let s = adresse & ~0xFFF
            guard !protegee(s), regs[0x62] == 0x06 else { return }
            for i in s..<s + 0x1000 { flash[i] = 0xFF }
            effacements += 1
        default:
            break
        }
    }
    private func programmer() {
        let n = Int(regs[0x71]) + 1, a = adresse
        var d = Array(fifo.prefix(n))
        fifo = []
        if redemarreMaintenant() { return }
        guard !protegee(a), regs[0x6D] == 0x02, regs[0x62] == 0x06 else { return }
        if let e = erreurPersistante, (e..<e + 0x1000).contains(a), d[0] != 0 { d[0] = 0 }
        for (k, b) in d.enumerated() { flash[a + k] &= b }
        programmations += 1
    }
    private func crc() {
        if redemarreMaintenant() { return }
        let fin = Int(regs[0x72]) << 16 | Int(regs[0x73]) << 8 | Int(regs[0x74])
        regs[0x75] = crc8Puce(flash[adresse...fin])
        crcFait = true
    }
}

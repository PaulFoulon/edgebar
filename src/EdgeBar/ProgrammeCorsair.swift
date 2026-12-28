// Reads the firmware inside Corsair's own updater, chosen by the user in the Finder. EdgeBar contains no Corsair file
// and downloads none: it only knows the size and the SHA-256 hash of the images it accepts.
// The Windows program is never run. It is a self-extracting file: a ZIP archive follows a small loader, and the real
// program inside (a .NET assembly) holds each image as a resource, stored as is after its length (4 bytes, little-endian).
// Everything read from the file is bounds-checked: it comes from outside.
import Compression
import CryptoKit
import Foundation

enum ProgrammeCorsair {
    struct Image { let nom: String; let taille: Int; let sha: String }
    /// Images of the updater 1.0.0.14, the only version checked so far.
    static let imageMcu = Image(nom: "microcontroller V1.00.23_RC19", taille: 77_648,
                                sha: "002ca9fa4a2e53c84473fe9a4cc6ecd198d932dce7e82e44b7664f7bd4152204")
    static let imageAffichage = Image(nom: "display chip 0501V_RC21", taille: 524_288,
                                      sha: "4a3bbb181d300af40f1c04324eca60ec6fbb9db6f73362f1d009869c4bfd18b8")
    /// Touch panel firmware, stored as an Intel HEX text (`decoderHex`).
    static let imageTactile = Image(nom: "touch panel V2.0.26_RC19", taille: 188_590,
                                    sha: "f0d45f527d313b8ffa2b7e8abcc26c50fdb3ec8a53a1ca0535ea83e8b6f21d98")
    /// What the touch panel reports with `imageTactile`.
    static let versionTactile = "V2.0.26_RC19"
    static let programmeInterne = "XENEON EDGE Firmware Updater.exe"
    static let tailleMax = 1 << 30          // whole file
    static let tailleInterneMax = 64 << 20  // unpacked program (1.4 MB in 1.0.0.14)

    struct Firmwares { let mcu: [UInt8]; let affichage: [UInt8] }

    enum Erreur: Error, Equatable, CustomStringConvertible {
        case illisible, pasLeProgramme, abime, autreVersion
        var description: String {
            switch self {
            case .illisible: return "This file cannot be read."
            case .pasLeProgramme: return "This is not Corsair's XENEON EDGE Firmware Updater."
            case .abime: return "This file is damaged or incomplete. Download it again from Corsair."
            case .autreVersion: return "This version of Corsair's updater is not supported by this EdgeBar. Check for an EdgeBar update, or use Corsair's updater 1.0.0.14."
            }
        }
    }

    static func lire(_ url: URL) throws -> Firmwares { try lire(donnees(url)) }

    /// The touch panel firmware of the updater, as the raw image the panel's bootloader takes (first byte at 0x1000).
    static func lireTactile(_ url: URL) throws -> [UInt8] { try lireTactile(donnees(url)) }

    private static func donnees(_ url: URL) throws -> Data {
        guard let t = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, t <= tailleMax,
              let d = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw Erreur.illisible }
        return d
    }

    static func lire(_ d: Data, mcu: Image = imageMcu, affichage: Image = imageAffichage) throws -> Firmwares {
        let programme = try programme(d)
        guard let m = chercher(mcu, dans: programme), let a = chercher(affichage, dans: programme) else { throw Erreur.autreVersion }
        return Firmwares(mcu: m, affichage: a)
    }

    static func lireTactile(_ d: Data, tactile: Image = imageTactile) throws -> [UInt8] {
        guard let hex = chercher(tactile, dans: try programme(d)) else { throw Erreur.autreVersion }
        guard let image = decoderHex(hex, depart: 0x1000) else { throw Erreur.abime }
        return image
    }

    /// Unpacked inner program.
    private static func programme(_ d: Data) throws -> Data {
        let d = d.startIndex == 0 ? d : Data(d)
        guard d.count > 2, d[0] == 0x4D, d[1] == 0x5A else { throw Erreur.pasLeProgramme }   // "MZ"
        return try extraire(programmeInterne, de: d)
    }

    /// Intel HEX → raw image starting at `depart`. nil unless every line is right (length, checksum), the data follows
    /// itself without a gap from `depart` on, and the end line is there.
    static func decoderHex(_ texte: [UInt8], depart: Int) -> [UInt8]? {
        func chiffre(_ c: UInt8) -> UInt8? {
            switch c {
            case 0x30...0x39: return c - 0x30
            case 0x41...0x46: return c - 0x37
            case 0x61...0x66: return c - 0x57
            default: return nil
            }
        }
        var image: [UInt8] = [], base = 0, fini = false
        for l in texte.split(whereSeparator: { $0 == 0x0D || $0 == 0x0A }) {
            guard !fini, l.first == UInt8(ascii: ":"), l.count % 2 == 1 else { return nil }
            var o: [UInt8] = [], i = l.startIndex + 1
            while i < l.endIndex {
                guard let h = chiffre(l[i]), let b = chiffre(l[i + 1]) else { return nil }
                o.append(h << 4 | b); i += 2
            }
            guard o.count >= 5, o.count == Int(o[0]) + 5, o.reduce(0, &+) == 0 else { return nil }
            let n = Int(o[0]), adresse = Int(o[1]) << 8 | Int(o[2])
            switch o[3] {
            case 0:
                guard base + adresse == depart + image.count else { return nil }
                image += o[4..<(4 + n)]
            case 1: fini = true
            case 2, 4:
                guard n == 2 else { return nil }
                base = (Int(o[4]) << 8 | Int(o[5])) << (o[3] == 2 ? 4 : 16)
            case 3, 5: break                      // start address: the bootloader always starts at 0x1000
            default: return nil
            }
        }
        return fini && !image.isEmpty ? image : nil
    }

    // MARK: ZIP archive at the end of the program

    private static func u16(_ d: Data, _ o: Int) -> Int { Int(d[o]) | Int(d[o + 1]) << 8 }
    private static func u32(_ d: Data, _ o: Int) -> Int { u16(d, o) | u16(d, o + 2) << 16 }

    private static func extraire(_ nom: String, de d: Data) throws -> Data {
        // End record: in the last 64 KB, unless a signature was added after it (then further up, still near the end).
        let debut = max(0, d.count - (1 << 20))
        guard let fin = d.range(of: Data([0x50, 0x4B, 5, 6]), options: .backwards, in: debut..<d.count)?.lowerBound,
              fin + 22 <= d.count else { throw Erreur.pasLeProgramme }
        let nombre = u16(d, fin + 10), tailleRep = u32(d, fin + 12), posRep = u32(d, fin + 16)
        let rep = fin - tailleRep, archive = rep - posRep   // the archive starts after the loader
        guard rep >= 0, archive >= 0 else { throw Erreur.abime }
        var o = rep
        for _ in 0..<nombre {
            guard o + 46 <= fin, u32(d, o) == 0x0201_4B50 else { throw Erreur.abime }
            let n = u16(d, o + 28), suite = o + 46 + n + u16(d, o + 30) + u16(d, o + 32)
            guard suite <= fin else { throw Erreur.abime }
            if d[(o + 46)..<(o + 46 + n)] == Data(nom.utf8) {
                return try decompresser(d, methode: u16(d, o + 10), compresse: u32(d, o + 20), taille: u32(d, o + 24),
                                        local: archive + u32(d, o + 42), limite: rep)
            }
            o = suite
        }
        throw Erreur.pasLeProgramme
    }

    private static func decompresser(_ d: Data, methode: Int, compresse: Int, taille: Int, local: Int, limite: Int) throws -> Data {
        guard local + 30 <= limite, u32(d, local) == 0x0403_4B50, taille > 0, taille <= tailleInterneMax else { throw Erreur.abime }
        let debut = local + 30 + u16(d, local + 26) + u16(d, local + 28)
        guard debut + compresse <= limite else { throw Erreur.abime }
        let source = d.subdata(in: debut..<(debut + compresse))
        switch methode {
        case 0:
            guard compresse == taille else { throw Erreur.abime }
            return source
        case 8:
            // COMPRESSION_ZLIB is raw DEFLATE, as in a ZIP archive
            var sortie = Data(count: taille)
            let n = sortie.withUnsafeMutableBytes { s in
                source.withUnsafeBytes { e -> Int in
                    guard let sp = s.bindMemory(to: UInt8.self).baseAddress, let ep = e.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(sp, taille, ep, compresse, nil, COMPRESSION_ZLIB)
                }
            }
            guard n == taille else { throw Erreur.abime }
            return sortie
        default: throw Erreur.abime
        }
    }

    // MARK: Images

    static func sha256<D: DataProtocol>(_ d: D) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    /// The image, found by its length then recognized by its hash: any other content is refused.
    private static func chercher(_ i: Image, dans d: Data) -> [UInt8]? {
        let longueur = Data((0..<4).map { UInt8(i.taille >> (8 * $0) & 0xFF) })
        var o = 0
        while let r = d.range(of: longueur, in: o..<d.count) {
            let debut = r.upperBound
            guard debut + i.taille <= d.count else { return nil }
            let c = d[debut..<(debut + i.taille)]
            if sha256(c) == i.sha { return [UInt8](c) }
            o = r.lowerBound + 1
        }
        return nil
    }
}

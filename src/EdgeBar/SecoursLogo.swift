// Backup copy of the original Corsair boot logo, kept INSIDE the display chip image, next to the logo shown.
//
// Why: the app contains no Corsair file, so it can only put the Corsair logo back if the image it read from the screen
// holds it. Once another logo has been written, a base read later (another Mac, the app reinstalled) would no longer
// have it. With this copy in the chip, any base read still contains the original logo.
//
// What the chip sees: nothing. The copy is plain data in free space at the end of bank 7, which the firmware leaves
// empty (all 0xFF in every image of the verified version, the official Corsair one included): the logo actually
// shown is still written in its usual place, and the firmware code is not changed. A Corsair update rewrites the whole
// image and erases the copy, but it puts the Corsair logo back anyway.
//
// Format, at the start of the zone (the rest stays 0xFF):
//   "EDGEBAR-LOGO-1" + 2 zero bytes | chip version, 16 bytes, zero padded | length of the logo areas (4 bytes, little
//   endian) | length of the compressed data (4 bytes) | SHA-256 of the logo areas (32 bytes) | zlib-compressed areas
// A copy is used only if everything matches, including the hash of the ORIGINAL Corsair logo for this version.
import Foundation
import Compression
import CryptoKit

enum SecoursLogo {
    /// Zone of the copy, per verified display chip version. 0501V_RC21: the firmware's data in bank 7 end at 0x7CF93;
    /// the copy starts 2 KB further, so that nothing that might read slightly past them ever sees it.
    /// 20250714V1: the data end at 0x7A507, the same zone is empty.
    static let zones: [String: Range<Int>] = ["0501V_RC21": 0x7D800..<0x80000, "20250714V1": 0x7D800..<0x80000]
    static let magie: [UInt8] = Array("EDGEBAR-LOGO-1".utf8) + [0, 0]
    static let entete = 72

    static func zone(_ p: BootLogo.Profil) -> Range<Int>? { zones[p.version] }

    /// Original Corsair logo areas held by a valid copy in `img`, or nil (no copy, damaged, other version).
    static func lire(_ img: [UInt8], profil p: BootLogo.Profil) -> [UInt8]? {
        guard let z = zone(p), let k = BaseLocale.connues[p.version], img.count >= z.upperBound else { return nil }
        let d = Array(img[z])
        guard Array(d[0..<16]) == magie, version(d) == p.version else { return nil }
        let n = le32(d, 32), c = le32(d, 36)
        let attendu = p.zones.reduce(0) { $0 + $1.count }
        guard n == attendu, c > 0, entete + c <= d.count, d[(entete + c)...].allSatisfy({ $0 == 0xFF }) else { return nil }
        guard let brut = decompresser(Array(d[entete..<entete + c]), taille: n), brut.count == n,
              Array(SHA256.hash(data: Data(brut))) == Array(d[40..<72]), BaseLocale.sha(brut) == k.shaCorsair else { return nil }
        return brut
    }

    /// The zone holds anything else than 0xFF (a copy, or unknown data).
    static func occupee(_ img: [UInt8], profil p: BootLogo.Profil) -> Bool {
        guard let z = zone(p), img.count >= z.upperBound else { return false }
        return img[z].contains { $0 != 0xFF }
    }

    /// `img` with a copy of `octets` (the original Corsair logo areas) in the zone; nil if it cannot be made.
    static func ajouter(_ img: [UInt8], octets: [UInt8], profil p: BootLogo.Profil) -> [UInt8]? {
        guard let z = zone(p), let k = BaseLocale.connues[p.version], img.count >= z.upperBound,
              octets.count == p.zones.reduce(0, { $0 + $1.count }), BaseLocale.sha(octets) == k.shaCorsair,
              let comp = compresser(octets), entete + comp.count <= z.count else { return nil }
        var v = Array(p.version.utf8.prefix(16)); v += [UInt8](repeating: 0, count: 16 - v.count)
        var bloc = magie + v + le32(octets.count) + le32(comp.count) + Array(SHA256.hash(data: Data(octets))) + comp
        bloc += [UInt8](repeating: 0xFF, count: z.count - bloc.count)
        var r = img
        r.replaceSubrange(z, with: bloc)
        guard lire(r, profil: p) == octets else { return nil }      // read back before use
        return r
    }

    /// `img` with the zone emptied (0xFF): the image as the firmware alone would have it (hash checks).
    static func effacer(_ img: [UInt8], profil p: BootLogo.Profil) -> [UInt8] {
        guard let z = zone(p), img.count >= z.upperBound else { return img }
        var r = img
        r.replaceSubrange(z, with: [UInt8](repeating: 0xFF, count: z.count))
        return r
    }

    /// `img` with `octets` put back in the logo areas (the copy itself is kept).
    static func remettre(_ img: [UInt8], octets: [UInt8], profil p: BootLogo.Profil) -> [UInt8]? {
        guard octets.count == p.zones.reduce(0, { $0 + $1.count }) else { return nil }
        var r = img, i = 0
        for z in p.zones { r.replaceSubrange(z, with: octets[i..<i + z.count]); i += z.count }
        return r
    }

    // MARK: Helpers

    private static func version(_ d: [UInt8]) -> String { String(decoding: d[16..<32].prefix { $0 != 0 }, as: UTF8.self) }
    private static func le32(_ d: [UInt8], _ i: Int) -> Int { Int(d[i]) | Int(d[i + 1]) << 8 | Int(d[i + 2]) << 16 | Int(d[i + 3]) << 24 }
    private static func le32(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24 & 0xFF)] }

    static func compresser(_ d: [UInt8]) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: d.count + 1024)
        let n = compression_encode_buffer(&out, out.count, d, d.count, nil, COMPRESSION_ZLIB)
        return n > 0 ? Array(out.prefix(n)) : nil
    }

    static func decompresser(_ d: [UInt8], taille: Int) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: taille + 16)
        let n = compression_decode_buffer(&out, out.count, d, d.count, nil, COMPRESSION_ZLIB)
        return n == taille ? Array(out.prefix(n)) : nil
    }
}

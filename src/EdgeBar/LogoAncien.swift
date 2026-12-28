// Boot logo of the first display chip version, 20250714V1 (screens never updated by Corsair's 1.0.0.14 updater).
//
// Same compression as 0501V_RC21 (BootLogo.decode / encode), but another layout, read in an image of that version:
//   - ONE block instead of four, 348×342: the chip has no drawing per orientation;
//   - the drawing has 16 levels: palette index 0 is black, 15 is white, 7 and 8 are the grays of the edges;
//   - tiles at byte 783 of the content, stored as 27-byte bit planes ("units", 640 of them). A cell is:
//       00 n c      n pixels of color c
//       4C i ab     1-bit tile, unit i, color a on background b
//       C0 i 00     4-bit tile, units 4i to 4i + 3 (plane 0 first)
//       9F 00 F8    the only 2-bit tile, units 14 and 15.
// EdgeBar writes only 1-bit tiles, white on black: that kind of cell is already used by the original logo.
// Tried on a real screen on 28 Dec 2026 (microcontroller V1.00.23_RC19): drawing written, seen at start-up, chip read back
// identical, then the Corsair logo put back byte for byte.
// This file does NOT talk to the screen: it only reads and produces bytes.
import Foundation

extension BootLogo {
    /// Version 20250714V1, read from a screen on 7 Dec 2026. `tuilesMax`: 1-bit tiles, limited by their 8-bit number.
    static let profil20250714 = Profil(version: "20250714V1", blocs: [
        Bloc(adr: 0x529D7, nom: "unique", deg: 0, dx: 0, dy: 0, w: 348, h: 342, debutTuiles: 783,
             L: 10457, tuilesMax: 256, lignes: 19, ancien: true),
    ])
    /// Bit planes in the block: the decompressed size never exceeds the original one.
    private static let plansAncien = 640
    private static let plan2Bits = 14

    /// Rendering of an old block: 0 (black) to 255 (white). `lg.tiles` holds the bit planes.
    static func pixelsAncien(_ lg: Logo) -> Pixels {
        let plans = lg.tiles.map(tuileVersLignes)
        let vide = [[UInt8]](repeating: [UInt8](repeating: 0, count: 12), count: 18)
        func plan(_ i: Int) -> [[UInt8]] { i < plans.count ? plans[i] : vide }
        var img: Pixels = []
        for rc in lg.cells {
            var bande = [[UInt8]](repeating: [], count: 18)
            for c in rc {
                switch c[0] {
                case 0x4C:
                    let p = plan(Int(c[1]))
                    for y in 0..<18 { bande[y] += p[y].map { ($0 != 0 ? c[2] >> 4 : c[2] & 15) * 17 } }
                case 0xC0:
                    let p = (0..<4).map { plan(4 * Int(c[1]) + $0) }
                    for y in 0..<18 { bande[y] += (0..<12).map { x in (p[0][y][x] | p[1][y][x] << 1 | p[2][y][x] << 2 | p[3][y][x] << 3) * 17 } }
                case 0x9F:
                    let p = [plan(plan2Bits), plan(plan2Bits + 1)], niveaux: [UInt8] = [0, 8, 15, 15]
                    for y in 0..<18 { bande[y] += (0..<12).map { x in niveaux[Int(p[0][y][x] | p[1][y][x] << 1)] * 17 } }
                default:
                    for y in 0..<18 { bande[y] += [UInt8](repeating: (c[2] & 15) * 17, count: Int(c[1])) }
                }
            }
            img += bande
        }
        return img
    }

    /// A 0/1 drawing (672×342, like the gallery) → 0/1 drawing of the old block's size: centered on its content, reduced
    /// only if it is too wide.
    static func adapter(_ src: Pixels, _ W: Int, _ H: Int) -> Pixels {
        var vide = Pixels(repeating: [UInt8](repeating: 0, count: W), count: H)
        var x0 = Int.max, x1 = -1, y0 = Int.max, y1 = -1
        for (y, r) in src.enumerated() { for (x, v) in r.enumerated() where v != 0 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        guard x1 >= 0 else { return vide }
        let cw = x1 - x0 + 1, ch = y1 - y0 + 1
        if cw <= W, ch <= H {
            let dx = (W - cw) / 2, dy = min(y0, H - ch)
            for y in 0..<ch { for x in 0..<cw where src[y0 + y][x0 + x] != 0 { vide[dy + y][dx + x] = 1 } }
            return vide
        }
        // reduced: a pixel is white if at least half of the area it covers is white (4 × 4 samples)
        let e = max(Double(cw) / Double(W - 12), Double(ch) / Double(H - 12))
        let w = min(W, Int(Double(cw) / e)), h = min(H, Int(Double(ch) / e))
        let dx = (W - w) / 2, dy = (H - h) / 2
        for y in 0..<h { for x in 0..<w {
            var n = 0
            for j in 0..<4 { for i in 0..<4 {
                let sx = min(cw - 1, Int((Double(x) + (Double(i) + 0.5) / 4) * e)), sy = min(ch - 1, Int((Double(y) + (Double(j) + 0.5) / 4) * e))
                if src[y0 + sy][x0 + sx] != 0 { n += 1 }
            } }
            if n >= 8 { vide[dy + y][dx + x] = 1 }
        } }
        return vide
    }

    /// 0/1 drawing of the block's size → old block content: white 1-bit tiles on black. Refused if it does not fit.
    static func versLogoAncien(_ px: Pixels, _ b: Bloc) throws -> Logo {
        var lg = versLogo(px)
        guard lg.tiles.count <= b.tuilesMax else {
            throw Erreur("\(lg.tiles.count) different tiles, the space only allows \(b.tuilesMax). Simplify the image.")
        }
        lg.cells = lg.cells.map { $0.map { c in c[0] == 0x4C ? [0x4C, c[1], 0xF0] : [0, c[1], c[2] != 0 ? 15 : 0] } }
        let carte = 3 * lg.rows.count + 3 + 3 * lg.cells.joined().count
        guard carte <= b.debutTuiles else {
            throw Erreur("the drawing's map exceeds the available space (\(carte) bytes for \(b.debutTuiles)). Simplify the image.")
        }
        lg.trailer = []
        return lg
    }

    /// Room left for the padding after `n` 1-bit tiles, in nibbles.
    static func placeAncien(_ n: Int) -> Int { (plansAncien - n) * 54 }
}

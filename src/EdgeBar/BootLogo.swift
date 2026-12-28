// Boot logo of the XENEON EDGE (Realtek display chip): decoding, accurate preview and building of an image.
// Port of the encoder written for this project while working out the format, verified byte for byte against it.
// This file does NOT talk to the screen: it only reads and produces bytes.
import Foundation
import CoreGraphics
import ImageIO

enum BootLogo {
    // MARK: Format
    static let lengths = [1, 3, 4, 4, 4, 5, 5, 5, 6, 6, 6, 6, 7, 7, 7, 8]
    /// Canonical codes, as bits (0/1) in write order.
    static let codes: [[UInt8]] = {
        var out: [[UInt8]] = [], c = 0, prev = lengths[0]
        for l in lengths {
            c <<= (l - prev); prev = l
            out.append((0..<l).map { UInt8((c >> (l - 1 - $0)) & 1) })
            c += 1
        }
        return out
    }()

    /// One logo block: the same drawing rotated (`deg`) then offset (`dx`, `dy`). `debutTuiles`: FIXED position of the tiles
    /// in the decompressed content (that of the original logo, read as is by the chip); `L`: stream length,
    /// kept on every write; `tuilesMax`: tiles of the original logo (space in the chip's memory).
    struct Bloc: Codable, Equatable {
        let adr: Int; let nom: String; let deg: Int; let dx: Int; let dy: Int; let w: Int; let h: Int; let debutTuiles: Int
        let L: Int; let tuilesMax: Int; let lignes: Int
        /// Layout of the first display chip version (LogoAncien.swift). Optional: absent from the bases saved earlier.
        var ancien: Bool? = nil
        var libelle: String { "\(deg)°" }
        /// End of the block and of its line-start table.
        var finZone: Int { adr + 10 + L + 2 * lignes }
    }
    /// Profile of a display chip version: where the 4 logo blocks are.
    struct Profil: Codable, Equatable {
        let version: String
        let blocs: [Bloc]
        /// 0°/180° orientation inferred from the block order (not verified): only for a detected version.
        var orientationSupposee = false
        /// Editable areas (blocks + tables), merged.
        var zones: [Range<Int>] {
            var z: [Range<Int>] = []
            for r in blocs.map({ $0.adr..<$0.finZone }).sorted(by: { $0.lowerBound < $1.lowerBound }) {
                if let d = z.last, r.lowerBound <= d.upperBound { z[z.count - 1] = d.lowerBound..<max(d.upperBound, r.upperBound) } else { z.append(r) }
            }
            return z
        }
    }
    /// Version 0501V_RC21 (Corsair 1.0.0.14), verified on the screen.
    static let profil0501 = Profil(version: "0501V_RC21", blocs: [
        Bloc(adr: 0x62973, nom: "paysage",             deg: 0,   dx: 0,   dy: 0,   w: 672, h: 342, debutTuiles: 837, L: 3368, tuilesMax: 168, lignes: 19),
        Bloc(adr: 0x64511, nom: "paysage_180",         deg: 180, dx: -11, dy: -2,  w: 672, h: 342, debutTuiles: 837, L: 3362, tuilesMax: 168, lignes: 19),
        Bloc(adr: 0x65263, nom: "portrait_90_horaire", deg: 90,  dx: -2,  dy: 0,   w: 348, h: 666, debutTuiles: 945, L: 3306, tuilesMax: 164, lignes: 37),
        Bloc(adr: 0x636FB, nom: "portrait_90_inverse", deg: 270, dx: 0,   dy: -11, w: 348, h: 666, debutTuiles: 972, L: 3522, tuilesMax: 172, lignes: 37),
    ])
    static var blocs: [Bloc] { profil0501.blocs }
    static let largeur = 672, hauteur = 342
    /// Official Corsair 1.0.0.14 image (display chip 0501V_RC21), the only accepted base.
    static let shaOfficiel = "4a3bbb181d300af40f1c04324eca60ec6fbb9db6f73362f1d009869c4bfd18b8"

    typealias Pixels = [[UInt8]]          // rows of 0/1
    typealias Cell = [UInt8]              // 3 bytes
    struct Logo { var rows: [Cell]; var cells: [[Cell]]; var tiles: [[UInt8]]; var trailer: [UInt8] }
    struct Bloque { let table: [UInt8]; let L: Int; let nibbles: [UInt8]; let padFF: Bool; let fin: Int }
    struct Erreur: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }

    // MARK: VLC layer
    static func decode(_ img: [UInt8], _ a: Int) throws -> Bloque {
        var table: [UInt8] = []
        for x in img[a..<a + 8] { table += [x >> 4, x & 15] }
        guard table.sorted() == (0..<16).map(UInt8.init) else { throw Erreur(String(format: "0x%X: not a compressed block", a)) }
        let L = Int(img[a + 8]) << 8 | Int(img[a + 9])
        guard a + 10 + L <= img.count else { throw Erreur("block outside the image") }
        var bits: [UInt8] = []
        bits.reserveCapacity(L * 8)
        for b in img[(a + 10)..<(a + 10 + L)] { for k in 0..<8 { bits.append((b >> k) & 1) } }
        // code index: (length, value) → symbol
        var dec: [Int: Int] = [:]
        for (i, c) in codes.enumerated() { dec[c.count << 16 | c.reduce(0) { $0 << 1 | Int($1) }] = i }
        var lastZero = -1
        for (i, b) in bits.enumerated() where b == 0 { lastZero = i }
        var out: [UInt8] = [], cur = 0, n = 0, k = 0, padFF = false
        while k < bits.count {
            if n == 0 && lastZero < k { padFF = true; break }
            cur = cur << 1 | Int(bits[k]); n += 1; k += 1
            if let s = dec[n << 16 | cur] { out.append(table[s]); cur = 0; n = 0 }
            else if n > 8 { throw Erreur("invalid code") }
        }
        if n != 0 { throw Erreur("incomplete code at end of stream") }
        return Bloque(table: table, L: L, nibbles: out, padFF: padFF, fin: a + 10 + L)
    }

    static func tableParFrequence(_ nib: [UInt8]) -> [UInt8] {
        var cnt = [Int](repeating: 0, count: 16)
        for n in nib { cnt[Int(n)] += 1 }
        return (0..<16).sorted { cnt[$0] != cnt[$1] ? cnt[$0] > cnt[$1] : $0 < $1 }.map(UInt8.init)
    }

    static func encode(_ nib: [UInt8], table: [UInt8], padFF: Bool = true) -> [UInt8] {
        var rang = [Int](repeating: 0, count: 16)
        for (i, v) in table.enumerated() { rang[Int(v)] = i }
        var bits: [UInt8] = []
        for n in nib { bits += codes[rang[Int(n)]] }
        if padFF { bits += [UInt8](repeating: 1, count: (8 - bits.count % 8) % 8 + 8) }
        else { bits += [UInt8](repeating: 0, count: (8 - bits.count % 8) % 8) }
        var data: [UInt8] = []
        for i in stride(from: 0, to: bits.count, by: 8) {
            var b: UInt8 = 0
            for k in 0..<8 { b |= bits[i + k] << k }
            data.append(b)
        }
        let head = (0..<8).map { table[2 * $0] << 4 | table[2 * $0 + 1] }
        return head + [UInt8(data.count >> 8), UInt8(data.count & 255)] + data
    }

    // MARK: Logo layer
    static func parse(_ nib: [UInt8], debutTuiles t0: Int) throws -> Logo {
        let by = (0..<nib.count / 2).map { nib[2 * $0] << 4 | nib[2 * $0 + 1] }
        var rows: [Cell] = [], p = 0
        while p + 3 <= by.count && by[p] == 0x80 { rows.append(Array(by[p..<p + 3])); p += 3 }
        guard p + 3 <= by.count, by[p..<p + 3].allSatisfy({ $0 == 0 }) else { throw Erreur("unreadable map") }
        p += 3
        var cells: [[Cell]] = []
        for r in rows {
            let n = Int(r[2])
            guard p + 3 * n <= by.count else { throw Erreur("truncated map") }
            cells.append((0..<n).map { Array(by[p + 3 * $0..<p + 3 * $0 + 3]) }); p += 3 * n
        }
        guard t0 >= p, t0 <= by.count, by[p..<t0].allSatisfy({ $0 == 0 }) else { throw Erreur("map longer than the space before the tiles") }
        let rest = Array(nib[(2 * t0)...])
        let nt = rest.count / 54
        return Logo(rows: rows, cells: cells, tiles: (0..<nt).map { Array(rest[54 * $0..<54 * $0 + 54]) }, trailer: Array(rest[(54 * nt)...]))
    }

    static func nibbles(_ lg: Logo, debutTuiles t0: Int) throws -> [UInt8] {
        var by: [UInt8] = []
        for r in lg.rows { by += r }
        by += [0, 0, 0]
        for rc in lg.cells { for c in rc { by += c } }
        guard by.count <= t0 else { throw Erreur("map too long (\(lg.cells.joined().count) cells) for the fixed tile position") }
        by += [UInt8](repeating: 0, count: t0 - by.count)
        var n: [UInt8] = []
        n.reserveCapacity(by.count * 2 + lg.tiles.count * 54)
        for x in by { n += [x >> 4, x & 15] }
        for t in lg.tiles { n += t }
        return n + lg.trailer
    }

    static func tableLignes(_ cells: [[Cell]]) -> [UInt8] {
        var out: [UInt8] = [], s = 0
        for rc in cells { out += [UInt8(s >> 8), UInt8(s & 255)]; s += rc.count }
        return out
    }

    // MARK: Tiles ↔ pixels
    static func tuileVersLignes(_ t: [UInt8]) -> [[UInt8]] {
        var rows: [[UInt8]] = []
        for w in 0..<9 {
            let g = Array(t[w * 6..<w * 6 + 6])
            var b: [UInt8] = []
            for p in [4, 5, 2, 3, 0, 1] { for k in (0..<4).reversed() { b.append((g[p] >> k) & 1) } }
            rows.append(Array(b[0..<12])); rows.append(Array(b[12..<24]))
        }
        return rows
    }

    static func lignesVersTuile(_ px: [[UInt8]]) -> [UInt8] {
        var t: [UInt8] = []
        for w in 0..<9 {
            let b = px[2 * w] + px[2 * w + 1]
            let g = (0..<6).map { k in (0..<4).reduce(UInt8(0)) { $0 << 1 | b[4 * k + $1] } }
            var n = [UInt8](repeating: 0, count: 6)
            for (dst, src) in zip([4, 5, 2, 3, 0, 1], 0..<6) { n[dst] = g[src] }
            t += n
        }
        return t
    }

    static func pixels(_ lg: Logo) -> Pixels {
        var img: Pixels = []
        for rc in lg.cells {
            var line = [[UInt8]](repeating: [], count: 18)
            for c in rc {
                if c[0] == 0x4C {
                    let idx = Int(c[1])
                    let px = idx < lg.tiles.count ? tuileVersLignes(lg.tiles[idx]) : [[UInt8]](repeating: [UInt8](repeating: 0, count: 12), count: 18)
                    let fg = c[2] >> 4, bg = c[2] & 15
                    for y in 0..<18 { line[y] += px[y].map { $0 != 0 ? fg : bg } }
                } else {
                    for y in 0..<18 { line[y] += [UInt8](repeating: c[2] & 15, count: Int(c[1])) }
                }
            }
            img += line
        }
        return img
    }

    static func versLogo(_ img: Pixels, maxBlanc: Int = 252) -> Logo {
        let H = img.count, W = img[0].count
        var tiles: [[UInt8]] = [], index: [[UInt8]: Int] = [:], rows: [Cell] = [], cells: [[Cell]] = []
        for ty in 0..<H / 18 {
            var rc: [Cell] = []
            for tx in 0..<W / 12 {
                let blk = (0..<18).map { Array(img[ty * 18 + $0][tx * 12..<tx * 12 + 12]) }
                let flat = Set(blk.joined())
                if flat.count == 1 {
                    let col = flat.first!
                    if let last = rc.last, last[0] == 0, last[2] == col, Int(last[1]) + 12 <= maxBlanc {
                        rc[rc.count - 1] = [0, last[1] + 12, col]
                    } else { rc.append([0, 12, col]) }
                } else {
                    let t = lignesVersTuile(blk)
                    let i: Int
                    if let k = index[t] { i = k } else { i = tiles.count; index[t] = i; tiles.append(t) }
                    rc.append([0x4C, UInt8(truncatingIfNeeded: i), 0x10])
                }
            }
            rows.append([0x80, 0x11, UInt8(truncatingIfNeeded: rc.count)]); cells.append(rc)
        }
        return Logo(rows: rows, cells: cells, tiles: tiles, trailer: [])
    }

    static func tourner(_ m: Pixels, _ deg: Int) -> Pixels {
        let h = m.count, w = m[0].count
        switch deg {
        case 0: return m
        case 180: return m.reversed().map { $0.reversed() }
        case 90: return (0..<w).map { x in (0..<h).map { y in m[h - 1 - y][x] } }   // clockwise quarter turn
        default: return (0..<w).map { x in (0..<h).map { y in m[y][w - 1 - x] } }   // counter-clockwise quarter turn
        }
    }

    static func placer(_ src: Pixels, _ W: Int, _ H: Int, _ dx: Int, _ dy: Int) -> Pixels {
        let h = src.count, w = src[0].count
        return (0..<H).map { y in (0..<W).map { x in
            let sy = y - dy, sx = x - dx
            return (0..<h).contains(sy) && (0..<w).contains(sx) ? src[sy][sx] : 0
        } }
    }

    /// Padding nibbles so that the stream is exactly L bytes long ("ff" ending), their count a multiple of 6.
    static func bourrage(bits: Int, L: Int, place: Int, table: [UInt8]) -> [UInt8]? {
        let P = 8 * (L - 1) - bits
        if P < 0 { return nil }
        if P < 8 { return [] }
        let premierRang: [Int: Int] = [1: 0, 3: 1, 4: 2, 5: 5, 6: 8, 7: 12, 8: 15]
        var k = 6
        while k <= place {
            if k <= P && P <= 8 * k {
                var Ls = [Int](repeating: 1, count: k), extra = P - k, i = 0
                while extra > 0 && i < k {
                    let add = min(7, extra)
                    if add == 1 {
                        if i > 0 && Ls[i - 1] > 3 { Ls[i - 1] -= 1; Ls[i] = 3; extra = 0 } else { break }
                    } else { Ls[i] += add; extra -= add }
                    i += 1
                }
                if extra == 0 && Ls.allSatisfy({ premierRang[$0] != nil }) { return Ls.map { table[premierRang[$0]!] } }
            }
            k += 6
        }
        return nil
    }

    // MARK: Building
    struct Rapport { let nom: String; let tuiles: Int; let tuilesMax: Int; let octets: Int; let inchange: Bool }
    struct Resultat { let image: [UInt8]; let rapports: [Rapport]; let modifies: Int }

    /// Chip-accurate rendering of one block of the image (tiles read at their fixed position).
    static func rendu(_ img: [UInt8], _ b: Bloc) throws -> (Pixels, Bloque, Logo) {
        let d = try decode(img, b.adr)
        let lg = try parse(d.nibbles, debutTuiles: b.debutTuiles)
        return (b.ancien == true ? pixelsAncien(lg) : pixels(lg), d, lg)
    }

    /// New image: `base` (512 KB) with the drawing `src` (672×342, 0/1) in all the blocks of the profile (0501V_RC21: 4
    /// orientations; 20250714V1: one block, the drawing being adapted to its size).
    /// Each block keeps its length and address; refused (throw) if the drawing does not fit.
    static func fabriquer(base: [UInt8], dessin src: Pixels, seulement: String? = nil, profil: Profil = profil0501) throws -> Resultat {
        // a drawing read from an old block already has the size of that block
        let tailleBloc = profil.blocs.contains { $0.ancien == true && src.count == $0.h && src[0].count == $0.w }
        guard tailleBloc || (src.count == hauteur && src[0].count == largeur) else { throw Erreur("the drawing must be 672×342") }
        var img = base, zones: [Range<Int>] = [], rapports: [Rapport] = []
        for b in profil.blocs {
            if let s = seulement, s != b.nom { continue }
            let ancien = b.ancien == true
            if ancien, tailleBloc, let (px0, _, _) = try? rendu(img, b), px0 == src {
                rapports.append(Rapport(nom: b.nom, tuiles: b.tuilesMax, tuilesMax: b.tuilesMax, octets: 10 + b.L, inchange: true)); continue
            }
            let dessin = ancien ? adapter(src, b.w, b.h) : placer(tourner(src, b.deg), b.w, b.h, b.dx, b.dy)
            // what the chip will show: an old block is rendered from 0 to 255
            let px = ancien ? dessin.map { $0.map { $0 * 255 } } : dessin
            // drawing identical to the block in the base: keep its bytes
            if let (px0, _, _) = try? rendu(img, b), px == px0 {
                rapports.append(Rapport(nom: b.nom, tuiles: b.tuilesMax, tuilesMax: b.tuilesMax, octets: 10 + b.L, inchange: true)); continue
            }
            var lg = ancien ? try versLogoAncien(dessin, b) : versLogo(dessin)
            guard lg.tiles.count <= b.tuilesMax else {
                throw Erreur("Orientation \(b.libelle): \(lg.tiles.count) different tiles, the space only allows \(b.tuilesMax). Simplify the image.")
            }
            guard lg.cells.allSatisfy({ $0.count <= 255 }) else { throw Erreur("Orientation \(b.libelle): too many cells on one line") }
            lg.trailer = []
            let nib = try nibbles(lg, debutTuiles: b.debutTuiles)
            let table = tableParFrequence(nib)
            var rang = [Int](repeating: 0, count: 16)
            for (i, v) in table.enumerated() { rang[Int(v)] = i }
            let bits = nib.reduce(0) { $0 + lengths[rang[Int($1)]] }
            guard let pad = bourrage(bits: bits, L: b.L, place: ancien ? placeAncien(lg.tiles.count) : (b.tuilesMax - lg.tiles.count) * 54, table: table) else {
                throw Erreur("Orientation \(b.libelle): the compressed drawing exceeds the available space (\(bits / 8) bytes for \(b.L)). Simplify the image.")
            }
            let blob = encode(nib + pad, table: table)
            guard blob.count == 10 + b.L else { throw Erreur("\(b.nom): unexpected length") }
            let rt = tableLignes(lg.cells)
            let fin = b.adr + blob.count
            img.replaceSubrange(b.adr..<fin, with: blob)
            img.replaceSubrange(fin..<fin + rt.count, with: rt)
            zones.append(b.adr..<fin + rt.count)
            // read-back: the written block gives back exactly the intended drawing
            let (px2, d2, _) = try rendu(img, b)
            guard px2 == px, d2.fin == fin else { throw Erreur("\(b.nom): read-back differs") }
            rapports.append(Rapport(nom: b.nom, tuiles: lg.tiles.count, tuilesMax: b.tuilesMax, octets: blob.count, inchange: false))
        }
        var n = 0
        for i in 0..<img.count where img[i] != base[i] {
            guard zones.contains(where: { $0.contains(i) }) else { throw Erreur(String(format: "byte modified outside the logo at 0x%X", i)) }
            n += 1
        }
        return Resultat(image: img, rapports: rapports, modifies: n)
    }

    // MARK: Detecting the logo in any image (other chip version)

    /// Looks for the 4 blocks of the ORIGINAL (Corsair) logo in `img`, with no address known in advance:
    ///  1. compressed blocks whose content looks like a logo: "80 11 n" rows of 18 px, all of the same width
    ///     (672 or 348 px), 19 or 37 rows, followed by their line-start table;
    ///  2. orientation: each block must be exactly the first landscape block rotated and offset (pixel-by-pixel check).
    ///     Only 0° vs 180° for the landscape blocks remains assumed (address order, as in 0501V_RC21).
    /// The logo must be the original one (blocks written by the Realtek tool: tiles at the first multiple of 27 bytes).
    static func detecterProfil(_ img: [UInt8], version: String) throws -> Profil {
        struct Candidat { let adr: Int; let L: Int; let lignes: Int; let w: Int; let t0: Int; let tuiles: Int; let px: Pixels }
        var cands: [Candidat] = []
        var a = 0
        while a + 10 < img.count {
            var masque = 0
            for k in 0..<8 { masque |= 1 << Int(img[a + k] >> 4); masque |= 1 << Int(img[a + k] & 15) }
            guard masque == 0xFFFF else { a += 1; continue }
            let L = Int(img[a + 8]) << 8 | Int(img[a + 9])
            guard L >= 200, L < 0x8000, a + 10 + L <= img.count, let d = try? decode(img, a) else { a += 1; continue }
            let by = (0..<d.nibbles.count / 2).map { d.nibbles[2 * $0] << 4 | d.nibbles[2 * $0 + 1] }
            var p = 0, lignes: [Int] = []
            while p + 3 <= by.count, by[p] == 0x80, by[p + 1] == 0x11 { lignes.append(Int(by[p + 2])); p += 3 }
            guard lignes.count == 19 || lignes.count == 37, p + 3 <= by.count, by[p..<p + 3].allSatisfy({ $0 == 0 }) else { a += 1; continue }
            p += 3 + 3 * lignes.reduce(0, +)
            let t0 = (p + 26) / 27 * 27
            guard let lg = try? parse(d.nibbles, debutTuiles: t0) else { a += 1; continue }
            let larg = Set(lg.cells.map { $0.reduce(0) { $0 + ($1[0] == 0x4C ? 12 : Int($1[1])) } })
            guard larg.count == 1, let w = larg.first, (w == 672 && lignes.count == 19) || (w == 348 && lignes.count == 37),
                  d.fin + 2 * lignes.count <= img.count, Array(img[d.fin..<d.fin + 2 * lignes.count]) == tableLignes(lg.cells) else { a += 1; continue }
            cands.append(Candidat(adr: a, L: d.L, lignes: lignes.count, w: w, t0: t0, tuiles: lg.tiles.count, px: pixels(lg)))
            a = d.fin
        }
        let pays = cands.filter { $0.w == 672 }, port = cands.filter { $0.w == 348 }
        guard pays.count == 2, port.count == 2 else {
            throw Erreur("original logo not found in this version (\(pays.count) landscape block(s), \(port.count) portrait instead of 2 and 2)")
        }
        func boite(_ m: Pixels) -> (x: Int, y: Int)? {
            var x0 = Int.max, y0 = Int.max
            for (y, r) in m.enumerated() { if let x = r.firstIndex(of: 1) { x0 = min(x0, x); y0 = min(y0, y) } }
            return x0 == Int.max ? nil : (x0, y0)
        }
        let ref = pays[0].px                                  // assumed landscape 0°: the first by address
        func ajuster(_ c: Candidat, _ deg: Int) -> Bloc? {
            let t = tourner(ref, deg)
            guard let bt = boite(t), let bc = boite(c.px) else { return nil }
            let dx = bc.x - bt.x, dy = bc.y - bt.y
            guard placer(t, c.w, c.lignes * 18, dx, dy) == c.px else { return nil }
            let nom = deg == 0 ? "paysage" : deg == 180 ? "paysage_180" : deg == 90 ? "portrait_90_horaire" : "portrait_90_inverse"
            return Bloc(adr: c.adr, nom: nom, deg: deg, dx: dx, dy: dy, w: c.w, h: c.lignes * 18, debutTuiles: c.t0, L: c.L, tuilesMax: c.tuiles, lignes: c.lignes)
        }
        guard let b0 = ajuster(pays[0], 0), let b180 = ajuster(pays[1], 180) else { throw Erreur("original logo not found (this screen's logo has probably already been changed)") }
        let p90 = port.compactMap { ajuster($0, 90) }, p270 = port.compactMap { ajuster($0, 270) }
        guard p90.count == 1, p270.count == 1, p90[0].adr != p270[0].adr else { throw Erreur("original logo not found (the portrait logos do not match the landscape one)") }
        return Profil(version: version, blocs: [b0, b180, p90[0], p270[0]], orientationSupposee: true)
    }

    /// Bytes of the logo areas (blocks + tables), concatenated: to recognize and restore the original logo.
    static func octetsZones(_ img: [UInt8], _ p: Profil) -> [UInt8] { p.zones.flatMap { Array(img[$0]) } }

    // MARK: Images
    /// Any image → 672×342 drawing in 0/1: scaled to `taille` px high (centered), then thresholded
    /// on luminance (0–255, like Pillow "L"); `inverser` swaps black and white.
    static func dessin(depuis cg: CGImage, hauteurMax: Int = hauteur, seuil: Int = 128, inverser: Bool = false) -> Pixels {
        let W = largeur, H = hauteur
        var gris = [UInt8](repeating: 0, count: W * H)
        let cs = CGColorSpaceCreateDeviceGray()
        gris.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W,
                                      space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.setFillColor(gray: inverser ? 1 : 0, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
            let hMax = CGFloat(min(hauteurMax, H))
            let s = min(hMax / CGFloat(cg.height), CGFloat(W) / CGFloat(cg.width))
            let w = CGFloat(cg.width) * s, h = CGFloat(cg.height) * s
            ctx.interpolationQuality = s == 1 ? .none : .high
            ctx.draw(cg, in: CGRect(x: (CGFloat(W) - w) / 2, y: (CGFloat(H) - h) / 2, width: w, height: h))
        }
        return (0..<H).map { y in (0..<W).map { x in
            let v = gris[y * W + x] >= UInt8(clamping: seuil) ? UInt8(1) : 0
            return inverser ? 1 - v : v
        } }
    }

    static func chargerImage(_ url: URL) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(s, 0, nil)
    }

    /// Pixels → image (white on black) for display: 0/1, or 0–255 for an old block, centered in the usual 672×342.
    static func image(_ px: Pixels) -> CGImage? {
        let h = px.count, l = px[0].count, w = h == hauteur ? max(l, largeur) : l, dx = (w - l) / 2
        var data = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<l where px[y][x] != 0 { data[y * w + dx + x] = px[y][x] == 1 ? 255 : px[y][x] } }
        guard let prov = CGDataProvider(data: Data(data) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: prov, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
    }
}

// Geometry of the window zones (ZonesEdge.swift): the spans the windows on the Edge occupy, the free ones, the sectors
// the pointer chooses in while moving a window, the lines a resize locks onto, where a window that cannot take a part's
// size goes, and the size limits learned from a window. Pure: no window, no screen, nothing but CoreGraphics types; tested
// in src/EdgeBar/Tests/ZonesEdge (run.sh).
import CoreGraphics

/// Geometry of the overlay, in CG coordinates (origin at the top left of the main display, y downward), the coordinates
/// of mouse events and of Accessibility. "Along the Edge": x in landscape, y when the Edge is upright. No dependency on
/// the rest of the app.
enum ZonesGeometrie {
    /// The fractions of the Edge offered besides filling a free span: a third, a half, two thirds.
    static let fractions: [CGFloat] = [1.0 / 3, 1.0 / 2, 2.0 / 3]
    /// Shortest free span offered (points along the Edge); a shorter gap goes with the windows around it.
    static let libreMinimum: CGFloat = 160
    /// Windows closer than this are taken as touching, and an edge this close to a line is put on it (points).
    static let contact: CGFloat = 24
    /// Within this fraction of the Edge, a span is named as the fraction it is close to (1/3, 1/2…); and a fraction this
    /// close to a free span's length is not offered besides filling it (two parts that look the same).
    static let toleranceNom: CGFloat = 0.02
    /// Smallest window counted (points, each side): the window server also lists tiny or empty helper windows.
    static let fenetreMinimum: CGFloat = 40
    /// Narrowest part a resize gives (points along the Edge).
    static let largeurMinimum: CGFloat = 240
    /// Shortest sector kept (points along the Edge): a shorter one goes to a neighbor.
    static let secteurMinimum: CGFloat = 100

    /// A span along the Edge, from `a` to `b`.
    struct Etendue: Equatable {
        var a: CGFloat
        var b: CGFloat
        var longueur: CGFloat { b - a }
    }

    /// A sector of the overlay: with the pointer from `a` to `b` along the Edge, the window will take `cible`.
    struct Secteur: Equatable {
        let a: CGFloat
        let b: CGFloat
        let cible: Etendue
    }

    /// The edge a resize pulls, along the Edge: its start, its end, or neither (only across the Edge).
    enum Bord { case debut, fin, aucun }

    // Along the Edge

    static func enLargeur(_ e: CGRect) -> Bool { e.width >= e.height }

    /// Span of `r` along the Edge (visible frame `e`).
    static func etendue(_ r: CGRect, _ e: CGRect) -> Etendue {
        enLargeur(e) ? Etendue(a: r.minX, b: r.maxX) : Etendue(a: r.minY, b: r.maxY)
    }

    /// Position of `p` along the Edge.
    static func le(_ p: CGPoint, _ e: CGRect) -> CGFloat { enLargeur(e) ? p.x : p.y }

    /// The frame from `s.a` to `s.b` along the Edge, over its whole height (width when upright).
    static func cadre(_ s: Etendue, _ e: CGRect) -> CGRect {
        enLargeur(e) ? CGRect(x: s.a, y: e.minY, width: s.longueur, height: e.height)
                     : CGRect(x: e.minX, y: s.a, width: e.width, height: s.longueur)
    }

    /// Name of a span: the fraction of the Edge it is (1/3, 1/2, 2/3, 1/1), or ↔ for another length.
    static func nom(_ s: Etendue, _ e: CGRect) -> String {
        let f = s.longueur / etendue(e, e).longueur
        let noms: [(CGFloat, String)] = [(1.0 / 3, "1/3"), (1.0 / 2, "1/2"), (2.0 / 3, "2/3"), (1, "1/1")]
        return noms.first { abs(f - $0.0) < toleranceNom }?.1 ?? "↔"
    }

    /// A window counts as on the Edge when at least half of it is.
    static func surEdge(_ r: CGRect, _ e: CGRect) -> Bool {
        guard r.width >= fenetreMinimum, r.height >= fenetreMinimum else { return false }
        let i = r.intersection(e)
        return !i.isNull && i.width * i.height >= 0.5 * r.width * r.height
    }

    // Moving

    /// Spans of the other windows on the Edge (`autres`), merged where they overlap or touch.
    static func occupes(_ autres: [CGRect], _ e: CGRect) -> [Etendue] {
        let spans = autres.filter { surEdge($0, e) }.map { etendue($0.intersection(e), e) }
            .filter { $0.longueur >= 80 }.sorted { $0.a < $1.a }
        var fusion: [Etendue] = []
        for s in spans {
            if let d = fusion.last, s.a <= d.b + contact { fusion[fusion.count - 1].b = max(d.b, s.b) } else { fusion.append(s) }
        }
        return fusion
    }

    /// The free spans: between the occupied ones and the ends of the Edge, at least `libreMinimum` long.
    static func libres(_ occupes: [Etendue], _ e: CGRect) -> [Etendue] {
        let bord = etendue(e, e)
        var x = bord.a, r: [Etendue] = []
        for o in occupes {
            if o.a - x >= libreMinimum { r.append(Etendue(a: x, b: o.a)) }
            x = max(x, o.b)
        }
        if bord.b - x >= libreMinimum { r.append(Etendue(a: x, b: bord.b)) }
        return r
    }

    /// The sectors of a free span `s`: against its start the fractions of the Edge shorter than it (the smallest at the
    /// very start), in the middle the whole span, against its end the same (the smallest at the very end). Equal
    /// sectors: the pointer is always inside the part it chooses.
    static func secteursLibres(_ s: Etendue, _ e: CGRect) -> [Secteur] {
        let l = etendue(e, e).longueur
        let tailles = fractions.map { ($0 * l).rounded() }.filter { $0 < s.longueur - max(contact, toleranceNom * l) }
        let cibles = tailles.map { Etendue(a: s.a, b: s.a + $0) } + [s] + tailles.reversed().map { Etendue(a: s.b - $0, b: s.b) }
        let n = CGFloat(cibles.count)
        return cibles.enumerated().map { k, c in
            Secteur(a: s.a + s.longueur * CGFloat(k) / n, b: s.a + s.longueur * CGFloat(k + 1) / n, cible: c)
        }
    }

    /// The sectors along the whole Edge: in each free span, its own; elsewhere (over the other windows), those of the
    /// empty Edge, cut to that part.
    static func secteurs(_ e: CGRect, autres: [CGRect]) -> [Secteur] {
        let bord = etendue(e, e)
        let vide = secteursLibres(bord, e)
        var r: [Secteur] = [], x = bord.a
        func videEntre(_ a: CGFloat, _ b: CGFloat) {
            for s in vide where min(b, s.b) > max(a, s.a) { r.append(Secteur(a: max(a, s.a), b: min(b, s.b), cible: s.cible)) }
        }
        for l in libres(occupes(autres, e), e) {
            if l.a > x { videEntre(x, l.a) }
            r += secteursLibres(l, e)
            x = l.b
        }
        if bord.b > x { videEntre(x, bord.b) }
        return fusionner(r)
    }

    /// Sectors side by side giving the same part become one; a sector shorter than `secteurMinimum` goes to the neighbor
    /// whose part covers it best (the longer neighbor if both do as well).
    static func fusionner(_ secteurs: [Secteur]) -> [Secteur] {
        func joindre(_ s: [Secteur]) -> [Secteur] {
            s.reduce(into: [Secteur]()) { r, x in
                if let d = r.last, d.cible == x.cible { r[r.count - 1] = Secteur(a: d.a, b: x.b, cible: d.cible) } else { r.append(x) }
            }
        }
        var r = joindre(secteurs)
        while r.count > 1, let k = r.indices.filter({ r[$0].b - r[$0].a < secteurMinimum })
                .min(by: { r[$0].b - r[$0].a < r[$1].b - r[$1].a }) {
            func couvre(_ j: Int) -> CGFloat { max(0, min(r[j].cible.b, r[k].b) - max(r[j].cible.a, r[k].a)) }
            let j = [k - 1, k + 1].filter { r.indices.contains($0) }
                .max { (couvre($0), r[$0].b - r[$0].a) < (couvre($1), r[$1].b - r[$1].a) }!
            r[j] = Secteur(a: min(r[j].a, r[k].a), b: max(r[j].b, r[k].b), cible: r[j].cible)
            r.remove(at: k)
            r = joindre(r)
        }
        return r
    }

    /// Index of the sector at `p` (a point beyond the Edge counts for the nearest one).
    static func secteur(_ p: CGPoint, _ secteurs: [Secteur], _ e: CGRect) -> Int {
        let x = le(p, e)
        return secteurs.firstIndex { x < $0.b } ?? secteurs.count - 1
    }

    // Resizing

    /// The lines a pulled edge snaps to: the ends of the Edge, its thirds and half, the edges of the other windows on it.
    static func lignes(_ e: CGRect, autres: [CGRect]) -> [CGFloat] {
        let bord = etendue(e, e)
        var l = [bord.a, bord.b] + fractions.map { (bord.a + $0 * bord.longueur).rounded() }
        for r in autres where surEdge(r, e) {
            let s = etendue(r.intersection(e), e)
            l += [s.a, s.b]
        }
        return l.sorted().reduce(into: [CGFloat]()) { r, x in if let d = r.last, x - d < 2 { return }; r.append(x) }
    }

    /// The span a resize gives: the edge pulled (now at `mobile` along the Edge) locked onto the nearest line at least
    /// `largeurMinimum` from the other edge, which is itself put on a line closer than `contact`; only the top or bottom
    /// edge pulled (`aucun`): the same span, its edges put on lines closer than `contact`. Always over the whole height.
    /// Nil only when no line is far enough from the other edge (a window already against an end, pulled toward it).
    /// Returns the line used.
    static func redimension(depart d: Etendue, bord: Bord, mobile m: CGFloat, lignes: [CGFloat], _ e: CGRect)
        -> (Etendue, ligne: CGFloat?)? {
        let limites = etendue(e, e)
        func proche(_ x: CGFloat) -> CGFloat {
            let p = lignes.min { abs($0 - x) < abs($1 - x) }
            return min(max(p.map { abs($0 - x) < contact ? $0 : x } ?? x, limites.a), limites.b)
        }
        switch bord {
        case .fin, .debut:
            let f = proche(bord == .fin ? d.a : d.b)
            // The side of the other edge the part grows on: the pulled edge's own side, wherever the pointer went (past
            // the other edge, the narrowest part on that side).
            let cote: CGFloat = bord == .fin ? 1 : -1
            guard let x = lignes.filter({ ($0 - f) * cote >= largeurMinimum }).min(by: { abs($0 - m) < abs($1 - m) }) else { return nil }
            return (Etendue(a: min(f, x), b: max(f, x)), x)
        case .aucun:
            return (Etendue(a: proche(d.a), b: proche(d.b)), nil)
        }
    }

    // Placing

    /// Origin of a window of size `taille` placed in zone `z`: the zone's own origin when the window has the zone's size;
    /// otherwise centered on the zone, then moved back inside `ecran` where it overflows (top left kept when the window is
    /// larger than `ecran`).
    static func origine(taille: CGSize, zone z: CGRect, ecran e: CGRect) -> CGPoint {
        let x = max(e.minX, min(z.midX - taille.width / 2, e.maxX - taille.width))
        let y = max(e.minY, min(z.midY - taille.height / 2, e.maxY - taille.height))
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    /// Cocoa (origin at the bottom left of the main display, y upward) to CG, or back: the same formula both ways.
    static func inverser(_ r: CGRect, hauteurPrincipal h: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }

    /// Same frame, within a point (applications round their frames).
    static func memeCadre(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
    }

    /// From `avant` to `apres`, a resize and not a move: the size changed while, on each axis, one edge or the middle
    /// stayed in place (the middle: a resize with Option, both edges moving). (A window dragged out of a macOS tile gets
    /// its earlier size back while it moves: every edge then changes, and its middle.)
    static func estRedimensionnement(_ avant: CGRect, _ apres: CGRect) -> Bool {
        func egal(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 1 }
        let tailleChangee = !egal(avant.width, apres.width) || !egal(avant.height, apres.height)
        return tailleChangee && (egal(avant.minX, apres.minX) || egal(avant.maxX, apres.maxX) || egal(avant.midX, apres.midX))
            && (egal(avant.minY, apres.minY) || egal(avant.maxY, apres.maxY) || egal(avant.midY, apres.midY))
    }

    /// A press that can start a resize: within `marge` of the window's border, inside or outside (not deep inside it).
    static func presDuBord(_ p: CGPoint, _ r: CGRect, marge: CGFloat) -> Bool {
        r.insetBy(dx: -marge, dy: -marge).contains(p) && !r.insetBy(dx: marge, dy: marge).contains(p)
    }

    /// The edge a resize pulls, along the Edge: the one the press was next to (within `pres`); otherwise the one that
    /// moved from `d` to `c`, the other staying; otherwise none (only across the Edge, or both: a resize with Option).
    static func bordTire(depart d: Etendue, actuel c: Etendue, appui x: CGFloat, pres: CGFloat) -> Bord {
        if abs(x - d.b) <= pres { return .fin }
        if abs(x - d.a) <= pres { return .debut }
        if abs(c.a - d.a) < 1 && abs(c.b - d.b) >= 1 { return .fin }
        if abs(c.b - d.b) < 1 && abs(c.a - d.a) >= 1 { return .debut }
        return .aucun
    }
}

/// Size limits of a resizable window, learned from what it did with the sizes it was given: a window that stays wider
/// than asked has a minimum width, one that stays narrower a maximum. Differences below `marge` are not limits
/// (applications that size in steps, like Terminal in characters and lines, land a little off).
struct LimitesFenetre: Equatable {
    var minimum = CGSize.zero
    var maximum = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    static let marge: CGFloat = 32

    /// What a window did with size `d`: took `o`. A size taken as asked (within `marge`) also forgets any limit it proves
    /// wrong (one learned from a frame read before an application had applied the size asked).
    mutating func apprendre(demande d: CGSize, obtenu o: CGSize) {
        func axe(_ d: CGFloat, _ o: CGFloat, _ min: inout CGFloat, _ max: inout CGFloat) {
            if o > d + Self.marge { min = o } else if o < d - Self.marge { max = o } else {
                if d < min { min = 0 }
                if d > max { max = .greatestFiniteMagnitude }
            }
        }
        axe(d.width, o.width, &minimum.width, &maximum.width)
        axe(d.height, o.height, &minimum.height, &maximum.height)
    }

    /// The size the window will take when given `z`.
    func taille(pour z: CGSize) -> CGSize {
        CGSize(width: min(max(z.width, minimum.width), maximum.width), height: min(max(z.height, minimum.height), maximum.height))
    }
}

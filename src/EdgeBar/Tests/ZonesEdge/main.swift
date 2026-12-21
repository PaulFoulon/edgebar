// Tests of the window zones geometry (src/EdgeBar/ZonesGeometrie.swift): occupied and free spans, the sectors a moved
// window is dropped in, the lines a resize locks onto, placement of a window that cannot take a part's size, coordinates,
// move or resize, learned size limits. No screen, no window, nothing posted.
// Run: src/EdgeBar/Tests/ZonesEdge/run.sh
import CoreGraphics
import Foundation

typealias G = ZonesGeometrie

var total = 0, echecs = 0
func verif(_ nom: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    total += 1
    if !ok { echecs += 1 }
    print(ok ? "OK     " : "FAILED ", nom, ok ? "" : detail())
}

// The Edge as seen on 12 Dec 2026: 2560 × 719 points, its menu bar 30 points, to the right of a 1728 × 1117 display.
let e = CGRect(x: 1728, y: 1147, width: 2560, height: 689)   // its visible frame, CG coordinates
let A = e.minX, L = e.width
let tiers = (L / 3).rounded(), moitie = L / 2, deuxTiers = (2 * L / 3).rounded()
func noms(_ s: [G.Secteur]) -> String { s.map { G.nom($0.cible, e) }.joined(separator: " ") }
func partie(_ x: CGFloat, _ s: [G.Secteur]) -> G.Etendue { s[G.secteur(CGPoint(x: x, y: e.midY), s, e)].cible }
/// Every sector inside its part (the pointer is always inside what it chooses), the sectors end to end over the Edge.
func bienFormes(_ s: [G.Secteur]) -> Bool {
    s.allSatisfy { $0.cible.a <= $0.a + 0.01 && $0.b <= $0.cible.b + 0.01 }
        && zip(s, s.dropFirst()).allSatisfy { abs($0.b - $1.a) < 0.01 } && abs(s.first!.a - A) < 0.01 && abs(s.last!.b - (A + L)) < 0.01
}

// MARK: Parts and coordinates

let dernierTiers = G.cadre(G.Etendue(a: A + L - tiers, b: A + L), e)
verif("a part covers the whole height", dernierTiers == CGRect(x: A + L - tiers, y: e.minY, width: tiers, height: e.height))
let debout = CGRect(x: 0, y: 30, width: 720, height: 2530)
verif("upright Edge: along it is downward, a part covers the whole width",
      G.cadre(G.etendue(CGRect(x: 0, y: 30, width: 720, height: 1265), debout), debout) == CGRect(x: 0, y: 30, width: 720, height: 1265))
let ss = G.secteurs(e, autres: [])
verif("a point past the end counts for the last sector", G.secteur(CGPoint(x: A + L + 50, y: e.midY), ss, e) == ss.count - 1)
let cocoa = CGRect(x: 1728, y: -719, width: 2560, height: 689)
verif("Cocoa ↔ CG, both ways", G.inverser(cocoa, hauteurPrincipal: 1117) == e && G.inverser(e, hauteurPrincipal: 1117) == cocoa)
verif("names: 1/3, 1/2, 2/3, 1/1, ↔", [tiers, moitie, deuxTiers, L, 1000].map { G.nom(G.Etendue(a: A, b: A + $0), e) } == ["1/3", "1/2", "2/3", "1/1", "↔"])
verif("a window half off the Edge does not count", !G.surEdge(CGRect(x: A - 600, y: e.minY, width: 1000, height: 600), e)
      && G.surEdge(CGRect(x: A - 400, y: e.minY, width: 1000, height: 600), e))

// MARK: Moving: empty Edge

let vide = G.secteurs(e, autres: [])
verif("empty Edge: 1/3 1/2 2/3 1/1 2/3 1/2 1/3", noms(vide) == "1/3 1/2 2/3 1/1 2/3 1/2 1/3", noms(vide))
verif("empty Edge: thirds against the ends, the whole Edge in the middle",
      vide.first!.cible == G.Etendue(a: A, b: A + tiers) && vide.last!.cible == G.Etendue(a: A + L - tiers, b: A + L)
      && partie(A + L / 2, vide) == G.Etendue(a: A, b: A + L))
verif("empty Edge: sectors well formed", bienFormes(vide))

// MARK: Moving: windows already on the Edge

let gauche = CGRect(x: A, y: e.minY, width: tiers, height: e.height)
let s1 = G.secteurs(e, autres: [gauche])
verif("window on the left third: middle of the free space gives the other 2/3, touching it",
      partie(A + tiers + (L - tiers) / 2, s1) == G.Etendue(a: A + tiers, b: A + L), noms(s1))
verif("window on the left third: against it, the middle third, touching it",
      partie(A + tiers + 20, s1) == G.Etendue(a: A + tiers, b: A + 2 * tiers))
verif("window on the left third: over it, the empty Edge's sectors (its own third)", partie(A + 50, s1) == G.Etendue(a: A, b: A + tiers))
verif("window on the left third: sectors well formed", bienFormes(s1))

let droite = CGRect(x: A + L - 640, y: e.minY + 100, width: 640, height: 400)
let s2 = G.secteurs(e, autres: [gauche, droite])
verif("two windows: the middle of the gap fills it, touching both (↔)",
      partie(A + tiers + (L - tiers - 640) / 2, s2) == G.Etendue(a: A + tiers, b: A + L - 640), noms(s2))
verif("two windows: sectors well formed", bienFormes(s2))

let presque = [CGRect(x: A, y: e.minY, width: 1270, height: 689), CGRect(x: A + 1280, y: e.minY, width: 1200, height: 689)]
verif("windows 10 pt apart: one occupied span", G.occupes(presque, e).count == 1)
verif("80 pt left at the end: not a free space", G.libres(G.occupes(presque, e), e).isEmpty)
verif("Edge full: the empty Edge's sectors", noms(G.secteurs(e, autres: presque)) == noms(vide))

// MARK: Moving: merged sectors

let finit = CGRect(x: A, y: e.minY, width: 750, height: 689)   // ends 19 pt past a boundary of the empty Edge's sectors
let s3 = G.secteurs(e, autres: [finit])
verif("no sector shorter than \(Int(G.secteurMinimum)) pt", s3.allSatisfy { $0.b - $0.a >= G.secteurMinimum },
      "shortest: \(Int(s3.map { $0.b - $0.a }.min()!)) pt")
verif("no two neighbors give the same part", zip(s3, s3.dropFirst()).allSatisfy { $0.cible != $1.cible })
verif("merged sectors still cover the Edge end to end", zip(s3, s3.dropFirst()).allSatisfy { abs($0.b - $1.a) < 0.01 }
      && abs(s3.first!.a - A) < 0.01 && abs(s3.last!.b - (A + L)) < 0.01)
let f = G.fusionner([G.Secteur(a: 0, b: 300, cible: G.Etendue(a: 0, b: 600)), G.Secteur(a: 300, b: 330, cible: G.Etendue(a: 300, b: 900)),
                     G.Secteur(a: 330, b: 700, cible: G.Etendue(a: 300, b: 900))])
verif("a sliver beside a sector giving the same part: one sector", f.count == 2 && f[1].a == 300 && f[1].cible == G.Etendue(a: 300, b: 900))
let g = G.fusionner([G.Secteur(a: 0, b: 400, cible: G.Etendue(a: 0, b: 853)), G.Secteur(a: 400, b: 440, cible: G.Etendue(a: 0, b: 1280)),
                     G.Secteur(a: 440, b: 900, cible: G.Etendue(a: 440, b: 900))])
verif("a sliver goes to the neighbor whose part covers it", g.count == 2 && g[0].b == 440)

// MARK: Resizing

let lignes = G.lignes(e, autres: [droite])
verif("lines: the ends, the thirds, the half, the other window's edges",
      [A, A + tiers, A + moitie, A + deuxTiers, A + L - 640, A + L].allSatisfy(lignes.contains), lignes.map { "\(Int($0 - A))" }.joined(separator: " "))
let d = G.Etendue(a: A, b: A + tiers)   // a window on the left third, its right edge pulled
func redim(_ d: G.Etendue, _ b: G.Bord, _ m: CGFloat) -> G.Etendue? { G.redimension(depart: d, bord: b, mobile: m, lignes: lignes, e)?.0 }
verif("pulled 30 pt from the half: locks on 1/2", redim(d, .fin, A + 1250) == G.Etendue(a: A, b: A + moitie))
verif("pulled between the third and the half, nearer the half: locks on 1/2", redim(d, .fin, A + 1100) == G.Etendue(a: A, b: A + moitie))
verif("pulled nearer 2/3: locks on 2/3", redim(d, .fin, A + 1500) == G.Etendue(a: A, b: A + deuxTiers))
verif("pulled near the other window: touches it", redim(d, .fin, A + L - 640 - 60) == G.Etendue(a: A, b: A + L - 640))
verif("pulled almost shut: the narrowest part at least", (redim(d, .fin, A + 100)?.longueur ?? 0) >= G.largeurMinimum)
verif("left edge pulled near the start, right edge 10 pt from the half: both on their lines",
      redim(G.Etendue(a: A + 12, b: A + 1270), .debut, A + 20) == G.Etendue(a: A, b: A + moitie))
verif("top or bottom edge pulled: same span, edges on the lines", redim(G.Etendue(a: A + 12, b: A + 1270), .aucun, 0) == G.Etendue(a: A, b: A + moitie))
verif("window against the end, pulled toward it: no line far enough", redim(G.Etendue(a: A + L - 200, b: A + L), .fin, A + L + 50) == nil)

// MARK: Placing, moving or resizing, size limits

let z = dernierTiers
verif("window of the part's size: the part's origin", G.origine(taille: z.size, zone: z, ecran: e) == z.origin)
let large = G.origine(taille: CGSize(width: 1000, height: 600), zone: z, ecran: e)
verif("wider than the last third: kept on the Edge, centered across", large.x + 1000 == e.maxX && large.y == (z.midY - 300).rounded())
verif("larger than the Edge: its top left corner", G.origine(taille: CGSize(width: 3000, height: 900), zone: z, ecran: e) == e.origin)
let a = CGRect(x: 100, y: 100, width: 800, height: 600)
verif("moved, not resized", !G.estRedimensionnement(a, a.offsetBy(dx: 40, dy: 25)) && !G.estRedimensionnement(a, a.offsetBy(dx: 0, dy: 30)))
verif("dragged out of a macOS tile (size restored while moving): moved", !G.estRedimensionnement(a, CGRect(x: 300, y: 150, width: 1200, height: 800)))
verif("resized from a corner, the left edge, the top edge", G.estRedimensionnement(a, CGRect(x: 100, y: 100, width: 850, height: 640))
      && G.estRedimensionnement(a, CGRect(x: 60, y: 100, width: 840, height: 600)) && G.estRedimensionnement(a, CGRect(x: 100, y: 70, width: 800, height: 630)))
var lim = LimitesFenetre()
lim.apprendre(demande: CGSize(width: 640, height: 689), obtenu: CGSize(width: 800, height: 689))
verif("minimum width learned", lim.taille(pour: CGSize(width: 640, height: 689)).width == 800 && lim.taille(pour: CGSize(width: 1280, height: 689)).width == 1280)
// The white frame over the whole Edge (12 Dec 2026): a window moved from the whole Edge to a third, its frame read before
// the application applied the size: "minimum 2560" learned. Proven wrong as soon as the window takes a third.
var faux = LimitesFenetre()
faux.apprendre(demande: CGSize(width: 853, height: 689), obtenu: CGSize(width: 2560, height: 689))
verif("a frame read too early teaches a wrong minimum (what the overlay then showed)", faux.taille(pour: CGSize(width: 853, height: 689)).width == 2560)
faux.apprendre(demande: CGSize(width: 853, height: 689), obtenu: CGSize(width: 853, height: 689))
verif("the window taking a third forgets it", faux.taille(pour: CGSize(width: 853, height: 689)).width == 853 && faux == LimitesFenetre())
var plafond = LimitesFenetre()
plafond.apprendre(demande: CGSize(width: 1280, height: 689), obtenu: CGSize(width: 900, height: 689))
plafond.apprendre(demande: CGSize(width: 1707, height: 689), obtenu: CGSize(width: 1707, height: 689))
verif("a maximum proven wrong is forgotten too", plafond.taille(pour: CGSize(width: 2560, height: 689)).width == 2560)
var pas = LimitesFenetre()
pas.apprendre(demande: CGSize(width: 853, height: 687), obtenu: CGSize(width: 846, height: 680))
verif("sizes in steps (Terminal): not a limit", pas == LimitesFenetre())

// MARK: Independent review (12 Dec 2026)

// The pointer past the window's other edge (a hard pull, a flick, a finger): the part stays on the pulled edge's side.
verif("right edge pulled past the left edge: the narrowest part on the right, not a jump to the left",
      redim(G.Etendue(a: A + 1000, b: A + 1500), .fin, A + 990) == G.Etendue(a: A + 1000, b: A + moitie))
verif("left edge pulled past the right edge: the narrowest part on the left",
      redim(G.Etendue(a: A + 1000, b: A + 1500), .debut, A + 1510) == G.Etendue(a: A + tiers, b: A + 1500))
verif("right third, right edge pulled left of it: stays the right third",
      redim(G.Etendue(a: A + L - tiers, b: A + L), .fin, A + 1700) == G.Etendue(a: A + L - tiers, b: A + L))
verif("left third, right edge pulled past the Edge's start: the left third, not nothing",
      redim(G.Etendue(a: A, b: A + tiers), .fin, A - 5) == G.Etendue(a: A, b: A + tiers))
// Resize with Option: both edges move, the middle stays
verif("resize with Option (from the side, from a corner): a resize",
      G.estRedimensionnement(a, CGRect(x: 80, y: 100, width: 840, height: 600)) && G.estRedimensionnement(a, CGRect(x: 80, y: 90, width: 840, height: 620)))
// Which edge is pulled
let span = G.Etendue(a: A + 100, b: A + 900)
verif("edge pulled: the one next to the press", G.bordTire(depart: span, actuel: span, appui: A + 902, pres: 10) == .fin
      && G.bordTire(depart: span, actuel: span, appui: A + 95, pres: 10) == .debut)
verif("edge pulled: else the one that moved; none when only the height changed",
      G.bordTire(depart: span, actuel: G.Etendue(a: A + 100, b: A + 950), appui: A + 500, pres: 10) == .fin
      && G.bordTire(depart: span, actuel: span, appui: A + 500, pres: 10) == .aucun)
let w = CGRect(x: 100, y: 100, width: 800, height: 600)
verif("a press can start a resize next to the border, inside or outside, not in the middle",
      G.presDuBord(CGPoint(x: 901, y: 400), w, marge: 10) && G.presDuBord(CGPoint(x: 895, y: 400), w, marge: 10)
      && !G.presDuBord(CGPoint(x: 500, y: 400), w, marge: 10) && !G.presDuBord(CGPoint(x: 930, y: 400), w, marge: 10))
// Tiny or empty windows (helpers the window server lists) are not windows on the Edge
verif("an empty or tiny window is not on the Edge, nor a line",
      !G.surEdge(CGRect(x: A + 900, y: e.minY, width: 700, height: 0), e) && !G.surEdge(CGRect(x: A + 900, y: e.minY, width: 1, height: 1), e)
      && !G.lignes(e, autres: [CGRect(x: A + 1111, y: e.minY, width: 1, height: 1)]).contains(A + 1111))
// A free space just longer than a third: one part filling it, not three named 1/3 (853, 900, 853 from the end)
let s4 = G.secteurs(e, autres: [CGRect(x: A + 900, y: e.minY, width: L - 900, height: e.height)])
verif("free space of 900 pt: one part filling it", s4.filter { $0.cible.b <= A + 900 }.count == 1, noms(s4))
// Upright Edge
let haut = CGRect(x: 0, y: 30, width: 720, height: 2530)
let sh = G.secteurs(haut, autres: [])
func bienFormesDebout(_ s: [G.Secteur]) -> Bool {
    zip(s, s.dropFirst()).allSatisfy { abs($0.b - $1.a) < 0.01 } && abs(s.first!.a - 30) < 0.01 && abs(s.last!.b - 2560) < 0.01
}
verif("upright Edge: the same seven sectors, top to bottom", sh.map { G.nom($0.cible, haut) } == ["1/3", "1/2", "2/3", "1/1", "2/3", "1/2", "1/3"]
      && bienFormesDebout(sh))
let sh2 = G.secteurs(haut, autres: [CGRect(x: 0, y: 30, width: 720, height: 843)])
verif("upright Edge, a window on the top third: the middle of the space below fills it",
      sh2[G.secteur(CGPoint(x: 360, y: 30 + 843 + 800), sh2, haut)].cible == G.Etendue(a: 873, b: 2560))
let lh = G.lignes(haut, autres: [])
verif("upright Edge: the bottom edge pulled near the half locks on it",
      G.redimension(depart: G.Etendue(a: 30, b: 873), bord: .fin, mobile: 1250, lignes: lh, haut)?.0 == G.Etendue(a: 30, b: 1295))

// Random layouts (fixed seed): the sectors always cover the Edge end to end, no sector shorter than the minimum (unless
// it is the only one), no two neighbors giving the same part, every part inside the Edge and at least the narrowest.
var graine: UInt64 = 0x5EED_2026
func alea(_ n: CGFloat) -> CGFloat { graine = graine &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(graine >> 33) / CGFloat(1 << 31) * n }
var mauvais = 0
for essai in 0..<4000 {
    let ecran = essai % 2 == 0 ? e : haut
    let long = G.etendue(ecran, ecran)
    let fenetres = (0..<Int(alea(5))).map { _ -> CGRect in
        let a = long.a - 200 + alea(long.longueur + 200), l = 20 + alea(long.longueur)
        return G.enLargeur(ecran) ? CGRect(x: a, y: ecran.minY + alea(300), width: l, height: 50 + alea(700))
                                  : CGRect(x: ecran.minX + alea(300), y: a, width: 50 + alea(700), height: l)
    }
    let ss = G.secteurs(ecran, autres: fenetres)
    let ok = !ss.isEmpty && abs(ss.first!.a - long.a) < 0.01 && abs(ss.last!.b - long.b) < 0.01
        && zip(ss, ss.dropFirst()).allSatisfy { abs($0.b - $1.a) < 0.01 && $0.cible != $1.cible }
        && (ss.count == 1 || ss.allSatisfy { $0.b - $0.a >= G.secteurMinimum - 0.01 })
        && ss.allSatisfy { $0.cible.a >= long.a - 0.01 && $0.cible.b <= long.b + 0.01 && $0.cible.longueur >= 100 }
    if !ok { mauvais += 1 }
}
verif("4000 random layouts (landscape and upright): sectors well formed", mauvais == 0, "\(mauvais) bad layouts")

print(echecs == 0 ? "\(total) checks, all passed" : "\(echecs) FAILED out of \(total)")
exit(echecs == 0 ? 0 : 1)

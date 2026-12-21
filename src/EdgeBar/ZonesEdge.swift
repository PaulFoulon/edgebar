// "Window zones" option, on the Edge only.
//
// Moving a window onto the Edge: the Edge shows where it will go, over its whole height, fitted to the windows already
// there. Along the Edge the pointer chooses, sector by sector:
//   - in a free span (between windows, or between a window and an end of the Edge): in its middle the whole span, the
//     window then touching its neighbors; toward a side, a third, a half or two thirds of the Edge against that side
//     (the smallest at the very side). On an empty Edge: 1/3, 1/2, 2/3, 1/1, 2/3, 1/2, 1/3;
//   - over a window already there: the same sectors as on an empty Edge (the window goes over the others).
//   Equal sectors within each span: the pointer is always inside the part it chooses. Sectors giving the same part are
//   one; a sector too short to aim at goes to its neighbor.
// Resizing a window that is on the Edge: the edge being pulled locks onto the nearest line (1/3, 1/2, 2/3 of the Edge,
// the edges of the other windows, the ends of the Edge), and the window gets the whole height; pulling only its top or
// bottom edge gives it the whole height. Each time the part changes (moving or resizing), a Force Touch trackpad gives a
// light tick, as alignment guides do.
// Letting go gives the window what the overlay shows. Works with every window, this app's own included, and every
// pointer: mouse, trackpad, tablet, and touch on the Edge (Touch.swift posts mouse events).
//
// How:
//  1. a listen-only event tap (it never changes, delays or swallows an event) watches the left button: down, dragged, up;
//  2. at button down, only the window server's list: the windows under the pointer, front to back, with their bounds,
//     each a little enlarged (`margeBord`: macOS resizes a window from a few points outside its edges, and two windows
//     can touch). No Accessibility at a click: it is answered by the application, and Chrome, VS Code or Electron
//     applications turn on their accessibility support when asked, which slows them down for good;
//  3. while the button is held, the bounds of those windows are read again from the window server at each event: the
//     first one that changes is the window. Moved, or resized (one edge staying in place on each axis; the edge pulled
//     is the one the press was next to), or nothing changed with the pointer far away (text selection, scroll bar…).
//     (Accessibility would also be 60 to 120 ms late during a drag, more for a busy application.) The overlay appears at
//     once; meanwhile, and once, another application's window is found through Accessibility, on a queue of its own (a
//     slow application never holds the main thread, which replays the touches); one of this app's windows is taken from
//     AppKit. The other windows on the Edge are read once, from the window server;
//  4. the overlay covers the Edge: the part the window will take, named (1/3, 1/2, 2/3, 1/1, or ↔ for a span of
//     another length), and along the bottom the sectors, the current one lit; or, for a resize, the lines, the current
//     one lit. Drawn with Core Animation: it fades in and out, and the part grows, shrinks and slides with the pointer;
//  5. at button up, the window gets that part: its top left corner first, then its size. Checked again 0.15 s later
//     (an application still finishing its own live resize can put its frame back over it), then twice more (macOS may
//     tile the window itself, dragged to a screen edge or to the menu bar): put back each time it changed.
// A window that cannot take the part's size (fixed size, minimum or maximum size) is centered on the part and kept on the
// Edge. The overlay shows where it will really go: its own size when it cannot be resized; otherwise the limits learned
// from its earlier drops (for the session).
// Nothing to restore when the app stops: the option changes no system setting.
// The geometry (sectors, lines, placement) is in ZonesGeometrie.swift, tested in src/EdgeBar/Tests/ZonesEdge.
import AppKit
import ApplicationServices

// MARK: - Option

final class ZonesEdge {
    static let shared = ZonesEdge()
    private(set) var actif = false

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// Accessibility calls: one at a time, off the main thread.
    private let file = DispatchQueue(label: "zones-fenetres", qos: .userInteractive)
    /// Longest wait for an application's answer through Accessibility (seconds); the macOS default is 6 s.
    private static let delaiAX: Float = 0.5
    /// Pointer distance from the press after which a window that has not changed is not being moved nor resized.
    private static let distanceAbandon: CGFloat = 200
    /// How far outside its edges a window counts as under the pointer at a press (macOS resizes from 2 to 3 points
    /// outside an edge, more at a rounded corner).
    private static let margeBord: CGFloat = 6
    private let apercu = ApercuZones()
    /// Size limits learned from earlier drops, per window of another application (main thread).
    private var limites: [AXUIElement: LimitesFenetre] = [:]

    /// Diagnostics (launch with "--diag-zones"): each step, in the shared log.
    private static let diag = CommandLine.arguments.contains("--diag-zones")
    private static func trace(_ s: @autoclosure () -> String) { if diag { Journal.ecrire("zones: " + s()) } }

    /// The window: another application's (through Accessibility), or one of this app's own (AppKit).
    private enum Cible { case autre(AXUIElement), propre(NSWindow) }
    /// What the overlay needs to know about the window.
    private struct InfoFenetre { let redimensionnable: Bool; let taille: CGSize }

    // State of the current press of the left button (main thread only)
    private enum Phase { case attente, deplacement, redimension, autre }
    private var appui = 0                       // press number: answers from the queue for an older press are dropped
    private var pointDepart = CGPoint.zero
    private var dernierPoint = CGPoint.zero
    private var phase = Phase.attente
    private var candidats: [(id: CGWindowID, pid: pid_t, cadre: CGRect)] = []   // the windows the press may act on
    private var numero: CGWindowID?             // the window, once it moves or is resized, for the window server
    private var pidCible: pid_t?                // its application, when it is another one's
    private var cadreDepart = CGRect.null       // its frame at the press
    private var fenetre: Cible?                 // the window itself, once found
    // Once the window moves or is resized
    private var edge: EcranEdge?
    private var info: InfoFenetre?
    private var secteurs: [ZonesGeometrie.Secteur] = []   // moving
    private var lignes: [CGFloat] = []                    // resizing
    private var bord = ZonesGeometrie.Bord.aucun          // resizing: the edge pulled
    private var decalage: CGFloat = 0                     // resizing: that edge minus the pointer, along the Edge
    private var actuel: Int?                              // sector under the pointer (moving)
    private var cible: ZonesGeometrie.Etendue?            // what the window will take, nil: nothing (off the Edge)
    private var margeAppui: CGFloat = 6                   // margeBord, or more for a touch (see debutAppui)
    private var derniereLecture: CFAbsoluteTime = 0       // the last read of the candidates' bounds (verifier)
    private var rechercheLancee = false                   // moving another application's window: Accessibility asked

    // MARK: On / off

    func activer(_ on: Bool) {
        guard on != actif else { return }
        actif = on
        if on {
            // the mouse cannot be watched (permission just granted, not yet effective…): tried again at the next call
            if !installerTap() { actif = false; return }
        } else {
            retirerTap(); terminerAppui()
        }
        Journal.ecrire("window zones " + (on ? "enabled" : "disabled"))
    }

    @discardableResult
    private func installerTap() -> Bool {
        guard tap == nil else { return true }
        let types: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        let masque = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        // Listen only, after the other taps (DockPont): sees the events as the applications receive them.
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                        eventsOfInterest: masque, callback: { _, type, ev, ctx in
            if let ctx { Unmanaged<ZonesEdge>.fromOpaque(ctx).takeUnretainedValue().evenement(type, ev) }
            return Unmanaged.passUnretained(ev)
        }, userInfo: ctx) else { Journal.ecrire("window zones: cannot watch the mouse (Accessibility permission?)"); return false }
        tap = t
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }

    private func retirerTap() {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false) }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil; source = nil
    }

    // MARK: Mouse (main thread)

    private func evenement(_ type: CGEventType, _ ev: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
        case .leftMouseDown:
            debutAppui(ev.location, touche: ev.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()))
        case .leftMouseDragged:
            dernierPoint = ev.location
            switch phase {
            case .attente: verifier()
            case .deplacement: actualiserDeplacement()
            case .redimension: actualiserRedimension()
            case .autre: break
            }
        case .leftMouseUp:
            dernierPoint = ev.location
            finAppui()
        default:
            break
        }
    }

    /// `touche`: a press posted by this app, a touch on the Edge (Touch.swift). It posts the press and the first drag
    /// together, so the window may already have changed by one step when its list is read: a larger margin.
    private func debutAppui(_ p: CGPoint, touche: Bool) {
        terminerAppui()
        appui &+= 1
        pointDepart = p
        dernierPoint = p
        margeAppui = touche ? 16 : Self.margeBord
        // The windows the press may act on, from the window server's list, at the press itself (before the window
        // moves): front to back, each a little enlarged, three at most. Which one it is shows when it changes.
        let overlay = apercu.fenetre.map { CGWindowID($0.windowNumber) }
        candidats = Array(Self.fenetresServeur().filter {
            $0.id != overlay && $0.cadre.insetBy(dx: -margeAppui, dy: -margeAppui).contains(p)
        }.prefix(3))
        if !candidats.isEmpty {
            Self.trace("down at \(DockPont.txt(p)): " + candidats.map { "no. \($0.id) \(DockPont.txt($0.cadre))" }.joined(separator: ", "))
        }
    }

    /// Is one of the windows under the press being moved or resized? Their bounds read again from the window server (at
    /// most every 8 ms: a text selection or a slider drags for a long time); the first one that changed is the window.
    private func verifier() {
        guard !candidats.isEmpty else { return }
        let t = CFAbsoluteTimeGetCurrent()
        guard t - derniereLecture >= 0.008 else { return }
        derniereLecture = t
        let distance = hypot(dernierPoint.x - pointDepart.x, dernierPoint.y - pointDepart.y)
        guard let (v, cadre) = candidats.lazy.compactMap({ v in Self.cadreServeur(v.id).map { (v, $0) } })
                .first(where: { !ZonesGeometrie.memeCadre($0.1, $0.0.cadre) }) else {
            if distance > Self.distanceAbandon {
                Self.trace(String(format: "no window changed, pointer %.0f pt away: nothing to do", distance))
                phase = .autre
            }
            return
        }
        numero = v.id
        cadreDepart = v.cadre
        if v.pid == getpid() {
            // One of this app's windows (the EdgeBar window…): titled windows only, not a sheet.
            guard let w = NSApp.window(withWindowNumber: Int(v.id)), w.styleMask.contains(.titled), !w.isSheet else {
                phase = .autre
                return
            }
            fenetre = .propre(w)
            lireInfos(.propre(w), phase: .attente)   // known at once: the overlay's first drawing already shows it
        } else {
            pidCible = v.pid
        }
        if ZonesGeometrie.estRedimensionnement(v.cadre, cadre) {
            // A resize: only for a window on the Edge, and only from a press next to its border (otherwise the window
            // changed by itself under the press: an animation, an application resizing its window…).
            guard ZonesGeometrie.presDuBord(pointDepart, v.cadre, marge: margeAppui + 4) else {
                Self.trace("no. \(v.id) resized, but not from its border: nothing to do")
                phase = .autre
                return
            }
            guard let e = EcranEdge.lire(), ZonesGeometrie.surEdge(v.cadre, e.visible) else {
                Self.trace("resize of a window off the Edge: nothing to do")
                phase = .autre
                return
            }
            let d = ZonesGeometrie.etendue(v.cadre, e.visible), x = ZonesGeometrie.le(pointDepart, e.visible)
            bord = ZonesGeometrie.bordTire(depart: d, actuel: ZonesGeometrie.etendue(cadre, e.visible), appui: x, pres: margeAppui + 4)
            decalage = (bord == .debut ? d.a : d.b) - x
            Self.trace("resize of no. \(v.id) \(DockPont.txt(v.cadre)) → \(DockPont.txt(cadre)), edge \(bord)")
            phase = .redimension
            edge = e
            debutRedimension()
            if phase == .redimension { trouver(v.id, maintenant: cadre) }
        } else {
            // A move: another application's window is looked for through Accessibility only once the pointer reaches
            // the Edge (actualiserDeplacement): a window moved elsewhere asks nothing of its application.
            Self.trace(String(format: "move of no. \(v.id) \(DockPont.txt(v.cadre)) → \(DockPont.txt(cadre)), pointer %.0f pt away", distance))
            phase = .deplacement
            debutDeplacement()
        }
    }

    /// The window itself: this app's is already known; another application's is found through Accessibility, once (twice
    /// at most, when the button is let go before it answers), while the overlay is already shown. Not a standard window
    /// (a panel, a dialog, full screen…): nothing to do after all.
    private func trouver(_ id: CGWindowID, maintenant: CGRect) {
        let attendue = phase
        if let cible = fenetre { lireInfos(cible, phase: attendue); return }
        guard let pid = pidCible else { phase = .autre; apercu.masquer(); return }
        let n = appui, depart = cadreDepart
        file.async {
            let w = Self.fenetreAX(pid: pid, numero: id, depart: depart, maintenant: maintenant)
            DispatchQueue.main.async {
                guard n == self.appui, self.phase == attendue else { return }
                guard let w else { self.phase = .autre; self.apercu.masquer(); return }
                self.fenetre = .autre(w)
                self.lireInfos(.autre(w), phase: attendue)
            }
        }
    }

    /// The other windows on the Edge, from the window server's list (not the window under the pointer, nor the overlay).
    private func autres(_ e: EcranEdge) -> [CGRect] {
        let overlay = apercu.fenetre.map { CGWindowID($0.windowNumber) }
        return Self.fenetresServeur().filter { $0.id != numero && $0.id != overlay && ZonesGeometrie.surEdge($0.cadre, e.visible) }
            .map(\.cadre)
    }

    /// What the window can do, for the overlay: this app's at once, another application's through Accessibility.
    private func lireInfos(_ cible: Cible, phase attendue: Phase) {
        switch cible {
        case .propre(let w):
            info = InfoFenetre(redimensionnable: w.styleMask.contains(.resizable), taille: w.frame.size)
        case .autre(let w):
            let n = appui
            file.async {
                let i = Self.infos(w)
                DispatchQueue.main.async {
                    guard n == self.appui, self.phase == attendue else { return }
                    self.info = i
                    Self.trace("window " + (i.map { $0.redimensionnable ? "resizable" : "of fixed size \(Int($0.taille.width))×\(Int($0.taille.height))" } ?? "unreadable"))
                    if attendue == .deplacement { self.actualiserDeplacement(forcer: true) } else { self.actualiserRedimension(forcer: true) }
                }
            }
        }
    }

    // MARK: Moving

    /// A window is being moved: the sectors, fitted to the windows already on the Edge; the overlay follows the pointer.
    private func debutDeplacement() {
        guard let e = EcranEdge.lire() else { Self.trace("the Edge is not found as a display"); phase = .autre; return }
        edge = e
        let a = autres(e)
        // A full-screen application on the Edge (its window covers the whole display): its Space hides the desktop the
        // window would be dropped on. Nothing to do.
        guard !a.contains(where: { ZonesGeometrie.memeCadre($0, e.bornes) }) else {
            Self.trace("a full-screen application is on the Edge: nothing to do")
            phase = .autre
            return
        }
        secteurs = ZonesGeometrie.secteurs(e.visible, autres: a)
        Self.trace("Edge \(DockPont.txt(e.visible)), \(a.count) other window(s) on it, \(secteurs.count) sectors: "
                   + secteurs.map { "\(ZonesGeometrie.nom($0.cible, e.visible))" }.joined(separator: " "))
        actualiserDeplacement(forcer: true)
    }

    /// The overlay while moving: shown with the pointer on the Edge, with the part of the sector under it.
    private func actualiserDeplacement(forcer: Bool = false) {
        guard let e = edge, !secteurs.isEmpty else { return }
        let k = e.bornes.contains(dernierPoint) ? ZonesGeometrie.secteur(dernierPoint, secteurs, e.visible) : nil
        if k != nil, fenetre == nil, !rechercheLancee, let id = numero {
            rechercheLancee = true   // the pointer is on the Edge: now the window is looked for (once)
            trouver(id, maintenant: Self.cadreServeur(id) ?? cadreDepart)
        }
        guard forcer || k != actuel else { return }
        if !forcer, k != nil, k.map({ secteurs[$0].cible }) != cible { Self.declic() }
        actuel = k
        cible = k.map { secteurs[$0].cible }
        guard let k, let c = cible else { apercu.masquer(); return }
        let zone = ZonesGeometrie.cadre(c, e.visible)
        Self.trace("pointer \(DockPont.txt(dernierPoint)): sector \(k + 1), \(ZonesGeometrie.nom(c, e.visible)) \(DockPont.txt(zone))")
        let (place, pourquoi) = empreinte(zone, ecran: e.visible)
        apercu.afficher(sur: e, scene: Scene(
            zone: zone, nom: ZonesGeometrie.nom(c, e.visible), empreinte: place, legende: pourquoi,
            secteurs: secteurs.map { ZonesGeometrie.cadre(ZonesGeometrie.Etendue(a: $0.a, b: $0.b), e.visible) },
            noms: secteurs.map { ZonesGeometrie.nom($0.cible, e.visible) }, actif: k))
    }

    // MARK: Resizing

    /// A window on the Edge is being resized: the lines its pulled edge snaps to; the overlay follows the pointer.
    private func debutRedimension() {
        guard let e = edge else { return }
        lignes = ZonesGeometrie.lignes(e.visible, autres: autres(e))
        Self.trace("lines: " + lignes.map { "\(Int($0))" }.joined(separator: " "))
        actualiserRedimension(forcer: true)
    }

    /// The overlay while resizing: the lines, the current one lit, and the span the window will take over the whole
    /// height.
    private func actualiserRedimension(forcer: Bool = false) {
        guard let e = edge, !lignes.isEmpty else { return }
        let d = ZonesGeometrie.etendue(cadreDepart, e.visible)
        if bord == .aucun, let id = numero, let maintenant = Self.cadreServeur(id) {
            // no edge along the Edge known yet (a corner grabbed a little away from it, its height changing first):
            // the one that moves, as soon as it does
            let x = ZonesGeometrie.le(pointDepart, e.visible)
            bord = ZonesGeometrie.bordTire(depart: d, actuel: ZonesGeometrie.etendue(maintenant, e.visible), appui: x, pres: 0)
            if bord != .aucun { decalage = (bord == .debut ? d.a : d.b) - x; Self.trace("edge pulled: \(bord)") }
        }
        let mobile = ZonesGeometrie.le(dernierPoint, e.visible) + decalage
        let r = ZonesGeometrie.redimension(depart: d, bord: bord, mobile: mobile, lignes: lignes, e.visible)
        guard forcer || r?.0 != cible else { return }
        if !forcer, r != nil { Self.declic() }
        cible = r?.0
        let bornes = ZonesGeometrie.etendue(e.visible, e.visible)
        let interieures = lignes.filter { $0 > bornes.a + 1 && $0 < bornes.b - 1 }   // the ends of the Edge are its sides
        let traits = interieures.map { ZonesGeometrie.cadre(ZonesGeometrie.Etendue(a: $0 - 1, b: $0 + 1), e.visible) }
        guard let (c, ligne) = r else {
            // no line far enough (a window against an end, pulled toward it): the lines only, nothing applied
            Self.trace("resize: no line far enough")
            let fenetre = numero.flatMap { Self.cadreServeur($0) } ?? cadreDepart
            apercu.afficher(sur: e, scene: Scene(zone: fenetre, nom: "", empreinte: fenetre, lignes: traits,
                                                 redimension: true, zoneVisible: false))
            return
        }
        let zone = ZonesGeometrie.cadre(c, e.visible)
        Self.trace("resize to \(ZonesGeometrie.nom(c, e.visible)) \(DockPont.txt(zone))")
        let (place, pourquoi) = empreinte(zone, ecran: e.visible)
        apercu.afficher(sur: e, scene: Scene(
            zone: zone, nom: ZonesGeometrie.nom(c, e.visible), empreinte: place, legende: pourquoi, lignes: traits,
            ligneActive: ligne.flatMap { l in interieures.firstIndex { abs($0 - l) < 0.5 } }, redimension: true))
    }

    /// A light tick on a Force Touch trackpad (nothing with another pointer), as alignment guides give.
    private static func declic() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    // MARK: Letting go

    /// Where the window will go in zone `z`: the whole zone, or (window that cannot take its size) its size centered on
    /// the zone and kept on the Edge, as `placer` does; with why, shown under the part's name.
    private func empreinte(_ z: CGRect, ecran: CGRect) -> (cadre: CGRect, pourquoi: String) {
        guard let info else { return (z, "") }
        var taille = info.taille, pourquoi = "Fixed size"
        if info.redimensionnable {
            switch fenetre {
            case .propre(let w)?: taille = Self.tailleAppKit(w, pour: z.size)
            case .autre(let w)?: taille = (limites[w] ?? LimitesFenetre()).taille(pour: z.size)
            case nil: taille = z.size
            }
            pourquoi = taille.width > z.width + 1 || taille.height > z.height + 1 ? "Can't be smaller" : "Can't be larger"
        }
        let r = CGRect(origin: ZonesGeometrie.origine(taille: taille, zone: z, ecran: ecran), size: taille)
        guard !ZonesGeometrie.memeCadre(r, z) else { return (z, "") }
        Self.trace("the window will not take the whole part: \(pourquoi), \(Int(taille.width))×\(Int(taille.height))")
        return (r, pourquoi)
    }

    private func finAppui() {
        defer { terminerAppui() }
        guard phase == .deplacement || phase == .redimension, let e = edge else { return }
        if phase == .deplacement { actualiserDeplacement() } else { actualiserRedimension() }
        Self.trace("up at \(DockPont.txt(dernierPoint)): " + (cible.map { ZonesGeometrie.nom($0, e.visible) } ?? "off the Edge"))
        guard let c = cible else { return }   // dropped off the Edge: nothing to do
        // The Edge unplugged, turned or moved (DockPont) during the gesture: its old coordinates would put the window
        // anywhere. Nothing placed.
        guard let maintenant = EcranEdge.lire(), maintenant.bornes == e.bornes, maintenant.visible == e.visible else {
            Self.trace("the Edge changed during the gesture: nothing placed")
            return
        }
        let z = ZonesGeometrie.cadre(c, e.visible), ecran = e.visible, n = appui
        switch fenetre {
        case nil:
            // Accessibility has not answered yet (let go very quickly): the window is found, then placed, after it.
            guard let pid = pidCible, let id = numero else { return }
            let depart = cadreDepart, maintenant = Self.cadreServeur(id) ?? cadreDepart
            file.async {
                guard let w = Self.fenetreAX(pid: pid, numero: id, depart: depart, maintenant: maintenant) else { return }
                self.placerAutre(w, dans: z, ecran: ecran, appui: n)
            }
        case .propre(let w)?:
            let premier = Self.placer(w, dans: z, ecran: ecran)
            Self.trace("placed: zone \(DockPont.txt(z)), window \(DockPont.txt(premier))")
            // Checked again as another application's window is (see placerAutre), on the main thread.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                guard n == self.appui else { return }
                let voulu = w.styleMask.contains(.resizable) ? z : premier
                let final = ZonesGeometrie.memeCadre(Self.cadreCG(w), voulu) ? Self.cadreCG(w) : Self.placer(w, dans: z, ecran: ecran)
                for delai in [0.25, 0.75] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delai) {
                        guard n == self.appui, !ZonesGeometrie.memeCadre(Self.cadreCG(w), final) else { return }
                        _ = Self.placer(w, dans: z, ecran: ecran)
                    }
                }
            }
        case .autre(let w)?:
            file.async { self.placerAutre(w, dans: z, ecran: ecran, appui: n) }
        }
    }

    /// Another application's window in zone `z` (queue `file`), then checked again:
    ///   - after 0.15 s, placed again if it has not the zone's size: an application still finishing its own live resize
    ///     when the button is let go can put its own frame back over the one asked;
    ///   - after 0.4 and 0.9 s, put back if it changed since (macOS tiling the window itself, dragged to a screen edge or
    ///     to the menu bar);
    ///   - at 0.9 s, if the window has kept its frame since, what it did with the zone's size is learned (its own size
    ///     limits, for the overlay). Never from a frame read right after asking: some applications (Chrome, VS Code,
    ///     Electron) apply a size a little later, and the frame read then is still the old one.
    private func placerAutre(_ w: AXUIElement, dans z: CGRect, ecran: CGRect, appui n: Int) {
        // A slow application can hold the queue: pressed again since, the user has taken the window back.
        guard DispatchQueue.main.sync(execute: { n == self.appui }) else { Self.trace("pressed again since: not placed"); return }
        guard let premier = Self.placer(w, dans: z, ecran: ecran) else { Self.trace("window not placed"); return }
        Self.trace("placed: zone \(DockPont.txt(z)), window \(DockPont.txt(premier.cadre))")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard n == self.appui else { return }   // pressed again since: the user has taken over
            self.file.async {
                guard let maintenant = Self.cadre(w) else { return }
                let voulu = premier.redimensionnable ? z : premier.cadre
                var final = maintenant
                if !ZonesGeometrie.memeCadre(maintenant, voulu), let r = Self.placer(w, dans: z, ecran: ecran) {
                    final = r.cadre
                    Self.trace("placed again: window \(DockPont.txt(final))")
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    guard n == self.appui else { return }
                    self.file.async {
                        if let m = Self.cadre(w), !ZonesGeometrie.memeCadre(m, final) { final = Self.placer(w, dans: z, ecran: ecran)?.cadre ?? final }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            guard n == self.appui else { return }
                            self.file.async {
                                guard let m = Self.cadre(w) else { return }
                                if !ZonesGeometrie.memeCadre(m, final) { _ = Self.placer(w, dans: z, ecran: ecran); return }
                                guard premier.redimensionnable else { return }
                                DispatchQueue.main.async { self.apprendre(w, demande: z.size, obtenu: m.size) }
                            }
                        }
                    }
                }
            }
        }
    }

    private func apprendre(_ w: AXUIElement, demande: CGSize, obtenu: CGSize) {
        if limites.count > 100 { limites.removeAll() }
        limites[w, default: LimitesFenetre()].apprendre(demande: demande, obtenu: obtenu)
    }

    private func terminerAppui() {
        phase = .attente
        candidats = []
        rechercheLancee = false
        derniereLecture = 0
        numero = nil
        pidCible = nil
        cadreDepart = .null
        fenetre = nil
        edge = nil
        info = nil
        secteurs = []
        lignes = []
        bord = .aucun
        actuel = nil
        cible = nil
        apercu.masquer()
    }

    // MARK: This app's windows (main thread)

    private static func cadreCG(_ w: NSWindow) -> CGRect {
        ZonesGeometrie.inverser(w.frame, hauteurPrincipal: CGDisplayBounds(CGMainDisplayID()).height)
    }

    /// The size an AppKit window takes when given `z`: within its minimum and maximum sizes.
    private static func tailleAppKit(_ w: NSWindow, pour z: CGSize) -> CGSize {
        CGSize(width: min(max(z.width, w.minSize.width), w.maxSize.width),
               height: min(max(z.height, w.minSize.height), w.maxSize.height))
    }

    /// One of this app's windows in zone `z`: its size if it can be resized (within its limits), otherwise centered on
    /// the zone and kept on the Edge. Returns the frame obtained (CG coordinates).
    private static func placer(_ w: NSWindow, dans z: CGRect, ecran: CGRect) -> CGRect {
        let taille = w.styleMask.contains(.resizable) ? tailleAppKit(w, pour: z.size) : w.frame.size
        let cadre = CGRect(origin: ZonesGeometrie.origine(taille: taille, zone: z, ecran: ecran), size: taille)
        w.setFrame(ZonesGeometrie.inverser(cadre, hauteurPrincipal: CGDisplayBounds(CGMainDisplayID()).height), display: true)
        return cadreCG(w)
    }

    // MARK: Window server (any thread)

    /// The window server's windows, front to back: visible windows below the Dock and the menus (normal windows, and
    /// floating or utility panels), not tiny ones, with their application and bounds. Asks nothing of the applications.
    private static func fenetresServeur() -> [(id: CGWindowID, pid: pid_t, cadre: CGRect)] {
        guard let liste = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let dock = Int(CGWindowLevelForKey(.dockWindow))
        return liste.compactMap { i in
            guard let couche = i[kCGWindowLayer as String] as? Int, couche >= 0, couche < dock,
                  let id = i[kCGWindowNumber as String] as? CGWindowID, let pid = i[kCGWindowOwnerPID as String] as? pid_t,
                  let b = i[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b as CFDictionary),
                  r.width >= ZonesGeometrie.fenetreMinimum, r.height >= ZonesGeometrie.fenetreMinimum,
                  (i[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { return nil }   // not an invisible window
            return (id, pid, r)
        }
    }

    /// Bounds of window `id`, as the window server has them now (also while it is being dragged).
    private static func cadreServeur(_ id: CGWindowID) -> CGRect? {
        guard let i = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              let b = i[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: b as CFDictionary)
    }

    // MARK: Accessibility (queue `file`)

    /// `_AXUIElementGetWindow`: the window server's number of an Accessibility window. Private, looked up by name; absent,
    /// the windows are told apart by their frames.
    private typealias NumeroAX = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let numeroAX = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")
        .map { unsafeBitCast($0, to: NumeroAX.self) }

    /// The Accessibility window of application `pid` that is the window server's window `numero`, if it is a standard
    /// window (not a sheet, a panel, a dialog, nor a full-screen window). Without its number: the window of the same size
    /// nearest to where it was at the press or is now (Accessibility gives the frame late while the window moves).
    private static func fenetreAX(pid: pid_t, numero: CGWindowID, depart: CGRect, maintenant: CGRect) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, delaiAX)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v) == .success,
              let fenetres = v as? [AXUIElement] else { trace("Accessibility: no windows for pid \(pid)"); return nil }
        fenetres.forEach { AXUIElementSetMessagingTimeout($0, delaiAX) }
        var w: AXUIElement?
        if let numeroAX {
            w = fenetres.first { var n: CGWindowID = 0; return numeroAX($0, &n) == .success && n == numero }
        }
        if w == nil {
            func ecart(_ c: CGRect) -> CGFloat {
                min(hypot(c.minX - depart.minX, c.minY - depart.minY), hypot(c.minX - maintenant.minX, c.minY - maintenant.minY))
            }
            w = fenetres.compactMap { f in cadre(f).map { (f, $0) } }
                .filter { abs($0.1.width - depart.width) < 2 && abs($0.1.height - depart.height) < 2 }
                .min { ecart($0.1) < ecart($1.1) }?.0
        }
        guard let w else { trace("Accessibility: window no. \(numero) not found (pid \(pid))"); return nil }
        var sousRole: CFTypeRef?, pleinEcran: CFTypeRef?
        AXUIElementCopyAttributeValue(w, kAXSubroleAttribute as CFString, &sousRole)
        AXUIElementCopyAttributeValue(w, "AXFullScreen" as CFString, &pleinEcran)
        guard ((sousRole as? String) ?? kAXStandardWindowSubrole as String) == kAXStandardWindowSubrole as String,
              (pleinEcran as? Bool) != true else {
            trace("window left aside (subrole \(sousRole as? String ?? "none"), full screen \(pleinEcran as? Bool ?? false))")
            return nil
        }
        trace("Accessibility: window no. \(numero) found" + (numeroAX == nil ? " by its frame" : ""))
        return w
    }

    private static func cadre(_ w: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, t: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &t) == .success,
              let p, let t, CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(t) == AXValueGetTypeID() else { return nil }
        var o = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &o), AXValueGetValue(t as! AXValue, .cgSize, &s) else { return nil }
        return CGRect(origin: o, size: s)
    }

    private static func redimensionnable(_ w: AXUIElement) -> Bool {
        var modifiable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(w, kAXSizeAttribute as CFString, &modifiable) == .success && modifiable.boolValue
    }

    private static func infos(_ w: AXUIElement) -> InfoFenetre? {
        guard let c = cadre(w) else { return nil }
        return InfoFenetre(redimensionnable: redimensionnable(w), taille: c.size)
    }

    /// Gives window `w` the frame of zone `z`. A window that cannot be resized, or whose minimum or maximum size keeps it
    /// from the zone's, is centered on the zone and kept on the Edge (`ecran`: its visible frame).
    /// Returns the frame obtained, and whether the window could be resized.
    private static func placer(_ w: AXUIElement, dans z: CGRect, ecran: CGRect) -> (cadre: CGRect, redimensionnable: Bool)? {
        var pid: pid_t = 0
        AXUIElementGetPid(w, &pid)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, delaiAX)
        // "Enhanced user interface" (turned on by VoiceOver and some tools): the application then animates each change
        // and drops the ones that follow. Turned off while placing, then put back.
        let eui = "AXEnhancedUserInterface" as CFString
        var v: CFTypeRef?
        let euiActive = AXUIElementCopyAttributeValue(app, eui, &v) == .success && (v as? Bool) == true
        if euiActive { AXUIElementSetAttributeValue(app, eui, kCFBooleanFalse) }
        defer { if euiActive { AXUIElementSetAttributeValue(app, eui, kCFBooleanTrue) } }

        let modifiable = redimensionnable(w)
        if modifiable {
            // The top left corner first, then the size: an application limits a window's size to the room below its top
            // on its display. (Resized first where it was dropped, a window came out shorter, and stayed so.)
            // Both twice: some applications move the window while resizing it, or limit it to the display it left.
            ecrire(w, position: z.origin)
            ecrire(w, taille: z.size)
            ecrire(w, position: z.origin)
            ecrire(w, taille: z.size)
        }
        // A size other than the zone's (fixed size, minimum or maximum size): centered on the zone, kept on the Edge.
        if let c = cadre(w), abs(c.width - z.width) >= 1 || abs(c.height - z.height) >= 1 {
            ecrire(w, position: ZonesGeometrie.origine(taille: c.size, zone: z, ecran: ecran))
        }
        return cadre(w).map { ($0, modifiable) }
    }

    private static func ecrire(_ w: AXUIElement, position: CGPoint) {
        var p = position
        if let v = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, v) }
    }

    private static func ecrire(_ w: AXUIElement, taille: CGSize) {
        var t = taille
        if let v = AXValueCreate(.cgSize, &t) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, v) }
    }
}

// MARK: - The Edge as a display

/// The Edge (EDID identity, see DockPont.edgeID): its NSScreen, its bounds and its visible frame (without its menu bar,
/// or the Dock when it is there), in CG coordinates.
private struct EcranEdge {
    let ecran: NSScreen
    let bornes: CGRect
    let visible: CGRect

    static func lire() -> EcranEdge? {
        guard let id = DockPont.edgeID(), let ecran = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == id
        }) else { return nil }
        let h = CGDisplayBounds(CGMainDisplayID()).height
        return EcranEdge(ecran: ecran, bornes: CGDisplayBounds(id),
                         visible: ZonesGeometrie.inverser(ecran.visibleFrame, hauteurPrincipal: h))
    }
}

// MARK: - Overlay

/// What the overlay shows: the part the window will take (its name, and where the window will really go); while moving,
/// the sectors along the Edge and the current one; while resizing, the lines and the current one.
private struct Scene {
    var zone: CGRect
    var nom: String
    var empreinte: CGRect
    /// Why the window will not take the whole part (empty when it will).
    var legende = ""
    var secteurs: [CGRect] = []
    var noms: [String] = []
    var actif: Int? = nil
    var lignes: [CGRect] = []
    var ligneActive: Int? = nil
    /// A resize: a lighter veil (the window being resized stays clearly visible) and quicker changes.
    var redimension = false
    /// False: no part (a free resize), only the lines.
    var zoneVisible = true

    /// The same scene in other coordinates.
    func converti(_ f: (CGRect) -> CGRect) -> Scene {
        Scene(zone: f(zone), nom: nom, empreinte: f(empreinte), legende: legende, secteurs: secteurs.map(f), noms: noms, actif: actif,
              lignes: lignes.map(f), ligneActive: ligneActive, redimension: redimension, zoneVisible: zoneVisible)
    }
}

/// The overlay over the Edge. Lets every click through, never becomes the active window, follows the user to every Space;
/// fades in and out.
private final class ApercuZones {
    private(set) var fenetre: NSWindow?
    private let vue = VueZones()
    private var generation = 0          // a fade-out finishing after the overlay was shown again does not hide it

    /// `scene` in CG coordinates.
    func afficher(sur e: EcranEdge, scene: Scene) {
        let cadre = e.ecran.visibleFrame
        let w = fenetre ?? creer()
        generation += 1
        let dejaVisible = w.isVisible && w.alphaValue > 0
        if w.frame != cadre { w.setFrame(cadre, display: false) }
        let h = CGDisplayBounds(CGMainDisplayID()).height
        vue.mettreAJour(scene.converti { ZonesGeometrie.inverser($0, hauteurPrincipal: h).offsetBy(dx: -cadre.minX, dy: -cadre.minY) },
                        enLargeur: ZonesGeometrie.enLargeur(e.visible), echelle: e.ecran.backingScaleFactor, anime: dejaVisible)
        if !w.isVisible { w.alphaValue = 0; w.orderFrontRegardless() }
        if w.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.12; w.animator().alphaValue = 1 }
        }
    }

    /// Hides the overlay. Also while it is still fading in (its alpha may not have moved yet): never left on screen.
    func masquer() {
        guard let w = fenetre, w.isVisible else { return }
        generation += 1
        let g = generation
        NSAnimationContext.runAnimationGroup({ ctx in ctx.duration = 0.12; w.animator().alphaValue = 0 }, completionHandler: {
            [weak self] in
            guard let self, g == self.generation else { return }
            w.orderOut(nil)
        })
    }

    private func creer() -> NSWindow {
        let w = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = .floating
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        w.contentView = vue
        fenetre = w
        return w
    }
}

/// The overlay's layers: a light veil over the Edge; the lines of a resize; the part the window will take, its name in
/// the middle; when the window cannot take all of it, the part only outlined, where the window will really go drawn as a
/// window (a pale frame with a title bar), and why under the name; along the bottom (along the right side when the Edge
/// is upright), the sectors and their names, the current one lit.
private final class VueZones: NSView {
    private let voile = CALayer()
    private let zone = CALayer()
    private let empreinte = CALayer()
    private let barre = CALayer()          // the footprint's title bar
    private let nom = CATextLayer()
    private let legende = CATextLayer()
    private var secteurs: [(trait: CALayer, nom: CATextLayer)] = []
    private var formes: [CGRect] = []
    private var nomsFormes: [String] = []
    private var lignes: [CALayer] = []
    private var formesLignes: [CGRect] = []
    private var accent: NSColor { .controlAccentColor }
    /// Easing of every change: quick start, soft landing.
    private static let courbe = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        voile.backgroundColor = NSColor.black.withAlphaComponent(0.25).cgColor
        zone.cornerRadius = 18
        empreinte.cornerRadius = 12
        empreinte.borderWidth = 2
        empreinte.masksToBounds = true
        barre.backgroundColor = NSColor.white.withAlphaComponent(0.35).cgColor
        empreinte.addSublayer(barre)
        legende.alignmentMode = .center
        legende.font = NSFont.systemFont(ofSize: 18, weight: .medium)
        legende.fontSize = 18
        legende.foregroundColor = NSColor.white.withAlphaComponent(0.9).cgColor
        legende.shadowOpacity = 0.35
        legende.shadowRadius = 4
        legende.shadowOffset = .zero
        nom.alignmentMode = .center
        nom.font = NSFont.systemFont(ofSize: 64, weight: .semibold)
        nom.fontSize = 64
        nom.foregroundColor = NSColor.white.cgColor
        nom.shadowOpacity = 0.35
        nom.shadowRadius = 6
        nom.shadowOffset = .zero
        for l in [voile, zone, empreinte, nom, legende] { layer?.addSublayer(l) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// `s` in the view's coordinates. `anime`: changes are eased (otherwise immediate, as when the overlay appears).
    func mettreAJour(_ s: Scene, enLargeur: Bool, echelle: CGFloat, anime: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        voile.frame = bounds
        voile.backgroundColor = NSColor.black.withAlphaComponent(s.redimension ? 0.1 : 0.25).cgColor
        if s.secteurs != formes || s.noms != nomsFormes { reconstruireSecteurs(s.secteurs, noms: s.noms, enLargeur: enLargeur, echelle: echelle) }
        if s.lignes != formesLignes { reconstruireLignes(s.lignes) }
        nom.contentsScale = echelle
        legende.contentsScale = echelle
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setDisableActions(!anime)
        CATransaction.setAnimationDuration(s.redimension ? 0.12 : 0.18)
        CATransaction.setAnimationTimingFunction(Self.courbe)
        let partielle = !ZonesGeometrie.memeCadre(s.empreinte, s.zone)   // the window will not take the whole part
        zone.frame = s.zone.insetBy(dx: 8, dy: 8)
        zone.backgroundColor = accent.withAlphaComponent(partielle ? 0.08 : 0.28).cgColor
        zone.borderColor = accent.withAlphaComponent(partielle ? 0.7 : 1).cgColor
        zone.borderWidth = partielle ? 2 : 3
        empreinte.frame = s.empreinte.insetBy(dx: 2, dy: 2)
        empreinte.backgroundColor = NSColor.white.withAlphaComponent(0.16).cgColor
        empreinte.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
        barre.frame = CGRect(x: 0, y: empreinte.bounds.height - 26, width: empreinte.bounds.width, height: 26)
        empreinte.opacity = partielle && s.zoneVisible ? 1 : 0
        legende.string = s.legende
        legende.opacity = partielle && s.zoneVisible ? 1 : 0
        legende.frame = CGRect(x: s.zone.minX, y: s.zone.midY - 72, width: s.zone.width, height: 26)
        zone.opacity = s.zoneVisible ? 1 : 0
        nom.opacity = s.zoneVisible ? 1 : 0
        nom.string = s.nom
        nom.frame = CGRect(x: s.zone.minX, y: s.zone.midY - 40, width: s.zone.width, height: 80)
        for (k, sec) in secteurs.enumerated() {
            sec.trait.backgroundColor = (k == s.actif ? accent : NSColor.white.withAlphaComponent(0.35)).cgColor
            sec.nom.foregroundColor = NSColor.white.withAlphaComponent(k == s.actif ? 1 : 0.6).cgColor
        }
        for (k, l) in lignes.enumerated() {
            l.backgroundColor = (k == s.ligneActive ? accent : NSColor.white.withAlphaComponent(0.4)).cgColor
        }
        CATransaction.commit()
    }

    /// The sectors: a line along the bottom of the Edge (along its right side when it is upright), each piece with the
    /// name of what it gives (not on pieces too short for it).
    private func reconstruireSecteurs(_ s: [CGRect], noms: [String], enLargeur: Bool, echelle: CGFloat) {
        secteurs.forEach { $0.trait.removeFromSuperlayer(); $0.nom.removeFromSuperlayer() }
        secteurs = zip(s, noms).map { r, texte in
            let trait = CALayer(), etiquette = CATextLayer()
            trait.cornerRadius = 3
            etiquette.string = (enLargeur ? r.width : r.height) >= 44 ? texte : ""
            etiquette.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
            etiquette.fontSize = 15
            etiquette.contentsScale = echelle
            etiquette.shadowOpacity = 0.4
            etiquette.shadowRadius = 3
            etiquette.shadowOffset = .zero
            if enLargeur {
                trait.frame = CGRect(x: r.minX + 5, y: 16, width: max(2, r.width - 10), height: 6)
                etiquette.alignmentMode = .center
                etiquette.frame = CGRect(x: r.minX, y: 28, width: r.width, height: 20)
            } else {
                trait.frame = CGRect(x: bounds.maxX - 22, y: r.minY + 5, width: 6, height: max(2, r.height - 10))
                etiquette.alignmentMode = .right
                etiquette.frame = CGRect(x: bounds.maxX - 80, y: r.midY - 10, width: 50, height: 20)
            }
            layer?.addSublayer(trait)
            layer?.addSublayer(etiquette)
            return (trait, etiquette)
        }
        formes = s
        nomsFormes = noms
    }

    /// The lines of a resize, across the whole Edge, under the part.
    private func reconstruireLignes(_ r: [CGRect]) {
        lignes.forEach { $0.removeFromSuperlayer() }
        lignes = r.map { f in
            let l = CALayer()
            l.frame = f
            l.cornerRadius = 1
            layer?.insertSublayer(l, below: zone)
            return l
        }
        formesLignes = r
    }
}

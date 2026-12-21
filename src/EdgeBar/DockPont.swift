// "Dock at the bottom of the Mac" option: the Edge is physically placed UNDER the main display, and the Dock must stay at
// the bottom of the main display.
//
// macOS only puts the Dock on a bottom edge that no other display touches. Verified on macOS 26.6:
// pointer blocked at the bottom of the MacBook, gap between displays set programmatically or through the arrangement
// files → rejected; Edge attached to the MacBook by a single corner → the Dock goes to the MacBook on its own. Hence:
//  1. the Edge's "real position" is the one chosen in Displays settings (below the main display), remembered by the app;
//  2. for the session, the app parks the Edge at a free outer position (attached by a corner if possible) that does not
//     touch the bottom of the main display, without moving any other display; the saved Displays setting is unchanged;
//  3. the mouse crosses as if the Edge were at its real position: resistance at the bottom of the display above, then
//     teleport to the top of the Edge, just below; moving back up, immediate return to the display it came from;
//  4. the Dock cannot move to the Edge: mouse movements are swallowed in a strip at the bottom of the Edge
//     (like DockHack), and touches stay above that strip (Touch.swift).
// Touch is not affected by the bridge: each touch targets the Edge directly, wherever it is parked.
import AppKit
import CoreGraphics

final class DockPont {
    static let shared = DockPont()
    /// Option enabled (read by the touch code so it avoids the bottom strip).
    private(set) static var actif = false
    /// Strip at the bottom of the Edge where the mouse must not summon the Dock (points).
    static let bandeBas: CGFloat = 8
    /// Resistance before crossing to the Edge, depending on the mouse's downward speed: a fast gesture shows the
    /// intent to go to the Edge (little resistance); a slow gesture is the one used to reveal the hidden Dock and
    /// hover over it (strong resistance, long enough for it to appear).
    /// Between `vitesseLente` and `vitesseRapide` (points per second), the required push (points of movement) and its
    /// minimum duration go linearly from the "slow" value to the "fast" value.
    private let vitesseLente: CGFloat = 1200, vitesseRapide: CGFloat = 6000   // measured gestures: slow 150–570, fast 3000–8000 pt/s
    private let seuilLent: CGFloat = 150, seuilRapide: CGFloat = 35
    private let dureeLente: TimeInterval = 0.6, dureeRapide: TimeInterval = 0
    private var debutPoussee = Date.distantPast
    /// Recent vertical mouse speed (points per second, positive downward), smoothed.
    private var vitesse: CGFloat = 0
    private var dernierEvenement = Date.distantPast

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var observateur: NSObjectProtocol?
    private var reconfigPrevue: DispatchWorkItem?
    private var quitter: NSObjectProtocol?

    // State computed on every arrangement change
    private var edge: CGDirectDisplayID?
    private var rangee = CGRect.null        // current position of the Edge (parked at the outer position)
    private var reelle = CGRect.null        // real position (below the display above)
    private struct Passage { let id: CGDirectDisplayID; let ecran: CGRect; let x: ClosedRange<CGFloat> }
    private var passages: [Passage] = []    // displays above the real Edge, and the part of their bottom edge that touches it
    /// Moving up from the top of the Edge leaves it: the bridge back to a display above the Edge's real position.
    var sortieParLeHaut: Bool { Self.actif && !passages.isEmpty }

    // Mouse state
    private var dernier = CGPoint.zero
    private var dernierSurEdge = false
    private var poussee: CGFloat = 0
    private var dernierePoussee = Date.distantPast
    private var origine: CGDirectDisplayID?
    private var rangements: [Date] = []
    static let diagJusqua = CommandLine.arguments.contains("--diag-souris") ? Date().addingTimeInterval(30) : .distantPast
    private var diagN = 0

    // MARK: On / off

    func activer(_ on: Bool) {
        if on == Self.actif { if on { reconfigurer("rappel") }; return }
        Self.actif = on
        if on {
            CGEventSource(stateID: .combinedSessionState)?.localEventsSuppressionInterval = 0
            observateur = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                 object: nil, queue: .main) { [weak self] _ in self?.prevoirReconfig() }
            installerTap()
            Gardien.assurer()
            if quitter == nil {
                // Quitting the app normally: everything is restored (the option stays selected for the next launch).
                quitter = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                                 object: nil, queue: .main) { _ in
                    TabletteOTD.shared.activer(false)
                    DockPont.shared.activer(false)
                    Restauration.remettre { Journal.ecrire("on quit: " + $0) }
                }
            }
            reconfigurer("activation")
        } else {
            if let o = observateur { NotificationCenter.default.removeObserver(o); observateur = nil }
            retirerTap()
            remettreEnPlace()
            EtatModifie.modifier { $0.edgeReel = nil }
            passages = []
            Self.ecrireDisposition(actif: false, edgeID: nil, reelle: .null, rangee: .null)
        }
        journal(on ? "enabled" : "disabled")
    }

    /// Option turned off: the Edge returns to its real position (for the session; the saved setting never changed).
    private func remettreEnPlace() {
        guard let id = Self.edgeID(), let p = memoire() else { return }
        let b = CGDisplayBounds(id)
        if b.origin != p { placer(id, p) }
    }

    // MARK: Arrangement

    private func prevoirReconfig() {
        reconfigPrevue?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.reconfigurer("arrangement changed") }
        reconfigPrevue = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)   // let macOS finish rearranging
    }

    private func reconfigurer(_ raison: String) {
        guard Self.actif else { return }
        let principal = CGMainDisplayID()
        guard let id = Self.edgeID(), id != principal else { edge = nil; passages = []; return }
        edge = id
        let m = CGDisplayBounds(principal)
        var e = CGDisplayBounds(id)
        // The Edge touches the bottom of the main display: that is its real position (set in Displays settings, or at launch).
        if Self.touche(e, basDe: m) {
            memoriser(e.origin)
            rangements = rangements.filter { $0.timeIntervalSinceNow > -10 }
            guard rangements.count < 3 else { journal("macOS refuses to park the Edge: giving up (\(raison))"); return }
            if let cible = Self.extremite(pour: id, taille: e.size, pres: e.origin, principal: m) {
                rangements.append(Date())
                // Recorded BEFORE parking: if the app crashes, the watchdog puts the Edge back here.
                EtatModifie.modifier { $0.edgeReel = [Double(e.minX), Double(e.minY)] }
                journal("parking the Edge \(Self.txt(e.origin)) → \(Self.txt(cible)) (\(raison))")
                placer(id, cible)
                e = CGDisplayBounds(id)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.rappelerDock(essai: 1) }
            } else {
                journal("no free outer position for the Edge (\(raison))")
            }
        }
        rangee = e
        let p = memoire() ?? CGPoint(x: m.midX - e.width / 2, y: m.maxY)   // default: centered below the main display
        reelle = CGRect(origin: p, size: e.size)
        passages = Self.ecrans().compactMap { (did, b) in
            guard did != id, abs(b.maxY - reelle.minY) < 0.5 else { return nil }
            let lo = max(b.minX, reelle.minX), hi = min(b.maxX, reelle.maxX)
            return hi - lo >= 1 ? Passage(id: did, ecran: b, x: lo...hi) : nil
        }
        dernierSurEdge = rangee.contains(CGEvent(source: nil)?.location ?? .zero)
        journal("Edge parked \(Self.txt(rangee)), real \(Self.txt(reelle)), \(passages.count) crossing(s)")
        Self.ecrireDisposition(actif: true, edgeID: id, reelle: reelle, rangee: rangee)
        // Edge parked (by the app, now or in a previous session): its real place is recorded for the watchdog.
        if rangee.origin != reelle.origin { EtatModifie.modifier { $0.edgeReel = [Double(reelle.minX), Double(reelle.minY)] } }
    }

    /// Session-only position: does not touch the saved Displays setting.
    private func placer(_ id: CGDirectDisplayID, _ p: CGPoint) {
        var c: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&c) == .success, let c else { return }
        guard CGConfigureDisplayOrigin(c, id, Int32(p.x.rounded()), Int32(p.y.rounded())) == .success else {
            CGCancelDisplayConfiguration(c); return
        }
        let r = CGCompleteDisplayConfiguration(c, .forSession)
        if r != .success { journal("placement rejected (\(r.rawValue))") }
    }

    /// Free outer position for the Edge: touches another display (preferably by a corner), overlaps no display,
    /// does not touch the bottom of the main display. The one closest to the real position.
    static func extremite(pour id: CGDirectDisplayID, taille s: CGSize, pres p: CGPoint, principal m: CGRect) -> CGPoint? {
        let autres = ecrans().filter { $0.0 != id }.map(\.1)
        var meilleur: (CGPoint, CGFloat)?
        for d in autres {
            let w = s.width, h = s.height
            let coins = [CGPoint(x: d.maxX, y: d.maxY), CGPoint(x: d.minX - w, y: d.maxY),
                         CGPoint(x: d.maxX, y: d.minY - h), CGPoint(x: d.minX - w, y: d.minY - h)]
            let cotes = [CGPoint(x: d.maxX, y: d.minY), CGPoint(x: d.maxX, y: d.maxY - h),
                         CGPoint(x: d.minX - w, y: d.minY), CGPoint(x: d.minX - w, y: d.maxY - h)]
            for o in coins + cotes {
                let c = CGRect(origin: o, size: s)
                guard !autres.contains(where: { chevauche(c, $0) }), !touche(c, basDe: m) else { continue }
                // A shared side would let the mouse cross without the bridge: worse than a single corner.
                let penalite: CGFloat = autres.contains { partageUnCote(c, $0) } ? 100_000 : 0
                let score = hypot(o.x - p.x, o.y - p.y) + penalite
                if meilleur == nil || score < meilleur!.1 { meilleur = (o, score) }
            }
        }
        return meilleur?.0
    }

    // MARK: Dock

    /// After parking, the Dock normally moves to the main display on its own. Otherwise: pointer briefly moved to the
    /// bottom of the main display (now free), a few downward pushes, pointer restored (DockHack's method).
    private func rappelerDock(essai: Int) {
        guard Self.actif, let d = Self.ecranDuDock(), d != CGMainDisplayID() else { return }
        let m = CGDisplayBounds(CGMainDisplayID())
        let avant = CGEvent(source: nil)?.location ?? CGPoint(x: m.midX, y: m.midY)
        let bas = CGPoint(x: m.midX, y: m.maxY - 1)
        CGWarpMouseCursorPosition(bas)
        for _ in 0..<6 {
            if let e = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: bas, mouseButton: .left) {
                e.setIntegerValueField(.mouseEventDeltaY, value: 6)
                e.post(tap: .cghidEventTap)
            }
            usleep(30_000)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            CGWarpMouseCursorPosition(avant)
            let ok = Self.ecranDuDock() == CGMainDisplayID()
            self?.journal("Dock recall \(essai): \(ok ? "succeeded" : "failed")")
            if !ok, essai < 3 { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.rappelerDock(essai: essai + 1) } }
        }
    }

    /// Display the Dock is on: its "Dock" window covers the display that holds it.
    static func ecranDuDock() -> CGDirectDisplayID? {
        guard let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in l where (w[kCGWindowOwnerName as String] as? String) == "Dock" && (w[kCGWindowName as String] as? String) == "Dock" {
            guard let d = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: d as CFDictionary) else { continue }
            return ecrans().max { $0.1.intersection(r).width * $0.1.intersection(r).height
                                  < $1.1.intersection(r).width * $1.1.intersection(r).height }?.0
        }
        return nil
    }

    // MARK: Mouse

    private func installerTap() {
        guard tap == nil else { return }
        let masque = Self.typesMouvement.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: masque, callback: { _, type, ev, ctx in
            guard let ctx else { return Unmanaged.passUnretained(ev) }
            return Unmanaged<DockPont>.fromOpaque(ctx).takeUnretainedValue().evenement(type, ev)
        }, userInfo: ctx) else { journal("cannot monitor the mouse (Accessibility permission?)"); return }
        tap = t
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }

    private func retirerTap() {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false) }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil; source = nil
    }

    private func evenement(_ type: CGEventType, _ ev: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return Unmanaged.passUnretained(ev)
        }
        let p = ev.location
        guard Self.actif, edge != nil, !rangee.isNull, !reelle.isNull else { dernier = p; return Unmanaged.passUnretained(ev) }
        let surEdge = rangee.contains(p)
        // The app's own touches (Touch.swift) already target the right spot on the Edge.
        if ev.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()) {
            dernier = p; dernierSurEdge = surEdge
            return Unmanaged.passUnretained(ev)
        }
        // Diagnostics (launch with "--diag-souris"): 1 event in 4 logged for 30 s.
        if Self.diagJusqua.timeIntervalSinceNow > 0 {
            diagN += 1
            if diagN % 4 == 0 {
                journal("diag \(type.rawValue) pos \(Self.txt(p)) d(\(ev.getIntegerValueField(.mouseEventDeltaX)),\(ev.getIntegerValueField(.mouseEventDeltaY))) subtype \(ev.getIntegerValueField(.mouseEventSubtype)) pid \(ev.getIntegerValueField(.eventSourceUnixProcessID)) pressure \(String(format: "%.2f", ev.getDoubleValueField(.tabletEventPointPressure))) tablet(\(ev.getIntegerValueField(.tabletEventPointX)),\(ev.getIntegerValueField(.tabletEventPointY))) onEdge \(surEdge)/\(dernierSurEdge)")
            }
        }
        // Graphics tablet pen: passed through as is (Wacom maps it to the macOS arrangement, hence to the parked
        // Edge). Remapping it to the Edge's real position does not work, Wacom positions the cursor itself.
        // Remapped after the fact, the cursor flickered between two places; remapped at event input (HID level),
        // the cursor stayed where Wacom put it and clicks landed elsewhere. Only the bottom strip of the Edge stays
        // off limits (the Dock must not move there).
        let sousType = ev.getIntegerValueField(.mouseEventSubtype)
        if sousType == Int64(CGEventMouseSubtype.tabletPoint.rawValue) || sousType == Int64(CGEventMouseSubtype.tabletProximity.rawValue)
            || Self.estOpenTabletDriver(ev.getIntegerValueField(.eventSourceUnixProcessID)) {
            dernier = p; dernierSurEdge = surEdge; poussee = 0
            if type == .mouseMoved && surEdge && p.y >= rangee.maxY - Self.bandeBas { return nil }
            return Unmanaged.passUnretained(ev)
        }
        let dy = CGFloat(ev.getDoubleValueField(.mouseEventDeltaY))
        // Smoothed vertical speed: keeps the momentum from before reaching the bottom of the display.
        let dt = max(-dernierEvenement.timeIntervalSinceNow, 0.004)
        dernierEvenement = Date()
        let v = dt > 0.15 ? 0 : dy / CGFloat(dt)
        vitesse = 0.6 * vitesse + 0.4 * v

        // "Natural" crossing between the parked Edge and a neighboring display (through the corner, or a side): unrelated
        // to the Edge's real place. Moving up from the top of the Edge, it is the bridge; otherwise it is blocked.
        // (Only if a bridge exists: otherwise the Edge could no longer be reached with the mouse.)
        if surEdge != dernierSurEdge && !passages.isEmpty {
            if dernierSurEdge && dy < 0 && dernier.y <= rangee.minY + 1, let q = remontee(depuis: dernier.x) {
                return deplacer(ev, vers: q, surEdge: false)
            }
            return deplacer(ev, vers: dernier, surEdge: dernierSurEdge)
        }

        if surEdge {
            // Smooth return: at the top of the Edge, immediate return to the display the mouse came from.
            if dy < 0 && p.y <= rangee.minY + 0.5, let q = remontee(depuis: p.x) {
                return deplacer(ev, vers: q, surEdge: false)
            }
            // Bottom strip: the Dock must not be summoned on the Edge.
            dernier = p; dernierSurEdge = true
            if type == .mouseMoved && p.y >= rangee.maxY - Self.bandeBas { return nil }
            return Unmanaged.passUnretained(ev)
        }

        // Moving down: resistance at the bottom of a display above the real Edge, then teleport.
        if dy > 0, let s = passages.first(where: { $0.ecran.contains(p) && p.y >= $0.ecran.maxY - 1.5 && $0.x.contains(p.x) }) {
            if dernierePoussee.timeIntervalSinceNow < -0.4 { poussee = 0 }
            if poussee == 0 { debutPoussee = Date() }
            poussee += dy; dernierePoussee = Date()
            let t = min(max((vitesse - vitesseLente) / (vitesseRapide - vitesseLente), 0), 1)
            let seuil = seuilLent + (seuilRapide - seuilLent) * t
            let dureeMin = dureeLente + (dureeRapide - dureeLente) * Double(t)
            if poussee >= seuil && -debutPoussee.timeIntervalSinceNow >= dureeMin && !NexusWorld.shared.enMarche {   // not onto Nexus World
                journal("moving down: speed \(Int(vitesse)) pt/s, push \(Int(poussee)) pt in \(String(format: "%.2f", -debutPoussee.timeIntervalSinceNow)) s")
                poussee = 0; origine = s.id
                let q = CGPoint(x: rangee.minX + (p.x - reelle.minX), y: rangee.minY + 1)
                return deplacer(ev, vers: q, surEdge: true)
            }
        } else if dy < 0 {
            poussee = 0
        }
        dernier = p; dernierSurEdge = false
        return Unmanaged.passUnretained(ev)
    }

    static let typesMouvement: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]

    /// Landing point when moving up from x-coordinate `x` at the top of the parked Edge: the display the mouse came
    /// down from if it is above that spot, otherwise the one that is, otherwise the closest.
    private func remontee(depuis x: CGFloat) -> CGPoint? {
        let r = reelle.minX + (x - rangee.minX)
        let s = passages.first { $0.id == origine && $0.x.contains(r) } ?? passages.first { $0.x.contains(r) }
            ?? passages.first { $0.id == origine } ?? passages.min { abs($0.x.lowerBound - r) < abs($1.x.lowerBound - r) }
        guard let s else { return nil }
        return CGPoint(x: min(max(r, s.x.lowerBound), s.x.upperBound - 1), y: s.ecran.maxY - 2)
    }

    private func deplacer(_ ev: CGEvent, vers q: CGPoint, surEdge: Bool) -> Unmanaged<CGEvent>? {
        CGWarpMouseCursorPosition(q)
        ev.location = q
        dernier = q; dernierSurEdge = surEdge
        return Unmanaged.passUnretained(ev)
    }

    // MARK: Tablet (OpenTabletDriver)

    /// Arrangement for the "Edge below the Mac" OpenTabletDriver module (otd-edge):
    /// ~/Library/Application Support/EdgeBar/disposition-stylet.json, in macOS global coordinates
    /// (origin at the top left of the main display). The module reads where the displays really are and where the
    /// Edge is parked; option off → "actif" set to false and the module behaves like the original absolute mode.
    static func ecrireDisposition(actif: Bool, edgeID: CGDirectDisplayID?, reelle: CGRect, rangee: CGRect) {
        func r(_ x: CGRect) -> [Double] { [Double(x.minX), Double(x.minY), Double(x.width), Double(x.height)] }
        let tous = ecrans()
        var d: [String: Any] = ["actif": actif, "ecransActuels": tous.map { r($0.1) }, "bandeBas": Double(bandeBas),
                                // Pen: resistance below the display above for the hidden Dock, tuned by hand
                                // (3.5 mm then 8 mm: not enough): strip ≈ 12 mm of tablet…
                                "bandeDock": 100.0,
                                // … and, after a fast gesture that skips the strip, pointer held at the bottom for 1 s, unless
                                // it dives past 90 % of the Edge (0.35 s / 50 % then 0.6 s / 75 %: not strong enough)
                                "dureeDock": 1.0, "plongeeDock": 0.9]
        if actif, let edgeID {
            d["ecransReels"] = tous.map { r($0.0 == edgeID ? reelle : $0.1) }
            d["edgeReel"] = r(reelle)
            d["edgeRange"] = r(rangee)
        }
        let dossier = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/EdgeBar")
        try? FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dossier.appendingPathComponent("disposition-stylet.json"), options: .atomic)
        }
    }

    /// The OpenTabletDriver driver positions the pen itself ("Edge below the Mac" module): its events must not
    /// go through the mouse bridge.
    private static var processus: [Int64: Bool] = [:]
    static func estOpenTabletDriver(_ pid: Int64) -> Bool {
        guard pid > 0 else { return false }
        if let v = processus[pid] { return v }
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(Int32(pid), &buf, UInt32(buf.count))
        let v = n > 0 && String(cString: buf).contains("OpenTabletDriver")
        processus[pid] = v
        return v
    }

    // MARK: Helpers

    /// The Edge, identified by its EDID identity (manufacturer CRX 0x0E58, product 0xED00, as in EdgeAV.swift).
    static func edgeID() -> CGDirectDisplayID? {
        ecrans().first { CGDisplayVendorNumber($0.0) == 0x0E58 && CGDisplayModelNumber($0.0) == 0xED00 }?.0
    }

    static func ecrans() -> [(CGDirectDisplayID, CGRect)] {
        var n: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &n) == .success, n > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
        guard CGGetActiveDisplayList(n, &ids, &n) == .success else { return [] }
        return ids.prefix(Int(n)).filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }.map { ($0, CGDisplayBounds($0)) }
    }

    /// `e` touches the bottom of `m` along a length (not just by a corner).
    static func touche(_ e: CGRect, basDe m: CGRect) -> Bool {
        abs(e.minY - m.maxY) < 0.5 && min(e.maxX, m.maxX) - max(e.minX, m.minX) >= 1
    }
    static func chevauche(_ a: CGRect, _ b: CGRect) -> Bool {
        min(a.maxX, b.maxX) - max(a.minX, b.minX) >= 1 && min(a.maxY, b.maxY) - max(a.minY, b.minY) >= 1
    }
    static func partageUnCote(_ a: CGRect, _ b: CGRect) -> Bool {
        let hx = min(a.maxX, b.maxX) - max(a.minX, b.minX), hy = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        return (abs(hy) < 0.5 && hx >= 1) || (abs(hx) < 0.5 && hy >= 1)
    }

    private func memoriser(_ p: CGPoint) {
        UserDefaults.standard.set([Double(p.x), Double(p.y)], forKey: "dockPontPositionReelle")
    }
    private func memoire() -> CGPoint? {
        guard let a = UserDefaults.standard.array(forKey: "dockPontPositionReelle") as? [Double], a.count == 2 else { return nil }
        return CGPoint(x: a[0], y: a[1])
    }

    static func txt(_ p: CGPoint) -> String { "(\(Int(p.x)), \(Int(p.y)))" }
    static func txt(_ r: CGRect) -> String { "(\(Int(r.minX)), \(Int(r.minY)), \(Int(r.width))×\(Int(r.height)))" }

    /// Log: ~/Library/Logs/EdgeBar-DockPont.log
    private func journal(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let ligne = "\(f.string(from: Date())) \(s)\n"
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/EdgeBar-DockPont.log")
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(ligne.utf8)); try? h.close() }
        else { try? Data(ligne.utf8).write(to: url) }
    }
}


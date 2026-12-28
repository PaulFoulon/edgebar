// "Hide the menu bar on the Edge" option: applications on the Edge get its whole height.
//
// macOS cannot free the menu bar's room on one display only: every application keeps its windows below the bar, on any
// display, unless the bar's auto-hide is on, and that setting is global (measured here on macOS 26.6; other projects found
// the same on macOS 15, 26 and 27). So the option:
//   - turns auto-hide on, as System Settings → Menu Bar → "Automatically hide and show the menu bar: Always" does
//     (BarreMenus, Restauration.swift). On the MacBook, its notch keeps the bar's room reserved (the safe area): its
//     windows still stop below the bar;
//   - keeps the MacBook's bar drawn all the time: the window server's override (private), asked from the guardian's
//     executable (forced from the app itself, the bar was not drawn while the app was frontmost; tried), checked every
//     5 s. It is the real bar, updated live. Its status items work as they are; its menus do not open when clicked (the
//     bar is not "revealed"), so a click on one of the frontmost app's menus is taken and that menu opened through
//     Accessibility (a second click closes it, press-drag-release chooses an item), at the place of the app's active bar:
//     the MacBook, or also the top of the Edge when the app's focused window is there (macOS keeps its active bar there;
//     acceptable to the user, 12 Dec 2026). Revealing the real bar when the pointer comes in was tried too: the bar
//     always disappears for 0.2 to 0.5 s first;
//   - keeps the bar from ever showing on the Edge: the pointer and touches stay off the Edge's top row, the only place
//     where moving brings a hidden bar back (measured on 12 Dec 2026: moves 1 to 5 points below it bring nothing), except
//     when moving up out of the Edge (the "Dock at the bottom of the Mac" bridge, or a display right above it);
//   - and if the bar shows there anyway (a keyboard shortcut, the pointer leaving through the top), it is invisible and
//     clicks go through it: the window server's menu bar opacity per Space (private), set on the Edge's Spaces only. It
//     belongs to the app's connection to the window server: it goes away by itself when the app stops, however it stops.
// A full-screen application in front on the MacBook: its bar is not kept drawn over it (it hides as the user's settings
// have it), and clicks at its top are left to it.
// The menu bar settings are recorded before being changed (etat.json, Restauration.swift) and put back as they were when
// the option is turned off, when the Edge is disconnected, when the app quits, and, if it stops in any other way, by the
// guardian (EdgeBarGuardian) or at the next launch; unless they were changed in System Settings meanwhile (kept).
// The user's menu bar settings come first, followed live (System Settings' notification, and every 5 s): if they already
// hide the bar ("Always", "On Desktop Only"), the Edge already has its whole height and the option is not offered; if
// they are changed in System Settings while the option is on, the option turns itself off and their choice stays.
// Offered only with a MacBook with a notch as main display and the Edge as the only other display (21 Dec 2026): on a
// display without a notch, auto-hide gives the bar's room to its windows, which a bar kept drawn would cover; on another
// display, the menus of an application whose window is elsewhere would open there (Accessibility opens a menu at the
// app's active bar only), and bringing that display's real bar down for a click did not work (tried with an external
// display). A display connected while the option is on turns it off until it is disconnected. Also needed: "Displays
// have separate Spaces" on (off, the Edge has no menu bar). Nothing is drawn over the Edge: the wallpaper, the Spaces and
// the windows there are left as they are.
import AppKit

final class BarreEdge {
    static let shared = BarreEdge()
    /// On (Touch.swift keeps touches off the Edge's top row).
    private(set) static var actif = false

    /// Why the option cannot be used on this Mac now (nil: it can), in a few words for the settings row.
    static var empechement: String? {
        guard BarreMenus.disponible && OpaciteBarre.disponible else { return "Not available on this version of macOS" }
        guard NSScreen.screensHaveSeparateSpaces else { return "Not needed: the Edge has no menu bar" }
        guard !dejaCachee else { return "Not needed: your menu bar already hides itself" }
        let principal = CGMainDisplayID(), edge = DockPont.edgeID()
        guard edge != principal else { return "Not available while the Edge is the main display" }
        guard encoche(principal) else { return "Needs a MacBook with a notch as main display" }
        guard DockPont.ecrans().allSatisfy({ $0.0 == principal || $0.0 == edge }) else {
            return "Only with the MacBook's screen and the Edge"
        }
        return nil
    }

    /// The user's own settings already hide the bar (while the option is on, the bar is hidden by the option).
    private static var dejaCachee: Bool { !actif && BarreMenus.lire().cachee }

    /// `empechement` changed (the settings row follows it).
    var empechementChange: ((String?) -> Void)?
    /// The option turned itself off: the user's menu bar settings already hide the bar, or were changed in System Settings
    /// while it was on (the toggle follows).
    var annule: (() -> Void)?

    private var voulu = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var surveillance: Timer?
    private var prevu: DispatchWorkItem?
    private var dernierEmpechement: String??
    /// The Edge (nil: not connected), its bounds (CG coordinates), and the parts of its top edge where a display above it
    /// begins (moving up there leaves the Edge).
    private var edge: CGDirectDisplayID?
    private var bornes: CGRect?
    private var sortiesHaut: [Range<CGFloat>] = []
    /// The Spaces whose menu bar is made invisible.
    private var masques: Set<UInt64> = []
    /// The MacBook's bar: its place (CG coordinates), where clicks on its menus are taken while it is kept drawn.
    private var zoneBarre: CGRect?
    private var forcee = false
    /// When the guardian was last asked to keep it drawn (it takes a moment: not asked again meanwhile).
    private var dernierForcage = Date.distantPast
    /// A full-screen application is in front on the MacBook: its bar hides as the user's settings have it.
    private var pleinEcran = false
    /// The mouse-down was taken (a menu opened through Accessibility): its mouse-up is handled too, and the application
    /// whose menu it is.
    private var avaleHaut = false
    private var pidMenu: pid_t = 0
    private var iconeDepuis: Date?   // the Dock icon taken to turn the option on
    /// When settings different from the option's were first read: taken as the user's choice only if a reading at least
    /// 0.8 s later confirms it.
    private var premierEcart: Date?

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                               queue: .main) { [weak self] _ in self?.ecransChanges() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            if Self.actif { self?.entretenir() } else { self?.masquerSurEdge() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [weak self] _ in self?.voulu = false; self?.appliquer() }
        // System Settings posts it when the menu bar setting changes (and the option does, applying its own).
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("AppleInterfaceMenuBarHidingChangedNotification"),
                                                            object: nil, queue: .main) { [weak self] _ in self?.verifier() }
        surveillance = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.verifier() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in self?.verifier() }
    }

    /// The user's choice (and the Accessibility permission, needed to watch the mouse).
    func activer(_ on: Bool) {
        voulu = on
        appliquer()
    }

    /// The displays changed: the pointer lock, the opacity and the MacBook's forced bar (a new arrangement clears it)
    /// follow at once; turning the option on or off waits for the displays to settle (waking up, reconnecting), so the menu
    /// bar settings do not flip back and forth.
    private func ecransChanges() {
        lireEdge()
        if Self.actif { entretenir() } else { masquerSurEdge() }
        prevu?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.appliquer() }
        prevu = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
    }

    private func lireEdge() {
        let p = CGMainDisplayID()
        zoneBarre = CGDisplayBounds(p).divided(atDistance: Self.hauteurBarre(p), from: .minYEdge).slice
        edge = DockPont.edgeID()
        let b = edge.map { CGDisplayBounds($0) }
        bornes = b
        sortiesHaut = b.map { b in
            DockPont.ecrans().filter { abs($0.1.maxY - b.minY) < 0.5 }
                .map { max($0.1.minX, b.minX)..<min($0.1.maxX, b.maxX) }.filter { !$0.isEmpty }
        } ?? []
    }

    private func appliquer() {
        lireEdge()
        if voulu && Self.dejaCachee {   // nothing to do: the toggle goes off
            voulu = false
            DispatchQueue.main.async { [weak self] in self?.annule?() }
        }
        let empechement = Self.empechement
        let doit = voulu && edge != nil && empechement == nil
        if doit != Self.actif {
            if !doit {
                Journal.ecrire("menu bar on the Edge: off (" + (!voulu ? "turned off" : edge == nil ? "no Edge" : empechement ?? "") + ")")
            }
            if doit { if iconePrete() { allumer(); rendreIcone() } } else { eteindre() }
        } else if doit {
            entretenir()
        } else {
            rendreIcone()   // turned off again before the icon was ready
        }
        publier()
    }

    /// Every 5 s and when the menu bar settings change: the user's settings, the Edge's Spaces, the settings row.
    private func verifier() {
        if Self.actif {
            let r = BarreMenus.lire()
            guard r.option == BarreMenus.masquee.option && r.masquer == BarreMenus.masquee.masquer else {
                // Confirmed by a later reading: a reading that failed once must not turn the option off and drop the
                // settings recorded before it.
                if let t = premierEcart, Date().timeIntervalSince(t) >= 0.8 { premierEcart = nil; return reglagesChoisis() }
                if premierEcart == nil {
                    premierEcart = Date()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.verifier() }
                }
                return
            }
            premierEcart = nil
            entretenir()
        }
        if voulu && !Self.actif && Self.dejaCachee { return appliquer() }
        publier()
    }

    /// The user chose other menu bar settings in System Settings while the option was on: theirs stay. The option turns
    /// itself off without putting the earlier settings back.
    private func reglagesChoisis() {
        Journal.ecrire("menu bar settings changed in System Settings: option turned off, the new settings kept")
        EtatModifie.modifier { $0.barreAvant = nil }
        voulu = false
        eteindre()
        publier()
        annule?()
    }

    private func publier() {
        let e = Self.empechement
        guard dernierEmpechement != .some(e) else { return }
        dernierEmpechement = .some(e)
        empechementChange?(e)
    }

    private func allumer() {
        // Recorded before anything changes; kept if already recorded (left by a run that did not put it back).
        if EtatModifie.lire()?.barreAvant == nil {
            let avant = BarreMenus.lire()
            EtatModifie.modifier { $0.barreAvant = avant }
        }
        Gardien.assurer()
        BarreMenus.appliquer(BarreMenus.masquee)
        Self.actif = true
        entretenir()   // and again every 5 s (verifier)
        installerTap()
        Journal.ecrire("menu bar hidden on the Edge")
    }

    /// macOS does not draw the kept bar while an application is in front if that application had no Dock icon when
    /// auto-hide was turned on (measured on macOS 26.6.2, 28 Dec 2026; with a Dock icon at that moment it does, even if the
    /// icon is removed afterwards). EdgeBar has none while its window is closed: it takes one for that moment, a little
    /// ahead, since macOS does not take it into account at once during launch. False: not yet, appliquer() runs again.
    private func iconePrete() -> Bool {
        if iconeDepuis == nil {
            if NSApp.activationPolicy() == .regular { return true }
            NSApp.setActivationPolicy(.regular)
            iconeDepuis = Date()
        }
        if let t = iconeDepuis, Date().timeIntervalSince(t) >= 0.5 { return true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in self?.appliquer() }
        return false
    }

    private func rendreIcone() {
        guard iconeDepuis != nil else { return }
        iconeDepuis = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            if self?.iconeDepuis == nil, !FenetreEdge.shared.ouverte { NSApp.setActivationPolicy(.accessory) }
        }
    }

    private func eteindre() {
        retirerTap()
        Self.actif = false
        masquerSurEdge()
        BarreMenus.rendreTous()
        forcee = false
        pleinEcran = false
        premierEcart = nil
        if let avant = EtatModifie.lire()?.barreAvant {
            BarreMenus.remettre(avant) { Journal.ecrire($0) }
            EtatModifie.modifier { $0.barreAvant = nil }
        }
    }

    /// While on: the Edge's bar invisible on each of its Spaces (new ones appear, the window server may drop it), and the
    /// MacBook's bar kept drawn (the override may be gone after a login, a wake or a new arrangement), except over a
    /// full-screen application.
    private func entretenir() {
        masquerSurEdge()
        let p = CGMainDisplayID()
        let plein = OpaciteBarre.pleinEcran(p)
        if plein != pleinEcran {
            pleinEcran = plein
            Journal.ecrire(plein ? "MacBook in full screen: menu bar no longer kept drawn" : "MacBook back from full screen")
        }
        if plein {
            if forcee || BarreMenus.estForcee(p) { BarreMenus.rendreTous(); forcee = false }
            return
        }
        forcee = true
        guard !BarreMenus.estForcee(p), Date().timeIntervalSince(dernierForcage) >= 2 else { return }   // on its way
        guard let exe = Bundle.main.url(forAuxiliaryExecutable: "EdgeBarGuardian") else {
            Journal.ecrire("menu bar: guardian missing, the MacBook's bar cannot be kept drawn"); return
        }
        dernierForcage = Date()
        let pr = Process()
        pr.executableURL = exe
        pr.arguments = ["--barre", String(p), "1"]
        do { try pr.run(); Journal.ecrire("MacBook's menu bar kept drawn") }
        catch { Journal.ecrire("menu bar: guardian could not be started: \(error)") }
    }

    /// While on, the menu bar is invisible on each of the Edge's Spaces, and only there; off, on none.
    private func masquerSurEdge() {
        let voulus = Self.actif ? edge.map { Set(OpaciteBarre.espaces(de: $0)) } ?? [] : []
        if !masques.isSubset(of: voulus) { OpaciteBarre.toutRendre() }   // a Space no longer on the Edge, or turned off
        OpaciteBarre.masquer(voulus)
        if voulus != masques {
            Journal.ecrire(voulus.isEmpty ? "menu bar visible again on every Space"
                                          : "menu bar invisible on the Edge's Spaces \(voulus.sorted())")
        }
        masques = voulus
    }

    // MARK: The mouse: the Edge's top row, clicks on the MacBook's bar

    private func installerTap() {
        guard tap == nil else { return }
        let types = DockPont.typesMouvement + [.leftMouseDown, .leftMouseUp]
        let masque = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: masque, callback: { _, type, ev, ctx in
            guard let ctx else { return Unmanaged.passUnretained(ev) }
            return Unmanaged<BarreEdge>.fromOpaque(ctx).takeUnretainedValue().evenement(type, ev)
        }, userInfo: ctx) else { Journal.ecrire("menu bar: cannot watch the mouse (Accessibility permission?)"); return }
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

    /// A move landing on the Edge's top row goes one point lower, unless it is moving up out of the Edge. Clicks: clic().
    private func evenement(_ type: CGEventType, _ ev: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return Unmanaged.passUnretained(ev)
        }
        if type == .leftMouseDown || type == .leftMouseUp { return clic(type, ev) }
        let p = ev.location
        guard let b = bornes, p.x >= b.minX, p.x < b.maxX, p.y >= b.minY, p.y < b.minY + 1 else { return Unmanaged.passUnretained(ev) }
        if ev.getDoubleValueField(.mouseEventDeltaY) < 0 && (DockPont.shared.sortieParLeHaut || sortiesHaut.contains { $0.contains(p.x) }) {
            return Unmanaged.passUnretained(ev)
        }
        let q = CGPoint(x: p.x, y: b.minY + 1)
        CGWarpMouseCursorPosition(q)
        ev.location = q
        return Unmanaged.passUnretained(ev)
    }

    /// A click on one of the frontmost app's menus in the MacBook's bar: taken, that menu opened through Accessibility.
    /// Status items are left to macOS; the empty part of the bar does nothing.
    private func clic(_ type: CGEventType, _ ev: CGEvent) -> Unmanaged<CGEvent>? {
        // Clicks posted by the app (touch, a release turned into a click below) go through.
        if ev.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()) { return Unmanaged.passUnretained(ev) }
        let p = ev.location
        let dansBarre = forcee && zoneBarre?.contains(p) == true
        if type == .leftMouseUp {
            guard avaleHaut else { return Unmanaged.passUnretained(ev) }
            avaleHaut = false
            if dansBarre { return nil }   // released in the bar: taken (the menu stays open)
            // Pressed on a menu, dragged down to one of its items and released there: a menu opened through Accessibility
            // ignores that release (to it, the end of the click that opened it), so it becomes a click on that item.
            if Self.dansMenu(pid: pidMenu, p) {
                DispatchQueue.main.async { Self.poster(.leftMouseDown, p); Self.poster(.leftMouseUp, p) }
                return nil
            }
            return Unmanaged.passUnretained(ev)
        }
        avaleHaut = false
        guard dansBarre, let z = zoneBarre else { return Unmanaged.passUnretained(ev) }
        if Self.surIcone(p) { return Unmanaged.passUnretained(ev) }   // a status item: it works as it is
        avaleHaut = true
        pidMenu = 0
        // Not on a menu: an empty part of the bar, nothing happens, as on any bar (given to macOS, the click would land on
        // what is under the bar kept drawn: the desktop).
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let (menu, titre) = Self.menuSous(p.x - z.minX) else { return nil }
        pidMenu = pid
        // A click on the title of the menu already open closes it, as in macOS.
        let ouvert = Self.menuOuvert(pid: pid, sous: titre)
        if pid == getpid() {
            // This app in front: Accessibility answers about it in the app itself, on the main thread only (from another
            // thread, its menus are not found or not opened; tried). Done once this event is handled.
            DispatchQueue.main.async { Self.basculer(menu, ouvert: ouvert) }
        } else {
            DispatchQueue.global(qos: .userInteractive).async { Self.basculer(menu, ouvert: ouvert) }
        }
        return nil
    }

    /// Opens menu `m` (a menu bar item), or closes it when it is open.
    private static func basculer(_ m: AXUIElement, ouvert: Bool) {
        guard ouvert else { _ = AXUIElementPerformAction(m, kAXPressAction as CFString); return }
        var v: CFTypeRef?
        if AXUIElementCopyAttributeValue(m, kAXChildrenAttribute as CFString, &v) == .success, let sous = (v as? [AXUIElement])?.first,
           AXUIElementPerformAction(sous, kAXCancelAction as CFString) == .success { return }
        // Not closed through Accessibility: Escape, as the keyboard does.
        for bas in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: bas)?.post(tap: .cghidEventTap) }
    }

    /// A mouse click event posted by the app (let through by clic()).
    private static func poster(_ type: CGEventType, _ p: CGPoint) {
        CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: type, mouseCursorPosition: p,
                mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    /// `p` is on a status item (their windows are at the status level, over the bar).
    private static func surIcone(_ p: CGPoint) -> Bool {
        fenetres(niveau: Int(CGWindowLevelForKey(.statusWindow)), pid: nil).contains { $0.contains(p) }
    }

    /// `p` is on an open menu (or submenu) of application `pid`.
    private static func dansMenu(pid: pid_t, _ p: CGPoint) -> Bool {
        fenetresMenus(pid).contains { $0.contains(p) }
    }

    /// A menu of application `pid` is open right below the title at `titre` (its window is on screen under that title).
    private static func menuOuvert(pid: pid_t, sous titre: CGRect) -> Bool {
        fenetresMenus(pid).contains { abs($0.minX - titre.minX) < 24 && abs($0.minY - titre.maxY) < 12 }
    }

    /// The on-screen menu windows (the menus' level) of application `pid`.
    private static func fenetresMenus(_ pid: pid_t) -> [CGRect] {
        fenetres(niveau: Int(CGWindowLevelForKey(.popUpMenuWindow)), pid: pid)
    }

    /// The frames of the on-screen windows at a level (of one application, or of any). From the window server: nothing
    /// is asked of the applications.
    private static func fenetres(niveau: Int, pid: pid_t?) -> [CGRect] {
        let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return l.compactMap { i in
            guard (i[kCGWindowLayer as String] as? Int) == niveau, pid == nil || (i[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  let d = i[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: d)
        }
    }

    /// The frontmost app's menu at `x` points from the left of a menu bar, and its title's frame. Its bar may be on the
    /// Edge (the display of its focused window): same layout from the left. Asked while the click waits: each question to
    /// the app has at most 0.25 s, the search stops at the first one that fails and after 0.3 s in all (a busy app must
    /// not hold the mouse).
    private static func menuSous(_ x: CGFloat) -> (AXUIElement, CGRect)? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        let debut = Date()
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let barre = element(app, kAXMenuBarAttribute), let origine = cadre(barre)?.minX else { return nil }
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(barre, kAXChildrenAttribute as CFString, &v) == .success,
              let menus = v as? [AXUIElement] else { return nil }
        for m in menus {
            guard Date().timeIntervalSince(debut) < 0.3, let r = cadre(m) else { return nil }
            if x >= r.minX - origine && x < r.maxX - origine { return (m, r) }
        }
        return nil
    }

    /// Attribute `a` of `e`, an element (given the same 0.25 s limit).
    private static func element(_ e: AXUIElement, _ a: String) -> AXUIElement? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID()
        else { return nil }
        let r = v as! AXUIElement
        AXUIElementSetMessagingTimeout(r, 0.25)
        return r
    }

    /// Frame of `e`, position and size asked at once (nil: the app did not answer).
    private static func cadre(_ e: AXUIElement) -> CGRect? {
        AXUIElementSetMessagingTimeout(e, 0.25)
        var v: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(e, [kAXPositionAttribute, kAXSizeAttribute] as CFArray,
                                                     AXCopyMultipleAttributeOptions(rawValue: 0), &v) == .success,
              let l = v as? [AnyObject], l.count == 2,
              CFGetTypeID(l[0]) == AXValueGetTypeID(), CFGetTypeID(l[1]) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, t = CGSize.zero
        guard AXValueGetValue(l[0] as! AXValue, .cgPoint, &p), AXValueGetValue(l[1] as! AXValue, .cgSize, &t) else { return nil }
        return CGRect(origin: p, size: t)
    }

    /// The display has a notch: its bar's room stays reserved for it (the safe area), even with auto-hide.
    private static func encoche(_ d: CGDirectDisplayID) -> Bool {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == d }
            .map { $0.safeAreaInsets.top > 0 } ?? false
    }

    /// Height of a display's menu bar: its window server window ("Menubar", the same height shown or hidden), otherwise
    /// the display's safe area (a notch) or the usual 24 points.
    private static func hauteurBarre(_ ecran: CGDirectDisplayID) -> CGFloat {
        let b = CGDisplayBounds(ecran)
        let l = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in l where (w[kCGWindowName as String] as? String) == "Menubar" && (w[kCGWindowLayer as String] as? Int) == 24 {
            if let d = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: d),
               abs(r.minX - b.minX) < 0.5, abs(r.width - b.width) < 0.5 { return r.height }
        }
        let e = NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == ecran }
        return max(e?.safeAreaInsets.top ?? 0, 24)
    }
}

/// The window server's menu bar opacity per Space (SkyLight, private, looked up by name). At 0, the bar of that Space is
/// invisible and clicks go through it; keyed by a display instead, it does nothing (measured on macOS 26.6). It belongs
/// to this process's connection: the window server drops it when the app stops.
enum OpaciteBarre {
    private static let alpha = BarreMenus.fonction("SLSSetMenuBarSystemOverrideAlpha", (@convention(c) (Int32, UInt64, Float) -> Int32).self)
    private static let rendre = BarreMenus.fonction("SLSResetMenuBarSystemOverrideAlphas", (@convention(c) (Int32) -> Int32).self)
    private static let copierEspaces = BarreMenus.fonction("SLSCopyManagedDisplaySpaces", (@convention(c) (Int32) -> Unmanaged<CFArray>?).self)
    private static let typeEspace = BarreMenus.fonction("SLSSpaceGetType", (@convention(c) (Int32, UInt64) -> Int32).self)

    static var disponible: Bool { alpha != nil && rendre != nil && copierEspaces != nil && typeEspace != nil }

    /// The Space in front on a display is a full-screen application's (type 4).
    static func pleinEcran(_ ecran: CGDirectDisplayID) -> Bool {
        guard let c = BarreMenus.connexion, let t = typeEspace, let d = affichage(ecran),
              let courant = ((d["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? NSNumber)?.uint64Value else { return false }
        return t(c, courant) == 4
    }

    /// The window server's description of a display's Spaces.
    private static func affichage(_ ecran: CGDirectDisplayID) -> [String: Any]? {
        guard let c = BarreMenus.connexion, let copier = copierEspaces,
              let liste = copier(c)?.takeRetainedValue() as? [[String: Any]],
              let id = CGDisplayCreateUUIDFromDisplayID(ecran)?.takeRetainedValue(),
              let uuid = CFUUIDCreateString(nil, id) as String? else { return nil }
        return liste.first { ($0["Display Identifier"] as? String)?.caseInsensitiveCompare(uuid) == .orderedSame }
    }

    /// A display's Spaces: its desktops and full-screen applications.
    static func espaces(de ecran: CGDirectDisplayID) -> [UInt64] {
        guard let d = affichage(ecran) else { return [] }
        let tous = (d["Spaces"] as? [[String: Any]] ?? []) + [d["Current Space"] as? [String: Any] ?? [:]]
        return Array(Set(tous.compactMap { ($0["ManagedSpaceID"] as? NSNumber)?.uint64Value }))
    }

    static func masquer(_ espaces: Set<UInt64>) {
        guard let c = BarreMenus.connexion, let a = alpha else { return }
        for e in espaces { _ = a(c, e, 0) }
    }

    static func toutRendre() {
        if let c = BarreMenus.connexion, let r = rendre { _ = r(c) }
    }
}

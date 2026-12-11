// ExpressKeys and Touch Ring of the Wacom tablet when OpenTabletDriver drives it (Tablette.swift).
//
// In Wacom, these settings depend on the frontmost application ("All applications", Photoshop,
// Illustrator…); OpenTabletDriver has a single setting for everything. So the module (otd-edge) notifies the app on each
// press (Darwin notifications "local.edgebar.wacom.touche.N.appui / .relache" and "local.edgebar.wacom.bague.SENS"),
// and the app applies the Wacom setting of the frontmost application, read from the Wacom settings:
//   ~/Library/Group Containers/EG27766DY7.com.wacom.WacomTabletDriver/Library/Preferences/com.wacom.wacomtablet.prefs
// Supported Wacom functions (codes found in these settings): 8 keystroke, 9 held modifier key,
// 0 disabled. Touch Ring: "keystroke" modes (TouchStripKeystrokeIncrease/Decrease), the center button moves to the next one.
// Other Wacom functions (radial menu, 104, 40…) are logged and ignored.
import AppKit
import Carbon
import notify

final class WacomTouches {
    static let shared = WacomTouches()
    private var jetons: [Int32] = []
    private var modeBague: [Int: Int] = [:]          // Wacom application → current Touch Ring mode (1…4)
    private var modifTenus: [Int: CGKeyCode] = [:]    // key → held modifier

    func activer(_ on: Bool) {
        if on, jetons.isEmpty {
            for n in 1...9 {
                ecouter("local.edgebar.wacom.touche.\(n).appui") { [weak self] in self?.touche(n, appui: true) }
                ecouter("local.edgebar.wacom.touche.\(n).relache") { [weak self] in self?.touche(n, appui: false) }
            }
            ecouter("local.edgebar.wacom.bague.horaire") { [weak self] in self?.bague(horaire: true) }
            ecouter("local.edgebar.wacom.bague.antihoraire") { [weak self] in self?.bague(horaire: false) }
        } else if !on {
            jetons.forEach { notify_cancel($0) }
            jetons = []
            for k in modifTenus.values { Self.poster(k, bas: false, drapeaux: []) }
            modifTenus = [:]
        }
    }

    private func ecouter(_ nom: String, _ f: @escaping () -> Void) {
        var jeton: Int32 = 0
        if notify_register_dispatch(nom, &jeton, DispatchQueue.main, { _ in f() }) == UInt32(NOTIFY_STATUS_OK) { jetons.append(jeton) }
    }

    // MARK: Keys

    private func touche(_ n: Int, appui: Bool) {
        if !appui {
            if let k = modifTenus.removeValue(forKey: n) { Self.poster(k, bas: false, drapeaux: []) }
            return
        }
        guard let r = ReglagesWacom.lire(), let app = r.applicationAuPremierPlan() else { return }
        if n == 9 { modeSuivant(r, app); return }
        guard let b = r.bouton(app: app, n: n) else { return }
        Journal.ecrire("Wacom key \(n) (\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"), Wacom setting #\(app)): function \(b.fonction) \(b.frappe ?? b.modificateur ?? "")")
        switch b.fonction {
        case 0: return
        case 8:
            if let f = b.frappe { Self.frapper(f) }
        case 9:
            if let m = b.modificateur, let k = Self.parser(m).modificateurs.first.flatMap({ Self.toucheModificateur($0) }) {
                modifTenus[n] = k
                Self.poster(k, bas: true, drapeaux: Self.parser(m).drapeaux)
            }
        default:
            Journal.ecrire("Wacom key \(n): function \(b.fonction)\(b.panneau.map { " (\($0))" } ?? "") not supported")
        }
    }

    // MARK: Touch Ring

    private func modeSuivant(_ r: ReglagesWacom, _ app: Int) {
        let modes = r.modesBague(app: app)
        guard !modes.isEmpty else { return }
        let actuel = modeBague[app] ?? modes[0].numero
        let i = modes.firstIndex { $0.numero == actuel } ?? -1
        let suivant = modes[(i + 1) % modes.count]
        modeBague[app] = suivant.numero
        Journal.ecrire("Touch Ring: mode \(suivant.numero) \"\(suivant.nom)\"")
        NSSound(named: "Tink")?.play()
    }

    private func bague(horaire: Bool) {
        guard let r = ReglagesWacom.lire(), let app = r.applicationAuPremierPlan() else { return }
        let modes = r.modesBague(app: app)
        guard let m = modes.first(where: { $0.numero == modeBague[app] }) ?? modes.first else { return }
        Self.frapper(horaire ? m.plus : m.moins)
    }

    // MARK: Keyboard

    /// Wacom keystroke ("&command;&option;z", "&shift;&tab;", "$"…) → modifier keys + keys.
    struct Frappe { var modificateurs: [String] = []; var touches: [CGKeyCode] = []; var drapeaux: CGEventFlags = [] }

    static func parser(_ texte: String) -> Frappe {
        var f = Frappe()
        var reste = Substring(texte)
        while !reste.isEmpty {
            if reste.first == "&", let fin = reste.firstIndex(of: ";") {
                let nom = String(reste[reste.index(after: reste.startIndex)..<fin]).lowercased()
                reste = reste[reste.index(after: fin)...]
                switch nom {
                case "command", "cmd": f.modificateurs.append(nom); f.drapeaux.insert(.maskCommand)
                case "option", "alt": f.modificateurs.append(nom); f.drapeaux.insert(.maskAlternate)
                case "shift": f.modificateurs.append(nom); f.drapeaux.insert(.maskShift)
                case "control", "ctrl": f.modificateurs.append(nom); f.drapeaux.insert(.maskControl)
                default: if let k = nomsTouches[nom] { f.touches.append(k) }
                }
            } else {
                let c = reste.removeFirst()
                if let (k, maj) = codeCaractere(c) {
                    f.touches.append(k)
                    if maj { f.drapeaux.insert(.maskShift) }
                }
            }
        }
        return f
    }

    static func frapper(_ texte: String?) {
        guard let texte, !texte.isEmpty else { return }
        let f = parser(texte)
        for k in f.touches { poster(k, bas: true, drapeaux: f.drapeaux); poster(k, bas: false, drapeaux: f.drapeaux) }
    }

    static func poster(_ k: CGKeyCode, bas: Bool, drapeaux: CGEventFlags) {
        guard let e = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: k, keyDown: bas) else { return }
        if !drapeaux.isEmpty { e.flags = drapeaux }
        e.post(tap: .cghidEventTap)
    }

    static func toucheModificateur(_ nom: String) -> CGKeyCode? {
        switch nom {
        case "command", "cmd": return CGKeyCode(kVK_Command)
        case "option", "alt": return CGKeyCode(kVK_Option)
        case "shift": return CGKeyCode(kVK_Shift)
        case "control", "ctrl": return CGKeyCode(kVK_Control)
        default: return nil
        }
    }

    static let nomsTouches: [String: CGKeyCode] = [
        "tab": CGKeyCode(kVK_Tab), "space": CGKeyCode(kVK_Space), "return": CGKeyCode(kVK_Return), "enter": CGKeyCode(kVK_ANSI_KeypadEnter),
        "escape": CGKeyCode(kVK_Escape), "esc": CGKeyCode(kVK_Escape), "delete": CGKeyCode(kVK_Delete), "backspace": CGKeyCode(kVK_Delete),
        "forwarddelete": CGKeyCode(kVK_ForwardDelete), "left": CGKeyCode(kVK_LeftArrow), "right": CGKeyCode(kVK_RightArrow),
        "up": CGKeyCode(kVK_UpArrow), "down": CGKeyCode(kVK_DownArrow), "home": CGKeyCode(kVK_Home), "end": CGKeyCode(kVK_End),
        "pageup": CGKeyCode(kVK_PageUp), "pagedown": CGKeyCode(kVK_PageDown),
        "f1": CGKeyCode(kVK_F1), "f2": CGKeyCode(kVK_F2), "f3": CGKeyCode(kVK_F3), "f4": CGKeyCode(kVK_F4), "f5": CGKeyCode(kVK_F5),
        "f6": CGKeyCode(kVK_F6), "f7": CGKeyCode(kVK_F7), "f8": CGKeyCode(kVK_F8), "f9": CGKeyCode(kVK_F9), "f10": CGKeyCode(kVK_F10),
        "f11": CGKeyCode(kVK_F11), "f12": CGKeyCode(kVK_F12),
    ]

    /// Key that produces this character with the current keyboard layout (AZERTY…), without or with Shift.
    static func codeCaractere(_ c: Character) -> (CGKeyCode, Bool)? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        let cible = String(c)
        return data.withUnsafeBytes { brut -> (CGKeyCode, Bool)? in
            guard let layout = brut.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            for maj in [false, true] {
                for k in 0..<128 {
                    var etat: UInt32 = 0, n = 0
                    var buf = [UniChar](repeating: 0, count: 4)
                    let mod: UInt32 = maj ? UInt32(shiftKey >> 8) : 0
                    UCKeyTranslate(layout, UInt16(k), UInt16(kUCKeyActionDown), mod, UInt32(LMGetKbdType()),
                                   OptionBits(kUCKeyTranslateNoDeadKeysBit), &etat, 4, &n, &buf)
                    if n > 0, String(utf16CodeUnits: buf, count: n) == cible { return (CGKeyCode(k), maj) }
                }
            }
            return nil
        }
    }
}

/// Reads the Wacom settings (ExpressKeys and Touch Ring) of the connected tablet, reloaded when the file changes.
struct ReglagesWacom {
    struct Bouton { var fonction: Int; var frappe: String?; var modificateur: String?; var panneau: String? }
    struct ModeBague { var numero: Int; var nom: String; var plus: String; var moins: String }

    private let doc: XMLDocument
    private let tablette: XMLNode

    static let fichier = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Group Containers/EG27766DY7.com.wacom.WacomTabletDriver/Library/Preferences/com.wacom.wacomtablet.prefs")
    private static var cache: (date: Date, r: ReglagesWacom)?

    static func lire() -> ReglagesWacom? {
        let date = (try? FileManager.default.attributesOfItem(atPath: fichier.path)[.modificationDate] as? Date) ?? .distantPast
        if let c = cache, c.date == date { return c.r }
        guard let nom = TabletteOTD.nomTablette(), let doc = try? XMLDocument(contentsOf: fichier),
              let t = try? doc.nodes(forXPath: "//TabletArray/ArrayElement[TabletName='\(nom)']").first else { return nil }
        let r = ReglagesWacom(doc: doc, tablette: t)
        cache = (date, r)
        return r
    }

    private func texte(_ n: XMLNode, _ chemin: String) -> String? {
        guard let v = (try? n.nodes(forXPath: chemin))?.first?.stringValue, !v.isEmpty else { return nil }
        return v
    }

    /// Wacom application number (AppIDn) of the frontmost application: same path, otherwise same identifier,
    /// and only if the tablet has settings for it; otherwise 0 ("All applications").
    func applicationAuPremierPlan() -> Int? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return 0 }
        let chemin = app.bundleURL?.path, id = app.bundleIdentifier
        let avecReglages = Set(((try? tablette.nodes(forXPath: "TabletControlContainerArray/ArrayElement/ApplicationAssociated")) ?? [])
            .compactMap { $0.stringValue.flatMap(Int.init) })
        let apps = ((try? doc.nodes(forXPath: "//OSInterface/ApplicationMap/*")) ?? []).compactMap { n -> (Int, String?, String?)? in
            guard let nom = n.name, nom.hasPrefix("AppID"), let i = Int(nom.dropFirst(5)) else { return nil }
            return (i, texte(n, "ApplicationLongName"), texte(n, "ApplicationSecondaryId"))
        }.filter { avecReglages.contains($0.0) }
        if let a = apps.first(where: { $0.1 != nil && $0.1 == chemin }) { return a.0 }
        if let a = apps.first(where: { $0.2 != nil && $0.2 == id }) { return a.0 }
        return 0
    }

    private func conteneur(_ app: Int) -> XMLNode? {
        (try? tablette.nodes(forXPath: "TabletControlContainerArray/ArrayElement[ApplicationAssociated='\(app)']"))?.first
            ?? (try? tablette.nodes(forXPath: "TabletControlContainerArray/ArrayElement[ApplicationAssociated='0']"))?.first
    }

    func bouton(app: Int, n: Int) -> Bouton? {
        guard let c = conteneur(app),
              let b = (try? c.nodes(forXPath: "TabletControlsButtonsArray/ArrayElement[ButtonName='LeftButton\(n)']"))?.first,
              let f = texte(b, "ButtonFunction").flatMap(Int.init) else { return nil }
        return Bouton(fonction: f, frappe: texte(b, "Keystroke"), modificateur: texte(b, "Modifier"), panneau: texte(b, "Panel"))
    }

    /// Touch Ring modes that send a keystroke (the others are skipped by the center button).
    func modesBague(app: Int) -> [ModeBague] {
        guard let c = conteneur(app) else { return [] }
        return (1...4).compactMap { i in
            guard let m = (try? c.nodes(forXPath: "TouchRingSettings/TouchStripModes/mode\(i)"))?.first,
                  let plus = texte(m, "TouchStripKeystrokeIncrease"), let moins = texte(m, "TouchStripKeystrokeDecrease") else { return nil }
            return ModeBague(numero: i, nom: texte(m, "TouchStripKeystrokeName") ?? "mode \(i)", plus: plus, moins: moins)
        }
    }
}

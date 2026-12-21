// Restores everything after the "Dock at the bottom of the Mac" option: Edge back at its real position, OpenTabletDriver
// daemon stopped, Wacom driver relaunched if it was running before; and after "Hide the menu bar on the Edge"
// (BarreEdge.swift): the menu bar settings as they were, no display's bar forced drawn. Shared by the app (when quitting,
// when turning the option off, at launch if a pending state remains) and by the guardian (EdgeBarGuardian: the app
// crashed or was killed).
//
// What the app changes is recorded in ~/Library/Application Support/EdgeBar/etat.json BEFORE changing it,
// and erased once restored: as long as this file exists, there is something to restore.
import Foundation
import CoreGraphics

struct EtatModifie: Codable {
    /// Real (global) position of the Edge: the Edge is moved elsewhere for the session.
    var edgeReel: [Double]?
    /// Wacom LaunchAgents suspended by the app (.plist paths), to relaunch.
    var wacomSuspendus: [String]?
    /// OpenTabletDriver daemon launched by the app.
    var otdPid: Int32?
    /// The menu bar settings before "Hide the menu bar on the Edge" changed them, to put back.
    var barreAvant: ReglagesBarre?

    var vide: Bool { edgeReel == nil && (wacomSuspendus ?? []).isEmpty && otdPid == nil && barreAvant == nil }

    static let dossier = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/EdgeBar")
    static let fichier = dossier.appendingPathComponent("etat.json")

    static func lire() -> EtatModifie? {
        guard let d = try? Data(contentsOf: fichier) else { return nil }
        return try? JSONDecoder().decode(EtatModifie.self, from: d)
    }

    /// Updates the recorded state; erases the file when nothing is left to restore.
    static func modifier(_ f: (inout EtatModifie) -> Void) {
        var e = lire() ?? EtatModifie()
        f(&e)
        if e.vide { try? FileManager.default.removeItem(at: fichier); return }
        try? FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(e) { try? d.write(to: fichier, options: .atomic) }
    }
}

enum Restauration {
    /// Restores everything recorded, then erases the record. `journal` receives one line per action.
    static func remettre(journal: (String) -> Void) {
        guard let e = EtatModifie.lire() else { return }
        if let pid = e.otdPid { arreterOTD(pid: pid, journal: journal) }
        for p in e.wacomSuspendus ?? [] { relancerAgent(plist: p, journal: journal) }
        if let r = e.edgeReel, r.count == 2 { replacerEdge(CGPoint(x: r[0], y: r[1]), journal: journal) }
        if let b = e.barreAvant { BarreMenus.rendreTous(); BarreMenus.remettre(b, journal: journal) }
        desactiverDisposition()
        try? FileManager.default.removeItem(at: EtatModifie.fichier)
    }

    /// Stops the OpenTabletDriver daemon, only if this pid really belongs to it.
    static func arreterOTD(pid: Int32, journal: (String) -> Void) {
        guard chemin(pid: pid)?.contains("OpenTabletDriver") == true else { return }
        kill(pid, SIGTERM)
        for _ in 0..<20 where kill(pid, 0) == 0 { usleep(100_000) }
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        journal("OpenTabletDriver stopped (pid \(pid))")
    }

    static func relancerAgent(plist: String, journal: (String) -> Void) {
        let r = launchctl(["bootstrap", "gui/\(getuid())", plist])
        journal("Wacom relaunched: \((plist as NSString).lastPathComponent) (\(r == 0 ? "ok" : "code \(r)"))")
    }

    /// The Edge (EDID identity 0x0E58 / 0xED00) back at its real position, for the session.
    static func replacerEdge(_ p: CGPoint, journal: (String) -> Void) {
        var n: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &n) == .success, n > 0 else { return }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
        CGGetActiveDisplayList(n, &ids, &n)
        guard let id = ids.first(where: { CGDisplayVendorNumber($0) == 0x0E58 && CGDisplayModelNumber($0) == 0xED00 }),
              CGDisplayBounds(id).origin != p else { return }
        var c: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&c) == .success, let c else { return }
        CGConfigureDisplayOrigin(c, id, Int32(p.x.rounded()), Int32(p.y.rounded()))
        let r = CGCompleteDisplayConfiguration(c, .forSession)
        journal("Edge moved back to its position \(Int(p.x)), \(Int(p.y)) (\(r == .success ? "ok" : "code \(r.rawValue)"))")
    }

    /// The OpenTabletDriver module goes back to the original absolute-mode behavior.
    static func desactiverDisposition() {
        let f = EtatModifie.dossier.appendingPathComponent("disposition-stylet.json")
        if let d = try? JSONSerialization.data(withJSONObject: ["actif": false]) { try? d.write(to: f, options: .atomic) }
    }

    static func chemin(pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : nil
    }

    @discardableResult
    static func launchctl(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}

/// The menu bar auto-hide settings, as System Settings keeps them: the choice (com.apple.controlcenter
/// AutoHideMenuBarOption: 0 always, 2 in full screen only…; nil: never set), the global _HIHideMenuBar (nil: never set),
/// and the window server's own state.
struct ReglagesBarre: Codable, Equatable {
    var option: Int?
    var masquer: Bool?
    var serveur: Bool

    /// The user's choice hides the bar on the desktop ("Always" or "On Desktop Only"): no display reserves room for it.
    /// The preferences only: the window server's state may also follow a full-screen application.
    var cachee: Bool { option.map { $0 == 0 || $0 == 1 } ?? (masquer == true) }
}

/// The menu bar: the preferences System Settings writes, and the window server (SkyLight, private, looked up by name:
/// absent, nothing is done). Shared by the app and the guardian.
enum BarreMenus {
    private static let sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
    /// A window server function, by name (nil: not in this macOS).
    static func fonction<T>(_ nom: String, _ type: T.Type) -> T? { dlsym(sl, nom).map { unsafeBitCast($0, to: type) } }
    private static let connexionPrincipale = fonction("SLSMainConnectionID", (@convention(c) () -> Int32).self)
    private static let ecrireAuto = fonction("SLSSetMenuBarAutohideEnabled", (@convention(c) (Int32, Bool) -> Int32).self)
    private static let lireAuto = fonction("SLSGetMenuBarAutohideEnabled", (@convention(c) (Int32, UnsafeMutablePointer<UInt8>) -> Int32).self)
    /// Forces the menu bar drawn on a display (true), or back to normal (false). Kept by the window server after the
    /// process that set it has quit (until the next login); any process can clear it.
    private static let forcer = fonction("SLSSetMenuBarVisibilityOverrideOnDisplay", (@convention(c) (Int32, UInt32, Bool) -> Int32).self)
    private static let lireForce = fonction("SLSGetMenuBarVisibilityOverrideOnDisplay", (@convention(c) (Int32, UInt32) -> UInt8).self)
    private static let cc = "com.apple.controlcenter" as CFString
    private static let cleOption = "AutoHideMenuBarOption" as CFString, cleMasquer = "_HIHideMenuBar" as CFString

    /// What "Hide the menu bar on the Edge" applies: automatically hide and show the menu bar, always.
    static let masquee = ReglagesBarre(option: 0, masquer: true, serveur: true)

    /// The private calls are all there (this macOS).
    static var disponible: Bool {
        connexionPrincipale != nil && ecrireAuto != nil && lireAuto != nil && forcer != nil && lireForce != nil
    }

    /// This process's connection to the window server.
    static var connexion: Int32? { connexionPrincipale?() }

    static func lire() -> ReglagesBarre {
        CFPreferencesAppSynchronize(cc)
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        var a: UInt8 = 0   // one byte: read as a wider integer, its other bytes are garbage
        if let c = connexion, let l = lireAuto { _ = l(c, &a) }
        return ReglagesBarre(option: CFPreferencesCopyAppValue(cleOption, cc) as? Int,
                             masquer: CFPreferencesCopyAppValue(cleMasquer, kCFPreferencesAnyApplication) as? Bool, serveur: a == 1)
    }

    /// Applies settings at once, as System Settings does: the choice, the global key, the window server, then the
    /// notification applications listen to. A nil value removes the key (as it was before it was ever set).
    static func appliquer(_ r: ReglagesBarre) {
        CFPreferencesSetAppValue(cleOption, r.option.map { $0 as CFNumber }, cc)
        CFPreferencesAppSynchronize(cc)
        CFPreferencesSetAppValue(cleMasquer, r.masquer.map { $0 as CFBoolean }, kCFPreferencesAnyApplication)
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        if let c = connexion, let e = ecrireAuto { _ = e(c, r.serveur) }
        DistributedNotificationCenter.default().postNotificationName(NSNotification.Name("AppleInterfaceMenuBarHidingChangedNotification"),
                                                                     object: nil, userInfo: nil, deliverImmediately: true)
    }

    static func forcerVisible(_ ecran: CGDirectDisplayID, _ oui: Bool) {
        if let c = connexion, let f = forcer { _ = f(c, ecran, oui) }
    }

    /// The bar is forced drawn on this display (by any process).
    static func estForcee(_ ecran: CGDirectDisplayID) -> Bool {
        guard let c = connexion, let l = lireForce else { return false }
        return l(c, ecran) != 0
    }

    /// No display's bar forced any more.
    static func rendreTous() {
        var n: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &n) == .success, n > 0 else { return }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(n))
        guard CGGetOnlineDisplayList(n, &ids, &n) == .success else { return }
        ids.prefix(Int(n)).forEach { forcerVisible($0, false) }
    }

    /// Puts back the settings recorded before "Hide the menu bar on the Edge": only if the option's are still there; if
    /// the user chose others in System Settings since, theirs are kept.
    static func remettre(_ avant: ReglagesBarre, journal: (String) -> Void) {
        let maintenant = lire()
        guard maintenant.option == masquee.option && maintenant.masquer == masquee.masquer else {
            journal("menu bar settings changed in System Settings meanwhile: kept as they are")
            return
        }
        appliquer(avant)
        journal("menu bar settings put back (auto-hide choice \(avant.option.map(String.init) ?? "never set"))")
    }
}

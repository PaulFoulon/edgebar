// Restores everything after the "Dock at the bottom of the Mac" option: Edge back at its real position, OpenTabletDriver
// daemon stopped, Wacom driver relaunched if it was running before. Shared by the app (when quitting, when turning the
// option off, at launch if a pending state remains) and by the guardian (EdgeBarGuardian: the app crashed or was killed).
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

    var vide: Bool { edgeReel == nil && (wacomSuspendus ?? []).isEmpty && otdPid == nil }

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

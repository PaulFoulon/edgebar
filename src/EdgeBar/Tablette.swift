// Wacom tablet with the "Dock at the bottom of the Mac" option: the Wacom driver maps the tablet to the macOS
// arrangement, where the Edge is parked in a corner (it would end up at the bottom right of the tablet). When the option
// is on AND a Wacom tablet is connected AND OpenTabletDriver is available, the app:
//   1. records then suspends, for the session, the running Wacom LaunchAgents (`launchctl bootout`, nothing is uninstalled);
//   2. installs and selects the "Edge below the Mac" module (otd-edge), then starts the OpenTabletDriver driver.
// Otherwise (option off, tablet unplugged, app quit, OpenTabletDriver stopped): OpenTabletDriver is stopped and Wacom
// is restarted exactly as before (`launchctl bootstrap` of the same .plist files). If the app crashes, the
// watchdog (EdgeBarGuardian) performs the same restore (Restauration.swift).
import AppKit
import IOKit

final class TabletteOTD {
    static let shared = TabletteOTD()
    private(set) var enMarche = false
    private var voulu = false
    private var daemon: Process?
    private var port: IONotificationPortRef?
    private var iterateurs: [io_iterator_t] = []
    private var evaluationPrevue: DispatchWorkItem?
    private var plantages: [Date] = []

    static let fabricantWacom = 0x056A
    static let cheminModuleOTD = "EdgeBar.OTD.EdgeSousLeMac"

    func activer(_ on: Bool) {
        guard on != voulu else { return }
        voulu = on
        surveiller()   // always: the status line follows the tablet being plugged in, whether the option is on or not
        evaluer()
    }

    /// Called (main thread) when the active driver or the tablet changes: status line in the UI.
    var changement: (() -> Void)?
    private func notifier() { changement?() }

    /// "Driver: OpenTabletDriver · Intuos Pro L", "Driver: Wacom · …", "No Wacom tablet connected".
    var etatTexte: String {
        guard Self.tablettePresente else { return "No Wacom tablet connected" }
        let nom = Self.nomTablette().map { " · \($0)" } ?? ""
        if enMarche { return daemon != nil ? "Driver: OpenTabletDriver\(nom)" : "Driver: OpenTabletDriver (starting…)\(nom)" }
        return "Driver: Wacom\(nom)"
    }

    // MARK: Tablet connection (without opening the device: the driver must have it to itself)

    private func surveiller() {
        guard port == nil, let p = IONotificationPortCreate(kIOMainPortDefault) else { return }
        port = p
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(p).takeUnretainedValue(), .defaultMode)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            let dict = Self.correspondanceWacom
            var it: io_iterator_t = 0
            IOServiceAddMatchingNotification(p, type, dict, { ctx, it in
                TabletteOTD.vider(it)
                guard let ctx else { return }
                Unmanaged<TabletteOTD>.fromOpaque(ctx).takeUnretainedValue().prevoirEvaluation()
            }, ctx, &it)
            Self.vider(it)   // arms the notification
            iterateurs.append(it)
        }
    }

    private static func vider(_ it: io_iterator_t) {
        while case let s = IOIteratorNext(it), s != 0 { IOObjectRelease(s) }
    }

    /// Wacom USB device. The property must go through IOPropertyMatch: placed directly in the dictionary,
    /// macOS 26 finds no device.
    static var correspondanceWacom: CFDictionary {
        ["IOProviderClass": "IOUSBHostDevice", "IOPropertyMatch": ["idVendor": fabricantWacom]] as NSDictionary
    }

    static var tablettePresente: Bool {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, correspondanceWacom, &it) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(it) }
        let s = IOIteratorNext(it)
        if s != 0 { IOObjectRelease(s); return true }
        return false
    }

    private func prevoirEvaluation() {
        evaluationPrevue?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.evaluer() }
        evaluationPrevue = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: w)   // let the tablet finish announcing itself
    }

    private func evaluer() {
        let doit = voulu && Self.tablettePresente && Self.appOTD() != nil
        if doit && !enMarche { demarrer() } else if !doit && enMarche { arreter() }
        notifier()
    }

    // MARK: Wacom ↔ OpenTabletDriver switch

    private func demarrer() {
        guard let app = Self.appOTD() else { return }
        enMarche = true
        installerModule()
        let reglagesPrets = choisirModule()

        // Wacom: recorded BEFORE being suspended, so the watchdog can restart it no matter what.
        let agents = Self.agentsWacomEnMarche()
        EtatModifie.modifier { e in e.wacomSuspendus = Array(Set((e.wacomSuspendus ?? []) + agents.map(\.plist))) }
        for a in agents { Restauration.launchctl(["bootout", "gui/\(getuid())/\(a.label)"]) }
        let aides = NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier?.hasPrefix("com.wacom.") == true }
        aides.forEach { $0.terminate() }
        // The Wacom touch driver does not always respond to the quit request.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { aides.filter { !$0.isTerminated }.forEach { $0.forceTerminate() } }
        journal("Wacom suspended (\(agents.map(\.label).joined(separator: ", ")))")

        // Another OpenTabletDriver already running (UI, other driver): it would grab the tablet.
        Self.arreterAutresOTD()
        Gardien.assurer()
        WacomTouches.shared.activer(true)
        // Wacom releases the tablet: macOS announces it again. OpenTabletDriver 0.6.8.1 crashes if it receives these
        // announcements mid-detection (known bug, OpenTabletDriver#5028): it is started once the tablet is re-announced.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.enMarche, self.daemon == nil else { return }
            self.lancerDaemon(app)
        }
        // First OpenTabletDriver launch: its settings did not exist yet → select the module, then restart.
        if !reglagesPrets {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let self, self.enMarche, self.choisirModule() else { return }
                self.relancerDaemon(app)
            }
        }
    }

    func arreter() {
        enMarche = false
        WacomTouches.shared.activer(false)
        if let p = daemon { daemon = nil; p.terminationHandler = nil; Restauration.arreterOTD(pid: p.processIdentifier, journal: journal) }
        for plist in EtatModifie.lire()?.wacomSuspendus ?? [] { Restauration.relancerAgent(plist: plist, journal: journal) }
        EtatModifie.modifier { $0.otdPid = nil; $0.wacomSuspendus = nil }
        notifier()
    }

    private func lancerDaemon(_ app: URL) {
        let p = Process()
        p.executableURL = app.appendingPathComponent("Contents/MacOS/OpenTabletDriver.Daemon")
        let log = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/EdgeBar-OTD.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        if let h = try? FileHandle(forWritingTo: log) { p.standardOutput = h; p.standardError = h }
        // OpenTabletDriver stops on its own (crash, e.g. OpenTabletDriver#5028 when USB devices are
        // re-announced): restarted immediately, Wacom staying suspended. After 3 crashes within 2 minutes, back to Wacom so
        // the tablet is not left without a driver.
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self, self.daemon === p else { return }
                self.daemon = nil
                self.plantages = self.plantages.filter { $0.timeIntervalSinceNow > -120 } + [Date()]
                if self.enMarche && self.plantages.count < 3 {
                    self.journal("OpenTabletDriver stopped (code \(proc.terminationStatus)): restarted (\(self.plantages.count)/3)")
                    self.lancerDaemon(app)
                } else {
                    self.journal("OpenTabletDriver stopped (code \(proc.terminationStatus)): back to Wacom")
                    self.arreter()
                }
            }
        }
        do {
            try p.run()
            daemon = p
            EtatModifie.modifier { $0.otdPid = p.processIdentifier }
            journal("OpenTabletDriver started (pid \(p.processIdentifier))")
            notifier()
        } catch {
            journal("OpenTabletDriver could not be started: \(error); back to Wacom")
            arreter()
        }
    }

    private func relancerDaemon(_ app: URL) {
        if let p = daemon { daemon = nil; p.terminationHandler = nil; Restauration.arreterOTD(pid: p.processIdentifier, journal: journal) }
        lancerDaemon(app)
    }

    // MARK: OpenTabletDriver: location, module, settings

    /// OpenTabletDriver.app: the one bundled in the app (Contents/Helpers, see .github/build.sh); otherwise, the "otdApp" setting
    /// (development).
    static func appOTD() -> URL? {
        var candidats = [Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/OpenTabletDriver.app")]
        if let p = UserDefaults.standard.string(forKey: "otdApp") { candidats.append(URL(fileURLWithPath: p)) }
        return candidats.first {
            FileManager.default.isExecutableFile(atPath: $0.appendingPathComponent("Contents/MacOS/OpenTabletDriver.Daemon").path)
        }
    }

    private static var dossierOTD: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/OpenTabletDriver")
    }

    /// Copies the module shipped with the app into OpenTabletDriver's plugins if it is missing or has changed.
    private func installerModule() {
        guard let src = Bundle.main.url(forResource: "EdgeSousLeMac", withExtension: "dll") else {
            journal("module EdgeSousLeMac.dll missing from the app (see .github/build.sh)"); return
        }
        let dest = Self.dossierOTD.appendingPathComponent("Plugins/EdgeBar/EdgeSousLeMac.dll")
        if FileManager.default.contentsEqual(atPath: src.path, andPath: dest.path) { return }
        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.copyItem(at: src, to: dest); journal("module installed in OpenTabletDriver") }
        catch { journal("could not install the module: \(error)") }
    }

    /// Selects the module as the output mode of every profile. False if the settings do not exist yet.
    @discardableResult
    private func choisirModule() -> Bool {
        let f = Self.dossierOTD.appendingPathComponent("settings.json")
        guard let d = try? Data(contentsOf: f),
              var s = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              var profils = s["Profiles"] as? [[String: Any]] else { return false }
        var change = false
        let wacom = Self.reglagesStyletWacom()
        for i in profils.indices {
            var o = profils[i]["OutputMode"] as? [String: Any] ?? [:]
            if o["Path"] as? String != Self.cheminModuleOTD {
                o["Path"] = Self.cheminModuleOTD; o["Enable"] = true
                profils[i]["OutputMode"] = o; change = true
            }
            // Same buttons and thresholds as in the Wacom settings (re-applied on every pass, if they changed).
            if let w = wacom, var b = profils[i]["Bindings"] as? [String: Any] {
                let avant = NSDictionary(dictionary: b)
                if let t = w.seuilPointe { b["TipActivationThreshold"] = t }
                // Tip: click, except while panning (touching down with the tip scrolls without clicking, like Wacom).
                b["TipButton"] = ["Path": "EdgeBar.OTD.PointeBinding", "Settings": [], "Enable": true] as [String: Any]
                if let t = w.seuilGomme { b["EraserActivationThreshold"] = t }
                var boutons = b["PenButtons"] as? [Any] ?? []
                while boutons.count < 2 { boutons.append(NSNull()) }
                for (k, action) in [w.boutonBas, w.boutonHaut].enumerated() {
                    if let a = action { boutons[k] = Self.liaisonOTD(a) }
                }
                b["PenButtons"] = boutons
                // ExpressKeys (1 to 8) and Touch Ring: the app applies the Wacom setting of the frontmost application.
                b["AuxButtons"] = (1...8).map { ["Path": "EdgeBar.OTD.ToucheWacomBinding",
                                                 "Settings": [["Property": "Touche", "Value": $0]], "Enable": true] as [String: Any] }
                if var roues = b["WheelBindings"] as? [[String: Any]], !roues.isEmpty {
                    roues[0]["WheelButtons"] = [["Path": "EdgeBar.OTD.ToucheWacomBinding",
                                                 "Settings": [["Property": "Touche", "Value": 9]], "Enable": true] as [String: Any]]
                    roues[0]["ClockwiseRotation"] = ["Path": "EdgeBar.OTD.BagueWacomBinding",
                                                     "Settings": [["Property": "Sens", "Value": "horaire"]], "Enable": true] as [String: Any]
                    roues[0]["CounterClockwiseRotation"] = ["Path": "EdgeBar.OTD.BagueWacomBinding",
                                                            "Settings": [["Property": "Sens", "Value": "antihoraire"]], "Enable": true] as [String: Any]
                    b["WheelBindings"] = roues
                }
                if !avant.isEqual(to: b) { profils[i]["Bindings"] = b; change = true }
            }
        }
        if let w = wacom { journal("buttons taken from Wacom: lower \(w.boutonBas ?? "—"), upper \(w.boutonHaut ?? "—"), tip threshold \(w.seuilPointe.map { String(format: "%.1f %%", $0) } ?? "—")") }
        if change {
            s["Profiles"] = profils
            if let out = try? JSONSerialization.data(withJSONObject: s, options: [.prettyPrinted]) { try? out.write(to: f, options: .atomic) }
            journal("module selected in OpenTabletDriver settings")
        }
        return true
    }

    /// OpenTabletDriver drivers or UIs already running (process list read directly: no `ps`, whose full
    /// output pipe blocked the app).
    private static func arreterAutresOTD() {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return }
        var pids = [pid_t](repeating: 0, count: Int(n) + 64)
        let m = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        for pid in pids.prefix(Int(max(m, 0))) where pid > 0 && pid != getpid() {
            if let c = Restauration.chemin(pid: pid), c.contains("/OpenTabletDriver.") {
                Restauration.arreterOTD(pid: pid) { _ in }
            }
        }
    }

    // MARK: Wacom pen settings

    /// Pen tip, eraser and buttons as set in Wacom for the connected tablet (first pen of the
    /// tablet, "All applications" settings). Actions: "Left", "Right", "Middle" (clicks) or "Defilement" (scrolling).
    struct ReglagesStylet { var seuilPointe, seuilGomme: Double?; var boutonBas, boutonHaut: String? }

    static func reglagesStyletWacom() -> ReglagesStylet? {
        let f = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Group Containers/EG27766DY7.com.wacom.WacomTabletDriver/Library/Preferences/com.wacom.wacomtablet.prefs")
        guard let nom = nomTablette(), let doc = try? XMLDocument(contentsOf: f),
              let stylet = try? doc.nodes(forXPath: "//TabletArray/ArrayElement[TabletName='\(nom)']/TabletTransducerArray/ArrayElement").first
        else { return nil }
        func texte(_ chemin: String) -> String? { (try? stylet.nodes(forXPath: chemin))?.first?.stringValue }
        func seuil(_ bloc: String) -> Double? {
            guard let s = texte("\(bloc)/LowerPressureThreshold").flatMap(Double.init),
                  let r = texte("\(bloc)/PressureResolution").flatMap(Double.init), r > 0 else { return nil }
            return (s / r * 1000).rounded() / 10   // in %, like OpenTabletDriver
        }
        func action(_ bloc: String) -> String? {
            // Wacom codes found in these settings: 1 click, 3 right click, 33 pan/scroll; otherwise the usage.
            switch texte("\(bloc)/ButtonFunction").flatMap(Int.init) {
            case 1: return "Left"
            case 3: return "Right"
            case 33: return "Defilement"
            default:
                let u = ((try? stylet.nodes(forXPath: "\(bloc)/Usage/*")) ?? []).compactMap(\.name)
                if u.contains("ELeftClick") { return "Left" }
                if u.contains("ERightClick") { return "Right" }
                if u.contains("EMiddleClick") { return "Middle" }
                if u.contains("EButtonPanning") { return "Defilement" }
                return nil   // other Wacom function (keystroke…): OpenTabletDriver binding left as is
            }
        }
        return ReglagesStylet(seuilPointe: seuil("TransducerTipButtonSettings"), seuilGomme: seuil("TransducerEraserSettings"),
                              boutonBas: action("TransducerLowerButtonSettings"), boutonHaut: action("TransducerUpperButtonSettings"))
    }

    /// Tablet name in the Wacom settings: USB name without "Wacom" ("Intuos Pro L").
    static func nomTablette() -> String? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, correspondanceWacom, &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        let s = IOIteratorNext(it)
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        guard let n = IORegistryEntryCreateCFProperty(s, "USB Product Name" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String else { return nil }
        return n.replacingOccurrences(of: "Wacom ", with: "")
    }

    static func liaisonOTD(_ action: String) -> [String: Any] {
        if action == "Defilement" {
            return ["Path": "EdgeBar.OTD.DefilementBinding", "Settings": [], "Enable": true]
        }
        return ["Path": "OpenTabletDriver.Desktop.Binding.MouseBinding",
                "Settings": [["Property": "Button", "Value": action]], "Enable": true]
    }

    // MARK: Wacom

    /// Wacom LaunchAgents from /Library/LaunchAgents running in the session (excluding updaters).
    static func agentsWacomEnMarche() -> [(label: String, plist: String)] {
        let dossier = "/Library/LaunchAgents"
        let noms = (try? FileManager.default.contentsOfDirectory(atPath: dossier)) ?? []
        return noms.filter { $0.hasPrefix("com.wacom.") && $0.hasSuffix(".plist") && !$0.contains("Update") }.compactMap { nom in
            let chemin = dossier + "/" + nom
            guard let d = NSDictionary(contentsOfFile: chemin), let label = d["Label"] as? String,
                  Restauration.launchctl(["print", "gui/\(getuid())/\(label)"]) == 0 else { return nil }
            return (label, chemin)
        }
    }

    private func journal(_ s: String) { Journal.ecrire("tablet: " + s) }
}

/// The watchdog (EdgeBarGuardian, inside the app) monitors the app and restores everything if it exits without doing so.
enum Gardien {
    private static var processus: Process?

    static func assurer() {
        if let p = processus, p.isRunning { return }
        guard let exe = Bundle.main.url(forAuxiliaryExecutable: "EdgeBarGuardian") else {
            Journal.ecrire("watchdog missing from the app"); return
        }
        let p = Process()
        p.executableURL = exe
        p.arguments = [String(getpid())]
        do { try p.run(); processus = p; Journal.ecrire("watchdog started (pid \(p.processIdentifier))") }
        catch { Journal.ecrire("watchdog could not be started: \(error)") }
    }
}

/// Shared log: ~/Library/Logs/EdgeBar-DockPont.log
enum Journal {
    static func ecrire(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let ligne = "\(f.string(from: Date())) \(s)\n"
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/EdgeBar-DockPont.log")
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(ligne.utf8)); try? h.close() }
        else { try? Data(ligne.utf8).write(to: url) }
    }
}

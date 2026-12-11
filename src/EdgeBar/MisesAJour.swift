// Updates with Sparkle, in release builds (the app downloaded from the GitHub releases), with EdgeBar's own interface:
//   - a button always visible at the right of the window's title bar: it turns while EdgeBar looks for a new version;
//     "Up to date" shows for a moment if there is none;
//   - a new version: a popup asks whether to update; once accepted, a thin green line, without border or track, fills
//     along the very bottom of the window (and of the menu bar icon) while it downloads; when it is full, EdgeBar quits
//     and comes back updated;
//   - outside the window: "Check for Updates…" in the menu bar icon's menu, with a small bubble under the icon.
//
// The app reads the update feed named in Info.plist (SUFeedURL: appcast.xml of the latest GitHub release), once a day
// and on demand. Sparkle checks every update against the public key in Info.plist (SUPublicEDKey) before installing it.
// Releases are all signed with the same EdgeBar certificate, so macOS keeps the Accessibility permission.
//
// A local build (.github/build.sh without EDGEBAR_VERSION) has no SUFeedURL: no updater, the app never goes on the network,
// and the button only says "Local build".
import AppKit
import Combine
import Sparkle
import SwiftUI

final class MisesAJour: NSObject, ObservableObject {
    static let shared = MisesAJour()

    enum Etat: Equatable {
        case repos                     // nothing in progress
        case recherche                 // looking for a new version: the button turns
        case aJour                     // no newer version (shown for a moment)
        case echec                     // the check or the download failed (shown for a moment)
        case local                     // local build, no updates (shown for a moment)
        case telechargement(Double)    // 0…1: the green line
    }
    @Published private(set) var etat: Etat = .repos {
        didSet { if etat == .repos || progression != nil { BulleMenu.fermer() } }   // the bubble is for checks only
    }

    private var updater: SPUUpdater?
    private var depuisMenu = false
    private var debutRecherche = Date.distantPast
    private var attendu: UInt64 = 0
    private var recu: UInt64 = 0
    private var finEtat: DispatchWorkItem?
    private var essai = false          // test: a pretend new version
    private var reponseAuto = false    // test: the popup answers "Update" on its own

    /// Release build: the updater runs.
    var actives: Bool { updater != nil }
    /// Local build (no update feed): no updates at all.
    let versionLocale = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") == nil
    /// Opened straight from the Downloads folder: macOS runs the app from a read-only copy ("App Translocation"), which
    /// an update cannot replace. The app must first be moved to the Applications folder.
    let aDeplacer = Bundle.main.bundlePath.contains("/AppTranslocation/")
    var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
    var progression: Double? { if case .telechargement(let p) = etat { return p }; return nil }
    var tourne: Bool { etat == .recherche || progression != nil }

    func demarrer() {
        guard updater == nil, !versionLocale, !aDeplacer else { return }   // no check that could not be installed
        let u = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        do { try u.start(); updater = u } catch { NSLog("EdgeBar: the updater did not start: \(error)") }
    }

    /// Window button, or menu item (`depuisMenu`: the answer then shows in a bubble under the menu bar icon when the
    /// window is not open).
    func verifier(depuisMenu: Bool = false) {
        guard !tourne else { return }
        self.depuisMenu = depuisMenu
        commencerRecherche()
        if essai { essaiRecherche(); return }
        if aDeplacer { apresRecherche { self.etat = .repos; self.depuisMenu = false; self.demanderDeplacement() }; return }
        guard let u = updater else { apresRecherche { self.montrer(self.versionLocale ? .local : .echec) }; return }
        guard u.canCheckForUpdates else { apresRecherche { self.etat = .repos; self.depuisMenu = false }; return }
        u.checkForUpdates()
    }

    func elementMenu() -> NSMenuItem {
        let e = NSMenuItem(title: "Check for Updates…", action: #selector(verifierDepuisMenu), keyEquivalent: "")
        e.target = self
        return e
    }
    @objc private func verifierDepuisMenu() { verifier(depuisMenu: true) }

    // MARK: States

    private func commencerRecherche() {
        finEtat?.cancel()
        debutRecherche = Date()
        etat = .recherche
        if bulleVisible { BulleMenu.montrer() }
    }

    /// The button turns for at least 0.8 s, so that a quick answer is still seen as a search.
    private func apresRecherche(_ suite: @escaping () -> Void) {
        let reste = 0.8 - Date().timeIntervalSince(debutRecherche)
        if reste > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + reste, execute: suite) } else { suite() }
    }

    /// A result shown for a moment, then back to rest.
    private func montrer(_ e: Etat) {
        finEtat?.cancel()
        etat = e
        if bulleVisible { BulleMenu.montrer() }
        depuisMenu = false
        let fin = DispatchWorkItem { [weak self] in
            guard let self, self.etat == e else { return }
            self.etat = .repos
            BulleMenu.fermer()
        }
        finEtat = fin
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: fin)
    }

    private var bulleVisible: Bool { depuisMenu && FenetreEdge.shared.window?.isVisible != true }

    private func avancer(_ p: Double) {
        let avant = progression ?? -1
        let n = max(min(p, 1), avant, 0)
        if n - avant >= 0.004 || n == 1 { etat = .telechargement(n) }   // no redraw for each network packet
    }

    /// The popup: in the window as a sheet if it is open, otherwise on its own.
    private func demander(nouvelle: String, fin: @escaping (Bool) -> Void) {
        BulleMenu.fermer()
        let a = NSAlert()
        a.messageText = "EdgeBar \(nouvelle) is available"
        a.informativeText = "You have version \(version). EdgeBar restarts on its own once the update is installed."
        a.addButton(withTitle: "Update")
        a.addButton(withTitle: "Later")
        if let w = FenetreEdge.shared.window, w.isVisible, w.attachedSheet == nil {
            if reponseAuto { repondreSeul { w.endSheet(a.window, returnCode: .alertFirstButtonReturn) } }
            a.beginSheetModal(for: w) { fin($0 == .alertFirstButtonReturn) }
        } else {
            NSApp.activate(ignoringOtherApps: true)
            if reponseAuto { repondreSeul { NSApp.stopModal(withCode: .alertFirstButtonReturn) } }
            let r = a.runModal()
            a.window.orderOut(nil)
            fin(r == .alertFirstButtonReturn)
        }
    }

    /// Running from the Downloads folder: says how to get updates.
    private func demanderDeplacement() {
        BulleMenu.fermer()
        let a = NSAlert()
        a.messageText = "Move EdgeBar to Applications"
        a.informativeText = "EdgeBar can only update itself from the Applications folder. Quit EdgeBar, drag it from "
            + "your Downloads folder to Applications, then open it again."
        a.addButton(withTitle: "Open Downloads Folder")
        a.addButton(withTitle: "Later")
        // Finder opens the folder: the app itself reads nothing in it (no macOS permission needed)
        let fin: (NSApplication.ModalResponse) -> Void = { r in
            guard r == .alertFirstButtonReturn,
                  let d = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
            NSWorkspace.shared.open(d)
        }
        if let w = FenetreEdge.shared.window, w.isVisible, w.attachedSheet == nil {
            a.beginSheetModal(for: w, completionHandler: fin)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            fin(a.runModal())
        }
    }

    // MARK: Tests ("--essai-maj [menu | sparkle]")

    enum Essai { case fenetre, menu, sparkle }

    /// Plays the path on its own 2 s after launch, the popup answering "Update" after 2.5 s. `fenetre` and `menu`: a
    /// pretend new version, from the window or from the menu bar icon with the window closed; nothing is downloaded or
    /// installed, the line ends on "Up to date". `sparkle`: a real check of the update feed, then a real download and
    /// installation if there is a newer version.
    func lancerEssai(_ e: Essai) {
        essai = e != .sparkle
        reponseAuto = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.verifier(depuisMenu: e == .menu) }
    }

    /// Test only: answers the popup after 2.5 s (also inside the popup's modal loop).
    private func repondreSeul(_ reponse: @escaping () -> Void) {
        RunLoop.main.add(Timer(timeInterval: 2.5, repeats: false) { _ in reponse() }, forMode: .common)
    }

    private func essaiRecherche() {
        apresRecherche {
            self.depuisMenu = false
            self.etat = .repos
            self.demander(nouvelle: "\(self.version) (test)") { oui in
                guard oui else { return }
                self.etat = .telechargement(0)
                Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { t in
                    self.avancer((self.progression ?? 0) + 0.01)
                    guard self.progression == 1 else { return }
                    t.invalidate()
                    // a test never restarts: it ends on "Up to date"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.montrer(.aJour) }
                }
            }
        }
    }
}

// MARK: - Sparkle's questions and progress, shown by EdgeBar

extension MisesAJour: SPUUserDriver {
    /// The daily check (SUEnableAutomaticChecks in Info.plist): never asked, the system profile is never sent.
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        if etat != .recherche { commencerRecherche() }
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        apresRecherche {
            self.depuisMenu = false
            self.etat = .repos
            self.demander(nouvelle: appcastItem.displayVersionString) { reply($0 ? .install : .dismiss) }
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        apresRecherche { self.montrer(.aJour) }
        acknowledgement()
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        NSLog("EdgeBar update: \(error.localizedDescription)")
        apresRecherche { self.montrer(.echec) }
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        attendu = 0; recu = 0
        etat = .telechargement(0)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        attendu = expectedContentLength
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        recu += length
        if attendu > 0 { avancer(0.85 * min(1, Double(recu) / Double(attendu))) }
    }

    func showDownloadDidStartExtractingUpdate() { avancer(0.85) }

    func showExtractionReceivedProgress(_ progress: Double) { avancer(0.85 + 0.15 * progress) }

    /// The line is full: shown a moment, then EdgeBar quits and comes back updated (not while a chip of the Edge is
    /// being read or written: see shouldPostponeRelaunchForUpdate below).
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        avancer(1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { reply(.install) }
    }

    /// If quitting was refused (a chip of the Edge started being read or written in the meantime), quitting is tried
    /// again once it is done.
    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {
        avancer(1)
        if !applicationTerminated { attendre(retryTerminatingApplication) }
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func showUpdateInFocus() { NSApp.activate(ignoringOtherApps: true) }

    func dismissUpdateInstallation() {
        if etat == .recherche || progression != nil { etat = .repos }
    }
}

// MARK: - Never while the screen's chips are being read or written

extension MisesAJour: SPUUpdaterDelegate {
    /// The relaunch that installs an update waits until no chip of the Edge is being read or written: quitting then
    /// could leave the display chip without a valid image.
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard Self.puceOccupee else { return false }
        attendre(installHandler)
        return true
    }

    private func attendre(_ suite: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if Self.puceOccupee { self?.attendre(suite) } else { suite() }
        }
    }

    /// A chip of the Edge is being read or written (display chip, microcontroller or touch panel).
    static var puceOccupee: Bool {
        let logo = BootLogoModel.shared
        return EdgeFlasher.ecritureEnCours || CorrectifFlouModel.shared.enCours || DalleModel.ecritureEnCours
            || TouchFlasher.ecritureEnCours || logo.ecritureActive || logo.progressionBase != nil
            || logo.lecture == .enCours
    }
}

// MARK: - Window: the button in the title bar, the green line along the bottom

/// Always visible at the right of the title bar: turns while looking for a new version or downloading it.
struct BoutonMiseAJour: View {
    @ObservedObject var maj = MisesAJour.shared

    var body: some View {
        Button { maj.verifier() } label: {
            HStack(spacing: 5) {
                if let t = texte { Text(t).font(.system(size: 11)).foregroundStyle(.secondary).transition(.opacity) }
                IconeMiseAJour(etat: maj.etat)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(maj.versionLocale ? "Local build: no updates" : "EdgeBar \(maj.version): check for updates")
        .animation(.easeOut(duration: 0.2), value: maj.etat)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .padding(.trailing, 12)
    }

    var texte: String? {
        switch maj.etat {
        case .aJour: return "Up to date"
        case .echec: return "Could not check"
        case .local: return "Local build"
        default: return nil
        }
    }
}

/// The two turning arrows, or the result of a check.
struct IconeMiseAJour: View {
    let etat: MisesAJour.Etat

    var body: some View {
        switch etat {
        case .aJour: Image(systemName: "checkmark").foregroundStyle(.green)
        case .echec: Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
        default:
            let tourne = etat != .repos && etat != .local
            TimelineView(.animation(minimumInterval: nil, paused: !tourne)) { ctx in
                Image(systemName: "arrow.triangle.2.circlepath")
                    .rotationEffect(.degrees(tourne ? ctx.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: 1.2) / 1.2 * 360 : 0))
            }
            .foregroundStyle(.secondary)
        }
    }
}

/// The thin green line along the very bottom of the window while an update downloads: no border, no track.
final class BarreMiseAJour: NSView {
    static let hauteur: CGFloat = 3
    private let remplissage = CALayer()
    private var abonnement: AnyCancellable?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(remplissage)
        isHidden = true
        abonnement = MisesAJour.shared.$etat.receive(on: RunLoop.main).sink { [weak self] e in self?.afficher(e) }
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }   // never in the way of a click
    override func layout() { super.layout(); afficher(MisesAJour.shared.etat) }

    private func afficher(_ e: MisesAJour.Etat) {
        guard case .telechargement(let p) = e else { isHidden = true; remplissage.frame.size.width = 0; return }
        isHidden = false
        remplissage.backgroundColor = NSColor.systemGreen.cgColor
        remplissage.frame = NSRect(x: 0, y: 0, width: bounds.width * p, height: bounds.height)
    }
}

// MARK: - Menu bar: a bubble under the icon

/// Search and result of a check started from the menu bar icon's menu, when the window is not open.
enum BulleMenu {
    private static var bulle: NSPopover?

    static func montrer() {
        guard bulle?.isShown != true, let b = (NSApp.delegate as? AppDelegate)?.item.button else { return }
        let p = NSPopover()
        p.behavior = .transient
        let h = NSHostingController(rootView: VueBulle())
        h.view.frame.size = NSSize(width: 250, height: 36)
        p.contentViewController = h
        p.contentSize = NSSize(width: 250, height: 36)
        p.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        bulle = p
    }

    static func fermer() {
        bulle?.close()
        bulle = nil
    }
}

private struct VueBulle: View {
    @ObservedObject var maj = MisesAJour.shared

    var body: some View {
        HStack(spacing: 8) {
            IconeMiseAJour(etat: maj.etat)
            Text(texte).font(.system(size: 12))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.2), value: maj.etat)
    }

    var texte: String {
        switch maj.etat {
        case .aJour: return "EdgeBar \(maj.version) is up to date"
        case .echec: return "Could not check for updates"
        case .local: return "Local build: no updates"
        default: return "Checking for updates…"
        }
    }
}

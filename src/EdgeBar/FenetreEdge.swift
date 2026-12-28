// The EdgeBar window, opened by a click on the menu bar icon: a device page, as in System Settings.
// At the top, a drawing of the Edge (it shows the logo in the Edge, or the chosen logo on the Boot logo page), its
// name and its connection. Below, one group per chip of the display, with the chip's firmware version facing its name,
// and the Mac settings (no chip involved).
// Image (brightness, backlight, contrast, sharpness, colors, presets), Boot logo, Sharp picture and Firmware open a page in the
// window. Firmware installations and reset open as sheets of this window: there is only ever one window.
// While the window is open, EdgeBar shows in the Dock and in Cmd-Tab; once closed, it is a menu bar icon again.
// Moving between pages is one animation for the whole window (Navigation.aller): header, Edge, texts and content
// move together, and the window's height follows its content (FenetreEdge.ajusterHauteur).
import AppKit
import SwiftUI

/// Page shown in the EdgeBar window.
enum PageFiche { case accueil, image, logo, nettete, firmware }

final class Navigation: ObservableObject {
    static let shared = Navigation()
    @Published var page: PageFiche = .accueil {
        didSet {
            guard page != oldValue else { return }
            if oldValue == .nettete { quitterNettete() }
            if page == .nettete { entrerNettete() }
        }
    }
    /// Sharp picture page: its dialog lives as long as the page is shown.
    @Published private(set) var nettete: NetteteDialogue?

    /// Page change asked from the window. Animated as a whole: the Edge changes size while the header, the texts and
    /// the content follow it (animating the Edge alone left them jumping to their new places under it).
    func aller(_ p: PageFiche) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.9)) { page = p }
    }

    private func entrerNettete() {
        let d = NetteteDialogue()
        let c = CorrectifFlouModel.shared
        c.actualiser()
        if c.enCours { d.phase = .operation }
        d.fermer = { [weak self] in self?.aller(.accueil) }
        nettete = d
        // one step: the test pattern is on the Edge as soon as the page opens (the window stays the key window)
        if d.phase == .test, CorrectifFlou.edidRecu() != nil { MotifDamier.shared.ouvrir(cle: false) }
    }

    /// Leaving the page (or closing the window): test pattern hidden, preview turned off.
    private func quitterNettete() {
        MotifDamier.shared.fermer()
        CorrectifFlouModel.shared.arreterApercu()
        nettete = nil
    }
}

final class FenetreEdge: NSObject, NSWindowDelegate {
    static let shared = FenetreEdge()
    private(set) var window: NSWindow?
    private var hote: NSHostingController<FicheView>?
    /// Set by the AppDelegate at launch.
    var model: Model!
    /// Run each time the window is shown: connection, icon and display values read again.
    var avantAffichage: () -> Void = {}

    /// Opens the window, or brings it to the front; on `page` if given.
    func show(page: PageFiche? = nil) {
        if let page { Navigation.shared.page = page }
        let premiere = window == nil || window?.isVisible == false
        if premiere { avantAffichage() }
        if window == nil {
            // The SwiftUI view keeps one size, taller than any page, pinned to the top of the window, which shows only
            // the content's height. Resized by SwiftUI along with its content, the view animated its own size during
            // a page change and the whole page slid down, then back up.
            let h = NSHostingController(rootView: FicheView(m: model))
            h.sizingOptions = []
            h.view.frame = NSRect(x: 0, y: 0, width: FicheView.largeur, height: 2000)
            let conteneur = Conteneur(frame: NSRect(x: 0, y: 0, width: FicheView.largeur, height: 500))
            conteneur.addSubview(h.view)
            let w = NSWindow(contentRect: conteneur.frame, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.contentView = conteneur
            // update button at the right of the title bar, green line along the very bottom (see MisesAJour.swift)
            let accessoire = NSTitlebarAccessoryViewController()
            accessoire.view = NSHostingView(rootView: BoutonMiseAJour())
            accessoire.view.frame = NSRect(x: 0, y: 0, width: 220, height: 28)
            accessoire.layoutAttribute = .trailing
            w.addTitlebarAccessoryViewController(accessoire)
            let barre = BarreMiseAJour()
            barre.frame = NSRect(x: 0, y: conteneur.bounds.height - BarreMiseAJour.hauteur,
                                 width: conteneur.bounds.width, height: BarreMiseAJour.hauteur)
            barre.autoresizingMask = [.width, .minYMargin]   // flipped container: stays along the bottom
            conteneur.addSubview(barre)
            w.title = "EdgeBar"
            w.isReleasedWhenClosed = false
            w.delegate = self
            window = w
            hote = h
        }
        if let w = window, !w.isVisible, !w.isMiniaturized { centrer(w) }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Each opening puts the window in the middle of the screen the pointer is on (where the menu bar icon was
    /// clicked), never on the Edge itself: it is the screen being set up, and its test patterns cover it.
    private func centrer(_ w: NSWindow) {
        if let h = hote { w.setContentSize(NSSize(width: FicheView.largeur, height: h.sizeThatFits(in: NSSize(width: FicheView.largeur, height: 0)).height)) }
        let edge = { (e: NSScreen) in e.localizedName.contains("XENEON EDGE") }
        let pointeur = NSEvent.mouseLocation
        guard let v = (NSScreen.screens.first { $0.frame.contains(pointeur) && !edge($0) }
                       ?? NSScreen.screens.first { !edge($0) } ?? NSScreen.main)?.visibleFrame
        else { w.center(); return }
        let f = w.frame
        // Taller than the screen: the title bar stays visible at the top.
        let y = f.height > v.height ? v.maxY - f.height : v.midY - f.height / 2
        w.setFrameOrigin(NSPoint(x: (v.midX - f.width / 2).rounded(), y: y.rounded()))
    }

    /// The window takes the content's height, its top staying in place, animated with the page change; it does not go
    /// below the bottom of the screen (a tall page moves it up instead).
    func ajusterHauteur(_ hauteur: CGFloat) {
        guard let w = window, hauteur > 0 else { return }
        let c = w.contentRect(forFrameRect: w.frame)
        guard abs(c.height - hauteur) > 0.5 else { return }
        var f = w.frameRect(forContentRect: NSRect(x: c.minX, y: c.maxY - hauteur, width: FicheView.largeur, height: hauteur))
        if let v = w.screen?.visibleFrame, f.minY < v.minY { f.origin.y = f.height > v.height ? v.maxY - f.height : v.minY }
        guard w.isVisible else { w.setFrame(f, display: false); return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.35
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1)
            w.animator().setFrame(f, display: true)
        }
    }

    /// Menu bar icon: opens the window, or closes it when it is already in front.
    func basculer() {
        if let w = window, w.isVisible, NSApp.isActive, w.isKeyWindow, w.attachedSheet == nil {
            w.performClose(nil)
        } else {
            show()
        }
    }

    /// Shows a tool window as a sheet of the EdgeBar window (opened first if needed). `fin` runs when it closes.
    func feuille(_ w: NSWindow, fin: @escaping () -> Void = {}) {
        show()
        guard let parent = window else { return }
        parent.beginSheet(w) { _ in fin() }
    }

    func fermerFeuille(_ w: NSWindow?) {
        guard let w, let parent = w.sheetParent else { return }
        parent.endSheet(w)
    }

    /// The window is open (minimized included): EdgeBar then has its Dock icon.
    var ouverte: Bool { window.map { $0.isVisible || $0.isMiniaturized } ?? false }

    /// No closing while the screen image is read or a logo is written: the window shows the steps.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let logo = BootLogoModel.shared
        return !logo.ecritureActive && logo.progressionBase == nil && sender.attachedSheet == nil
            && !CorrectifFlouModel.shared.enCours
    }

    func windowWillClose(_ notification: Notification) {
        Navigation.shared.page = .accueil
        NSApp.setActivationPolicy(.accessory)
    }
}

/// Content view of the window: flipped, so that the SwiftUI view stays pinned to the top when the window's height changes.
private final class Conteneur: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - Building blocks (System Settings style)

/// Background of a group: a rounded box that follows the light or dark appearance.
struct FondGroupe: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}

/// A chip's firmware version, facing its name: opens the Firmware page. `signaler`: orange dot, something to install.
struct BoutonVersion: View {
    let version: String
    let signaler: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if signaler { Circle().fill(.orange).frame(width: 6, height: 6) }
                Text(version).font(.system(size: 11, design: .monospaced))
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
            }
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A titled group of rows. `version`: the chip's firmware version, facing its name.
struct Groupe<Content: View>: View {
    let titre: String
    var version: String? = nil
    var aide: String? = nil
    var bouton: BoutonVersion? = nil
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(titre).font(.system(size: 11, weight: .semibold))
                Spacer()
                if let bouton {
                    bouton.help(aide ?? "")
                } else if let version {
                    Text(version).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).help(aide ?? "")
                }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            VStack(spacing: 0) { content }.background(FondGroupe())
        }
    }
}

/// Line between two rows of a group, aligned on the titles.
struct Separateur: View {
    var body: some View { Divider().padding(.leading, 44) }
}

/// A row: colored icon, title, optional subtitle, and a control on the right.
struct Ligne<Accessoire: View>: View {
    let icone: String
    let teinte: Color
    let titre: String
    var sousTitre: String? = nil
    var couleurSousTitre: Color = .secondary
    @ViewBuilder var accessoire: Accessoire

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(teinte).frame(width: 22, height: 22)
                .overlay(Image(systemName: icone).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white))
            VStack(alignment: .leading, spacing: 1) {
                Text(titre).font(.system(size: 13))
                if let sousTitre {
                    Text(sousTitre).font(.system(size: 11)).foregroundStyle(couleurSousTitre)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            accessoire
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(minHeight: 40)
    }
}

/// A row that opens a page of the window.
struct LigneNav: View {
    let icone: String
    let teinte: Color
    let titre: String
    let valeur: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Ligne(icone: icone, teinte: teinte, titre: titre) {
                HStack(spacing: 8) {
                    Text(valeur).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The Edge, drawn: bezel, black screen, and the boot logo in the middle (filling most of the height, to be readable).
/// Drawn at one size, then scaled as a whole: when `largeur` changes with an animation (main page → Boot logo), the
/// logo grows and shrinks with its screen. Sized separately, a logo that appears or goes away was drawn at once at its
/// final size and place, outside the bezel still on its way.
struct DessinEdge: View {
    let image: CGImage?
    let largeur: CGFloat
    var attenue = false
    var calcul = false
    var allume = true

    /// Largest width shown (Boot logo page): the drawing is only ever scaled down.
    private static let base: CGFloat = 560

    var body: some View {
        let b = Self.base, hauteur = b / 3.2, bord = b / 52
        ZStack {
            RoundedRectangle(cornerRadius: bord * 1.9, style: .continuous).fill(Color(white: 0.17))
            RoundedRectangle(cornerRadius: bord, style: .continuous).fill(Color.black).padding(bord)
            if let image, allume {
                Image(decorative: image, scale: 1).resizable().interpolation(.medium)
                    .aspectRatio(CGFloat(BootLogo.largeur) / CGFloat(BootLogo.hauteur), contentMode: .fit)
                    .frame(height: (hauteur - 2 * bord) * 0.8)
                    .opacity(attenue ? 0.35 : 1)
                    .zIndex(1)   // when it goes away it fades out above the screen, not behind it
            }
        }
        .frame(width: b, height: hauteur)
        .scaleEffect(largeur / b)
        .frame(width: largeur, height: largeur / 3.2)
        .overlay(alignment: .topTrailing) {
            if calcul { ProgressView().controlSize(.small).padding(largeur / 26) }
        }
        .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
        .opacity(allume ? 1 : 0.55)
    }
}

/// Back button of the Sharp picture page: to the previous step while there is one, then to the main page.
/// Off during an operation (the display chip is being written).
struct RetourNettete: View {
    @ObservedObject var d: NetteteDialogue
    @ObservedObject var c = CorrectifFlouModel.shared
    let nav: Navigation

    var body: some View {
        Button {
            if d.precedente != nil { d.retour() } else { nav.aller(.accueil) }
        } label: { Label(d.precedente != nil ? "Back" : "EdgeBar", systemImage: "chevron.left") }
            .buttonStyle(.borderless)
            .keyboardShortcut("[", modifiers: .command)
            .disabled(c.enCours)
            .help(d.precedente != nil ? "Previous step (⌘[)" : "Back to the main page (⌘[)")
    }
}

// MARK: - Window content

struct FicheView: View {
    @ObservedObject var m: Model
    @ObservedObject var logo = BootLogoModel.shared
    @ObservedObject var nettete = CorrectifFlouModel.shared
    @ObservedObject var nav = Navigation.shared
    @ObservedObject var firmware = FirmwareModel.shared

    var isUser: Bool { (m.values[kMode] ?? kPresetUser) == kPresetUser }

    static let largeur: CGFloat = 720
    /// A new page's content and texts: shown at once in their place (never on top of the previous page's), fading in
    /// just after the Edge has started to change size.
    static let entree = AnyTransition.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.25).delay(0.1)), removal: .identity)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if nav.page != .accueil { enTetePage.transition(.opacity) }
            hero
            switch nav.page {
            case .logo: LogoPage(m: logo, mcu: m.versions?.microcontroleur).transition(Self.entree)
            case .image: if m.connected { pageImage.transition(Self.entree) } else { absent.transition(Self.entree) }
            case .nettete: if let d = nav.nettete { NetteteView(d: d).transition(Self.entree) }
            case .firmware: if m.connected { FirmwarePage(m: m).transition(Self.entree) } else { absent.transition(Self.entree) }
            case .accueil: if m.connected { accueil.transition(Self.entree) } else { absent.transition(Self.entree) }
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 16)
        .padding(.bottom, 20)
        .frame(width: Self.largeur)
        // the window follows the content's natural height (see FenetreEdge.show and ajusterHauteur)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { g in
            Color.clear.onChange(of: g.size.height) { h in FenetreEdge.shared.ajusterHauteur(h) }
        })
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { nettete.actualiser() }
    }

    // MARK: Top of the window

    /// Sub-page: back to the main page (Sharp picture: to its previous step first), and the page's name.
    var enTetePage: some View {
        ZStack {
            Text(nav.page == .logo ? "Boot logo" : nav.page == .nettete ? "Sharp picture" : nav.page == .firmware ? "Firmware" : "Image")
                .font(.system(size: 13, weight: .semibold))
            HStack {
                if let d = nav.nettete, nav.page == .nettete {
                    RetourNettete(d: d, nav: nav)
                } else {
                    Button { nav.aller(.accueil) } label: { Label("EdgeBar", systemImage: "chevron.left") }
                        .buttonStyle(.borderless)
                        .keyboardShortcut("[", modifiers: .command)
                        .help("Back to the main page (⌘[)")
                }
                Spacer()
            }
        }
    }

    var hero: some View {
        VStack(spacing: 7) {
            DessinEdge(image: nav.page == .logo ? logo.apercu : logo.logoEcran,
                       largeur: nav.page == .logo ? 560 : nav.page == .accueil ? 360 : 280,
                       attenue: nav.page == .logo && logo.erreur != nil,
                       calcul: nav.page == .logo && logo.calcul,
                       allume: m.connected || nav.page == .logo)
                .help(nav.page == .logo ? "Preview of what the Edge draws at power-on, in black and white"
                      : (logo.logoConnu ? "The logo in the Edge" : "The app does not read the logo on its own: Boot logo › Read from the Edge"))
            Text("XENEON EDGE").font(.system(size: 17, weight: .bold)).padding(.top, 2)
            HStack(spacing: 6) {
                if nav.page == .accueil { Circle().fill(couleurEtat).frame(width: 7, height: 7) }
                Text(texteEtat).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .id(nav.page)   // one line per page: the new one fades in, the two never cross
            .transition(Self.entree)
        }
        .frame(maxWidth: .infinity)
    }

    var couleurEtat: Color { m.connected ? .green : (logo.redemarrageDepuis != nil ? .orange : .red) }
    var texteEtat: String {
        switch nav.page {
        case .logo: return "Preview: what the Edge shows at power-on"
        case .image: return "Brightness, colors, sharpness and presets"
        case .nettete: return "Check whether the picture is slightly blurry, fix it or remove the fix"
        case .firmware: return "The version in each chip, and what can be installed"
        case .accueil:
            if m.connected { return "Connected over USB-C" }
            return logo.redemarrageDepuis != nil ? "Restarting…" : "Not detected"
        }
    }

    /// Firmware version of a chip, read live ("…" while reading).
    func version(_ v: String?) -> String { v ?? (m.lectureVersions ? "…" : "—") }

    // MARK: Main page

    var accueil: some View {
        VStack(alignment: .leading, spacing: 16) {
            bandeauOperation
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 14) { groupeAffichage; groupeMicro; groupeNexus }
                VStack(spacing: 14) { groupeDalle; groupeMac }
            }
            pied
        }
        .onAppear { if m.versions?.complet != true { m.lireVersions() } }
    }

    /// Group of a chip; its version opens the Firmware page on this chip.
    func groupePuce<C: View>(_ p: Puce, version v: String?, aide: String, @ViewBuilder _ contenu: () -> C) -> some View {
        Groupe(titre: p.nom, aide: aide + ". Opens its firmware versions",
               bouton: BoutonVersion(version: version(v), signaler: firmware.catalogue(m).etat(p).aSignaler) { firmware.ouvrir(p) }, content: contenu)
    }

    var groupeAffichage: some View {
        groupePuce(.affichage, version: m.versions?.affichage, aide: "Realtek · image, colors, boot logo") {
            LigneNav(icone: "sun.max.fill", teinte: .purple, titre: "Image", valeur: resumeImage) { nav.aller(.image) }
            Separateur()
            LigneNav(icone: "photo.fill", teinte: .blue, titre: "Boot logo", valeur: resumeLogo) { nav.aller(.logo) }
            Separateur()
            Ligne(icone: "viewfinder", teinte: .orange, titre: "Sharp picture", sousTitre: nettete.resume,
                  couleurSousTitre: nettete.etat == .corrige ? .green : .secondary) {
                Button("Check…") { nav.aller(.nettete) }.controlSize(.small)
            }
            .help("Checks whether the Edge shows a slightly blurry picture, and fixes it (or removes the fix).")
            Separateur()
            Ligne(icone: "square.grid.3x3.fill", teinte: .gray, titre: "Test pattern") { menuMotif }
                .help("Full-screen solid color drawn by the display chip itself: to spot a dead pixel or check uniformity. Touch and the Mac's picture come back with \"Stop pattern\".")
        }
    }

    var resumeImage: String {
        let mode = modes.first { $0.v == m.values[kMode] }?.name ?? "—"
        return m.values[kBrightness].map { "Brightness \($0) · \(mode)" } ?? mode
    }

    var resumeLogo: String {
        if logo.ecritureActive { return "writing…" }
        if case .lue(let n) = logo.lecture { return n }
        return logo.baseLocale == nil ? "first use" : "not read"
    }

    var menuMotif: some View {
        Menu(testPatterns.first { $0.code == m.testPattern }?.name ?? "None") {
            ForEach(testPatterns.filter { $0.code != 0 }, id: \.code) { p in
                Button(p.name) { m.showTestPattern(p.code) }
            }
            if m.testPattern != 0 {
                Divider()
                Button("Stop pattern") { m.showTestPattern(0) }
            }
        }
        .controlSize(.small)
        .fixedSize()
    }

    var groupeMicro: some View {
        groupePuce(.microcontroleur, version: m.versions?.microcontroleur, aide: "STM32 · Corsair channel, position sensor") {
            Ligne(icone: "rotate.right", teinte: .teal, titre: "Auto-rotation", sousTitre: "Position sensor: \(m.rotation)°") {
                Toggle("Auto-rotation", isOn: $m.autoRotate).toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
            .help("Rotates the picture when you turn the display (sensor built into the XENEON EDGE)")
        }
    }

    var groupeDalle: some View {
        groupePuce(.dalle, version: m.versions?.dalle, aide: "WCH · touch") {
            Ligne(icone: "hand.tap.fill", teinte: .indigo, titre: "Touch on the Edge") {
                Toggle("Touch on the Edge", isOn: $m.touchEnabled).toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
            .help("Touching the Edge clicks on the Edge, even when rotated. Tap = click, long press = right-click, drag = drag. Off: original macOS behavior (touch acts on the main display).")
            if m.touchEnabled && !m.touchAllowed { permission }
            Separateur()
            ligneMultipoint
        }
    }

    /// With a firmware that has no multi-touch, turning it on opens the Firmware page, where one that has it can be installed.
    var ligneMultipoint: some View {
        let etat = firmware.catalogue(m).multipoint
        let aInstaller = etat == .autreFirmware || etat == .interrompu
        let sousTitre: String
        switch etat {
        case .possible: sousTitre = "Two-finger scroll, zoom and right-click"
        case .permanent: sousTitre = "Permanent (-mt firmware)"
        case .autreFirmware: sousTitre = "Needs another firmware"
        case .interrompu: sousTitre = "Firmware installation interrupted"
        case .inconnu: sousTitre = "Touch panel version unknown"
        }
        return Ligne(icone: "hand.point.up.left.and.text", teinte: .indigo, titre: "Multi-touch", sousTitre: sousTitre,
                     couleurSousTitre: aInstaller ? .orange : .secondary) {
            Toggle("Multi-touch", isOn: etat == .possible ? $m.multipoint
                   : Binding(get: { etat == .permanent }, set: { _ in firmware.ouvrir(.dalle, raison: .multipoint) }))
                .toggleStyle(.switch).controlSize(.small).labelsHidden()
                .disabled(aInstaller ? false : etat != .possible || !m.touchEnabled)
        }
        .help(aInstaller ? "Multi-touch needs the open-source firmware shipped with EdgeBar: turning it on opens the Firmware page"
              : "Two-finger gestures on the Edge")
    }

    var groupeMac: some View {
        Groupe(titre: "Mac") {
            Ligne(icone: "dock.rectangle", teinte: .gray, titre: "Dock at the bottom of the Mac",
                  sousTitre: "Edge placed under the main display") {
                Toggle("Dock at the bottom of the Mac", isOn: $m.dockPont).toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
            .help("macOS puts the Dock on the Edge when it covers the bottom of the main display. On: the app moves the Edge to a free end (for the session, without moving the other displays) and the mouse passes below as if it were there: push down to move onto the Edge, move back up to return. To change its real position, place it under the main display in System Settings → Displays: the app remembers it and then moves it.")
            if m.dockPont && !m.touchAllowed { permission }
            Separateur()
            Ligne(icone: "pencil.tip", teinte: .gray, titre: "Tablet: Edge below the Mac", sousTitre: m.etatTablette) {
                Toggle("Tablet: Edge below the Mac", isOn: $m.tabletteOTD).toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .disabled(!m.dockPont)
            }
            .opacity(m.dockPont ? 1 : 0.5)
            .help("With \"Dock at the bottom of the Mac\", the Wacom tablet would follow the macOS layout (the Edge at the bottom right of the tablet). On: when a Wacom tablet is connected, the app suspends the Wacom driver (nothing is uninstalled) and launches OpenTabletDriver, bundled with the app: the Edge is below the Mac on the tablet. Tip, eraser, pen buttons, ExpressKeys and ring use the Wacom settings of the frontmost application. Not supported: radial menu and Wacom functions 104 and 40. Off: immediate return to the Wacom driver and all its settings.")
            Separateur()
            ligneZones
            Separateur()
            ligneBarre
        }
    }

    /// Menu bar hidden on the Edge (BarreEdge.swift). Greyed out, with the reason, when it cannot be used or is not needed.
    var ligneBarre: some View {
        let empechement = m.barreEmpechement
        return Group {
            Ligne(icone: "menubar.rectangle", teinte: .gray, titre: "Hide the menu bar on the Edge",
                  sousTitre: empechement ?? "Apps use the Edge's whole height") {
                Toggle("Hide the menu bar on the Edge", isOn: Binding(get: { m.barreEdge && empechement == nil },
                                                                      set: { m.barreEdge = $0 }))
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .disabled(empechement != nil)
            }
            .opacity(empechement == nil ? 1 : 0.5)
            .help("macOS cannot hide the menu bar of one display only. On: the app turns the menu bar's auto-hide on and keeps the bar from ever showing on the Edge, so applications there get its whole height, while the MacBook's menu bar stays visible all the time, with its menus and icons. For an application whose window is on the Edge, its menus also open at the top of the Edge. Off, when the app quits, or if it stops unexpectedly: your menu bar settings are put back as they were. Your settings come first: if they already hide the menu bar, the Edge already has its whole height and the option is not needed; if you change them in System Settings while it is on, it turns itself off and keeps your choice. Only with a MacBook with a notch as main display and the Edge as the only other display.")
            if m.barreEdge && empechement == nil && !m.touchAllowed { permission }
        }
    }

    /// Window zones (ZonesEdge.swift).
    var ligneZones: some View {
        Group {
            Ligne(icone: "rectangle.split.3x1", teinte: .gray, titre: "Window zones",
                  sousTitre: "Fit windows to the Edge as you move or resize them") {
                Toggle("Window zones", isOn: $m.zonesFenetres).toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
            .help("Move a window onto the Edge: the Edge shows where it will go, over its whole height, fitted to the windows already there. In the middle of a free space the window fills it, touching its neighbors; toward a side it takes a third, a half or two thirds of the Edge against that side. Resize a window on the Edge: the edge you pull snaps to the thirds, the half, the other windows' edges and the ends of the Edge, and the window gets the whole height. A window that cannot take the size is centered on it. Works with every window, EdgeBar's included, with the mouse, the trackpad, a tablet and touch; only on the Edge. If macOS also tiles the window (dragged to a screen edge), the app puts it back; to avoid seeing macOS's own preview too, turn off System Settings → Desktop & Dock → \"Drag windows to screen edges to tile\".")
            if m.zonesFenetres && !m.touchAllowed { permission }
        }
    }

    var permission: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.system(size: 11))
            Text("macOS permission required.").font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button("Allow…") { m.askTouchPermission() }.controlSize(.small)
        }
        .padding(.leading, 44).padding(.trailing, 12).padding(.bottom, 8)
    }

    var pied: some View {
        HStack {
            if m.connected {
                Button { firmware.ouvrir() } label: { Label("Firmware…", systemImage: "cpu") }
                    .help("The version in each chip of the Edge, and what can be installed or put back")
                    .padding(.trailing, 12)
                Button { m.askReset() } label: { Label("Factory reset…", systemImage: "arrow.counterclockwise") }
                    .help("Factory reset of the display: mode, colors, brightness, contrast, sharpness; optionally, the original Corsair logo and, if the screen has it, removal of the sharp picture fix. Presets P1–P3 are kept. The touch panel firmware is not restored: that needs its file.")
            }
            Spacer()
            if m.connected {
                Button { m.lireVersions() } label: {
                    if m.lectureVersions {
                        HStack(spacing: 5) { ProgressView().controlSize(.mini); Text("Reading versions…") }
                    } else {
                        Label("Read versions again", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(m.lectureVersions)
                .help("Reads the firmware version of the three chips again")
                .padding(.trailing, 12)
            }
            Button { (NSApp.delegate as? AppDelegate)?.quitter() } label: { Label("Quit EdgeBar", systemImage: "power") }
        }
        .buttonStyle(.borderless)
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
    }

    // MARK: Image page

    var pageImage: some View {
        VStack(alignment: .leading, spacing: 16) {
            bandeauOperation
            Groupe(titre: "Image") {
                ForEach(Array(imageChannels.enumerated()), id: \.element.id) { i, ch in
                    if i > 0 { Divider().padding(.leading, 12) }
                    HStack(spacing: 10) {
                        Text(ch.name).font(.system(size: 12)).frame(width: 66, alignment: .leading)
                        SliderRow(ch: ch, value: m.binding(ch.code))
                    }
                    .padding(.horizontal, 12).frame(minHeight: 40)
                }
                Divider().padding(.leading, 12)
                StepRow(icon: "sparkle", name: "Sharpness", count: 5, value: m.rawBinding(kSharp))
                    .padding(.horizontal, 12).frame(minHeight: 40)
            }
            Groupe(titre: "Color") {
                PickerRow(icon: "paintpalette", name: "Mode", options: modes, value: m.rawBinding(kMode))
                    .padding(.horizontal, 12).frame(minHeight: 40)
                ForEach(colorChannels) { ch in
                    Divider().padding(.leading, 12)
                    HStack(spacing: 10) {
                        Text(ch.name).font(.system(size: 12)).frame(width: 66, alignment: .leading)
                        SliderRow(ch: ch, value: m.binding(ch.code))
                    }
                    .padding(.horizontal, 12).frame(minHeight: 40)
                    .opacity(isUser ? 1 : 0.45)
                }
                if !isUser {
                    Text("R/G/B apply in User mode: moving a slider switches back to it.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.bottom, 8)
                }
            }
            Groupe(titre: "Presets") {
                HStack(spacing: 8) { ForEach(0..<3, id: \.self) { PresetSlot(index: $0, m: m) } }
                    .padding(12)
            }
            .help("A preset stores the mode, R/G/B, brightness, backlight, contrast and sharpness — nothing else (no rotation, touch or logo). Click an empty preset to save, a full one to apply; right-click to replace or clear.")
        }
        .disabled(m.values.isEmpty)
    }

    // MARK: Operations in progress, display absent

    /// Long operation in progress (writing or reading the logo, reset): shown at the top of the pages.
    @ViewBuilder var bandeauOperation: some View {
        if case .enCours(let e, let p) = nettete.operation {
            bandeau(p, "Sharp picture — step \(e.rawValue + 1)/\(CorrectifFlouModel.Etape.allCases.count): \(e.nom)", "Do not unplug anything (≈ 2 min in all)")
        } else if case .enCours(let e, let p) = logo.envoi {
            bandeau(p, "Logo \"\(logo.envoiNom)\" — step \(e.rawValue + 1)/\(BootLogoModel.EtapeEnvoi.allCases.count): \(e.nom)",
                    "Do not unplug anything (≈ 1 min 30 in all)")
        } else if let p = logo.progressionBase {
            bandeau(p, "Reading the display's image — \(Int(p * 100)) %", "Do not unplug anything (≈ 45 s)")
        } else if logo.lecture == .enCours {
            bandeau(nil, "Reading the display's logo…", "The Edge's picture goes dark for a few seconds")
        } else if m.loading && m.reinitialisation {
            bandeau(nil, "Resetting settings…", nil)
        }
    }

    func bandeau(_ p: Double?, _ titre: String, _ detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if p == nil { ProgressView().controlSize(.mini) }
                Text(titre).font(.system(size: 12, weight: .medium))
            }
            if let p { ProgressView(value: p) }
            if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary) }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.12)))
    }

    /// The Edge is gone: restarting after a read or write of its display chip, or unplugged.
    @ViewBuilder var absent: some View {
        if let depuis = logo.redemarrageDepuis {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                VStack(spacing: 8) {
                    if let p = logo.progressionBase {
                        ProgressView(value: p).frame(width: 240)
                        Text("Reading the display's image… \(Int(p * 100)) %").font(.system(size: 12, weight: .medium))
                    } else {
                        ProgressView().controlSize(.regular)
                        Text("Restarting the display…").font(.system(size: 12, weight: .medium))
                    }
                    Text("\(max(0, Int(ctx.date.timeIntervalSince(depuis)))) s").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "cable.connector").font(.system(size: 28)).foregroundStyle(.tertiary)
                Text("Display not detected").font(.system(size: 13, weight: .medium))
                Text("Connect the XENEON EDGE over USB‑C").font(.system(size: 12)).foregroundStyle(.secondary)
                EcranNoir(m: m)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        }
        pied
    }
}

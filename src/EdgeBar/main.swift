// XENEON EDGE — menu bar icon and EdgeBar window (FenetreEdge.swift): status, color mode, R/G/B, brightness, contrast,
// sharpness, auto-rotation, touch on the Edge, presets P1–P3 and factory reset. Everything is written to the display (DDC/CI),
// which keeps it in memory even when connected to another computer.
import AppKit
import Combine
import SwiftUI

// MARK: - Native display settings (listed in its DDC capabilities string)
// Saturation (VCP 0x8A) does not exist on this display: it is not offered.

struct Channel: Identifiable {
    let code: UInt8, name: String, icon: String, tint: Color
    var id: UInt8 { code }
}

let colorChannels = [
    Channel(code: 0x16, name: "Red", icon: "circle.fill", tint: .red),
    Channel(code: 0x18, name: "Green",  icon: "circle.fill", tint: .green),
    Channel(code: 0x1A, name: "Blue",  icon: "circle.fill", tint: .blue),
]
/// Official iCUE "Brightness": it does not go through DDC but through the Corsair USB channel.
/// App-internal code (not a VCP code) so it can be stored with the other settings and presets.
let kBrightness: UInt8 = 0xE0
let imageChannels = [
    Channel(code: kBrightness, name: "Brightness",    icon: "sun.max.fill",  tint: .white),  // iCUE "Brightness"
    Channel(code: 0x10, name: "Backlight",       icon: "lightbulb.fill", tint: .white), // iCUE "Backlight" (VCP 0x10)
    Channel(code: 0x12, name: "Contrast",  icon: "circle.lefthalf.filled", tint: .gray),
]
let allChannels = colorChannels + imageChannels
let rgbCodes: Set<UInt8> = [0x16, 0x18, 0x1A]
let kPresetUser = 0x0B   // VCP 0x14 = 0x0B: "User" mode, the only mode where R/G/B apply

// Native settings with fixed values (tested: written, read back and remembered by the display)
let kMode: UInt8 = 0x14    // color mode
let kSharp: UInt8 = 0x87   // sharpness 0–4
/// Display test patterns (Corsair command 0x0F 05 00 n).
let testPatterns: [(code: UInt8, name: String)] = [
    (0, "None"), (2, "Red"), (3, "Green"), (4, "Blue"), (5, "White"), (6, "Black"), (1, "Auto cycle"),
]

let modes: [(v: Int, name: String)] = [
    (0x0B, "User"), (0x01, "sRGB"), (0x02, "Native"),
    (0x04, "5000 K"), (0x05, "6500 K"), (0x06, "7500 K"), (0x08, "9300 K"),
]
let rawCodes: [UInt8] = [kMode, kSharp]
/// What a P1–P3 preset stores.
let presetCodes: [UInt8] = allChannels.map(\.code) + [kMode, kSharp]

typealias Values = [UInt8: Int]

/// Resulting tint of the R/G/B gains (normalized to show the color, not the intensity).
func swatch(_ v: Values) -> Color {
    let r = Double(v[0x16] ?? 100), g = Double(v[0x18] ?? 100), b = Double(v[0x1A] ?? 100)
    let m = max(r, g, b, 1)
    return Color(red: r / m, green: g / m, blue: b / m)
}

// MARK: - Model

final class Model: ObservableObject {
    @Published var connected = false
    @Published var values: Values = [:]
    @Published var loading = false
    @Published var presets: [Values?] = [nil, nil, nil]
    @Published var justSaved: Int?
    @Published var confirmReset = false
    /// Factory reset in progress (panel banner).
    @Published var reinitialisation = false
    /// Firmware versions of the Edge, read live (top of the EdgeBar window).
    @Published var versions: FirmwareVersions?
    @Published var lectureVersions = false
    /// Reads the versions; if a chip does not answer (the Edge is still starting after being plugged in or after the
    /// Mac wakes up, or it is busy), tries again every 3 s, up to `essais` times in all.
    func lireVersions(essais: Int = 5) {
        guard !lectureVersions else { return }
        lectureVersions = true
        FirmwareVersions.lire { [weak self] v in
            guard let self else { return }
            if let v { self.versions = v }
            if v?.complet != true, essais > 1 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    self?.lectureVersions = false
                    self?.lireVersions(essais: essais - 1)
                }
            } else {
                self.lectureVersions = false
            }
        }
    }
    private var pending: Values = [:]

    // Auto-rotation (position sent by the display → rotation of the picture on the Mac)
    @Published var autoRotate: Bool = UserDefaults.standard.object(forKey: "autoRotate") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(autoRotate, forKey: "autoRotate")
            if autoRotate { if let v = corsair.last { rotate(to: v) }; corsair.requestOrientation() }
        }
    }
    @Published var rotation = 0
    /// Position reported by the Edge's accelerometer (0x11: 0 normal, 1 quarter clockwise, 2 upside down, 3 quarter counterclockwise),
    /// even without a picture: it selects which version of the logo is shown at startup.
    @Published var edgeAngle: UInt8?
    private let corsair = CorsairLink()

    /// Test pattern shown by the display (0 = none). See CorsairLink.testPattern.
    @Published var testPattern: UInt8 = 0
    func showTestPattern(_ n: UInt8) { testPattern = n; corsair.testPattern(n) }

    // Touch: touching the Edge clicks on the Edge (and not on the main display)
    /// While the touch panel firmware is being written, the app releases the panel (it switches to its bootloader).
    private var tactileEnPause = false
    func pauseTactile(_ p: Bool) { tactileEnPause = p; updateTouch() }

    /// Multi-touch (two-finger gestures): with a touch panel firmware that enables it on request from the app (open-source firmware, or -dm).
    @Published var multipoint: Bool = UserDefaults.standard.object(forKey: "multipoint") as? Bool ?? true {
        didSet { UserDefaults.standard.set(multipoint, forKey: "multipoint"); touch.setMultipoint(multipoint) }
    }
    @Published var touchEnabled: Bool = UserDefaults.standard.object(forKey: "touchEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(touchEnabled, forKey: "touchEnabled"); updateTouch() }
    }
    @Published var touchAllowed = TouchRedirector.hasAccessibility
    private let touch = TouchRedirector()

    /// Dock at the bottom of the Mac with the Edge placed below it (DockPont.swift): the Edge is moved to a free end and the
    /// mouse passes below as if it were there. Requires the same Accessibility permission as touch.
    @Published var dockPont: Bool = UserDefaults.standard.bool(forKey: "dockPont") {
        didSet { UserDefaults.standard.set(dockPont, forKey: "dockPont"); updateTouch() }
    }
    /// Wacom tablet with the Edge below the Mac (Tablette.swift): replaces the Wacom driver with OpenTabletDriver while
    /// "Dock at the bottom of the Mac" is on. Separate, because some Wacom features are lost (radial menu…).
    @Published var tabletteOTD: Bool = UserDefaults.standard.object(forKey: "tabletteOTD") as? Bool ?? true {
        didSet { UserDefaults.standard.set(tabletteOTD, forKey: "tabletteOTD"); updateTouch() }
    }
    /// Tablet status line (current driver, tablet connected), updated by TabletteOTD.
    @Published var etatTablette = TabletteOTD.shared.etatTexte

    /// Window zones (ZonesEdge.swift): a window moved or resized on the Edge fits it, next to the windows already there
    /// (the whole Edge, two thirds, a half, a third, or a free space). Requires the same Accessibility permission as touch.
    @Published var zonesFenetres: Bool = UserDefaults.standard.bool(forKey: "zonesFenetres") {
        didSet { UserDefaults.standard.set(zonesFenetres, forKey: "zonesFenetres"); updateTouch() }
    }
    /// Menu bar hidden on the Edge (BarreEdge.swift): applications there get its whole height, the MacBook's bar stays
    /// drawn. The menu bar settings are put back as they were when it is turned off or the app stops. Requires the
    /// Accessibility permission (the mouse is watched: the Edge's top row, clicks on the MacBook's bar).
    @Published var barreEdge: Bool = UserDefaults.standard.bool(forKey: "barreEdge") {
        didSet { UserDefaults.standard.set(barreEdge, forKey: "barreEdge"); updateTouch() }
    }
    /// Why that option cannot be used now (nil: it can), followed live (BarreEdge.empechement).
    @Published var barreEmpechement: String? = BarreEdge.empechement

    /// Only claims the touch panel if the app is allowed to generate clicks: otherwise touch would be cut off.
    func updateTouch() {
        touchAllowed = TouchRedirector.hasAccessibility
        touch.multipoint = multipoint
        DockPont.shared.activer(dockPont && touchAllowed)   // before touch: it reads DockPont.actif
        TabletteOTD.shared.activer(dockPont && tabletteOTD && touchAllowed)   // Wacom tablet → OpenTabletDriver (Tablette.swift)
        etatTablette = TabletteOTD.shared.etatTexte
        ZonesEdge.shared.activer(zonesFenetres && touchAllowed)
        BarreEdge.shared.activer(barreEdge && touchAllowed)   // before touch: it reads BarreEdge.actif
        if touchEnabled && touchAllowed && !tactileEnPause { touch.start() } else { touch.stop() }
    }

    func askTouchPermission() { TouchRedirector.requestAccessibility() }

    /// Watches the permission continuously (every 2 s): touch starts as soon as it is granted,
    /// without relaunching the app, and stops if it is revoked (otherwise touches would go nowhere).
    private func watchPermission() {
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            if TouchRedirector.hasAccessibility != self.touchAllowed { self.updateTouch() }
        }
    }

    init() {
        // Launch after a crash without the guardian: Wacom may still be suspended or the Edge moved.
        Restauration.remettre { Journal.ecrire("at launch: " + $0) }
        TabletteOTD.shared.changement = { [weak self] in self?.etatTablette = TabletteOTD.shared.etatTexte }
        BarreEdge.shared.empechementChange = { [weak self] in self?.barreEmpechement = $0 }
        BarreEdge.shared.annule = { [weak self] in self?.barreEdge = false }
        loadPresets()
        updateConnection()
        rotation = DisplayRotation.current ?? 0
        updateTouch()
        watchPermission()
        corsair.onChange = { [weak self] v in
            self?.edgeAngle = v
            guard let self, self.autoRotate else { return }
            self.rotate(to: v)
        }
    }

    private func rotate(to v: UInt8) {
        guard !NexusWorld.shared.enMarche else { return }   // Nexus mode: the game turns its own picture (NexusWorld.swift)
        guard let deg = orientationToDegrees[v] else { return }
        DisplayRotation.set(deg)
        rotation = Int(deg)
    }

    func updateConnection() {
        let avant = connected
        connected = NSScreen.screens.contains { $0.localizedName.contains("XENEON EDGE") }
        // Edge plugged in again (or Mac awake): its chips may have changed, read their versions again.
        if connected && !avant { versions = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.lireVersions() } }
    }

    func reload() {
        guard connected else { return }
        rotation = DisplayRotation.current ?? rotation
        updateTouch()
        loading = true
        DDC.queue.async {
            // Reads everything back from the display; whatever did not answer is asked again (3 passes max).
            var v = Values()
            for pass in 0..<3 {
                if pass > 0 { usleep(300_000) }
                for ch in allChannels where ch.code != kBrightness && v[ch.code] == nil { if let p = DDC.getPercent(ch.code) { v[ch.code] = p } }
                for c in rawCodes where v[c] == nil { if let r = DDC.getRaw(c) { v[c] = r.cur } }
                if v.count == allChannels.count - 1 + rawCodes.count { break }
            }
            DispatchQueue.main.async {
                self.values.merge(v) { $1 }
                // Official Brightness: read over the Corsair channel (on the main thread)
                self.corsair.readBrightness { b in
                    if let b { self.values[kBrightness] = b }
                    self.loading = false
                }
            }
        }
    }

    /// Writes a setting where it lives: Corsair channel for Brightness, DDC for the rest.
    /// Called from the DDC queue.
    private func write(_ code: UInt8, _ v: Int) {
        if code == kBrightness { DispatchQueue.main.async { self.corsair.setBrightness(v) } }
        else { DDC.set(code, v) }
    }

    func binding(_ code: UInt8) -> Binding<Double> {
        Binding(get: { Double(self.values[code] ?? 0) },
                set: { self.userSet(code, Int($0.rounded())) })
    }

    func rawBinding(_ code: UInt8) -> Binding<Int> {
        Binding(get: { self.values[code] ?? -1 }, set: { self.userSet(code, $0) })
    }

    /// Writing while dragging: only the last value of each setting is sent to the display.
    func userSet(_ code: UInt8, _ v: Int) {
        guard values[code] != v else { return }
        values[code] = v
        if rgbCodes.contains(code) { values[kMode] = kPresetUser }   // touching R/G/B switches back to User
        let first = pending.isEmpty
        pending[code] = v
        guard first else { return }
        DDC.queue.async {
            usleep(30_000)
            let batch = DispatchQueue.main.sync { () -> Values in
                let b = self.pending; self.pending = [:]; return b
            }
            if !rgbCodes.isDisjoint(with: batch.keys) { DDC.set(0x14, kPresetUser) }
            for (c, val) in batch { self.write(c, val) }
        }
    }

    // Presets
    /// Saves the current settings. iCUE's Brightness (Corsair channel) is optional: if that channel did not
    /// answer, the preset is saved without it, and applying it does not change it.
    func save(_ i: Int) {
        guard allChannels.allSatisfy({ $0.code == kBrightness || values[$0.code] != nil }) else { return }
        presets[i] = values.filter { k, _ in presetCodes.contains(k) }
        storePresets()
        justSaved = i
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if self.justSaved == i { self.justSaved = nil } }
    }

    func apply(_ i: Int) {
        guard let p = presets[i] else { return }
        values.merge(p) { $1 }
        DDC.queue.async {
            DDC.set(kMode, kPresetUser)   // R/G/B are written in User mode…
            for c in presetCodes where c != kMode { if let v = p[c] { usleep(150_000); self.write(c, v) } }
            usleep(150_000)
            DDC.set(kMode, p[kMode] ?? kPresetUser)   // …then the preset's mode is restored
        }
    }

    func clear(_ i: Int) { presets[i] = nil; storePresets() }

    /// Reset: a single window (choice of items, then progress of each step).
    func askReset() { ReinitWindow.shared.show(edge: self) }

    /// `puis`: called (main thread) once the reset has been sent and the display is back (2 s).
    func factoryReset(puis: (() -> Void)? = nil) {
        confirmReset = false
        loading = true
        reinitialisation = true
        DDC.queue.async {
            // VCP 0x04: full factory reset, handled by the display itself
            // (mode, R/G/B, brightness, contrast, sharpness). 0x08 + 0x05 left the contrast unchanged.
            DDC.set(0x04, 1)
            usleep(2_000_000)
            // No hard-coded values: show what the display reports after its reset.
            DispatchQueue.main.async {
                self.reinitialisation = false
                self.values = [:]; self.reload()
                puis?()
            }
        }
    }

    private func loadPresets() {
        let d = UserDefaults.standard
        if let arr = d.array(forKey: "presets") as? [[String: Int]] {
            presets = (0..<3).map { i in i < arr.count && !arr[i].isEmpty ? decode(arr[i]) : nil }
        } else if let old = d.dictionary(forKey: "saved") as? [String: Int] {   // older version
            presets[0] = decode(old)
            storePresets()
        }
    }

    private func storePresets() {
        let arr = presets.map { p in
            p.map { Dictionary(uniqueKeysWithValues: $0.map { (String($0.key), $0.value) }) } ?? [:]
        }
        UserDefaults.standard.set(arr, forKey: "presets")
    }

    private func decode(_ d: [String: Int]) -> Values {
        Dictionary(uniqueKeysWithValues: d.compactMap { k, v in UInt8(k).map { ($0, v) } })
    }
}

// MARK: - Views

struct SliderRow: View {
    let ch: Channel
    @Binding var value: Double
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: ch.icon)
                .font(.system(size: ch.icon == "circle.fill" ? 9 : 12))
                .foregroundStyle(ch.tint)
                .shadow(color: .black.opacity(0.35), radius: 0.6)
                .frame(width: 16)
            ColorSlider(value: $value, tint: ch.tint)
            Text("\(Int(value))")
                .font(.system(size: 12, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 26, alignment: .trailing)
        }
        .help("\(ch.name) — double-click: 50 %")
    }
}

/// Custom-drawn slider: thin track, fill in the channel's color, white knob.
struct ColorSlider: View {
    @Binding var value: Double
    let tint: Color
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        GeometryReader { g in
            let knob: CGFloat = 14
            let x = (g.size.width - knob) * CGFloat(value / 100)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12)).frame(height: 4)
                Capsule().fill(tint.gradient).frame(width: x + knob / 2, height: 4)
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))  // stays visible if white on a light background
                Circle().fill(Color.white)
                    .frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.1), lineWidth: 0.5))
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                guard enabled else { return }
                if NSApp.currentEvent?.clickCount == 2 { value = 50; return }   // double-click: 50 %
                let v = Double((d.location.x - knob / 2) / (g.size.width - knob)) * 100
                value = min(100, max(0, v))
            })
        }
        .frame(height: 18)
        .opacity(enabled ? 1 : 0.4)
    }
}

/// Row with a pop-up menu (color mode).
struct PickerRow: View {
    let icon: String, name: String
    let options: [(v: Int, name: String)]
    @Binding var value: Int
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 16)
            Text(name).font(.system(size: 12))
            Spacer()
            Picker(name, selection: $value) {
                // Value not read yet (-1) or not in the list: a neutral choice, so that the menu always has
                // a valid selection.
                if !options.contains(where: { $0.v == value }) { Text("—").tag(value) }
                ForEach(options, id: \.v) { Text($0.name).tag($0.v) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .fixedSize()
        }
    }
}

/// Row with clickable levels (sharpness 0–4).
struct StepRow: View {
    let icon: String, name: String, count: Int
    @Binding var value: Int
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 16)
            Text(name).font(.system(size: 12))
            Spacer()
            HStack(spacing: 3) {
                ForEach(0..<count, id: \.self) { i in
                    Button { value = i } label: {
                        Text("\(i)")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .frame(width: 24, height: 20)
                            .foregroundStyle(i == value ? Color.white : Color.secondary)
                            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(i == value ? Color.accentColor : Color.primary.opacity(0.08)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct PresetSlot: View {
    let index: Int
    @ObservedObject var m: Model

    var body: some View {
        let p = m.presets[index]
        Button {
            if p == nil { m.save(index) } else { m.apply(index) }
        } label: {
            HStack(spacing: 6) {
                if m.justSaved == index {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.green)
                } else if let p {
                    Circle().fill(swatch(p)).frame(width: 10, height: 10)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.5))
                } else {
                    Image(systemName: "plus").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                }
                Text("P\(index + 1)").font(.system(size: 12, weight: .semibold, design: .rounded))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(p == nil ? Color.clear : Color.primary.opacity(0.08)))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(p == nil ? 0.4 : 0),
                                  style: StrokeStyle(lineWidth: 1, dash: [3])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Save current settings here") { m.save(index) }
            if p != nil { Button("Clear P\(index + 1)") { m.clear(index) } }
        }
        .help(helpText(p))
    }

    func helpText(_ p: Values?) -> String {
        guard let p else { return "Save current settings to P\(index + 1)" }
        let v = allChannels.compactMap { ch in p[ch.code].map { "\(ch.name) \($0)" } }.joined(separator: " · ")
        let mode = modes.first { $0.v == (p[kMode] ?? kPresetUser) }?.name ?? "?"
        let sharp = p[kSharp].map { " · Sharpness \($0)" } ?? ""
        return "Mode \(mode) · \(v)\(sharp)\nClick: apply — right-click: replace or clear"
    }
}

// MARK: - Menu bar

final class AppDelegate: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let model = Model()
    private var abonnementMiseAJour: AnyCancellable?

    func applicationDidFinishLaunching(_ n: Notification) {
        // at launch: turns off a sharp picture preview (virtual EDID) left on by a run that did not end normally
        _ = CorrectifFlouModel.shared
        // once: the first and the last images saved by an earlier EdgeBar join the firmware copies (tried again if it fails)
        if !UserDefaults.standard.bool(forKey: "copiesReunies") {
            DispatchQueue.global(qos: .utility).async {
                do {
                    try SauvegardeFirmware.reunir(ancien: CorrectifFlouModel.dossier)
                    UserDefaults.standard.set(true, forKey: "copiesReunies")
                } catch { Journal.ecrire("firmware copies: \(error)") }
            }
        }
        EdgeLogoReader.supprimerAncienneCopie()   // no copy of the screen is kept on the Mac any more
        FenetreEdge.shared.model = model
        FenetreEdge.shared.avantAffichage = { [weak self] in
            self?.model.updateConnection()
            self?.updateIcon()
            self?.model.reload()
        }
        // "--essai-maj [menu | sparkle]": plays the update path on its own (testing, see MisesAJour.lancerEssai)
        if let i = CommandLine.arguments.firstIndex(of: "--essai-maj") {
            let suite = CommandLine.arguments.dropFirst(i + 1).first
            MisesAJour.shared.lancerEssai(suite == "menu" ? .menu : suite == "sparkle" ? .sparkle : .fenetre)
        }
        MisesAJour.shared.demarrer()   // release builds only (see MisesAJour.swift)
        NexusWorld.shared.demarrer(model)   // Nexus World: installed, then kept up to date from its public releases
        // while an update downloads, the menu bar icon carries the same green line as the window
        abonnementMiseAJour = MisesAJour.shared.$etat.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateIcon() }
        installerMenu()
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])   // right-click: menu with Quit
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.model.updateConnection()
            self?.updateIcon()
        }
        // Light or dark menu bar (theme, or wallpaper: the translucent bar follows its brightness): the icon is drawn
        // again each time, in the appearance of the bar it is drawn in (see menuBarIcon). No observer of the button's
        // appearance: drawing the icon into each display's bar changes that appearance, and setting the image again on
        // each change kept the main thread busy (≈ 100 % CPU) with bars of different appearances.
        updateIcon()
        // Launch with "--panneau [logo]": opens the window on the Boot logo page, with that logo selected (testing)
        if let i = CommandLine.arguments.firstIndex(of: "--panneau") {
            if i + 1 < CommandLine.arguments.count { BootLogoModel.shared.preselection(CommandLine.arguments[i + 1]) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { FenetreEdge.shared.show(page: .logo) }
        }
        // "--fenetre [image|nettete|firmware]": opens the window at launch, on that page if asked (testing)
        if let i = CommandLine.arguments.firstIndex(of: "--fenetre") {
            let nom = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : ""
            let page: PageFiche? = nom == "image" ? .image : nom == "nettete" ? .nettete : nom == "firmware" ? .firmware : nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { FenetreEdge.shared.show(page: page) }
        }
        // "--base <file>": base supplied as a file (development tool), verified like a read
        if let i = CommandLine.arguments.firstIndex(of: "--base"), i + 1 < CommandLine.arguments.count {
            BootLogoModel.shared.importerBase(URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        }
        // "--logo-origine <file>": original Corsair logo taken from an earlier image of this screen (development tool)
        if let i = CommandLine.arguments.firstIndex(of: "--logo-origine"), i + 1 < CommandLine.arguments.count {
            BootLogoModel.shared.importerLogoOrigine(URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        }
        // "--reinit": opens the reset window (choice only, nothing is started) (testing)
        if CommandLine.arguments.contains("--reinit") { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.model.askReset() } }
        // "--essai-base": full read of the display's image, verified, compared to the base, NOT saved (testing)
        if CommandLine.arguments.contains("--essai-base") { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { BootLogoModel.shared.lireBase(essai: true) } }
    }

    /// Menu bar icon: the XENEON EDGE ultra-wide widget bar (without stand), with
    /// three tiles. The connection status is built into the icon: the middle tile is green when
    /// the display is connected, red otherwise. The rest follows the bar's appearance AT DRAWING TIME
    /// (`NSAppearance.currentDrawing()`), not the one read when the image was created.
    static func menuBarIcon(connected: Bool, progression: Double? = nil) -> NSImage {
        let dot = connected ? NSColor.systemGreen : NSColor.systemRed
        let size = NSSize(width: 22, height: 15)
        let img = NSImage(size: size, flipped: false) { _ in
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let fg = dark ? NSColor.white : NSColor.black
            fg.set()
            // Bar outline (aspect ratio close to 2560 × 720)
            let frame = NSRect(x: 1, y: 4, width: 20, height: 7)
            let outline = NSBezierPath(roundedRect: frame, xRadius: 2, yRadius: 2)
            outline.lineWidth = 1.4
            outline.stroke()
            // Three tiles; the middle one carries the status color
            let n = 3, pad: CGFloat = 2.4, gap: CGFloat = 1.5
            let tw = (frame.width - 2 * pad - CGFloat(n - 1) * gap) / CGFloat(n)
            let th = frame.height - 2 * pad
            for i in 0..<n {
                (i == 1 ? dot : fg).set()
                let r = NSRect(x: frame.minX + pad + CGFloat(i) * (tw + gap), y: frame.minY + pad, width: tw, height: th)
                NSBezierPath(roundedRect: r, xRadius: 0.8, yRadius: 0.8).fill()
            }
            // update downloading: a green line under the bar, filling from left to right
            if let p = progression {
                NSColor.systemGreen.set()
                NSBezierPath(roundedRect: NSRect(x: frame.minX, y: 0.5, width: max(1.6, frame.width * p), height: 1.6),
                             xRadius: 0.8, yRadius: 0.8).fill()
            }
            return true
        }
        img.accessibilityDescription = "XENEON EDGE"
        // Never cached: drawn again for each bar, light or dark, with that bar's appearance.
        img.cacheMode = .never
        return img   // not a "template" image: keeps the status color
    }

    func updateIcon() {
        guard let b = item.button else { return }
        b.image = Self.menuBarIcon(connected: model.connected, progression: MisesAJour.shared.progression)
        b.imagePosition = .imageOnly
        b.needsDisplay = true
        b.toolTip = model.connected ? "XENEON EDGE connected" : "XENEON EDGE disconnected"
    }

    /// Quitting removes the local sharp picture preview (virtual EDID) and the test pattern.
    func applicationWillTerminate(_ notification: Notification) {
        if model.testPattern != 0 { model.showTestPattern(0) }   // ⌘Q too: do not leave the display on a pattern
        MotifDamier.shared.fermer()
        CorrectifFlouModel.shared.arreterApercu()
    }

    /// No quitting while the logo is being written: the microcontroller would wait forever for the rest. Nor while the touch
    /// panel firmware is installed: the panel would stay on its bootloader, without touch, until it is installed again.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard EdgeFlasher.ecritureEnCours || CorrectifFlouModel.shared.enCours || DalleModel.ecritureEnCours else { return .terminateNow }
        let a = NSAlert()
        a.messageText = MilieuApp.enCours ? "Corsair firmware update in progress"
            : DalleModel.ecritureEnCours ? "Touch panel firmware installation in progress"
            : CorrectifFlouModel.shared.enCours ? "Sharp picture fix in progress" : "Logo write in progress"
        a.informativeText = "Wait for it to finish (a few minutes\(MilieuApp.enCours ? "" : " at most")) before quitting the app."
        a.runModal()
        return .terminateCancel
    }

    /// Menu bar icon: opens the EdgeBar window, or closes it when it is in front. Right-click (or Control-click):
    /// a small menu to open the window or quit.
    @objc func toggle() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true { menuContextuel(); return }
        FenetreEdge.shared.basculer()
    }

    private func menuContextuel() {
        let menu = NSMenu()
        let ouvrir = NSMenuItem(title: "Open EdgeBar", action: #selector(ouvrirFenetre), keyEquivalent: "")
        ouvrir.target = self
        menu.addItem(ouvrir)
        menu.addItem(MisesAJour.shared.elementMenu())
        menu.addItem(.separator())
        let quitterElement = NSMenuItem(title: "Quit EdgeBar", action: #selector(quitterDepuisMenu), keyEquivalent: "")
        quitterElement.target = self
        menu.addItem(quitterElement)
        // shown under the icon like any menu bar menu, then detached so that a left click opens the window again
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    @objc private func ouvrirFenetre() { FenetreEdge.shared.show() }
    @objc private func quitterDepuisMenu() { quitter() }

    /// Dock icon clicked (shown while the window is open, e.g. once it is minimized): the window again.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { FenetreEdge.shared.show() }
        return true
    }

    /// ⌘Q: the user chooses between closing only the window (EdgeBar keeps running in the menu bar, with touch,
    /// auto-rotation and the Dock at the bottom) and really quitting.
    @objc func demanderQuitter(_ sender: Any?) {
        let a = NSAlert()
        a.messageText = "Close the window or quit EdgeBar?"
        a.informativeText = "With the window closed, EdgeBar keeps running in the menu bar: touch on the Edge, auto-rotation and the Dock at the bottom keep working. Quitting EdgeBar stops them until you open it again."
        a.addButton(withTitle: "Close Window")
        a.addButton(withTitle: "Quit EdgeBar")
        a.addButton(withTitle: "Cancel")
        let choix: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            switch r {
            case .alertFirstButtonReturn:
                DispatchQueue.main.async { FenetreEdge.shared.window?.performClose(nil) }   // once the alert is gone
            case .alertSecondButtonReturn:
                self?.quitter()
            default: break
            }
        }
        if let w = FenetreEdge.shared.window, w.isVisible, w.attachedSheet == nil {
            a.beginSheetModal(for: w, completionHandler: choix)
        } else {
            choix(a.runModal())
        }
    }

    /// Really quits (Quit EdgeBar button, or the choice above).
    func quitter() {
        if model.testPattern != 0 { model.showTestPattern(0) }   // do not leave the display on a pattern
        NSApp.terminate(nil)
    }

    /// Menus shown in the menu bar while the window is open (EdgeBar is then in the Dock and in Cmd-Tab).
    func installerMenu() {
        let principal = NSMenu()
        func menu(_ titre: String, _ elements: [NSMenuItem]) -> NSMenu {
            let m = NSMenu(title: titre)
            elements.forEach(m.addItem)
            let porteur = NSMenuItem()
            porteur.submenu = m
            principal.addItem(porteur)
            return m
        }
        func element(_ titre: String, _ action: Selector, _ touche: String) -> NSMenuItem {
            NSMenuItem(title: titre, action: action, keyEquivalent: touche)
        }
        _ = menu("EdgeBar", [
            element("About EdgeBar", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            MisesAJour.shared.elementMenu(),
            .separator(),
            element("Hide EdgeBar", #selector(NSApplication.hide(_:)), "h"),
            .separator(),
            element("Quit EdgeBar…", #selector(AppDelegate.demanderQuitter(_:)), "q"),
        ])
        _ = menu("Edit", [
            element("Copy", #selector(NSText.copy(_:)), "c"),
            element("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        let fenetres = menu("Window", [
            element("Close", #selector(NSWindow.performClose(_:)), "w"),
            element("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        NSApp.mainMenu = principal
        NSApp.windowsMenu = fenetres
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // before the delegate: its model may take a Dock icon for a moment (BarreEdge)
let delegate = AppDelegate()
app.delegate = delegate
app.run()

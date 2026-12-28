// "Sharp picture" page of the EdgeBar window (Display chip › Sharp picture › Check…): one place to check the picture,
// apply the fix and remove it.
//   1. test: the app shows a 1-pixel checkerboard on the Edge; the page shows the two possible results as cards; the user
//      clicks the one that matches what the Edge really shows;
//   2. sharp: nothing to do. Blurry: the fix is explained and proposed (optional preview on this Mac);
//   3. confirmation: what will happen (several restarts of the display chip), red warning, checkbox;
//   4. progress: one line per step, as for the touch panel firmware;
//   5. the fix can be removed from the same page, with the same warning and progress.
// The work itself is in CorrectifFlou.swift (CorrectifFlouModel).
import AppKit
import SwiftUI

final class NetteteDialogue: ObservableObject {
    enum Phase: Equatable { case test, net, flou, confirmation(retirer: Bool), operation, reparation }
    /// The local preview never outlives the result page that turned it on.
    @Published var phase = Phase.test { didSet { if oldValue == .flou && phase != .flou { CorrectifFlouModel.shared.arreterApercu() } } }
    @Published var risqueAccepte = false
    var fermer: () -> Void = {}

    /// Previous page (back arrow), nil on the first page and during an operation.
    var precedente: Phase? {
        switch phase {
        case .test, .operation: return nil
        case .net, .flou, .reparation: return .test
        case .confirmation(let retirer): return retirer ? .test : .flou
        }
    }
    func retour() { if let p = precedente { phase = p; if p == .test { MotifDamier.shared.ouvrir(cle: false) } } }

    func confirmer(retirer: Bool) { risqueAccepte = false; phase = .confirmation(retirer: retirer) }
    func lancer(retirer: Bool) {
        guard risqueAccepte else { return }
        MotifDamier.shared.fermer()
        phase = .operation
        CorrectifFlouModel.shared.lancer(retirer: retirer)
    }
    func reparer() { MotifDamier.shared.fermer(); phase = .operation; CorrectifFlouModel.shared.reparer() }
    /// The pattern stays on the Edge: the preview can be judged on it right away.
    func vu(net: Bool) { phase = net ? .net : .flou }
    /// Back to the test: the pattern is shown on the Edge right away (one step: look, then click).
    func retourTest() { phase = .test; MotifDamier.shared.ouvrir(cle: false) }
}

struct NetteteView: View {
    @ObservedObject var d: NetteteDialogue
    @ObservedObject var c = CorrectifFlouModel.shared
    @ObservedObject var motif = MotifDamier.shared

    var body: some View {
        VStack(spacing: 16) {
            switch d.phase {
            case .test: test
            case .net: net
            case .flou: flou
            case .confirmation(let retirer): confirmation(retirer)
            case .operation: operation
            case .reparation: reparation
            }
        }
        .frame(maxWidth: .infinity)
    }

    @State private var empechement: String?
    var corrige: Bool { c.etat == .corrige }
    /// The microcontroller of this Edge is never used to write, so not to repair either.
    var cableSeul: Bool { VoieEcriture.pour(EdgeFlasher.mcuLu) == .cableSeul }

    // MARK: Shared pieces

    /// Centered heading of a step.
    func entete(_ titre: String, _ texte: String? = nil) -> some View {
        VStack(spacing: 4) {
            Text(titre).font(.system(size: 15, weight: .semibold))
            if let texte { Text(texte).font(.system(size: 12)).foregroundStyle(.secondary) }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 540)
        .frame(maxWidth: .infinity)
    }

    /// Centered result: large symbol, sentence, explanation.
    func resultat(_ icone: String, _ couleur: Color, _ titre: String, _ detail: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icone).font(.system(size: 32)).foregroundStyle(couleur).padding(.bottom, 2)
            Text(titre).font(.system(size: 15, weight: .semibold))
            Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 540)
        .frame(maxWidth: .infinity)
    }

    /// State of the fix in this Edge, at the bottom left of the test and result steps.
    var pastilleEtat: some View {
        let (icone, couleur, texte): (String, Color, String) = {
            switch c.etat {
            case .corrige: return ("checkmark.seal.fill", .green, "Fix written (2560 × 719)")
            case .apercu: return ("eye.fill", .orange, "Preview on this Mac, nothing written")
            case .nonCorrige: return ("circle.dashed", .secondary, "Original setting, no fix")
            case .inconnu: return ("exclamationmark.triangle.fill", .red, "Edge not found as a display")
            }
        }()
        return HStack(spacing: 5) {
            Image(systemName: icone).foregroundStyle(couleur)
            Text(texte).foregroundStyle(.secondary)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .help("State of the sharp picture fix in this Edge")
    }

    var boutonRetrait: some View {
        Button("Remove the fix…") { d.confirmer(retirer: true) }.disabled(!c.peutLancer)
    }

    /// A step of a list (what will happen, how to repair): same rows as the main page.
    func etape(_ icone: String, _ titre: String, _ detail: String) -> some View {
        Ligne(icone: icone, teinte: .gray, titre: titre, sousTitre: detail) {}
    }

    // MARK: 1. Test

    var test: some View {
        VStack(spacing: 16) {
            entete("What does the Edge show?",
                   "It now shows a checkerboard of single black and white pixels. Look at it closely, from about 30\u{00A0}cm, and click what you really see.")
            HStack(alignment: .top, spacing: 14) {
                CarteExemple(flou: false, titre: "Even, fine gray", detail: "The same everywhere") { d.vu(net: true) }
                CarteExemple(flou: true, titre: "Columns and a band", detail: "Light and dark vertical stripes, a blurrier band in the middle") { d.vu(net: false) }
            }
            .fixedSize(horizontal: false, vertical: true)
            if c.etat == .inconnu {
                VStack(spacing: 6) {
                    Text("The Edge is not found as a display: check its video cable.").font(.system(size: 11)).foregroundStyle(.red)
                    if c.puceSansImage && CorrectifFlouModel.derniereImageLue() != nil {
                        HStack {
                            Text("Black screen after an interrupted write?").font(.system(size: 11))
                            Button("Repair…") { d.phase = .reparation }.controlSize(.small).disabled(!c.peutLancer)
                        }
                    }
                }
            }
            Text("Some XENEON EDGE units stretch the picture they receive by a fraction of a pixel, which makes it slightly blurry.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 540)
            HStack {
                pastilleEtat
                Spacer()
                if corrige { boutonRetrait }
                Button("Done") { d.fermer() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    // MARK: 2. Result

    var net: some View {
        VStack(spacing: 18) {
            resultat("checkmark.circle.fill", .green,
                     corrige ? "The fix works: your Edge shows a sharp picture." : "No problem: your Edge shows a sharp picture.",
                     corrige ? "Nothing more to do. You can remove the fix from this page at any time."
                             : "Its panel receives exactly one pixel per pixel. Nothing to do.")
            HStack {
                pastilleEtat
                Spacer()
                if corrige { boutonRetrait }
                Button("Done") { d.fermer() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(.top, 4)
    }

    @ViewBuilder var flou: some View {
        if corrige {
            VStack(spacing: 18) {
                resultat("exclamationmark.triangle.fill", .orange, "The fix is written, but the picture still looks blurry.",
                         "This fix may not suit this unit. You can remove it: the Edge then goes back to its original setting.")
                HStack {
                    pastilleEtat
                    Spacer()
                    Button("Done") { d.fermer() }
                    Button("Remove the fix…") { d.confirmer(retirer: true) }.keyboardShortcut(.defaultAction).disabled(!c.peutLancer)
                }
            }
            .padding(.top, 4)
        } else {
            VStack(spacing: 16) {
                resultat("exclamationmark.triangle.fill", .orange, "Your Edge stretches the picture: it is slightly blurry.",
                         "The fix sends it exactly one pixel per pixel of its panel.")
                Groupe(titre: "The fix") {
                    etape("rectangle.on.rectangle", "Asks the Mac for 2560 × 719 at 60 Hz",
                          "Instead of 2560 × 720, with a timing that sends exactly one pixel per pixel of the panel.")
                    Separateur()
                    etape("memorychip", "Only the preferred mode in the screen's EDID changes",
                          "The boot logo and the settings stay as they are.")
                    Separateur()
                    etape("cable.connector", "Works for every computer connected over USB-C",
                          "Without the app. You can remove it from this page.")
                }
                Groupe(titre: "Optional") {
                    Ligne(icone: "eye.fill", teinte: .blue, titre: "Try it on this Mac first",
                          sousTitre: c.etat == .apercu
                              ? "Preview on: look at the pattern on the Edge, it should now be an even gray. Nothing is written to the screen."
                              : "Applies the fix on this Mac only, right away, on the pattern shown on the Edge. Nothing is written to the screen; it is removed as soon as you leave this step or quit the app.",
                          couleurSousTitre: c.etat == .apercu ? .orange : .secondary) {
                        Button(c.etat == .apercu ? "Stop the preview" : "Preview the fix") { c.basculerApercu() }
                            .disabled(!CorrectifFlou.apercuPossible || c.enCours)
                    }
                }
                HStack {
                    pastilleEtat
                    Spacer()
                    Button("Done") { d.fermer() }
                    Button("Fix it…") { d.confirmer(retirer: false) }.keyboardShortcut(.defaultAction).disabled(!c.peutLancer)
                }
            }
        }
    }

    // MARK: 3. Confirmation

    func confirmation(_ retirer: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            entete(retirer ? "Remove the sharp picture fix" : "Apply the sharp picture fix",
                   (retirer ? "The Edge goes back to its original preferred mode (2560 × 720)." : "The Edge will ask for 2560 × 719.")
                   + " The boot logo and the settings stay as they are. About\u{00A0}2\u{00A0}minutes.")
            Groupe(titre: "What will happen") {
                etape("square.and.arrow.down", "1. Read the display chip's whole image", "≈ 45 s, Edge picture off")
                Separateur()
                etape("arrow.clockwise", "2. The display chip restarts", "Picture back, the Edge reconnects")
                Separateur()
                etape("square.and.pencil", "3. Write the image with the change", "15 s to 1 min, Edge picture off")
                Separateur()
                etape("arrow.clockwise", "4. The display chip restarts", "Picture back")
                Separateur()
                etape("checkmark.seal", "5. Check", "A few seconds, Edge picture off")
            }
            Text("The Edge's picture goes off and comes back several times, and windows may move between displays: this is normal.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            AvertissementNettete(retirer: retirer)
            if cableSeul { ConseilMiseAJour() }
            AvisConditions(empechement: $empechement)
            Toggle(isOn: $d.risqueAccepte) {
                Text("I understand: I change the memory of the Edge's display chip at my own risk and I lose the Corsair warranty.")
                    .font(.system(size: 11, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            HStack {
                Spacer()
                Button("Cancel") { d.retour() }.keyboardShortcut(.cancelAction)
                Button(retirer ? "Remove the fix" : "Apply the fix") { d.lancer(retirer: retirer) }
                    .keyboardShortcut(.defaultAction).disabled(!d.risqueAccepte || !c.peutLancer || empechement != nil)
            }
        }
    }

    // MARK: 4. Progress

    var operation: some View {
        VStack(spacing: 16) {
            entete(c.reparation ? "Repairing the Edge" : c.retrait ? "Removing the fix" : "Applying the fix",
                   c.enCours ? "Do not unplug the Edge or put the Mac to sleep." : nil)
            let etapes: [CorrectifFlouModel.Etape] = c.reparation ? [.ecriture, .redemarrageFinal] : CorrectifFlouModel.Etape.allCases
            VStack(spacing: 0) {
                ForEach(Array(etapes.enumerated()), id: \.element) { i, e in
                    if i > 0 { Separateur() }
                    ligneEtape(e)
                }
            }
            .background(FondGroupe())
            if c.enCours {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Its picture goes off and comes back several times, and windows may move between displays: this is normal.")
                        .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.1)))
            }
            switch c.operation {
            case .fini(let m):
                resultat("checkmark.circle.fill", .green, m,
                         c.retrait ? "You can check the picture again with the test pattern." : "Check it: the test pattern should now look like an even gray.")
            case .echec(let e, let m):
                if !c.reparation && (e ?? .lecture) < .ecriture {
                    resultat("xmark.octagon.fill", .red, m, "Nothing was written to the screen.")
                } else if cableSeul {
                    resultat("xmark.octagon.fill", .red, m, VoieEcriture.reparationImpossible)
                } else {
                    resultat("xmark.octagon.fill", .red, m, "The Edge may show no picture: repair it below.")
                    reparationEtapes
                }
            default: EmptyView()
            }
            HStack {
                if case .fini = c.operation { Button("Check the picture") { d.retourTest() } }
                if case .echec(let e, _) = c.operation, !cableSeul, c.reparation || (e ?? .lecture) >= .ecriture {
                    Button("Repair") { d.reparer() }.disabled(!c.peutLancer || CorrectifFlouModel.derniereImageLue() == nil)
                }
                Spacer()
                Button("Done") { d.fermer() }.keyboardShortcut(.defaultAction).disabled(c.enCours)
            }
        }
    }

    /// One step of the operation: state, name, and progress while it runs.
    func ligneEtape(_ e: CorrectifFlouModel.Etape) -> some View {
        HStack(spacing: 10) {
            Group {
                switch etat(e) {
                case .attente: Image(systemName: "circle").foregroundStyle(.tertiary)
                case .enCours: ProgressView().controlSize(.small)
                case .fait: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .echec: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                }
            }
            .font(.system(size: 15))
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 4) {
                Text(e.nom).font(.system(size: 13)).foregroundStyle(etat(e) == .attente ? .secondary : .primary)
                if case .enCours(let p?) = etat(e) { ProgressView(value: p).controlSize(.small) }
            }
            Spacer(minLength: 8)
            if case .enCours(let p?) = etat(e) {
                Text("\(Int(p * 100)) %").font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(minHeight: 40)
    }

    // MARK: 5. Repair

    var reparationEtapes: some View {
        Groupe(titre: "To repair") {
            etape("powerplug", "1. Unplug EVERY cable of the Edge for 10 s", "USB-C, and power if any")
            Separateur()
            etape("cable.connector", "2. Plug them back", "The Edge stays black: normal")
            Separateur()
            etape("wrench.and.screwdriver", "3. Click Repair", "≈ 1 min, writes back the image read before")
        }
    }

    var reparation: some View {
        VStack(alignment: .leading, spacing: 16) {
            entete("Repair the Edge", "About 1 minute.")
            Text("If the Edge stays black after an interrupted write, its display chip no longer has a complete image. The app writes back the image it read from the screen before that write, through the Edge's microcontroller. It first checks that the display chip really answers nothing: if it answers, nothing is written.")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            if let s = CorrectifFlouModel.derniereImageLue() {
                Text("Image: \(s.url.lastPathComponent)").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            }
            reparationEtapes
            AvertissementNettete(retirer: true)
            AvisConditions(empechement: $empechement)   // only shown: a black Edge can always be repaired
            HStack {
                Spacer()
                Button("Cancel") { d.retour() }.keyboardShortcut(.cancelAction)
                Button("Repair") { d.reparer() }.keyboardShortcut(.defaultAction)
                    .disabled(!c.peutLancer || CorrectifFlouModel.derniereImageLue() == nil)
            }
        }
    }

    enum EtatLigne: Equatable { case attente, enCours(Double?), fait, echec }
    func etat(_ e: CorrectifFlouModel.Etape) -> EtatLigne {
        switch c.operation {
        case .enCours(let cur, let p): return e < cur ? .fait : e == cur ? .enCours(p) : .attente
        case .fini: return .fait
        case .echec(let cur, _): guard let cur else { return e == .lecture ? .echec : .attente }; return e < cur ? .fait : e == cur ? .echec : .attente
        case .aucune: return .attente
        }
    }
}

/// One of the two possible results of the test, as a large card to click. The picture is drawn one image pixel per
/// screen pixel: resizing a 1-pixel checkerboard would add stripes of its own.
struct CarteExemple: View {
    let flou: Bool
    let titre: String
    let detail: String
    let action: () -> Void
    @Environment(\.displayScale) private var echelle
    @State private var survol = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(decorative: Exemple.image(flou: flou, largeur: 264, hauteur: 80, echelle: echelle), scale: echelle)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.15)))
                VStack(spacing: 3) {
                    Text(titre).font(.system(size: 13, weight: .semibold))
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(FondGroupe())
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: 2).opacity(survol ? 1 : 0))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { survol = $0 }
        .animation(.easeOut(duration: 0.12), value: survol)
        .help("Click if the Edge looks like this")
    }
}

/// Warning shown before writing or removing the fix (same look as the touch panel firmware warning).
struct AvertissementNettete: View {
    let retirer: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Text("Warning: proceed at your own risk").font(.system(size: 13, weight: .bold)).foregroundStyle(.red)
            }
            point("At your own risk.", "This change is neither made nor supported by Corsair. Neither the app nor its authors can be held liable for a screen that stops working.")
            point("You void the warranty.", "Rewriting the memory of the display chip voids the Corsair warranty of the screen.")
            point("Do not interrupt it.", "Unplugging the Edge, putting the Mac to sleep or a power cut during the write leaves the Edge without a picture until the image is written again.")
            point("A copy is kept.", "The image read from the screen is saved in ~/Library/Application Support/EdgeBar/Firmware copies" + (retirer ? "." : ", and the fix can be removed from this page."))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.red.opacity(0.6), lineWidth: 1))
    }

    private func point(_ titre: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("•").font(.system(size: 11, weight: .bold)).foregroundStyle(.red)
            Text({ () -> AttributedString in
                var t = AttributedString(titre + " "); t.font = .system(size: 11, weight: .bold)
                var d = AttributedString(detail); d.font = .system(size: 11)
                return t + d
            }()).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The two possible results of the test, drawn for the cards: `largeur` × `hauteur` points at `echelle` pixels per point.
enum Exemple {
    private static var cache: [String: CGImage] = [:]

    static func image(flou: Bool, largeur: CGFloat, hauteur: CGFloat, echelle: CGFloat) -> CGImage {
        let w = Int(largeur * echelle), h = Int(hauteur * echelle), cle = "\(flou) \(w)×\(h)"
        if let im = cache[cle] { return im }
        var px = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let ny = (Double(y) - Double(h) / 2) / Double(h)
            let bande = exp(-pow(ny / 0.14, 2))                       // blurrier band in the middle
            for x in 0..<w {
                let damier: Double = (x + y) & 1 == 0 ? 255 : 0
                if !flou { px[y * w + x] = UInt8(damier); continue }
                let colonne = 0.5 + 0.5 * cos(2 * Double.pi * Double(x) / 18)   // 1: sharp column, 0: smeared column
                let net = colonne * (1 - 0.85 * bande)
                let gris = 150 + 70 * bande                            // a smeared checkerboard looks darker, the band lighter
                px[y * w + x] = UInt8(max(0, min(255, net * damier + (1 - net) * gris)))
            }
        }
        let im = px.withUnsafeMutableBytes { b in
            CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!.makeImage()!
        }
        cache[cle] = im
        return im
    }
}

extension CorrectifFlouModel {
    /// One line on the state of the fix (Sharp picture row of the EdgeBar window).
    var resume: String {
        if enCours { return "Fix in progress…" }
        switch etat {
        case .corrige: return "Fix written (2560 × 719)"
        case .apercu: return "Preview on this Mac"
        case .nonCorrige: return "Is your Edge's picture blurry?"
        case .inconnu: return "Edge not found as a display"
        }
    }
}

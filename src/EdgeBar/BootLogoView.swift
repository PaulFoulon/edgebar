// "Boot logo" page of the EdgeBar window (Display chip › Boot logo): gallery, image import (automatic cropping, scaling and black-and-white
// conversion) and an accurate preview of what the Edge will display. The app always prepares all 4 orientations;
// the preview shows only one (the drawing is the same, rotated).
// "Send to screen" writes the image through EdgeFlasher, on a dedicated thread, after confirmation.
import AppKit
import IOKit.pwr_mgt
import SwiftUI
import CryptoKit
import UniformTypeIdentifiers

// MARK: - Gallery

enum LogoChoix: Hashable {
    case ecran, corsair, smiley, coeur, etoile, lune, eclair, flamme, couronne, tete, chat, patte, fusee, aucun, importe(URL)

    static let galerie: [LogoChoix] = [.corsair, .smiley, .coeur, .etoile, .lune, .eclair, .flamme, .couronne, .tete, .chat, .patte, .fusee, .aucun]

    var nom: String {
        switch self {
        case .ecran: return "On screen"
        case .corsair: return "Corsair"
        case .smiley: return "Smiley"
        case .coeur: return "Heart"
        case .etoile: return "Star"
        case .tete: return "Skull"
        case .lune: return "Moon"
        case .eclair: return "Bolt"
        case .flamme: return "Flame"
        case .couronne: return "Crown"
        case .chat: return "Cat"
        case .patte: return "Paw"
        case .fusee: return "Rocket"
        case .aucun: return "None"
        case .importe(let u): return u.deletingPathExtension().lastPathComponent
        }
    }
}

// MARK: - Importing any image

/// Converts an image into a logo: per-pixel "whiteness" 0–255 (logo = white), cropping to the content,
/// centered scaling into the logo area, then thresholding.
struct ImportLogo {
    let largeur: Int, hauteur: Int
    let blancheur: [UInt8]           // 0 background … 255 logo, at the (reduced) resolution of the source
    let transparente: Bool
    let silhouette: Bool             // transparent and a single color: the shape alone
    let seuilAuto: Int
    let inverseeAuto: Bool

    /// Analyzes the source (once per image): transparency, light or dark background, Otsu threshold.
    init?(_ cg: CGImage) {
        // source reduced to 1200 px at most (fast, plenty for 672×342)
        let s = min(1, 1200 / CGFloat(max(cg.width, cg.height)))
        let W = max(1, Int(CGFloat(cg.width) * s)), H = max(1, Int(CGFloat(cg.height) * s))
        var rgba = [UInt8](repeating: 0, count: W * H * 4)
        let ok = rgba.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: W, height: H))
            return true
        }
        guard ok else { return nil }
        largeur = W; hauteur = H
        var lum = [UInt8](repeating: 0, count: W * H), alpha = [UInt8](repeating: 0, count: W * H), transp = 0
        for i in 0..<W * H {
            let a = Int(rgba[4 * i + 3])
            alpha[i] = UInt8(a)
            if a < 250 { transp += 1 }
            // luminance (Rec. 601) over a white background for transparent areas
            let r = Int(rgba[4 * i]) + 255 - a, g = Int(rgba[4 * i + 1]) + 255 - a, b = Int(rgba[4 * i + 2]) + 255 - a
            lum[i] = UInt8(min(255, (r * 299 + g * 587 + b * 114) / 1000))
        }
        transparente = transp > W * H / 50
        let bl: [UInt8]
        if transparente {
            // Transparent PNG. Solid color (single-color logo): the silhouette becomes the logo.
            // Otherwise (inner details): luminance of the opaque areas, on black; a dark logo is inverted.
            var n = 0, somme = 0, somme2 = 0
            for i in 0..<W * H where alpha[i] >= 128 { let l = Int(lum[i]); n += 1; somme += l; somme2 += l * l }
            let moyenne = n > 0 ? Double(somme) / Double(n) : 0
            let ecart = n > 0 ? (Double(somme2) / Double(n) - moyenne * moyenne).squareRoot() : 0
            if ecart < 25 {
                blancheur = alpha; seuilAuto = 128; inverseeAuto = false; silhouette = true
                return
            }
            silhouette = false
            let inv = moyenne < 100
            inverseeAuto = inv
            bl = (0..<W * H).map { i in
                let a = Int(alpha[i]), l = Int(lum[i])
                // lum is computed over a white background: remove that background, then weight by opacity
                let surNoir = a == 0 ? 0 : max(0, min(255, (l - (255 - a)) * 255 / max(a, 1)))
                return UInt8((inv ? 255 - surNoir : surNoir) * a / 255)
            }
        } else {
            silhouette = false
            // Opaque image: background = dominant color of the edges; if it is light, invert (dark logo on a light background).
            var bord = 0, nb = 0
            for x in 0..<W { bord += Int(lum[x]) + Int(lum[(H - 1) * W + x]); nb += 2 }
            for y in 0..<H { bord += Int(lum[y * W]) + Int(lum[y * W + W - 1]); nb += 2 }
            inverseeAuto = bord / nb > 127
            bl = inverseeAuto ? lum.map { 255 - $0 } : lum
        }
        blancheur = bl
        // Otsu threshold
        var hist = [Int](repeating: 0, count: 256)
        for v in bl { hist[Int(v)] += 1 }
        let total = bl.count
        let somme = (0..<256).reduce(0.0) { $0 + Double($1 * hist[$1]) }
        var sB = 0.0, wB = 0, meilleur = 0.0, t = 128
        for i in 0..<256 {
            wB += hist[i]; if wB == 0 { continue }
            let wF = total - wB; if wF == 0 { break }
            sB += Double(i * hist[i])
            let mB = sB / Double(wB), mF = (somme - sB) / Double(wF)
            let v = Double(wB) * Double(wF) * (mB - mF) * (mB - mF)
            if v > meilleur { meilleur = v; t = i + 1 }
        }
        seuilAuto = max(1, min(254, t))
    }

    /// 672×342 drawing: cropped to the content (2 % margin), scaled without distortion into the logo area
    /// (`taille` % of 640×330), centered, then thresholded.
    func dessin(seuil: Int, inverser: Bool, taille: Double) -> BootLogo.Pixels {
        let W = largeur, H = hauteur
        let src = inverser ? blancheur.map { 255 - $0 } : blancheur
        // bounding box of the content (pixels above the threshold)
        var x0 = W, y0 = H, x1 = -1, y1 = -1
        for y in 0..<H { for x in 0..<W where Int(src[y * W + x]) >= seuil { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        let vide = [[UInt8]](repeating: [UInt8](repeating: 0, count: BootLogo.largeur), count: BootLogo.hauteur)
        guard x1 >= x0, y1 >= y0 else { return vide }
        let m = Int(Double(max(x1 - x0, y1 - y0)) * 0.02)
        x0 = max(0, x0 - m); y0 = max(0, y0 - m); x1 = min(W - 1, x1 + m); y1 = min(H - 1, y1 + m)
        let cw = x1 - x0 + 1, ch = y1 - y0 + 1
        // cropped grayscale image (anti-aliased), drawn to scale in the final context
        var recadre = [UInt8](repeating: 0, count: cw * ch)
        for y in 0..<ch { for x in 0..<cw { recadre[y * cw + x] = src[(y0 + y) * W + x0 + x] } }
        guard let prov = CGDataProvider(data: Data(recadre) as CFData),
              let im = CGImage(width: cw, height: ch, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: cw, space: CGColorSpaceCreateDeviceGray(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: prov, decode: nil,
                               shouldInterpolate: true, intent: .defaultIntent) else { return vide }
        let LW = BootLogo.largeur, LH = BootLogo.hauteur
        let boxW = 640 * taille / 100, boxH = 330 * taille / 100
        let e = min(boxW / Double(cw), boxH / Double(ch))
        let w = Double(cw) * e, h = Double(ch) * e
        var gris = [UInt8](repeating: 0, count: LW * LH)
        gris.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: LW, height: LH, bitsPerComponent: 8, bytesPerRow: LW,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.interpolationQuality = .high
            ctx.draw(im, in: CGRect(x: (Double(LW) - w) / 2, y: (Double(LH) - h) / 2, width: w, height: h))
        }
        return (0..<LH).map { y in (0..<LW).map { x in Int(gris[y * LW + x]) >= seuil ? 1 : 0 } }
    }
}

// MARK: - Model

final class BootLogoModel: ObservableObject {
    static let shared = BootLogoModel()
    @Published private(set) var choix: LogoChoix = .corsair
    /// Logo currently in the screen. NEVER saved (it can be changed from another computer): known only after the base
    /// image read, a logo write, or a read asked by the user during this session; forgotten as soon as the Edge is
    /// unplugged. The app never reads the logo on its own: reading the display chip makes it restart.
    enum Lecture: Equatable { case inconnue, enCours, lue(String), echec(String) }
    @Published private(set) var lecture: Lecture = .inconnue
    @Published private(set) var logoEcran: CGImage?
    var logoConnu: Bool { if case .lue = lecture { return true }; return false }
    /// Drawing read from the screen (this session only), and true if the selection is already that logo.
    private var pixelsEcran: BootLogo.Pixels?
    @Published private(set) var dejaSurEcran = false
    /// Screen logo not in the gallery (imported, or written elsewhere): "On screen" thumbnail.
    var ecranHorsGalerie: Bool { if case .lue(let n) = lecture { return !LogoChoix.galerie.contains { $0.nom == n } }; return false }
    var galerieAffichee: [LogoChoix] {
        (ecranHorsGalerie ? [.ecran] : []) + LogoChoix.galerie.filter { $0 != .corsair || baseLocale?.imageCorsair != nil }
    }
    /// Screen restarting after a read or a write: the panel shows a wait, not "Disconnected".
    @Published private(set) var redemarrageDepuis: Date?
    private var observateurEcrans: NSObjectProtocol?

    func debutRedemarrage(duree: Double = 90) {
        let d = Date()
        redemarrageDepuis = d
        DispatchQueue.main.asyncAfter(deadline: .now() + duree) { [weak self] in if self?.redemarrageDepuis == d { self?.redemarrageDepuis = nil } }
    }
    func finRedemarragePossible() {
        guard redemarrageDepuis != nil, lecture != .enCours, !ecritureActive else { return }
        if NSScreen.screens.contains(where: { $0.localizedName.contains("XENEON EDGE") }) { redemarrageDepuis = nil }
    }
    private var branchement: EdgeBranchement?
    /// USB arrivals ignored for a while (the Edge reconnects after a read or a write of its display chip).
    func ignorerBranchement(secondes: Double) { branchement?.ignorerJusqua = Date().addingTimeInterval(secondes) }
    @Published var seuil: Double = 128 { didSet { if !reglageInterne { recalculer() } } }
    @Published var taille: Double = 100 { didSet { if !reglageInterne { recalculer() } } }
    @Published var inverser = false { didSet { if !reglageInterne { recalculer() } } }
    @Published private(set) var apercu: CGImage?
    @Published private(set) var erreur: String?
    @Published private(set) var note: String?
    @Published private(set) var calcul = false
    @Published private(set) var vignettes: [LogoChoix: CGImage] = [:]
    private(set) var resultat: BootLogo.Resultat?
    private var importe: ImportLogo?

    enum Envoi: Equatable { case aucun, enCours(EtapeEnvoi, Double?), fini(String), echec(String) }
    @Published private(set) var envoi: Envoi = .aucun
    /// Name of the logo being written (progress banner of the panel).
    @Published private(set) var envoiNom = ""
    /// The page asks to confirm the write of the chosen logo.
    @Published var confirmation = false
    var ecritureActive: Bool { if case .enCours = envoi { return true }; return false }
    private var reglageInterne = false
    /// Base image of the display chip, read once from the screen (no Corsair firmware in the app).
    @Published private(set) var baseLocale: BaseLocale?
    var base: [UInt8]? { baseLocale?.image }
    var profil: BootLogo.Profil { baseLocale?.profil ?? BootLogo.profil0501 }
    var baseErreur: String? { baseLocale == nil ? "Base image not yet read from the screen." : nil }
    /// Base image read in progress (0…1), and its error, if any.
    @Published private(set) var progressionBase: Double?
    @Published private(set) var erreurBase: String?
    private var generation = 0
    private let file = DispatchQueue(label: "bootlogo", qos: .userInitiated)

    init() {
        baseLocale = BaseLocale.charger()
        calculerVignettes()
        recalculer()
        observateurEcrans = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            // the screen is back: give macOS 2 s to show it again
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.finRedemarragePossible() }
        }
        branchement = EdgeBranchement(depart: { [weak self] in self?.edgeDebranche() })
        // chip left stuck in read mode (black screen): get it out
        DDC.queue.async { if EdgeLogoReader.sortirSiBloquee() { NSLog("EdgeBar: display chip taken out of ISP mode at launch") } }
    }

    private func calculerVignettes() {
        file.async { [weak self] in
            guard let self else { return }
            var v: [LogoChoix: CGImage] = [:]
            for c in LogoChoix.galerie { if let px = self.dessinGalerie(c), let im = BootLogo.image(px) { v[c] = im } }
            DispatchQueue.main.async { self.vignettes = v }
        }
    }

    // MARK: Base image (read once from the screen)

    /// Reads the whole image of the display chip (≈ 45 s, the Edge's picture goes dark), checks it and saves it as
    /// the base. Also gives the logo currently in the screen.
    /// `essai`: full read and check, compared with the existing base, WITHOUT saving it (development).
    func lireBase(essai: Bool = false) {
        guard progressionBase == nil, !ecritureActive, lecture != .enCours, !EdgeFlasher.ecritureEnCours,
              !CorrectifFlouModel.shared.occupe else { return }
        let debut = Date(), journal = Self.journal(), existante = baseLocale
        progressionBase = 0; erreurBase = nil
        lecture = .enCours
        debutRedemarrage(duree: 300)
        branchement?.ignorerJusqua = Date().addingTimeInterval(400)
        Thread {
            var resultat: Result<BaseLocale, Error>
            do {
                // display chip version, over the Corsair channel
                let f = EdgeFlasher()
                let fin = Date().addingTimeInterval(3)
                while !f.present && Date() < fin { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
                guard let version = f.lireVersions().affichage else { throw BaseLocale.Erreur("display chip version unreadable (is the Edge plugged in over USB?)") }
                EdgeLogoReader.lectureEnCours = true
                defer { EdgeLogoReader.lectureEnCours = false }
                let img = try EdgeLogoReader.lireImage(taille: BaseLocale.taille) { p in
                    DispatchQueue.main.async { if self.progressionBase != nil { self.progressionBase = p } }
                }
                let b = try BaseLocale.valider(img, version: version)
                journal(String(format: "base read: %d bytes in %.1f s, %d slice re-read(s), version %@, Corsair logo %@",
                               img.count, Date().timeIntervalSince(debut), EdgeLogoReader.relectures, version, b.corsair ? "present" : "absent"))
                if essai, let e = existante {
                    let zones = b.profil.zones
                    let diff = (0..<img.count).filter { i in img[i] != e.image[i] && !zones.contains { $0.contains(i) } }
                    journal("test: \(diff.count) byte(s) differ from the existing base outside the logo areas — base NOT replaced")
                } else { try b.enregistrer() }
                resultat = .success(essai ? (existante ?? b) : b)
            } catch { resultat = .failure(error) }
            DispatchQueue.main.async {
                self.progressionBase = nil
                self.branchement?.ignorerJusqua = Date().addingTimeInterval(60)
                switch resultat {
                case .success(let b):
                    self.baseLocale = b
                    self.calculerVignettes()
                    // the logo in the screen is the one in the image just read
                    if let px = try? BootLogo.rendu(b.image, b.profil.blocs[0]).0 {
                        self.logoEcranLu(px, octets: Array(b.image[b.profil.blocs[0].adr..<b.profil.blocs[0].finZone]))
                    } else { self.lecture = .inconnue }
                case .failure(let e):
                    journal("base read: FAILED after \(Int(Date().timeIntervalSince(debut))) s: \(e)")
                    self.erreurBase = "\(e)"
                    self.lecture = .inconnue
                }
                self.finRedemarragePossible()
            }
        }.start()
    }

    /// Original Corsair logo taken from another image of THIS screen read earlier (development tool: "--logo-origine
    /// <file>", e.g. a base saved before a logo was changed): it is kept as the backup copy in the base, so that "Corsair"
    /// can be put back and the next logo write stores the copy in the chip. Nothing is written to the screen here.
    func importerLogoOrigine(_ u: URL) {
        guard let b = baseLocale, let d = try? Data(contentsOf: u),
              let autre = try? BaseLocale.valider([UInt8](d), version: b.profil.version), let o = autre.octetsCorsair,
              let img = SecoursLogo.ajouter(b.image, octets: o, profil: b.profil),
              let nb = try? BaseLocale.valider(img, version: b.profil.version), nb.secours == o else {
            erreurBase = "this file holds no original Corsair logo for this display chip version"; return
        }
        try? nb.enregistrer()
        baseLocale = nb; calculerVignettes(); recalculer()
    }

    /// Base supplied as a file (development tool: "--base <file>"), checked like a read.
    func importerBase(_ u: URL) {
        guard let d = try? Data(contentsOf: u) else { erreurBase = "unreadable file"; return }
        for v in BaseLocale.connues.keys {
            if let b = try? BaseLocale.valider([UInt8](d), version: v) { try? b.enregistrer(); baseLocale = b; calculerVignettes(); recalculer(); return }
        }
        erreurBase = "this file does not match any known version"
    }

    /// Identifies the logo read (original Corsair, gallery logo, or custom) and shows it.
    private func logoEcranLu(_ px: BootLogo.Pixels, octets: [UInt8]) {
        var nom = "Custom logo"
        let b = profil.blocs[0]
        if let ic = baseLocale?.imageCorsair, Array(ic[b.adr..<b.finZone]) == octets { nom = LogoChoix.corsair.nom }
        else if let base {
            for c in LogoChoix.galerie where c != .corsair {
                if let d = dessinGalerie(c), let f = try? BootLogo.fabriquer(base: base, dessin: d, profil: profil),
                   let p = try? BootLogo.rendu(f.image, b).0, p == px { nom = c.nom; break }
            }
        }
        logoEcran = BootLogo.image(px)
        pixelsEcran = px
        lecture = .lue(nom)
        choisir(LogoChoix.galerie.first(where: { $0.nom == nom }) ?? .ecran)
    }

    // MARK: Edge unplugged: the logo in the screen is no longer known

    private func edgeDebranche() {
        guard !ecritureActive, lecture != .enCours else { return }
        lecture = .inconnue; logoEcran = nil
    }

    /// Reads the logo in the screen, ON THE USER'S REQUEST only (never on plug-in): the display chip restarts to be
    /// read (picture off a few seconds). Identifies the logo and shows it.
    var peutLireLogo: Bool {
        baseLocale != nil && lecture != .enCours && !ecritureActive && progressionBase == nil
            && !CorrectifFlouModel.shared.occupe && !EdgeFlasher.ecritureEnCours && !DalleModel.ecritureEnCours
    }

    func lireLogo() {
        guard peutLireLogo else { return }
        lecture = .enCours
        debutRedemarrage()
        // the read restarts the chip, and the Edge's USB reconnects: that is not an unplug
        branchement?.ignorerJusqua = Date().addingTimeInterval(90)
        let bloc = profil.blocs[0], journal = Self.journal()
        DDC.queue.async { [weak self] in        // DDC queue: no other I2C exchange with the screen during the read
            let r = Result { () -> (pixels: BootLogo.Pixels, octets: [UInt8]) in
                try EdgeLogoReader.attendreEdgeStable(journal: journal)
                return try EdgeLogoReader.lireLogo(bloc)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.branchement?.ignorerJusqua = Date().addingTimeInterval(60)
                switch r {
                case .success(let l): self.logoEcranLu(l.pixels, octets: l.octets)
                case .failure(let e): journal("logo read: FAILED: \(e)"); self.lecture = .echec("\(e)")
                }
                self.finRedemarragePossible()
            }
        }
    }

    var estImporte: Bool { if case .importe = choix { return true }; return false }

    /// "Corsair" is chosen and the original Corsair logo is known (in the base itself, or in its backup copy): the image
    /// to send is the base with the original logo areas, byte for byte. Sending back a base whose screen already showed
    /// another logo writes that logo, never "Corsair".
    var remiseCorsair: Bool { choix == .corsair && baseLocale?.imageCorsair != nil }

    func choisir(_ c: LogoChoix) { confirmation = false; importe = nil; note = nil; choix = c; envoi = .aucun; recalculer() }

    private func dessinGalerie(_ c: LogoChoix) -> BootLogo.Pixels? {
        switch c {
        case .corsair: return baseLocale?.imageCorsair.flatMap { try? BootLogo.rendu($0, profil.blocs[0]).0 }
        case .smiley:
            guard let u = Bundle.main.url(forResource: "logo_smiley_672x342", withExtension: "png"), let cg = BootLogo.chargerImage(u) else { return nil }
            return BootLogo.dessin(depuis: cg)
        case .coeur: return coeur()
        case .etoile: return etoile()
        case .tete: return teteDeMort()
        case .lune: return lune()
        case .eclair: return eclair()
        case .flamme: return flamme()
        case .couronne: return couronne()
        case .chat: return chat()
        case .patte: return patte()
        case .fusee: return fusee()
        case .aucun: return [[UInt8]](repeating: [UInt8](repeating: 0, count: BootLogo.largeur), count: BootLogo.hauteur)
        case .ecran: return pixelsEcran
        case .importe: return nil
        }
    }

    private func dessinCourant() -> BootLogo.Pixels? {
        if let importe { return importe.dessin(seuil: Int(seuil), inverser: inverser, taille: taille) }
        return dessinGalerie(choix)
    }

    func recalculer() {
        generation += 1
        let g = generation
        guard let base else { erreur = baseErreur; return }
        guard let px = dessinCourant() else { erreur = "Unreadable image."; apercu = nil; return }
        calcul = true
        let corsairChoisi = choix == .corsair, imageCorsair = baseLocale?.imageCorsair
        file.async { [weak self] in
            guard let self else { return }
            var err: String?, res: BootLogo.Resultat?
            let prof = self.profil
            if corsairChoisi, let ic = imageCorsair {
                // the original logo, byte for byte (never re-encoded)
                res = BootLogo.Resultat(image: ic, rapports: [], modifies: (0..<ic.count).filter { ic[$0] != base[$0] }.count)
            } else {
                do { res = try BootLogo.fabriquer(base: base, dessin: px, profil: prof) } catch { err = Self.simplifier("\(error)") }
            }
            let im = BootLogo.image(res.flatMap { try? BootLogo.rendu($0.image, prof.blocs[0]).0 } ?? px)
            DispatchQueue.main.async {
                guard g == self.generation else { return }
                self.calcul = false; self.resultat = res; self.erreur = err; self.apercu = im
                self.dejaSurEcran = res != nil && self.pixelsEcran != nil && (try? BootLogo.rendu(res!.image, self.profil.blocs[0]).0) == self.pixelsEcran
            }
        }
    }

    private static func simplifier(_ e: String) -> String {
        if e.contains("different tiles") || e.contains("exceeds the available space") { return "Too detailed for the available space: reduce the size or simplify the image." }
        return e
    }

    func importer() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.message = "Choose an image: it will be cropped, centered and converted to black and white."
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let u = p.url else { return }
        charger(u)
    }

    /// Imported image: analysis, automatic settings, then the largest size that fits in the available space.
    func charger(_ u: URL) {
        guard let cg = BootLogo.chargerImage(u), let imp = ImportLogo(cg) else { erreur = "Unreadable image."; return }
        importe = imp
        reglageInterne = true
        seuil = Double(imp.seuilAuto); inverser = false; taille = 100
        reglageInterne = false
        choix = .importe(u)
        envoi = .aucun; confirmation = false
        note = imp.silhouette ? "Single-color transparent image: its shape becomes the logo."
            : imp.transparente ? (imp.inverseeAuto ? "Dark transparent image: colors inverted." : "Transparent image: its details are kept.")
            : (imp.inverseeAuto ? "Light background detected: colors inverted." : nil)
        ajusterTaille()
    }

    /// Finds the largest size (30–100 %) that fits in the available space, in the background.
    func ajusterTaille() {
        guard let base, let importe else { return }
        generation += 1
        let g = generation, s = Int(seuil), inv = inverser
        calcul = true
        file.async { [weak self] in
            let prof = self?.profil ?? BootLogo.profil0501
            let tient: (Double) -> Bool = { t in (try? BootLogo.fabriquer(base: base, dessin: importe.dessin(seuil: s, inverser: inv, taille: t), profil: prof)) != nil }
            var t = 100.0
            if !tient(100) {
                var lo = 30.0, hi = 100.0
                if !tient(lo) { t = lo } else {
                    while hi - lo > 2 { let mid = (lo + hi) / 2; if tient(mid) { lo = mid } else { hi = mid } }
                    t = lo.rounded(.down)
                }
            }
            DispatchQueue.main.async {
                guard let self, g == self.generation else { return }
                self.reglageInterne = true; self.taille = t; self.reglageInterne = false
                if t < 100 {
                    let n = "Reduced to \(Int(t)) % to fit in the available space."
                    self.note = self.note.map { $0.contains("Reduced") ? n : $0 + " " + n } ?? n
                }
                self.recalculer()
            }
        }
    }

    // MARK: Sending to the screen

    /// Restores the original Corsair logo (from the base, or from the backup copy kept in the chip), without a
    /// second confirmation. `garderCorrectif: false` (Reset window, "Sharp picture fix" checked): the same write also
    /// removes the sharp picture fix.
    @discardableResult func remettreCorsair(garderCorrectif: Bool = true) -> Bool {
        guard let ic = baseLocale?.imageCorsair, let base, !ecritureActive, lecture != .enCours else { return false }
        choisir(.corsair)
        resultat = BootLogo.Resultat(image: ic, rapports: [], modifies: (0..<ic.count).filter { ic[$0] != base[$0] }.count)
        envoyer(garderCorrectif: garderCorrectif)
        return ecritureActive
    }

    /// Writes the chosen logo, like the sharp picture fix: the screen's whole image is read again first, and ONLY the
    /// logo areas (and the backup copy of the Corsair logo) change in it. Whatever else the screen holds (sharp picture
    /// fix, anything written by another tool) is kept. ≈ 1 min 30 (≈ 2 min 30 when the microcontroller writes), the Edge's picture goes off twice.
    /// `garderCorrectif`: keep the sharp picture fix if the screen has it (default); false: remove it in the same write.
    /// `demander`: only makes the checks, then the page asks for the confirmation (`confirmation`). A copy of the
    /// current firmware is kept first (SauvegardeFirmware).
    func envoyer(demander: Bool = false, garderCorrectif: Bool = true) {
        confirmation = false
        guard let r = resultat, let base, let bl = baseLocale, !ecritureActive, progressionBase == nil,
              !CorrectifFlouModel.shared.occupe, !DalleModel.ecritureEnCours, !EdgeFlasher.ecritureEnCours else { return }
        let prof = profil
        if let e = bl.empechement(mcu: nil) { envoi = .echec(e); return }
        // Checks that need no access to the display chip, before asking anything.
        if let a = CorrectifFlou.ficheUnique(base) {
            guard let recu = CorrectifFlou.edidRecu(), recu.count >= 256 else {
                envoi = .echec("The Edge is not found as a display: connect it to the Mac with its USB-C cable before writing a logo."); return
            }
            guard (try? CorrectifFlou.trouver(base, recu: recu)) == a else {
                envoi = .echec("The display EDID the Mac receives is not the Edge's USB-C one (HDMI connection?): connect the Edge over USB-C to write a logo."); return
            }
            guard let corrige = CorrectifFlouModel.shared.ecranCorrige() else {
                envoi = .echec("Turn the sharp picture preview off (Sharp picture › Check…) before writing a logo."); return
            }
            if corrige && !garderCorrectif && CorrectifFlouModel.descripteurOrigine(adresse: a, version: prof.version) == nil {
                envoi = .echec("The original preferred mode is unknown for this display chip: remove the fix from the Sharp picture page."); return
            }
        }
        if demander { envoi = .aucun; confirmation = true; return }
        if let e = MilieuApp.empechementEcriture { envoi = .echec(e + " Nothing was written."); return }
        // The logo areas to write, prepared on the base (same chip version, same places in the image read again).
        let logo = BootLogo.octetsZones(r.image, prof)
        let corsairConnu = bl.octetsCorsair
        let officiel = remiseCorsair
        let nomEcrit = officiel ? LogoChoix.corsair.nom : (LogoChoix.galerie.contains(choix) ? choix.nom : "Custom logo")
        // main thread: the last microcontroller version read by the app
        let cableSeul = VoieEcriture.pour(EdgeFlasher.mcuLu) == .cableSeul
        let dessinEcrit = try? BootLogo.rendu(r.image, prof.blocs[0]).0
        ecrire(logo: (nomEcrit, dessinEcrit), titre: (officiel ? "official logo" : "custom logo") + (garderCorrectif ? "" : ", sharp picture fix removed"),
               fini: officiel ? "Corsair logo restored." : "Logo written.", attendue: prof.version, averti: cableSeul) { lue, _, _ in
            let p = try Self.preparer(lue: lue, logo: logo, corsair: corsairConnu, profil: prof, garderCorrectif: garderCorrectif)
            return Prete(image: p.image, bilan: p.bilan, version: prof.version)
        }
    }

    /// Puts a saved firmware back (reset window, which shows what it does: no second confirmation). Same steps and same
    /// checks as a logo write. False: it cannot start now.
    @discardableResult func remettreSauvegarde(_ s: SauvegardeFirmware) -> Bool {
        guard !ecritureActive, progressionBase == nil, lecture != .enCours,
              !CorrectifFlouModel.shared.occupe, !DalleModel.ecritureEnCours, !EdgeFlasher.ecritureEnCours else { return false }
        guard let recu = CorrectifFlou.edidRecu(), recu.count >= 256 else {
            envoi = .echec("The Edge is not found as a display: connect it to the Mac with its USB-C cable first."); return false
        }
        guard CorrectifFlouModel.shared.ecranCorrige() != nil else {
            envoi = .echec("Turn the sharp picture preview off (Sharp picture › Check…) first."); return false
        }
        if let e = MilieuApp.empechementEcriture { envoi = .echec(e + " Nothing was written."); return false }
        ecrire(logo: nil, titre: "saved firmware \(s.url.lastPathComponent)", fini: "Saved firmware restored.", attendue: nil,
               averti: VoieEcriture.pour(EdgeFlasher.mcuLu) == .cableSeul) { lue, installee, mcu in
            _ = try CorrectifFlou.trouver(lue, recu: recu)   // connected over USB-C, and really this chip
            let p = try s.preparer(lue: lue, affichage: installee, mcu: mcu) { try EdgeFlasher.verifier(image: $0, base: $1, profil: $2) }
            return Prete(image: p.image, bilan: p.bilan, version: s.version)
        }
        return ecritureActive
    }

    /// What a write sends: the image, what changes in it, and the version the chip has afterwards.
    private struct Prete { let image: [UInt8], bilan: String, version: String }
    /// Makes it from the image just read, the display chip version and the microcontroller version. No device access.
    private typealias Preparation = (_ lue: [UInt8], _ installee: String, _ mcu: String?) throws -> Prete

    /// Starts a write. `logo`: name and drawing of the logo written, nil if it has to be recognized. `attendue`: version the display
    /// chip must have, nil for any.
    private func ecrire(logo ecrit: (nom: String, dessin: BootLogo.Pixels?)?, titre: String, fini: String, attendue: String?, averti: Bool,
                        _ preparation: @escaping Preparation) {
        envoiNom = ecrit?.nom ?? "Saved firmware"
        branchement?.ignorerJusqua = Date().addingTimeInterval(900)   // lifted 60 s after the end
        etapeEnvoi(.lecture, 0)
        debutRedemarrage(duree: 600)
        var assertion: IOPMAssertionID = 0
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                    "Writing the XENEON EDGE logo" as CFString, &assertion)
        let journal = Self.journal()
        let debut = Date()
        Thread {
            var etat: Envoi
            var nouvelleBase: BaseLocale?
            do {
                journal("=== write from the app: " + titre)
                let ecrite = try self.executer(attendue: attendue, averti: averti, preparation: preparation, journal: journal)
                nouvelleBase = try? BaseLocale.valider(ecrite.image, version: ecrite.version)
                journal("=== written in \(Int(Date().timeIntervalSince(debut))) s")
                etat = .fini(fini)
            } catch {
                journal("logo: FAILED after \(Int(Date().timeIntervalSince(debut))) s: \(error)")
                etat = .echec("\(error)")
            }
            DispatchQueue.main.async {
                IOPMAssertionRelease(assertion)
                if case .fini = etat {
                    // the base now matches the screen; the logo is known for this session only (never saved)
                    if let b = nouvelleBase { try? b.enregistrer(); self.baseLocale = b; self.calculerVignettes() }
                    if let ecrit {
                        self.lecture = .lue(ecrit.nom); self.pixelsEcran = ecrit.dessin; self.logoEcran = ecrit.dessin.flatMap(BootLogo.image)
                    } else if let b = nouvelleBase, let px = try? BootLogo.rendu(b.image, b.profil.blocs[0]).0 {
                        self.logoEcranLu(px, octets: Array(b.image[b.profil.blocs[0].adr..<b.profil.blocs[0].finZone]))
                    } else { self.lecture = .inconnue; self.logoEcran = nil }
                    self.recalculer()
                }
                self.branchement?.ignorerJusqua = Date().addingTimeInterval(60)
                self.envoi = etat
                self.finRedemarragePossible()
                CorrectifFlouModel.shared.actualiser()
            }
        }.start()
    }

    /// Reads the display chip and keeps a copy of its firmware, before a Corsair update (which holds the app back
    /// meanwhile). Returns only once the Edge is back and its USB connection has settled. Blocking, off the main thread.
    static func copierFirmware(journal: @escaping (String) -> Void, progression: @escaping (Double) -> Void) throws -> URL {
        try autoreleasepool {
            try EdgeLogoReader.attendreEdgeStable(journal: journal)
            let f = EdgeFlasher()
            let attente = Date().addingTimeInterval(3)
            while !f.present && Date() < attente { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
            guard let version = f.lireVersions().affichage else { throw EdgeFlasher.Erreur("display chip version unreadable: the copy could not be made") }
            let usbAvant = CorrectifFlouModel.idUSB()
            EdgeLogoReader.lectureEnCours = true
            defer { EdgeLogoReader.lectureEnCours = false }
            let lue = try EdgeLogoReader.lireImage(taille: BaseLocale.taille, progression: progression)
            EdgeLogoReader.derniereImage = nil                // the update will change the chip
            let u = try SauvegardeFirmware.enregistrer(lue, version: version)
            _ = try CorrectifFlouModel.canalPret(version: version, usbAvant: usbAvant, journal: journal)
            return u
        }
    }

    /// Steps of a logo write, in order (the panel lists them).
    enum EtapeEnvoi: Int, CaseIterable, Comparable {
        case lecture, preparation, redemarrage, ecriture, verification
        static func < (a: EtapeEnvoi, b: EtapeEnvoi) -> Bool { a.rawValue < b.rawValue }
        var nom: String {
            switch self {
            case .lecture: return "Read the screen's image (picture off)"
            case .preparation: return "Prepare (only the logo changes)"
            case .redemarrage: return "Display chip restarting"
            case .ecriture: return "Write (picture off)"
            case .verification: return "Check"
            }
        }
    }

    private func etapeEnvoi(_ e: EtapeEnvoi, _ p: Double? = nil) {
        let f = { self.envoi = .enCours(e, p) }
        Thread.isMainThread ? f() : DispatchQueue.main.async(execute: f)
    }

    /// The image to write, from the image just read from the screen: the chosen logo in the logo areas, the backup
    /// copy of the Corsair logo kept or added, the sharp picture fix kept or removed; nothing else. The image read must
    /// pass the official check of the base's version, and the write check must accept the result. No device access.
    static func preparer(lue: [UInt8], logo: [UInt8], corsair: [UInt8]?, profil prof: BootLogo.Profil,
                         garderCorrectif: Bool) throws -> (image: [UInt8], bilan: String) {
        let verifiee = try BaseLocale.valider(lue, version: prof.version)
        if let e = verifiee.empechement(mcu: nil) { throw EdgeFlasher.Erreur(e) }
        guard verifiee.profil == prof else { throw EdgeFlasher.Erreur("the logo areas are not where the base has them: read the base again") }
        guard var image = SecoursLogo.remettre(lue, octets: logo, profil: prof) else { throw EdgeFlasher.Erreur("logo areas of an unexpected size") }
        if !garderCorrectif, let a = CorrectifFlou.ficheUnique(image), CorrectifFlou.estCorrige(Array(image[a..<a + 128])) {
            guard let d = CorrectifFlouModel.descripteurOrigine(adresse: a, version: prof.version) else {
                throw EdgeFlasher.Erreur("the original preferred mode is unknown for this display chip (nothing written)")
            }
            image.replaceSubrange(a..<a + 128, with: CorrectifFlou.avecDescripteur(Array(image[a..<a + 128]), d))
        }
        if SecoursLogo.lire(image, profil: prof) == nil, let o = verifiee.octetsCorsair ?? corsair,
           let avec = SecoursLogo.ajouter(image, octets: o, profil: prof) { image = avec }
        return (image, try EdgeFlasher.verifier(image: image, base: lue, profil: prof))
    }

    /// Runs on a dedicated thread: read, prepare, wait for the chip, write, check. Returns what was written.
    private func executer(attendue: String?, averti: Bool, preparation: Preparation,
                          journal: @escaping (String) -> Void) throws -> Prete {
        // 1. versions, then the whole image, read from the screen
        try EdgeLogoReader.attendreEdgeStable(journal: journal)
        let f = EdgeFlasher()
        f.journal = journal
        let attente = Date().addingTimeInterval(3)
        while !f.present && Date() < attente { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        let v = f.lireVersions()
        guard let installee = v.affichage, attendue == nil || installee == attendue else {
            throw EdgeFlasher.Erreur(attendue.map { "the display chip must be on \($0), like the base (read: \(v.affichage ?? "nothing")): read the base again" }
                                     ?? "display chip version unreadable (is the Edge plugged in over USB?)")
        }
        journal("installed: display chip \(installee), microcontroller \(v.mcu ?? "?")")
        switch VoieEcriture.pour(v.mcu) {
        case .complete: break
        case .cableSeul: guard averti else { throw EdgeFlasher.Erreur(VoieEcriture.nonAverti) }
        case .aucune: throw EdgeFlasher.Erreur("microcontroller \(v.mcu ?? "unknown"): version unknown to EdgeBar (nothing written)")
        }
        let usbAvant = CorrectifFlouModel.idUSB()
        let lue: [UInt8]
        do {
            EdgeLogoReader.lectureEnCours = true
            defer { EdgeLogoReader.lectureEnCours = false }
            lue = try EdgeLogoReader.lireImage(taille: BaseLocale.taille) { p in self.etapeEnvoi(.lecture, p) }
        }
        journal("image read: \(lue.count) bytes, \(EdgeLogoReader.relectures) slice re-read(s)")

        // 2. the image read must be this chip's (official image check); only what the preparation allows changes in it
        etapeEnvoi(.preparation)
        let prete = try preparation(lue, installee, v.mcu), image = prete.image
        journal("prepared: " + prete.bilan)
        if image == lue, attendue == nil { return prete }   // saved firmware already in the screen
        // without the copy, nothing is written; the repair uses it if the write is interrupted
        journal("copy of the current firmware kept: " + (try SauvegardeFirmware.enregistrer(lue, version: installee)).lastPathComponent)
        let correctifAttendu = CorrectifFlou.ficheUnique(image).map { CorrectifFlou.estCorrige(Array(image[$0..<$0 + 128])) }

        // checked again: the charger may have been unplugged during the read
        if let e = MilieuApp.empechementEcriture { throw EdgeFlasher.Erreur(e + " Nothing was written.") }

        // 3. leaving the read mode restarted the chip, and the Edge's USB reconnects: a NEW connection, once settled
        etapeEnvoi(.redemarrage)
        do {
            EdgeFlasher.ecritureEnCours = true          // from now on: no more frames from the app to the screen
            defer { EdgeFlasher.ecritureEnCours = false }
            let w = try CorrectifFlouModel.canalPret(version: installee, usbAvant: usbAvant, journal: journal)
            etapeEnvoi(.ecriture, 0)
            w.versionAffichage = installee
            w.versionApres = prete.version == installee ? nil : prete.version
            w.progression = { p in self.etapeEnvoi(.ecriture, p) }
            journal(try w.ecrire(image, simulation: false))
        }

        // 4. the Edge back as a display, with the sharp picture fix as expected
        etapeEnvoi(.verification)
        let limite = Date().addingTimeInterval(60)
        while Date() < limite {
            Thread.sleep(forTimeInterval: 2)
            guard let e = CorrectifFlou.edidRecu(), e.count >= 128 else { continue }
            if let attendu = correctifAttendu, CorrectifFlou.estCorrige(e) != attendu {
                throw EdgeFlasher.Erreur("written, but the EDID received does not match the image written: check the Sharp picture page")
            }
            SauvegardeFirmware.epurer(version: installee)   // only now: until then, no earlier copy is removed
            journal("check: the Edge is back as a display" + (correctifAttendu == true ? ", sharp picture fix in place" : ""))
            return prete
        }
        throw EdgeFlasher.Erreur("written, but the Edge is not back as a display yet: unplug and replug it")
    }

    /// App log: ~/Library/Logs/EdgeBar/ecriture_logo.log
    static func journal() -> (String) -> Void {
        let dossier = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/EdgeBar")
        try? FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
        let chemin = dossier.appendingPathComponent("ecriture_logo.log")
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return { s in
            let ligne = "\(f.string(from: Date()))  \(s)\n"
            if let h = try? FileHandle(forWritingTo: chemin) { h.seekToEndOfFile(); h.write(Data(ligne.utf8)); try? h.close() }
            else { try? Data(ligne.utf8).write(to: chemin) }
        }
    }

}

// MARK: - Boot logo page of the EdgeBar window (the Edge drawn at the top of the window is the preview)

struct LogoPage: View {
    @ObservedObject var m: BootLogoModel
    /// Microcontroller version, nil until read.
    var mcu: String?
    /// The logo of this Edge can only be shown: why.
    private var empechement: String? { m.baseLocale?.empechement(mcu: mcu) }
    private let colonnes = Array(repeating: GridItem(.flexible(), spacing: 10), count: 7)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if m.baseLocale == nil || m.progressionBase != nil {
                lecture
            } else {
                surEcran
                LazyVGrid(columns: colonnes, spacing: 10) {
                    ForEach(m.galerieAffichee, id: \.self) { c in
                        tuile(nom: c.nom, choisi: m.choix == c, action: { m.choisir(c) }) {
                            if let im = c == .ecran ? m.logoEcran : m.vignettes[c] { Image(decorative: im, scale: 1).resizable().interpolation(.medium) } else { Color.black }
                        }
                    }
                    tuile(nom: m.estImporte ? m.choix.nom : "Import…", choisi: m.estImporte, action: { m.importer() }) {
                        ZStack {
                            Color.black
                            if m.estImporte, let im = m.apercu { Image(decorative: im, scale: 1).resizable().interpolation(.medium) }
                            else { Image(systemName: "plus").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.8)) }
                        }
                    }
                }
                .disabled(m.ecritureActive)
                if m.estImporte { reglages.disabled(m.ecritureActive) }
                pied
            }
        }
    }

    /// Logo currently in the Edge, and the button that reads it (never automatic).
    @ViewBuilder var surEcran: some View {
        HStack(spacing: 10) {
            Group {
                if let im = m.logoEcran { Image(decorative: im, scale: 1).resizable().interpolation(.medium) }
                else { ZStack { Color.black; Image(systemName: "questionmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.6)) } }
            }
            .frame(width: 48, height: 24).clipShape(RoundedRectangle(cornerRadius: 3))
            VStack(alignment: .leading, spacing: 1) {
                Text({ if case .lue(let n) = m.lecture { return n }; return "Not read" }()).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                Text("In the Edge now").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Spacer()
            Button { m.lireLogo() } label: {
                HStack(spacing: 5) {
                    if m.lecture == .enCours { ProgressView().controlSize(.mini) } else { Image(systemName: "eye") }
                    Text(m.lecture == .enCours ? "Reading…" : "Read from the Edge")
                }
            }
            .controlSize(.small)
            .disabled(!m.peutLireLogo)
            .help("Reads the logo stored in the Edge. The app never reads it on its own: the Edge restarts to be read, and its picture goes off for a few seconds.")
        }
        if case .echec(let e) = m.lecture { etat("exclamationmark.triangle.fill", .orange, e) }
    }

    /// Until the base image has been read: nothing but this button, then the read's progress.
    @ViewBuilder var lecture: some View {
        if let p = m.progressionBase {
            VStack(alignment: .leading, spacing: 6) {
                Text("Reading the screen image… \(Int(p * 100)) %").font(.system(size: 11))
                ProgressView(value: p)
                etat("exclamationmark.triangle.fill", .orange, "Do not unplug the Edge or put the Mac to sleep (≈ 45 s). Its picture goes dark meanwhile: this is normal.")
            }
        } else if m.baseLocale == nil {
            Text("First use: the app reads the screen's full image once (≈ 45 s, the Edge's picture goes dark). It uses it as the base image for logos: the app contains no Corsair file.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let e = m.erreurBase { etat("exclamationmark.triangle.fill", .orange, e) }
            Button { m.lireBase() } label: { Label("Read the screen image", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity) }
        }
    }

    func tuile<C: View>(nom: String, choisi: Bool, action: @escaping () -> Void, @ViewBuilder contenu: () -> C) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                contenu()
                    .frame(height: 44)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(choisi ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: choisi ? 2 : 1))
                Text(nom).font(.system(size: 10)).foregroundStyle(choisi ? .primary : .secondary).lineLimit(1).truncationMode(.middle)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    var reglages: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Size").font(.system(size: 11)).frame(width: 36, alignment: .leading)
                Slider(value: $m.taille, in: 30...100).controlSize(.mini)
                Button("Fit") { m.ajusterTaille() }.controlSize(.mini)
                    .help("Largest size that fits in the available space")
            }
            HStack(spacing: 6) {
                Text("Mode").font(.system(size: 11)).frame(width: 36, alignment: .leading)
                Picker("Mode", selection: $m.inverser) {
                    Text("Normal").tag(false)
                    Text("Negative").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small)
                .help("Negative: white becomes black and black becomes white")
            }
            HStack(spacing: 6) {
                Text("Level").font(.system(size: 11)).frame(width: 36, alignment: .leading)
                Slider(value: $m.seuil, in: 1...254).controlSize(.mini)
            }
            if let n = m.note { Text(n).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }

    @ViewBuilder var pied: some View {
        if case .enCours = m.envoi {
            etapesEnvoi
        } else {
            if case .fini(let t) = m.envoi {
                etat("checkmark.circle.fill", .green, t + " Unplug and replug the Edge to see it.")
            } else if case .echec(let t) = m.envoi {
                etat("xmark.octagon.fill", .red, t)
            } else if let e = m.erreur {
                etat("exclamationmark.triangle.fill", .orange, e)
            }
            if let e = empechement { etat("lock.fill", .orange, e) }
            else if VoieEcriture.pour(mcu) == .cableSeul { ConseilMiseAJour() }
            if m.confirmation {
                ConfirmationLogo(m: m)
            } else {
                HStack {
                    Text("Writing takes about 1 min 30; the Edge's picture goes off twice.").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        m.envoyer(demander: true)
                    } label: {
                        Label(m.dejaSurEcran ? "Already on screen" : (m.remiseCorsair ? "Restore the Corsair logo" : "Send to screen"),
                              systemImage: m.dejaSurEcran ? "checkmark" : "arrow.up.to.line")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(m.resultat == nil || m.erreur != nil || m.calcul || m.dejaSurEcran || empechement != nil)
                    .help("Reads the screen's image again, then writes it back with this logo (about 1 min 30, after confirmation)")
                }
            }
        }
    }

    /// Steps of the logo write in progress, as on the Sharp picture page.
    var etapesEnvoi: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(BootLogoModel.EtapeEnvoi.allCases, id: \.self) { e in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if case .enCours(let cur, _) = m.envoi {
                            if e < cur { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                            else if e == cur { ProgressView().controlSize(.mini) }
                            else { Image(systemName: "circle").foregroundStyle(.tertiary) }
                        }
                        Text(e.nom).font(.system(size: 11))
                        Spacer()
                        if case .enCours(let cur, let p?) = m.envoi, cur == e {
                            Text("\(Int(p * 100)) %").font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    if case .enCours(let cur, let p?) = m.envoi, cur == e { ProgressView(value: p) }
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("Do not unplug the Edge or put the Mac to sleep (≈ 1 min 30). Its picture goes off twice: this is normal.")
                    .font(.system(size: 10)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func etat(_ icone: String, _ couleur: Color, _ texte: String) -> some View {
        HStack(alignment: .top, spacing: 5) {
            Image(systemName: icone).foregroundStyle(couleur).font(.system(size: 11))
            Text(texte).font(.system(size: 10)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Confirmation of a logo write, in the page itself. It appears again for every write.
struct ConfirmationLogo: View {
    @ObservedObject var m: BootLogoModel
    @State private var empechement: String?

    private var texte: String {
        "The Edge's picture goes off twice (≈ 1 min 30). Do not unplug it or let the Mac sleep: if the write is cut, the Edge may stay black."
            + (m.remiseCorsair ? "" : " At your own risk, voids Corsair's warranty.")
            + (m.remiseCorsair || m.baseLocale?.octetsCorsair != nil ? "" : " The original Corsair logo cannot be put back.")
    }

    var body: some View {
        VStack(spacing: 0) {
            Ligne(icone: "arrow.up.to.line", teinte: .blue, titre: m.remiseCorsair ? "Restore the Corsair logo?" : "Write this logo?", sousTitre: texte) { EmptyView() }
            Separateur()
            Ligne(icone: "square.and.arrow.down", teinte: .gray, titre: "The current firmware is kept on this Mac",
                  sousTitre: "Reset can put it back.") { EmptyView() }
        }
        .background(FondGroupe())
        AvisConditions(empechement: $empechement)
        HStack {
            Spacer()
            Button("Cancel") { m.confirmation = false }.keyboardShortcut(.cancelAction)
            Button(m.remiseCorsair ? "Restore" : "Write") { m.envoyer() }.buttonStyle(.borderedProminent)   // no Return key
                // a setting was just changed: the logo prepared is not the one shown yet
                .disabled(m.calcul || m.resultat == nil || m.erreur != nil || empechement != nil)
        }
    }
}

extension BootLogoModel {
    /// Preselection for tests ("--panneau smiley", "--panneau /path/image.png").
    func preselection(_ s: String) {
        switch s {
        case "corsair": choisir(.corsair)
        case "smiley": choisir(.smiley)
        case "coeur": choisir(.coeur)
        case "etoile": choisir(.etoile)
        case "tete": choisir(.tete)
        case "lune": choisir(.lune)
        case "eclair": choisir(.eclair)
        case "flamme": choisir(.flamme)
        case "couronne": choisir(.couronne)
        case "chat": choisir(.chat)
        case "patte": choisir(.patte)
        case "fusee": choisir(.fusee)
        case "aucun": choisir(.aucun)
        default: if FileManager.default.fileExists(atPath: s) { charger(URL(fileURLWithPath: s)) }
        }
    }
}

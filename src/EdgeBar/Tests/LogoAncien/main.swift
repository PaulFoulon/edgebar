// Tests of the boot logo of display chip version 20250714V1: no screen, no Corsair file (synthetic image).
// Run: src/EdgeBar/Tests/LogoAncien/run.sh
// Optional: run.sh --image <file>: also a real image read from such a screen (512 KB or 1 MB). It is not included: it
// holds Corsair's firmware.
import Foundation

// What the tested files use from the rest of the app (which needs AppKit and a screen).
enum CorrectifFlou { static func normaliser(_ img: [UInt8], version: String) -> [UInt8] { img } }

var echecs = 0, total = 0
func verif(_ nom: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    total += 1
    if !ok { echecs += 1 }
    print(ok ? "OK     " : "FAILED ", nom, ok ? "" : detail())
}
let prof = BootLogo.profil20250714, bloc = prof.blocs[0], version = prof.version
let galerie: [(String, BootLogo.Pixels)] = [("heart", coeur()), ("star", etoile()), ("skull", teteDeMort()), ("moon", lune()), ("bolt", eclair()),
    ("flame", flamme()), ("crown", couronne()), ("cat", chat()), ("paw", patte()), ("rocket", fusee()),
    ("none", BootLogo.Pixels(repeating: [UInt8](repeating: 0, count: BootLogo.largeur), count: BootLogo.hauteur))]
func changes(_ a: [UInt8], _ b: [UInt8]) -> [Int] { (0..<a.count).filter { a[$0] != b[$0] } }

/// Every gallery drawing on `base`: right picture, only the logo areas change, same block length.
func essaiGalerie(_ base: [UInt8]) {
    for (nom, d) in galerie {
        do {
            let r = try BootLogo.fabriquer(base: base, dessin: d, profil: prof)
            let vu = try BootLogo.rendu(r.image, bloc)
            let voulu = BootLogo.adapter(d, bloc.w, bloc.h).map { $0.map { $0 * 255 } }
            let blanc = voulu.joined().contains(255)
            verif("\(nom): fits (\(r.rapports[0].tuiles) tiles), read back identical, only the logo changes",
                  vu.0 == voulu && vu.1.L == bloc.L && vu.1.nibbles.count <= 36126 && blanc == (nom != "none")
                  && changes(r.image, base).allSatisfy { i in prof.zones.contains { $0.contains(i) } })
        } catch { verif("\(nom): fits", false, "\(error)") }
    }
}

print("— format")
let vierge = [UInt8](repeating: 0xFF, count: BaseLocale.taille)
essaiGalerie(vierge)
let synth = try BootLogo.fabriquer(base: vierge, dessin: coeur(), profil: prof).image
let lu = try BootLogo.rendu(synth, bloc).0
verif("logo read from the screen written again: unchanged", (try? BootLogo.fabriquer(base: synth, dessin: lu, profil: prof))?.image == synth)
verif("drawing of another size refused", (try? BootLogo.fabriquer(base: synth, dessin: [[0, 1]], profil: prof)) == nil)
var x: UInt32 = 1
let bruit = (0..<BootLogo.hauteur).map { _ in (0..<BootLogo.largeur).map { _ -> UInt8 in x = x &* 1103515245 &+ 12345; return UInt8(x >> 16 & 1) } }
verif("noise refused (too detailed)", (try? BootLogo.fabriquer(base: synth, dessin: bruit, profil: prof)) == nil)
let large = (0..<BootLogo.hauteur).map { y in (0..<BootLogo.largeur).map { UInt8((100..<240).contains(y) && (20..<650).contains($0) ? 1 : 0) } }
let etroit = BootLogo.adapter(large, bloc.w, bloc.h)
verif("wide drawing reduced, not cropped", etroit[bloc.h / 2].first == 0 && etroit[bloc.h / 2].last == 0 && etroit[bloc.h / 2].filter { $0 == 1 }.count > 320)
verif("preview centered in 672×342", BootLogo.image(lu).map { $0.width == 672 && $0.height == 342 } ?? false)

print("— checks")
verif("bases saved by earlier versions still load", (try? JSONDecoder().decode(BootLogo.Bloc.self, from: Data(
    #"{"adr":1,"nom":"a","deg":0,"dx":0,"dy":0,"w":672,"h":342,"debutTuiles":837,"L":10,"tuilesMax":168,"lignes":19}"#.utf8)))?.ancien == nil)
let autre = BaseLocale(image: synth, profil: BootLogo.Profil(version: "0600V", blocs: BootLogo.profil0501.blocs), corsair: false)
verif("other versions with a logo found: writable as before", autre.empechement(mcu: "V1.00.23_RC19") == nil)
let inconnue = try? BaseLocale.valider(synth, version: version)
verif("image with a readable logo but unknown elsewhere: shown, not recognized", inconnue?.reconnue == false && inconnue?.corsair == false)
verif("  and never writable", inconnue?.empechement(mcu: "V1.00.23_RC19") != nil)
verif("no readable logo: refused", (try? BaseLocale.valider(vierge, version: version)) == nil)
verif("0501V_RC21 still needs its official image", (try? BaseLocale.valider(synth, version: "0501V_RC21")) == nil)
var message = ""
do { _ = try BaseLocale.valider(synth, version: "20990101V1") } catch { message = "\(error)" }
verif("unknown version: clear message", message.contains("20990101V1 is not supported") && message.contains("does not mean"), message)

/// Write of `cible` to a simulated chip holding `connue`, with the sectors the app allows.
func ecrire(_ p: PuceSimulee, _ cible: [UInt8], _ connue: [UInt8], reprise: Bool = false) -> String {
    let zones = prof.zones + [SecoursLogo.zone(prof)!]
    do { return try RTDSecteurs.ecrire(cible: cible, connue: connue, autorises: RTDSecteurs.secteurs(zones), liaison: p, reprise: reprise, journal: { _ in }) }
    catch { return "FAILED: \(error)" }
}
func flash(_ p: PuceSimulee) -> [UInt8] { Array(p.flash[0..<BaseLocale.taille]) }

print("— write path by microcontroller")
verif("V1.00.23_RC19: complete", VoieEcriture.pour("SM32,01,SC,SQ,Coruscant LCD,V1.00.23_RC19") == .complete && VoieEcriture.pour("V1.00.23_RC19") == .complete)
verif("V1.00.20: video cable only", VoieEcriture.pour("SM32,01,SC,SQ,Coruscant LCD,V1.00.20") == .cableSeul && VoieEcriture.pour("V1.00.20") == .cableSeul)
verif("anything else, or not read: no write", [nil, "", "V1.00.2", "V1.00.200", "V1.00.20_RC1", "V1.00.23", "V1.00.24"].allSatisfy { VoieEcriture.pour($0) == .aucune })

print("— video link cut during a write")
do {
    let cible = try BootLogo.fabriquer(base: synth, dessin: fusee(), profil: prof).image
    let t = PuceSimulee(image: synth)
    _ = ecrire(t, cible, synth)
    let total = t.acces
    var essais = 0, intactes = 0, abouties = 0, mauvaises = 0, eteints = 0
    for a in stride(from: 50, to: total, by: max(1, total / 120)) {
        for n in [1, 3, 6] {
            let p = PuceSimulee(image: synth); p.coupureLien = (a, n)
            let m = ecrire(p, cible, synth)
            essais += 1
            if p.isp { eteints += 1 }
            if flash(p) == synth, m.contains("FAILED") { intactes += 1 }
            else if flash(p) == cible { abouties += 1 }
            else { mauvaises += 1; if mauvaises < 4 { print("       ", a, n, m) } }
        }
    }
    verif("\(essais) cuts anywhere: previous image (\(intactes)) or new one (\(abouties)), never a mix", mauvaises == 0 && intactes > 0, "\(mauvaises)")
    verif("  the chip restarts every time", eteints == 0, "\(eteints)")
    let p = PuceSimulee(image: synth); p.coupureLien = (total / 2, .max / 2)
    let m = ecrire(p, cible, synth)
    verif("link cut for good: reported as a started write, no endless wait", m.contains("write failed"), m)
}

print("— simulated write")
do {   // V1.00.20: a write cut half-way, the chip read again, the same sectors written once more
    let cible = try BootLogo.fabriquer(base: synth, dessin: fusee(), profil: prof).image
    var coupees = 0, reprises = 0, refus = 0
    for n in stride(from: 150, through: 700, by: 25) {
        let p = PuceSimulee(image: synth); p.redemarrageA = n
        guard ecrire(p, cible, synth).hasPrefix("FAILED"), flash(p) != synth, flash(p) != cible else { continue }
        coupees += 1; p.redemarrageA = nil
        let avant = flash(p)
        if ecrire(p, cible, avant).hasPrefix("FAILED"), flash(p) == avant { refus += 1 }   // an ordinary write still refuses state 00
        _ = ecrire(p, cible, flash(p), reprise: true)
        if flash(p) == cible && p.etat1 == 0xFC && p.internes[0xFE02] == 0 && (0xBB000..<0xBD000).allSatisfy({ p.flash[$0] == UInt8($0 & 0x7F) }) { reprises += 1 }
    }
    verif("write cut half-way, then second try over the cable: chip = target, protection back (\(coupees) cuts)", coupees > 3 && reprises == coupees, "\(reprises)")
    verif("  protection found lifted: refused unless it is a second try", refus == coupees, "\(refus)")
}
do {
    let cible = try BootLogo.fabriquer(base: synth, dessin: fusee(), profil: prof).image
    let p = PuceSimulee(image: synth)
    let m = ecrire(p, cible, synth)
    verif("logo changed: 4 sectors, chip = target", flash(p) == cible && p.effacements == 4, m)
    verif("  settings untouched", (0xBB000..<0xBD000).allSatisfy { p.flash[$0] == UInt8($0 & 0x7F) })
    _ = ecrire(p, synth, cible)
    verif("  and put back", flash(p) == synth)
    let q = PuceSimulee(image: synth); q.wpSuitB = false
    verif("protection that does not lift: nothing erased", ecrire(q, cible, synth).hasPrefix("FAILED") && q.effacements == 0 && flash(q) == synth)
}

if let i = CommandLine.arguments.firstIndex(of: "--image"), i + 1 < CommandLine.arguments.count {
    print("— real image")
    let vrai = Array([UInt8](try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[i + 1]))).prefix(BaseLocale.taille))
    let b = try BaseLocale.valider(vrai, version: version)
    verif("recognized, with the original Corsair logo", b.reconnue && b.corsair)
    verif("microcontroller V1.00.20: writable", b.empechement(mcu: "V1.00.20") == nil)
    verif("unknown microcontroller: shown only", b.empechement(mcu: "V1.00.21")?.contains("V1.00.21") ?? false)
        verif("right microcontroller: writable", b.empechement(mcu: "V1.00.23_RC19") == nil)
    essaiGalerie(vrai)
    // the whole path: new logo + backup copy of the Corsair logo, then a base read from another Mac, then Corsair again
    var cible = try BootLogo.fabriquer(base: vrai, dessin: chat(), profil: prof).image
    cible = SecoursLogo.ajouter(cible, octets: b.octetsCorsair!, profil: prof) ?? []
    verif("backup copy of the Corsair logo fits in the chip", !cible.isEmpty)
    let p = PuceSimulee(image: vrai)
    let m = ecrire(p, cible, vrai)
    verif("logo and copy written to the simulated chip", flash(p) == cible, m)
    let relue = try BaseLocale.valider(flash(p), version: version)
    verif("read again: recognized, other logo, copy found", relue.reconnue && !relue.corsair && relue.secours != nil)
    _ = ecrire(p, relue.imageCorsair!, flash(p))
    verif("Corsair logo put back, byte for byte", SecoursLogo.effacer(flash(p), profil: prof) == vrai)
}

print(echecs == 0 ? "\(total) checks, all passed" : "\(echecs) FAILED out of \(total)")
exit(echecs == 0 ? 0 : 1)

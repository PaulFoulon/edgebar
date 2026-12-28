// Tests of the firmware copies: no screen, no Corsair file (made-up images). Run: run.sh; optional: two real images.
import Foundation

// What the tested files use from the rest of the app (which needs AppKit and a screen).
enum CorrectifFlou { static func normaliser(_ img: [UInt8], version: String) -> [UInt8] { img } }

typealias S = SauvegardeFirmware
let A = Array(CommandLine.arguments.dropFirst()), fm = FileManager.default
S.dossier = URL(fileURLWithPath: A[0], isDirectory: true)
var echecs = 0, total = 0
func verif(_ nom: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    total += 1
    if !ok { echecs += 1 }
    print(ok ? "OK     " : "FAILED ", nom, ok ? "" : detail())
}
func refus<T>(_ f: () throws -> T) -> String? { do { _ = try f(); return nil } catch { return "\(error)" } }
let complet = "SM32,01,SC,SQ,Coruscant LCD,V1.00.23_RC19", ancienMcu = "V1.00.20"
let v0501 = "0501V_RC21", v2025 = "20250714V1", prof = BootLogo.profil20250714
/// Stands for EdgeFlasher.verifier: only the logo areas and the zone of the Corsair logo copy may differ.
func verifier(_ i: [UInt8], _ b: [UInt8], _ p: BootLogo.Profil) throws -> String {
    let z = p.zones + [SecoursLogo.zone(p)].compactMap { $0 }
    guard (0..<i.count).allSatisfy({ k in i[k] == b[k] || z.contains { $0.contains(k) } }) else { throw S.Erreur("outside the logo") }
    return "checked"
}

print("— saving")
verif("no folder yet: no copy", S.liste().isEmpty)
let faux = [UInt8](repeating: 0xFF, count: BaseLocale.taille), jour = Date(timeIntervalSince1970: 1_798_000_000)
let u1 = try S.enregistrer(faux, version: v0501, date: jour)
verif("saved with its hash", (try? Data(contentsOf: u1)) == Data(faux) && (try? String(contentsOf: u1.appendingPathExtension("sha256"), encoding: .utf8)) == BaseLocale.sha(faux))
verif("version (with \"_\") and date read from the name", S.entree(u1).map { $0.version == v0501 && $0.date == jour } == true)
let u0 = try S.enregistrer([UInt8](repeating: 1, count: BaseLocale.taille), version: v0501, date: jour.addingTimeInterval(-3600))
verif("clock gone back: nothing replaced, still the newest", S.liste().map(\.url.lastPathComponent) == [u0, u1].map(\.lastPathComponent)
      && S.entree(u0)?.date == jour.addingTimeInterval(1) && (try? Data(contentsOf: u1)) == Data(faux))
for u in [u0, u0.appendingPathExtension("sha256")] { try fm.removeItem(at: u) }
verif("incomplete image refused", refus { try S.enregistrer([1, 2, 3], version: v0501) } != nil)
verif("version that would leave the folder refused", refus { try S.enregistrer(faux, version: "../x") } != nil && S.liste().count == 1)
_ = try S.enregistrer(faux, version: v2025, date: jour.addingTimeInterval(60))
try Data([1]).write(to: S.dossier.appendingPathComponent("notes.bin"))
verif("newest first, other files left out", S.liste().map(\.version) == [v2025, v0501])

print("— the first one and the last one")
func image(_ n: UInt8) -> [UInt8] { var i = faux; i[1000] = n; return i }
func vider() throws { try? fm.removeItem(at: S.dossier) }
func noms() -> [String] { S.liste().map(\.url.lastPathComponent) }
func contenus(_ v: String) -> [UInt8] { S.liste().filter { $0.version == v }.compactMap { try? Data(contentsOf: $0.url)[1000] } }
func ecriture(_ n: UInt8, _ v: String, _ t: Double, reussie: Bool = true) throws {
    try S.enregistrer(image(n), version: v, date: jour.addingTimeInterval(t)); if reussie { S.epurer(version: v) }
}
try vider()
try ecriture(1, v0501, 0)
verif("alone: it is the original", S.liste().map(\.role) == [.premiere])
for n in 2...6 { try ecriture(UInt8(n), v0501, Double(n) * 60) }
verif("six writes: the first and the last one are left", contenus(v0501) == [6, 1] && S.liste().map(\.role) == [.derniere, .premiere])
verif("their hashes too, and nothing else", try fm.contentsOfDirectory(atPath: S.dossier.path).count == 4)
try ecriture(6, v0501, 1000)
verif("same content as the last one: nothing added", contenus(v0501) == [6, 1])
try ecriture(7, v0501, 1100, reussie: false)
verif("write failed: no earlier copy is removed", contenus(v0501) == [7, 6, 1])
try ecriture(7, v0501, 1200)
verif("  the next one succeeds: two again", contenus(v0501) == [7, 1])
try ecriture(1, v0501, 1300)
verif("back to the first content: it is also the last one", contenus(v0501) == [1, 1] && S.liste()[0].date > S.liste()[1].date)
try ecriture(9, v2025, 1400)
verif("another version has its own", contenus(v0501) == [1, 1] && contenus(v2025) == [9])
try ecriture(1, v0501, 1500)
verif("a known content, but not the newest of all: saved again", S.liste().first?.version == v0501 && contenus(v0501) == [1, 1])
let dernier = S.liste()[0].url
try Data(faux).write(to: dernier)   // damaged: its hash no longer matches
let refait = try S.enregistrer(image(1), version: v0501, date: jour.addingTimeInterval(1600))
verif("the last one is damaged: a new one is saved", refait != dernier && (try? Data(contentsOf: refait)) == Data(image(1)))
let main = S.dossier.appendingPathComponent("display-chip_\(v0501)_2026-12-20_10-00-00.bin")
try Data(faux).write(to: main); S.epurer(version: v0501)
verif("a file without a hash is never removed", fm.fileExists(atPath: main.path))
try vider()
_ = try S.enregistrer(faux, version: v0501, date: jour)
_ = try S.enregistrer(faux, version: v2025, date: jour.addingTimeInterval(60))
try Data([1]).write(to: S.dossier.appendingPathComponent("notes.bin"))

print("— checking a file")
verif("unknown content refused, even with its hash", refus { try S.charger(u1) }?.contains("does not recognize") == true)
verif("wrong size refused", refus { try S.charger(S.dossier.appendingPathComponent("notes.bin")) }?.contains("not a copy") == true)
verif("missing file refused", refus { try S.charger(S.dossier.appendingPathComponent("none.bin")) } != nil)
let dessin = (0..<BootLogo.hauteur).map { y in (0..<BootLogo.largeur).map { UInt8((100..<240).contains(y) && (200..<450).contains($0) ? 1 : 0) } }
let synth = try BootLogo.fabriquer(base: faux, dessin: dessin, profil: prof).image
let u2 = try S.enregistrer(synth, version: v2025, date: jour.addingTimeInterval(120)), c2 = try S.charger(u2)
verif("partly recognized: accepted with its hash", c2.version == v2025 && !c2.base.reconnue && c2.image == synth)
let nu = S.dossier.appendingPathComponent("synth.bin"); try Data(synth).write(to: nu)
verif("the same without its hash: refused", refus { try S.charger(nu) } != nil)
try Data(faux).write(to: u2)
verif("damaged copy refused", refus { try S.charger(u2) }?.contains("damaged") == true)

print("— may it go back?")
verif("versions not read: no", c2.empechement(affichage: nil, mcu: complet) != nil && c2.empechement(affichage: v2025, mcu: nil) != nil)
verif("same version: yes, both known microcontrollers", c2.empechement(affichage: v2025, mcu: complet) == nil && c2.empechement(affichage: v2025, mcu: ancienMcu) == nil)
verif("unknown microcontroller: no", c2.empechement(affichage: v2025, mcu: "V9") != nil)
verif("another version, not fully recognized: no", c2.empechement(affichage: v0501, mcu: complet) != nil)
verif("refused at the time of writing too", refus { try c2.preparer(lue: faux, affichage: v0501, mcu: complet, verifier: verifier) }?.contains("Nothing was written") == true)

if let i = A.firstIndex(of: "--images"), A.count > i + 2 {
    print("— real images")
    let a = [UInt8](try Data(contentsOf: URL(fileURLWithPath: A[i + 1])).prefix(BaseLocale.taille))
    let b = [UInt8](try Data(contentsOf: URL(fileURLWithPath: A[i + 2])).prefix(BaseLocale.taille))
    let ca = try S.charger(try S.enregistrer(a, version: v0501)), cb = try S.charger(try S.enregistrer(b, version: v2025))
    verif("both versions fully recognized", ca.version == v0501 && ca.base.reconnue && cb.version == v2025 && cb.base.reconnue)
    var autre = a; let z = BootLogo.profil0501.zones[0]; for k in z { autre[k] ^= 0x55 }   // another logo in the screen
    let r = try ca.preparer(lue: autre, affichage: v0501, mcu: complet, verifier: verifier)
    let zone = SecoursLogo.zone(BootLogo.profil0501)!
    verif("same version: the copy goes back, nothing else changes", (0..<a.count).allSatisfy { r.image[$0] == a[$0] || zone.contains($0) })
    verif("the copy of the Corsair logo is there afterwards", ca.base.octetsCorsair == nil || SecoursLogo.lire(r.image, profil: BootLogo.profil0501) != nil)
    var etranger = a; etranger[0x100] ^= 1
    verif("unknown content elsewhere in the screen: refused", refus { try ca.preparer(lue: etranger, affichage: v0501, mcu: complet, verifier: verifier) } != nil)
    verif("already in the screen: nothing to change", try ca.preparer(lue: r.image, affichage: v0501, mcu: complet, verifier: verifier).image == r.image)
    let av = try cb.preparer(lue: a, affichage: v0501, mcu: complet, verifier: verifier)
    verif("after an update: back to the previous version", (try? BaseLocale.valider(av.image, version: v2025))?.reconnue == true && av.bilan.contains("in place of"))
    verif("  but never through V1.00.20", refus { try cb.preparer(lue: a, affichage: v0501, mcu: ancienMcu, verifier: verifier) } != nil)

    print("— recognized content, repair, earlier folder")
    try vider()
    var smiley = a; for k in BootLogo.profil0501.zones[0] { smiley[k] ^= 0x55 }
    var lune = a; for k in BootLogo.profil0501.zones[0] { lune[k] ^= 0x33 }
    func poser(_ i: [UInt8], _ v: String, _ t: Double) throws { try S.enregistrer(i, version: v, date: jour.addingTimeInterval(t)) }
    func reparation() -> [UInt8]? { S.pourReparation(ancien: vieux) { _ in true }?.image }
    let vieux = S.dossier.deletingLastPathComponent().appendingPathComponent("vieux", isDirectory: true)
    try poser(a, v0501, 0); try poser(smiley, v0501, 60); try poser(etranger, v0501, 120); S.epurer(version: v0501)
    verif("unknown content read last: the last good copy stays", S.liste().count == 3)
    verif("  and the repair uses that good copy", reparation() == smiley)
    try poser(lune, v0501, 180); S.epurer(version: v0501)
    verif("  recognized again: two copies", S.liste().count == 2 && reparation() == lune)
    try Data(faux).write(to: S.liste()[0].url)
    verif("damaged copy: never used by the repair", reparation() == a)
    // folder of an earlier version: a smiley first, then Corsair's own image, then others; the oldest without a hash
    try vider(); try fm.createDirectory(at: vieux, withIntermediateDirectories: true)
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
    for (n, i) in [smiley, a, lune, smiley].enumerated() {
        let u = vieux.appendingPathComponent("display-chip_\(v0501)_\(f.string(from: jour.addingTimeInterval(Double(n) * 60))).bin")
        try Data(i).write(to: u); if n > 0 { try BaseLocale.sha(i).write(to: u.appendingPathExtension("sha256"), atomically: true, encoding: .utf8) }
    }
    let avantReprise = try fm.contentsOfDirectory(atPath: vieux.path).sorted()
    verif("nothing in the new folder: the repair finds the earlier images", reparation() == smiley)
    try S.reunir(ancien: vieux)
    verif("taken over: the first one with the Corsair logo, and the newest", try S.liste().map { [UInt8](try Data(contentsOf: $0.url)) } == [smiley, a])
    try S.reunir(ancien: vieux)
    verif("twice: nothing more", S.liste().count == 2)
    try vider(); try poser(lune, v0501, 9000); try S.reunir(ancien: vieux)
    verif("a copy is already there: only the original is added", try S.liste().map { [UInt8](try Data(contentsOf: $0.url)) } == [lune, a])
    verif("the earlier folder has not changed", try fm.contentsOfDirectory(atPath: vieux.path).sorted() == avantReprise)
}
print(echecs == 0 ? "ALL \(total) TESTS PASSED" : "\(echecs) FAILURES OUT OF \(total)")
exit(echecs == 0 ? 0 : 1)

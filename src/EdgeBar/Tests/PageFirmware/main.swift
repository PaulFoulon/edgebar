// See run.sh. Without --programme and --copie, everything runs on made-up files and the open-source firmware.
import Foundation

// What the tested files use from the rest of the app (which needs AppKit and a screen).
enum CorrectifFlou { static func normaliser(_ img: [UInt8], version: String) -> [UInt8] { img } }
struct FirmwareVersions: Equatable { var affichage: String?, microcontroleur: String?, dalle: String? }

typealias C = CatalogueFirmware
var echecs = 0, total = 0
func verif(_ nom: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    total += 1
    if !ok { echecs += 1 }
    print(ok ? "OK     " : "FAILED ", nom, ok ? "" : detail())
}
let A = Array(CommandLine.arguments.dropFirst()), tmp = URL(fileURLWithPath: A[0])
func option(_ n: String) -> String? { A.firstIndex(of: n).flatMap { $0 + 1 < A.count ? A[$0 + 1] : nil } }
func copie(_ v: String, _ role: SauvegardeFirmware.Role) -> SauvegardeFirmware.Entree {
    .init(url: URL(fileURLWithPath: "/\(v)-\(role).bin"), version: v, date: Date(timeIntervalSince1970: 1_798_000_000), role: role)
}
extension C {
    func ligne(_ p: Puce, _ nom: String) -> Version? { versions(p).first { $0.nom == nom } }
    func action(_ p: Puce, _ nom: String) -> Action? { ligne(p, nom)?.bouton?.action }
    var actions: [Action] { Puce.allCases.flatMap { versions($0) }.compactMap { $0.bouton?.action } }
    var ecrit: Bool { actions.contains { !$0.demandeFichier } }
}
let ancien = C(versions: .init(affichage: "20250714V1", microcontroleur: "V1.00.20", dalle: "v2.0.25"))
let recent = C(versions: .init(affichage: "0501V_RC21", microcontroleur: "V1.00.23_RC19", dalle: "v0.4-libre"),
               copies: [copie("0501V_RC21", .derniere), copie("0501V_RC21", .premiere)])
func avec(_ c: C, _ f: (inout C) -> Void) -> C { var c = c; f(&c); return c }

print("— old Edge")
verif("both chips to update, touch panel not", ancien.etat(.affichage) == .nouvelle && ancien.etat(.microcontroleur) == .nouvelle && ancien.etat(.dalle) == .corsair)
verif("without Corsair's file: it is asked for", ancien.action(.affichage, "0501V_RC21") == .choisirCorsair(.affichage) && ancien.action(.microcontroleur, "V1.00.23_RC19") == .choisirCorsair(.microcontroleur)
      && ancien.action(.dalle, "V2.0.26_RC19") == .choisirCorsair(.dalle) && ancien.bandeau(raison: nil, evenement: nil) == nil)
let pret = avec(ancien) { $0.programme = true }
verif("with it: installable", pret.action(.affichage, "0501V_RC21") == .majCorsair && pret.action(.microcontroleur, "V1.00.23_RC19") == .majCorsair
      && pret.action(.dalle, "V2.0.26_RC19") == .tactileCorsair)
verif("message: two chips, the touch panel left out", pret.bandeau(raison: nil, evenement: nil).map { $0.titre == "Two chips can be updated" && $0.detail.contains("left as it is") && $0.bouton?.action == .majCorsair } == true)
verif("microcontroller first", pret.aMettreAJour == [.microcontroleur, .affichage])
verif("factory touch firmware: installed, no copy", ancien.versions(.dalle).first.map { $0.nom == "v2.0.25" && $0.installee && $0.bouton == nil && $0.detail.contains("cannot copy") } == true)
verif("no copy yet: said, nothing to press", ancien.ligne(.affichage, "Copies").map { $0.bouton == nil } == true)
let retour = avec(ancien) { $0.copies = [copie("0501V_RC21", .premiere), copie("20250714V1", .derniere)] }
verif("V1.00.20 cannot change the version with a copy", retour.versions(.affichage).filter { $0.bouton?.nom == "Put back…" }.map(\.nom) == ["20250714V1"])

print("— Edge with the versions EdgeBar knows")
verif("Corsair's, never called up to date; open source", recent.etat(.affichage) == .corsair && recent.etat(.microcontroleur) == .corsair && recent.etat(.dalle) == .libre)
verif("no older microcontroller", recent.versions(.microcontroleur).count == 2 && recent.versions(.microcontroleur).allSatisfy { $0.bouton == nil })
verif("each copy can be put back", recent.actions.filter { if case .remettre = $0 { return true }; return false }.count == 2)
verif("copy of another version, with V1.00.23", avec(recent) { $0.copies = [copie("20250714V1", .premiere)] }.action(.affichage, "20250714V1") != nil)
verif("nothing to update, no message", avec(recent) { $0.programme = true }.aMettreAJour.isEmpty && avec(recent) { $0.programme = true }.bandeau(raison: nil, evenement: nil) == nil)
verif("open-source firmware: installed and can be installed again", recent.ligne(.dalle, "v0.4-libre").map { $0.installee && $0.bouton?.action == .tactileLibre } == true
      && recent.versions(.dalle).filter(\.installee).count == 1)
verif("only the display chip is old", avec(recent) { $0.versions.affichage = "20250714V1"; $0.programme = true }.bandeau(raison: nil, evenement: nil)?.titre == "Display chip can be updated")
verif("unique identifiers", Puce.allCases.allSatisfy { p in Set(recent.versions(p).map(\.id)).count == recent.versions(p).count })

print("— versions unknown or not read")
let inconnu = C(versions: .init(affichage: "0601V_X", microcontroleur: "V1.00.23_RC19", dalle: "v9"), programme: true)
verif("unknown display chip: no update, the reason is shown", !inconnu.actions.contains(.majCorsair) && inconnu.ligne(.affichage, "0501V_RC21")?.detail.contains("unknown") == true && inconnu.etat(.affichage) == .inconnue)
verif("unknown touch firmware", inconnu.etat(.dalle) == .autre && inconnu.versions(.dalle).first?.installee == true)
let lit = C(lecture: true, copies: [copie("0501V_RC21", .premiere)], programme: true)
verif("being read: nothing can be written", !lit.ecrit && Puce.allCases.allSatisfy { lit.etat($0) == .lecture })
let muet = avec(lit) { $0.lecture = false }
verif("nothing answers: nothing can be written", !muet.ecrit && Puce.allCases.allSatisfy { muet.etat($0) == .nonLue } && muet.aMettreAJour.isEmpty)
let noir = C(versions: .init(affichage: nil, microcontroleur: "V1.00.23_RC19", dalle: "v2.0.25"), programme: true)
verif("silent display chip: Corsair's file repairs it, once the reading is over", noir.action(.affichage, "0501V_RC21") == .majCorsair
      && avec(noir) { $0.lecture = true }.action(.affichage, "0501V_RC21") == nil && avec(noir) { $0.lecture = true }.aMettreAJour.isEmpty)

print("— interruptions")
let coupe = C(programme: true, interrompue: true)
verif("Corsair's update can be run again though no version is read", coupe.action(.affichage, "0501V_RC21") == .majCorsair && coupe.bandeau(raison: nil, evenement: nil)?.bouton?.action == .majCorsair && coupe.etat(.microcontroleur).aSignaler)
verif("without the file: it is asked for", avec(coupe) { $0.programme = false }.bandeau(raison: nil, evenement: nil)?.bouton?.action == .choisirCorsair(.microcontroleur))
let charge = avec(recent) { $0.versions.dalle = nil; $0.chargeur = true }
verif("touch panel on its bootloader: installable, signalled", charge.action(.dalle, "v0.4-libre") == .tactileLibre && charge.etat(.dalle).aSignaler && charge.multipoint == .interrompu
      && charge.bandeau(raison: nil, evenement: nil)?.bouton?.action == .tactileLibre)

print("— multi-touch")
let demande = ancien.bandeau(raison: .multipoint, evenement: nil)
verif("asked for on Corsair's firmware: the open-source one is offered", ancien.multipoint == .autreFirmware && demande?.bouton?.action == .tactileLibre)
verif("before Corsair's update", pret.bandeau(raison: .multipoint, evenement: nil) == demande)
verif("open-source firmware missing: not offered", avec(ancien) { $0.libre = false }.bandeau(raison: .multipoint, evenement: nil).map { $0.bouton == nil } == true
      && avec(ancien) { $0.libre = false }.action(.dalle, "v0.4-libre") == nil)
verif("installed: on", recent.bandeau(raison: .multipoint, evenement: .installe("x"))?.detail == "Multi-touch is now on.")
verif("own firmware without it: said", inconnu.bandeau(raison: .multipoint, evenement: .installe("x"))?.detail.contains("no multi-touch") == true)
verif("-dm, -mt and earlier open-source firmware", avec(recent) { $0.versions.dalle = "v2.0.25-dm" }.multipoint == .possible && avec(recent) { $0.versions.dalle = "v2.0.25-mt" }.multipoint == .permanent
      && avec(recent) { $0.versions.dalle = "v0.3-libre" }.etat(.dalle) == .nouvelle)
verif("own file", avec(ancien) { $0.perso = ("my.bin", nil) }.action(.dalle, "my.bin") == .tactilePerso)
verif("refused file", ancien.bandeau(raison: .multipoint, evenement: .refus("No.")) == C.Bandeau(ton: .erreur, titre: "This file cannot be used", detail: "No. Nothing was written."))

print("— file chosen: its confirmation opens at once, only if it can be installed")
let derniere = C.Action.remettre(recent.copies[0].url)
verif("copy", recent.propose(derniere) && !lit.propose(.remettre(lit.copies[0].url)) && !retour.propose(.remettre(retour.copies[0].url)))
verif("touch firmware", avec(ancien) { $0.perso = ("my.bin", nil) }.propose(.tactilePerso) && !avec(muet) { $0.perso = ("my.bin", nil) }.propose(.tactilePerso))

print("— files")
func fichier(_ nom: String, _ d: Data) -> URL { let u = tmp.appendingPathComponent(nom); try! d.write(to: u); return u }
func refuse(_ u: URL) -> Bool { do { _ = try FichierFirmware.reconnaitre(u); return false } catch { return !"\(error)".isEmpty } }
let libre = try Data(contentsOf: URL(fileURLWithPath: A[1]))
verif("touch firmware, whatever its name", { if case .tactile("photo.exe", let i)? = try? FichierFirmware.reconnaitre(fichier("photo.exe", libre)) { return Data(i) == libre }; return false }())
verif("empty, text, ZIP, Intel HEX, folder and missing file refused", [Data(), Data("hello".utf8), Data([0x50, 0x4B, 3, 4]) + Data(count: 5000), Data(":10".utf8) + Data(count: 5000)]
      .enumerated().allSatisfy { refuse(fichier("f\($0)", $1)) } && refuse(tmp) && refuse(tmp.appendingPathComponent("none")))
verif("another Windows program refused", refuse(fichier("p.bin", Data([0x4D, 0x5A]) + Data(count: 300_000))))
verif("size of a display chip, other content refused", refuse(fichier("a.bin", Data(count: BaseLocale.taille))))
verif("too large refused", refuse(fichier("g.bin", libre + Data(count: 400_000))))
if let p = option("--programme") {
    verif("Corsair's real updater", { if case .corsair(_, let t)? = try? FichierFirmware.reconnaitre(URL(fileURLWithPath: p)) { return TouchFlasher.versionAttendue(t) == ProgrammeCorsair.versionTactile }; return false }())
}
if let p = option("--copie") {
    verif("real copy of the display chip", { if case .copie(let c)? = try? FichierFirmware.reconnaitre(URL(fileURLWithPath: p)) { return BaseLocale.connues[c.version] != nil }; return false }())
}
print("\n\(total - echecs)/\(total)")
exit(echecs == 0 ? 0 : 1)

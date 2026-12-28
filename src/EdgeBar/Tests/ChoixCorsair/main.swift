// See run.sh.
import Foundation

// What the tested files use from the rest of the app (which needs AppKit and a screen).
enum CorrectifFlou { static func normaliser(_ img: [UInt8], version: String) -> [UInt8] { img } }
struct FirmwareVersions: Equatable { var affichage: String?, microcontroleur: String?, dalle: String? }

typealias C = ChoixCorsair
typealias M = MajCorsair
var echecs = 0, total = 0
func verif(_ nom: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    total += 1
    if !ok { echecs += 1 }
    print(ok ? "OK     " : "FAILED ", nom, ok ? "" : detail())
}
func choix(_ a: String?, _ m: String?, _ t: String?, chargeur: Bool = false, reprise: M.Reprise? = nil) -> C {
    C(versions: .init(affichage: a, microcontroleur: m, dalle: t), tactileSurChargeur: chargeur, reprise: reprise)
}
func apres(_ c: C, _ p: Puce...) -> C { var c = c; p.forEach { c.basculer($0) }; return c }
extension C { func ligne(_ p: Puce) -> Ligne { lignes.first { $0.puce == p }! } }

print("— old Edge")
let ancien = choix(M.affichageAncien, M.mcuAncien, "v2.0.25")
verif("in the order they are written: microcontroller, display chip, touch panel", ancien.lignes.map(\.puce) == [.microcontroleur, .affichage, .dalle])
verif("the two old chips ticked, never the touch panel", ancien.puces == [.microcontroleur, .affichage] && !ancien.tactile && ancien.ligne(.dalle).modifiable)
verif("without the display chip: microcontroller alone", apres(ancien, .affichage).plan == .init(mcu: true, affichage: false))
verif("without the microcontroller: the display chip goes too", apres(ancien, .microcontroleur).rien)
verif("display chip ticked again: brings the microcontroller back", apres(ancien, .microcontroleur, .affichage).plan == .init(mcu: true, affichage: true))
var jamais = true
for n in 0..<64 { var c = ancien; for k in 0..<6 { c.basculer(n >> k & 1 == 0 ? .affichage : .microcontroleur); if c.plan.affichage, !c.plan.mcu { jamais = false } } }
verif("whatever is clicked: never the display chip alone", jamais)
verif("all three", apres(ancien, .dalle).puces == [.microcontroleur, .affichage, .dalle])
verif("touch panel alone", apres(ancien, .microcontroleur, .dalle).plan.rien && apres(ancien, .microcontroleur, .dalle).tactile)

print("— other Edges")
let recent = choix(M.affichageNouveau, M.mcuNouveau, "v0.4-libre")
verif("already installed: only the touch panel can be ticked, multi-touch warned about", recent.rien && !recent.ligne(.microcontroleur).modifiable && !recent.ligne(.affichage).modifiable
      && recent.ligne(.dalle).modifiable && recent.ligne(.dalle).note?.contains("Multi-touch stops") == true)
verif("a box that cannot change does not", apres(recent, .microcontroleur, .affichage) == recent)
verif("everything installed: nothing to tick", !choix(M.affichageNouveau, M.mcuNouveau, "V2.0.26_RC19").lignes.contains(where: \.modifiable))
let affSeul = choix(M.affichageAncien, M.mcuNouveau, nil)
verif("microcontroller already new: the display chip alone", affSeul.plan == .init(mcu: false, affichage: true) && apres(affSeul, .affichage).rien)
verif("touch panel not read: cannot be ticked", !affSeul.ligne(.dalle).modifiable)
verif("unknown or unread versions: nothing but the touch panel", choix("0600V", M.mcuNouveau, "v2.0.25").rien && !choix("0600V", M.mcuNouveau, "v2.0.25").ligne(.affichage).modifiable
      && choix(nil, nil, nil).lignes.allSatisfy { !$0.modifiable })
verif("touch panel on its bootloader: can be ticked, not ticked", choix(M.affichageNouveau, M.mcuNouveau, nil, chargeur: true).ligne(.dalle).modifiable && recent.rien)
let coupe = choix(nil, nil, nil, reprise: .deuxPuces), coupeSeul = choix(nil, nil, nil, reprise: .mcuSeul)
verif("interrupted: run again as it was chosen, cannot be changed", apres(coupe, .affichage, .microcontroleur).plan == .init(mcu: true, affichage: true)
      && apres(coupeSeul, .affichage, .microcontroleur).plan == .init(mcu: true, affichage: false))
verif("names", C.noms([.microcontroleur, .affichage]) == "Microcontroller, display chip")

print("— installation, simulated")
var graine: UInt32 = 7
func bruit(_ n: Int) -> [UInt8] { (0..<n).map { _ in graine = graine &* 1103515245 &+ 12345; return UInt8(graine >> 16 & 0xFF) } }
var faux = bruit(77_648)
func poser(_ d: [UInt8], _ a: Int) { faux.replaceSubrange(a..<(a + d.count), with: d) }
poser(Array("SM32,01,SC,SQ,Coruscant LCD,V1.00.23_RC19".utf8) + [0], EdgeSimule.posVersion)
poser(EdgeSimule.marqueur, EdgeSimule.posMarqueur)
poser([0xFF, 0xFF, 0xA5, 0x5A], EdgeSimule.posValide)
let fw = ProgrammeCorsair.Firmwares(mcu: faux, affichage: bruit(524_288))
let imageTactile = [UInt8](try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))

final class FauxMilieu: MilieuMaj {
    let edge: EdgeSimule
    var reprise: M.Reprise?, marques = 0, protege = false
    init(_ e: EdgeSimule) { edge = e }
    var disponible: Bool { true }
    func conditions() -> ConditionsMaj { .init() }
    func proteger() { protege = true }
    func relacher() { protege = false }
    func laisserFinir() {}
    func ouvrir() throws -> LiaisonMaj { edge }
    func marquerInterrompue(_ r: M.Reprise?) { reprise = r; if r != nil { marques += 1 } }
}
final class Banc {
    let edge = EdgeSimule(mcu: M.mcuAncien, affichage: M.affichageAncien, image: fw.affichage)
    let dalle = TouchFlasherSimulateur(), milieu: FauxMilieu
    var tactileLance = 0, faites = -1, erreur: String?
    init() { milieu = FauxMilieu(edge); dalle.journal = { _ in } }
    var dalleIntacte: Bool { dalle.paquets == 0 }
    var dalleEcrite: Bool { dalle.contenu(0x1000, imageTactile.count) == imageTactile && dalle.applicationPresente }

    /// As the window does it.
    func installer(_ c: C) {
        var parties: [(@escaping (String?) -> Void) -> Void] = []
        if !c.plan.rien {
            let s = SeanceMaj(milieu: milieu, firmwares: fw)
            s.mcuSeul = !c.plan.affichage
            s.rebrancher = { self.edge.rebrancher() }
            parties.append { fini in
                var e: String?
                do { try s.commencer(accord: true); try s.executer() } catch { e = "\(error)" }
                s.finir(); fini(e)
            }
        }
        if c.tactile {
            parties.append { fini in
                self.tactileLance += 1
                let f = TouchFlasher(transport: self.dalle)
                do { _ = try self.dalle.chargeurPresent ? f.reprendreDepuisChargeur(imageTactile) : f.installer(imageTactile); fini(nil) } catch { fini("\(error)") }
            }
        }
        C.enchainer(parties) { self.faites = $0; self.erreur = $1 }
    }
}
let b1 = Banc(); b1.installer(apres(ancien, .dalle))
verif("three chips", b1.erreur == nil && b1.faites == 2 && b1.edge.ecart(fw) == nil && b1.dalleEcrite && !b1.milieu.protege && b1.milieu.reprise == nil, b1.erreur ?? "")
let b2 = Banc(); b2.installer(apres(ancien, .affichage))
verif("microcontroller alone: display chip and touch panel untouched", b2.erreur == nil && b2.edge.versions().mcu == M.mcuNouveau && b2.edge.versions().affichage == M.affichageAncien
      && b2.edge.affichage.allSatisfy { $0 == 0xFF } && b2.dalleIntacte && b2.milieu.reprise == nil, b2.erreur ?? "")
b2.installer(choix(M.affichageAncien, M.mcuNouveau, "v2.0.25"))
verif("  the display chip can be installed later", b2.erreur == nil && b2.edge.ecart(fw) == nil)
let b3 = Banc(); b3.installer(apres(ancien, .microcontroleur, .dalle))
verif("touch panel alone: nothing sent to the two others", b3.erreur == nil && b3.edge.trames == 0 && b3.dalleEcrite && b3.milieu.marques == 0, b3.erreur ?? "")

let b4 = Banc(); b4.edge.pannes = .init(coupurePage: 800); b4.installer(apres(ancien, .dalle))
verif("cut during the microcontroller: touch panel never started", b4.erreur != nil && b4.faites == 0 && b4.tactileLance == 0 && b4.dalleIntacte && b4.milieu.reprise == .deuxPuces && !b4.milieu.protege)
b4.edge.rebrancher(); b4.installer(choix(nil, nil, "v2.0.25", reprise: b4.milieu.reprise))
verif("  run again: both chips repaired", b4.erreur == nil && b4.edge.ecart(fw) == nil && b4.milieu.reprise == nil, b4.erreur ?? "")
let b5 = Banc(); b5.edge.pannes = .init(affichageMuet: 200_000); b5.installer(apres(ancien, .dalle))
verif("cut during the display chip: touch panel never started", b5.erreur != nil && b5.tactileLance == 0 && b5.dalleIntacte && b5.milieu.reprise == .deuxPuces)
let b6 = Banc(); b6.edge.pannes = .init(coupurePage: 800); b6.installer(apres(ancien, .affichage)); b6.edge.rebrancher()
verif("cut, microcontroller alone: remembered as such", b6.erreur != nil && b6.milieu.reprise == .mcuSeul)
b6.installer(choix(nil, nil, nil, reprise: b6.milieu.reprise))
verif("  run again: repaired, display chip still untouched", b6.erreur == nil && b6.edge.versions().mcu == M.mcuNouveau && b6.edge.affichage.allSatisfy { $0 == 0xFF }, b6.erreur ?? "")
let b7 = Banc(); b7.dalle.panneAuPaquet = 300; b7.dalle.typePanne = .silence; b7.installer(apres(ancien, .dalle))
verif("cut during the touch panel: the two others are done, and said to be", b7.erreur != nil && b7.faites == 1 && b7.edge.ecart(fw) == nil && b7.milieu.reprise == nil && b7.dalle.chargeurPresent)
b7.dalle.panneAuPaquet = nil; b7.dalle.couperAlimentation()
var c7 = choix(M.affichageNouveau, M.mcuNouveau, nil, chargeur: true); c7.basculer(.dalle); b7.installer(c7)
verif("  touch panel run again from its bootloader: repaired", b7.erreur == nil && b7.dalleEcrite, b7.erreur ?? "")

print(echecs == 0 ? "ALL \(total) TESTS PASSED" : "\(echecs) FAILURES OUT OF \(total)")
exit(echecs == 0 ? 0 : 1)

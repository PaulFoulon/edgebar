// See run.sh. Without --programme, everything runs on made-up images (no Corsair content in the repository).
import Compression
import Foundation

var echecs = 0, total = 0
func verif(_ nom: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    total += 1
    if !ok { echecs += 1 }
    print(ok ? "OK     " : "FAILED ", nom, ok ? "" : detail())
}

// Made-up images, of the real sizes
var graine: UInt32 = 7
func bruit(_ n: Int) -> [UInt8] { (0..<n).map { _ in graine = graine &* 1103515245 &+ 12345; return UInt8(graine >> 16 & 0xFF) } }
var faux = bruit(77_648)
func poser(_ d: [UInt8], _ a: Int) { faux.replaceSubrange(a..<(a + d.count), with: d) }
poser(Array("SM32,01,SC,SQ,Coruscant LCD,V1.00.23_RC19".utf8) + [0], EdgeSimule.posVersion)
poser(EdgeSimule.marqueur, EdgeSimule.posMarqueur)
poser([0xFF, 0xFF, 0xA5, 0x5A], EdgeSimule.posValide)
var fw = ProgrammeCorsair.Firmwares(mcu: faux, affichage: bruit(524_288))

print("— reading the updater")
func le(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(v >> (8 * $0) & 0xFF) } }
func deflate(_ d: [UInt8]) -> [UInt8] {
    var s = [UInt8](repeating: 0, count: d.count + 4096)
    let n = compression_encode_buffer(&s, s.count, d, d.count, nil, COMPRESSION_ZLIB)
    return Array(s[0..<n])
}
/// Loader + ZIP archive with one entry + what follows (a signature).
func archive(_ nom: String, _ contenu: [UInt8], methode: Int = 8, suite: Int = 9000) -> Data {
    let c = methode == 8 ? deflate(contenu) : contenu, n = Array(nom.utf8)
    let local = le(0x04034B50, 4) + le(20, 2) + le(8, 2) + le(methode, 2) + le(0, 4) + le(0, 12) + le(n.count, 2) + le(3, 2) + n + [1, 2, 3]
    let rep = le(0x02014B50, 4) + le(20, 4) + le(8, 2) + le(methode, 2) + le(0, 8) + le(c.count, 4) + le(contenu.count, 4)
        + le(n.count, 2) + le(0, 12) + le(0, 4) + n
    let fin = le(0x06054B50, 4) + le(0, 4) + le(1, 2) + le(1, 2) + le(rep.count, 4) + le(local.count + c.count, 4) + le(0, 2)
    return Data([0x4D, 0x5A] + bruit(7000) + local + c + rep + fin + [UInt8](repeating: 0, count: suite))
}
let iMcu = ProgrammeCorsair.Image(nom: "m", taille: fw.mcu.count, sha: ProgrammeCorsair.sha256(fw.mcu))
let iAff = ProgrammeCorsair.Image(nom: "a", taille: fw.affichage.count, sha: ProgrammeCorsair.sha256(fw.affichage))
func lire(_ d: Data) -> Result<ProgrammeCorsair.Firmwares, ProgrammeCorsair.Erreur> {
    do { return .success(try ProgrammeCorsair.lire(d, mcu: iMcu, affichage: iAff)) }
    catch let e as ProgrammeCorsair.Erreur { return .failure(e) } catch { return .failure(.illisible) }
}
func erreur(_ d: Data) -> ProgrammeCorsair.Erreur? { if case .failure(let e) = lire(d) { return e }; return nil }
let nom = ProgrammeCorsair.programmeInterne
let interne = bruit(999) + le(iAff.taille, 4) + fw.affichage + bruit(50) + le(iMcu.taille, 4) + fw.mcu + bruit(300)
for m in [0, 8] {
    let r = try? lire(archive(nom, interne, methode: m)).get()
    verif("images found, method \(m)", r?.mcu == fw.mcu && r?.affichage == fw.affichage)
}
var altere = interne; altere[999 + 4 + 1000] ^= 1
verif("one bit changed in an image: refused", erreur(archive(nom, altere)) == .autreVersion)
verif("other version of the updater: refused as such", erreur(archive(nom, bruit(200_000))) == .autreVersion)
verif("other program: refused", erreur(archive("setup.exe", interne)) == .pasLeProgramme)
verif("not a program: refused", erreur(Data(bruit(5000))) == .pasLeProgramme && erreur(Data()) == .pasLeProgramme)
let bon = archive(nom, interne)
verif("incomplete download: refused", erreur(bon.prefix(bon.count / 2)) != nil)
var plantages = 0
for k in 0..<400 {   // damaged headers: refused or read correctly, never a crash
    var d = bon; let fin = d.count - 9000
    let zone = k % 2 == 0 ? (fin - 120)..<fin : 7002..<7070
    for _ in 0..<3 { graine = graine &* 1103515245 &+ 12345; d[zone.lowerBound + Int(graine >> 8) % zone.count] = UInt8(graine >> 16 & 0xFF) }
    if case .success(let r) = lire(d), r.mcu != fw.mcu || r.affichage != fw.affichage { plantages += 1 }
}
verif("400 damaged files: never a wrong image", plantages == 0)

if let i = CommandLine.arguments.firstIndex(of: "--programme"), i + 1 < CommandLine.arguments.count {
    do {
        fw = try ProgrammeCorsair.lire(URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        verif("Corsair's real updater: both images recognized", true)
        print("       the tests below use its images")
    } catch { verif("Corsair's real updater", false, "\(error)") }
}

print("— what there is to do")
typealias M = MajCorsair
func plan(_ a: String?, _ m: String?) -> M.Plan? { try? M.plan(affichage: a, mcu: m) }
verif("both old: both", plan(M.affichageAncien, M.mcuAncien) == M.Plan(mcu: true, affichage: true))
verif("microcontroller already new: display chip only", plan(M.affichageAncien, M.mcuNouveau) == M.Plan(mcu: false, affichage: true))
verif("up to date: nothing", plan(M.affichageNouveau, M.mcuNouveau)?.rien == true)
verif("unknown or unread versions: refused", plan("0600V", M.mcuAncien) == nil && plan(M.affichageAncien, "V1.00.24") == nil
      && plan(M.affichageAncien, "V1.00.2") == nil && plan(nil, "V1.00.22") == nil && plan(nil, nil) == nil)
verif("display chip without a version, microcontroller up to date: repair", plan(nil, M.mcuNouveau) == M.Plan(mcu: false, affichage: true))
verif("display chip without a version, old microcontroller: both", plan(nil, M.mcuAncien) == M.Plan(mcu: true, affichage: true))


print("— frames")
let t0 = M.tramePage(fw.mcu, 0), der = M.nombrePages(fw.mcu) - 1, tn = M.tramePage(fw.mcu, der)
verif("1618 pages, the last one of 32 bytes", der == 1617 && t0[5] == 50 && tn[5] == 34)
verif("page 0: 01 0C 00 00 00 32, inverted data", Array(t0[0..<6]) == [1, 0x0C, 0, 0, 0, 0x32] && Array(t0[6..<54]) == fw.mcu[0..<48].map { ~$0 })
verif("last page: number on two bytes, high byte first", tn[3] == 0x06 && tn[4] == 0x51 && tn[40...].allSatisfy { $0 == 0 })
verif("display chip: 01 20 44 33 22 11 00 00 08 00", Array(M.trameAffichage(524_288)[0..<10]) == [1, 0x20, 0x44, 0x33, 0x22, 0x11, 0, 0, 8, 0])

print("— update of a simulated Edge")
func edge(_ p: EdgeSimule.Pannes = .init(), mcu: String = M.mcuAncien, aff: String? = M.affichageAncien) -> EdgeSimule {
    let e = EdgeSimule(mcu: mcu, affichage: aff, image: fw.affichage); e.pannes = p; return e
}
/// nil: success.
func maj(_ e: EdgeSimule, rebranchements: UnsafeMutablePointer<Int>? = nil, journal: ((String) -> Void)? = nil) -> String? {
    let m = MajCorsair(liaison: e, firmwares: fw)
    m.rebrancher = { rebranchements?.pointee += 1; e.rebrancher() }
    if let journal { m.journal = journal }
    do { try m.executer(); return nil } catch { return "\(error)" }
}
func essai(_ nom: String, _ p: EdgeSimule.Pannes = .init(), passes: Int = 0, rebranche: Int = 0) {
    let e = edge(p); var r = 0, reprises = 0
    let err = maj(e, rebranchements: &r) { if $0.hasPrefix("pass ") { reprises += 1 } }
    verif(nom, err == nil && e.ecart(fw) == nil && e.versions().mcu == M.mcuNouveau && e.versions().affichage == M.affichageNouveau
          && reprises == passes && r == rebranche && e.parasites == 0,
          "\(err ?? "no error"), \(e.ecart(fw) ?? "same content"), \(reprises) passes, \(r) replugs")
}
essai("both chips: content identical, bootloader and page 0x12800 untouched")
essai("cable to plug in again for each change of mode", .init(resetUSBManuel: true), rebranche: 2)
essai("reply to a page lost: starts over from page 0", .init(reponsePerdue: 900), passes: 1)
essai("reply to the last page lost", .init(reponsePerdue: 1617), passes: 1)
essai("page refused: starts over", .init(pageRefusee: 1), passes: 1)
essai("display chip: a lost answer is sent again", .init(demandePerdue: 51_200))
essai("display chip: the last answer lost", .init(demandePerdue: 524_288 - 16))

let e1 = edge(.init(coupurePage: 800))
verif("power cut while writing: failure reported", maj(e1) != nil)
e1.rebrancher()
verif("  stays on its bootloader, old firmware not started", e1.mode == .chargeur && !e1.firmwareValide)
verif("  update run again: repaired", maj(e1) == nil && e1.ecart(fw) == nil)
let e2 = edge(.init(coupurePage: 0xFFFF)); _ = maj(e2); e2.rebrancher()
verif("power cut before the end frame: still on its bootloader, then repaired", e2.mode == .chargeur && maj(e2) == nil && e2.ecart(fw) == nil)
let e3 = edge(.init(toujoursRefuser: true))
let r3 = maj(e3)
verif("pages always refused: stops after 3 passes, no end frame, display chip untouched",
      r3?.contains("could not be written") == true && e3.trames == 1 + 3 && e3.affichage.allSatisfy { $0 == 0xFF }, r3 ?? "")
let e4 = edge(.init(affichageMuet: 200_000))
verif("display chip: the Edge stops asking: failure reported", maj(e4)?.contains("stopped asking") == true)
e4.pannes = .init(); e4.rebrancher()
verif("  plugged in again, version unreadable: update run again, repaired", e4.versions().affichage == nil && maj(e4) == nil && e4.ecart(fw) == nil)
let e8 = edge(aff: nil)
verif("black Edge, old microcontroller: both chips written, repaired", maj(e8) == nil && e8.ecart(fw) == nil
      && e8.versions().affichage == M.affichageNouveau && e8.versions().mcu == M.mcuNouveau)
let e5 = edge(mcu: "V1.00.22"), e6 = edge(mcu: M.mcuNouveau, aff: M.affichageNouveau)
verif("unknown version: nothing sent", maj(e5) != nil && e5.trames == 0)
verif("up to date: nothing sent", maj(e6) == nil && e6.trames == 0)
let e7 = edge(mcu: M.mcuNouveau)
verif("microcontroller already new: only the display chip is written", maj(e7) == nil && e7.trames == 1 + 10_240
      && Array(e7.affichage[0..<fw.affichage.count]) == fw.affichage, "\(e7.trames)")

print("— the same through the USB link, with made-up devices")
func majUSB(_ f: FauxTransport, rebranchements: UnsafeMutablePointer<Int>? = nil) -> String? {
    let m = MajCorsair(liaison: LiaisonUSB(transport: f), firmwares: fw)
    m.rebrancher = { rebranchements?.pointee += 1; f.rebrancher() }
    do { try m.executer(); return nil } catch { return "\(error)" }
}
func essaiUSB(_ nom: String, _ p: EdgeSimule.Pannes = .init(), rebranche: Int = 0, _ regler: (FauxTransport) -> Void = { _ in }) {
    let f = FauxTransport(edge(p)); regler(f); var r = 0
    let err = majUSB(f, rebranchements: &r)
    verif(nom, err == nil && f.edge.ecart(fw) == nil && r == rebranche && f.edge.parasites == 0 && f.tropTot == 0,
          "\(err ?? "no error"), \(f.edge.ecart(fw) ?? "same content"), \(r) replugs, \(f.edge.parasites) stray, \(f.tropTot) too early")
}
essaiUSB("both chips, reconnections included, no stray frame")
essaiUSB("cable to plug in again for each change of mode", .init(resetUSBManuel: true), rebranche: 2)
essaiUSB("lost reply, then refused page", .init(reponsePerdue: 900, pageRefusee: 1200))
essaiUSB("mode changes whose frame is reported as failed") { $0.echecApparent = true }
let f1 = FauxTransport(edge()); f1.intrus = true
verif("two Edges connected: nothing sent", majUSB(f1)?.contains("more than one") == true && f1.envois == 0)
let f2 = FauxTransport(edge(mcu: M.mcuNouveau, aff: M.affichageNouveau))
let v2 = LiaisonUSB(transport: f2).versions()
verif("versions read among other reports", v2.affichage == M.affichageNouveau && v2.mcu == M.mcuNouveau, "\(v2)")
let f3 = FauxTransport(edge(.init(coupurePage: 800)))
let r3u = majUSB(f3); f3.rebrancher()
verif("power cut, then run again: repaired", r3u != nil && majUSB(f3) == nil && f3.edge.ecart(fw) == nil, r3u ?? "")
let f4 = FauxTransport(edge()), l4 = LiaisonUSB(transport: f4)
verif("nothing can be sent before the Edge has been recognized", !l4.envoyer(M.trameChargeur) && f4.envois == 0)
_ = l4.attendre(.normal, 5)
verif("bootloader page refused in normal mode, unknown commands refused", !l4.envoyer(M.tramePage(fw.mcu, 0))
      && !l4.envoyer(M.trame([1, 0x08])) && !l4.envoyer([1, 0x09]) && f4.envois == 0)
f4.rebrancher(); f4.pomper(3)
verif("after a reconnection: nothing sent until it is recognized again", !l4.envoyer(M.trame([1, 0x09])) && l4.attendre(.normal, 5) && l4.envoyer(M.trame([1, 0x09])))

print("— protections")
final class FauxMilieu: MilieuMaj {
    let transport: FauxTransport
    var disponible = true, etat = ConditionsMaj(), refusOuvrir = false
    /// What happens while the last requests finish.
    var pendantAttente: () -> Void = {}
    var suite: [String] = [], interrompue = false
    init(_ t: FauxTransport) { transport = t }
    func conditions() -> ConditionsMaj { var c = etat; if suite.last == "attente" { c.edgeOccupe = true }; return c }
    func proteger() { suite.append("proteger") }
    func relacher() { suite.append("relacher") }
    func laisserFinir() { suite.append("attente"); pendantAttente() }
    func ouvrir() throws -> LiaisonMaj {
        suite.append("ouvrir")
        if refusOuvrir { throw M.Erreur("macOS refused access to the Edge.") }
        return LiaisonUSB(transport: transport)
    }
    func marquerInterrompue(_ r: M.Reprise?) { suite.append(r != nil ? "marque" : "efface"); interrompue = r != nil }
}
/// As the app does it. nil: done.
func seance(_ m: FauxMilieu, accord: Bool = true) -> String? {
    let s = SeanceMaj(milieu: m, firmwares: fw)
    s.rebrancher = { m.transport.rebrancher() }
    do { try s.commencer(accord: accord) } catch { s.finir(); return "\(error)" }
    defer { s.finir(); s.finir() }
    do { try s.executer(); return nil } catch { return "\(error)" }
}
func refus(_ nom: String, accord: Bool = true, _ regler: (FauxMilieu) -> Void) {
    let m = FauxMilieu(FauxTransport(edge())); regler(m)
    let e = seance(m, accord: accord)
    verif("refused, nothing touched: " + nom, e != nil && m.suite.isEmpty && m.transport.envois == 0, "\(e ?? "accepted") \(m.suite)")
}
refus("USB access locked") { $0.disponible = false }
refus("no agreement", accord: false) { _ in }
refus("on battery") { $0.etat.secteur = false }
refus("MacBook closed") { $0.etat.capotFerme = true }
refus("Edge already being read or written") { $0.etat.edgeOccupe = true }
refus("another program open") { $0.etat.autreProgramme = "iCUE" }
let p1 = FauxMilieu(FauxTransport(edge())), rp1 = seance(p1)
verif("whole update: protected first, released once at the end", rp1 == nil && p1.transport.edge.ecart(fw) == nil
      && p1.suite == ["proteger", "attente", "ouvrir", "marque", "efface", "relacher"], "\(rp1 ?? "") \(p1.suite)")
let p2 = FauxMilieu(FauxTransport(edge())); p2.pendantAttente = { p2.etat.secteur = false }
let rp2 = seance(p2)
verif("charger unplugged just before: nothing sent, app released", rp2?.contains("mains") == true && p2.transport.envois == 0
      && p2.suite == ["proteger", "attente", "relacher"], "\(p2.suite)")
let p3 = FauxMilieu(FauxTransport(edge())); p3.refusOuvrir = true
verif("access refused by macOS: app released", seance(p3) != nil && p3.suite == ["proteger", "attente", "ouvrir", "relacher"], "\(p3.suite)")
let p4 = FauxMilieu(FauxTransport(edge(.init(coupurePage: 800))))
let rp4 = seance(p4), marque4 = p4.interrompue
verif("power cut: app released, interruption remembered", rp4 != nil && marque4 && p4.suite.last == "relacher", "\(p4.suite)")
p4.transport.rebrancher()
verif("run again: repaired, interruption forgotten", seance(p4) == nil && !p4.interrompue && p4.transport.edge.ecart(fw) == nil)
let p5 = FauxMilieu(FauxTransport(edge(mcu: M.mcuNouveau, aff: M.affichageNouveau)))
verif("nothing to update: never marked as interrupted", seance(p5) == nil && !p5.suite.contains("marque"), "\(p5.suite)")
let s6 = SeanceMaj(milieu: p5, firmwares: fw); p5.suite = []
verif("not started: cannot run", (try? s6.executer()) == nil && p5.suite.isEmpty)


print("— copy of the current firmware")
/// As the app does it with the box checked. `copie`: what the copy does.
func seanceCopie(_ m: FauxMilieu, _ copie: @escaping () throws -> Void) -> String? {
    let s = SeanceMaj(milieu: m, firmwares: fw)
    s.sauvegarder = { m.suite.append("copie"); try copie() }
    do { try s.commencer(accord: true); defer { s.finir() }; try s.executer(); return nil } catch { return "\(error)" }
}
let c1 = FauxMilieu(FauxTransport(edge())); var envoisAvant = -1
let rc1 = seanceCopie(c1) { envoisAvant = c1.transport.envois }
verif("made once, app held back, before anything is sent", rc1 == nil && envoisAvant == 0 && c1.transport.edge.ecart(fw) == nil
      && c1.suite == ["proteger", "attente", "copie", "ouvrir", "marque", "efface", "relacher"], "\(rc1 ?? "") \(c1.suite)")
let c2 = FauxMilieu(FauxTransport(edge()))
let rc2 = seanceCopie(c2) { throw M.Erreur("the copy could not be saved") }
verif("copy failed: update not started, app released", rc2?.contains("Nothing was written") == true && c2.transport.envois == 0
      && c2.suite == ["proteger", "attente", "copie", "relacher"], "\(rc2 ?? "accepted") \(c2.suite)")
let c3 = FauxMilieu(FauxTransport(edge()))
let rc3 = seanceCopie(c3) { c3.etat.secteur = false }
verif("charger unplugged during the copy: nothing sent", rc3?.contains("mains") == true && c3.transport.envois == 0, "\(c3.suite)")

print("— installation offered")
verif("the USB access is unlocked", TransportIOKit.activee)   // never created here: no real device

print(echecs == 0 ? "ALL \(total) TESTS PASSED" : "\(echecs) FAILURES OUT OF \(total)")
exit(echecs == 0 ? 0 : 1)

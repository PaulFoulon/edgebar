// See run.sh. Without --programme, everything runs on made-up files (no Corsair content in the repository).
import Foundation

var echecs = 0, total = 0
func verif(_ nom: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    total += 1
    if !ok { echecs += 1 }
    print(ok ? "OK     " : "FAILED ", nom, ok ? "" : detail())
}
typealias P = ProgrammeCorsair

func ligne(_ type: UInt8, _ adresse: Int, _ d: [UInt8]) -> String {
    let o = [UInt8(d.count), UInt8(adresse >> 8 & 0xFF), UInt8(adresse & 0xFF), type] + d
    return ":" + (o + [0 &- o.reduce(0, &+)]).map { String(format: "%02X", $0) }.joined()
}
/// Image → Intel HEX, 16 bytes a line, with a segment line at each 64 KB (as in Corsair's file).
func hex(_ img: [UInt8], depart: Int = 0x1000) -> [String] {
    var l: [String] = [], haut = 0, k = 0
    while k < img.count {
        let a = depart + k
        if a >> 16 != haut { haut = a >> 16; l.append(ligne(2, 0, [UInt8(haut << 4), 0])) }
        let n = min(16, img.count - k, 0x10000 - a & 0xFFFF)
        l.append(ligne(0, a & 0xFFFF, Array(img[k..<k + n]))); k += n
    }
    return l + [ligne(3, 0, [0, 0, 0x10, 0]), ligne(1, 0, [])]
}
func octets(_ l: [String], fin: String = "\r\n") -> [UInt8] { Array((l.joined(separator: fin) + fin).utf8) }
func decoder(_ l: [String], fin: String = "\r\n") -> [UInt8]? { P.decoderHex(octets(l, fin: fin), depart: 0x1000) }

print("— Intel HEX")
var graine: UInt32 = 5
let img = (0..<67_028).map { _ -> UInt8 in graine = graine &* 1103515245 &+ 12345; return UInt8(graine >> 16 & 0xFF) }
let bon = hex(img)
verif("made-up image, beyond 64 KB: same bytes", decoder(bon) == img && decoder(bon, fin: "\n") == img)
verif("small letters", decoder(bon.map { $0.lowercased() }) == img)
var l = bon; l.remove(at: 100); verif("missing line: refused", decoder(l) == nil)
l = bon; l.swapAt(10, 11); verif("lines in the wrong order: refused", decoder(l) == nil)
l = bon; l.insert(l[10], at: 10); verif("repeated line: refused", decoder(l) == nil)
l = bon; l.removeLast(); verif("no end line (cut file): refused", decoder(l) == nil)
l = bon + [bon[0]]; verif("data after the end: refused", decoder(l) == nil)
l = bon; l[7] = String(l[7].dropLast(1)) + (l[7].last == "0" ? "1" : "0"); verif("wrong checksum: refused", decoder(l) == nil)
l = bon; l[7] = String(l[7].dropLast(2)); verif("short line: refused", decoder(l) == nil)
l = bon; l[7] = ":zz" + l[7].dropFirst(3); verif("not hexadecimal: refused", decoder(l) == nil)
l = bon; l.insert(ligne(9, 0, []), at: 3); verif("unknown line type: refused", decoder(l) == nil)
verif("other start address: refused", decoder(hex(img, depart: 0x2000)) == nil)
verif("empty, or a single colon: refused", P.decoderHex([], depart: 0x1000) == nil && P.decoderHex([0x3A], depart: 0x1000) == nil)

print("— Corsair's updater")
/// Loader + ZIP archive holding the inner program, not compressed.
func programme(_ interne: [UInt8]) -> Data {
    func le(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(v >> (8 * $0) & 0xFF) } }
    let n = Array(P.programmeInterne.utf8)
    let local = le(0x04034B50, 4) + le(20, 2) + le(0, 4) + le(0, 4) + le(0, 12) + le(n.count, 2) + le(0, 2) + n
    let rep = le(0x02014B50, 4) + le(20, 4) + le(0, 4) + le(0, 8) + le(interne.count, 4) + le(interne.count, 4) + le(n.count, 2) + le(0, 12) + le(0, 4) + n
    let fin = le(0x06054B50, 4) + le(0, 4) + le(1, 2) + le(1, 2) + le(rep.count, 4) + le(local.count + interne.count, 4) + le(0, 2)
    return Data([0x4D, 0x5A] + [UInt8](repeating: 7, count: 500) + local + interne + rep + fin)
}
func refus(_ d: Data, _ i: P.Image) -> P.Erreur? {
    do { _ = try P.lireTactile(d, tactile: i); return nil } catch { return error as? P.Erreur }
}
let h = octets(bon), i = P.Image(nom: "t", taille: h.count, sha: P.sha256(h))
let interne = [UInt8](repeating: 1, count: 300) + (0..<4).map { UInt8(h.count >> (8 * $0) & 0xFF) } + h + [UInt8](repeating: 2, count: 300)
verif("firmware found and converted", (try? P.lireTactile(programme(interne), tactile: i)) == img)
var change = interne; change[4000] ^= 1
verif("one byte changed: refused", refus(programme(change), i) == .autreVersion)
verif("updater without the known firmware: refused", refus(programme(interne), P.imageTactile) == .autreVersion)
verif("not a program: refused", refus(Data(h), i) == .pasLeProgramme)
let casse = octets(Array(bon.dropLast())), ic = P.Image(nom: "t", taille: casse.count, sha: P.sha256(casse))
verif("recognized but unreadable HEX: refused", refus(programme((0..<4).map { UInt8(casse.count >> (8 * $0) & 0xFF) } + casse), ic) == .abime)

if let k = CommandLine.arguments.firstIndex(of: "--programme"), k + 1 < CommandLine.arguments.count {
    print("— real updater")
    do {
        let t = Date(), v = try P.lireTactile(URL(fileURLWithPath: CommandLine.arguments[k + 1]))
        print(String(format: "       read in %.2f s", Date().timeIntervalSince(t)))
        verif("official V2.0.26_RC19, in the allow list of the panel write", TouchFlasher.identifier(v)?.hasPrefix("official V2.0.26_RC19") == true)
        verif("right shape, right version", TouchFlasher.formatAnormal(v) == nil && TouchFlasher.versionAttendue(v) == "V2.0.26_RC19", TouchFlasher.versionAttendue(v) ?? "—")
        verif("the Mac update still finds its two images", (try? P.lire(URL(fileURLWithPath: CommandLine.arguments[k + 1]))) != nil)
    } catch { verif("Corsair's real updater", false, "\(error)") }
}
// as answered by the real panel: Corsair's version is padded with spaces, then zeros
verif("version read from the panel: spaces and zeros removed",
      TouchFlasher.texteVersion(Array(" V2.0.26_RC19  ".utf8) + [0, 0, 0, 0, 0]) == ProgrammeCorsair.versionTactile)

print(echecs == 0 ? "ALL \(total) TESTS PASSED" : "\(echecs) FAILURES OUT OF \(total)")
exit(echecs == 0 ? 0 : 1)

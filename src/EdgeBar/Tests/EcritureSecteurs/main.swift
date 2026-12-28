// Simulation tests of the full read and the sector write (src/EdgeBar/EcritureSecteurs.swift): the real engine against a
// simulated display chip (RTD2555, Zbit flash), no screen, no Corsair file (synthetic images).
// Run: src/EdgeBar/Tests/EcritureSecteurs/run.sh
// Optional: run.sh --images <folder>: also the real images read from a screen on 11 Dec 2026 (rocket, Corsair and
// smiley logos). They are not included: they hold Corsair's firmware.
import Foundation

// MARK: Test helpers

var echecs = 0, total = 0
func verif(_ nom: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    total += 1
    if !ok { echecs += 1 }
    print(ok ? "OK     " : "FAILED ", nom, ok ? "" : detail())
}
let silence: (String) -> Void = { _ in }
let taille = RTDSecteurs.taille
/// Sectors EdgeBar may write: logo (0501V_RC21), EDID (0x3000), backup copy of the Corsair logo.
let autorises: Set<Int> = RTDSecteurs.secteurs([0x62973..<0x636CB, 0x636FB..<0x65FA1, 0x32DF..<0x335F, 0x7D800..<0x80000])

/// Reproducible synthetic image (pseudo-random, with an FF chunk in 0x62000).
func imageSynthetique(_ graine: UInt32) -> [UInt8] {
    var x = graine, img = [UInt8](repeating: 0, count: taille)
    for i in 0..<taille { x = x &* 1103515245 &+ 12345; img[i] = UInt8(truncatingIfNeeded: x >> 16) }
    for i in 0x62000..<0x62040 { img[i] = 0xFF }
    return img
}
/// `base` with a new "logo": the logo areas replaced (as a logo change does).
func avecLogo(_ base: [UInt8], graine: UInt32) -> [UInt8] {
    var img = base, x = graine
    for z in [0x62973..<0x636CB, 0x636FB..<0x65FA1] { for i in z { x = x &* 1664525 &+ 1013904223; img[i] = UInt8(truncatingIfNeeded: x >> 24) } }
    return img
}
enum Issue: Equatable { case reussi, rien, indisponible, echec, perte(Bool) }
func ecrire(_ p: PuceSimulee, cible: [UInt8], connue: [UInt8], autorises a: Set<Int> = autorises) -> (Issue, String) {
    do {
        let r = try RTDSecteurs.ecrire(cible: cible, connue: connue, autorises: a, liaison: p, journal: silence)
        return (r.hasPrefix("nothing") ? .rien : .reussi, r)
    } catch let e as ErreurSecteurs {
        switch e {
        case .indisponible: return (.indisponible, "\(e)")
        case .echec: return (.echec, "\(e)")
        case .perteISP(_, let c): return (.perte(c), "\(e)")
        }
    } catch { return (.echec, "\(error)") }
}
func image(_ p: PuceSimulee) -> [UInt8] { Array(p.flash[0..<taille]) }

// MARK: Write guard

print("— write guard")
func garde(_ nom: String, admis: Bool, arme: Int? = 0x64000, verifies: Bool = true, _ ops: [(UInt8, UInt8)], fifo: Int? = nil) {
    var g = GardeSecteurs(autorises: autorises)
    g.opcodesVerifies = verifies
    if let a = arme { _ = g.armer(a) }
    var ok = true
    for (k, (r, v)) in ops.enumerated() {
        if let f = fifo, k == ops.count - 1, g.controleFIFO(f) != nil { ok = false; break }
        if g.controle(r, v) != nil { ok = false; break }
    }
    verif("guard: \(nom) → \(admis ? "allowed" : "refused")", ok == admis)
}
func adr(_ a: Int) -> [(UInt8, UInt8)] { [(0x64, UInt8(a >> 16)), (0x65, UInt8((a >> 8) & 0xFF)), (0x66, UInt8(a & 0xFF))] }
let effacer: [(UInt8, UInt8)] = [(0x60, 0xB8), (0x61, 0x20), (0x60, 0xB8), (0x60, 0xB9)]
garde("erase of the armed sector", admis: true, adr(0x64000) + effacer)
garde("program of 32 bytes in the armed sector", admis: true, [(0x71, 0x1F)] + adr(0x64FE0) + [(0x6F, 0xA0)], fifo: 32)
garde("erase of another sector", admis: false, adr(0x63000) + effacer)
garde("erase with no armed sector", admis: false, arme: nil, adr(0x64000) + effacer)
garde("erase before the opcodes are checked", admis: false, verifies: false, adr(0x64000) + effacer)
garde("64 KB block erase (D8)", admis: false, adr(0x64000) + [(0x60, 0xB8), (0x61, 0xD8), (0x60, 0xB9)])
garde("whole chip erase (60 = A0)", admis: false, [(0x60, 0xA0)])
garde("PERMANENT status register (60 = 68)", admis: false, [(0x60, 0x68)])
garde("program outside the armed sector", admis: false, [(0x71, 0x1F)] + adr(0x65000) + [(0x6F, 0xA0)], fifo: 32)
garde("program running past the sector (0x64FF0, 32 bytes)", admis: false, [(0x71, 0x1F)] + adr(0x64FF0) + [(0x6F, 0xA0)], fifo: 32)
garde("prefix 0x63 = 06", admis: false, [(0x63, 0x06)])
garde("register 0xEE (chip restart)", admis: false, [(0xEE, 0x02)])
do {
    var g = GardeSecteurs(autorises: autorises)
    verif("guard: only allowed sectors can be armed (0x3000, 0x64000, 0x7F000 yes; 0x0, 0x40000, 0xBB000 no)",
          g.armer(0x3000) && g.armer(0x64000) && g.armer(0x7F000) && !g.armer(0x0) && !g.armer(0x40000) && !g.armer(0xBB000))
}

// MARK: Full read

print("— full read")
/// Full read of `taille` bytes from the simulated chip; nil if it throws.
func lireTout(_ p: PuceSimulee, taille t: Int = taille, reconnexions: UnsafeMutablePointer<Int>? = nil) -> (image: [UInt8], relectures: Int, paquet: Int)? {
    try? RTDSecteurs.lireTout(taille: t, liaison: p, reconnecter: { reconnexions?.pointee += 1; return p }, journal: silence)
}
/// Only the read-only writes: ISP mode and checksum, read command and opcode, addresses.
func lectureSeule(_ p: PuceSimulee) -> Bool {
    p.effacements == 0 && p.programmations == 0 && p.ecrituresSR == 0 && p.ecritures.allSatisfy { w in
        switch w[0] {
        case 0x6F: return [0x80, 0x84, 0x01, 0x00].contains(w[1])
        case 0x60: return w[1] == 0x46 || w[1] == 0x47
        case 0x61: return w[1] == 0x03
        case 0x64, 0x65, 0x66, 0x72, 0x73, 0x74: return true
        default: return false
        }
    }
}
do {
    let i0 = imageSynthetique(1)
    let p = PuceSimulee(image: i0)
    let r = lireTout(p)
    verif("full read: right image, 1 KB reads, nothing read again, chip out of ISP mode",
          r?.image == i0 && r?.paquet == 1024 && r?.relectures == 0 && p.taillesLues == [1024] && !p.isp, "\(String(describing: r?.paquet)) \(p.taillesLues)")
    verif("full read: read only (no erase, no program, no status register, only allowed writes)", lectureSeule(p))
    verif("full read: 4 reads of 1 KB per command (512 reads for 512 KB)", p.lecturesBloc == 512, "\(p.lecturesBloc)")
}
do {
    let i0 = imageSynthetique(2)
    let p = PuceSimulee(image: i0); p.paquetMax = 256
    let r = lireTout(p)
    verif("macOS refuses more than 256 bytes: 256-byte reads instead, right image", r?.image == i0 && r?.paquet == 256, "\(String(describing: r?.paquet))")
    let p2 = PuceSimulee(image: i0); p2.paquetMax = 32
    let r2 = lireTout(p2)
    verif("macOS refuses more than 32 bytes: back to the earlier method (32 bytes), right image",
          r2?.image == i0 && r2?.paquet == 32 && lectureSeule(p2), "\(String(describing: r2?.paquet))")
}
do {
    let i0 = imageSynthetique(3)
    let p = PuceSimulee(image: i0); p.fenetreMax = 0x400
    let r = lireTout(p)
    verif("the chip reads only 1 KB per command (wrong data beyond): caught by the checksum, earlier method, right image",
          r?.image == i0 && r?.paquet == 32, "\(String(describing: r?.paquet))")
}
do {
    let i0 = imageSynthetique(4)
    let p = PuceSimulee(image: i0); p.coupure = (a: 100, n: 1)
    var reconnexions = 0
    let r = lireTout(p, reconnexions: &reconnexions)
    verif("channel cut for a moment (1 read refused): link restored, same speed, right image",
          r?.image == i0 && r?.paquet == 1024 && r?.relectures == 1 && reconnexions == 1, "\(String(describing: r?.relectures)) \(reconnexions)")
    let p2 = PuceSimulee(image: i0); p2.coupure = (a: 100, n: 40)
    let r2 = lireTout(p2)
    verif("channel cut for longer (40 reads refused): resumed, right image", r2?.image == i0, "\(String(describing: r2?.paquet))")
}
do {
    let i0 = imageSynthetique(5)
    let p = PuceSimulee(image: i0); p.sortieISPA = 200
    let r = lireTout(p)
    verif("the chip leaves ISP mode by itself during the read: back in ISP mode, right image, read only",
          r?.image == i0 && p.sessions == 2 && lectureSeule(p), "sessions \(p.sessions)")
}
do {
    let i0 = imageSynthetique(6)
    let p = PuceSimulee(image: i0)
    let r = lireTout(p, taille: 0x10000)
    verif("read of the first 64 KB (check after the fix): right", r?.image == Array(i0[0..<0x10000]))
    verif("size refused (not a multiple of 4 KB): error, no ISP session",
          (try? RTDSecteurs.lireTout(taille: 0x1234, liaison: PuceSimulee(image: i0))) == nil)
}

// MARK: Writes

print("— writes")
do {
    let i0 = imageSynthetique(1), logo = avecLogo(i0, graine: 7)
    let p = PuceSimulee(image: i0)
    let (issue, msg) = ecrire(p, cible: logo, connue: i0)
    verif("logo change: written, screen = target image, status FC restored, WP# restored",
          issue == .reussi && image(p) == logo && p.etat1 == 0xFC && p.internes[0xFE02] == 0 && p.internes[0x1012] == 1 && !p.isp, msg)
    verif("logo change: only the 4 logo sectors erased", p.effacements == 4, "\(p.effacements)")
    verif("logo change: order 0x64000, 0x63000, 0x65000, 0x62000",
          msg.contains("0x64000, 0x63000, 0x65000, 0x62000"), msg)
    verif("logo change: settings (second half) unchanged", p.flash[0xBB000..<0xBD000].elementsEqual((0xBB000..<0xBD000).map { UInt8($0 & 0x7F) }))
}
do {
    let i0 = imageSynthetique(2)
    var fix = i0
    for i in 0x3315..<0x3320 { fix[i] ^= 0x5A }          // sharp picture fix: a few EDID bytes
    let p = PuceSimulee(image: i0)
    let (issue, msg) = ecrire(p, cible: fix, connue: i0)
    verif("sharp picture fix: one sector (0x3000) written", issue == .reussi && image(p) == fix && p.effacements == 1, msg)
}
do {
    let i0 = imageSynthetique(3), logo = avecLogo(i0, graine: 9)
    let p = PuceSimulee(image: i0); p.etat1 = 0x04
    let (issue, msg) = ecrire(p, cible: logo, connue: i0)
    verif("starting status 04 (after a microcontroller write): written, 04 restored", issue == .reussi && image(p) == logo && p.etat1 == 0x04, msg)
}
do {
    let i0 = imageSynthetique(4)
    let p = PuceSimulee(image: i0)
    let (issue, _) = ecrire(p, cible: i0, connue: i0)
    verif("same image: nothing to write, no ISP session", issue == .rien && p.sessions == 0)
}
do {
    let i0 = imageSynthetique(5)
    var hors = avecLogo(i0, graine: 3); hors[0x10000] ^= 1
    let p = PuceSimulee(image: i0)
    let (issue, msg) = ecrire(p, cible: hors, connue: i0)
    verif("sector outside the allowed ones: unavailable, no ISP session", issue == .indisponible && p.sessions == 0 && p.effacements == 0, msg)
}
do {
    let i0 = imageSynthetique(6), logo = avecLogo(i0, graine: 5)
    var ecran = i0; ecran[0x20000] ^= 1                  // the screen changed since the read
    let p = PuceSimulee(image: ecran)
    let (issue, msg) = ecrire(p, cible: logo, connue: i0)
    verif("screen differs from the known image: unavailable, nothing erased", issue == .indisponible && p.effacements == 0 && image(p) == ecran, msg)
}
do {
    let i0 = imageSynthetique(7), logo = avecLogo(i0, graine: 2)
    let p = PuceSimulee(image: i0); p.etat1 = 0x9C
    let (issue, msg) = ecrire(p, cible: logo, connue: i0)
    verif("unknown status (9C): unavailable, nothing erased", issue == .indisponible && p.effacements == 0, msg)
}
do {
    let i0 = imageSynthetique(8), logo = avecLogo(i0, graine: 4)
    let p = PuceSimulee(image: i0); p.wpSuitB = false
    let (issue, msg) = ecrire(p, cible: logo, connue: i0)
    verif("protection locked: unavailable, nothing erased, WP# restored", issue == .indisponible && p.effacements == 0 && p.internes[0xFE02] == 0 && image(p) == i0, msg)
}
do {
    let i0 = imageSynthetique(9), logo = avecLogo(i0, graine: 6)
    let p = PuceSimulee(image: i0); p.erreurPersistante = 0x65000
    let (issue, msg) = ecrire(p, cible: logo, connue: i0)
    verif("lasting error in 0x65000: failure (the microcontroller will rewrite everything), protection restored",
          issue == .echec && p.etat1 == 0xFC && p.internes[0xFE02] == 0 && !p.isp && p.flash[0x62000..<0x63000].elementsEqual(i0[0x62000..<0x63000]), msg)
}
do {
    let i0 = imageSynthetique(10), logo = avecLogo(i0, graine: 8)
    let p = PuceSimulee(image: i0); p.redemarrageA = 300
    let (issue, msg) = ecrire(p, cible: logo, connue: i0)
    verif("restart in the middle of a write: immediate stop, started write reported, nothing sent afterwards",
          issue == .perte(true) && p.ecrituresApresRedemarrage == 0, msg)
}
do {
    let i0 = imageSynthetique(11), logo = avecLogo(i0, graine: 1)
    let p = PuceSimulee(image: i0); p.redemarrageA = 5
    let (issue, msg) = ecrire(p, cible: logo, connue: i0)
    verif("restart during the comparison: stop, no write started", issue == .perte(false) && p.effacements == 0, msg)
}

// MARK: Real images (optional)

if let i = CommandLine.arguments.firstIndex(of: "--images"), i + 1 < CommandLine.arguments.count {
    print("— real images of 11 Dec 2026")
    let soft = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    func lire(_ p: String) -> [UInt8]? { (try? Data(contentsOf: soft.appendingPathComponent(p))).map { [UInt8]($0) } }
    if let fusee = lire("firmware/backup-ecran-2026-12-11/rtd_scaler_512Ko_lu.bin"),
       let corsair = lire("firmware/logo-essai/rtd_0501V_RC21_719_logo_corsair_sur_ecran_2026-12-11.bin"),
       let smiley = lire("firmware/logo-essai/rtd_0501V_RC21_719_logo_smiley_sur_ecran_2026-12-11.bin") {
        for (nom, de, vers) in [("rocket → Corsair", fusee, corsair), ("rocket → smiley", fusee, smiley), ("Corsair → rocket", corsair, fusee)] {
            let p = PuceSimulee(image: de)
            let (issue, msg) = ecrire(p, cible: vers, connue: de)
            verif("\(nom): written, 4 sectors, screen = target image", issue == .reussi && image(p) == vers && p.effacements == 4, msg)
        }
        for (nom, img) in [("rocket", fusee), ("Corsair", corsair), ("smiley", smiley)] {
            verif("full read of the \"\(nom)\" screen: right image", lireTout(PuceSimulee(image: img))?.image == img)
        }
    } else {
        verif("real images not found in \(soft.path)", false)
    }
}

print(echecs == 0 ? "\(total) checks, all passed" : "\(echecs) FAILED out of \(total)")
exit(echecs == 0 ? 0 : 1)

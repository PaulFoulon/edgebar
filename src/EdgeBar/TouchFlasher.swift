// Writes the firmware of the WCH touch panel (27C0:0859) through its IAP bootloader (4348:55E0), in Swift,
// WITHOUT libusb or Homebrew: IOHIDManager for the touch application, IOUSBHost for the bootloader.
// Ported from the earlier C tools (entry, exit, detection, writing, verification).
//
// Protocol of the WCH IAP bootloader and of the panel's vendor interface (as used by the official update tool):
//   touch application, vendor interface 0xFF0A (output report 0x51, response 0x50):
//     51 FB 00 → 50 A1 01     "ready for IAP?"
//     51 FB 01                enter update mode: marker in EEPROM, reboot into the bootloader
//     51 FB 02 → 50 + 20 B    version (text)
//   IAP bootloader, bulk endpoints no. 2 (out 0x02, in 0x82, 64 B):
//     81 00 <32-bit address>               erase from 0x1000                    → 00 00
//     80 <n ≤ 62> <data>                   write sequentially                   → 00 00
//     80 00                                end of write (flush the buffer)      → 00 00
//     82 <n ≤ 56> <address> <data>         compare with the flash               → 00 00 if identical, otherwise
//                                          <(n − 3) − 4 × word> 00: the first differing 4-byte word
//     83 00                                end: clears the marker, starts the application (no response)
//
// Safeguards:
//   1. allow list: only the images in `autorisees`, recognized by their SHA-256; an image outside the list is
//      accepted only if the caller explicitly asks for it (`autoriserInconnue`, file chosen by the user
//      in the Finder, at their own risk): the size is still checked, and all other safeguards apply;
//   2. no retry during the write: stop at the first error; the panel stays on its
//      bootloader (the marker survives power loss) and everything can be started over (`reprendreDepuisChargeur`);
//   3. full verification (all blocks, including the last one), then "inverse check" (deliberately
//      wrong blocks MUST be reported as different: the comparison really reads the flash), then
//      ANOTHER full verification;
//   4. "83 00" is sent only after these three checks have passed.
//
// The whole sequence goes through `TouchFlasherTransport`: real transport (`TouchFlasherUSB`) or simulated bootloader
// (`TouchFlasherSimulateur`, simulated flash memory, injectable faults, silent corruption).
// Call from a dedicated thread: waits are blocking and run the current thread's run loop.
import Foundation
import IOKit
import IOKit.hid
import IOUSBHost
import CryptoKit

// MARK: - Transport

/// What the sequence asks of the hardware. Timeouts are in seconds.
protocol TouchFlasherTransport: AnyObject {
    /// Touch application 27C0:0859 present on the bus.
    var applicationPresente: Bool { get }
    /// IAP bootloader 4348:55E0 present on the bus.
    var chargeurPresent: Bool { get }
    /// Sends 51 FB <sous> on vendor interface 0xFF0A. Returns the 0x50… response, or nil if nothing arrives
    /// within the timeout. Throws if the interface cannot be found or if the send is refused.
    func questionApplication(_ sous: UInt8, delai: TimeInterval) throws -> [UInt8]?
    /// Opens the bootloader (bulk out and in endpoints). Returns a description for the log.
    func ouvrirChargeur() throws -> String
    /// Sends a packet to the bootloader (2 s send timeout) then, if `reponse`, reads the 2-byte response
    /// (timeout `delai`). Any anomaly (refusal, timeout, response of another size) throws.
    func echanger(_ paquet: [UInt8], reponse: Bool, delai: TimeInterval) throws -> [UInt8]
    /// Closes the bootloader (without sending it anything).
    func fermerChargeur()
    /// Wait (real, or virtual for the simulator).
    func pause(_ secondes: TimeInterval)
}

// MARK: - High level

final class TouchFlasher {
    static let vidApplication: UInt16 = 0x27C0, pidApplication: UInt16 = 0x0859
    static let vidChargeur: UInt16 = 0x4348, pidChargeur: UInt16 = 0x55E0
    /// Images start at this flash address (the bootloader occupies 0x0000–0x0FFF).
    static let base: UInt32 = 0x1000
    static let tailleMax = 0x40000 - 0x1000
    /// Version string in the image (offset in the file, 20 bytes), returned by 51 FB 02.
    static let positionVersion = 0x1026C

    /// Allow list. Hashes and names only: the app contains none of these
    /// images, except the open-source firmware (bundled, see FirmwareLibre).
    static let autorisees: [(sha: String, nom: String)] = [
        ("c6ff7656638f28d976afb5e130e93e6de7c5c0f205c8ab76517ee3a9255d4a91", "open-source firmware v0.4 (GPL-3.0, bundled with the app)"),
        ("eca35501e6b0876f4452adeac2099124c28139b9a335cac2ece4088c3130ffb2", "open-source firmware v0.3 (previous version)"),
        ("47edea6353324b5bfc9a7e582e4f555cfb9cc44d62699908e95e8b2dba24ef05", "official V2.0.26_RC19 (Corsair 1.0.0.14)"),
        ("f98e260541b178af00871b65cc61de5b1f40f0dba30eb852ae834c76dc5db876", "V2.0.26_RC19 + multi-touch patch (0x3138: f1 47 → fd 57)"),
        ("6bd9c7c39262425bfd2ec933ff80cb607dfd7331b8891c5cc48227712d9d9d4b", "v2.0.25 factory firmware"),
        ("8e5261d1c6e6a905e3bc630e9e7b09c924ff96afd0db91f3230e78a072298ef4", "v2.0.25-mt: factory + multi-touch patch + tagged version"),
        ("2b4834490f3f1eef4b8714d259275b140516422d637d9be41c6305d35913636d", "v2.0.25-dm: factory + Device Mode (mouse by default, multi-touch on request)"),
    ]

    enum Etape: Equatable {
        case entreeChargeur, preuve(Double), effacement, ecriture(Double), verification(Double), verificationFinale(Double), sortie, retourApplication
    }

    struct Erreur: Error, CustomStringConvertible {
        enum Situation {
            /// Nothing was sent to the bootloader: the panel is in the state it was found in.
            case rienTouche
            /// Stopped with the panel on its bootloader (83 00 NOT sent): harmless, `reprendreDepuisChargeur` starts everything over.
            case surChargeur
            /// 83 00 sent (flash verified), but the application's return was not observed.
            case apresSortie
        }
        let situation: Situation
        let description: String
        init(_ s: Situation, _ d: String) { situation = s; description = d }
    }

    /// Write in progress in this process: the rest of the app must not talk to the panel meanwhile.
    private(set) static var ecritureEnCours = false
    private static let verrou = NSLock()

    var journal: (String) -> Void = { print($0) }
    var etape: (TouchFlasher.Etape) -> Void = { _ in }

    private let transport: TouchFlasherTransport

    init(transport: TouchFlasherTransport = TouchFlasherUSB()) { self.transport = transport }

    // MARK: Presence (IOKit registry, no communication with the device)

    static var chargeurPresent: Bool { TouchFlasherUSB.present(vidChargeur, pidChargeur) }
    static var applicationPresente: Bool { TouchFlasherUSB.present(vidApplication, pidApplication) }

    // MARK: Image (offline)

    static func sha256(_ image: [UInt8]) -> String {
        SHA256.hash(data: Data(image)).map { String(format: "%02x", $0) }.joined()
    }

    /// Name of the image if it is in the allow list (and of plausible size), otherwise nil.
    static func identifier(_ image: [UInt8]) -> String? {
        guard !image.isEmpty, image.count <= tailleMax, image.count % 4 == 0 else { return nil }
        let h = sha256(image)
        return autorisees.first { $0.sha == h }?.nom
    }

    /// Version the panel will report (51 FB 02) with this image.
    static func versionAttendue(_ image: [UInt8]) -> String? {
        guard image.count >= positionVersion + 20 else { return nil }
        return texteVersion(image[positionVersion..<positionVersion + 20])
    }

    static func texteVersion<C: Collection>(_ octets: C) -> String where C.Element == UInt8 {
        String(decoding: octets.filter { $0 >= 32 && $0 < 127 }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    // MARK: Full sequence

    /// Allow list, entry into the bootloader, erase, write, full verification, inverse check,
    /// another full verification, 83 00, return of the application and version read back (returned).
    func installer(_ image: [UInt8], autoriserInconnue: Bool = false) throws -> String {
        let nom = try controlerImage(image, autoriserInconnue: autoriserInconnue)
        return try sansConcurrence {
            if transport.chargeurPresent {
                throw Erreur(.rienTouche, "the panel is already on its bootloader (previous stop?): use “resume”")
            }
            guard transport.applicationPresente else { throw Erreur(.rienTouche, "touch panel 27C0:0859 not found") }
            etape(.entreeChargeur)
            let avant = try verifierApplication(.rienTouche)
            journal("touch panel running, version \(avant); image to install: \(nom)")
            try entrerChargeur()
            return try ecrireEtSortir(image)
        }
    }

    /// The panel is already on its bootloader (previous stop, or power loss): same sequence, without the entry.
    func reprendreDepuisChargeur(_ image: [UInt8], autoriserInconnue: Bool = false) throws -> String {
        let nom = try controlerImage(image, autoriserInconnue: autoriserInconnue)
        return try sansConcurrence {
            guard transport.chargeurPresent else {
                throw Erreur(.rienTouche, transport.applicationPresente ? "the panel is running its application, not its bootloader: use “install”"
                                                                          : "bootloader 4348:55E0 not found")
            }
            if transport.applicationPresente { throw Erreur(.rienTouche, "panel 27C0:0859 is also present: unexpected situation") }
            etape(.entreeChargeur)
            journal("resuming from the bootloader; image to install: \(nom)")
            return try ecrireEtSortir(image)
        }
    }

    // MARK: Steps

    private func controlerImage(_ image: [UInt8], autoriserInconnue: Bool = false) throws -> String {
        guard let erreur = Self.formatAnormal(image) else {
            let nom: String
            if let connu = Self.identifier(image) { nom = connu }
            else if autoriserInconnue { nom = "image outside the allow list, chosen by the user (SHA-256 \(Self.sha256(image)))" }
            else { throw Erreur(.rienTouche, "unknown image (SHA-256 \(Self.sha256(image))): refused") }
            journal(String(format: "image: %@, %d bytes, 0x%X–0x%X", nom, image.count, Self.base, Self.base + UInt32(image.count)))
            return nom
        }
        throw Erreur(.rienTouche, erreur)
    }

    /// FORMAT check, valid for any image (even outside the list, and before any write): nil if it has the shape
    /// of a panel image starting at address 0x1000. All known panel firmwares pass it (factory
    /// v2.0.25, -dm, -mt, Corsair V2.0.26, open-source firmware); the project's other files are refused (display
    /// chip, microcontroller, EDID, ELF, HEX…). Does not prove that a firmware is suitable: only its shape.
    static func formatAnormal(_ image: [UInt8]) -> String? {
        if image.count >= 4, image[0] == 0x7F, image[1] == 0x45, image[2] == 0x4C, image[3] == 0x46 {
            return "this is an ELF file (compiler output): the raw binary image (.bin) is required"
        }
        if image.first == UInt8(ascii: ":") { return "this is an Intel HEX file (text): the raw binary image (.bin) is required" }
        if image.count >= 2, image[0] == 0x50, image[1] == 0x4B { return "this is a ZIP archive: extract the .bin image from it" }
        if image.count < 1024 { return "image too small (\(image.count) bytes): this is not a touch panel firmware" }
        if image.count > tailleMax { return "image too large (\(image.count) bytes, \(tailleMax) at most): this is not a touch panel firmware" }
        if image.count % 4 != 0 { return "abnormal size (\(image.count) bytes, not a multiple of 4)" }
        if Set(image).count <= 1 { return "the file contains only a single repeated byte value: this is not a firmware" }
        // 1st instruction, at address 0x1000 where the bootloader jumps: a RISC-V "jal x0, target" jump into the image
        let mot = UInt32(image[0]) | UInt32(image[1]) << 8 | UInt32(image[2]) << 16 | UInt32(image[3]) << 24
        guard mot & 0x7F == 0x6F, (mot >> 7) & 0x1F == 0 else {
            return String(format: "the first instruction (%08x) is not a jump: this is not a panel image starting at address 0x1000", mot)
        }
        let imm20 = (mot >> 31) & 1, imm10_1 = (mot >> 21) & 0x3FF, imm11 = (mot >> 20) & 1, imm19_12 = (mot >> 12) & 0xFF
        var decalage = Int32(bitPattern: (imm20 << 20) | (imm19_12 << 12) | (imm11 << 11) | (imm10_1 << 1))
        if imm20 == 1 { decalage -= 1 << 21 }
        guard decalage > 0, Int(decalage) < image.count else {
            return "the first jump goes outside the image: this is not a panel image starting at address 0x1000"
        }
        return nil
    }

    private func sansConcurrence<T>(_ corps: () throws -> T) throws -> T {
        Self.verrou.lock()
        if Self.ecritureEnCours { Self.verrou.unlock(); throw Erreur(.rienTouche, "a touch panel write is already in progress") }
        Self.ecritureEnCours = true
        Self.verrou.unlock()
        defer { Self.verrou.lock(); Self.ecritureEnCours = false; Self.verrou.unlock() }
        return try corps()
    }

    /// Waits until `condition` is true, in 0.1 s steps. Returns the elapsed time, or nil.
    private func attendre(_ limite: TimeInterval, _ condition: () -> Bool) -> TimeInterval? {
        var t = 0.0
        while t < limite {
            if condition() { return t }
            transport.pause(0.1); t += 0.1
        }
        return condition() ? t : nil
    }

    /// 51 FB 00 → 50 A1 01, then 51 FB 02 → version.
    private func verifierApplication(_ situation: Erreur.Situation) throws -> String {
        let r: [UInt8]?
        do { r = try transport.questionApplication(0x00, delai: 1.5) }
        catch { throw Erreur(situation, "51 FB 00: \(error)") }
        guard let r else { throw Erreur(situation, "the panel does not respond to 51 FB 00") }
        guard r.count >= 3, r[1] == 0xA1, r[2] == 0x01 else {
            throw Erreur(situation, "unexpected response to 51 FB 00 (50 A1 01 expected): " + Self.hex(r.prefix(8)))
        }
        let v: [UInt8]?
        do { v = try transport.questionApplication(0x02, delai: 1.5) }
        catch { throw Erreur(situation, "51 FB 02: \(error)") }
        guard let v else { throw Erreur(situation, "no response to 51 FB 02 (version)") }
        return Self.texteVersion(v.dropFirst().prefix(20))
    }

    /// 51 FB 01, then wait for the application to leave (10 s) and the bootloader to arrive (15 s).
    private func entrerChargeur() throws {
        journal("sending 51 FB 01 (enter update mode)")
        let r: [UInt8]?
        do { r = try transport.questionApplication(0x01, delai: 1.0) }
        catch { throw Erreur(.rienTouche, "51 FB 01: \(error)") }
        if let r { journal("51 FB 01 → " + Self.hex(r.prefix(8))) }
        else { journal("no response to 51 FB 01 (normal: the panel reboots immediately)") }
        guard let t1 = attendre(10, { !transport.applicationPresente }) else {
            throw Erreur(.rienTouche, "the panel did not reboot (still at 27C0:0859)")
        }
        journal(String(format: "the panel left the bus in %.1f s", t1))
        guard let t2 = attendre(15, { transport.chargeurPresent }) else {
            // Nothing was erased: either the application came back, or nothing is visible anymore.
            throw Erreur(transport.applicationPresente ? .rienTouche : .surChargeur,
                         "bootloader 4348:55E0 does not appear (27C0:0859 \(transport.applicationPresente ? "came back" : "is gone too"))")
        }
        journal(String(format: "bootloader present (%.1f s after the panel left)", t2))
    }

    /// Opening, preliminary comparison, erase, write, checks, 83 00, return. The panel must be on its bootloader.
    private func ecrireEtSortir(_ image: [UInt8]) throws -> String {
        do { journal("bootloader opened: " + (try transport.ouvrirChargeur())) }
        catch { transport.fermerChargeur(); throw Erreur(.surChargeur, "cannot open the bootloader: \(error)") }
        var ouvert = true
        defer { if ouvert { transport.fermerChargeur() } }

        // Preliminary comparison (information only, nothing is written).
        let avant = try verifierTout(image, progression: nil)
        journal(avant == 0 ? "before writing: the flash already contains exactly this image (identical rewrite)"
                           : "before writing: \(avant) block(s) differ from the image")

        try effacerEtEcrire(image)

        journal("full verification")
        etape(.verification(0))
        let mauvais = try verifierTout(image) { self.etape(.verification($0)) }
        guard mauvais == 0 else { throw Erreur(.surChargeur, "the flash does not match the image (\(mauvais) block(s)): 83 00 NOT sent, the panel stays on its bootloader") }

        try controleInverse(image)

        journal("another full verification before restarting the application")
        etape(.verificationFinale(0))
        let mauvais2 = try verifierTout(image) { self.etape(.verificationFinale($0)) }
        guard mauvais2 == 0 else { throw Erreur(.surChargeur, "second verification failed (\(mauvais2) block(s)): 83 00 NOT sent, the panel stays on its bootloader") }

        etape(.sortie)
        journal("sending 83 00 (end)")
        do { _ = try transport.echanger([0x83, 0x00], reponse: false, delai: 0) }
        catch {
            transport.fermerChargeur(); ouvert = false
            transport.pause(0.5)
            if transport.chargeurPresent { throw Erreur(.surChargeur, "83 00 refused (\(error)): the panel stays on its bootloader") }
            throw Erreur(.apresSortie, "83 00: \(error), and the bootloader has disappeared: watch for the panel to come back")
        }
        transport.fermerChargeur(); ouvert = false

        etape(.retourApplication)
        guard let t1 = attendre(10, { !transport.chargeurPresent }) else {
            throw Erreur(.surChargeur, "the bootloader is still there after 83 00")
        }
        journal(String(format: "the bootloader left the bus in %.1f s", t1))
        guard let t2 = attendre(15, { transport.applicationPresente }) else {
            throw Erreur(.apresSortie, "panel 27C0:0859 does not come back (bootloader: \(transport.chargeurPresent ? "back" : "absent"))")
        }
        journal(String(format: "panel is back: 27C0:0859 present (%.1f s)", t2))
        transport.pause(2)   // let macOS enumerate the HID interfaces
        let version = try verifierApplication(.apresSortie)
        if let attendue = Self.versionAttendue(image), attendue != version {
            journal("WARNING: the panel reports “\(version)”, the image contains “\(attendue)”")
        } else {
            journal("touch panel running, version \(version)")
        }
        return version
    }

    private func effacerEtEcrire(_ image: [UInt8]) throws {
        let b = Self.base
        etape(.effacement)
        journal(String(format: "erasing from 0x%X (81 00 00 10 00 00)", b))
        let er: [UInt8] = [0x81, 0x00, UInt8(b & 0xFF), UInt8(b >> 8 & 0xFF), UInt8(b >> 16 & 0xFF), UInt8(b >> 24)]
        let r: [UInt8]
        do { r = try transport.echanger(er, reponse: true, delai: 15) }
        catch { throw Erreur(.surChargeur, "erase: \(error)") }
        guard r == [0, 0] else { throw Erreur(.surChargeur, "erase refused (\(Self.hex(r)))") }

        etape(.ecriture(0))
        var off = 0, blocs = 0, palier = 0
        while off < image.count {
            let n = min(62, image.count - off)
            let pkt = [0x80, UInt8(n)] + image[off..<off + n]
            let a = Int(b) + off
            let rep: [UInt8]
            do { rep = try transport.echanger(pkt, reponse: true, delai: 2) }
            catch { throw Erreur(.surChargeur, String(format: "stopped while writing at 0x%05X: %@", a, "\(error)")) }
            guard rep == [0, 0] else { throw Erreur(.surChargeur, String(format: "write refused at 0x%05X (%@)", a, Self.hex(rep))) }
            off += n; blocs += 1
            let p = off * 100 / image.count
            if p != palier { palier = p; etape(.ecriture(Double(off) / Double(image.count))) }
            if blocs % 200 == 0 { journal("   written: \(off) / \(image.count) bytes") }
        }
        let fin: [UInt8]
        do { fin = try transport.echanger([0x80, 0x00], reponse: true, delai: 2) }
        catch { throw Erreur(.surChargeur, "end of write (80 00): \(error)") }
        guard fin == [0, 0] else { throw Erreur(.surChargeur, "end of write (80 00) refused (\(Self.hex(fin)))") }
        journal("write: \(blocs) blocks, \(image.count) bytes, all accepted")
    }

    private func paquetComparaison(_ adresse: UInt32, _ donnees: ArraySlice<UInt8>) -> [UInt8] {
        [0x82, UInt8(donnees.count), UInt8(adresse & 0xFF), UInt8(adresse >> 8 & 0xFF), UInt8(adresse >> 16 & 0xFF), UInt8(adresse >> 24)] + donnees
    }

    /// Word pointed to by the bootloader's response ("(n − 3) − 4 × word"), if it has that form.
    private static func motDifferent(_ rep: [UInt8], adresse: UInt32, n: Int) -> UInt32? {
        guard rep.count == 2, rep[1] == 0, rep[0] != 0 else { return nil }
        let d = (n - 3) - Int(rep[0])
        guard d >= 0, d % 4 == 0, d < n else { return nil }
        return adresse + UInt32(d)
    }

    /// Compares the whole image (82). Returns the number of differing blocks. Transport error → stop.
    private func verifierTout(_ image: [UInt8], progression: ((Double) -> Void)?) throws -> Int {
        var off = 0, blocs = 0, mauvais = 0, premier: UInt32 = 0, palier = 0
        while off < image.count {
            let n = min(56, image.count - off)
            let a = Self.base + UInt32(off)
            let rep: [UInt8]
            do { rep = try transport.echanger(paquetComparaison(a, image[off..<off + n]), reponse: true, delai: 2) }
            catch { throw Erreur(.surChargeur, String(format: "stopped during the comparison at 0x%05X: %@", a, "\(error)")) }
            blocs += 1
            if rep != [0, 0] {
                if mauvais == 0 { premier = a }
                mauvais += 1
                if mauvais <= 10 {
                    let mot = Self.motDifferent(rep, adresse: a, n: n).map { String(format: ", word 0x%05X", $0) } ?? ""
                    journal(String(format: "   differing block: 0x%05X–0x%05X (response %@%@)", a, a + UInt32(n) - 1, Self.hex(rep), mot))
                }
            }
            off += n
            if let progression { let p = off * 100 / image.count; if p != palier { palier = p; progression(Double(off) / Double(image.count)) } }
        }
        if mauvais > 0 { journal(String(format: "comparison: %d block(s) differ out of %d, first at 0x%05X", mauvais, blocs, premier)) }
        else { journal("comparison: \(blocs) blocks, ALL identical") }
        return mauvais
    }

    /// Inverse check: three blocks (first, middle, last) sent with one wrong byte MUST be reported as
    /// different; otherwise the comparison does not really read the flash and nothing proves the write.
    private func controleInverse(_ image: [UInt8]) throws {
        let nBlocs = (image.count + 55) / 56
        var vus = Set<Int>()
        for k in [0, nBlocs / 2, nBlocs - 1] where vus.insert(k).inserted {
            let off = k * 56, n = min(56, image.count - off)
            var faux = Array(image[off..<off + n])
            let i = n / 2 & ~3                   // a byte at the start of a word, in the middle of the block
            faux[i] ^= 0x5A
            let a = Self.base + UInt32(off)
            let rep: [UInt8]
            do { rep = try transport.echanger(paquetComparaison(a, faux[...]), reponse: true, delai: 2) }
            catch { throw Erreur(.surChargeur, String(format: "stopped during the inverse check at 0x%05X: %@", a, "\(error)")) }
            guard rep.count == 2, rep[0] != 0, rep[1] == 0 else {
                throw Erreur(.surChargeur, String(format: "inverse check: wrong block at 0x%05X NOT reported (response %@): 83 00 NOT sent", a, Self.hex(rep)))
            }
            let attendu = a + UInt32(i)
            let mot = Self.motDifferent(rep, adresse: a, n: n)
            journal(String(format: "inverse check: block 0x%05X altered at 0x%05X → reported (%@)%@", a, attendu, Self.hex(rep),
                           mot == attendu ? ", word located exactly" : ""))
        }
    }

    static func hex<C: Collection>(_ o: C) -> String where C.Element == UInt8 { o.map { String(format: "%02x", $0) }.joined(separator: " ") }
}

// MARK: - Real transport (IOHIDManager + IOUSBHost)

final class TouchFlasherUSB: TouchFlasherTransport {
    struct Erreur: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }

    private var appareil: IOUSBHostDevice?
    private var interface: IOUSBHostInterface?
    private var sortie: IOUSBHostPipe?
    private var entree: IOUSBHostPipe?

    init() {}
    deinit { fermerChargeur() }

    /// Presence of a USB device in the IOKit registry (no communication with it).
    static func present(_ vid: UInt16, _ pid: UInt16) -> Bool {
        let s = service("IOUSBHostDevice", vid, pid, interface: nil)
        if s != 0 { IOObjectRelease(s) }
        return s != 0
    }

    /// First USB interface attached to device `sd` in the registry (IOService plane), traversed depth-first.
    private static func interfaceSous(_ sd: io_service_t) -> io_service_t? {
        var it: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(sd, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        while case let e = IOIteratorNext(it), e != 0 {
            if IOObjectConformsTo(e, "IOUSBHostInterface") != 0 { return e }
            IOObjectRelease(e)
        }
        return nil
    }

    /// Classes of the objects under the device (diagnostics on failure).
    private static func enfants(_ sd: io_service_t) -> String {
        var it: io_iterator_t = 0, noms: [String] = []
        guard IORegistryEntryCreateIterator(sd, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &it) == KERN_SUCCESS else { return "?" }
        defer { IOObjectRelease(it) }
        while case let e = IOIteratorNext(it), e != 0 {
            var nom = [CChar](repeating: 0, count: 128)
            IOObjectGetClass(e, &nom)
            noms.append(String(cString: nom)); IOObjectRelease(e)
        }
        return noms.isEmpty ? "nothing" : noms.joined(separator: ", ")
    }

    private static func service(_ classe: String, _ vid: UInt16, _ pid: UInt16, interface: Int?) -> io_service_t {
        guard let d = IOServiceMatching(classe) as NSMutableDictionary? else { return 0 }
        d["idVendor"] = Int(vid); d["idProduct"] = Int(pid)
        if let interface { d["bInterfaceNumber"] = interface }
        return IOServiceGetMatchingService(kIOMainPortDefault, d as CFDictionary)
    }

    var applicationPresente: Bool { Self.present(TouchFlasher.vidApplication, TouchFlasher.pidApplication) }
    var chargeurPresent: Bool { Self.present(TouchFlasher.vidChargeur, TouchFlasher.pidChargeur) }

    /// REAL wait: on a thread with no event source (the app's dedicated thread), `RunLoop.run(until:)` returns
    /// immediately (observed: "bootloader still there after 83 00" in under a second); so we sleep instead.
    func pause(_ secondes: TimeInterval) {
        let fin = Date().addingTimeInterval(secondes)
        while Date() < fin {
            if !RunLoop.current.run(mode: .default, before: fin) { Thread.sleep(until: min(fin, Date().addingTimeInterval(0.02))) }
        }
    }

    // Application: vendor interface 0xFF0A (same as FirmwareVersions.lireDalle).
    func questionApplication(_ sous: UInt8, delai: TimeInterval) throws -> [UInt8]? {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(m, [kIOHIDVendorIDKey: Int(TouchFlasher.vidApplication), kIOHIDProductIDKey: Int(TouchFlasher.pidApplication),
                                          kIOHIDPrimaryUsagePageKey: 0xFF0A] as CFDictionary)
        final class Boite { var reponse: [UInt8] = [] }
        let boite = Boite()
        let ctx = Unmanaged.passRetained(boite).toOpaque()
        defer {
            IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone))
            Unmanaged<Boite>.fromOpaque(ctx).release()
        }
        IOHIDManagerRegisterInputReportCallback(m, { ctx, _, _, _, _, r, len in
            guard let ctx, len > 0, r[0] == 0x50 else { return }
            Unmanaged<Boite>.fromOpaque(ctx).takeUnretainedValue().reponse = Array(UnsafeBufferPointer(start: r, count: min(len, 64)))
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
        // The interface may take a moment to appear (panel that just came back): up to 2 s.
        let attente = Date().addingTimeInterval(2)
        var dev: IOHIDDevice?
        while dev == nil {
            dev = (IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>)?.first
            if dev == nil { if Date() > attente { break }; RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        }
        guard let dev else { throw Erreur("the panel's vendor interface 0xFF0A cannot be found") }
        var out = [UInt8](repeating: 0, count: 64)
        out[0] = 0x51; out[1] = 0xFB; out[2] = sous
        let r = IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0x51, &out, out.count)
        guard r == kIOReturnSuccess else { throw Erreur(String(format: "sending 51 FB %02X refused: 0x%08x", sous, r)) }
        let fin = Date().addingTimeInterval(delai)
        while boite.reponse.isEmpty && Date() < fin { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        return boite.reponse.isEmpty ? nil : boite.reponse
    }

    // Bootloader: interface 0, bulk endpoints (preferably no. 2, like the Corsair software).
    func ouvrirChargeur() throws -> String {
        fermerChargeur()
        let vid = TouchFlasher.vidChargeur, pid = TouchFlasher.pidChargeur
        var si = Self.service("IOUSBHostInterface", vid, pid, interface: 0)
        if si == 0 {
            // Class 0xFF device: no driver configures it; select configuration 1 (as libusb does).
            let sd = Self.service("IOUSBHostDevice", vid, pid, interface: nil)
            guard sd != 0 else { throw Erreur("bootloader 4348:55E0 not found") }
            defer { IOObjectRelease(sd) }
            let d = try IOUSBHostDevice(__ioService: sd, options: [], queue: nil, interestHandler: nil)
            appareil = d
            // Configuration 1 if the device is not configured yet (in testing, a global search found no interface
            // after 2 s). So we now look for the interface UNDER the device, for 6 s.
            do { try d.__configure(withValue: 1, matchInterfaces: true) } catch { NSLog("touchflash: configure → \(error)") }
            let fin = Date().addingTimeInterval(6)
            while si == 0 && Date() < fin {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                si = Self.interfaceSous(sd) ?? Self.service("IOUSBHostInterface", vid, pid, interface: 0)
            }
            guard si != 0 else { throw Erreur("bootloader interface not found after configuration (under the device: \(Self.enfants(sd)))") }
        }
        defer { IOObjectRelease(si) }
        let i = try IOUSBHostInterface(__ioService: si, options: [], queue: nil, interestHandler: nil)
        interface = i
        let cd = i.configurationDescriptor, id = i.interfaceDescriptor
        var adrSortie: Int?, adrEntree: Int?
        var e = IOUSBGetNextEndpointDescriptor(cd, id, nil)
        while let ep = e {
            let ad = Int(ep.pointee.bEndpointAddress)
            if ep.pointee.bmAttributes & 3 == 2 {
                if ad & 0x80 != 0 { if adrEntree == nil || ad & 0x0F == 2 { adrEntree = ad } }
                else if adrSortie == nil || ad & 0x0F == 2 { adrSortie = ad }
            }
            e = IOUSBGetNextEndpointDescriptor(cd, id, UnsafePointer(OpaquePointer(ep)))
        }
        guard let adrSortie, let adrEntree else { throw Erreur("bulk endpoints not found") }
        sortie = try i.copyPipe(withAddress: adrSortie)
        entree = try i.copyPipe(withAddress: adrEntree)
        return String(format: "out 0x%02x, in 0x%02x", adrSortie, adrEntree)
    }

    func echanger(_ paquet: [UInt8], reponse: Bool, delai: TimeInterval) throws -> [UInt8] {
        guard let sortie, let entree else { throw Erreur("bootloader not open") }
        guard paquet.count <= 64 else { throw Erreur("packet of \(paquet.count) bytes (> 64)") }
        let o = NSMutableData(bytes: paquet, length: paquet.count)
        var n = 0
        do { try sortie.__sendIORequest(with: o, bytesTransferred: &n, completionTimeout: 2.0) }
        catch { throw Erreur("send refused (\(error.localizedDescription), \(n)/\(paquet.count) bytes)") }
        guard n == paquet.count else { throw Erreur("incomplete send (\(n)/\(paquet.count) bytes)") }
        guard reponse else { return [] }
        guard let i = NSMutableData(length: 64) else { throw Erreur("memory") }
        n = 0
        do { try entree.__sendIORequest(with: i, bytesTransferred: &n, completionTimeout: delai) }
        catch { throw Erreur("no response (\(error.localizedDescription))") }
        guard n == 2 else { throw Erreur("abnormal response (\(n) bytes)") }
        let p = i.bytes.assumingMemoryBound(to: UInt8.self)
        return [p[0], p[1]]
    }

    func fermerChargeur() {
        sortie = nil; entree = nil
        interface?.destroy(); interface = nil
        appareil?.destroy(); appareil = nil
    }
}

// MARK: - Simulated bootloader (no USB access)

/// Model of WCH's reference IAP bootloader: simulated flash, write pointer
/// set by the erase, comparison by 4-byte words with the real bootloader's response code.
/// Virtual clock: waits are instant. EEPROM marker: set by 51 FB 01, cleared by 83 00,
/// it decides what the panel boots into (including after `couperAlimentation`).
final class TouchFlasherSimulateur: TouchFlasherTransport {
    enum Panne { case reponse, silence }   // response "01 02", or timeout
    struct Erreur: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }

    private(set) var flash = [UInt8](repeating: 0xFF, count: 0x40000)
    private(set) var paquets = 0
    private(set) var sortieEnvoyee = false
    private(set) var marqueur = false
    /// Fault on the n-th packet counted from the erase (1 = the erase); nil = none.
    var panneAuPaquet: Int?
    var typePanne = Panne.reponse
    /// Silent corruption: bit 4 of byte 0x3138 is flipped when written.
    var corruption = false
    var journal: (String) -> Void = { print("SIMULATION: " + $0) }

    private var horloge = 0.0
    private var app = true, chargeur = false
    private var evenements: [(t: Double, faire: () -> Void)] = []
    private var ouvert = false, efface = false, arme = false, compteArme = 0
    private var pointeur = 0

    /// `ancienne`: image already in place (at 0x1000). Without it, an "old firmware" with an arbitrary pattern.
    init(ancienne: [UInt8]? = nil) {
        for i in 0..<flash.count { flash[i] = UInt8(truncatingIfNeeded: i &* 7 &+ 3) }
        let v = Array("v0.0.0-ancienne".utf8) + [UInt8](repeating: 0, count: 5)
        let p = Int(TouchFlasher.base) + TouchFlasher.positionVersion
        if let ancienne { flash.replaceSubrange(Int(TouchFlasher.base)..<Int(TouchFlasher.base) + ancienne.count, with: ancienne) }
        else { flash.replaceSubrange(p..<p + 20, with: v) }
    }

    func contenu(_ debut: Int, _ n: Int) -> [UInt8] { Array(flash[debut..<debut + n]) }

    private func avancer(_ dt: Double) {
        horloge += dt
        while let k = evenements.indices.min(by: { evenements[$0].t < evenements[$1].t }), evenements[k].t <= horloge {
            evenements.remove(at: k).faire()
        }
    }
    private func plus(_ dt: Double, _ faire: @escaping () -> Void) { evenements.append((horloge + dt, faire)) }

    /// Power cut then power back on: the panel reboots into its bootloader if the marker is set.
    func couperAlimentation() {
        evenements.removeAll(); ouvert = false; app = false; chargeur = false
        let m = marqueur
        plus(1.0) { if m { self.chargeur = true } else { self.app = true } }
        avancer(1.5)
        journal("power cut → panel rebooted into its \(m ? "bootloader" : "application")")
    }

    var applicationPresente: Bool { avancer(0); return app }
    var chargeurPresent: Bool { avancer(0); return chargeur }
    func pause(_ secondes: TimeInterval) { avancer(secondes) }

    func questionApplication(_ sous: UInt8, delai: TimeInterval) throws -> [UInt8]? {
        avancer(0.01)
        guard app else { throw Erreur("the panel's vendor interface 0xFF0A cannot be found") }
        switch sous {
        case 0x00: return [0x50, 0xA1, 0x01] + [UInt8](repeating: 0, count: 61)
        case 0x02:
            let p = Int(TouchFlasher.base) + TouchFlasher.positionVersion
            return [0x50] + flash[p..<p + 20] + [UInt8](repeating: 0, count: 43)
        case 0x01:
            marqueur = true
            plus(0.2) { self.app = false }
            plus(0.7) { self.chargeur = true; self.efface = false; self.sortieEnvoyee = false }
            avancer(delai)   // no response: the panel reboots immediately
            return nil
        default: avancer(delai); return nil
        }
    }

    func ouvrirChargeur() throws -> String {
        avancer(0.01)
        guard chargeur else { throw Erreur("bootloader not found") }
        ouvert = true
        return "out 0x02, in 0x82 (simulated)"
    }

    func fermerChargeur() { ouvert = false }

    func echanger(_ o: [UInt8], reponse: Bool, delai: TimeInterval) throws -> [UInt8] {
        avancer(0.0005)
        guard ouvert, chargeur else { throw Erreur("bootloader not open or not found") }
        paquets += 1
        if sortieEnvoyee { journal("packet received after 83 00!"); throw Erreur("packet after 83 00") }
        guard !o.isEmpty, o.count <= 64 else { throw Erreur("packet of \(o.count) bytes") }
        if o[0] == 0x81 { arme = true }
        if arme { compteArme += 1 }
        if arme, let n = panneAuPaquet, compteArme == n {
            journal(String(format: "fault injected on packet no. %d after the erase (command %02x)", n, o[0]))
            if typePanne == .silence || !reponse { avancer(delai); throw Erreur("timeout (simulated fault)") }
            return [0x01, 0x02]
        }
        func adresse() -> Int { Int(o[2]) | Int(o[3]) << 8 | Int(o[4]) << 16 | Int(o[5]) << 24 }
        var rep: [UInt8] = [0, 0]
        switch o[0] {
        case 0x81:
            if o.count != 6 || adresse() != Int(TouchFlasher.base) { rep = [1, 0]; break }
            for i in Int(TouchFlasher.base)..<flash.count { flash[i] = 0xFF }
            pointeur = Int(TouchFlasher.base); efface = true
        case 0x80:
            let n = Int(o[1])
            if !efface || o.count != n + 2 || n > 62 || pointeur + n > flash.count { rep = [1, 0]; break }
            flash.replaceSubrange(pointeur..<pointeur + n, with: o[2..<2 + n])
            if corruption && pointeur <= 0x3138 && 0x3138 < pointeur + n { flash[0x3138] ^= 0x10 }   // silent error
            pointeur += n
        case 0x82:
            let n = Int(o[1]), a = adresse()
            if o.count != n + 6 || n > 56 || a + n > flash.count { rep = [1, 0]; break }
            // like the real bootloader: first differing 4-byte word → code (n − 3) − 4 × word
            for w in stride(from: 0, to: n, by: 4) where flash[a + w..<min(a + w + 4, a + n)] != o[6 + w..<min(6 + w + 4, 6 + n)] {
                rep = [UInt8(n - 3 - w), 0]; break
            }
        case 0x83:
            if o.count != 2 || reponse { rep = [1, 0]; break }
            sortieEnvoyee = true; marqueur = false
            plus(0.4) { self.chargeur = false; self.ouvert = false }
            plus(0.5) { self.app = true }
        default: rep = [1, 0]
        }
        return reponse ? rep : []
    }
}

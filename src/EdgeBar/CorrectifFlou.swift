// "Sharp picture": fix for the blurry picture of some XENEON EDGE units.
//
// The display chip (Realtek) receives 2560×720 with the timing its EDID asks for (138 MHz, total 2726 × 840) and
// resamples it for the panel: regular blurry columns and a blurry band in the middle (a 1-pixel checkerboard shows
// them). With the timing below, every pixel sent by the Mac lands on one pixel of the panel
// (github.com/Algoinde/xeneon-edge-blur-fix; checked on a 0501V_RC21 unit on 10 Dec 2026):
//   horizontal 2560 active, front porch 220, sync 80, back porch 440, total 3300, sync +
//   vertical    719 active, front porch   5, sync  5, back porch  20, total  749, sync +
//   pixel clock 148.30 MHz → 44.94 kHz, 60.00 Hz
//
// Two ways, both changing ONLY the first descriptor (preferred mode) of the USB-C EDID and its checksum:
//   - preview on this Mac only: virtual EDID (private IOAVServiceSetVirtualEDIDMode), nothing written to the screen;
//     gone when the Mac restarts or the display chip restarts;
//   - written into the screen: the WHOLE image of the display chip is first read from the screen (logo included,
//     every 4 KB slice checked by the chip's CRC), the EDID is patched, then the image is written back by the
//     microcontroller (same path as the boot logo) and checked. Nothing else changes, whatever the chip version,
//     as long as the EDID is found exactly once.
import AppKit
import IOKit
import SwiftUI

enum CorrectifFlou {
    /// First detailed timing descriptor of the fix, bytes 54–65 (the size in mm, bytes 66–68, is kept).
    static let timing719: [UInt8] = [0xEE, 0x39, 0x00, 0xE4, 0xA2, 0xCF, 0x1E, 0x20, 0xDC, 0x50, 0x55, 0x00]
    /// Byte 71: digital separate sync, vertical + and horizontal +.
    static let drapeaux719: UInt8 = 0x1E
    /// Original first descriptor (bytes 54–71) of known display chip versions: removes the fix when no copy was saved.
    static let originaux: [String: [UInt8]] = [
        "0501V_RC21": [0xE8, 0x35, 0x00, 0xA6, 0xA0, 0xD0, 0x78, 0x20, 0x3C, 0x0E, 0x92, 0x00, 0x6D, 0x71, 0x10, 0x00, 0x00, 0x1A],
    ]
    static let entete: [UInt8] = [0, 255, 255, 255, 255, 255, 255, 0]

    struct Erreur: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }

    // MARK: EDID (no device)

    static func somme(_ s: ArraySlice<UInt8>) -> UInt8 { UInt8((256 - s.reduce(0) { ($0 + Int($1)) & 0xFF }) & 0xFF) }
    static func sommeJuste(_ e: [UInt8]) -> Bool { e.count >= 128 && e[0..<128].reduce(0) { ($0 + Int($1)) & 0xFF } == 0 }

    /// The first descriptor of this EDID block is the fix.
    static func estCorrige(_ e: [UInt8]) -> Bool {
        e.count >= 72 && Array(e[54..<66]) == timing719 && Array(e[69..<72]) == [0, 0, drapeaux719]
    }

    /// EDID block 0 (128 bytes or more) with the fix as first descriptor, size in mm kept, checksum recomputed.
    static func avecCorrectif(_ e: [UInt8]) -> [UInt8] {
        var x = e
        x.replaceSubrange(54..<66, with: timing719)
        x[69] = 0; x[70] = 0; x[71] = drapeaux719
        x[127] = somme(x[0..<127])
        return x
    }

    /// EDID block 0 with `d` (18 bytes) as first descriptor, checksum recomputed.
    static func avecDescripteur(_ e: [UInt8], _ d: [UInt8]) -> [UInt8] {
        var x = e
        x.replaceSubrange(54..<72, with: d)
        x[127] = somme(x[0..<127])
        return x
    }

    /// Bytes that the fix may change in an EDID located at `adr`.
    static func zones(_ adr: Int) -> [Range<Int>] { [(adr + 54)..<(adr + 72), (adr + 127)..<(adr + 128)] }

    /// EDID blocks of the XENEON EDGE in a chip image: header, manufacturer/product, digital DisplayPort input
    /// (USB-C; the HDMI EDID is an EDID 1.3 with an undefined interface), valid checksum.
    static func fichesUSBC(_ img: [UInt8]) -> [Int] {
        var r: [Int] = []
        var i = 0
        while i + 256 <= img.count {
            if img[i] == 0, img[i + 1] == 0xFF, Array(img[i..<i + 8]) == entete, Array(img[i + 8..<i + 12]) == EdgeAV.edidID,
               img[i + 20] & 0x8F == 0x85, sommeJuste(Array(img[i..<i + 128])) {
                r.append(i)
            }
            i += 1
        }
        return r
    }

    /// The USB-C EDID of a chip image, with no other source: found exactly once, or nil.
    static func ficheUnique(_ img: [UInt8]) -> Int? {
        let f = fichesUSBC(img)
        return f.count == 1 ? f[0] : nil
    }

    /// The USB-C EDID of a chip image, checked against `recu`, the real EDID the Mac receives from the screen: identical
    /// except the first descriptor (fixed or not), the name and serial number descriptors (bytes 72–107, written
    /// by the screen at start-up) and the checksums. Exactly one block must match.
    static func trouver(_ img: [UInt8], recu: [UInt8]) throws -> Int {
        guard recu.count >= 256 else { throw Erreur("EDID received from the screen unreadable") }
        let ignores = Set(54..<108).union([127, 255])
        let ok = fichesUSBC(img).filter { a in (0..<256).allSatisfy { ignores.contains($0) || img[a + $0] == recu[$0] } }
        guard ok.count == 1 else {
            throw Erreur(ok.isEmpty ? "the EDID the Mac receives was not found in the display chip's image"
                                    : "the EDID appears \(ok.count) times in the display chip's image")
        }
        return ok[0]
    }

    /// `img` with the fix applied to its only USB-C EDID (for a logo write while the screen has the fix).
    static func corrigerImage(_ img: [UInt8]) throws -> [UInt8] {
        guard let a = ficheUnique(img) else { throw Erreur("USB-C EDID not found exactly once in the image") }
        var x = img
        x.replaceSubrange(a..<a + 128, with: avecCorrectif(Array(img[a..<a + 128])))
        return x
    }

    /// `img` holds the fix in an EDID: back to the original descriptor of a known version (base images are kept
    /// without the fix). Unchanged otherwise.
    static func normaliser(_ img: [UInt8], version: String) -> [UInt8] {
        guard let a = ficheUnique(img), estCorrige(Array(img[a..<a + 128])), let d = originaux[version] else { return img }
        var x = img
        x.replaceSubrange(a..<a + 128, with: avecDescripteur(Array(img[a..<a + 128]), d))
        return x
    }

    /// Logo write: bytes of `img` that differ from `base` in the EDID are accepted only if they make exactly the fix,
    /// or, when `base` has the fix, exactly its removal back to a known original descriptor (`originaux` of the
    /// version, or the one saved before the fix was written).
    static func zonesAutorisees(_ img: [UInt8], base: [UInt8], version: String? = nil) -> [Range<Int>] {
        guard let a = ficheUnique(base), img.count == base.count else { return [] }
        let avant = Array(base[a..<a + 128]), apres = Array(img[a..<a + 128])
        if apres == avecCorrectif(avant) { return zones(a) }
        if estCorrige(avant) {
            let connus = [version.flatMap { CorrectifFlouModel.descripteurOrigine(adresse: a, version: $0) }].compactMap { $0 }
                + Array(originaux.values)
            if connus.contains(where: { apres == avecDescripteur(avant, $0) }) { return zones(a) }
        }
        return []
    }

    // MARK: Screen

    /// EDID the Mac receives from the XENEON EDGE (the virtual one while the preview is on).
    static func edidRecu() -> [UInt8]? { EdgeAV.service().flatMap(EdgeAV.edid).map { [UInt8]($0) } }

    private typealias SetVirtual = @convention(c) (CFTypeRef, UInt32, CFData?) -> IOReturn
    private static let setVirtual = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOAVServiceSetVirtualEDIDMode")
        .map { unsafeBitCast($0, to: SetVirtual.self) }
    static var apercuPossible: Bool { setVirtual != nil }

    /// Preview on this Mac only: macOS receives the screen's EDID with the fix (virtual EDID). Nothing is sent to the screen.
    static func apercu(_ actif: Bool) throws {
        guard let setVirtual else { throw Erreur("this macOS has no virtual EDID") }
        guard let av = EdgeAV.service() else { throw Erreur("XENEON EDGE not found as a display") }
        if actif {
            guard let e = edidRecu(), e.count >= 128, sommeJuste(e) else { throw Erreur("EDID received from the screen unreadable") }
            guard !estCorrige(e) else { throw Erreur("the screen already has the fix") }
            var v = e
            v.replaceSubrange(0..<128, with: avecCorrectif(Array(e[0..<128])))
            let r = setVirtual(av, 1, Data(v) as CFData)
            guard r == kIOReturnSuccess else { throw Erreur(String(format: "virtual EDID refused (0x%08x)", r)) }
        } else {
            let r = setVirtual(av, 0, nil)
            guard r == kIOReturnSuccess else { throw Erreur(String(format: "back to the real EDID refused (0x%08x)", r)) }
        }
    }
}

// MARK: - Model

final class CorrectifFlouModel: ObservableObject {
    static let shared = CorrectifFlouModel()

    enum Etat: Equatable { case inconnu, nonCorrige, apercu, corrige }
    /// What the Mac receives: the fix written in the screen, the preview, or neither.
    @Published private(set) var etat: Etat = .inconnu
    /// Steps of a write to the screen, in order (the window lists them).
    enum Etape: Int, CaseIterable, Comparable {
        case lecture, preparation, redemarrage, ecriture, redemarrageFinal, verification
        static func < (a: Etape, b: Etape) -> Bool { a.rawValue < b.rawValue }
        var nom: String {
            switch self {
            case .lecture: return "Read the display chip's whole image (Edge picture off)"
            case .preparation: return "Prepare the change (only the EDID's preferred mode)"
            case .redemarrage: return "Display chip restarting"
            case .ecriture: return "Write (Edge picture off)"
            case .redemarrageFinal: return "Display chip restarting"
            case .verification: return "Check (Edge picture off a few seconds)"
            }
        }
    }
    enum Operation: Equatable { case aucune, enCours(Etape, Double?), fini(String), echec(Etape?, String) }
    @Published private(set) var operation: Operation = .aucune
    /// The current (or last) operation removes the fix.
    @Published private(set) var retrait = false
    /// The current (or last) operation is a repair (image read before a failed write, written back).
    @Published private(set) var reparation = false
    var enCours: Bool { if case .enCours = operation { return true }; return false }
    /// Check of the display chip in progress (queries to the microcontroller): no write may start meanwhile.
    @Published private(set) var verificationPuce = false
    /// An operation or a check talks to the screen: logo writes and base reads wait (decided on the main thread).
    var occupe: Bool { enCours || verificationPuce }
    private var derniereEtape: Etape?
    /// Preview turned on by the app (virtual EDID): the received EDID then says nothing about the screen.
    /// Also remembered on disk: macOS keeps a virtual EDID if the app stops without turning it off (crash, force quit).
    private var apercuActif = false { didSet { UserDefaults.standard.set(apercuActif, forKey: Self.cleApercu) } }
    private static let cleApercu = "apercuNetteteActif"
    /// The display chip answers nothing while its microcontroller does: no valid image in the chip (black Edge after an
    /// interrupted write). Only then is the repair offered.
    @Published private(set) var puceSansImage = false
    private var observateur: NSObjectProtocol?

    init() {
        // preview left on by a previous run that did not end normally: back to the real EDID first, otherwise a logo
        // write would take the virtual EDID for the screen's and write the fix without being asked
        nettoyerApercu()
        observateur = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.actualiser() }
        }
        actualiser()
    }

    /// Preview left on by a run that did not end normally: back to the real EDID. If the Edge is not there yet, the
    /// mark stays (logo writes are refused meanwhile) and this is tried again when the Edge comes back.
    private func nettoyerApercu() {
        guard !apercuActif, UserDefaults.standard.bool(forKey: Self.cleApercu) else { return }
        do {
            try CorrectifFlou.apercu(false)
            UserDefaults.standard.set(false, forKey: Self.cleApercu)
            BootLogoModel.journal()("sharp picture: preview left on by the last run, turned off")
        } catch { BootLogoModel.journal()("sharp picture: preview left on by the last run, not turned off yet: \(error)") }
    }

    /// Reads the EDID the Mac receives. A display chip restart drops the virtual EDID: the preview is then over.
    func actualiser() {
        nettoyerApercu()
        guard !enCours, !EdgeFlasher.ecritureEnCours, !EdgeLogoReader.lectureEnCours else { return }
        DDC.queue.async {
            let e = CorrectifFlou.edidRecu()
            DispatchQueue.main.async {
                guard let e, e.count >= 128 else { self.etat = .inconnu; self.verifierPuce(); return }
                self.puceSansImage = false
                let corrige = CorrectifFlou.estCorrige(e)
                if self.apercuActif && !corrige { self.apercuActif = false }
                self.etat = corrige ? (self.apercuActif ? .apercu : .corrige) : .nonCorrige
            }
        }
    }

    /// The Edge is not seen as a display: is it its display chip that answers nothing (no valid image) while the
    /// microcontroller answers? Side-effect-free queries over the Corsair channel, on a thread of its own.
    private func verifierPuce() {
        let logo = BootLogoModel.shared
        guard !occupe, !EdgeFlasher.ecritureEnCours, !EdgeLogoReader.lectureEnCours, !logo.ecritureActive,
              logo.progressionBase == nil, !DalleModel.ecritureEnCours else { return }
        verificationPuce = true
        Thread {
            let muette = Self.puceMuette()
            DispatchQueue.main.async { self.puceSansImage = muette; self.verificationPuce = false }
        }.start()
    }

    /// True if the microcontroller answers and the display chip's version stays unreadable over 3 reads, 1 s apart.
    /// A chip that is only slow to start answers within that time.
    static func puceMuette() -> Bool {
        guard !EdgeFlasher.ecritureEnCours, !EdgeLogoReader.lectureEnCours else { return false }
        let f = EdgeFlasher()
        let t = Date().addingTimeInterval(3)
        while !f.present && Date() < t { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        guard f.present else { return false }
        for i in 0..<3 {
            let v = f.lireVersions()
            if v.mcu == nil || v.affichage != nil { return false }
            if i < 2 { RunLoop.current.run(until: Date().addingTimeInterval(1)) }
        }
        return true
    }

    /// Is the fix written in the screen? Asked before a logo write, so that the logo write keeps it.
    /// nil: unknown (no EDID, or the preview hides the real one).
    func ecranCorrige() -> Bool? {
        if apercuActif || UserDefaults.standard.bool(forKey: Self.cleApercu) { return nil }
        guard let e = CorrectifFlou.edidRecu(), e.count >= 128 else { return nil }
        return CorrectifFlou.estCorrige(e)
    }

    func basculerApercu() { apercu(!apercuActif) }

    /// Preview (virtual EDID) on or off. Applied at once; the state shown follows at once too.
    func apercu(_ activer: Bool) {
        guard !enCours, activer != apercuActif else { return }
        do {
            try CorrectifFlou.apercu(activer)
            apercuActif = activer
            etat = activer ? .apercu : .nonCorrige
            BootLogoModel.journal()("sharp picture: preview \(activer ? "on" : "off")")
        } catch { BootLogoModel.journal()("sharp picture: preview \(activer ? "on" : "off") FAILED: \(error)") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.actualiser() }
    }

    /// Preview off if it is on: leaving the result page, closing the window, quitting the app.
    func arreterApercu() { if apercuActif { apercu(false) } }

    // MARK: Writing to the screen

    /// Can an operation start now (nothing else talks to the display chip)?
    var peutLancer: Bool {
        let logo = BootLogoModel.shared
        return !occupe && !logo.ecritureActive && logo.progressionBase == nil && logo.lecture != .enCours
            && !DalleModel.ecritureEnCours && !EdgeFlasher.ecritureEnCours
    }

    /// Reads the whole display chip image from the screen, patches the EDID (fix, or back to the original
    /// descriptor), writes the image back, checks it. ≈ 2 min, the Edge's picture goes off and comes back several times.
    /// The confirmation is in the window (NetteteView).
    func lancer(retirer: Bool) {
        guard peutLancer else { return }
        let logo = BootLogoModel.shared
        retrait = retirer
        reparation = false
        derniereEtape = nil
        etape(.lecture, 0)
        logo.debutRedemarrage(duree: 400)
        logo.ignorerBranchement(secondes: 600)
        var assertion: IOPMAssertionID = 0
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                    "Writing the XENEON EDGE EDID" as CFString, &assertion)
        let apercuAvant = apercuActif
        let journal = BootLogoModel.journal()
        let debut = Date()
        Thread {
            var fin: Operation
            do {
                fin = .fini(try self.executer(retirer: retirer, apercuAvant: apercuAvant, journal: journal))
                journal("=== sharp picture: \(retirer ? "fix removed" : "fix written") in \(Int(Date().timeIntervalSince(debut))) s")
            } catch {
                journal("sharp picture: FAILED after \(Int(Date().timeIntervalSince(debut))) s: \(error)")
                fin = .echec(nil, "\(error)")
            }
            DispatchQueue.main.async {
                IOPMAssertionRelease(assertion)
                if case .echec(_, let m) = fin { fin = .echec(self.derniereEtape, m) }
                self.operation = fin
                logo.ignorerBranchement(secondes: 60)
                logo.finRedemarragePossible()
                self.actualiser()
            }
        }.start()
    }

    // MARK: Repair

    /// Image read from the screen before the last write (newest copy in the saved folder), and its chip version.
    static func derniereImageLue() -> (url: URL, version: String, image: [UInt8])? {
        let fm = FileManager.default
        guard let l = try? fm.contentsOfDirectory(at: dossier, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        let bins = l.filter { $0.lastPathComponent.hasPrefix("display-chip_") && $0.pathExtension == "bin" }
            .sorted { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) ?? .distantPast
                    > (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) ?? .distantPast }
        guard let u = bins.first, let d = try? Data(contentsOf: u), d.count == EdgeFlasher.taille else { return nil }
        // display-chip_<version>_<yyyy-MM-dd>_<HH-mm-ss>.bin; the version itself may contain "_" (0501V_RC21)
        let parts = u.deletingPathExtension().lastPathComponent.split(separator: "_")
        let img = [UInt8](d)
        guard parts.count >= 4, CorrectifFlou.ficheUnique(img) != nil else { return nil }
        let version = parts[1..<(parts.count - 2)].joined(separator: "_")
        // Integrity: the hash saved next to the image, or, for a verified version, the official image check
        // (logo areas, EDID fix and the Corsair logo backup copy aside). Otherwise the image is not offered.
        let sha = try? String(contentsOf: u.appendingPathExtension("sha256"), encoding: .utf8)
        let intacte = sha.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) == BaseLocale.sha(img) }
            ?? (BaseLocale.connues[version] != nil && (try? BaseLocale.valider(img, version: version)) != nil)
        guard intacte else { return nil }
        return (u, version, img)
    }

    /// Repair: the Edge shows no picture after an interrupted write (display chip without a valid image). Writes back
    /// the image read before that write, through the microcontroller, without requiring the chip's version.
    /// The user must have unplugged every cable of the Edge first (the microcontroller stays stuck otherwise).
    func reparer() {
        // the display chip is checked again on the write thread: it must answer nothing (no valid image)
        guard peutLancer, let s = Self.derniereImageLue() else { return }
        retrait = false
        reparation = true
        derniereEtape = nil
        etape(.ecriture, 0)
        let logo = BootLogoModel.shared
        logo.ignorerBranchement(secondes: 600)
        var assertion: IOPMAssertionID = 0
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                    "Repairing the XENEON EDGE display chip" as CFString, &assertion)
        let journal = BootLogoModel.journal()
        Thread {
            var fin: Operation
            do {
                journal("=== sharp picture: REPAIR with \(s.url.lastPathComponent)")
                let f = EdgeFlasher()
                f.journal = journal
                f.secours = true
                f.versionAffichage = s.version
                f.progression = { p in self.etape(.ecriture, p) }
                let t = Date().addingTimeInterval(5)
                while !f.present && Date() < t { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
                guard f.present else { throw CorrectifFlou.Erreur("the Edge's microcontroller is not found over USB: check the USB-C cable") }
                // checked again just before: a display chip that answers has a valid image and needs no repair
                guard Self.puceMuette() else { throw CorrectifFlou.Erreur("the display chip answers: it has a valid image, nothing written") }
                do {
                    EdgeFlasher.ecritureEnCours = true
                    defer { EdgeFlasher.ecritureEnCours = false }
                    journal(try f.ecrire(s.image, simulation: false))
                }
                self.etape(.redemarrageFinal)
                let limite = Date().addingTimeInterval(60)
                var revenu = false
                while Date() < limite { Thread.sleep(forTimeInterval: 2); if CorrectifFlou.edidRecu() != nil { revenu = true; break } }
                guard revenu else { throw CorrectifFlou.Erreur("written, but the Edge is not back as a display yet: unplug and replug it") }
                fin = .fini("Repaired: the Edge is back as it was before the write.")
                journal("=== sharp picture: repair done")
            } catch {
                journal("sharp picture: REPAIR FAILED: \(error)")
                fin = .echec(nil, "\(error)")
            }
            DispatchQueue.main.async {
                IOPMAssertionRelease(assertion)
                if case .echec(_, let m) = fin { fin = .echec(self.derniereEtape, m) }
                self.operation = fin
                logo.ignorerBranchement(secondes: 60)
                self.actualiser()
            }
        }.start()
    }

    private func etape(_ e: Etape, _ p: Double? = nil) {
        let f = { self.derniereEtape = e; self.operation = .enCours(e, p) }
        Thread.isMainThread ? f() : DispatchQueue.main.async(execute: f)
    }

    /// Runs on a dedicated thread. Returns the message shown at the end.
    private func executer(retirer: Bool, apercuAvant: Bool, journal: @escaping (String) -> Void) throws -> String {
        journal("=== sharp picture: \(retirer ? "remove" : "write") the fix")
        // 1. the real EDID: preview off first
        if apercuAvant {
            try? CorrectifFlou.apercu(false)
            DispatchQueue.main.sync { self.apercuActif = false }
            Thread.sleep(forTimeInterval: 4)
        }
        guard let recu = CorrectifFlou.edidRecu(), recu.count >= 256 else { throw CorrectifFlou.Erreur("XENEON EDGE not found as a display (video cable)") }
        guard CorrectifFlou.estCorrige(recu) == retirer else {
            throw CorrectifFlou.Erreur(retirer ? "the screen does not have the fix" : "the screen already has the fix")
        }
        // 2. versions, over the Corsair channel
        let f = EdgeFlasher()
        f.journal = journal
        let attente = Date().addingTimeInterval(3)
        while !f.present && Date() < attente { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        let v = f.lireVersions()
        guard let version = v.affichage else { throw CorrectifFlou.Erreur("display chip version unreadable (is the Edge plugged in over USB?)") }
        guard v.mcu?.contains(EdgeFlasher.versionMcu) ?? false else {
            throw CorrectifFlou.Erreur("microcontroller \(v.mcu ?? "unknown"): the app only knows how to write through \(EdgeFlasher.versionMcu)")
        }
        journal("installed: display chip \(version), microcontroller \(v.mcu ?? "?")")
        // 3. the whole image, read from the screen. Leaving the read mode restarts the display chip, and the Edge's USB
        // device then disconnects and comes back (a new device in the I/O registry): note the current one.
        let usbAvant = Self.idUSB()
        let img: [UInt8]
        do {
            EdgeLogoReader.lectureEnCours = true
            defer { EdgeLogoReader.lectureEnCours = false }
            img = try EdgeLogoReader.lireImage(taille: EdgeFlasher.taille) { p in self.etape(.lecture, p) }
        }
        journal("image read: \(img.count) bytes, \(EdgeLogoReader.relectures) slice re-read(s)")
        // 4. patch the EDID only
        etape(.preparation)
        let a = try CorrectifFlou.trouver(img, recu: recu)
        let fiche = Array(img[a..<a + 128])
        guard CorrectifFlou.estCorrige(fiche) == retirer else { throw CorrectifFlou.Erreur("the EDID in the chip does not match what the Mac receives") }
        let nouvelle: [UInt8]
        if retirer {
            guard let d = Self.descripteurSauve(adresse: a, version: version) ?? CorrectifFlou.originaux[version] else {
                throw CorrectifFlou.Erreur("original preferred mode unknown for display chip \(version)")
            }
            nouvelle = CorrectifFlou.avecDescripteur(fiche, d)
        } else {
            nouvelle = CorrectifFlou.avecCorrectif(fiche)
        }
        var image = img
        image.replaceSubrange(a..<a + 128, with: nouvelle)
        let autorises = CorrectifFlou.zones(a)
        let changes = (0..<image.count).filter { image[$0] != img[$0] }
        guard !changes.isEmpty, changes.allSatisfy({ i in autorises.contains { $0.contains(i) } }),
              CorrectifFlou.sommeJuste(Array(image[a..<a + 128])) else { throw CorrectifFlou.Erreur("patch check failed (nothing written)") }
        try Self.sauver(avant: img, adresse: a, descripteur: Array(fiche[54..<72]), version: version, retirer: retirer)
        journal(String(format: "EDID at 0x%X: %d byte(s) changed; image read saved", a, changes.count))
        // 5. write. Leaving the read mode restarted the display chip, and the Edge's USB reconnects (observed on
        // 10 Dec 2026: the channel opened before the read answered nothing): wait for the Corsair channel to come back,
        // with a NEW connection, before writing.
        etape(.redemarrage)
        do {
            EdgeFlasher.ecritureEnCours = true          // from now on: no more frames from the app to the screen
            defer { EdgeFlasher.ecritureEnCours = false }
            let w = try Self.canalPret(version: version, usbAvant: usbAvant, journal: journal)
            etape(.ecriture, 0)
            w.versionAffichage = version
            w.progression = { p in self.etape(.ecriture, p) }
            journal(try w.ecrire(image, simulation: false))
        }
        // 6. check: the EDID the Mac receives once the chip has restarted, then the first 64 KB read back
        etape(.redemarrageFinal)
        var apres: [UInt8]?
        let limite = Date().addingTimeInterval(60)
        while Date() < limite {
            Thread.sleep(forTimeInterval: 2)
            if let e = CorrectifFlou.edidRecu(), e.count >= 128, CorrectifFlou.estCorrige(e) != retirer { apres = e; break }
        }
        guard apres != nil else {
            throw CorrectifFlou.Erreur("written, but the Mac does not receive the expected EDID yet: unplug and replug the Edge, then check")
        }
        Thread.sleep(forTimeInterval: 3)
        etape(.verification)
        let n = min(image.count, max(65_536, (a + 128 + 4095) / 4096 * 4096))   // always covers the EDID
        let relu: [UInt8]
        do {
            EdgeLogoReader.lectureEnCours = true
            defer { EdgeLogoReader.lectureEnCours = false }
            relu = try EdgeLogoReader.lireImage(taille: n) { _ in }
        }
        guard relu == Array(image[0..<n]) else {
            throw CorrectifFlou.Erreur("the first \(n / 1024) KB read back differ from the image written")
        }
        journal("check: EDID received \(retirer ? "without" : "with") the fix, first \(n / 1024) KB read back identical to the image written")
        return retirer ? "Fix removed: the Edge is back to its original EDID." : "Fix written: the Edge now asks for 2560 × 719."
    }

    /// I/O registry ID of the Edge's USB device (Corsair channel, 1B1C:1D0D), or nil if absent. Synchronous, no run loop.
    static func idUSB() -> UInt64? {
        guard let m = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? else { return nil }
        m["idVendor"] = 0x1B1C
        m["idProduct"] = 0x1D0D
        let s = IOServiceGetMatchingService(kIOMainPortDefault, m)
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        var id: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(s, &id) == KERN_SUCCESS ? id : nil
    }

    /// A new connection to the Corsair channel, ONLY once the USB device has reconnected after the read and stayed
    /// put. Nothing is written before.
    /// Incident of 10 Dec 2026 (22:25): the old version accepted the channel 4 s after the read, before the reconnection;
    /// the reconnection came 4 s into the write, the microcontroller stopped at 12 % with the flash erased: black screen,
    /// repaired by writing back the image read before. So: wait for a NEW USB device (up to 30 s), then 5 s without any change,
    /// then the expected versions. Without a reconnection within 30 s, the same device must have stayed put for those 30 s.
    static func canalPret(version: String, usbAvant: UInt64?, journal: @escaping (String) -> Void) throws -> EdgeFlasher {
        let debut = Date()
        var dernier = idUSB(), depuis = Date(), reconnecte = false
        while true {
            Thread.sleep(forTimeInterval: 0.5)
            let id = idUSB()
            if id != dernier { dernier = id; depuis = Date() }
            if let id, let usbAvant, id != usbAvant { reconnecte = true }
            let stable = dernier != nil && Date().timeIntervalSince(depuis) >= 5
            if stable && (reconnecte || Date().timeIntervalSince(debut) >= 30) { break }
            if Date().timeIntervalSince(debut) > 90 {
                throw CorrectifFlou.Erreur("the Edge's USB connection did not settle after the read (nothing written): unplug and replug the Edge, then try again")
            }
        }
        journal(String(format: "Edge USB %@ after the read (%.0f s), stable for 5 s", reconnecte ? "reconnected" : "unchanged", Date().timeIntervalSince(debut)))
        // The display chip must have finished starting: the Edge back as a display (incident of 22:52: the chip's
        // version answered once, then not the next second, and the write was refused).
        let ecran = Date().addingTimeInterval(45)
        while CorrectifFlou.edidRecu() == nil {
            guard Date() < ecran else { throw CorrectifFlou.Erreur("the Edge did not come back as a display after the read (nothing written): unplug and replug it, then try again") }
            Thread.sleep(forTimeInterval: 1)
        }
        Thread.sleep(forTimeInterval: 2)
        // Then the versions, right THREE times in a row on the same connection.
        let limite = Date().addingTimeInterval(40)
        while Date() < limite {
            let f = EdgeFlasher()
            f.journal = journal
            let t = Date().addingTimeInterval(3)
            while !f.present && Date() < t { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
            var bonnes = 0
            while f.present, idUSB() == dernier, bonnes < 3 {
                let v = f.lireVersions()
                guard v.affichage == version, v.mcu?.contains(EdgeFlasher.versionMcu) ?? false else { break }
                bonnes += 1
                if bonnes < 3 { Thread.sleep(forTimeInterval: 1) }
            }
            if bonnes == 3, idUSB() == dernier {
                journal("Edge back as a display, versions read 3 times in a row")
                return f
            }
            Thread.sleep(forTimeInterval: 2)
        }
        throw CorrectifFlou.Erreur("the Edge's Corsair channel does not answer after the read (nothing written): unplug and replug the Edge, then try again")
    }

    // MARK: Saved copies (~/Library/Application Support/EdgeBar/sharp-picture)

    private struct Sauvegarde: Codable { let version: String; let adresse: Int; let descripteur: [UInt8] }
    static var dossier: URL {
        let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/EdgeBar/sharp-picture")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// The image read from the screen just before a write (fix or logo), with its hash: what the repair writes back if
    /// the write is interrupted.
    static func sauverImageLue(_ img: [UInt8], version: String) throws {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let u = dossier.appendingPathComponent("display-chip_\(version)_\(f.string(from: Date())).bin")
        try Data(img).write(to: u)
        try BaseLocale.sha(img).write(to: u.appendingPathExtension("sha256"), atomically: true, encoding: .utf8)
    }

    /// Original first descriptor of the EDID at `adresse`: the one saved before the fix was written, otherwise the
    /// known one of the chip version. nil: unknown (the fix cannot be removed).
    static func descripteurOrigine(adresse: Int, version: String) -> [UInt8]? {
        descripteurSauve(adresse: adresse, version: version) ?? CorrectifFlou.originaux[version]
    }

    /// Before writing: the image read (to put it back by hand if needed) and, when fixing, the original descriptor.
    private static func sauver(avant img: [UInt8], adresse: Int, descripteur: [UInt8], version: String, retirer: Bool) throws {
        try sauverImageLue(img, version: version)
        if !retirer {
            try JSONEncoder().encode(Sauvegarde(version: version, adresse: adresse, descripteur: descripteur))
                .write(to: dossier.appendingPathComponent("original-preferred-mode.json"))
        }
    }

    private static func descripteurSauve(adresse: Int, version: String) -> [UInt8]? {
        guard let d = try? Data(contentsOf: dossier.appendingPathComponent("original-preferred-mode.json")),
              let s = try? JSONDecoder().decode(Sauvegarde.self, from: d),
              s.version == version, s.adresse == adresse, s.descripteur.count == 18,
              Array(s.descripteur[0..<12]) != CorrectifFlou.timing719
        else { return nil }
        return s.descripteur
    }
}

// MARK: - 1-pixel checkerboard on the Edge

/// Full-screen 1-pixel checkerboard drawn BY THE MAC on the Edge (not by the display chip): it must look like an even
/// gray. Blurry columns or a band = the picture is resampled by the screen. Click or Esc: close. P: preview on/off.
final class MotifDamier: ObservableObject {
    static let shared = MotifDamier()
    private var fenetre: NSWindow?
    private var observateur: NSObjectProtocol?
    @Published private(set) var visible = false

    private final class Fenetre: NSWindow {
        var touche: (NSEvent) -> Void = { _ in }
        override var canBecomeKey: Bool { true }
        override func keyDown(with e: NSEvent) { touche(e) }
        var fermableAuClic = true
        override func mouseDown(with e: NSEvent) { if fermableAuClic { MotifDamier.shared.fermer() } }
    }

    private final class Vue: NSView {
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.magnificationFilter = .nearest
            layer?.minificationFilter = .nearest
            layer?.contentsGravity = .resize
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidChangeBackingProperties() { dessiner() }
        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); dessiner() }
        func dessiner() {
            let echelle = window?.backingScaleFactor ?? 1
            let w = max(1, Int((bounds.width * echelle).rounded())), h = max(1, Int((bounds.height * echelle).rounded()))
            var px = [UInt8](repeating: 0, count: w * h)
            for y in 0..<h { for x in 0..<w where (x + y) & 1 == 0 { px[y * w + x] = 255 } }
            let im = px.withUnsafeMutableBytes { b in
                CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage()
            }
            layer?.contentsScale = echelle
            layer?.contents = im
        }
    }

    private func ecranEdge() -> NSScreen? { NSScreen.screens.first { $0.localizedName.contains("XENEON EDGE") } }

    func basculer() { visible ? fermer() : ouvrir() }

    /// `cle`: the pattern takes the keyboard (Esc closes it). From the Sharp picture page: false, the EdgeBar window keeps it.
    func ouvrir(cle: Bool = true) {
        guard fenetre == nil, let s = ecranEdge() else { return }
        let w = Fenetre(contentRect: s.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = .screenSaver
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.contentView = Vue(frame: NSRect(origin: .zero, size: s.frame.size))
        w.fermableAuClic = cle
        let aide = NSTextField(labelWithString: cle ? "  1-pixel test pattern: even gray = sharp, columns or a band = blurry · click or Esc: close  "
                                                    : "  1-pixel test pattern: even gray = sharp, columns or a band = blurry · answer in the EdgeBar window  ")
        aide.font = .systemFont(ofSize: 12, weight: .medium)
        aide.textColor = .white
        aide.drawsBackground = true
        aide.backgroundColor = NSColor.black.withAlphaComponent(0.8)
        aide.sizeToFit()
        aide.frame.origin = NSPoint(x: 12, y: 12)
        w.contentView?.addSubview(aide)
        w.touche = { [weak self] e in
            if e.keyCode == 53 { self?.fermer() }                                   // Esc
        }
        w.setFrame(s.frame, display: true)
        if cle { NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil) } else { w.orderFrontRegardless() }
        fenetre = w
        visible = true
        // the preview changes the Edge's mode (719 lines): follow its new frame
        observateur = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            // The preview switches the Edge to 719 lines: macOS may drop the display for a moment. Hide the pattern
            // meanwhile and bring it back on the new frame (only closing the window or the app removes it).
            guard let self, let w = self.fenetre else { return }
            if let s = self.ecranEdge() { w.setFrame(s.frame, display: true); w.orderFrontRegardless() } else { w.orderOut(nil) }
        }
    }

    func fermer() {
        if let o = observateur { NotificationCenter.default.removeObserver(o) }
        observateur = nil
        fenetre?.orderOut(nil)
        fenetre = nil
        visible = false
    }
}


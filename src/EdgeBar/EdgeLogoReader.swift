// Reads the boot logo INSIDE the screen (Realtek display chip), through ISP over the video cable (I²C over DP AUX,
// address 0x4A). READ-ONLY: every register write goes through a filter that only
// allows entering/leaving ISP mode, the read command (opcode 03h) and the addresses.
// The Edge display turns off during the read (≈ 1 s), then the chip restarts (≈ 3 s): it then shows its logo.
import AppKit
import IOKit
import IOKit.hid

enum EdgeLogoReader {
    /// Read in progress: the app suspends all other communication with the screen (DDC and Corsair channel).
    static var lectureEnCours = false
    /// Last time the app made the display chip restart (end of a read, ISP exit). The Edge's USB re-enumerates 6–9 s
    /// later: nothing must be written to the chip before it has settled (EdgeLogoReader.attendreEdgeStable).
    static var dernierRedemarrage = Date.distantPast
    /// 4 KB slices read again (chip CRC mismatch) during the last full read.
    static var relectures = 0
    private static let ISP: UInt32 = 0x4A

    struct Erreur: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }

    /// Reads `n` bytes of flash starting at `adresse`. Blocking (a few seconds): call off the main thread.
    static func lireFlash(adresse: Int, n: Int) throws -> [UInt8] {
        guard n > 0, n <= 0x4000, adresse >= 0, adresse + n <= 0x100000 else { throw Erreur("read area refused") }
        guard let av = EdgeAV.service() else { throw Erreur("the XENEON EDGE must be connected as a display (video cable)") }

        func lireReg(_ r: UInt8) -> UInt8? {
            var b: UInt8 = 0
            return IOAVServiceReadI2C(av, ISP, UInt32(r), &b, 1) == kIOReturnSuccess ? b : nil
        }
        func lireBloc(_ r: UInt8, _ k: Int) -> [UInt8]? {
            var b = [UInt8](repeating: 0, count: k)
            return IOAVServiceReadI2C(av, ISP, UInt32(r), &b, UInt32(k)) == kIOReturnSuccess ? b : nil
        }
        /// Only allowed writes (flash is read-only); everything else is refused.
        func ecrire(_ r: UInt8, _ v: UInt8) -> Bool {
            let ok: Bool
            switch r {
            case 0x6F: ok = [0x80, 0x01, 0x00].contains(v)       // enter / leave ISP mode (never programming)
            case 0x60: ok = v == 0x46 || v == 0x47                // read command
            case 0x61: ok = v == 0x03                             // flash "read" opcode
            case 0x64, 0x65, 0x66: ok = true                      // address
            default: ok = false
            }
            guard ok else { return false }
            var b = v
            return IOAVServiceWriteI2C(av, ISP, UInt32(r), &b, 1) == kIOReturnSuccess
        }
        func attendre(_ r: UInt8, masque: UInt8, actif: Bool) -> Bool {
            for _ in 0..<50 {
                if let v = lireReg(r), (v & masque != 0) == actif { return true }
                usleep(2_000)
            }
            return false
        }
        func sortir() { _ = ecrire(0x6F, 0x01); sleep(2); _ = ecrire(0x6F, 0x00); dernierRedemarrage = Date() }   // the screen restarts

        guard ecrire(0x6F, 0x80), attendre(0x6F, masque: 0x80, actif: true) else {
            sortir(); throw Erreur("chip read mode not confirmed (if the picture does not come back: unplug/replug the Edge)")
        }
        defer { sortir() }
        var buf: [UInt8] = [], a = adresse
        while buf.count < n {
            guard ecrire(0x60, 0x46), ecrire(0x61, 0x03),
                  ecrire(0x64, UInt8(a >> 16 & 0xFF)), ecrire(0x65, UInt8(a >> 8 & 0xFF)), ecrire(0x66, UInt8(a & 0xFF)),
                  ecrire(0x60, 0x47), attendre(0x60, masque: 0x01, actif: false) else { throw Erreur(String(format: "read interrupted at 0x%X", a)) }
            var recu = 0
            while recu < 1024 && buf.count < n {
                guard let b = lireBloc(0x70, 32) else { throw Erreur(String(format: "read interrupted at 0x%X", a + recu)) }
                buf += b; recu += 32
            }
            a += 1024
        }
        return Array(buf.prefix(n))
    }

    /// Last full image (512 KB) read from the screen, kept IN MEMORY only, never saved: the sector write that follows it
    /// compares the whole chip with it first (EdgeFlasher.ecrireParSecteurs). Forgotten by any write.
    static var derniereImage: (image: [UInt8], date: Date)?

    /// Reads `taille` bytes from address 0 (full chip image), in a single ISP session, always in full (any chip version,
    /// any change made elsewhere): RTDSecteurs.lireTout, 1 KB reads, each 4 KB slice checked with the CRC-8 the chip
    /// itself computes over its flash and read again if needed. Blocking (≈ 45 s for 512 KB): off the main thread.
    /// The Edge display stays off meanwhile.
    static func lireImage(taille: Int, progression: @escaping (Double) -> Void) throws -> [UInt8] {
        guard taille > 0, taille <= 0x100000, taille % 4096 == 0 else { throw Erreur("read size refused") }
        guard let liaison = LiaisonAV() else { throw Erreur("the XENEON EDGE must be connected as a display (video cable)") }
        let journal = BootLogoModel.journal()
        let t0 = Date()
        relectures = 0
        defer { dernierRedemarrage = max(dernierRedemarrage, SessionISP.derniereSortie) }   // the chip restarts at the end
        do {
            let r = try RTDSecteurs.lireTout(taille: taille, liaison: liaison, reconnecter: { LiaisonAV() },
                                             journal: journal, progression: progression)
            relectures = r.relectures
            journal(String(format: "full read: %ld KB in %.0f s (%ld-byte reads, %ld slice(s) read again)",
                           taille / 1024, Date().timeIntervalSince(t0), r.paquet, r.relectures))
            if taille == RTDSecteurs.taille { derniereImage = (r.image, Date()) }
            return r.image
        } catch let e as RTDSecteurs.ErreurLecture {
            throw Erreur(e.description)
        }
    }

    /// Removes the copy of the screen that the first sector-write version (EdgeBar fd56d9e) kept on the Mac: every write
    /// now starts from a full read made just before.
    static func supprimerAncienneCopie() {
        let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/EdgeBar")
        for f in ["image_puce_connue.bin", "image_puce_connue.json"] { try? FileManager.default.removeItem(at: d.appendingPathComponent(f)) }
    }

    /// Reads the landscape logo block and decodes it (≈ 1 s, then the chip restarts). Returns the drawing and the bytes
    /// of the block + its line table. Only on the user's request: the Edge restarts to be read.
    static func lireLogo(_ b: BootLogo.Bloc) throws -> (pixels: BootLogo.Pixels, octets: [UInt8]) {
        let n = b.finZone - b.adr
        lectureEnCours = true
        defer { lectureEnCours = false }
        let octets = try lireFlash(adresse: b.adr, n: n)
        var img = [UInt8](repeating: 0xFF, count: b.adr + n)      // partial image: only the block matters
        img.replaceSubrange(b.adr..<b.adr + n, with: octets)
        do { return (try BootLogo.rendu(img, b).0, octets) }
        catch { throw Erreur("logo unreadable in the screen (different chip version?)") }
    }

    /// Chip stuck in ISP mode (app quit during a read, for example): bit 7 of register 0x6F set, black screen.
    /// Takes it out (0x6F = 0x01, 2 s, 0x00; the screen restarts). Returns true if it had to be taken out.
    static func sortirSiBloquee() -> Bool {
        guard let av = EdgeAV.service() else { return false }
        var v: UInt8 = 0
        guard IOAVServiceReadI2C(av, ISP, 0x6F, &v, 1) == kIOReturnSuccess, v & 0x80 != 0 else { return false }
        var b: UInt8 = 0x01
        _ = IOAVServiceWriteI2C(av, ISP, 0x6F, &b, 1); sleep(2)
        b = 0x00
        _ = IOAVServiceWriteI2C(av, ISP, 0x6F, &b, 1)
        dernierRedemarrage = Date()
        return true
    }

    /// Before a write of the display chip: waits until the Edge has settled after the last restart caused by the app
    /// (20 s at least), then until its USB device has stayed the same for 5 s and the Edge is seen as a display again.
    /// Incident of 10 Dec 2026: a write started before the USB re-enumeration was cut at 12 % (black screen).
    /// Blocking: off the main thread. Throws if the Edge does not settle within 90 s (nothing is written then).
    static func attendreEdgeStable(journal: (String) -> Void) throws {
        let debut = Date()
        let apres = dernierRedemarrage.addingTimeInterval(20)
        if apres > Date() { journal(String(format: "waiting %.0f s: the display chip restarted recently", apres.timeIntervalSinceNow)) }
        while Date() < apres { Thread.sleep(forTimeInterval: 0.5) }
        var dernier = CorrectifFlouModel.idUSB(), depuis = Date()
        while true {
            if dernier != nil, Date().timeIntervalSince(depuis) >= 5, CorrectifFlou.edidRecu() != nil { return }
            guard Date().timeIntervalSince(debut) < 90 else {
                throw Erreur("the Edge did not settle (USB connection or display): nothing written. Unplug and replug the Edge, then try again")
            }
            Thread.sleep(forTimeInterval: 0.5)
            let id = CorrectifFlouModel.idUSB()
            if id != dernier { dernier = id; depuis = Date() }
        }
    }
}

// MARK: - Edge USB connection

/// Reports the USB REMOVAL of the Edge's Corsair channel (1B1C:1D0D): the logo in the screen is then no longer
/// known. Ignored: the 60 s following a Mac wake-up (macOS may re-enumerate USB), and the `ignorerJusqua` window
/// (after a read or a write of the display chip, the chip restarts and the Edge's USB reconnects).
final class EdgeBranchement {
    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private let depart: () -> Void
    var ignorerJusqua = Date.distantPast
    private var observateurReveil: NSObjectProtocol?

    init(depart: @escaping () -> Void) {
        self.depart = depart
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: 0x1B1C, kIOHIDProductIDKey: 0x1D0D,
                                                kIOHIDPrimaryUsagePageKey: 0xFF1B] as CFDictionary)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, _ in
            guard let ctx else { return }
            Unmanaged<EdgeBranchement>.fromOpaque(ctx).takeUnretainedValue().retrait()
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        observateurReveil = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.ignorerJusqua = max(self.ignorerJusqua, Date().addingTimeInterval(60))
        }
    }

    private func retrait() {
        guard Date() > ignorerJusqua else { return }
        DispatchQueue.main.async { self.depart() }
    }
}

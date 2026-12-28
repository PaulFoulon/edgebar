// Writes the XENEON EDGE display chip (Realtek) through its microcontroller, in Swift, without any Corsair library.
// Protocol read from the microcontroller firmware V1.00.23_RC19:
//   PC → MCU  start    : 01 20 44 33 22 11 + size (4 bytes, little-endian, bytes 6–9)
//   MCU → PC  request  : 01 21 + requested length (2 B, ≤ 60) + position (4 B), resent every 50 ms without a response
//   PC → MCU  response : 01 21 + length (2 B) + data from byte 4
// The MCU first erases the flash, does NOT check the position of the response and ignores any other command during
// the write (no timeout: only unplugging unblocks it). Hence the rules below:
//   - a single response per request; a repeated request only gets a new response after 250 ms of silence
//     (otherwise a late response would be taken for the next chunk and would shift the whole image);
//   - no other frame is sent during the write;
//   - stop waiting if the MCU requests nothing for 20 s (what to do: unplug, plug back in, start over).
import Foundation
import IOKit.hid
import CryptoKit

final class EdgeFlasher {
    /// Write in progress in this process: the app then suspends all other communication with the screen
    /// (Corsair channel and DDC), because the microcontroller would take any report for an image chunk.
    static var ecritureEnCours = false
    static let taille = 524_288
    /// Areas the app may change (logo blocks + line tables), image 0501V_RC21.
    /// Display chip version expected for the write: that of the base (profile).
    var versionAffichage = BootLogo.profil0501.version
    /// Version the chip has after the write, when it is not the same (saved firmware put back, SauvegardeFirmware): the
    /// whole image then goes through the microcontroller. nil: the version does not change.
    var versionApres: String?
    /// Repair after an interrupted write: the display chip has no valid image, does not start and no longer gives its
    /// version. Only that check is skipped (and only if the version is unreadable); the microcontroller, which writes
    /// through the chip's hardware ISP without needing its firmware, must still be on versionMcu.
    var secours = false
    static let versionMcu = VoieEcriture.mcuComplet
    /// Last microcontroller version read by the app (main thread): tells which warning to show before a write.
    static var mcuLu: String?
    /// Write over the video cable: sectors it may change, and whether it changed something before failing.
    private var secteursCable: Set<Int> = [], cableCommence = false, raisonCable = ""

    enum Etat: Equatable { case attente, ecriture(Double), redemarrage, fini(String), echec(String) }

    struct Erreur: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }

    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private var dev: IOHIDDevice?
    private var recu: [UInt8] = []
    private var reponses: [UInt8: [UInt8]] = [:]
    private var image: [UInt8] = []
    private var enCours = false
    private var derniereDemande = Date()
    private var derniereReponse: (pos: Int, quand: Date)?
    private(set) var octetsEnvoyes = 0
    private(set) var reponsesEnvoyees = 0
    private(set) var repetitionsIgnorees = 0
    private(set) var finAtteinte = false
    // Measurements (duration diagnostics): interval between two MCU requests, within a 256 B page and
    // between two pages (the MCU then programs the page into the chip over I2C), and the Mac's response time.
    private var derniereDemandeT: CFAbsoluteTime = 0
    private var dansPage: [Double] = [], entrePages: [Double] = [], tempsReponse: [Double] = []
    var journal: (String) -> Void = { print($0) }
    var progression: (Double) -> Void = { _ in }

    init() {
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: 0x1B1C, kIOHIDProductIDKey: 0x1D0D,
                                                kIOHIDPrimaryUsagePageKey: 0xFF1B] as CFDictionary)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputReportCallback(manager, { ctx, _, _, _, _, r, len in
            guard let ctx else { return }
            Unmanaged<EdgeFlasher>.fromOpaque(ctx).takeUnretainedValue().recevoir(Array(UnsafeBufferPointer(start: r, count: len)))
        }, ctx)
        // Run loop of the thread that creates the object: the app uses it on a dedicated thread, a command-line tool on the main thread.
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    deinit { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }

    // MARK: Image verification (no device)

    /// Accepted image: the verified base (read from the screen, or the official image for a command-line tool),
    /// modified ONLY in the profile's logo areas, with blocks of unchanged length that can be decoded.
    static func verifier(image img: [UInt8], base: [UInt8], profil: BootLogo.Profil) throws -> String {
        guard img.count == taille, base.count == taille else { throw Erreur("size \(img.count) instead of \(taille)") }
        let zones = profil.zones
        // the sharp picture fix, kept by a logo write when the screen has it: exactly the fix, nothing else in the EDID
        let zonesEDID = CorrectifFlou.zonesAutorisees(img, base: base, version: profil.version)
        // the backup copy of the original Corsair logo (SecoursLogo): only a complete, valid copy, in its own zone
        let zoneSecours = SecoursLogo.lire(img, profil: profil) != nil ? SecoursLogo.zone(profil) : nil
        var n = 0, nEDID = 0, nSecours = 0
        for i in 0..<img.count where img[i] != base[i] {
            if zonesEDID.contains(where: { $0.contains(i) }) { nEDID += 1; continue }
            if let z = zoneSecours, z.contains(i) { nSecours += 1; continue }
            guard zones.contains(where: { $0.contains(i) }) else { throw Erreur(String(format: "byte modified outside the logo at 0x%X", i)) }
            n += 1
        }
        let fix = (nEDID > 0 ? " + sharp picture fix added or removed" : "") + (nSecours > 0 ? " + backup copy of the Corsair logo" : "")
        if n == 0 { return "base image \(profil.version)" + (fix.isEmpty ? ", unchanged" : fix) }
        for b in profil.blocs {
            guard (Int(img[b.adr + 8]) << 8 | Int(img[b.adr + 9])) == b.L else { throw Erreur("length of block \(b.libelle) changed") }
            _ = try BootLogo.rendu(img, b)   // decodable, map before the fixed position of the tiles
        }
        return "custom logo: \(n) bytes changed, all within the logo" + fix
    }

    // MARK: Device

    var present: Bool { premierAppareil() != nil }

    private func premierAppareil() -> IOHIDDevice? { (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>)?.first }

    private func envoyer(_ cmd: UInt8, _ charge: [UInt8] = [], decalage: Int = 6) -> Bool {
        guard let d = dev ?? premierAppareil() else { return false }
        var out = [UInt8](repeating: 0, count: 64)
        out[0] = 0x01; out[1] = cmd
        for (i, b) in charge.enumerated() where decalage + i < 64 { out[decalage + i] = b }
        return IOHIDDeviceSetReport(d, kIOHIDReportTypeOutput, 1, &out, out.count) == kIOReturnSuccess
    }

    /// Simple read (0x09 version, 0x0D identity): waits at most `delai` seconds for the response.
    private func lire(_ cmd: UInt8, delai: TimeInterval = 1) -> [UInt8]? {
        reponses[cmd] = nil
        guard envoyer(cmd) else { return nil }
        let fin = Date().addingTimeInterval(delai)
        while Date() < fin {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            if let r = reponses[cmd] { return r }
        }
        return nil
    }

    private static func texte(_ r: [UInt8]) -> String {
        let n = min(r.count, 6 + Int(r[5]))
        return String(decoding: r[6..<max(6, n)].filter { (32...126).contains($0) }, as: UTF8.self)
    }

    /// Installed versions (display chip, microcontroller), read-only.
    func lireVersions() -> (affichage: String?, mcu: String?) {
        dev = premierAppareil()
        let a = lire(0x09).map(Self.texte)
        var m: String?
        if let r = lire(0x0D) {
            m = Self.texte(r)
            // let the following parts of the identity go by before any other frame
            let fin = Date().addingTimeInterval(0.3)
            while Date() < fin { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        }
        if let m { DispatchQueue.main.async { Self.mcuLu = m } }
        return (a, m)
    }

    private func recevoir(_ r: [UInt8]) {
        guard r.count >= 8, r[0] == 0x01 else { return }
        if r[1] == 0x21, enCours { demande(r); return }
        // the identity (0x0D) arrives in several parts, numbered by byte 4: the version is in part 0
        if r[1] == 0x0D, r[4] != 0 { return }
        reponses[r[1]] = r
    }

    // MARK: Writing

    private func demande(_ r: [UInt8]) {
        let t = CFAbsoluteTimeGetCurrent()
        let voulu = Int(r[2]) | Int(r[3]) << 8
        let pos = Int(r[4]) | Int(r[5]) << 8 | Int(r[6]) << 16 | Int(r[7]) << 24
        derniereDemande = Date()
        if derniereDemandeT > 0 {
            let dt = (t - derniereDemandeT) * 1000
            if pos % 256 == 0 { entrePages.append(dt) } else { dansPage.append(dt) }
        }
        derniereDemandeT = t
        guard voulu > 0, voulu <= 60, pos >= 0, pos < image.count else {
            journal(String(format: "unexpected request (length %d, position 0x%X): ignored", voulu, pos)); return
        }
        // Repeated request (the MCU retries every 50 ms): only respond again after a real silence.
        if let d = derniereReponse, d.pos == pos, Date().timeIntervalSince(d.quand) < 0.25 { repetitionsIgnorees += 1; return }
        let n = min(voulu, image.count - pos)
        var out = [UInt8](repeating: 0, count: 64)
        out[0] = 0x01; out[1] = 0x21; out[2] = UInt8(n & 0xFF); out[3] = UInt8(n >> 8)
        for i in 0..<n { out[4 + i] = image[pos + i] }
        guard let d = dev, IOHIDDeviceSetReport(d, kIOHIDReportTypeOutput, 1, &out, out.count) == kIOReturnSuccess else {
            journal(String(format: "response at 0x%X not sent (the MCU will ask again)", pos)); return
        }
        derniereReponse = (pos, Date())
        tempsReponse.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
        reponsesEnvoyees += 1
        octetsEnvoyes = max(octetsEnvoyes, pos + n)
        if pos + n >= image.count { finAtteinte = true }
        progression(Double(octetsEnvoyes) / Double(image.count))
    }

    /// Writes `img` (already checked by `verifier`) to the display chip. Blocking (runs the main run loop).
    /// `simulation`: all checks and reads, but no write frame.
    func ecrire(_ img: [UInt8], simulation: Bool) throws -> String {
        guard img.count == Self.taille else { throw Erreur("incorrect image size") }
        // One write per full read: whatever happens, the next write reads the screen again in full.
        defer { if !simulation { EdgeLogoReader.derniereImage = nil } }
        if !simulation, let r = try ecrireParSecteurs(img) { return r }
        guard let d = premierAppareil() else { throw Erreur("XENEON EDGE not found (1B1C:1D0D)") }
        dev = d
        // Versions: read again (up to 5 times, 1 s apart) if an answer is missing or unexpected, e.g. a display chip
        // still starting. Nothing is sent but these two reads until the checks below pass.
        // A missing display chip version is accepted only in repair mode and only after all the reads: a chip that is
        // just slow to start answers within that time.
        func correctes(_ v: (affichage: String?, mcu: String?)) -> Bool {
            v.affichage == versionAffichage && VoieEcriture.pour(v.mcu) != .aucune
        }
        var v = lireVersions()
        for _ in 0..<4 where !correctes(v) { Thread.sleep(forTimeInterval: 1); v = lireVersions() }
        journal("Installed: display chip \(v.affichage ?? "?"), microcontroller “\(v.mcu ?? "?")”")
        // never the whole image through this microcontroller: a second try over the video cable, or nothing more
        if VoieEcriture.pour(v.mcu) == .cableSeul {
            guard !secours else { throw Erreur(VoieEcriture.reparationImpossible) }
            guard versionApres == nil else { throw Erreur("this microcontroller cannot change the display chip's version (nothing written)") }
            guard !simulation else { return "simulation OK (over the video cable only)" }
            return try finirParCable(img)
        }
        guard v.affichage == versionAffichage || (secours && v.affichage == nil) else { throw Erreur("the display chip must be on \(versionAffichage), like the base (read: \(v.affichage ?? "nothing"))") }
        guard v.mcu?.contains(Self.versionMcu) ?? false else { throw Erreur("microcontroller \(Self.versionMcu) expected (read: \(v.mcu ?? "nothing"))") }
        let taille = UInt32(img.count)
        let debut: [UInt8] = [0x44, 0x33, 0x22, 0x11, UInt8(taille & 0xFF), UInt8(taille >> 8 & 0xFF), UInt8(taille >> 16 & 0xFF), UInt8(taille >> 24)]
        if simulation {
            journal("SIMULATION — nothing is sent. Start frame: 01 20 " + debut.map { String(format: "%02x", $0) }.joined(separator: " "))
            journal("Then \(img.count / 60 + 1) responses 01 21 (60 B) to the microcontroller's requests, then the version is read back.")
            return "simulation OK"
        }

        image = img; octetsEnvoyes = 0; reponsesEnvoyees = 0; repetitionsIgnorees = 0; finAtteinte = false; derniereReponse = nil
        derniereDemandeT = 0; dansPage = []; entrePages = []; tempsReponse = []
        enCours = true
        Self.ecritureEnCours = true
        defer { enCours = false; Self.ecritureEnCours = false }
        guard envoyer(0x20, debut, decalage: 2) else { throw Erreur("start frame refused by macOS (nothing was written)") }
        // From the start frame on, the flash is erased: until the version is read back, the screen's content is unknown.
        journal(">>> Write started. DO NOT UNPLUG ANYTHING.")
        // 1. erase then requests; stop if there is no request for 20 s (15 s for the first one)
        derniereDemande = Date()
        let t0 = Date()
        var dernierPalier = -1
        while !finAtteinte {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            let silence = Date().timeIntervalSince(derniereDemande)
            if silence > (octetsEnvoyes == 0 ? 15 : 20) {
                throw Erreur(String(format: "the microcontroller has requested nothing for %.0f s (%d %% sent). Unplug the Edge for 10 s, plug it back in, then start over: the flash was erased at the beginning.", silence, octetsEnvoyes * 100 / img.count))
            }
            let palier = octetsEnvoyes * 20 / img.count
            if palier != dernierPalier { dernierPalier = palier; journal(String(format: "  %3d %%  (%d responses, %.1f s)", palier * 5, reponsesEnvoyees, Date().timeIntervalSince(t0))) }
        }
        // Keep listening for 3 s: if the response to the last chunk was lost, the MCU would ask for it again endlessly.
        let grace = Date().addingTimeInterval(3)
        while Date() < grace { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        enCours = false
        journal(String(format: "100 %% sent in %.1f s (%d responses, %d repeats ignored). Reading back…", Date().timeIntervalSince(t0), reponsesEnvoyees, repetitionsIgnorees))
        func moy(_ a: [Double]) -> Double { a.isEmpty ? 0 : a.reduce(0, +) / Double(a.count) }
        func med(_ a: [Double]) -> Double { a.isEmpty ? 0 : a.sorted()[a.count / 2] }
        journal(String(format: "Measurements: between 2 requests in the same page %.2f ms (median %.2f, %d); between 2 pages %.2f ms (median %.2f, %d); Mac response %.3f ms (max %.2f)",
                       moy(dansPage), med(dansPage), dansPage.count, moy(entrePages), med(entrePages), entrePages.count,
                       moy(tempsReponse), tempsReponse.max() ?? 0))
        // 2. the MCU verifies, restarts the chip, then disconnects/reconnects: wait for the version
        let fin = Date().addingTimeInterval(90)
        Thread.sleep(forTimeInterval: 3)
        while Date() < fin {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            guard let d2 = premierAppareil() else { continue }
            dev = d2
            if let a = lire(0x09).map(Self.texte), a == versionApres ?? versionAffichage {
                EdgeLogoReader.dernierRedemarrage = Date()   // the chip restarted at the end of the write
                return "write complete, display chip on \(a)"
            }
        }
        throw Erreur("100 % sent, but the version cannot be read back: check the screen, then unplug/replug the Edge")
    }

    // MARK: Writing over the video cable, sector by sector

    /// First choice for a write (EcritureSecteurs.swift): over the video cable, only the 4 KB sectors that change are
    /// erased and programmed (logo ≈ 12 s, the rest of the flash never erased). Needs the image the app has just read in
    /// full from the screen (EdgeLogoReader.derniereImage, in memory only, used once), the profile's chip version, and an
    /// image that changes only the logo, the sharp picture fix or the backup copy of the Corsair logo (`verifier`).
    /// Returns nil when the microcontroller must write instead:
    /// path off or unavailable (nothing written), or failed (then the microcontroller writes the whole image, which
    /// also repairs a partly written sector).
    private func ecrireParSecteurs(_ img: [UInt8]) throws -> String? {
        guard let prof = BaseLocale.connues[versionAffichage]?.profil else { return nil }
        // Repair mode (black screen after an interrupted write): the chip's content is unknown, the microcontroller writes.
        guard RTDSecteurs.actif, !secours, versionApres == nil else { return nil }
        guard let lue = EdgeLogoReader.derniereImage, Date().timeIntervalSince(lue.date) < 600 else {
            journal("sector write: the screen was not read in full just before, writing through the microcontroller")
            return nil
        }
        let connue = lue.image
        let avant = Self.ecritureEnCours
        Self.ecritureEnCours = true                       // no other frame from the app to the screen meanwhile
        defer { Self.ecritureEnCours = avant }
        let debut = Date()
        do {
            _ = try Self.verifier(image: img, base: connue, profil: prof)
            var zones = prof.zones + CorrectifFlou.zonesAutorisees(img, base: connue, version: prof.version)
            if let z = SecoursLogo.zone(prof) { zones.append(z) }
            guard let liaison = LiaisonAV() else { throw ErreurSecteurs.indisponible("the Edge is not connected as a display") }
            journal(">>> Write over the video cable, sector by sector. DO NOT UNPLUG ANYTHING.")
            secteursCable = RTDSecteurs.secteurs(zones)
            let r = try RTDSecteurs.ecrire(cible: img, connue: connue, autorises: secteursCable, liaison: liaison,
                                           reconnecter: { LiaisonAV() },
                                           journal: journal, progression: progression)
            EdgeLogoReader.dernierRedemarrage = Date()   // the chip restarted at the end of the session
            return r
        } catch let e as ErreurSecteurs {
            cableCommence = e.ecritureCommencee
            raisonCable = "\(e)"
            journal("\(e): the microcontroller takes over if its version allows it")
            // The chip restarted (end of the session, or by itself): wait for the Edge to settle before the microcontroller.
            if SessionISP.derniereSortie >= debut {
                EdgeLogoReader.dernierRedemarrage = SessionISP.derniereSortie
                try EdgeLogoReader.attendreEdgeStable(journal: journal)
                dev = premierAppareil()
            }
            return nil
        } catch {
            raisonCable = "\(error)"
            journal("sector write not used (\(error)): writing through the microcontroller")
            return nil
        }
    }

    /// Microcontroller that must not write (VoieEcriture.cableSeul), after a write over the video cable that did not
    /// succeed. Nothing changed (or the previous image was put back): stops there. Partly written: the chip is read again
    /// in full, and the same sectors are written again, two more times at most: a later write from the window could be
    /// refused, the image read then being an unknown one.
    private func finirParCable(_ img: [UInt8]) throws -> String {
        let suite = " The log is in ~/Library/Logs/EdgeBar/ecriture_logo.log."
        guard cableCommence else {
            throw Erreur("the screen still holds the image it had: the write over the video cable did not work (\(raisonCable.isEmpty ? "turned off, or the screen was not read just before" : raisonCable)), and the microcontroller \(VoieEcriture.mcuCableSeul) is never used to write." + suite)
        }
        let avant = Self.ecritureEnCours
        Self.ecritureEnCours = true
        defer { Self.ecritureEnCours = avant }
        var derniere = ""
        for essai in 2...3 {
            journal("try \(essai) over the video cable (microcontroller \(VoieEcriture.mcuCableSeul), never used to write)")
            do {
                try EdgeLogoReader.attendreEdgeStable(journal: journal)
                let lue = try EdgeLogoReader.lireImage(taille: Self.taille) { _ in }
                try EdgeLogoReader.attendreEdgeStable(journal: journal)
                guard let liaison = LiaisonAV() else { throw ErreurSecteurs.indisponible("the Edge is not connected as a display") }
                let r = try RTDSecteurs.ecrire(cible: img, connue: lue, autorises: secteursCable, liaison: liaison, reprise: true,
                                               reconnecter: { LiaisonAV() },
                                               journal: journal, progression: progression)
                EdgeLogoReader.dernierRedemarrage = Date()
                return r + " (try \(essai))"
            } catch {
                derniere = "\(error)"
                journal("try \(essai) failed: \(derniere)")
                EdgeLogoReader.dernierRedemarrage = max(EdgeLogoReader.dernierRedemarrage, SessionISP.derniereSortie)
            }
        }
        throw Erreur("the write was cut and could not be completed (\(derniere)). Do not unplug the Edge while it still shows a picture: install Corsair's firmware update first." + suite)
    }
}

// Copies of the display chip's firmware, saved automatically before every write to that chip (logo, sharp picture fix, Corsair
// update, copy put back). For each version, two are kept: the FIRST one, never replaced, and the one before the LAST change.
// They come from the user's own screen and never leave the Mac. The reset window puts one back, the repair of an interrupted
// write uses the newest (`pourReparation`), and the file panels that install a firmware by hand open in their folder.
// The microcontroller cannot be read back: it has no copy.
// No device access here.
import Foundation

struct SauvegardeFirmware {
    let url: URL
    let version: String
    /// The image exactly as it was read (custom logo and sharp picture fix included).
    let image: [UInt8]
    let base: BaseLocale

    struct Erreur: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }
    enum Role { case premiere, derniere, autre }
    /// A copy in the folder, not read yet.
    struct Entree: Identifiable, Hashable {
        let url: URL, version: String, date: Date
        var role = Role.autre
        var id: URL { url }
        /// Role and date.
        var resume: String {
            func jour(_ heure: Date.FormatStyle.TimeStyle) -> String { date.formatted(Date.FormatStyle(date: .abbreviated, time: heure, locale: Locale(identifier: "en_GB"))) }
            switch role {
            case .premiere: return "Original · \(jour(.omitted))"
            case .derniere: return "Previous · \(jour(.omitted))"
            case .autre: return jour(.shortened)
            }
        }
        var nom: String { "\(resume) · \(version)" }
    }

    // MARK: Folder (~/Library/Application Support/EdgeBar/Firmware copies)

    /// Replaced by the tests.
    static var dossier = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/EdgeBar/Firmware copies", isDirectory: true)

    private static let prefixe = "display-chip_"
    private static func format() -> DateFormatter {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"; return f
    }

    private static let verrou = NSLock()

    /// Saves an image just read from the screen, with its hash, and reads it back. Nothing is removed here: `epurer` does it
    /// once the write that follows has succeeded. The newest copy already has this content, intact: it is returned.
    @discardableResult static func enregistrer(_ img: [UInt8], version: String, date: Date = Date()) throws -> URL {
        guard img.count == BaseLocale.taille else { throw Erreur("the copy of the current firmware is incomplete") }
        guard !version.isEmpty, version.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else {
            throw Erreur("unexpected display chip version: \(version)")
        }
        verrou.lock(); defer { verrou.unlock() }
        var nom = format().string(from: date)
        if let n = liste().first {
            // only the newest of all versions: the repair relies on the order of the dates
            if n.version == version, let d = lire(n.url), d.sha != nil, d.image == img { return n.url }
            // the clock went back (summer time, travel): still newer than the others
            if let d = format().date(from: nom), d <= n.date { nom = format().string(from: n.date.addingTimeInterval(1)) }
        }
        let u = dossier.appendingPathComponent("\(prefixe)\(version)_\(nom).bin")
        try ecrire(img, u)
        return u
    }

    private static func ecrire(_ img: [UInt8], _ u: URL) throws {
        let empreinte = u.appendingPathExtension("sha256")
        do {
            try FileManager.default.createDirectory(at: dossier, withIntermediateDirectories: true)
            try Data(img).write(to: u, options: .withoutOverwriting)
        } catch { throw Erreur("the copy of the current firmware could not be saved (\(error.localizedDescription))") }
        do {
            try BaseLocale.sha(img).write(to: empreinte, atomically: true, encoding: .utf8)
            guard try Data(contentsOf: u) == Data(img) else { throw Erreur("read back different") }
        } catch {
            for f in [u, empreinte] { try? FileManager.default.removeItem(at: f) }   // the ones just created
            throw Erreur("the copy of the current firmware could not be saved (\(error))")
        }
    }

    /// After a successful write: of this version, keeps only the first copy and the newest one. If the newest is not fully
    /// recognized, the newest recognized one stays too. Files without a hash were not saved by EdgeBar: never removed.
    static func epurer(version: String) {
        verrou.lock(); defer { verrou.unlock() }
        let l = liste().filter { $0.version == version }
        guard l.count > 2 else { return }
        var garder: Set<URL> = [l[0].url, l[l.count - 1].url]
        if !estReconnue(l[0]), let bonne = l.first(where: estReconnue) { garder.insert(bonne.url) }
        for e in l where !garder.contains(e.url) {
            let empreinte = e.url.appendingPathExtension("sha256")
            guard FileManager.default.fileExists(atPath: empreinte.path) else { continue }
            if (try? FileManager.default.removeItem(at: e.url)) != nil { try? FileManager.default.removeItem(at: empreinte) }
        }
    }

    /// Content of a file and the hash saved next to it (nil: none). nil: wrong size, unreadable or damaged.
    private static func lire(_ u: URL) -> (image: [UInt8], sha: String?)? {
        guard let d = try? Data(contentsOf: u), d.count == BaseLocale.taille else { return nil }
        let img = [UInt8](d)
        let sha = try? String(contentsOf: u.appendingPathExtension("sha256"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        if let sha, sha != BaseLocale.sha(img) { return nil }
        return (img, sha)
    }

    private static func base(_ e: Entree) -> BaseLocale? { lire(e.url).flatMap { try? BaseLocale.valider($0.image, version: e.version) } }
    private static func estReconnue(_ e: Entree) -> Bool { base(e)?.reconnue == true }

    /// The copies in the folder, newest first, with their role.
    static func liste() -> [Entree] {
        var l = contenu(dossier)
        for v in Set(l.map(\.version)) {
            let i = l.indices.filter { l[$0].version == v }
            l[i[0]].role = .derniere
            l[i[i.count - 1]].role = .premiere   // alone: it is the first one
        }
        return l
    }

    private static func contenu(_ d: URL) -> [Entree] {
        let l = (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? []
        return l.compactMap(entree).sorted { $0.date > $1.date }
    }

    // MARK: Repair, and the folder of the earlier EdgeBar versions (sharp-picture): only read, nothing is removed from it

    /// What the repair of an interrupted write puts back: the newest image read from the screen that is intact and, for a version
    /// EdgeBar knows, fully recognized; failing that, the newest intact one.
    static func pourReparation(ancien: URL, accepter: ([UInt8]) -> Bool) -> (url: URL, version: String, image: [UInt8])? {
        var repli: (url: URL, version: String, image: [UInt8])?
        for e in (contenu(dossier) + contenu(ancien)).sorted(by: { $0.date > $1.date }) {
            guard let f = lire(e.url), accepter(f.image) else { continue }
            let connue = BaseLocale.connues[e.version] != nil
            let reconnue = connue && (try? BaseLocale.valider(f.image, version: e.version))?.reconnue == true
            guard f.sha != nil || reconnue else { continue }
            if reconnue || !connue { return (e.url, e.version, f.image) }
            if repli == nil { repli = (e.url, e.version, f.image) }
        }
        return repli
    }

    /// Copies into the folder what an earlier EdgeBar had saved: for each version, the first image (the oldest one with the
    /// Corsair logo, otherwise the oldest) and, if the folder has none of that version, the newest one.
    static func reunir(ancien: URL) throws {
        verrou.lock(); defer { verrou.unlock() }
        let vieux = contenu(ancien)
        for v in Set(vieux.map(\.version)) {
            let ici = contenu(dossier).filter { $0.version == v }
            if let p = ici.last, base(p)?.corsair == true { continue }
            let l = vieux.filter { e in e.version == v && e.date < (ici.last?.date ?? .distantFuture) }
                .compactMap { e -> (e: Entree, image: [UInt8], corsair: Bool)? in
                    guard let f = lire(e.url), let b = try? BaseLocale.valider(f.image, version: v), b.reconnue else { return nil }
                    return (e, f.image, b.corsair)
                }   // newest first
            guard let premiere = l.last(where: \.corsair) ?? l.last else { continue }
            var choix = [premiere]
            if ici.isEmpty, let n = l.first, n.image != premiere.image { choix.append(n) }
            for c in choix {
                let u = dossier.appendingPathComponent(c.e.url.lastPathComponent)
                if !FileManager.default.fileExists(atPath: u.path) { try ecrire(c.image, u) }
            }
        }
    }

    /// Version and date from the name: display-chip_<version>_<yyyy-MM-dd>_<HH-mm-ss>.bin (the version may contain "_").
    static func entree(_ u: URL) -> Entree? {
        guard u.pathExtension.lowercased() == "bin", u.lastPathComponent.hasPrefix(prefixe) else { return nil }
        let p = u.deletingPathExtension().lastPathComponent.split(separator: "_")
        guard p.count >= 4, let d = format().date(from: p.suffix(2).joined(separator: "_")) else { return nil }
        return Entree(url: u, version: p[1..<(p.count - 2)].joined(separator: "_"), date: d)
    }

    /// Reads and checks a file: size, hash saved next to it (if any), content of a version EdgeBar knows. A file that EdgeBar
    /// cannot fully recognize is accepted only with its hash, and can then go back only on the same version (`preparer`).
    static func charger(_ u: URL) throws -> SauvegardeFirmware {
        guard (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) == BaseLocale.taille, let d = try? Data(contentsOf: u) else {
            throw Erreur("This file is not a copy of the XENEON EDGE display chip firmware.")
        }
        let img = [UInt8](d)
        let sha = try? String(contentsOf: u.appendingPathExtension("sha256"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        if let sha, sha != BaseLocale.sha(img) { throw Erreur("This copy is damaged: it no longer matches the fingerprint saved with it.") }
        for v in BaseLocale.connues.keys {
            if let b = try? BaseLocale.valider(img, version: v), b.reconnue { return SauvegardeFirmware(url: u, version: v, image: img, base: b) }
        }
        if sha != nil, let v = entree(u)?.version, let b = try? BaseLocale.valider(img, version: v) {
            return SauvegardeFirmware(url: u, version: v, image: img, base: b)
        }
        throw Erreur("EdgeBar does not recognize this file as a XENEON EDGE display chip firmware.")
    }

    // MARK: Putting it back

    /// Why this copy cannot go back on an Edge that has these versions, or nil.
    func empechement(affichage: String?, mcu: String?) -> String? {
        guard let affichage, let mcu else { return "The Edge's versions have not been read yet." }
        if VoieEcriture.pour(mcu) == .aucune { return "EdgeBar does not know this Edge's microcontroller version (\(mcu))." }
        guard affichage != version else { return nil }
        // another version: the whole chip is rewritten, which only this microcontroller has been tried for
        guard VoieEcriture.pour(mcu) == .complete else { return "This copy is on \(version), the Edge on \(affichage): its microcontroller cannot change the version." }
        guard base.reconnue, BaseLocale.connues[affichage] != nil else {
            return "This copy is on \(version), the Edge on \(affichage): EdgeBar only changes between versions it fully recognizes."
        }
        return nil
    }

    /// The image to write over `lue`, just read from the screen. Same version: `verifier` (EdgeFlasher.verifier) must accept
    /// it, so only the logo, the sharp picture fix and the backup copy of the Corsair logo can change. That backup copy is
    /// never lost: it is added if the saved firmware has none.
    func preparer(lue: [UInt8], affichage: String, mcu: String?,
                  verifier: (_ image: [UInt8], _ base: [UInt8], _ profil: BootLogo.Profil) throws -> String) throws -> (image: [UInt8], bilan: String) {
        if let e = empechement(affichage: affichage, mcu: mcu) { throw Erreur(e + " Nothing was written.") }
        let actuelle = affichage == version ? try BaseLocale.valider(lue, version: affichage) : nil
        if let e = actuelle?.empechement(mcu: mcu) { throw Erreur(e) }
        var r = image
        if SecoursLogo.lire(r, profil: base.profil) == nil, let o = base.octetsCorsair ?? actuelle?.octetsCorsair,
           let avec = SecoursLogo.ajouter(r, octets: o, profil: base.profil) { r = avec }
        guard r != lue else { return (r, "the screen already holds this copy") }
        guard let actuelle else { return (r, "saved firmware \(version), in place of \(affichage)") }
        guard actuelle.profil == base.profil else { throw Erreur("the logo is not at the same place in this copy: nothing was written") }
        return (r, "saved firmware: " + (try verifier(r, lue, actuelle.profil)))
    }
}

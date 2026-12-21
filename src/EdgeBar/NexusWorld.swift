// Nexus World on the Edge: EdgeBar downloads the game from its public releases, keeps it up to date, launches it and
// acts as its host.
//
// Nexus World is a separate program, not covered by EdgeBar's license (src/Resources/NexusWorld-NOTICE.txt): no code
// of it is here, and EdgeBar does not ship it. Its signed builds are published, without source code, as releases of
// https://github.com/PaulFoulon/nexus-world:
//   nexus-world.json    the release card: version, tag, file name, size, SHA-256 of the .nexus, protocol range;
//   nexus-world.nexus   the game for every system, signed.
//
// Updates: at EdgeBar's launch, every 6 hours, and before each game, EdgeBar reads the card of the latest release
// (…/releases/latest/download/nexus-world.json). If the game is not installed, or older, it downloads the .nexus of
// that release, checks its size, its SHA-256 and its Ed25519 signature (public key below), then installs it in
// ~/Library/Application Support/EdgeBar/Nexus World/<version>/ (only the current version is kept). An update found
// while the game runs is installed when it stops. Without a network, the installed version keeps working.
//
// The .nexus package (format 1):
//   - header (64 bytes), JSON manifest, table of sections (128 bytes each), sections aligned on 4096 bytes, and an
//     80-byte signature block at the end: "NEXUSSIG", key id (first 8 bytes of SHA-256 of the public key), Ed25519
//     signature of "nexus-signature/1" + SHA-256(file without its last 64 bytes). A file that does not verify against
//     the public key below is refused;
//   - the Mac section (bin/macos-arm64) is stored uncompressed: a small archive ("NEXUSBIN") of the game and the ANGLE
//     libraries; donnees.pak is copied as it is (encrypted: only the game reads it).
//
// The host protocol (version 1): the game connects to a Unix socket and sends "bonjour" with a one-time token; EdgeBar
// answers "bienvenue" (capabilities: luminosite, reglages), then sends the Edge's state ("edge.etat": connected,
// brightness) whenever it changes. The game sends "battement" every 2 s (killed after 20 s without one), asks for
// brightness changes, saves its settings, and says "au_revoir". Frames: u32 little-endian length, then one JSON object.
//
// "Nexus mode": while the game runs, the Edge belongs to it. The game reserves the display (macOS shows nothing else
// there: no window, desktop, Dock or menu bar) and hides the pointer; EdgeBar keeps the mouse off the Edge (DockPont and
// a small barrier below), sends the touch panel's fingers straight to the game ("tactile", capability "toucher")
// instead of turning them into mouse clicks (Touch.swift), and keeps the Edge in its native orientation in macOS: the
// game turns its own picture, smoothly. Auto-rotation is never switched off: on, the game turns with the Edge (position
// from the Corsair channel); off, it stays as it is. When the game stops, the Edge gets back its orientation.

import AppKit
import Combine
import CryptoKit
import Foundation
import SwiftUI

// MARK: - The package

/// Public keys accepted for the .nexus signature (Ed25519, 32 bytes). Public by nature: safe to publish.
private let nexusPublicKeys: [Data] = [
    Data(hexNexus: "2925ed378562acc8e4f73d6f501d582c27230777c4337d2f4a30bebfbf499a7e")!,
]

private extension Data {
    init?(hexNexus s: String) {
        var d = Data(capacity: s.count / 2)
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            guard let b = UInt8(s[i..<j], radix: 16) else { return nil }
            d.append(b)
            i = j
        }
        self = d
    }

    var hexNexus: String { map { String(format: "%02x", $0) }.joined() }

    func u16(_ o: Int) -> UInt16 { self[o..<o + 2].enumerated().reduce(0) { $0 | UInt16($1.element) << (8 * $1.offset) } }
    func u32(_ o: Int) -> UInt32 { self[o..<o + 4].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * $1.offset) } }
    func u64(_ o: Int) -> UInt64 { self[o..<o + 8].enumerated().reduce(0) { $0 | UInt64($1.element) << (8 * $1.offset) } }
}

struct NexusError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

struct NexusManifest: Decodable {
    struct Target: Decodable { let section: String; let executable: String; let macos_min: String? }
    struct DataSection: Decodable { let section: String }
    struct ProtocolRange: Decodable { let min: Int; let max: Int }
    let format: Int
    let id: String
    let nom: String
    let version: String
    let protocole: ProtocolRange
    /// what the game can use; "toucher": it takes the panel's fingers from the host (Nexus mode)
    let capacites: [String]?
    let cibles: [String: Target]
    let donnees: DataSection
}

/// A verified .nexus package, mapped in memory.
final class NexusPackage {
    struct Section { let offset: Int; let stored: Int; let plain: Int; let compression: UInt8; let hash: Data }

    static let target = "macos-arm64"
    let data: Data
    let manifest: NexusManifest
    let sections: [String: Section]
    /// The signature, as an identity of this exact file (to know whether it is already installed).
    let signature: Data

    init(url: URL) throws {
        let d = try Data(contentsOf: url, options: .alwaysMapped)
        data = d
        let n = d.count
        guard n >= 64 + 80, d[0..<8] == Data([0x4E, 0x45, 0x58, 0x55, 0x53, 0x0D, 0x0A, 0x1A]) else {
            throw NexusError("not a .nexus file")
        }
        guard d.u16(8) == 1 else { throw NexusError("format \(d.u16(8)) not supported (1 expected): update EdgeBar") }
        guard d.u64(16) == UInt64(n) else { throw NexusError("truncated file") }

        // signature first: nothing else is trusted before it
        let bloc = d[(n - 80)..<n]
        guard bloc.prefix(8) == Data("NEXUSSIG".utf8) else { throw NexusError("no signature") }
        let keyID = Data(bloc.dropFirst(8).prefix(8))
        let sig = Data(bloc.suffix(64))
        guard let key = nexusPublicKeys.first(where: { Data(SHA256.hash(data: $0).prefix(8)) == keyID }),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: key) else {
            throw NexusError("signed with an unknown key")
        }
        var message = Data("nexus-signature/1".utf8)
        message.append(contentsOf: SHA256.hash(data: d[0..<(n - 64)]))
        guard publicKey.isValidSignature(sig, for: message) else { throw NexusError("invalid signature: file modified") }
        signature = sig

        let mOffset = Int(d.u64(24)), mSize = Int(d.u32(32))
        guard mOffset == 64, mSize > 0, mSize <= 65536, mOffset + mSize <= n else { throw NexusError("bad manifest") }
        manifest = try JSONDecoder().decode(NexusManifest.self, from: d[mOffset..<(mOffset + mSize)])
        guard manifest.format == 1 else { throw NexusError("manifest format \(manifest.format) not supported") }

        let count = Int(d.u32(36)), table = Int(d.u64(40))
        guard (1...64).contains(count), table + count * 128 <= n - 80 else { throw NexusError("bad section table") }
        var s: [String: Section] = [:]
        for i in 0..<count {
            let e = table + i * 128
            let name = String(decoding: d[e..<(e + 48)].prefix { $0 != 0 }, as: UTF8.self)
            let sec = Section(offset: Int(d.u64(e + 48)), stored: Int(d.u64(e + 56)), plain: Int(d.u64(e + 64)),
                              compression: d[e + 72], hash: Data(d[(e + 80)..<(e + 112)]))
            guard sec.offset >= 0, sec.stored >= 0, sec.offset + sec.stored <= n - 80 else {
                throw NexusError("section \(name) out of the file")
            }
            s[name] = sec
        }
        sections = s
    }

    /// The bytes of a section, checked against their hash. Only uncompressed sections can be read here.
    func section(_ name: String) throws -> Data {
        guard let s = sections[name] else { throw NexusError("section \(name) missing") }
        let bytes = data[s.offset..<(s.offset + s.stored)]
        guard Data(SHA256.hash(data: bytes)) == s.hash else { throw NexusError("section \(name) damaged") }
        guard s.compression == 0 else { throw NexusError("section \(name) is compressed: rebuild the .nexus (xtask nexus)") }
        return bytes
    }

    /// Extracts the archive of the Mac section into `dir` (paths checked: relative, no "..", links stay inside).
    func extractBinaries(to dir: URL) throws {
        guard let target = manifest.cibles[Self.target] else { throw NexusError("no Mac version in this .nexus") }
        if let min = target.macos_min {
            let parts = min.split(separator: ".").compactMap { Int($0) }
            let v = OperatingSystemVersion(majorVersion: parts.first ?? 0, minorVersion: parts.dropFirst().first ?? 0, patchVersion: 0)
            guard ProcessInfo.processInfo.isOperatingSystemAtLeast(v) else { throw NexusError("needs macOS \(min)") }
        }
        let a = try section(target.section)
        let base = a.startIndex
        func at(_ o: Int) -> Int { base + o }
        guard a.count >= 16, a[at(0)..<at(8)] == Data("NEXUSBIN".utf8) else { throw NexusError("bad binary archive") }
        let count = Int(a.u32(at(8)))
        var pos = 16
        let fm = FileManager.default
        let root = dir.standardizedFileURL.path
        for _ in 0..<count {
            pos = (pos + 7) & ~7
            guard pos + 16 <= a.count else { throw NexusError("truncated archive") }
            let kind = a[at(pos)], len = Int(a.u16(at(pos + 2))), mode = Int(a.u32(at(pos + 4)) & 0o777)
            let size = Int(a.u64(at(pos + 8)))
            guard (1...255).contains(len), pos + 16 + len + size <= a.count else { throw NexusError("truncated archive") }
            let path = String(decoding: a[at(pos + 16)..<at(pos + 16 + len)], as: UTF8.self)
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard !path.hasPrefix("/"), !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
                throw NexusError("forbidden path in archive: \(path)")
            }
            let content = a[at(pos + 16 + len)..<at(pos + 16 + len + size)]
            let url = dir.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            switch kind {
            case 1:
                try Data(content).write(to: url)
                try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
            case 2:
                let dest = String(decoding: content, as: UTF8.self)
                let resolved = url.deletingLastPathComponent().appendingPathComponent(dest).standardizedFileURL.path
                guard !dest.hasPrefix("/"), resolved.hasPrefix(root + "/") else { throw NexusError("link leaves the folder: \(path)") }
                try fm.createSymbolicLink(atPath: url.path, withDestinationPath: dest)
            default:
                throw NexusError("unknown entry type \(kind) in archive")
            }
            pos += 16 + len + size
        }
        let exe = dir.appendingPathComponent(target.executable)
        guard fm.isExecutableFile(atPath: exe.path) else { throw NexusError("the game is missing from the archive") }
    }
}

// MARK: - Releases, installation and host

/// Where the builds are published (a public repository without source code, see the top of this file).
enum NexusWorldDepot {
    static let depot = "PaulFoulon/nexus-world"
    /// The releases; for testing, EDGEBAR_NEXUS_RELEASES=http://127.0.0.1:8000 serves the same paths locally.
    private static let releases = ProcessInfo.processInfo.environment["EDGEBAR_NEXUS_RELEASES"] ?? "https://github.com/\(depot)/releases"
    static var fiche: URL { URL(string: "\(releases)/latest/download/nexus-world.json")! }
    static func fichier(_ f: NexusFiche) -> URL { URL(string: "\(releases)/download/\(f.etiquette)/\(f.fichier)")! }
}

/// The card of a release (nexus-world.json).
struct NexusFiche: Decodable {
    struct ProtocolRange: Decodable { let min: Int; let max: Int }
    let format: Int
    let id: String
    let version: String
    let etiquette: String
    let fichier: String
    let taille: Int
    let sha256: String
    let protocole: ProtocolRange
}

/// What is installed (installe.json, written last by an installation).
private struct NexusInstalle: Codable {
    let version: String
    let executable: String
    let protocoleMin: Int
    let protocoleMax: Int
    /// the game takes the fingers from EdgeBar (capability "toucher", 0.1.10 and later). Without it (absent in older
    /// installations), touches keep going through the pointer and the mouse is not kept off the Edge.
    let toucher: Bool?
}

/// "0.1.10" > "0.1.9"
private func versionPlusRecente(_ a: String, que b: String) -> Bool {
    let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(x.count, y.count) {
        let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
        if p != q { return p > q }
    }
    return false
}

final class NexusWorld: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = NexusWorld()

    enum Etat: Equatable {
        case verification            // reading the latest release card
        case absent(String)          // not installed (and why it could not be)
        case telechargement(Double)  // downloading, 0…1
        case installation            // checking and extracting
        case pret                    // installed
        case demarrage               // launched, waiting for "bonjour"
        case enMarche                // running
        case arret                   // stopping
        case erreur(String)          // the last launch or update failed (the installed version, if any, still works)
    }

    @Published private(set) var etat: Etat = .verification
    /// The installed version (nil: none).
    @Published private(set) var version: String?
    /// The latest published version, once read.
    @Published private(set) var versionPubliee: String?
    @Published private(set) var taillePubliee: Int?

    private let fm = FileManager.default
    private let dossier: URL   // ~/Library/Application Support/EdgeBar/Nexus World
    private weak var model: Model?
    private var process: Process?
    private var installe: NexusInstalle?
    private var derniereVerification = Date.distantPast
    private var verificationEnCours = false
    private var miseAJourEnAttente: NexusFiche?   // found while the game ran
    private var telechargement: (tache: URLSessionDownloadTask, fiche: NexusFiche)?
    private lazy var session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
    private var minuterie: Timer?
    private let file = DispatchQueue(label: "EdgeBar.NexusWorld")   // socket state, messages, watchdog (never blocks)
    private var ecoute: Int32 = -1
    private var client: Int32 = -1
    private var jeton = ""
    private var dernierBattement = Date()
    private var bienvenueEnvoye = false
    private var chien: DispatchSourceTimer?
    private var abonnements: Set<AnyCancellable> = []
    private var arretVoulu = false
    private var relances: [Date] = []
    /// Nexus mode: the Edge's macOS orientation before the game, the position the game shows, the mouse barrier.
    private var rotationAvant: Int32 = 0
    private var positionJeu = 0
    private var barriere: CFMachPort?
    private var barriereSource: CFRunLoopSource?
    private var derniereSouris = CGPoint.zero
    /// Left by an earlier build that suspended auto-rotation during a game: put back once, then forgotten.
    private static let ancienneCleRotation = "nexusWorldAutoRotate"

    private override init() {
        dossier = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/EdgeBar/Nexus World")
        super.init()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            self?.arreterAvantDeQuitter()
        }
        lireInstallation()
        etat = version == nil ? .absent("not downloaded yet") : .pret
    }

    var enMarche: Bool { [.demarrage, .enMarche, .arret].contains(etat) }
    var occupe: Bool {
        if case .telechargement = etat { return true }
        return etat == .installation || verificationEnCours
    }

    var resume: String {
        let mo = { (t: Int?) in t.map { " of \($0 / 1_000_000) MB" } ?? "" }
        switch etat {
        case .verification: return version.map { "Version \($0) · checking for updates…" } ?? "Looking for Nexus World…"
        case .absent(let r): return "Not installed: \(r)"
        case .telechargement(let f): return "Downloading \(versionPubliee ?? "")… \(Int(f * 100)) %\(mo(taillePubliee))"
        case .installation: return "Checking and installing \(versionPubliee ?? "")…"
        case .pret:
            guard let v = version else { return "Not installed" }
            if let p = versionPubliee, versionPlusRecente(p, que: v) { return "Version \(v) · \(p) available" }
            return versionPubliee == nil ? "Version \(v)" : "Version \(v) · up to date"
        case .demarrage: return "Starting…"
        case .enMarche: return "Running on the Edge"
        case .arret: return "Stopping…"
        case .erreur(let e): return e
        }
    }

    /// At EdgeBar's launch: checks for updates now and every 6 hours.
    func demarrer(_ m: Model) {
        attacher(m)
        verifierMiseAJour()
        minuterie?.invalidate()
        minuterie = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in self?.verifierMiseAJour() }
    }

    /// Called with the window's model.
    func attacher(_ m: Model) {
        guard model == nil else { return }
        model = m
        if let avant = UserDefaults.standard.object(forKey: Self.ancienneCleRotation) as? Bool {
            UserDefaults.standard.removeObject(forKey: Self.ancienneCleRotation)
            m.autoRotate = avant
        }
        // @Published announces a change before it is made: read the model one turn later
        m.$connected.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.envoyerEtatEdge() }.store(in: &abonnements)
        m.$edgeAngle.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.envoyerEtatEdge() }.store(in: &abonnements)
        m.$autoRotate.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.envoyerEtatEdge() }.store(in: &abonnements)
    }

    private func lireInstallation() {
        let i = (try? Data(contentsOf: dossier.appendingPathComponent("installe.json")))
            .flatMap { try? JSONDecoder().decode(NexusInstalle.self, from: $0) }
        let dir = i.map { dossier.appendingPathComponent($0.version) }
        if let i, let dir, fm.isExecutableFile(atPath: dir.appendingPathComponent("bin").appendingPathComponent(i.executable).path),
           fm.fileExists(atPath: dir.appendingPathComponent("donnees.pak").path) {
            installe = i
            version = i.version
        } else {
            installe = nil
            version = nil
        }
    }

    // MARK: Updates

    /// Reads the latest release card; downloads and installs it if it is newer than what is installed.
    func verifierMiseAJour() {
        guard !occupe else { return }
        verificationEnCours = true
        derniereVerification = Date()
        if !enMarche { etat = .verification }
        var requete = URLRequest(url: NexusWorldDepot.fiche, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        requete.setValue("EdgeBar", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: requete) { [weak self] donnees, reponse, erreur in
            let code = (reponse as? HTTPURLResponse)?.statusCode ?? 0
            let fiche = donnees.flatMap { try? JSONDecoder().decode(NexusFiche.self, from: $0) }
            DispatchQueue.main.async { self?.ficheLue(fiche, code: code, erreur: erreur) }
        }.resume()
    }

    private func ficheLue(_ fiche: NexusFiche?, code: Int, erreur: Error?) {
        verificationEnCours = false
        guard let fiche, fiche.format == 1, fiche.id == "nexus-world" else {
            let raison = erreur != nil ? "no connection to GitHub" : code == 404 ? "no release published yet" : "unreadable release card"
            Journal.ecrire("Nexus World: update check failed (\(raison))")
            if !enMarche { etat = installe == nil ? .absent(raison) : .pret }
            return
        }
        versionPubliee = fiche.version
        taillePubliee = fiche.taille
        let nouvelle = installe.map { versionPlusRecente(fiche.version, que: $0.version) } ?? true
        guard nouvelle else { if !enMarche { etat = .pret }; return }
        guard fiche.protocole.min <= 1, fiche.protocole.max >= 1 else {
            if !enMarche { etat = installe == nil ? .absent("Nexus World \(fiche.version) needs a newer EdgeBar") : .pret }
            return
        }
        if enMarche { miseAJourEnAttente = fiche; return }   // installed when the game stops
        telecharger(fiche)
    }

    private func telecharger(_ fiche: NexusFiche) {
        etat = .telechargement(0)
        Journal.ecrire("Nexus World: downloading \(fiche.version) (\(fiche.taille / 1_000_000) MB)")
        var requete = URLRequest(url: NexusWorldDepot.fichier(fiche), timeoutInterval: 60)
        requete.setValue("EdgeBar", forHTTPHeaderField: "User-Agent")
        let tache = session.downloadTask(with: requete)
        telechargement = (tache, fiche)
        tache.resume()
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        DispatchQueue.main.async { [self] in
            guard let t = telechargement, t.tache === downloadTask else { return }
            let total = totalBytesExpectedToWrite > 0 ? Double(totalBytesExpectedToWrite) : Double(t.fiche.taille)
            etat = .telechargement(min(1, Double(totalBytesWritten) / max(total, 1)))
        }
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo emplacement: URL) {
        // the temporary file disappears when this returns: moved at once
        let recu = dossier.appendingPathComponent(".telechargement.nexus")
        try? fm.createDirectory(at: dossier, withIntermediateDirectories: true)
        try? fm.removeItem(at: recu)
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let deplace = code == 200 && (try? fm.moveItem(at: emplacement, to: recu)) != nil
        DispatchQueue.main.async { [self] in
            guard let t = telechargement, t.tache === downloadTask else { return }
            telechargement = nil
            guard deplace else { echecMiseAJour("download failed (HTTP \(code))"); return }
            installerTelecharge(recu, t.fiche)
        }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError erreur: Error?) {
        guard let erreur else { return }
        DispatchQueue.main.async { [self] in
            guard let t = telechargement, t.tache === task else { return }
            telechargement = nil
            echecMiseAJour("download interrupted (\(erreur.localizedDescription))")
        }
    }

    private func echecMiseAJour(_ raison: String) {
        Journal.ecrire("Nexus World: \(raison)")
        etat = installe == nil ? .absent(raison) : .erreur("Update failed: \(raison); version \(version ?? "?") kept")
    }

    /// Size, SHA-256 of the card, then the signature, before anything is extracted.
    private func installerTelecharge(_ fichier: URL, _ fiche: NexusFiche) {
        etat = .installation
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            defer { try? fm.removeItem(at: fichier) }
            do {
                let taille = (try fm.attributesOfItem(atPath: fichier.path)[.size] as? NSNumber)?.intValue ?? -1
                guard taille == fiche.taille else { throw NexusError("size \(taille) instead of \(fiche.taille)") }
                guard try Self.sha256(fichier) == fiche.sha256.lowercased() else { throw NexusError("SHA-256 differs from the release card") }
                let p = try NexusPackage(url: fichier)
                guard p.manifest.version == fiche.version, p.manifest.id == "nexus-world" else {
                    throw NexusError("the file is version \(p.manifest.version), the card says \(fiche.version)")
                }
                let i = try installer(p)
                DispatchQueue.main.async { [self] in
                    installe = i
                    version = i.version
                    etat = .pret
                    Journal.ecrire("Nexus World \(i.version) installed")
                }
            } catch {
                DispatchQueue.main.async { self.echecMiseAJour("refused: \(error)") }
            }
        }
    }

    private static func sha256(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var calcul = SHA256()
        while let bloc = try h.read(upToCount: 4 << 20), !bloc.isEmpty { calcul.update(data: bloc) }
        return Data(calcul.finalize()).hexNexus
    }

    /// Extracts the package (the game, ANGLE, the data); only this version is kept. installe.json is written last.
    private func installer(_ p: NexusPackage) throws -> NexusInstalle {
        guard let cible = p.manifest.cibles[NexusPackage.target] else { throw NexusError("no Mac version in this release") }
        try fm.createDirectory(at: dossier, withIntermediateDirectories: true)
        let tmp = dossier.appendingPathComponent(".installation-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        try p.extractBinaries(to: tmp.appendingPathComponent("bin"))
        try p.section(p.manifest.donnees.section).write(to: tmp.appendingPathComponent("donnees.pak"))
        try? fm.removeItem(at: dossier.appendingPathComponent("installe.json"))
        for vieux in (try? fm.contentsOfDirectory(at: dossier, includingPropertiesForKeys: nil)) ?? []
        where !vieux.lastPathComponent.hasPrefix(".") && !["caches", "reglages.json", "jeu.log"].contains(vieux.lastPathComponent) {
            try? fm.removeItem(at: vieux)
        }
        try fm.moveItem(at: tmp, to: dossier.appendingPathComponent(p.manifest.version))
        let i = NexusInstalle(version: p.manifest.version, executable: cible.executable,
                              protocoleMin: p.manifest.protocole.min, protocoleMax: p.manifest.protocole.max,
                              toucher: p.manifest.capacites?.contains("toucher") ?? false)
        try JSONEncoder().encode(i).write(to: dossier.appendingPathComponent("installe.json"))
        return i
    }

    // MARK: Launch and stop

    func lancer(_ m: Model) {
        attacher(m)
        guard !enMarche, !occupe else { return }
        guard let i = installe else { verifierMiseAJour(); return }
        arretVoulu = false
        // a check before each game, at most every 10 minutes; an update found now is installed after the game
        if Date().timeIntervalSince(derniereVerification) > 600 { verifierMiseAJour() }
        guard i.protocoleMin <= 1, i.protocoleMax >= 1 else { etat = .erreur("This Nexus World needs a newer EdgeBar"); return }
        demarrer(i, dossier.appendingPathComponent(i.version), m)
    }

    private func demarrer(_ i: NexusInstalle, _ dir: URL, _ m: Model) {
        etat = .demarrage   // from now on, EdgeBar's own rotation leaves the Edge alone (Model.rotate)
        rotationAvant = Int32(DisplayRotation.current ?? 0)
        let sansCapteur = Int(rotationAvant / 90) & 3
        positionJeu = m.autoRotate ? m.edgeAngle.map { Int($0) & 3 } ?? sansCapteur : sansCapteur
        // the game starts once macOS really shows the Edge flat (a rotation still under way would otherwise win)
        aPlat(depuis: Date()) { [self] in
            guard !arretVoulu else { etat = .pret; rendreEdge(); return }
            do {
                let socket = try ouvrirSocket()
                var octets = [UInt8](repeating: 0, count: 32)
                _ = SecRandomCopyBytes(kSecRandomDefault, 32, &octets)
                file.sync { jeton = Data(octets).hexNexus }
                let proc = Process()
                proc.executableURL = dir.appendingPathComponent("bin").appendingPathComponent(i.executable)
                proc.arguments = [dir.appendingPathComponent("donnees.pak").path]
                var env = ProcessInfo.processInfo.environment
                env["NEXUS_SOCKET"] = socket
                env["NEXUS_JETON"] = file.sync { jeton }
                proc.environment = env
                let log = dossier.appendingPathComponent("jeu.log")
                fm.createFile(atPath: log.path, contents: nil)
                if let h = try? FileHandle(forWritingTo: log) { proc.standardOutput = h; proc.standardError = h }
                proc.terminationHandler = { [weak self] pr in
                    DispatchQueue.main.async { self?.termine(code: pr.terminationStatus, raison: pr.terminationReason) }
                }
                try proc.run()
                process = proc
                Journal.ecrire("Nexus World \(i.version) launched (pid \(proc.processIdentifier))")
                surveiller(proc)
                poserBarriere()
            } catch {
                fermerSocket()
                etat = .erreur("Cannot start: \(error)")
                rendreEdge()
            }
        }
    }

    /// Asks macOS for the Edge's native orientation until it reports it (0.25 s apart, 6 s at most), then goes on.
    private func aPlat(depuis debut: Date, ensuite: @escaping () -> Void) {
        if DisplayRotation.current == 0 || Date().timeIntervalSince(debut) > 6 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: ensuite)   // the display settles
            return
        }
        DisplayRotation.set(0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.aPlat(depuis: debut, ensuite: ensuite) }
    }

    /// After the game: the mouse may go back to the Edge, and the Edge gets its orientation back: auto-rotation on,
    /// its real position (the Corsair channel); off, the orientation the game was showing.
    private func rendreEdge() {
        leverBarriere()
        guard let m = model else { return }
        if m.autoRotate { m.autoRotate = true }   // its didSet turns the Edge to its real position
        else { DisplayRotation.set(Int32(positionJeu * 90)) }
    }

    /// Touches read on the panel (Touch.swift) while the game runs: (id, u, v), u and v from 0 to 1 in the panel's
    /// native orientation (landscape). Sent to the game instead of moving the pointer. Returns true if taken.
    func doigts(_ d: [(Int, Double, Double)]) -> Bool {
        guard enMarche, installe?.toucher == true else { return false }   // an older game: through the pointer
        let liste: [[String: Any]] = d.map { ["id": $0.0, "x": min(max($0.1, 0), 1), "y": min(max($0.2, 0), 1)] }
        file.async { if self.bienvenueEnvoye { self.envoyer(["type": "tactile", "doigts": liste]) } }
        return true
    }

    // MARK: Mouse barrier

    private static func edgeID() -> CGDirectDisplayID? {
        NSScreen.screens.first { $0.localizedName.contains("XENEON EDGE") }?
            .deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    /// While the game runs, the mouse cannot enter the Edge: a move that would land on it is brought back to the last
    /// place outside it. (With "Dock at the bottom of the Mac", DockPont also stops its crossing.)
    private func poserBarriere() {
        // an older game takes touches through the pointer: the mouse must still reach the Edge
        guard barriere == nil, installe?.toucher == true else { return }
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        let masque = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        let rappel: CGEventTapCallBack = { _, type, ev, info in
            guard let info else { return Unmanaged.passUnretained(ev) }
            return Unmanaged<NexusWorld>.fromOpaque(info).takeUnretainedValue().barriereEvenement(type, ev)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: masque, callback: rappel,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            Journal.ecrire("Nexus World: mouse barrier refused (Accessibility permission?)")
            return
        }
        let source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        barriere = t
        barriereSource = source
        // the pointer leaves the Edge if it was there
        let ici = CGEvent(source: nil)?.location ?? .zero
        if let id = Self.edgeID(), CGDisplayBounds(id).contains(ici) {
            let m = CGDisplayBounds(CGMainDisplayID())
            derniereSouris = CGPoint(x: m.midX, y: m.midY)
            CGWarpMouseCursorPosition(derniereSouris)
        } else {
            derniereSouris = ici
        }
    }

    private func barriereEvenement(_ type: CGEventType, _ ev: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = barriere { CGEvent.tapEnable(tap: t, enable: true) }
            return Unmanaged.passUnretained(ev)
        }
        let p = ev.location
        guard let id = Self.edgeID(), CGDisplayBounds(id).contains(p) else {
            derniereSouris = p
            return Unmanaged.passUnretained(ev)
        }
        CGWarpMouseCursorPosition(derniereSouris)
        ev.location = derniereSouris
        return Unmanaged.passUnretained(ev)
    }

    private func leverBarriere() {
        if let t = barriere { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
        if let s = barriereSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        barriere = nil
        barriereSource = nil
    }

    /// Asks the game to stop (it saves its settings); terminated after 10 s, killed 5 s later.
    func arreter() {
        arretVoulu = true
        guard let proc = process else { if !occupe { etat = .pret }; return }
        etat = .arret
        file.async { self.envoyer(["type": "arreter", "raison": "edgebar"]) }
        let pid = proc.processIdentifier
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.process === proc, proc.isRunning else { return }
            proc.terminate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if proc.isRunning { kill(pid, SIGKILL) } }
        }
    }

    private func arreterAvantDeQuitter() {
        arretVoulu = true
        telechargement?.tache.cancel()
        if let proc = process, proc.isRunning {
            file.sync { envoyer(["type": "arreter", "raison": "edgebar"]) }
            let limite = Date().addingTimeInterval(3)
            while proc.isRunning && Date() < limite { usleep(50_000) }
            if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
        }
        process = nil
        etat = .pret
        rendreEdge()
    }

    private func termine(code: Int32, raison: Process.TerminationReason) {
        chien?.cancel(); chien = nil
        fermerSocket()
        process = nil
        let normal = arretVoulu || (raison == .exit && code == 0)
        Journal.ecrire("Nexus World stopped (code \(code)\(raison == .uncaughtSignal ? ", signal" : ""))")
        if normal {
            etat = .pret
            rendreEdge()
            if let f = miseAJourEnAttente { miseAJourEnAttente = nil; telecharger(f) }
            return
        }
        // crash: relaunch after 3 s, at most 3 times in 10 minutes
        relances = relances.filter { $0 > Date().addingTimeInterval(-600) }
        if relances.count < 3, let m = model {
            relances.append(Date())
            etat = .demarrage
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, !self.arretVoulu else { return }
                self.etat = .pret
                self.lancer(m)
            }
        } else {
            etat = .erreur("Nexus World stopped unexpectedly (code \(code)); see \(dossier.appendingPathComponent("jeu.log").path)")
            rendreEdge()
            if let f = miseAJourEnAttente { miseAJourEnAttente = nil; telecharger(f) }
        }
    }

    // MARK: Socket

    private var cheminSocket: String { fm.temporaryDirectory.appendingPathComponent("edgebar-nexus.sock").path }

    private func ouvrirSocket() throws -> String {
        fermerSocket()
        let chemin = cheminSocket
        unlink(chemin)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NexusError("socket: \(errno)") }
        var adresse = sockaddr_un()
        adresse.sun_family = sa_family_t(AF_UNIX)
        let octets = Array(chemin.utf8)
        guard octets.count < MemoryLayout.size(ofValue: adresse.sun_path) else { close(fd); throw NexusError("socket path too long") }
        withUnsafeMutableBytes(of: &adresse.sun_path) { b in
            for (i, c) in octets.enumerated() { b[i] = c }
            b[octets.count] = 0
        }
        let lie = withUnsafePointer(to: &adresse) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard lie == 0, chmod(chemin, 0o600) == 0, listen(fd, 1) == 0 else { close(fd); throw NexusError("bind: \(errno)") }
        file.sync { ecoute = fd; bienvenueEnvoye = false }
        // one connection for the whole life of the game: accepted, then read, on a thread of its own (blocking calls);
        // the messages are handled on `file`
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let c = accept(fd, nil, nil)
            guard c >= 0 else { return }
            var un: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &un, socklen_t(MemoryLayout<Int32>.size))   // a dead game must not kill EdgeBar
            self?.file.sync { self?.client = c }
            while let message = Self.lire(c) {
                guard let self else { break }
                self.file.async { self.recevoir(message) }
            }
        }
        return chemin
    }

    /// Closing the listening socket also ends a pending accept().
    private func fermerSocket() {
        file.sync {
            if client >= 0 { close(client); client = -1 }
            if ecoute >= 0 { close(ecoute); ecoute = -1 }
            bienvenueEnvoye = false
        }
        unlink(cheminSocket)
    }

    private static func lireExactement(_ fd: Int32, _ n: Int) -> Data? {
        var d = Data(count: n)
        var lu = 0
        while lu < n {
            let r = d.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + lu, n - lu, 0) }
            if r <= 0 { return nil }
            lu += r
        }
        return d
    }

    private static func lire(_ fd: Int32) -> [String: Any]? {
        guard let t = lireExactement(fd, 4) else { return nil }
        let n = Int(t.u32(0))
        guard n > 0, n <= 65536, let d = lireExactement(fd, n),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return o
    }

    /// On `file`.
    private func envoyer(_ message: [String: Any]) {
        guard client >= 0, let d = try? JSONSerialization.data(withJSONObject: message) else { return }
        var t = UInt32(d.count).littleEndian
        var trame = Data(bytes: &t, count: 4)
        trame.append(d)
        trame.withUnsafeBytes { b in
            var envoye = 0
            while envoye < b.count {
                let r = send(client, b.baseAddress! + envoye, b.count - envoye, 0)
                if r <= 0 { return }
                envoye += r
            }
        }
    }

    // MARK: Messages (on `file`)

    private func recevoir(_ m: [String: Any]) {
        let type = m["type"] as? String ?? ""
        if !bienvenueEnvoye && type != "bonjour" { return }
        switch type {
        case "bonjour":
            let bon = (m["jeton"] as? String) == jeton && !jeton.isEmpty && (m["id"] as? String) == "nexus-world"
            jeton = ""   // one use only
            guard bon else { envoyer(["type": "refus", "raison": "jeton"]); return }
            bienvenueEnvoye = true
            dernierBattement = Date()
            envoyer(bienvenue())
            DispatchQueue.main.async { self.etat = .enMarche; self.envoyerEtatEdge() }
        case "battement":
            dernierBattement = Date()
        case "edge.luminosite.regler":
            if let v = m["valeur"] as? Int {
                DispatchQueue.main.async {
                    self.model?.userSet(kBrightness, max(0, min(100, v)))
                    self.envoyerEtatEdge()
                }
            }
        case "edge.luminosite.lire":
            DispatchQueue.main.async { self.envoyerEtatEdge() }
        case "reglages.enregistrer":
            if let r = m["reglages"], let d = try? JSONSerialization.data(withJSONObject: r), d.count <= 16384 {
                try? fm.createDirectory(at: dossier, withIntermediateDirectories: true)
                try? d.write(to: dossier.appendingPathComponent("reglages.json"))
            }
        case "au_revoir":
            if (m["raison"] as? String) == "quitter" { DispatchQueue.main.async { self.arretVoulu = true } }
        default:
            break   // unknown types are ignored (protocol rule)
        }
    }

    private func bienvenue() -> [String: Any] {
        let caches = dossier.appendingPathComponent("caches")
        try? fm.createDirectory(at: caches, withIntermediateDirectories: true)
        let reglages = (try? Data(contentsOf: dossier.appendingPathComponent("reglages.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [String: Any]()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        return [
            "type": "bienvenue",
            "protocole": 1,
            "hote": ["nom": "edgebar", "version": version, "systeme": "macos", "profil": "bureau"],
            "capacites": installe?.toucher == true ? ["orientation", "luminosite", "reglages", "toucher"]
                                                   : ["orientation", "luminosite", "reglages"],
            "reglages": reglages,
            "dossiers": ["ecriture": caches.path],
            "battement": ["periode": 2, "delai": 20],
            "veille": false,
        ]
    }

    /// The Edge's state, from the main thread (the model lives there).
    /// The position follows the Corsair channel only while auto-rotation is on; off, the game keeps the one it shows.
    private func envoyerEtatEdge() {
        guard let m = model, process != nil else { return }
        if m.autoRotate, let a = m.edgeAngle { positionJeu = Int(a) & 3 }
        let etat: [String: Any] = [
            "type": "edge.etat",
            "connecte": m.connected,
            "luminosite": m.values[kBrightness].map { $0 as Any } ?? NSNull(),
            "position": positionJeu,
        ]
        file.async { if self.bienvenueEnvoye { self.envoyer(etat) } }
    }

    /// Watchdog: no "bonjour" within 10 s, or no "battement" for 20 s: the game is killed (and relaunched).
    private func surveiller(_ proc: Process) {
        let debut = Date()
        let t = DispatchSource.makeTimerSource(queue: file)
        t.schedule(deadline: .now() + 2, repeating: 2)
        t.setEventHandler { [weak self] in
            guard let self, proc.isRunning else { return }
            let muet = self.bienvenueEnvoye ? Date().timeIntervalSince(self.dernierBattement) > 20
                                            : Date().timeIntervalSince(debut) > 10
            if muet {
                Journal.ecrire("Nexus World does not answer: killed")
                kill(proc.processIdentifier, SIGKILL)
            }
        }
        chien = t
        t.resume()
    }
}

// MARK: - The window

/// The "Nexus World" group of EdgeBar's main page.
struct GroupeNexusWorld: View {
    @ObservedObject var m: Model
    @ObservedObject var n = NexusWorld.shared

    var body: some View {
        Groupe(titre: "Nexus World", version: n.version, aide: "A separate game, downloaded from github.com/\(NexusWorldDepot.depot); not covered by EdgeBar's license") {
            Ligne(icone: "sparkles", teinte: .indigo, titre: "Nexus World", sousTitre: n.resume, couleurSousTitre: couleur) {
                bouton
            }
            Separateur()
            Text("An immersive game: while it runs, the Edge is all its own.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 44).padding(.trailing, 12).padding(.vertical, 7)
            .help("Nexus World, an animated winter world for the Edge, runs full screen on it. EdgeBar downloads it from github.com/\(NexusWorldDepot.depot), checks its signature and keeps it up to date (at launch, every 6 hours and before each game). While it runs, the Edge belongs to it: nothing else is shown there, the mouse stays on the Mac's screen, and touches go straight to the game. It turns with the Edge when auto-rotation is on, and stays put when it is off. It is a separate program, installed in ~/Library/Application Support/EdgeBar/Nexus World.")
        }
        .onAppear { n.attacher(m) }
    }

    @ViewBuilder private var bouton: some View {
        if n.version == nil && !n.enMarche {
            Button(n.occupe ? "…" : "Download") { n.verifierMiseAJour() }
                .controlSize(.small)
                .disabled(n.occupe)
        } else {
            Button(n.enMarche ? "Stop" : "Launch") { n.enMarche ? n.arreter() : n.lancer(m) }
                .controlSize(.small)
                .disabled((!n.enMarche && (!m.connected || n.occupe)) || n.etat == .arret)
        }
    }

    private var couleur: Color {
        switch n.etat {
        case .enMarche: return .green
        case .erreur, .absent: return .red
        default: return .secondary
        }
    }
}

extension FicheView {
    var groupeNexus: some View { GroupeNexusWorld(m: m) }
}

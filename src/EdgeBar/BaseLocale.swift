// Base image of the display chip, read ONCE from the user's screen (the app contains no Corsair
// firmware). Every logo write starts from this base: only the logo areas change.
//
// Verification, without containing the firmware:
//   - each 4 KB slice is checked during the read by the chip's CRC (EdgeLogoReader.lireImage);
//   - known version (0501V_RC21): the SHA-256 hash of the image, with the logo areas masked, must match that of the
//     official image; the Corsair logo is recognized by the hash of its areas;
//   - 20250714V1: same check, against the image read from one screen. If it differs, the logo is shown but not writable;
//   - other version: the 4 blocks of the original logo must be found and consistent (BootLogo.detecterProfil).
// The base may also hold, in free space, a backup copy of the original Corsair logo written by EdgeBar (SecoursLogo):
// it is ignored by the official hash check, and it lets the app put the Corsair logo back even if the screen showed
// another logo when the base was read.
import Foundation
import CryptoKit

struct BaseLocale {
    let image: [UInt8]
    let profil: BootLogo.Profil
    /// The logo areas of the base are those of the original Corsair logo.
    let corsair: Bool
    /// Original Corsair logo areas from the backup copy kept in the image (SecoursLogo), if there is a valid one.
    var secours: [UInt8]? = nil
    /// The whole image is the known one: a logo can be written from it. False: the logo can only be shown.
    var reconnue = true

    /// Original Corsair logo areas: those of the base, or those of its backup copy.
    var octetsCorsair: [UInt8]? { corsair ? BootLogo.octetsZones(image, profil) : secours }
    /// The base with the original Corsair logo in its logo areas: "Restore the Corsair logo" is possible.
    var imageCorsair: [UInt8]? { octetsCorsair.flatMap { SecoursLogo.remettre(image, octets: $0, profil: profil) } }

    struct Erreur: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }

    static let taille = 524_288
    /// Verified versions: built-in profile, hash of the official image (logo areas masked), hash of the Corsair logo.
    static let connues: [String: (profil: BootLogo.Profil, shaMasque: String, shaCorsair: String)] = [
        "0501V_RC21": (BootLogo.profil0501,
                       "143ed0f940503a4432bf2eff843673d2bd3bbc736545c38610645ff0226765c6",
                       "111807de89d5f90340b67940654e8969325d6829792f1ff75df0fecd42a02e60"),
        "20250714V1": (BootLogo.profil20250714,
                       "0433139a5055d60b687418eaf1cdca1891c82d9599f74ae0e7b8bb413e96e998",
                       "a83d265de772a69aefa04e3a1eea9b1255076dc8a99ce016103f12b8cbd7c8dd"),
    ]

    /// Why a logo cannot be written to this screen, or nil. `mcu`: microcontroller version, nil if not read yet (it is
    /// checked again just before the write).
    func empechement(mcu: String?) -> String? {
        if let mcu, VoieEcriture.pour(mcu) == .aucune {
            return "The logo can be shown but not changed: EdgeBar does not know this Edge's microcontroller version (\(mcu))."
        }
        if !reconnue {
            return "The logo can be shown but not changed: the rest of the image differs from the \(profil.version) version EdgeBar knows."
        }
        return nil
    }

    /// Hash of the DRAWING of the original Corsair logo (landscape block, decoded pixels): recognizes it in a chip
    /// version the app does not know, without containing the logo.
    static let shaDessinCorsair = "6c85c4e1d67e122b736530c9a7fa7edfff03738df9db09f0bf0a131c03bd9eae"

    static func sha(_ d: [UInt8]) -> String { SHA256.hash(data: Data(d)).map { String(format: "%02x", $0) }.joined() }

    /// Checks an image that was read (or supplied) for chip version `version`.
    static func valider(_ lu: [UInt8], version: String) throws -> BaseLocale {
        guard lu.count == taille else { throw Erreur("size \(lu.count) instead of \(taille)") }
        // read from a screen that has the sharp picture fix: the base keeps the original EDID (known version), and a
        // logo write puts the fix back if the screen has it (BootLogoModel.envoyer)
        let img = CorrectifFlou.normaliser(lu, version: version)
        if let k = connues[version] {
            // a backup copy of the Corsair logo written by EdgeBar is not part of the official image; anything else in
            // that free zone is unknown data, and the check below rejects it
            let secours = SecoursLogo.lire(img, profil: k.profil)
            var m = secours != nil ? SecoursLogo.effacer(img, profil: k.profil) : img
            for z in k.profil.zones { for i in z { m[i] = 0 } }
            let corsair = sha(BootLogo.octetsZones(img, k.profil)) == k.shaCorsair
            if sha(m) != k.shaMasque, k.profil.blocs.contains(where: { $0.ancien == true }),
               k.profil.blocs.allSatisfy({ (try? BootLogo.rendu(img, $0)) != nil }) {
                return BaseLocale(image: img, profil: k.profil, corsair: corsair, secours: secours, reconnue: false)
            }
            guard sha(m) == k.shaMasque else { throw Erreur("the image read does not match the official \(version) version (read it again)") }
            return BaseLocale(image: img, profil: k.profil, corsair: corsair, secours: secours)
        }
        // unknown version: the logo blocks are located by their structure. That does not prove the logo is
        // Corsair's (the screen may already hold another logo): only its drawing says so.
        let p: BootLogo.Profil
        do { p = try BootLogo.detecterProfil(img, version: version) } catch {
            throw Erreur("display chip version \(version) is not supported: EdgeBar does not know where it keeps its boot logo. This does not mean that the logo is missing, and nothing was changed in the Edge. (\(error))")
        }
        let dessin = p.blocs.first { $0.deg == 0 }.flatMap { try? BootLogo.rendu(img, $0).0 }
        let corsair = dessin.map { sha($0.flatMap { $0 }) == shaDessinCorsair } ?? false
        return BaseLocale(image: img, profil: p, corsair: corsair)
    }

    // MARK: Local storage (~/Library/Application Support/EdgeBar)

    private struct Meta: Codable { let version: String; let profil: BootLogo.Profil; let corsair: Bool; let sha: String }
    private static var dossier: URL {
        let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/EdgeBar")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private static var fichierImage: URL { dossier.appendingPathComponent("base_puce_affichage.bin") }
    private static var fichierMeta: URL { dossier.appendingPathComponent("base_puce_affichage.json") }

    func enregistrer() throws {
        try Data(image).write(to: Self.fichierImage)
        let m = Meta(version: profil.version, profil: profil, corsair: corsair, sha: Self.sha(image))
        try JSONEncoder().encode(m).write(to: Self.fichierMeta)
    }

    /// Saved base, checked again (file hash, and official hash for a known version).
    static func charger() -> BaseLocale? {
        guard let d = try? Data(contentsOf: fichierImage), let j = try? Data(contentsOf: fichierMeta),
              let m = try? JSONDecoder().decode(Meta.self, from: j) else { return nil }
        let img = [UInt8](d)
        guard sha(img) == m.sha else { return nil }
        if connues[m.version] != nil { return try? valider(img, version: m.version) }
        return BaseLocale(image: img, profil: m.profil, corsair: m.corsair)
    }

    static func oublier() {
        try? FileManager.default.removeItem(at: fichierImage)
        try? FileManager.default.removeItem(at: fichierMeta)
    }
}

// The open-source touch panel firmware shipped with the app. No device access here.
import Foundation

/// Bundled with the app (Contents/Resources, copied by .github/build.sh), verified by hash before any write.
enum FirmwareLibre {
    static let fichier = "touch-firmware-v0.4.bin"
    static let sha = "c6ff7656638f28d976afb5e130e93e6de7c5c0f205c8ab76517ee3a9255d4a91"
    static let version = "v0.4-libre"

    /// The bundled image, or nil if it is missing or does not have the expected hash.
    static func image() -> [UInt8]? {
        guard let u = Bundle.main.url(forResource: fichier, withExtension: nil), let d = try? Data(contentsOf: u) else { return nil }
        let img = [UInt8](d)
        return TouchFlasher.sha256(img) == sha ? img : nil
    }

    /// Firmware that switches to multi-touch when the app asks for it ("Device Mode"): the open-source firmware, and the older -dm.
    static func multipointALaDemande(_ version: String) -> Bool { version.contains("-libre") || version.hasSuffix("-dm") }
}

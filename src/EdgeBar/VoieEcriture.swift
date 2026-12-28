// How EdgeBar may write to the display chip, depending on the Edge's microcontroller. No device access.
//   - V1.00.23_RC19: over the video cable first (only the 4 KB sectors that change), then, if that fails, through the
//     microcontroller, which rewrites the whole image and can repair a black Edge (tried on a real screen).
//   - V1.00.20 (screens never updated): ONLY over the video cable. Its write protocol was never read nor tried, and the
//     microcontroller path starts by erasing everything: it is never used. If the write is cut and the Edge stays black,
//     Corsair's firmware update has to be installed first (the microcontroller's USB bootloader does not need the
//     display chip); not tried from a black screen.
//   - anything else: no write.
import Foundation

enum VoieEcriture: Equatable {
    case complete, cableSeul, aucune

    static let mcuComplet = "V1.00.23_RC19", mcuCableSeul = "V1.00.20"

    /// `mcu`: identity read from the microcontroller ("SM32,01,…,V1.00.20"), or only its version.
    static func pour(_ mcu: String?) -> VoieEcriture {
        switch mcu?.split(separator: ",").last.map({ $0.trimmingCharacters(in: .whitespaces) }) {
        case mcuComplet: return .complete
        case mcuCableSeul: return .cableSeul
        default: return .aucune
        }
    }

    static let avertissement = "**Not tested on this Edge (microcontroller \(mcuCableSeul)).** If the write is cut, the screen may stay black until Corsair's update is installed."
    static let conseil = "**Recommended:** install that update first. You cannot go back to \(mcuCableSeul) afterwards."
    static let nonAverti = "This Edge's microcontroller is on \(mcuCableSeul): nothing was written. Start again, EdgeBar will first show what this version changes."
    static let reparationImpossible = "EdgeBar cannot write its saved copy back while the microcontroller is on \(mcuCableSeul). Unplug it for 10 seconds and plug it back in; if it is still black, EdgeBar's main page offers to repair it with Corsair's firmware update."
}

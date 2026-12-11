// Real I²C link to the display chip's ISP (address 0x4A) over the video cable (DP AUX, private IOAVService API), for the
// sector write (EcritureSecteurs.swift). The same calls as the reader (EdgeLogoReader.swift).
import Foundation
import IOKit

final class LiaisonAV: LiaisonISP {
    private static let ISP: UInt32 = 0x4A
    private let av: CFTypeRef

    /// nil if the XENEON EDGE is not connected as a display (recognized by its EDID).
    init?() {
        guard let s = EdgeAV.service() else { return nil }
        av = s
    }

    func lire(_ r: UInt8) -> UInt8? {
        var b: UInt8 = 0
        return IOAVServiceReadI2C(av, Self.ISP, UInt32(r), &b, 1) == kIOReturnSuccess ? b : nil
    }
    func lireBloc(_ r: UInt8, _ n: Int) -> [UInt8]? {
        var b = [UInt8](repeating: 0, count: n)
        return IOAVServiceReadI2C(av, Self.ISP, UInt32(r), &b, UInt32(n)) == kIOReturnSuccess ? b : nil
    }
    func ecrire(_ r: UInt8, _ v: UInt8) -> Bool {
        var b = v
        return IOAVServiceWriteI2C(av, Self.ISP, UInt32(r), &b, 1) == kIOReturnSuccess
    }
    func ecrireBloc(_ r: UInt8, _ d: [UInt8]) -> Bool {
        var b = d
        return IOAVServiceWriteI2C(av, Self.ISP, UInt32(r), &b, UInt32(d.count)) == kIOReturnSuccess
    }
    func pause(_ secondes: Double) {
        if secondes > 0 { usleep(useconds_t(secondes * 1_000_000)) }
    }
}

// DDC/CI (Apple Silicon, private IOAVService API, see EdgeAV.swift) — talks to the Realtek chip of the XENEON EDGE.
import Foundation
import IOKit

enum DDC {
    static let queue = DispatchQueue(label: "ddc")   // one I2C access at a time

    /// DDC service of the XENEON EDGE, and of it alone: each external display is identified by its EDID
    /// (manufacturer CRX = 0x0E58, product 0x00ED). With another external display connected, nothing is sent to
    /// it; if the EDID cannot be read, nothing is sent at all.
    /// Nothing while the logo is being written (EdgeFlasher) or read (EdgeLogoReader): the chip is then in ISP mode.
    static func service() -> CFTypeRef? { EdgeFlasher.ecritureEnCours || EdgeLogoReader.lectureEnCours ? nil : EdgeAV.service() }

    static func send(_ av: CFTypeRef, _ payload: [UInt8]) {
        var p: [UInt8] = [0x80 | UInt8(payload.count)] + payload
        p.append(p.reduce(0x6E ^ 0x51) { $0 ^ $1 })
        for _ in 0..<2 { usleep(10_000); _ = IOAVServiceWriteI2C(av, 0x37, 0x51, &p, UInt32(p.count)) }
    }

    /// Raw value (current, max), or nil if the display does not respond.
    static func getRaw(_ code: UInt8) -> (cur: Int, max: Int)? {
        guard let av = service() else { return nil }
        for attempt in 0..<6 {
            if attempt > 0 { usleep(150_000) }   // the display does not always respond right after a write
            send(av, [0x01, code])
            usleep(50_000)
            var r = [UInt8](repeating: 0, count: 12)
            guard IOAVServiceReadI2C(av, 0x37, 0x51, &r, 12) == kIOReturnSuccess,
                  r[2] == 0x02, r[3] == 0, r[4] == code else { continue }
            return (Int(r[8]) << 8 | Int(r[9]), Int(r[6]) << 8 | Int(r[7]))
        }
        return nil
    }

    /// Value read on 0–max (0–255 for R/G/B), converted to %.
    static func getPercent(_ code: UInt8) -> Int? {
        guard let v = getRaw(code), v.max > 0 else { return nil }
        return Int((Double(v.cur) * 100 / Double(v.max)).rounded())
    }

    /// Write. For R/G/B, brightness and contrast, the Realtek chip expects % (0–100);
    /// for color mode, sharpness and language, the raw value.
    static func set(_ code: UInt8, _ value: Int) {
        guard let av = service() else { return }
        send(av, [0x03, code, 0, UInt8(clamping: value)])
    }
}

// Real link to the Edge for the Corsair update (MajCorsair.swift): which device to talk to, which frames may go to it,
// which reports are kept. Without IOKit: the USB access itself is a TransportHID (TransportIOKit.swift), so
// that all of this is tested with made-up devices.
import Foundation

/// One connection of the Edge's microcontroller.
struct AppareilHID: Equatable { let id: UInt64; let mode: MajCorsair.Mode }

/// The HID devices of the Edge's microcontroller, as macOS sees them.
protocol TransportHID: AnyObject {
    typealias Appareil = AppareilHID
    var heure: TimeInterval { get }
    /// `id` is new each time the device connects.
    func appareils() -> [Appareil]
    func envoyer(_ rapport: [UInt8], a id: UInt64) -> Bool
    /// Lets events in for at most `duree` seconds; may come back earlier.
    func pomper(_ duree: TimeInterval)
    var reception: ((UInt64, [UInt8]) -> Void)? { get set }
}

final class LiaisonUSB: LiaisonMaj {
    /// A device that has just connected is left alone for this long (its first replies can be lost).
    static let stabilite: TimeInterval = 1
    /// The only commands that may be sent in each mode. In normal mode: 09 and 0D read the versions, 0B goes to the
    /// bootloader, 20 and 21 write the display chip. On the bootloader: 0C only.
    static let permises: [MajCorsair.Mode: Set<UInt8>] = [.normal: [0x09, 0x0D, 0x0B, 0x20, 0x21], .chargeur: [0x0C]]

    private let t: TransportHID
    /// The connection in use. Frames go to it only: after a reconnection, nothing is sent until `attendre` or `versions`
    /// has seen the new one.
    private var cible: AppareilHID?
    private var vu: (id: UInt64, depuis: TimeInterval)?
    private var file: [[UInt8]] = []

    init(transport: TransportHID) {
        t = transport
        t.reception = { [weak self] id, r in
            guard let self, id == self.cible?.id, r.count == 64, r[0] == 0x01, self.file.count < 256 else { return }
            self.file.append(r)
        }
    }

    var heure: TimeInterval { t.heure }

    /// The Edge, if it is alone and settled. Two Edges: neither (no telling which one to write).
    private func present() -> AppareilHID? {
        let a = t.appareils()
        guard a.count == 1, let d = a.first else { vu = nil; return nil }
        if vu?.id != d.id { vu = (d.id, t.heure) }
        return t.heure - vu!.depuis >= Self.stabilite ? d : nil
    }

    private func viser(_ d: AppareilHID) { if d != cible { cible = d; file = [] } }

    func attendre(_ mode: MajCorsair.Mode, _ delai: TimeInterval) -> Bool {
        // even with no delay, a device already there is given the time to settle
        let fin = t.heure + max(delai, Self.stabilite + 0.5)
        while true {
            if let d = present(), d.mode == mode { viser(d); return true }
            if delai == 0, !t.appareils().contains(where: { $0.mode == mode }) { return false }
            guard t.heure < fin else { return false }
            t.pomper(min(0.1, fin - t.heure))
        }
    }

    func envoyer(_ r: [UInt8]) -> Bool {
        guard r.count == 64, r[0] == 0x01, let c = cible, t.appareils() == [c],
              Self.permises[c.mode]?.contains(r[1]) == true else { return false }
        return t.envoyer(r, a: c.id)
    }

    func recevoir(_ delai: TimeInterval) -> [UInt8]? {
        let fin = t.heure + delai
        while file.isEmpty, t.heure < fin { t.pomper(fin - t.heure) }
        return file.isEmpty ? nil : file.removeFirst()
    }

    /// Never called while the display chip is being written: the microcontroller would take the questions for data.
    func versions() -> (affichage: String?, mcu: String?) {
        guard attendre(.normal, 0) else { return (nil, nil) }
        file = []
        let a = demander(0x09)
        let m = demander(0x0D)
        // the identity comes in several parts: let the others go by
        let fin = t.heure + 0.3
        while let _ = recevoir(max(0, fin - t.heure)) {}
        return (a, m?.split(separator: ",").last.map(String.init))
    }

    /// Text of the reply to a read command: length in byte 5, text from byte 6. Other reports (rotation…) are dropped.
    private func demander(_ cmd: UInt8) -> String? {
        guard envoyer(MajCorsair.trame([0x01, cmd])) else { return nil }
        let fin = t.heure + 1
        while let r = recevoir(max(0, fin - t.heure)) {
            guard r[1] == cmd, cmd != 0x0D || r[4] == 0 else { continue }   // identity: the version is in part 0
            let s = String(decoding: r[6..<min(64, 6 + Int(r[5]))].filter { (32...126).contains($0) }, as: UTF8.self)
            return s.isEmpty ? nil : s
        }
        return nil
    }
}

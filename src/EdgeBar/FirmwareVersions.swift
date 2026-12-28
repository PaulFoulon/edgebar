// Firmware versions of the Edge, read live (queries with NO side effects):
//   - display chip (0x09) and microcontroller (0x0D, part 0) over the Corsair channel (EdgeFlasher.lireVersions);
//   - WCH touch panel (27C0:0859, vendor interface 0xFF0A): 51 FB 02 → reply 50 + 20 bytes of text.
// Nothing is read while the logo is being written or read (the chip or the microcontroller is busy then).
import Foundation
import IOKit.hid

struct FirmwareVersions: Equatable {
    var affichage: String?
    var microcontroleur: String?
    var dalle: String?
    /// All three versions were read.
    var complet: Bool { affichage != nil && microcontroleur != nil && dalle != nil }

    /// Reads on a dedicated thread; `fini` is always called on the main thread, with nil when nothing could be read
    /// because the screen is busy (logo or touch panel write, image read).
    static func lire(_ fini: @escaping (FirmwareVersions?) -> Void) {
        guard !EdgeFlasher.ecritureEnCours, !EdgeLogoReader.lectureEnCours, !DalleModel.ecritureEnCours else {
            DispatchQueue.main.async { fini(nil) }
            return
        }
        Thread {
            var v = FirmwareVersions()
            let f = EdgeFlasher()
            let fin = Date().addingTimeInterval(2)
            while !f.present && Date() < fin { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
            if f.present {
                let r = f.lireVersions()
                v.affichage = r.affichage
                // e.g. "SM32,01,…,V1.00.23_RC19" → "V1.00.23_RC19"
                v.microcontroleur = r.mcu.map { $0.split(separator: ",").last.map(String.init) ?? $0 }
            }
            v.dalle = lireDalle()
            DispatchQueue.main.async { fini(v) }
        }.start()
    }

    private static func lireDalle() -> String? {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(m, [kIOHIDVendorIDKey: 0x27C0, kIOHIDProductIDKey: 0x0859,
                                          kIOHIDPrimaryUsagePageKey: 0xFF0A] as CFDictionary)
        final class Boite { var reponse: [UInt8] = [] }
        let boite = Boite()
        let ctx = Unmanaged.passRetained(boite).toOpaque()
        defer { Unmanaged<Boite>.fromOpaque(ctx).release(); IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone)) }
        IOHIDManagerRegisterInputReportCallback(m, { ctx, _, _, _, _, r, len in
            guard let ctx, len > 0, r[0] == 0x50 else { return }
            Unmanaged<Boite>.fromOpaque(ctx).takeUnretainedValue().reponse = Array(UnsafeBufferPointer(start: r, count: len))
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
        let attente = Date().addingTimeInterval(1)
        var dev: IOHIDDevice?
        while dev == nil && Date() < attente {
            dev = (IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>)?.first
            if dev == nil { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        }
        guard let dev else { return nil }
        var out = [UInt8](repeating: 0, count: 64)
        out[0] = 0x51; out[1] = 0xFB; out[2] = 0x02          // "version": query with no side effects
        guard IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0x51, &out, out.count) == kIOReturnSuccess else { return nil }
        let fin = Date().addingTimeInterval(1.5)
        while boite.reponse.isEmpty && Date() < fin { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        guard !boite.reponse.isEmpty else { return nil }
        return TouchFlasher.texteVersion(boite.reponse.dropFirst(1).prefix(20))   // some versions are padded with spaces
    }
}

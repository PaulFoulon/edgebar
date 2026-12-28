// USB access for the Corsair update (LiaisonUSB.swift). `activee` false would lock it: no TransportIOKit could be
// created and the "Corsair firmware" window would offer no installation. Tried on one real Edge on 28 Dec 2026: display chip
// from 20250714V1, microcontroller V1.00.23 written again; never yet on a microcontroller V1.00.20. Agreement, mains power, sleep, touch and
// the rest of the app: ProtectionsMaj.swift and MilieuApp.swift.
// Created, used and released on ONE thread: the reports arrive on its run loop.
import Foundation
import IOKit.hid

final class TransportIOKit: TransportHID {
    static var activee: Bool { true }

    var reception: ((UInt64, [UInt8]) -> Void)?
    private let manager: IOHIDManager
    private let boucle: CFRunLoop

    init() throws {
        guard Self.activee else { throw MajCorsair.Erreur("Installing Corsair's firmware is not available yet.") }
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        boucle = CFRunLoopGetCurrent()
        // Both modes use report 1, 63 bytes each way. The bootloader's page is Generic Desktop, usage 0 (read in its
        // descriptor): it is recognized by its identity alone.
        IOHIDManagerSetDeviceMatchingMultiple(manager, [
            [kIOHIDVendorIDKey: 0x1B1C, kIOHIDProductIDKey: 0x1D0D, kIOHIDPrimaryUsagePageKey: 0xFF1B],
            [kIOHIDVendorIDKey: 0x1B1C, kIOHIDProductIDKey: 0x1FFF],
        ] as CFArray)
        IOHIDManagerRegisterInputReportCallback(manager, { ctx, _, emetteur, _, _, r, n in
            guard let ctx, let emetteur else { return }
            let moi = Unmanaged<TransportIOKit>.fromOpaque(ctx).takeUnretainedValue()
            let d = Unmanaged<IOHIDDevice>.fromOpaque(emetteur).takeUnretainedValue()
            guard let id = TransportIOKit.identifiant(d) else { return }
            moi.reception?(id, Array(UnsafeBufferPointer(start: r, count: n)))
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerScheduleWithRunLoop(manager, boucle, CFRunLoopMode.defaultMode.rawValue)
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {   // deinit closes it
            throw MajCorsair.Erreur("macOS refused access to the Edge.")
        }
    }

    private func fermer() {
        IOHIDManagerRegisterInputReportCallback(manager, nil, nil)
        IOHIDManagerUnscheduleFromRunLoop(manager, boucle, CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    deinit { fermer() }

    /// Identifier of this connection: macOS gives a new one each time the device connects.
    private static func identifiant(_ d: IOHIDDevice) -> UInt64? {
        var id: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(d), &id) == KERN_SUCCESS ? id : nil
    }

    private func liste() -> [(appareil: Appareil, hid: IOHIDDevice)] {
        ((IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []).compactMap { d in
            guard let id = Self.identifiant(d), let pid = IOHIDDeviceGetProperty(d, kIOHIDProductIDKey as CFString) as? Int else { return nil }
            return (Appareil(id: id, mode: pid == 0x1FFF ? .chargeur : .normal), d)
        }
    }

    var heure: TimeInterval { ProcessInfo.processInfo.systemUptime }
    func appareils() -> [Appareil] { liste().map(\.appareil) }

    func envoyer(_ rapport: [UInt8], a id: UInt64) -> Bool {
        guard let d = liste().first(where: { $0.appareil.id == id })?.hid else { return false }
        return IOHIDDeviceSetReport(d, kIOHIDReportTypeOutput, 1, rapport, rapport.count) == kIOReturnSuccess
    }

    func pomper(_ duree: TimeInterval) {
        // .finished: nothing to listen to on this run loop, do not spin
        if CFRunLoopRunInMode(.defaultMode, max(0, duree), true) == .finished { Thread.sleep(forTimeInterval: min(0.05, max(0, duree))) }
    }
}

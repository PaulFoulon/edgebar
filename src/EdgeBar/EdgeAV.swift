// I²C access (DDC/CI, Realtek ISP) to the XENEON EDGE over the video cable — Apple Silicon, private IOAVService API.
// Used by the app (DDC.swift) and by command-line tools.
//
// The display is identified by its EDID, not as "the first external display": with another external display
// connected, no command must ever go to it (factory reset, ISP mode…).
import Foundation
import IOKit

@_silgen_name("IOAVServiceCreateWithService")
func IOAVServiceCreateWithService(_ a: CFAllocator?, _ s: io_service_t) -> Unmanaged<CFTypeRef>?
@_silgen_name("IOAVServiceReadI2C")
func IOAVServiceReadI2C(_ s: CFTypeRef, _ chip: UInt32, _ off: UInt32, _ buf: UnsafeMutableRawPointer, _ len: UInt32) -> IOReturn
@_silgen_name("IOAVServiceWriteI2C")
func IOAVServiceWriteI2C(_ s: CFTypeRef, _ chip: UInt32, _ addr: UInt32, _ buf: UnsafeMutableRawPointer, _ len: UInt32) -> IOReturn

enum EdgeAV {
    /// EDID of the XENEON EDGE (bytes 8–11, read back from the display): manufacturer "CRX" (0E 58), then product code
    /// 00 ED (little-endian, i.e. 0xED00 = 60672, the "ProductID" macOS shows in ioreg).
    static let edidID: [UInt8] = [0x0E, 0x58, 0x00, 0xED]

    /// IOAVServiceCopyEDID (private), looked up by name: if it disappears in some macOS version,
    /// the display is no longer recognized and nothing is sent (rather than sending blindly).
    private typealias CopyEDID = @convention(c) (CFTypeRef, UnsafeMutablePointer<Unmanaged<CFData>?>) -> IOReturn
    private static let copyEDID = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOAVServiceCopyEDID")
        .map { unsafeBitCast($0, to: CopyEDID.self) }

    static func edid(_ av: CFTypeRef) -> Data? {
        guard let copyEDID else { return nil }
        var d: Unmanaged<CFData>?
        guard copyEDID(av, &d) == kIOReturnSuccess, let data = d?.takeRetainedValue() else { return nil }
        return data as Data
    }

    static func isEdge(_ av: CFTypeRef) -> Bool {
        guard let e = edid(av), e.count >= 12 else { return false }
        return Array(e[8..<12]) == edidID
    }

    /// I²C service of the XENEON EDGE, or nil if it is not connected (or not recognized).
    static func service() -> CFTypeRef? {
        var it = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            let loc = IORegistryEntryCreateCFProperty(s, "Location" as CFString, nil, 0)?.takeRetainedValue() as? String
            guard loc == "External", let av = IOAVServiceCreateWithService(nil, s)?.takeRetainedValue() else { continue }
            if isEdge(av) { return av }
        }
        return nil
    }
}

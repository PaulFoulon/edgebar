// Corsair channel + automatic rotation: the XENEON EDGE reports its position (accelerometer) on its Corsair
// USB channel — spontaneously on each movement, and on request (when connected) — and the Mac rotates
// the image accordingly. The same channel sets iCUE's official "Brightness".
import AppKit
import IOKit.hid

/// Physical position reported by the display → image rotation on the Mac (degrees).
/// Message received: 01 11 00 00 00 02 00 XX — XX = 00 normal, 01 quarter turn clockwise,
/// 02 upside down, 03 quarter turn counterclockwise.
let orientationToDegrees: [UInt8: Int32] = [0: 0, 1: 90, 2: 180, 3: 270]

/// Corsair USB channel of the display (1B1C:1D0D, page 0xFF1B, 64-byte report #1).
/// Frame: [0x01][cmd][00 00 00 00][data…] — commands documented by the Linux EdgeLine project
/// and verified on this display:
///   0x11 angle (also sent spontaneously on each position change)
///   0x0E read settings (byte 6 = iCUE Brightness)
///   0x0F 02 02 v set iCUE Brightness (0–100)
final class CorsairLink {
    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private var pending: DispatchWorkItem?
    private var waiters: [UInt8: ([UInt8]) -> Void] = [:]
    /// Called (on the main thread) when the position is stable.
    var onChange: ((UInt8) -> Void)?
    private(set) var last: UInt8?

    init() {
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDVendorIDKey: 0x1B1C, kIOHIDProductIDKey: 0x1D0D, kIOHIDPrimaryUsagePageKey: 0xFF1B,
        ] as CFDictionary)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputReportCallback(manager, { ctx, _, _, _, _, r, len in
            guard let ctx, len >= 8, r[0] == 0x01 else { return }
            Unmanaged<CorsairLink>.fromOpaque(ctx).takeUnretainedValue().handle(Array(UnsafeBufferPointer(start: r, count: len)))
        }, ctx)
        // Display connected (or app launched): ask it for its current position.
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, _ in
            guard let ctx else { return }
            let me = Unmanaged<CorsairLink>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { me.requestOrientation() }
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    private func handle(_ r: [UInt8]) {
        if r[1] == 0x11, r[5] == 0x02, r[7] <= 3 { received(r[7]) }
        if let w = waiters.removeValue(forKey: r[1]) { w(r) }
    }

    @discardableResult
    private func send(_ cmd: UInt8, _ payload: [UInt8] = []) -> Bool {
        // while the logo is being written, the microcontroller would take any frame as a piece of the image
        guard !EdgeFlasher.ecritureEnCours, !EdgeLogoReader.lectureEnCours else { return false }
        guard let dev = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>)?.first else { return false }
        var out = [UInt8](repeating: 0, count: 64)
        out[0] = 0x01; out[1] = cmd
        for (i, b) in payload.enumerated() where 6 + i < 64 { out[6 + i] = b }
        return IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 1, &out, out.count) == kIOReturnSuccess
    }

    func requestOrientation() { send(0x11) }

    /// Reads iCUE Brightness (0–100); nil if the display does not respond within a second.
    /// Several reads may overlap (panel reopened quickly): each one gets an answer, exactly
    /// once, and the timeout of an older read never removes the wait of a newer one.
    func readBrightness(_ done: @escaping (Int?) -> Void) {
        brightnessCallbacks.append(done)
        guard brightnessCallbacks.count == 1 else { return }   // a request is already in progress: its answer will be used
        brightnessBatch += 1
        let batch = brightnessBatch
        waiters[0x0E] = { [weak self] r in self?.finishBrightness(r.count > 6 ? Int(r[6]) : nil) }
        guard send(0x0E) else { finishBrightness(nil); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            // Timeout for THIS batch only (a newer batch has its own timeout).
            guard let self, batch == self.brightnessBatch, !self.brightnessCallbacks.isEmpty else { return }
            self.finishBrightness(nil)
        }
    }

    private var brightnessCallbacks: [(Int?) -> Void] = []
    private var brightnessBatch = 0

    private func finishBrightness(_ v: Int?) {
        waiters[0x0E] = nil
        let cbs = brightnessCallbacks
        brightnessCallbacks = []
        cbs.forEach { $0(v) }
    }

    func setBrightness(_ v: Int) { send(0x0F, [0x02, 0x02, UInt8(clamping: min(max(v, 0), 100))]) }

    /// Full-screen test pattern, drawn by the display itself (command 0x0F 05 00 n, `TestMode` in the
    /// Corsair library): 0 exit, 1 auto cycle, 2 red, 3 green, 4 blue, 5 white, 6 black.
    func testPattern(_ n: UInt8) { send(0x0F, [0x05, 0x00, min(n, 6)]) }

    /// While rotating, the sensor sends a few transitional values:
    /// act only if the position stays the same for 1.2 s. Each rotation makes macOS reposition
    /// the windows: a spurious rotation mid-movement would move them twice.
    private func received(_ v: UInt8) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.last = v
            self?.onChange?(v)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }
}

/// Image rotation through the private macOS framework behind the Displays settings
/// (same function as System Settings → Displays → Rotation).
enum DisplayRotation {
    /// A single manager, created when first needed then reused: recreating one on every
    /// read can interfere with an ongoing display reconfiguration.
    private static let manager: NSObject? = {
        guard dlopen("/System/Library/PrivateFrameworks/MonitorPanel.framework/MonitorPanel", RTLD_NOW) != nil,
              let cls = NSClassFromString("MPDisplayMgr") as? NSObject.Type else { return nil }
        return cls.init()
    }()

    /// Edge identifier for the public CoreGraphics functions.
    private static var edgeID: CGDirectDisplayID? {
        NSScreen.screens.first { $0.localizedName.contains("XENEON EDGE") }?
            .deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    /// Current angle, read with the public CGDisplayRotation function.
    static var current: Int? { edgeID.map { Int(CGDisplayRotation($0)) } }

    static func set(_ degrees: Int32) {
        guard let id = edgeID, current != Int(degrees),
              let displays = manager?.value(forKey: "displays") as? [NSObject],
              let d = displays.first(where: { ($0.value(forKey: "displayID") as? Int).map(CGDirectDisplayID.init) == id }) else { return }
        let sel = NSSelectorFromString("setOrientation:")
        guard d.responds(to: sel) else { return }
        typealias SetOrientation = @convention(c) (AnyObject, Selector, Int32) -> Void
        unsafeBitCast(d.method(for: sel), to: SetOrientation.self)(d, sel, degrees)
    }
}

// Touch on the Edge: without a driver, the touch panel (WCH 27C0:0859) presents itself to macOS as an
// absolute-position mouse (a single point), which macOS applies to the MAIN display. The app seizes this mouse interface
// (macOS no longer moves the cursor) and replays each touch at the right spot on the Edge,
// taking its rotation into account. Nothing is sent to the touch panel.
//
// Patched firmware (multi-touch): the touch panel no longer sends mouse report
// #7 but multi-touch report #13, on its digitizer interface (0x0D/0x04). The app seizes both
// interfaces; one finger keeps exactly the behavior below, two fingers scroll or right click
// (logic in Multitouch.swift).
//
// "-dm" firmware (v2.0.25-dm): the touch panel starts as a mouse on Mac and switches to multi-touch on the standard HID
// "Device Mode" request (feature report #33: [33, mode, 0], mode 2 = multi-touch, 0 = mouse).
// The app sends 2 when touch starts and each time the touch panel is (re)connected, 0 when stopping and on quit:
// without the app, the touch panel goes back to a one-finger mouse. Other firmwares ignore this request.
import AppKit
import IOKit.hid

final class TouchRedirector {
    // Ranges of the touch panel's mouse interface (HID descriptor, report #7)
    private let maxX = 16383.0, maxY = 9599.0

    private var manager: IOHIDManager?
    private let gestures = MultitouchGestures()
    private var scrollRest = CGPoint.zero   // pixel fractions carried over from one scroll to the next
    private var quitObserver: NSObjectProtocol?
    // Zoom: if the window under the fingers must first become active, the start of the zoom waits a little and
    // the changes made while waiting are accumulated (see zoom(_:_:at:)).
    private var zoomGeneration = 0, zoomReady = true, zoomOpen = false, zoomEndPending = false
    private var zoomPending = 0.0, zoomLastPoint = CGPoint.zero

    /// A single contact point (the touch panel stays in mouse mode on Mac):
    /// - short tap → click (double/triple if close together)
    /// - long press without moving → right click
    /// - drag → drag
    private enum State { case idle, pending(start: CGPoint), dragging, longPressed }
    private var state = State.idle
    private let longPressDelay = 0.6         // s
    private let moveThreshold: CGFloat = 10  // px before treating it as a drag
    private var longPressTimer: DispatchWorkItem?
    private var lastPoint = CGPoint.zero
    private var lastUp = Date.distantPast
    private var lastUpPoint = CGPoint.zero
    private var clickCount: Int64 = 1

    var isRunning: Bool { manager != nil }

    /// Multi-touch requested from the touch panel ("-dm" firmware): mode 2; otherwise mode 0 (one-finger mouse).
    var multipoint = true

    func setMultipoint(_ on: Bool) {
        multipoint = on
        guard let m = manager else { return }
        for d in (IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>) ?? [] { Self.setDeviceMode(d, on ? 2 : 0) }
    }

    /// Is the app allowed to generate clicks (System Settings → Privacy & Security → Accessibility)?
    static var hasAccessibility: Bool { AXIsProcessTrusted() }

    /// Shows the macOS permission prompt (the user decides).
    static func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func start() {
        guard manager == nil else { return }
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        // Mouse interface (report #7, stock firmware) and digitizer interface (report #13, patched firmware)
        IOHIDManagerSetDeviceMatchingMultiple(m, [
            [kIOHIDVendorIDKey: 0x27C0, kIOHIDProductIDKey: 0x0859, kIOHIDPrimaryUsagePageKey: 0x01, kIOHIDPrimaryUsageKey: 0x02],
            [kIOHIDVendorIDKey: 0x27C0, kIOHIDProductIDKey: 0x0859, kIOHIDPrimaryUsagePageKey: 0x0D, kIOHIDPrimaryUsageKey: 0x04],
        ] as CFArray)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputReportCallback(m, { ctx, _, _, _, _, r, len in
            guard let ctx, len >= 6 else { return }
            let me = Unmanaged<TouchRedirector>.fromOpaque(ctx).takeUnretainedValue()
            if r[0] == 7 {
                let x = Int(r[2]) | Int(r[3]) << 8, y = Int(r[4]) | Int(r[5]) << 8
                me.handle(pressed: r[1] & 1 == 1, x: x, y: y)
            } else if let contacts = MultitouchReport.decode(r, count: len) {
                me.handleMultitouch(contacts)
            }
        }, ctx)
        // Touch panel (re)connected: request multi-touch mode ("-dm" firmware; ignored by others).
        IOHIDManagerRegisterDeviceMatchingCallback(m, { ctx, _, _, device in
            guard let ctx else { return }
            let me = Unmanaged<TouchRedirector>.fromOpaque(ctx).takeUnretainedValue()
            TouchRedirector.setDeviceMode(device, me.multipoint ? 2 : 0)
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        // Exclusive seize: macOS stops moving the cursor on the main display.
        // A failure (touch panel held by another program…) is logged instead of going unnoticed.
        let open = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
        if open != kIOReturnSuccess { NSLog("EdgeBar: touch panel seize refused → 0x%08x", open) }
        manager = m
        // When quitting the app: the touch panel goes back to mouse mode ("-dm" firmware).
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                              object: nil, queue: .main) { [weak self] _ in self?.stop() }
    }

    func stop() {
        guard let m = manager else { return }
        longPressTimer?.cancel()
        if case .dragging = state { post(.leftMouseUp, at: lastPoint) }
        state = .idle
        gestures.reset()
        // "-dm" firmware: back to mouse mode, so the touch panel stays usable without the app.
        for d in (IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>) ?? [] { Self.setDeviceMode(d, 0) }
        if let o = quitObserver { NotificationCenter.default.removeObserver(o); quitObserver = nil }
        IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone))   // hands the touch panel back to macOS
        manager = nil
    }

    // MARK: - Touch panel position → point on the Edge

    private func edgeID() -> CGDirectDisplayID? {
        NSScreen.screens.first { $0.localizedName.contains("XENEON EDGE") }?
            .deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    /// (u, v) in [0, 1] = position on the touch panel in its native orientation (landscape, u to the right,
    /// v downward). The image rotation (0/90/180/270°, clockwise) tells how the touch panel is rotated.
    private func point(u: Double, v: Double) -> CGPoint? {
        guard let id = edgeID() else { return nil }
        let b = CGDisplayBounds(id)
        let (lx, ly): (Double, Double)
        switch Int(CGDisplayRotation(id)) {
        case 90:  (lx, ly) = (1 - v, u)
        case 180: (lx, ly) = (1 - u, 1 - v)
        case 270: (lx, ly) = (v, 1 - u)
        default:  (lx, ly) = (u, v)
        }
        // Stays inside the Edge (the exact right/bottom edge belongs to the neighboring display). "Dock at the bottom of
        // the Mac" option: never in the bottom strip, where a touch would summon the Dock on the Edge (DockPont.swift).
        // "Hide the menu bar on the Edge": never on its top row, where a touch would bring the hidden bar back (BarreEdge.swift).
        let basMax = DockPont.actif ? b.height - DockPont.bandeBas - 1 : b.height - 1
        let hautMin: Double = BarreEdge.actif ? 1 : 0
        return CGPoint(x: b.minX + min(lx * b.width, b.width - 1), y: b.minY + min(max(ly * b.height, hautMin), basMax))
    }

    // MARK: - Mouse events

    private func handle(pressed: Bool, x: Int, y: Int) {
        if NexusWorld.shared.doigts(pressed ? [(0, Double(x) / maxX, Double(y) / maxY)] : []) { return }   // to the game
        guard let p = point(u: Double(x) / maxX, v: Double(y) / maxY) else { return }
        defer { lastPoint = p }
        switch (pressed, state) {
        case (true, .idle):
            // Wait to know whether it is a tap, a long press or a drag.
            state = .pending(start: p)
            post(.mouseMoved, at: p)
            let work = DispatchWorkItem { [weak self] in self?.longPress() }
            longPressTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + longPressDelay, execute: work)
        case (true, .pending(let start)):
            if hypot(p.x - start.x, p.y - start.y) > moveThreshold {   // becomes a drag
                longPressTimer?.cancel()
                clickCount = 1
                post(.leftMouseDown, at: start)
                post(.leftMouseDragged, at: p)
                state = .dragging
            }
        case (true, .dragging):
            if p != lastPoint { post(.leftMouseDragged, at: p) }
        case (false, .pending(let start)):                            // short tap = click
            longPressTimer?.cancel()
            let near = hypot(start.x - lastUpPoint.x, start.y - lastUpPoint.y) < 12
            clickCount = (Date().timeIntervalSince(lastUp) < NSEvent.doubleClickInterval && near) ? min(clickCount + 1, 3) : 1
            post(.leftMouseDown, at: start)
            post(.leftMouseUp, at: start)
            lastUp = Date(); lastUpPoint = start
            state = .idle
        case (false, .dragging):
            post(.leftMouseUp, at: p)
            lastUp = Date(); lastUpPoint = p
            state = .idle
        case (false, .longPressed):
            state = .idle
        default:
            break
        }
    }

    // MARK: - Device Mode ("-dm" firmware)

    /// Sends "Device Mode" (feature report #33) to the touch panel's digitizer interface; no effect on the
    /// other interfaces. Returns the IOKit code (logged).
    @discardableResult
    static func setDeviceMode(_ device: IOHIDDevice, _ mode: UInt8) -> IOReturn? {
        guard (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? Int) == 0x0D else { return nil }
        var report: [UInt8] = [33, mode, 0]
        let r = IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, 33, &report, report.count)
        NSLog("EdgeBar: Device Mode %d → 0x%08x", mode, r)
        return r
    }

    // MARK: - Multi-touch (patched firmware)

    private func handleMultitouch(_ contacts: [TouchContact]) {
        // Nexus World running: the fingers go to the game, not to the pointer
        if NexusWorld.shared.doigts(contacts.filter { $0.down }.map { ($0.id, Double($0.x) / maxX, Double($0.y) / maxY) }) { return }
        for action in gestures.feed(contacts, time: ProcessInfo.processInfo.systemUptime) {
            switch action {
            case .single(let pressed, let x, let y):
                handle(pressed: pressed, x: x, y: y)
            case .cancelSingle:
                // A 2nd finger arrives: the ongoing one-finger gesture is cleanly cancelled.
                longPressTimer?.cancel()
                if case .dragging = state { post(.leftMouseUp, at: lastPoint) }
                state = .idle
                scrollRest = .zero
            case .scroll(let fx, let fy, let tx, let ty):
                guard let a = point(u: Double(fx) / maxX, v: Double(fy) / maxY),
                      let b = point(u: Double(tx) / maxX, v: Double(ty) / maxY) else { break }
                post(.mouseMoved, at: b)   // scrolling goes to the window under the fingers
                scroll(dx: b.x - a.x, dy: b.y - a.y)
            case .magnify(let phase, let amount, let x, let y):
                guard let p = point(u: Double(x) / maxX, v: Double(y) / maxY) else { break }
                zoom(phase, amount, at: p)
            case .secondaryClick(let x, let y):
                guard let p = point(u: Double(x) / maxX, v: Double(y) / maxY) else { break }
                clickCount = 1
                post(.rightMouseDown, at: p, button: .right)
                post(.rightMouseUp, at: p, button: .right)
                lastUp = .distantPast
            }
        }
    }

    /// "Natural" scrolling: the content follows the fingers, as on a touch screen.
    private func scroll(dx: CGFloat, dy: CGFloat) {
        let x = dx + scrollRest.x, y = dy + scrollRest.y
        let ix = Int32(x.rounded(.towardZero)), iy = Int32(y.rounded(.towardZero))
        scrollRest = CGPoint(x: x - CGFloat(ix), y: y - CGFloat(iy))
        guard ix != 0 || iy != 0,
              let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: iy, wheel2: ix, wheel3: 0) else { return }
        e.post(tap: .cghidEventTap)
    }

    // "Trackpad pinch" zoom: CoreGraphics gesture event (type 29). Its fields are not public;
    // recipe verified by capturing real trackpad events: 55 = event type,
    // 110 = HID type (8 = zoom), 113 = relative change, 132 = phase (1 began, 2 changed, 4 ended).
    // The functions are looked up by name so these field numbers can be passed.
    private typealias SetInt = @convention(c) (CGEvent, UInt32, Int64) -> Void
    private typealias SetDouble = @convention(c) (CGEvent, UInt32, Double) -> Void
    private static let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
    private static let setInt = dlsym(rtldDefault, "CGEventSetIntegerValueField").map { unsafeBitCast($0, to: SetInt.self) }
    private static let setDouble = dlsym(rtldDefault, "CGEventSetDoubleValueField").map { unsafeBitCast($0, to: SetDouble.self) }

    /// macOS only delivers a simulated zoom to the ACTIVE window, and only if the pointer is over it
    /// (verified by testing). At the start of the pinch: pointer under the fingers and, if needed, window
    /// made active through Accessibility (without a click), then a 0.15 s wait before sending the zoom.
    private func zoom(_ phase: MultitouchGestures.Phase, _ amount: Double, at p: CGPoint) {
        zoomLastPoint = p
        switch phase {
        case .began:
            zoomGeneration += 1
            zoomOpen = false; zoomEndPending = false; zoomPending = 0
            post(.mouseMoved, at: p)
            if Self.focusWindow(at: p) {
                zoomReady = false
                let gen = zoomGeneration
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    guard let self, gen == self.zoomGeneration else { return }
                    self.zoomReady = true
                    self.magnify(.began, 0, at: p); self.zoomOpen = true
                    if self.zoomPending != 0 { self.magnify(.changed, self.zoomPending, at: self.zoomLastPoint); self.zoomPending = 0 }
                    if self.zoomEndPending { self.magnify(.ended, 0, at: self.zoomLastPoint); self.zoomOpen = false; self.zoomEndPending = false }
                }
            } else {
                zoomReady = true
                magnify(.began, 0, at: p); zoomOpen = true
            }
        case .changed:
            if zoomReady { magnify(.changed, amount, at: p) } else { zoomPending = (1 + zoomPending) * (1 + amount) - 1 }
        case .ended:
            if !zoomReady { zoomEndPending = true } else if zoomOpen { magnify(.ended, 0, at: p); zoomOpen = false }
        }
    }

    /// Makes the window under point p active (without a click), through Accessibility. Returns true if an
    /// activation was requested, false if it was already the active window or nothing was found.
    private static func focusWindow(at p: CGPoint) -> Bool {
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &el) == .success,
              let el, let window = windowOf(el) else { return false }
        var pid: pid_t = 0
        AXUIElementGetPid(el, &pid)
        if pid == getpid() { return false }
        var isMain: CFTypeRef?
        AXUIElementCopyAttributeValue(window, kAXMainAttribute as CFString, &isMain)
        let front = pid == NSWorkspace.shared.frontmostApplication?.processIdentifier
        if front && (isMain as? Bool) == true { return false }
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        if !front { AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue) }
        return true
    }

    /// Window containing the element: itself if it is a window, otherwise its "window" attribute, otherwise its parents.
    private static func windowOf(_ start: AXUIElement) -> AXUIElement? {
        var el: AXUIElement? = start
        for _ in 0..<30 {
            guard let e = el else { return nil }
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &role)
            if (role as? String) == kAXWindowRole as String { return e }
            var w: CFTypeRef?
            if AXUIElementCopyAttributeValue(e, kAXWindowAttribute as CFString, &w) == .success, let w { return (w as! AXUIElement) }
            var parent: CFTypeRef?
            el = AXUIElementCopyAttributeValue(e, kAXParentAttribute as CFString, &parent) == .success ? (parent as! AXUIElement) : nil
        }
        return nil
    }

    private func magnify(_ phase: MultitouchGestures.Phase, _ amount: Double, at p: CGPoint) {
        guard let setInt = Self.setInt, let setDouble = Self.setDouble, let e = CGEvent(source: nil) else { return }
        e.location = p
        setInt(e, 55, 29)
        setInt(e, 110, 8)
        setDouble(e, 113, amount)
        setInt(e, 132, phase == .began ? 1 : phase == .changed ? 2 : 4)
        e.post(tap: .cghidEventTap)
    }

    /// Finger held still long enough: right click at the touched spot.
    private func longPress() {
        guard case .pending(let start) = state else { return }
        clickCount = 1
        post(.rightMouseDown, at: start, button: .right)
        post(.rightMouseUp, at: start, button: .right)
        lastUp = .distantPast   // a right click does not count toward a double click
        state = .longPressed
    }

    private func post(_ type: CGEventType, at p: CGPoint, button: CGMouseButton = .left) {
        guard let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return }
        if type != .mouseMoved { e.setIntegerValueField(.mouseEventClickState, value: clickCount) }
        e.post(tap: .cghidEventTap)
    }
}

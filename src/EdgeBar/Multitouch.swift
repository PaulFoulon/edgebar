// Multi-touch reports of the WCH touch panel (#13, digitizer interface 0x0D/0x04) and gesture recognition.
// Pure logic, no side effects: can be tested outside the app with synthetic reports.
//
// Format (HID descriptor + firmware V2.0.26, 0x2746–0x2790): 54 bytes
//   [0]      13 (report ID)
//   [1+5i]   bit 0 = finger down, bits 4–7 = finger number          (i = 0…9, 10 slots)
//   [2+5i]   16-bit X (0…16383), little-endian
//   [4+5i]   16-bit Y (0…9599)
//   [51]     16-bit timestamp, [53] finger count
// Mouse report #7 (stock "Mac" mode) is a copy of the first slot: same coordinates.
// An empty slot is all zeros; a lifted finger keeps its number and position, with bit 0 cleared.
import Foundation

struct TouchContact: Equatable {
    let id: Int
    let down: Bool
    let x: Int
    let y: Int
}

enum MultitouchReport {
    static let reportID: UInt8 = 13
    static let length = 54
    static let slots = 10

    static func decode(_ r: UnsafePointer<UInt8>, count: Int) -> [TouchContact]? {
        guard count >= length, r[0] == reportID else { return nil }
        var contacts: [TouchContact] = []
        for i in 0..<slots {
            let o = 1 + 5 * i
            let flags = r[o], x = Int(r[o + 1]) | Int(r[o + 2]) << 8, y = Int(r[o + 3]) | Int(r[o + 4]) << 8
            if flags == 0 && x == 0 && y == 0 { continue }   // empty slot
            contacts.append(TouchContact(id: Int(flags >> 4), down: flags & 1 == 1, x: x, y: y))
        }
        return contacts
    }

    static func decode(_ bytes: [UInt8]) -> [TouchContact]? {
        bytes.withUnsafeBufferPointer { decode($0.baseAddress!, count: $0.count) }
    }
}

/// Turns the stream of multi-touch reports into actions:
/// - one finger: passed as is to the existing "single point" handling (click, long press, drag);
/// - two or more fingers moving together: scrolling;
/// - two fingers spreading apart or closing in: zoom (like a trackpad pinch);
/// - two fingers put down then lifted quickly without moving: right click.
/// The scrolling/zoom choice is made once per gesture, on the first clear movement: the fingers' center
/// moving → scrolling; the spread between the first two fingers changing → zoom.
/// After a multi-finger gesture, all fingers must be lifted before a single finger counts again.
final class MultitouchGestures {
    enum Action: Equatable {
        case single(pressed: Bool, x: Int, y: Int)          // → single-point handling
        case cancelSingle                                   // a 2nd finger arrives: cancel the one-finger gesture
        case scroll(fromX: Int, fromY: Int, toX: Int, toY: Int)
        case secondaryClick(x: Int, y: Int)
        /// Zoom: `amount` = relative change of the spread since the previous event (0.1 = +10 %).
        case magnify(phase: Phase, amount: Double, x: Int, y: Int)
    }
    enum Phase: Equatable { case began, changed, ended }

    // Touch panel scale in Edge pixels (2560 × 720) for the thresholds
    static let pxPerUnitX = 2560.0 / 16384.0, pxPerUnitY = 720.0 / 9600.0
    var moveThreshold = 12.0     // px of center movement before scrolling
    var pinchThreshold = 16.0    // px of change in the spread between two fingers before zooming
    var tapMaxDuration = 0.35    // s

    private enum Kind { case undecided, scroll, pinch }
    private struct Multi {
        var start: (Int, Int), last: (Int, Int), t0: Double
        var kind = Kind.undecided
        var pair: [Int], d0: Double, lastD: Double   // first two fingers (by number) and their spread in px
        var count: Int                               // number of fingers down in the last report
    }
    private enum Mode { case idle, single(id: Int, x: Int, y: Int), multi(Multi), waitAllUp }
    private var mode = Mode.idle

    func feed(_ contacts: [TouchContact], time: Double) -> [Action] {
        let down = contacts.filter(\.down)
        var out: [Action] = []
        switch mode {
        case .idle:
            if down.count == 1 {
                let c = down[0]; mode = .single(id: c.id, x: c.x, y: c.y)
                out.append(.single(pressed: true, x: c.x, y: c.y))
            } else if down.count >= 2 {
                mode = .multi(Self.newMulti(down, time))
            }
        case .single(let id, let lx, let ly):
            if down.isEmpty {
                out.append(.single(pressed: false, x: lx, y: ly)); mode = .idle
            } else if down.count == 1 {
                let c = down.first { $0.id == id } ?? down[0]
                mode = .single(id: c.id, x: c.x, y: c.y)
                out.append(.single(pressed: true, x: c.x, y: c.y))
            } else {
                out.append(.cancelSingle)
                mode = .multi(Self.newMulti(down, time))
            }
        case .multi(var g):
            if down.count >= 2 {
                let c = Self.centroid(down)
                let pair = Self.pair(down), d = Self.spreadPx(down, pair)
                if pair != g.pair { g.pair = pair; g.d0 = d; g.lastD = d }   // one of the two fingers changed: no jump
                if down.count != g.count {
                    // One finger more or less moves the center abruptly: restart from this new center,
                    // with no scrolling or scrolling/zoom decision caused by this jump.
                    g.count = down.count; g.last = c
                    if g.kind == .undecided { g.start = c }
                }
                if g.kind == .undecided {
                    let move = Self.distancePx(g.start, c), spread = abs(d - g.d0)
                    if spread > pinchThreshold && spread >= move {
                        g.kind = .pinch
                        out.append(.magnify(phase: .began, amount: 0, x: c.0, y: c.1))
                    } else if move > moveThreshold {
                        g.kind = .scroll
                    }
                }
                switch g.kind {
                case .scroll:
                    if c != g.last { out.append(.scroll(fromX: g.last.0, fromY: g.last.1, toX: c.0, toY: c.1)) }
                    g.last = c
                case .pinch:
                    if g.lastD > 0 && d != g.lastD { out.append(.magnify(phase: .changed, amount: d / g.lastD - 1, x: c.0, y: c.1)) }
                    g.lastD = d; g.last = c
                case .undecided:
                    break
                }
                mode = .multi(g)
            } else {
                if g.kind == .pinch { out.append(.magnify(phase: .ended, amount: 0, x: g.last.0, y: g.last.1)) }
                if g.kind == .undecided && time - g.t0 <= tapMaxDuration { out.append(.secondaryClick(x: g.start.0, y: g.start.1)) }
                mode = down.isEmpty ? .idle : .waitAllUp
            }
        case .waitAllUp:
            if down.isEmpty { mode = .idle }
        }
        return out
    }

    /// Reset (touch panel unplugged, app stopped…).
    func reset() { mode = .idle }

    private static func newMulti(_ down: [TouchContact], _ time: Double) -> Multi {
        let c = centroid(down), p = pair(down), d = spreadPx(down, p)
        return Multi(start: c, last: c, t0: time, pair: p, d0: d, lastD: d, count: down.count)
    }

    /// The two lowest-numbered fingers: the pair used to measure the spread.
    private static func pair(_ cs: [TouchContact]) -> [Int] { Array(cs.map(\.id).sorted().prefix(2)) }

    private static func spreadPx(_ cs: [TouchContact], _ pair: [Int]) -> Double {
        guard pair.count == 2, let a = cs.first(where: { $0.id == pair[0] }), let b = cs.first(where: { $0.id == pair[1] }) else { return 0 }
        return distancePx((a.x, a.y), (b.x, b.y))
    }

    private static func centroid(_ cs: [TouchContact]) -> (Int, Int) {
        (cs.map(\.x).reduce(0, +) / cs.count, cs.map(\.y).reduce(0, +) / cs.count)
    }

    private static func distancePx(_ a: (Int, Int), _ b: (Int, Int)) -> Double {
        hypot(Double(b.0 - a.0) * pxPerUnitX, Double(b.1 - a.1) * pxPerUnitY)
    }
}

// Boot logo gallery drawings (drawn by the app, no image or symbol taken from elsewhere).
// No dependency on the user interface, so they can also be used outside the app.
import CoreGraphics

/// White-on-black vector drawing, 672×342, centered.
func dessinVectoriel(_ trace: (CGContext, CGPoint, CGFloat) -> Void) -> BootLogo.Pixels {
    let W = BootLogo.largeur, H = BootLogo.hauteur
    var gris = [UInt8](repeating: 0, count: W * H)
    gris.withUnsafeMutableBytes { buf in
        guard let ctx = CGContext(data: buf.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
        ctx.setFillColor(gray: 0, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        ctx.setFillColor(gray: 1, alpha: 1)
        trace(ctx, CGPoint(x: CGFloat(W) / 2, y: CGFloat(H) / 2), 160)
    }
    return (0..<H).map { y in (0..<W).map { x in gris[y * W + x] >= 128 ? 1 : 0 } }
}

func coeur() -> BootLogo.Pixels {
    dessinVectoriel { ctx, c, r in
        let p = CGMutablePath()
        p.move(to: CGPoint(x: c.x, y: c.y - r * 0.95))
        p.addCurve(to: CGPoint(x: c.x - r * 1.05, y: c.y + r * 0.35), control1: CGPoint(x: c.x - r * 0.35, y: c.y - r * 0.45),
                   control2: CGPoint(x: c.x - r * 1.05, y: c.y - r * 0.2))
        p.addArc(center: CGPoint(x: c.x - r * 0.52, y: c.y + r * 0.38), radius: r * 0.53, startAngle: .pi, endAngle: 0.1, clockwise: true)
        p.addArc(center: CGPoint(x: c.x + r * 0.52, y: c.y + r * 0.38), radius: r * 0.53, startAngle: .pi - 0.1, endAngle: 0, clockwise: true)
        p.addCurve(to: CGPoint(x: c.x, y: c.y - r * 0.95), control1: CGPoint(x: c.x + r * 1.05, y: c.y - r * 0.2),
                   control2: CGPoint(x: c.x + r * 0.35, y: c.y - r * 0.45))
        ctx.addPath(p); ctx.fillPath()
    }
}

func etoile() -> BootLogo.Pixels {
    dessinVectoriel { ctx, c, r in
        let p = CGMutablePath()
        for i in 0..<10 {
            let a = CGFloat.pi / 2 + CGFloat(i) * .pi / 5
            let rr = i % 2 == 0 ? r : r * 0.42
            let pt = CGPoint(x: c.x + rr * cos(a), y: c.y + rr * sin(a) - r * 0.05)
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        p.closeSubpath(); ctx.addPath(p); ctx.fillPath()
    }
}


/// Skull (drawn by the app): white cranium and jaw, eye sockets, nasal cavity and teeth in black.
/// Scale 0.96: the logo map then fits in all 4 orientations with some margin (at 1, the 0° orientation exceeds it).
func teteDeMort(echelle: CGFloat = 0.96, decalage: CGFloat = 0) -> BootLogo.Pixels {
    dessinVectoriel { ctx, c0, r0 in
        let r = r0 * echelle, c = CGPoint(x: c0.x + decalage, y: c0.y)
        // coordinate system: y points up (CoreGraphics). The drawing is about 2r high, centered.
        let haut = c.y + r * 0.98, bas = c.y - r * 0.98
        // cranium: large disc
        let crane = CGRect(x: c.x - r * 0.86, y: c.y - r * 0.42, width: r * 1.72, height: r * 1.40)
        ctx.fillEllipse(in: crane)
        // cheeks + jaw: rounded rectangle below the cranium
        let machoire = CGRect(x: c.x - r * 0.52, y: bas, width: r * 1.04, height: r * 0.95)
        ctx.addPath(CGPath(roundedRect: machoire, cornerWidth: r * 0.18, cornerHeight: r * 0.18, transform: nil)); ctx.fillPath()
        _ = haut
        ctx.setFillColor(gray: 0, alpha: 1)
        // eye sockets
        for sx: CGFloat in [-1, 1] {
            ctx.fillEllipse(in: CGRect(x: c.x + sx * r * 0.36 - r * 0.25, y: c.y - r * 0.08, width: r * 0.50, height: r * 0.44))
        }
        // nasal cavity: triangle pointing up
        let nez = CGMutablePath()
        nez.move(to: CGPoint(x: c.x, y: c.y - r * 0.12))
        nez.addLine(to: CGPoint(x: c.x - r * 0.12, y: c.y - r * 0.36))
        nez.addLine(to: CGPoint(x: c.x + r * 0.12, y: c.y - r * 0.36))
        nez.closeSubpath(); ctx.addPath(nez); ctx.fillPath()
        // teeth: 3 vertical slits in the jaw (no more: each slit adds cells to the logo map,
        // and the portrait orientation only allows 277 to 286)
        for k in 0..<3 {
            let x = c.x - r * 0.26 + CGFloat(k) * r * 0.26
            ctx.fill(CGRect(x: x - r * 0.045, y: bas + r * 0.10, width: r * 0.09, height: r * 0.40))
        }
    }
}

// The drawings below fit all 4 orientations with some margin: checked against an image read from a 0501V_RC21
// display chip, the tightest one (Paw, portrait 90°) uses 122 tiles of 164 and 235 map cells of 277.

/// Crescent moon: a disc cut by a second disc shifted up and to the right.
func lune() -> BootLogo.Pixels {
    dessinVectoriel { ctx, c, r in
        ctx.fillEllipse(in: CGRect(x: c.x - r * 0.95, y: c.y - r * 0.95, width: r * 1.9, height: r * 1.9))
        ctx.setFillColor(gray: 0, alpha: 1)
        let r2 = r * 0.80
        ctx.fillEllipse(in: CGRect(x: c.x + r * 0.42 - r2, y: c.y + r * 0.30 - r2, width: r2 * 2, height: r2 * 2))
    }
}

/// Lightning bolt.
func eclair() -> BootLogo.Pixels {
    dessinVectoriel { ctx, c, r in
        let pts: [(CGFloat, CGFloat)] = [(0.30, 1.0), (-0.48, -0.10), (-0.04, -0.10), (-0.28, -1.0), (0.50, 0.14), (0.06, 0.14)]
        let p = CGMutablePath()
        for (i, (x, y)) in pts.enumerated() {
            let pt = CGPoint(x: c.x + x * r, y: c.y + y * r)
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        p.closeSubpath(); ctx.addPath(p); ctx.fillPath()
    }
}

/// Cat head: round face, two pointed ears, eyes and nose in black.
func chat() -> BootLogo.Pixels {
    dessinVectoriel { ctx, c, r in
        let cy = c.y - r * 0.12
        ctx.fillEllipse(in: CGRect(x: c.x - r * 0.90, y: cy - r * 0.78, width: r * 1.80, height: r * 1.46))
        for s: CGFloat in [-1, 1] {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: c.x + s * r * 0.86, y: cy + r * 0.10))
            p.addLine(to: CGPoint(x: c.x + s * r * 0.78, y: c.y + r * 0.98))
            p.addLine(to: CGPoint(x: c.x + s * r * 0.22, y: cy + r * 0.62))
            p.closeSubpath(); ctx.addPath(p); ctx.fillPath()
        }
        ctx.setFillColor(gray: 0, alpha: 1)
        for s: CGFloat in [-1, 1] {
            ctx.fillEllipse(in: CGRect(x: c.x + s * r * 0.36 - r * 0.12, y: cy - r * 0.02, width: r * 0.24, height: r * 0.34))
        }
        let n = CGMutablePath()
        n.move(to: CGPoint(x: c.x - r * 0.10, y: cy - r * 0.22))
        n.addLine(to: CGPoint(x: c.x + r * 0.10, y: cy - r * 0.22))
        n.addLine(to: CGPoint(x: c.x, y: cy - r * 0.34))
        n.closeSubpath(); ctx.addPath(n); ctx.fillPath()
    }
}

/// Crown: four points, each with a ball (no band: it would add one more edge to every portrait row).
func couronne() -> BootLogo.Pixels {
    dessinVectoriel { ctx, c, r in
        let pts: [(CGFloat, CGFloat)] = [(-0.95, -0.70), (0.95, -0.70), (1.05, 0.42), (0.55, 0.02), (0.30, 0.62), (0, 0.10),
                                         (-0.30, 0.62), (-0.55, 0.02), (-1.05, 0.42)]
        let p = CGMutablePath()
        for (i, (x, y)) in pts.enumerated() {
            let pt = CGPoint(x: c.x + x * r, y: c.y + y * r)
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        p.closeSubpath(); ctx.addPath(p); ctx.fillPath()
        for (x, y) in [(-1.05, 0.42), (-0.30, 0.62), (0.30, 0.62), (1.05, 0.42)] as [(CGFloat, CGFloat)] {
            let b = r * 0.13
            ctx.fillEllipse(in: CGRect(x: c.x + x * r - b, y: c.y + y * r - b, width: 2 * b, height: 2 * b))
        }
    }
}

/// Paw print: a large pad and four toes.
func patte() -> BootLogo.Pixels {
    dessinVectoriel { ctx, c, r in
        let p = CGMutablePath()
        p.move(to: CGPoint(x: c.x, y: c.y + r * 0.02))
        p.addCurve(to: CGPoint(x: c.x - r * 0.62, y: c.y - r * 0.70), control1: CGPoint(x: c.x - r * 0.40, y: c.y + r * 0.02),
                   control2: CGPoint(x: c.x - r * 0.75, y: c.y - r * 0.40))
        p.addCurve(to: CGPoint(x: c.x, y: c.y - r * 0.88), control1: CGPoint(x: c.x - r * 0.50, y: c.y - r * 0.98),
                   control2: CGPoint(x: c.x - r * 0.28, y: c.y - r * 0.88))
        p.addCurve(to: CGPoint(x: c.x + r * 0.62, y: c.y - r * 0.70), control1: CGPoint(x: c.x + r * 0.28, y: c.y - r * 0.88),
                   control2: CGPoint(x: c.x + r * 0.50, y: c.y - r * 0.98))
        p.addCurve(to: CGPoint(x: c.x, y: c.y + r * 0.02), control1: CGPoint(x: c.x + r * 0.75, y: c.y - r * 0.40),
                   control2: CGPoint(x: c.x + r * 0.40, y: c.y + r * 0.02))
        ctx.addPath(p); ctx.fillPath()
        for (x, y, a) in [(-0.68, 0.18, 0.45), (-0.25, 0.62, 0.15), (0.25, 0.62, -0.15), (0.68, 0.18, -0.45)] as [(CGFloat, CGFloat, CGFloat)] {
            ctx.saveGState()
            ctx.translateBy(x: c.x + x * r, y: c.y + y * r); ctx.rotate(by: a)
            ctx.fillEllipse(in: CGRect(x: -r * 0.19, y: -r * 0.26, width: r * 0.38, height: r * 0.52))
            ctx.restoreGState()
        }
    }
}

/// Rocket, upright: pointed nose, round window, two fins and a flame.
func fusee() -> BootLogo.Pixels {
    dessinVectoriel { ctx, c, r in
        let w = r * 0.30
        let p = CGMutablePath()
        p.move(to: CGPoint(x: c.x, y: c.y + r * 1.0))
        p.addQuadCurve(to: CGPoint(x: c.x + w, y: c.y + r * 0.25), control: CGPoint(x: c.x + w * 1.15, y: c.y + r * 0.75))
        p.addLine(to: CGPoint(x: c.x + w, y: c.y - r * 0.45))
        p.addLine(to: CGPoint(x: c.x - w, y: c.y - r * 0.45))
        p.addLine(to: CGPoint(x: c.x - w, y: c.y + r * 0.25))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r * 1.0), control: CGPoint(x: c.x - w * 1.15, y: c.y + r * 0.75))
        ctx.addPath(p); ctx.fillPath()
        for s: CGFloat in [-1, 1] {
            let f = CGMutablePath()
            f.move(to: CGPoint(x: c.x + s * w, y: c.y - r * 0.05))
            f.addLine(to: CGPoint(x: c.x + s * r * 0.62, y: c.y - r * 0.55))
            f.addLine(to: CGPoint(x: c.x + s * r * 0.62, y: c.y - r * 0.72))
            f.addLine(to: CGPoint(x: c.x + s * w, y: c.y - r * 0.45))
            f.closeSubpath(); ctx.addPath(f); ctx.fillPath()
        }
        let fl = CGMutablePath()
        fl.move(to: CGPoint(x: c.x - w * 0.6, y: c.y - r * 0.55))
        fl.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r * 1.0), control: CGPoint(x: c.x - w * 0.6, y: c.y - r * 0.82))
        fl.addQuadCurve(to: CGPoint(x: c.x + w * 0.6, y: c.y - r * 0.55), control: CGPoint(x: c.x + w * 0.6, y: c.y - r * 0.82))
        fl.closeSubpath(); ctx.addPath(fl); ctx.fillPath()
        ctx.setFillColor(gray: 0, alpha: 1)
        let o = r * 0.15
        ctx.fillEllipse(in: CGRect(x: c.x - o, y: c.y + r * 0.22 - o, width: 2 * o, height: 2 * o))
    }
}

/// Flame: a drop-shaped fire with an inner tongue.
func flamme() -> BootLogo.Pixels {
    dessinVectoriel { ctx, c, r in
        func goutte(_ k: CGFloat, _ dy: CGFloat) -> CGPath {
            let p = CGMutablePath(), b = c.y - r * 0.95 * k + dy
            p.move(to: CGPoint(x: c.x + r * 0.10 * k, y: c.y + r * 1.0 * k + dy))
            p.addCurve(to: CGPoint(x: c.x + r * 0.62 * k, y: c.y - r * 0.30 * k + dy), control1: CGPoint(x: c.x + r * 0.30 * k, y: c.y + r * 0.55 * k + dy),
                       control2: CGPoint(x: c.x + r * 0.70 * k, y: c.y + r * 0.20 * k + dy))
            p.addCurve(to: CGPoint(x: c.x, y: b), control1: CGPoint(x: c.x + r * 0.60 * k, y: b + r * 0.30 * k), control2: CGPoint(x: c.x + r * 0.35 * k, y: b))
            p.addCurve(to: CGPoint(x: c.x - r * 0.62 * k, y: c.y - r * 0.30 * k + dy), control1: CGPoint(x: c.x - r * 0.35 * k, y: b), control2: CGPoint(x: c.x - r * 0.60 * k, y: b + r * 0.30 * k))
            p.addCurve(to: CGPoint(x: c.x + r * 0.10 * k, y: c.y + r * 1.0 * k + dy), control1: CGPoint(x: c.x - r * 0.62 * k, y: c.y + r * 0.25 * k + dy),
                       control2: CGPoint(x: c.x - r * 0.05 * k, y: c.y + r * 0.45 * k + dy))
            return p
        }
        ctx.addPath(goutte(1, 0)); ctx.fillPath()
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.addPath(goutte(0.45, -r * 0.48)); ctx.fillPath()
    }
}

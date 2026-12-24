import UIKit

private extension UIColor {
    convenience init(_ rgb: Int, _ opacity: CGFloat = 1) {
        self.init(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                  blue: CGFloat(rgb & 255) / 255, alpha: opacity)
    }
}

/// The store artwork uses the same condensed lettering, lime and track markings
/// as the in-app mastheads. All measurements are relative to a 440-unit canvas.
@MainActor
struct StoreArtwork {
    let page: StorePage
    let height: CGFloat
    let wide: Bool

    private let lime = UIColor(0xd2ff48)
    private let ink = UIColor(0x110929)
    private let violet = UIColor(0x5921df)
    private var bright: Bool { page == .lineup || page == .fantasy }
    private var accent: UIColor { bright ? violet : lime }

    func draw(_ c: CGContext, window: CGRect) {
        c.saveGState()
        let base = bright ? [0xe6ff87, 0xbef944, 0x98d029] :
            (page == .live || page == .form ? [0x130b32, 0x281151, 0x5829c2] : [0x351584, 0x6729e6, 0x240f65])
        gradient(c, base, (0,0), (360, height * 0.87))
        radial(c, [bright ? 0xffffff : 0xaa6cff, bright ? 0xc8ff44 : 0x7a2aff],
               center: (380, 99), radius: 337, fade: true)
        let streak = bright ? UIColor(0x82ad00) : UIColor(0xc292ff)
        for (x, width, opacity) in [(310.0, 10.0, 0.16), (329, 41, 0.18), (378, 18, 0.10), (401, 2, 0.3), (430, 85, 0.22)] {
            polygon(c, [(x,0), (x+width,0), (x+width-510,height), (x-510,height)], streak.withAlphaComponent(opacity))
        }
        c.saveGState()
        c.translateBy(x: 447, y: wide ? 116 : 166)
        c.rotate(by: -.pi / 5)
        for n in 0..<10 {
            let r = CGFloat(164 + 9 * n)
            c.setLineWidth(n == 1 || n == 8 ? 2 : 0.7)
            c.setStrokeColor((bright ? ink : .white).withAlphaComponent(n == 1 ? 0.24 : 0.10).cgColor)
            c.strokeEllipse(in: CGRect(x: -r * 1.7, y: -r, width: r * 3.4, height: 2 * r))
        }
        c.restoreGState()
        for row in 0...58 {
            for col in 0...57 {
                let x = CGFloat(col) * 4.5, y = CGFloat(row) * 4.5
                let strength = min(1, max(0, (115 - x + y * 0.34) / 150))
                if strength == 0 { continue }
                let r = strength * 1.05
                c.setFillColor((bright ? ink : .white).withAlphaComponent(0.15).cgColor)
                c.fillEllipse(in: CGRect(x: x-r, y: y-r, width: r*2, height: r*2))
            }
        }

        c.saveGState()
        c.translateBy(x: wide ? 387 : 398, y: wide ? 69 : 99)
        let size: CGFloat = wide ? 0.84 : 1.03
        c.scaleBy(x: size, y: size)
        for i in 0..<6 {
            let y = CGFloat(i * 15 - 8)
            polygon(c, [(-110, y + 29), (-18, y - 15), (-11,y - 10), (-87,y+24)],
                    (bright ? .white : lime).withAlphaComponent(i == 2 ? 0.75 : 0.33))
        }
        drawEmblem(c)
        c.restoreGState()

        wordmark(c)
        let first = page.title.0
        let second = page.title.1
        let x: CGFloat = wide ? 24 : 22
        headline(first, left: x, baseline: wide ? 77 : 111, maxWidth: wide ? 270 : 263,
                 size: wide ? 55 : 66, color: bright ? ink : .white)
        headline(second, left: x - 2, baseline: wide ? 132 : 193, maxWidth: wide ? 270 : 269,
                 size: wide ? 69 : 99, color: accent)
        frame(c, window: window)
        c.restoreGState()
    }

    private func headline(_ text: String, left: CGFloat, baseline: CGFloat, maxWidth: CGFloat,
                          size: CGFloat, color: UIColor) {
        func attrs(_ size: CGFloat) -> [NSAttributedString.Key: Any] {
            let font = UIFont(name: "AvenirNextCondensed-HeavyItalic", size: size)!
            return [.font: font, .foregroundColor: color, .kern: -size * 0.018]
        }
        let raw = text.replacingOccurrences(of: " ", with: " \u{200a}") as NSString
        let adjusted = min(size, size * maxWidth / raw.size(withAttributes: attrs(size)).width)
        let style = attrs(adjusted)
        let font = style[.font] as! UIFont
        raw.draw(at: CGPoint(x: left, y: baseline - font.ascender), withAttributes: style)
    }

    private func wordmark(_ c: CGContext) {
        c.saveGState()
        c.translateBy(x: wide ? 27 : 28, y: wide ? 16 : 26)
        let size: CGFloat = wide ? 0.84 : 1.08
        c.scaleBy(x: size, y: size)
        for x: CGFloat in [0, 8] {
            polygon(c, [(x,14), (x+6,0), (x+12,0), (x+6,14)], accent)
        }
        let text = "DUELFANTASY" as NSString
        text.draw(at: CGPoint(x: 25, y: -5.5), withAttributes: [
            .font: UIFont(name: "AvenirNextCondensed-HeavyItalic", size: 19)!,
            .foregroundColor: bright ? ink : UIColor.white, .kern: 0.35
        ])
        c.restoreGState()
    }

    private func frame(_ c: CGContext, window: CGRect) {
        let radius: CGFloat = wide ? 20 : 30
        let outer = UIBezierPath(roundedRect: window.insetBy(dx: -4, dy: -4), cornerRadius: radius + 4)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: 12), blur: 24, color: UIColor(0x0b051f,0.52).cgColor)
        ink.setFill()
        outer.fill()
        c.restoreGState()
        c.saveGState()
        outer.addClip()
        gradient(c, [0xf3ecff, 0x53487c, 0x18132a, 0xafa0e7, 0x43365d], (10,window.minY), (440,window.minY + 60))
        ink.setFill()
        UIBezierPath(roundedRect: window.insetBy(dx: -2.6, dy: -2.6), cornerRadius: radius + 2.6).fill()
        c.restoreGState()
    }

    private typealias Pair = (CGFloat, CGFloat)
    private func gradient(_ c: CGContext, _ colors: [Int], _ a: Pair, _ b: Pair) {
        let stops = colors.map { UIColor($0).cgColor } as CFArray
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: stops, locations: nil)!
        c.drawLinearGradient(gradient, start: CGPoint(x: a.0, y: a.1), end: CGPoint(x: b.0, y: b.1),
                             options: [.drawsBeforeStartLocation,.drawsAfterEndLocation])
    }

    private func radial(_ c: CGContext, _ colors: [Int], center: Pair, radius: CGFloat, fade: Bool = false) {
        let stops = colors.enumerated().map { UIColor($1, fade && $0 == colors.count - 1 ? 0 : 1).cgColor } as CFArray
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: stops, locations: nil)!
        let p = CGPoint(x: center.0, y: center.1)
        c.drawRadialGradient(g, startCenter: p, startRadius: 0, endCenter: p, endRadius: radius,
                             options: [.drawsAfterEndLocation])
    }

    private func shape(_ points: [Pair]) -> UIBezierPath {
        let path = UIBezierPath()
        for (i, p) in points.enumerated() {
            let point = CGPoint(x: p.0, y: p.1)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.close()
        return path
    }

    private func polygon(_ c: CGContext, _ points: [Pair], _ color: UIColor) {
        color.setFill()
        shape(points).fill()
    }


    private func drawEmblem(_ c: CGContext) {
        c.saveGState()
        c.setShadow(offset: CGSize(width: 3, height: 10), blur: 14, color: UIColor(0x11052f, 0.45).cgColor)
        c.beginTransparencyLayer(auxiliaryInfo: nil)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        switch page {
        case .picks: basketball(c)
        case .lineup: football(c)
        case .live: bolt(c)
        case .lobby: helmet(c)
        case .form: uniform(c)
        case .fantasy: soccer(c)
        case .rankings: cup(c)
        }
        c.endTransparencyLayer()
        c.restoreGState()
    }

    private func stroke(_ c: CGContext, _ path: UIBezierPath, _ color: UIColor, _ width: CGFloat) {
        color.setStroke()
        path.lineWidth = width
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        path.stroke()
    }

    private func texture(_ c: CGContext) {
        for i in -42...42 {
            for j in -32...32 {
                let x = CGFloat(i) * 2.65 + CGFloat(j % 2) * 1.3, y = CGFloat(j) * 2.5
                let dot = CGRect(x: x, y: y, width: 1.75, height: 1.75)
                c.setFillColor(UIColor(0x280319, 0.22).cgColor)
                c.fillEllipse(in: dot)
                c.setFillColor(UIColor(0xfff9d7, 0.14).cgColor)
                c.fillEllipse(in: dot.offsetBy(dx: 0, dy: -0.62))
            }
        }
    }

    private func basketball(_ c: CGContext) {
        c.rotate(by: -.pi / 6)
        let circle = UIBezierPath(ovalIn: CGRect(x: -81, y: -81, width: 162, height: 162))
        circle.addClip()
        radial(c, [0xffd584, 0xff8c29, 0xf65b19, 0xa72108, 0x41112f], center: (-23,-36), radius: 121)
        texture(c)
        let seams = UIBezierPath()
        seams.move(to: CGPoint(x: -90, y: -7))
        seams.addCurve(to: CGPoint(x: 89, y: 8), controlPoint1: CGPoint(x: -28, y: 33), controlPoint2: CGPoint(x: 51, y: 19))
        seams.move(to: CGPoint(x: -9, y: -86))
        seams.addCurve(to: CGPoint(x: 0, y: 86), controlPoint1: CGPoint(x: -24, y: -48), controlPoint2: CGPoint(x: -37, y: 36))
        seams.move(to: CGPoint(x: -29, y: -83))
        seams.addCurve(to: CGPoint(x: -17, y: 82), controlPoint1: CGPoint(x: -94, y: -24), controlPoint2: CGPoint(x: -82, y: 41))
        seams.move(to: CGPoint(x: 23, y: -83))
        seams.addCurve(to: CGPoint(x: 27, y: 82), controlPoint1: CGPoint(x: 86, y: -32), controlPoint2: CGPoint(x: 77, y: 52))
        c.translateBy(x: 0, y: 1.1)
        stroke(c, seams, UIColor(0xffb250, 0.7), 5.5)
        c.translateBy(x: 0, y: -1.1)
        stroke(c, seams, UIColor(0x632514), 5.4)
        stroke(c, seams, UIColor(0x210f19), 4)
        stroke(c, circle, UIColor(0xffcf95, 0.52), 2.7)
    }

    private func football(_ c: CGContext) {
        c.translateBy(x: -2, y: 4)
        c.rotate(by: -0.82)
        let shell = UIBezierPath()
        shell.move(to: CGPoint(x: -100, y: 0))
        shell.addCurve(to: CGPoint(x: 100, y: 0), controlPoint1: CGPoint(x: -57, y: -84), controlPoint2: CGPoint(x: 56, y: -84))
        shell.addCurve(to: CGPoint(x: -100, y: 0), controlPoint1: CGPoint(x: 56, y: 84), controlPoint2: CGPoint(x: -57, y: 84))
        shell.close()
        shell.addClip()
        radial(c, [0xe29752,0xac542c,0x752412,0x260e23], center: (21,-31), radius: 105)
        texture(c)
        let seam = UIBezierPath()
        seam.move(to: CGPoint(x: -101, y: 0))
        seam.addQuadCurve(to: CGPoint(x: 101, y: 0), controlPoint: CGPoint(x: 0, y: -34))
        seam.move(to: CGPoint(x: -99, y: -2))
        seam.addQuadCurve(to: CGPoint(x: 99, y: 0), controlPoint: CGPoint(x: -5, y: 106))
        stroke(c, seam, UIColor(0x220a14,0.75), 2.6)
        for side: CGFloat in [-1,1] {
            let band = UIBezierPath()
            band.move(to: CGPoint(x: side * 51, y: -52))
            band.addQuadCurve(to: CGPoint(x: 51 * side, y: 55), controlPoint: CGPoint(x: side * 80, y: -6))
            stroke(c, band, UIColor(0xfff3d9), 13)
        }
        let cord = UIBezierPath()
        cord.move(to: CGPoint(x: -38, y: -15))
        cord.addQuadCurve(to: CGPoint(x: 38, y: -15), controlPoint: CGPoint(x: 0, y: -19))
        stroke(c, cord, UIColor(0x401917), 7)
        stroke(c, cord, .white, 4.5)
        for i in -3...3 {
            let x = CGFloat(i) * 10
            let lace = UIBezierPath()
            lace.move(to: CGPoint(x: x, y: -23 + x*x/360))
            lace.addLine(to: CGPoint(x: x, y: -9 + x*x/360))
            stroke(c, lace, UIColor(0x592c24), 6)
            stroke(c, lace, UIColor(0xfff6da), 4.8)
        }
        stroke(c, shell, UIColor(0xffeebf,0.5), 2.5)
    }

    private func facet(_ c: CGContext, _ path: UIBezierPath, _ colors: [Int], _ a: Pair = (-55,-50), _ b: Pair = (55,55)) {
        c.saveGState()
        path.addClip()
        gradient(c, colors, a, b)
        c.restoreGState()
    }

    private func bolt(_ c: CGContext) {
        c.translateBy(x: -18, y: 0)
        c.rotate(by: 0.095)
        let top = shape([(-4,-83),(54,-83),(12,-14),(59,-14),(-51,96),(-21,15),(-67,15)])
        for i in (1...10).reversed() {
            c.saveGState()
            c.translateBy(x: CGFloat(i), y: CGFloat(i) * 0.8)
            facet(c, top, [0x8c44ef,0x3a127a,0x9a4dff,0x431699])
            c.restoreGState()
        }
        facet(c, top, [0xffffff,0xdaff55,0xbcf710,0x77b209])
        stroke(c, top, UIColor(0xefffbd), 1.6)
        polygon(c, [(-67,15),(54,-83),(-4,-83)], UIColor(0xffffff, 0.22))
        polygon(c, [(-51,96),(59,-14),(-18,12)], UIColor(0x91c604, 0.45))
    }


    private func helmet(_ c: CGContext) {
        c.translateBy(x: -6, y: 0)
        c.rotate(by: -0.14)
        let shell = UIBezierPath()
        shell.move(to: CGPoint(x: -80, y: -12))
        shell.addCurve(to: CGPoint(x: 59, y: -61), controlPoint1: CGPoint(x: -79, y: -83), controlPoint2: CGPoint(x: 8, y: -98))
        shell.addCurve(to: CGPoint(x: 71, y: 32), controlPoint1: CGPoint(x: 84, y: -38), controlPoint2: CGPoint(x: 91, y: 0))
        shell.addLine(to: CGPoint(x: 33, y: 41))
        shell.addLine(to: CGPoint(x: 14, y: 64))
        shell.addLine(to: CGPoint(x: -9, y: 64))
        shell.addLine(to: CGPoint(x: -23, y: 21))
        shell.addLine(to: CGPoint(x: -15, y: -5))
        shell.close()
        facet(c, shell, [0x7575ff,0x4c1cc2,0x120542], (-42,-78), (0,45))
        c.saveGState()
        shell.addClip()
        radial(c, [0xe0c7ff, 0x844eff, 0x3f12be, 0x19064f, 0x502099], center: (-13,-55), radius: 113)
        let stripe = UIBezierPath()
        stripe.move(to: CGPoint(x:-59,y:0))
        stripe.addQuadCurve(to: CGPoint(x:35,y:-85), controlPoint: CGPoint(x:-45,y:-82))
        stroke(c, stripe, UIColor(0x120543), 21)
        stroke(c, stripe, lime, 13)
        stroke(c, shell, UIColor(0xffeeff,0.43), 3)
        c.restoreGState()
        for x: CGFloat in [-5,17] {
            polygon(c, [(x,-3),(x+15,-34),(x+31,-34),(x+16,-3)], lime)
        }
        let mask = UIBezierPath()
        mask.move(to: CGPoint(x:-63,y:-10))
        mask.addLine(to: CGPoint(x:-53,y:20))
        mask.addLine(to: CGPoint(x:-83,y:40))
        mask.addLine(to: CGPoint(x:-70,y:69))
        mask.addLine(to: CGPoint(x:2,y:65))
        mask.addLine(to: CGPoint(x:-4,y:25))
        mask.addLine(to: CGPoint(x:-83,y:40))
        mask.move(to: CGPoint(x:-37,y:32))
        mask.addLine(to: CGPoint(x:-31,y:67))
        mask.move(to: CGPoint(x:-78,y:54))
        mask.addLine(to: CGPoint(x:-2,y:46))
        stroke(c, mask, UIColor(0x0b051e), 7.2)
        stroke(c, mask, UIColor(0x9897bb), 4.5)
        c.translateBy(x:0,y:-1.5)
        stroke(c, mask, .white, 1.4)
        let screw = UIBezierPath(ovalIn: CGRect(x:-7,y:16,width:16,height:16))
        facet(c, screw, [0x776495,0x130a30], (0,12),(0,28))
        stroke(c, screw, UIColor(0xe2d9ff), 2)
    }

    private func uniform(_ c: CGContext) {
        c.translateBy(x: -13, y: -2)
        c.rotate(by: 0.25)
        let jersey = UIBezierPath()
        jersey.move(to: CGPoint(x:-26,y:-80))
        jersey.addQuadCurve(to: CGPoint(x:26,y:-80), controlPoint: CGPoint(x:0,y:-33))
        for p: Pair in [(50,-73),(49,-52),(51,-37),(56,-26),(65,-21),(58,77),(-58,77),(-65,-21),(-56,-26),(-51,-37),(-49,-52),(-50,-73)] {
            jersey.addLine(to: CGPoint(x:p.0,y:p.1))
        }
        jersey.close()
        facet(c, jersey, [0x2fc3ff,0x125ced,0x0933a0,0x2771fe,0x122581])
        c.saveGState()
        jersey.addClip()
        texture(c)
        stroke(c, jersey, .white, 10)
        stroke(c, jersey, UIColor(0xff8d1c), 6)
        for side: CGFloat in [-1, 1] {
            polygon(c, [(49*side,-31),(57*side,77),(67*side,77),(67*side,-40)], UIColor(0xf7711c))
        }
        let caption = "11" as NSString
        let attributes: [NSAttributedString.Key:Any] = [
            .font: UIFont(name: "AvenirNextCondensed-Heavy", size: 89)!,
            .foregroundColor: UIColor.white, .strokeColor: UIColor(0xff8718), .strokeWidth: -3, .kern: -4.0
        ]
        caption.draw(at: CGPoint(x: -caption.size(withAttributes: attributes).width/2-2, y: -46), withAttributes: attributes)
        c.restoreGState()
    }

    private func soccer(_ c: CGContext) {
        c.rotate(by: -0.24)
        let ball = UIBezierPath(ovalIn: CGRect(x: -80, y: -80, width: 160, height: 160))
        ball.addClip()
        radial(c, [0xffffff,0xf8f7ff,0xc5bedb,0x736e99,0x282340], center: (-22,-37), radius: 126)
        func point(_ n: Int, _ length: CGFloat, _ offset: CGFloat = 0) -> Pair {
            let a = CGFloat(n) * 2 * .pi / 5 + offset - 1.35
            return (-9 + length * cos(a), -6 + length * sin(a))
        }
        for i in 0..<5 {
            let panel = shape([point(i,24), point(i,51), point(i,68,0.32), point(i+1,68,-0.32), point(i+1,51), point(i+1,24)])
            stroke(c, panel, UIColor(0x4a4364,0.8), 1.6)
            let edge = shape([point(i,51), point(i,68,-0.32), point(i,90,-0.23), point(i,96,0.2), point(i,68,0.32)])
            facet(c, edge, [0x464160,0x0f0d24,0x05081a])
            let outer = UIBezierPath()
            let from = point(i,68,0.32)
            let to = point(i,94,0.48)
            outer.move(to: CGPoint(x: from.0, y: from.1))
            outer.addLine(to: CGPoint(x: to.0, y: to.1))
            stroke(c, outer, UIColor(0x666288), 1.5)
        }
        facet(c, shape((0..<5).map { point($0,24) }), [0x464160,0x100f26,0x050418], (-32,-28),(7,14))
        stroke(c, ball, UIColor(0xfdfaff,0.77), 2)
    }

    private func cup(_ c: CGContext) {
        c.translateBy(x: -13, y: -1)
        c.rotate(by: 0.24)
        for side: CGFloat in [-1, 1] {
            let handle = UIBezierPath()
            handle.move(to: CGPoint(x: 43*side,y:-55))
            handle.addLine(to: CGPoint(x: 78*side,y:-55))
            handle.addQuadCurve(to: CGPoint(x: 23*side, y:14), controlPoint: CGPoint(x: 74*side,y:-3))
            stroke(c, handle, UIColor(0xb85305), 12)
            stroke(c, handle, UIColor(0xffcd43), 9)
            stroke(c, handle, UIColor(0xfff6ac), 2)
        }
        let bowl = UIBezierPath()
        bowl.move(to: CGPoint(x:-55,y:-70))
        bowl.addLine(to: CGPoint(x:55,y:-70))
        bowl.addCurve(to: CGPoint(x:12,y:24), controlPoint1: CGPoint(x:51,y:-10), controlPoint2: CGPoint(x:42,y:10))
        bowl.addLine(to: CGPoint(x:12,y:43))
        bowl.addLine(to: CGPoint(x:34,y:56))
        bowl.addLine(to: CGPoint(x:-34,y:56))
        bowl.addLine(to: CGPoint(x:-12,y:43))
        bowl.addLine(to: CGPoint(x:-12,y:24))
        bowl.addCurve(to: CGPoint(x:-55,y:-70), controlPoint1: CGPoint(x:-42,y:10), controlPoint2: CGPoint(x:-51,y:-10))
        bowl.close()
        let gold = [0xbe541b,0xffc024,0xfff7ad,0xffb706,0xc56506,0xffdf48]
        facet(c, bowl, gold, (-56,-40),(53,-31))
        stroke(c, bowl, UIColor(0xffd455), 1.4)
        let rim = UIBezierPath(roundedRect:CGRect(x:-59,y:-75,width:118,height:11),cornerRadius:4)
        facet(c, rim, gold)
        stroke(c, rim, UIColor(0xfff2b6), 1.3)
        let foot = UIBezierPath(roundedRect:CGRect(x:-41,y:55,width:82,height:25),cornerRadius:5)
        facet(c, foot, [0x190d3f,0x563480,0x110728],(-38,58),(28,67))
        facet(c, shape([(-22,61),(22,61),(22,73),(-22,73)]), gold,(-22,61),(22,73))
        for x: CGFloat in [-25,-5] {
            polygon(c, [(x,-9),(x+13,-40),(x+28,-40),(x+15,-9)], UIColor(0x572218))
        }
    }
}

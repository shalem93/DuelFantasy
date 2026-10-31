import SwiftUI
import UIKit

/// Sport-specific artwork for missing headshots, shared by every player portrait.
struct PlayerPortraitFallback: View {
    let playerID: String
    let label: String
    let color: Color
    let size: CGFloat

    private var sport: String { String(playerID.prefix { $0 != "-" }).lowercased() }

    var body: some View {
        ZStack {
            switch sport {
            case "nba", "wnba", "ncaam", "ncaab":
                BasketballJersey().fill(color.gradient)
                    .overlay {
                        BasketballJerseyTrim().stroke(.white.opacity(0.7), style: StrokeStyle(lineWidth: size * 0.022, lineCap: .round))
                    }
                    .padding(size * 0.13)
                jerseyLabel
            case "ufc":
                mmaGlove.padding(size * 0.14)
            case "nascar":
                racingHelmet.padding(size * 0.11)
            default:
                PlayerJersey().fill(color).padding(size * 0.13)
                jerseyLabel
            }
        }
        .frame(width: size, height: size)
        .background {
            if let luminance = colorLuminance, luminance > 0.8 {
                RoundedRectangle(cornerRadius: size * 0.25)
                    .fill(Color(uiColor: .systemGray4))
            }
        }
    }

    private var jerseyLabel: some View {
        Text(label)
            .font(.system(size: (size * 0.23).rounded(), weight: .black, design: .rounded))
            .lineLimit(1).minimumScaleFactor(0.4)
            .frame(width: size * 0.34, height: size * 0.32)
            .foregroundStyle(jerseyLabelColor).offset(y: size * 0.06)
    }

    private var jerseyLabelColor: Color {
        guard let luminance = colorLuminance else { return .white }
        // Use fixed black or white ink based on contrast with the jersey, in either app theme.
        let blackContrast = (luminance + 0.05) / 0.05
        let whiteContrast = 1.05 / (luminance + 0.05)
        return blackContrast >= whiteContrast ? .black : .white
    }

    private var colorLuminance: Double? {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        func linear(_ channel: CGFloat) -> Double {
            let value = Double(channel)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    private var mmaGlove: some View {
        ZStack {
            MMAGlove().fill(color.gradient)
            GeometryReader { proxy in
                let w = proxy.size.width
                let h = proxy.size.height
                // Separate knuckle pads and the wrist wrap distinguish an MMA glove.
                ForEach(0..<4) { index in
                    RoundedRectangle(cornerRadius: w * 0.035)
                        .fill(.white.opacity(0.28))
                        .frame(width: w * 0.10, height: h * 0.16)
                        .position(x: w * (0.28 + Double(index) * 0.135), y: h * 0.25)
                }
                RoundedRectangle(cornerRadius: w * 0.045)
                    .fill(DuelStyle.ink.opacity(0.85))
                    .frame(width: w * 0.46, height: h * 0.18)
                    .overlay {
                        Capsule().fill(.white.opacity(0.8)).frame(width: w * 0.25, height: h * 0.025)
                    }
                    .position(x: w * 0.49, y: h * 0.86)
                Capsule().fill(.white.opacity(0.45))
                    .frame(width: w * 0.035, height: h * 0.18)
                    .rotationEffect(.degrees(28))
                    .position(x: w * 0.77, y: h * 0.52)
            }
        }
        .rotationEffect(.degrees(-10))
    }

    private var racingHelmet: some View {
        ZStack {
            RacingHelmet().fill(color.gradient)
            RacingHelmetVisor().fill(DuelStyle.ink)
                .overlay {
                    RacingHelmetVisor().stroke(.white.opacity(0.65), lineWidth: size * 0.015)
                }
            GeometryReader { proxy in
                let w = proxy.size.width
                let h = proxy.size.height
                Capsule().fill(.white.opacity(0.8))
                    .frame(width: w * 0.08, height: h * 0.19)
                    .rotationEffect(.degrees(-27))
                    .position(x: w * 0.49, y: h * 0.17)
                Capsule().fill(.white.opacity(0.3))
                    .frame(width: w * 0.22, height: h * 0.025)
                    .rotationEffect(.degrees(-7))
                    .position(x: w * 0.69, y: h * 0.40)
                Circle().fill(.white.opacity(0.7))
                    .frame(width: w * 0.07, height: h * 0.07)
                    .position(x: w * 0.35, y: h * 0.44)
                ForEach(0..<2) { index in
                    Capsule().fill(DuelStyle.ink.opacity(0.65))
                        .frame(width: w * 0.13, height: h * 0.035)
                        .position(x: w * 0.81, y: h * (0.76 + Double(index) * 0.075))
                }
            }
        }
    }
}

private struct PlayerJersey: Shape {
    func path(in rect: CGRect) -> Path {
        let points: [CGPoint] = [.init(x: 0.30, y: 0.06), .init(x: 0.40, y: 0.13), .init(x: 0.60, y: 0.13),
            .init(x: 0.70, y: 0.06), .init(x: 1, y: 0.25), .init(x: 0.85, y: 0.47), .init(x: 0.73, y: 0.39),
            .init(x: 0.73, y: 0.94), .init(x: 0.27, y: 0.94), .init(x: 0.27, y: 0.39),
            .init(x: 0.15, y: 0.47), .init(x: 0, y: 0.25)]
        var path = Path()
        path.addLines(points.map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height) })
        path.closeSubpath()
        return path
    }
}

private struct BasketballJersey: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: .init(x: 0.22, y: 0.06))
        path.addLine(to: .init(x: 0.35, y: 0.025))
        path.addCurve(to: .init(x: 0.65, y: 0.025), control1: .init(x: 0.38, y: 0.29), control2: .init(x: 0.62, y: 0.29))
        path.addLine(to: .init(x: 0.78, y: 0.06))
        path.addQuadCurve(to: .init(x: 0.88, y: 0.40), control: .init(x: 0.72, y: 0.30))
        path.addLine(to: .init(x: 0.84, y: 0.95))
        path.addQuadCurve(to: .init(x: 0.16, y: 0.95), control: .init(x: 0.50, y: 0.99))
        path.addLine(to: .init(x: 0.12, y: 0.40))
        path.addQuadCurve(to: .init(x: 0.22, y: 0.06), control: .init(x: 0.28, y: 0.30))
        path.closeSubpath()
        return path.inUnitRect(rect)
    }
}

private struct BasketballJerseyTrim: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: .init(x: 0.35, y: 0.025))
        path.addCurve(to: .init(x: 0.65, y: 0.025), control1: .init(x: 0.38, y: 0.29), control2: .init(x: 0.62, y: 0.29))
        path.move(to: .init(x: 0.22, y: 0.06))
        path.addQuadCurve(to: .init(x: 0.12, y: 0.40), control: .init(x: 0.28, y: 0.30))
        path.move(to: .init(x: 0.78, y: 0.06))
        path.addQuadCurve(to: .init(x: 0.88, y: 0.40), control: .init(x: 0.72, y: 0.30))
        path.move(to: .init(x: 0.18, y: 0.88))
        path.addLine(to: .init(x: 0.82, y: 0.88))
        return path.inUnitRect(rect)
    }
}

private struct MMAGlove: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: .init(x: 0.23, y: 0.76))
        path.addQuadCurve(to: .init(x: 0.15, y: 0.47), control: .init(x: 0.10, y: 0.65))
        path.addLine(to: .init(x: 0.15, y: 0.23))
        path.addQuadCurve(to: .init(x: 0.28, y: 0.13), control: .init(x: 0.15, y: 0.10))
        path.addQuadCurve(to: .init(x: 0.42, y: 0.08), control: .init(x: 0.31, y: 0.03))
        path.addQuadCurve(to: .init(x: 0.56, y: 0.06), control: .init(x: 0.48, y: 0.00))
        path.addQuadCurve(to: .init(x: 0.74, y: 0.15), control: .init(x: 0.72, y: 0.01))
        path.addQuadCurve(to: .init(x: 0.80, y: 0.37), control: .init(x: 0.85, y: 0.18))
        path.addLine(to: .init(x: 0.78, y: 0.44))
        path.addQuadCurve(to: .init(x: 0.95, y: 0.44), control: .init(x: 0.92, y: 0.30))
        path.addQuadCurve(to: .init(x: 0.86, y: 0.66), control: .init(x: 1.00, y: 0.50))
        path.addQuadCurve(to: .init(x: 0.72, y: 0.79), control: .init(x: 0.81, y: 0.76))
        path.addLine(to: .init(x: 0.72, y: 0.95))
        path.addQuadCurve(to: .init(x: 0.26, y: 0.95), control: .init(x: 0.49, y: 1.00))
        path.closeSubpath()
        return path.inUnitRect(rect)
    }
}

private struct RacingHelmet: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: .init(x: 0.13, y: 0.74))
        path.addCurve(to: .init(x: 0.40, y: 0.06), control1: .init(x: 0.01, y: 0.47), control2: .init(x: 0.09, y: 0.12))
        path.addCurve(to: .init(x: 0.94, y: 0.38), control1: .init(x: 0.68, y: -0.04), control2: .init(x: 0.90, y: 0.14))
        path.addLine(to: .init(x: 0.76, y: 0.40))
        path.addLine(to: .init(x: 0.86, y: 0.67))
        path.addLine(to: .init(x: 0.98, y: 0.73))
        path.addLine(to: .init(x: 0.96, y: 0.90))
        path.addLine(to: .init(x: 0.32, y: 0.94))
        path.addQuadCurve(to: .init(x: 0.13, y: 0.74), control: .init(x: 0.17, y: 0.91))
        path.closeSubpath()
        return path.inUnitRect(rect)
    }
}

private struct RacingHelmetVisor: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: .init(x: 0.40, y: 0.32))
        path.addQuadCurve(to: .init(x: 0.94, y: 0.36), control: .init(x: 0.65, y: 0.28))
        path.addLine(to: .init(x: 0.85, y: 0.58))
        path.addLine(to: .init(x: 0.44, y: 0.55))
        path.addQuadCurve(to: .init(x: 0.40, y: 0.32), control: .init(x: 0.33, y: 0.47))
        path.closeSubpath()
        return path.inUnitRect(rect)
    }
}

private extension Path {
    func inUnitRect(_ rect: CGRect) -> Path {
        applying(CGAffineTransform(a: rect.width, b: 0, c: 0, d: rect.height, tx: rect.minX, ty: rect.minY))
    }
}

import SwiftUI

/// The display face is reserved for short titles. Body copy keeps the
/// user's preferred system metrics, and scores use tabular figures.
extension Font {
    static func duelDisplay(_ size: CGFloat, relativeTo style: Font.TextStyle = .title3) -> Font {
        .custom("AvenirNextCondensed-BoldItalic", size: size, relativeTo: style)
    }

    static func duelScore(_ style: Font.TextStyle) -> Font {
        .system(style, weight: .black).width(.condensed).monospacedDigit()
    }
}

struct DuelStripes: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width / 7
        for x in [0, 3] {
            let start = CGFloat(x) * w
            path.move(to: CGPoint(x: start, y: rect.height))
            path.addLine(to: CGPoint(x: start + 2*w, y: 0))
            path.addLine(to: CGPoint(x: start + 4*w, y: 0))
            path.addLine(to: CGPoint(x: start + 2*w, y: rect.height))
            path.closeSubpath()
        }
        return path
    }
}

struct DuelMasthead: View {
    let title: String
    var body: some View {
        HStack(spacing: 6) {
            DuelStripes().fill(DuelStyle.purple).frame(width: 20, height: 18)
            if title == "DuelFantasy" {
                Text("DUEL\(Text("FANTASY").foregroundStyle(DuelStyle.purple))")
                    .font(.duelDisplay(26, relativeTo: .headline))
            } else {
                Text(title.uppercased()).font(.duelDisplay(24, relativeTo: .headline))
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .lineLimit(1).minimumScaleFactor(0.75)
        .accessibilityElement(children: .ignore).accessibilityLabel(title)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A field of angled lanes and concentric track markings. Render at the
/// card's dimensions so artwork never changes a title's available width.
struct DuelHeroBackground: View {
    var body: some View {
        LinearGradient(colors: [DuelStyle.ink, Color(red: 0.135, green: 0.096, blue: 0.32),
                                Color(red: 0.31, green: 0.14, blue: 0.68)],
                       startPoint: .leading, endPoint: .trailing)
            .overlay {
                Canvas { context, size in
                    let width = size.width, height = size.height
                    for (offset, opacity) in [(0.22, 0.12), (0.13, 0.20), (0.04, 0.30)] {
                        let x = width * (1 - offset)
                        var lane = Path()
                        lane.move(to: CGPoint(x: x, y: 0))
                        lane.addLine(to: CGPoint(x: x + width * 0.075, y: 0))
                        lane.addLine(to: CGPoint(x: x - width * 0.145, y: height))
                        lane.addLine(to: CGPoint(x: x - width * 0.22, y: height))
                        lane.closeSubpath()
                        context.fill(lane, with: .color(DuelStyle.violet.opacity(opacity)))
                    }
                    for i in 0..<7 {
                        let r = width * 0.21 + CGFloat(i) * 7
                        let track = CGRect(x: width * 1.04 - r, y: height * 0.92 - r, width: r * 2, height: r * 2)
                        context.stroke(Path(ellipseIn: track), with: .color(.white.opacity(i == 2 ? 0.15 : 0.09)), lineWidth: i == 2 ? 2 : 0.8)
                    }
                }
            }
            .clipped().accessibilityHidden(true)
    }
}

struct DuelSportIcon: View {
    let sport: String
    var selected = false

    private var appearance: (symbol: String, color: Color) {
        switch sport.uppercased() {
        case "NCAAM", "NCAAB", "NBA", "WNBA": ("basketball.fill", .orange)
        case "CFB", "NCAAF", "NFL": ("american.football.fill", Color(light: .brown, dark: .orange))
        case "MLB": ("baseball.fill", .red)
        case "NHL": ("hockey.puck.fill", .cyan)
        case "EPL", "UCL", "WC", "SOC", "MLS": ("soccerball", .green)
        case "ATP", "WTA", "TENNIS": ("tennisball.fill", Color(light: .teal, dark: DuelStyle.lime))
        case "PGA", "GOLF": ("figure.golf", .green)
        case "UFC", "MMA": ("figure.boxing", .red)
        case "NASCAR": ("flag.checkered.2.crossed", .orange)
        case "LIVE": ("dot.radiowaves.left.and.right", DuelStyle.live)
        case "FINAL": ("flag.checkered", DuelStyle.purple)
        case "MY PICKS": ("checkmark.seal.fill", DuelStyle.purple)
        default: ("square.grid.2x2.fill", DuelStyle.purple)
        }
    }

    var body: some View {
        Image(systemName: appearance.symbol)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(selected ? DuelStyle.lime : appearance.color)
            .accessibilityHidden(true)
    }
}

struct DuelSportPill: View {
    let label: String
    let selected: Bool
    var count: Int? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                DuelSportIcon(sport: label, selected: selected).font(.subheadline.weight(.bold))
                Text(label).font(.subheadline.weight(.heavy)).fontWidth(.condensed)
                if let count {
                    Text(count.formatted()).font(.caption2.bold().monospacedDigit())
                        .foregroundStyle(selected ? DuelStyle.lime : .secondary)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 13).padding(.vertical, 9)
            .foregroundStyle(selected ? .white : .primary)
            .background(selected ? DuelStyle.ink : Color.card, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? DuelStyle.purple : DuelStyle.border, lineWidth: selected ? 1.5 : 1))
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// Underlined tabs keep the active destination distinct from filter chips.
struct DuelTabLabel: View {
    let title: String
    let icon: String
    let selected: Bool
    @Environment(\.dynamicTypeSize) private var textSize
    var body: some View {
        HStack(spacing: 6) {
            if !textSize.isAccessibilitySize {
                Image(systemName: icon).font(.caption.bold()).accessibilityHidden(true)
            }
            Text(title).font(.subheadline.weight(.heavy)).fontWidth(.condensed)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(selected ? DuelStyle.purple : .secondary)
        .padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 44)
        .overlay(alignment: .bottom) {
            Rectangle().fill(selected ? DuelStyle.purple : DuelStyle.border).frame(height: selected ? 3 : 1)
        }
        .contentShape(Rectangle())
    }
}

struct DFSSportRail: View {
    let sports: [DFSSport]
    let eligibleCount: Int
    @Binding var selected: DFSSport
    @Binding var expanded: Bool

    var body: some View {
        HStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(sports, id: \.self) { sport in
                            DuelSportPill(label: displaySportLabel(sport.rawValue), selected: sport == selected) {
                                Haptics.light()
                                selected = sport
                            }.id(sport)
                        }
                    }
                    .padding(.leading, 16).padding(.trailing, 6)
                }
                .onChange(of: selected, initial: true) { _, sport in
                    proxy.scrollTo(sport)
                }
                .onChange(of: sports) { _, _ in proxy.scrollTo(selected) }
            }
            if expanded || sports.count < eligibleCount {
                Button {
                    Haptics.light()
                    expanded.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: expanded ? "minus" : "plus")
                        if !expanded { Text((eligibleCount - sports.count).formatted()) }
                    }
                    .font(.caption.weight(.black))
                    .frame(minWidth: 44, minHeight: 36)
                    .foregroundStyle(DuelStyle.purple)
                    .background(DuelStyle.purple.opacity(0.12), in: Capsule())
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "Show fewer sports" : "Show \(eligibleCount - sports.count) more sports")
            }
        }
        .padding(.trailing, 12)
        .padding(.vertical, 5)
    }
}

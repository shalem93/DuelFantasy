import SwiftUI

/// Shared visual language for the lobby, player cards and competitive profiles.
enum DuelStyle {
    /// Opaque logo purple for filled controls and outgoing messages in both themes.
    static let logoPurple = Color(red: 0.48, green: 0.23, blue: 0.93)
    static let purple = Color(light: Color(red: 0.43, green: 0.18, blue: 0.88),
                              dark: Color(red: 0.70, green: 0.54, blue: 1))
    static let violet = Color(red: 0.49, green: 0.25, blue: 0.96)
    static let lime = Color(red: 0.81, green: 0.97, blue: 0.38)
    static let ink = Color(red: 0.075, green: 0.065, blue: 0.14)
    static let page = Color(light: Color(red: 0.96, green: 0.96, blue: 0.985),
                            dark: Color(red: 0.055, green: 0.05, blue: 0.08))
    static let border = Color.primary.opacity(0.08)
}

struct DuelHeroBackground: View {
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                LinearGradient(colors: [DuelStyle.ink, Color(red: 0.19, green: 0.11, blue: 0.34)],
                               startPoint: .leading, endPoint: .trailing)
                Path { path in
                    for offset in stride(from: -100.0, through: Double(geometry.size.width) + 200, by: 48) {
                        path.move(to: CGPoint(x: offset, y: 0))
                        path.addLine(to: CGPoint(x: offset - 100, y: geometry.size.height))
                    }
                }.stroke(.white.opacity(0.035), lineWidth: 1)
                Circle().stroke(DuelStyle.violet.opacity(0.35), lineWidth: 36)
                    .frame(width: 180, height: 180)
                    .position(x: geometry.size.width + 20, y: 16)
            }
        }
        .accessibilityHidden(true)
    }
}

struct DuelEyebrow: View {
    let text: String
    var color: Color = DuelStyle.purple
    var body: some View {
        Text(text.uppercased()).font(.caption2.weight(.heavy)).tracking(1.6).foregroundStyle(color)
    }
}

struct DuelSectionHeading: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.title3.weight(.heavy))
            if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DuelPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.bold))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(.white)
            .background(enabled ? DuelStyle.violet : Color.gray)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

struct DuelAvatar: View {
    let name: String
    var size: CGFloat = 44
    var url: URL? = nil
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.32)
                .fill(LinearGradient(colors: [DuelStyle.violet, Color(red: 0.25, green: 0.10, blue: 0.50)], startPoint: .topLeading, endPoint: .bottomTrailing))
            Text(String(name.prefix(2)).uppercased())
                .font(.system(size: size * 0.32, weight: .black, design: .rounded)).foregroundStyle(.white)
            if let url {
                AsyncImage(url: url) { image in image.resizable().scaledToFill() } placeholder: { Color.clear }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.32))
        .accessibilityHidden(true)
    }
}

/// A real performance summary, never a fabricated trend or projection.
struct PlayerFormCard: View {
    let scores: [Double] // newest first, completed games only
    var body: some View {
        let recent = Array(scores.prefix(5))
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    DuelSectionHeading(title: "Recent form", subtitle: "Last \(recent.count) completed \(recent.count == 1 ? "game" : "games") · fantasy points")
                    Text(String(format: "%.1f", recent.reduce(0, +) / Double(recent.count)))
                        .font(.title2.weight(.heavy).monospacedDigit()).foregroundStyle(DuelStyle.purple)
                    Text("AVG").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                }
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(Array(recent.reversed().enumerated()), id: \.offset) { index, score in
                        VStack(spacing: 6) {
                            Text(String(format: "%.1f", score)).font(.caption.weight(.bold).monospacedDigit())
                            RoundedRectangle(cornerRadius: 5)
                                .fill(index == recent.count - 1 ? DuelStyle.violet : DuelStyle.purple.opacity(0.24))
                                .frame(height: max(4, 42 * max(0, score) / max(1, recent.max() ?? 1)))
                            Text(index == recent.count - 1 ? "LATEST" : "−\(recent.count - 1 - index)")
                                .font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(16).background(Color.card, in: RoundedRectangle(cornerRadius: 20))
            .accessibilityElement(children: .combine)
        }
    }
}

struct DuelPickemHero: View {
    let name: String
    let rr: Int
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                DuelEyebrow(text: "DuelFantasy / Pick’em", color: DuelStyle.lime)
                Spacer(minLength: 4)
                Image(systemName: "bolt.shield.fill").foregroundStyle(DuelStyle.lime)
            }
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                : AnyLayout(HStackLayout(alignment: .bottom, spacing: 16))
            layout {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Back your picks.")
                        .font(.title.weight(.black)).fontWidth(.condensed)
                    Text(name.isEmpty ? "Your next win starts here." : "Make your move, \(name).")
                        .font(.subheadline).foregroundStyle(.white.opacity(0.75))
                        .lineLimit(2)
                }
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                VStack(alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                    Text(rr.formatted()).font(.title.weight(.heavy).monospacedDigit()).foregroundStyle(DuelStyle.lime)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text("TOTAL RR").font(.caption2.weight(.bold)).foregroundStyle(.white.opacity(0.7))
                }.layoutPriority(1)
            }
            Text("Pick winners. Climb the rankings. No real money.")
                .font(.caption).foregroundStyle(.white.opacity(0.7))
        }
        .foregroundStyle(.white).padding(20)
        .background(DuelHeroBackground()).clipShape(RoundedRectangle(cornerRadius: 24))
    }
}

struct DuelProfileHero<Avatar: View>: View {
    let name: String
    var subtitle: String = "Your competitive identity"
    let rr: Int
    let breakdown: [(String, Int)]
    @ViewBuilder var avatar: () -> Avatar
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            DuelEyebrow(text: "DuelFantasy / Player card", color: DuelStyle.lime)
            HStack(spacing: 16) {
                avatar()
                VStack(alignment: .leading, spacing: 6) {
                    Text(name).font(.title2.weight(.heavy)).foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle).font(.caption).foregroundStyle(.white.opacity(0.72))
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(rr.formatted()).font(.system(.largeTitle, design: .rounded, weight: .black).monospacedDigit())
                    .foregroundStyle(DuelStyle.lime)
                Text("TOTAL RR").font(.caption2.weight(.heavy)).tracking(1).foregroundStyle(.white.opacity(0.7))
                Spacer(minLength: 0)
                Image(systemName: "trophy.fill").foregroundStyle(DuelStyle.lime)
            }
            if !breakdown.isEmpty {
                Rectangle().fill(.white.opacity(0.14)).frame(height: 1)
                HStack(spacing: 12) {
                    ForEach(Array(breakdown.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.0).font(.caption).foregroundStyle(.white.opacity(0.7))
                            Text("\(item.1 >= 0 ? "+" : "")\(item.1)")
                                .font(.headline.monospacedDigit()).foregroundStyle(item.1 >= 0 ? DuelStyle.lime : Color(red: 1, green: 0.65, blue: 0.70))
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }.padding(22).background(DuelHeroBackground()).clipShape(RoundedRectangle(cornerRadius: 24))
    }
}

/// Compact, directly selectable navigation shared by league and stat views.
struct DuelSegmentedControl<Selection: Hashable>: View {
    let options: [Selection]
    @Binding var selection: Selection
    let title: (Selection) -> String

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.self) { option in
                Button {
                    Haptics.light()
                    selection = option
                } label: {
                    Text(title(option))
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(selection == option ? DuelStyle.lime : Color.secondary)
                        .background(selection == option ? DuelStyle.ink : .clear, in: RoundedRectangle(cornerRadius: 12))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == option ? [.isSelected] : [])
            }
        }
        .padding(4)
        .background(DuelStyle.purple.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
    }
}

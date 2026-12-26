import SwiftUI

/// One box-score stat rendered as a "value LABEL" capsule chip.
struct DFSStatChip: Hashable {
    let value: String
    let label: String
}

/// Horizontally scrollable row of stat chips — the pretty replacement for
/// the old cramped "2-11 Rec"-style single-line stat strings. Used by the
/// live leaderboard box scores, the Your Lineup card, and Past Results
/// standings for football and soccer.
struct DFSStatChipsRow: View {
    let chips: [DFSStatChip]
    var emptyText: String = "No stats yet"

    var body: some View {
        if chips.isEmpty {
            Text(emptyText)
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(chips, id: \.self) { chip in
                        HStack(spacing: 3) {
                            Text(chip.value)
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.primary)
                            Text(chip.label)
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Capsule())
                    }
                }
                .padding(.vertical, 1)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
    }
}

enum DFSStatChipBuilder {
    /// Hockey chips from ESPNNHLDFSLiveScoringProvider's mapping. Skaters:
    /// fgm=G, fga=A, threePM=SOG, threePA=BLK, ftm=PP points, fta=SH
    /// points. Goalies (minutes == "G"): points=SV, rebounds=GA,
    /// assists=W, steals=SO. Every scoring stat gets a chip so a 1.3 reads
    /// as "1 BLK" instead of an unexplained number.
    static func hockey(_ stats: DFSPlayerLiveStats, isGoalie: Bool) -> [DFSStatChip] {
        if isGoalie || stats.minutes == "G" {
            var chips = [
                DFSStatChip(value: "\(stats.points)", label: "SV"),
                DFSStatChip(value: "\(stats.rebounds)", label: "GA"),
            ]
            if stats.assists > 0 { chips.append(DFSStatChip(value: "✓", label: "WIN")) }
            if stats.steals > 0 { chips.append(DFSStatChip(value: "✓", label: "SHUTOUT")) }
            return chips
        }
        var chips = [
            DFSStatChip(value: "\(stats.fgm)", label: "G"),
            DFSStatChip(value: "\(stats.fga)", label: "A"),
            DFSStatChip(value: "\(stats.threePM)", label: "SOG"),
            DFSStatChip(value: "\(stats.threePA)", label: "BLK"),
        ]
        if stats.ftm > 0 { chips.append(DFSStatChip(value: "\(stats.ftm)", label: "PPP")) }
        if stats.fta > 0 { chips.append(DFSStatChip(value: "\(stats.fta)", label: "SHP")) }
        if stats.fgm >= 3 { chips.append(DFSStatChip(value: "✓", label: "HAT TRICK")) }
        return chips
    }

    /// Football chips from the repurposed live-stat fields (see
    /// ESPNNFLDFSLiveScoringProvider): points=passYds, rebounds=rushYds,
    /// assists=REC, steals=passTD, blocks=rushTD, turnovers=INT+FumL,
    /// fgm/fga=comp/att, threePM=recTD, fta=recYds. DST rows (named
    /// "XXX Defense"): steals=sacks, blocks=INTs, turnovers=fumbles
    /// recovered, fgm=defTDs, fta=points allowed.
    static func football(_ stats: DFSPlayerLiveStats) -> [DFSStatChip] {
        if stats.name.hasSuffix("Defense") {
            var chips = [
                DFSStatChip(value: "\(stats.steals)", label: "SACKS"),
                DFSStatChip(value: "\(stats.blocks)", label: "INT"),
                DFSStatChip(value: "\(stats.turnovers)", label: "FUM REC"),
            ]
            if stats.fgm > 0 { chips.append(DFSStatChip(value: "\(stats.fgm)", label: "TD")) }
            chips.append(DFSStatChip(value: "\(stats.fta)", label: "PTS ALLOWED"))
            return chips
        }
        var chips: [DFSStatChip] = []
        if let conversions = stats.extraStats?["2PT"], conversions > 0 {
            chips.append(DFSStatChip(value: "\(conversions)", label: "2PT"))
        }
        // Kickers: field goals / extra points ride in extraStats.
        if let ex = stats.extraStats, ex["FGM"] != nil || ex["XPM"] != nil {
            chips.append(DFSStatChip(value: "\(ex["FGM"] ?? 0)/\(ex["FGA"] ?? 0)", label: "FG"))
            chips.append(DFSStatChip(value: "\(ex["XPM"] ?? 0)/\(ex["XPA"] ?? 0)", label: "XP"))
            return chips
        }
        if stats.fga > 0 || stats.points != 0 {
            chips.append(DFSStatChip(value: "\(stats.fgm)/\(stats.fga)", label: "CMP"))
            chips.append(DFSStatChip(value: "\(stats.points)", label: "PASS YDS"))
            if stats.steals > 0 { chips.append(DFSStatChip(value: "\(stats.steals)", label: "PASS TD")) }
        }
        if stats.rebounds != 0 || stats.blocks > 0 || (stats.extraStats?["CAR"] ?? 0) > 0 {
            if let car = stats.extraStats?["CAR"], car > 0 {
                chips.append(DFSStatChip(value: "\(car)", label: "CAR"))
            }
            chips.append(DFSStatChip(value: "\(stats.rebounds)", label: "RUSH YDS"))
            if stats.blocks > 0 { chips.append(DFSStatChip(value: "\(stats.blocks)", label: "RUSH TD")) }
        }
        if stats.assists > 0 || stats.fta != 0 || stats.threePM > 0 {
            chips.append(DFSStatChip(value: "\(stats.assists)", label: "REC"))
            chips.append(DFSStatChip(value: "\(stats.fta)", label: "REC YDS"))
            if stats.threePM > 0 { chips.append(DFSStatChip(value: "\(stats.threePM)", label: "REC TD")) }
        }
        if let ret = stats.extraStats?["RETTD"], ret > 0 {
            chips.append(DFSStatChip(value: "\(ret)", label: "RET TD"))
        }
        // DK yardage bonuses, +3 each at 300 pass / 100 rush / 100 rec. The
        // fields are the same ones the chips above read (points = pass yds,
        // rebounds = rush yds, fta = rec yds), so this stays in step with the
        // scorer without another stat to persist.
        var bonuses: [String] = []
        if stats.points >= 300 { bonuses.append("300 PASS") }
        if stats.rebounds >= 100 { bonuses.append("100 RUSH") }
        if stats.fta >= 100 { bonuses.append("100 REC") }
        for b in bonuses { chips.append(DFSStatChip(value: "+3", label: b)) }
        if stats.turnovers > 0 {
            // extraStats carries the INT/FUML split; older persisted stats
            // only have the combined turnovers count — fall back to "TO".
            let extras = stats.extraStats ?? [:]
            let ints = extras["INT"] ?? 0
            let fums = extras["FUML"] ?? 0
            if ints > 0 { chips.append(DFSStatChip(value: "\(ints)", label: "INT")) }
            if fums > 0 { chips.append(DFSStatChip(value: "\(fums)", label: "FUM LOST")) }
            if ints + fums == 0 { chips.append(DFSStatChip(value: "\(stats.turnovers)", label: "TO")) }
        }
        return chips
    }

    /// Soccer chips — every nonzero DK-scored stat. Field mapping:
    /// points=G, assists=A, rebounds=SOT, turnovers=SH, blocks=SV,
    /// steals=TKL, fgm=FD, ftm=YC, fta=RC; INT/CRS/SA/PAS/FC ride in
    /// extraStats.
    static func soccer(_ stats: DFSPlayerLiveStats) -> [DFSStatChip] {
        var chips: [DFSStatChip] = []
        if stats.points > 0 { chips.append(DFSStatChip(value: "\(stats.points)", label: "GOALS")) }
        if stats.assists > 0 { chips.append(DFSStatChip(value: "\(stats.assists)", label: "AST")) }
        if stats.rebounds > 0 { chips.append(DFSStatChip(value: "\(stats.rebounds)", label: "SOT")) }
        if stats.turnovers > 0 { chips.append(DFSStatChip(value: "\(stats.turnovers)", label: "SHOTS")) }
        if stats.blocks > 0 { chips.append(DFSStatChip(value: "\(stats.blocks)", label: "SAVES")) }
        if stats.steals > 0 { chips.append(DFSStatChip(value: "\(stats.steals)", label: "TKL")) }
        let extras = stats.extraStats ?? [:]
        let extraLabels: [(key: String, label: String)] = [
            ("INT", "INT"), ("CRS", "CROSSES"), ("SA", "SHOT AST"),
            ("PAS", "PASSES"), ("FC", "FOULS"),
        ]
        for pair in extraLabels {
            if let v = extras[pair.key], v > 0 {
                chips.append(DFSStatChip(value: "\(v)", label: pair.label))
            }
        }
        if stats.fgm > 0 { chips.append(DFSStatChip(value: "\(stats.fgm)", label: "FLS DRAWN")) }
        if stats.ftm > 0 { chips.append(DFSStatChip(value: "\(stats.ftm)", label: "YC")) }
        if stats.fta > 0 { chips.append(DFSStatChip(value: "\(stats.fta)", label: "RC")) }
        return chips
    }
}

/// Basketball expanded-lineup box score, two pages: PTS REB AST STL BLK,
/// then 3PM TO DD TD. Shared by the live contest and settled standings.
enum DFSHoopsBox {
    static func columns(page: Int) -> [(label: String, width: CGFloat)] {
        page == 0
            ? [("PTS", 28), ("REB", 28), ("AST", 28), ("STL", 24), ("BLK", 24)]
            : [("3PM", 28), ("TO", 28), ("DD", 28), ("TD", 28)]
    }

    static func value(_ label: String, _ s: DFSPlayerLiveStats) -> String {
        let doubles = [s.points, s.rebounds, s.assists, s.steals, s.blocks].filter { $0 >= 10 }.count
        switch label {
        case "PTS": return "\(s.points)"
        case "REB": return "\(s.rebounds)"
        case "AST": return "\(s.assists)"
        case "STL": return "\(s.steals)"
        case "BLK": return "\(s.blocks)"
        case "3PM": return "\(s.threePM)"
        case "TO": return "\(s.turnovers)"
        case "DD": return doubles >= 2 ? "✓" : "-"
        case "TD": return doubles >= 3 ? "✓" : "-"
        default: return "-"
        }
    }
}

/// Header: ‹ labels ›. Rows: blank space where the chevrons sit so the
/// columns line up.
struct DFSHoopsHeader: View {
    @Binding var page: Int
    private let brandPurple = Color(red: 0.48, green: 0.23, blue: 0.93)

    var body: some View {
        HStack(spacing: 0) {
            chevron(left: true)
            ForEach(DFSHoopsBox.columns(page: page), id: \.label) { col in
                Text(col.label).frame(width: col.width, alignment: .trailing)
            }
            chevron(left: false)
        }
    }

    private func chevron(left: Bool) -> some View {
        let enabled = left ? page > 0 : page < 1
        return Button {
            Haptics.light()
            withAnimation(.easeInOut(duration: 0.15)) { page = left ? 0 : 1 }
        } label: {
            Image(systemName: left ? "chevron.left" : "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(enabled ? brandPurple : Color(.systemGray4))
                .frame(width: 14, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

struct DFSHoopsCells: View {
    let page: Int
    let text: (String) -> String
    private let brandPurple = Color(red: 0.48, green: 0.23, blue: 0.93)

    var body: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: 14, height: 1)
            ForEach(DFSHoopsBox.columns(page: page), id: \.label) { col in
                let t = text(col.label)
                Text(t)
                    .foregroundStyle(t == "✓" ? brandPurple : Color.primary)
                    .frame(width: col.width, alignment: .trailing)
            }
            Color.clear.frame(width: 14, height: 1)
        }
    }
}

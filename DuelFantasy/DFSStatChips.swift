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

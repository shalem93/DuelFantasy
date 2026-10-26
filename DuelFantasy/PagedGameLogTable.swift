import SwiftUI

/// One stat column in a player-sheet game log. `value` feeds averages and
/// the default cell; `display` overrides the cell (IP strings, W/L, CS);
/// `tint` colors a cell (goals purple, cards yellow/red).
struct GameLogColumn {
    let label: String
    var width: CGFloat = 30
    var decimals = true
    let value: (DFSPlayerGameLog) -> Double
    var display: ((DFSPlayerGameLog) -> String)? = nil
    var tint: ((DFSPlayerGameLog) -> Color?)? = nil

    func text(_ g: DFSPlayerGameLog) -> String { display?(g) ?? "\(Int(value(g)))" }
}

extension GameLogColumn {
    /// Categories at 10+ among PTS/REB/AST/STL/BLK (DK's double-double rule).
    static func doubleDigitCats(_ g: DFSPlayerGameLog) -> Int {
        [g.points, g.rebounds, g.assists, g.steals, g.blocks].filter { $0 >= 10 }.count
    }

    /// NBA/NCAAB/WNBA: two pages of five — MIN PTS REB AST STL, then
    /// BLK 3PM TO DD TD.
    static let basketball: [GameLogColumn] = [
        GameLogColumn(label: "MIN", width: 32, value: { Double($0.minutes) ?? 0 }, display: { $0.minutes }),
        GameLogColumn(label: "PTS", value: { Double($0.points) }),
        GameLogColumn(label: "REB", value: { Double($0.rebounds) }),
        GameLogColumn(label: "AST", value: { Double($0.assists) }),
        GameLogColumn(label: "STL", width: 28, value: { Double($0.steals) }),
        GameLogColumn(label: "BLK", width: 28, value: { Double($0.blocks) }),
        GameLogColumn(label: "3PM", value: { Double($0.threePM) }),
        GameLogColumn(label: "TO", width: 28, value: { Double($0.turnovers) }),
        GameLogColumn(label: "DD", width: 28, value: { doubleDigitCats($0) >= 2 ? 1 : 0 },
                      display: { doubleDigitCats($0) >= 2 ? "✓" : "-" },
                      tint: { doubleDigitCats($0) >= 2 ? Color(red: 0.48, green: 0.23, blue: 0.93) : nil }),
        GameLogColumn(label: "TD", width: 28, value: { doubleDigitCats($0) >= 3 ? 1 : 0 },
                      display: { doubleDigitCats($0) >= 3 ? "✓" : "-" },
                      tint: { doubleDigitCats($0) >= 3 ? Color(red: 0.48, green: 0.23, blue: 0.93) : nil })
    ]
}

/// DATE · OPP · stat columns · FPTS table shared by the DFS and Best Ball
/// player sheets. When there are more columns than `pageSize` (soccer has
/// ~14 scoring categories) it shows a window of them with ‹ › chevrons in
/// the header and horizontal swipe, like the Best Ball matchup table —
/// the old soccer log hid most columns off-screen in a horizontal scroll.
struct PagedGameLogTable: View {
    let logs: [DFSPlayerGameLog]
    let columns: [GameLogColumn]
    let points: (DFSPlayerGameLog) -> Double
    var pageSize = 5

    @State private var page = 0
    @State private var availableWidth: CGFloat = 340
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var scaledColumn: CGFloat = 1
    private var columnScale: CGFloat { min(availableWidth < 280 ? 1.35 : 1.5, scaledColumn) }

    private var opponentWidth: CGFloat { 48 * columnScale }
    private var pointsWidth: CGFloat { 44 * columnScale }

    private var capacity: Int {
        let columnWidth = (columns.map(\.width).max() ?? 34) * columnScale
        let usable = availableWidth - dateWidth - opponentWidth - pointsWidth - 8
        let maxColumns = dynamicTypeSize.isAccessibilitySize ? min(pageSize, 2) : pageSize
        return max(1, min(maxColumns, Int(usable / columnWidth)))
    }

    private var brandPurple: Color {
        DuelStyle.purple
    }

    /// A live row's clock ("Q3 4:12") needs more room than "10/14".
    private var dateWidth: CGFloat {
        (logs.contains { ($0.extraStats?["_LIVE"] ?? 0) == 1 } ? 48 : 42) * columnScale
    }

    private var pageCount: Int {
        max(1, Int(ceil(Double(columns.count) / Double(capacity))))
    }

    /// The last page shows the final `pageSize` columns (overlapping the
    /// previous page) so the table keeps a constant width.
    private var visible: [GameLogColumn] {
        guard pageCount > 1 else { return columns }
        let start = min(page * capacity, columns.count - capacity)
        return Array(columns[start..<(start + capacity)])
    }

    var body: some View {
        let cols = visible
        VStack(spacing: 0) {
            if pageCount > 1 {
                HStack {
                    Text("GAME LOG").font(.caption2.weight(.heavy)).tracking(1)
                    Spacer()
                    chevron(left: true)
                    Text("\(page + 1)/\(pageCount)").font(.caption2.monospacedDigit())
                        .accessibilityLabel("Stats page \(page + 1) of \(pageCount)")
                    chevron(left: false)
                }.foregroundStyle(.secondary).padding(.bottom, 12)
            }
            HStack(spacing: 0) {
                Text("DATE").frame(width: dateWidth, alignment: .leading)
                Text("OPP").frame(width: opponentWidth, alignment: .leading)
                Spacer(minLength: 0)
                ForEach(cols, id: \.label) { col in
                    Text(col.label).frame(width: col.width * columnScale, alignment: .trailing)
                }
                Text("FPTS").frame(width: pointsWidth, alignment: .trailing)
            }
            .font(.caption2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(.secondary)
            .padding(.vertical, 8)
            .background(DuelStyle.purple.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))

            LazyVStack(spacing: 0) {
                ForEach(logs) { log in
                    row(log, cols)
                    if log.id != logs.last?.id {
                        Divider()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
        .onChange(of: capacity) { _, _ in page = min(page, pageCount - 1) }
        .onChange(of: columns.count) { _, _ in page = 0 }
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 25)
                .onEnded { v in
                    guard pageCount > 1,
                          abs(v.translation.width) > abs(v.translation.height) * 1.5 else { return }
                    turn(forward: v.translation.width < 0)
                }
        )
    }

    private func turn(forward: Bool) {
        let next = forward ? min(pageCount - 1, page + 1) : max(0, page - 1)
        guard next != page else { return }
        Haptics.light()
        withAnimation(.easeInOut(duration: 0.15)) { page = next }
    }

    private func chevron(left: Bool) -> some View {
        let enabled = left ? page > 0 : page < pageCount - 1
        return Button {
            turn(forward: !left)
        } label: {
            Image(systemName: left ? "chevron.left" : "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(enabled ? brandPurple : Color(.systemGray4))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(left ? "Previous stat columns" : "Next stat columns")
    }

    private func row(_ log: DFSPlayerGameLog, _ cols: [GameLogColumn]) -> some View {
            HStack(spacing: 0) {
                // "_LIVE" marks DFS's in-progress row (red date).
                let live = (log.extraStats?["_LIVE"] ?? 0) == 1
                Text(log.date)
                    .fontWeight(live ? .bold : .regular)
                    .foregroundStyle(live ? Color.red : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: dateWidth, alignment: .leading)
                Text(log.opponent)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: opponentWidth, alignment: .leading)
                Spacer(minLength: 0)
                ForEach(cols, id: \.label) { col in
                    let tint = col.tint?(log)
                    Text(col.text(log))
                        .fontWeight(tint == nil ? .regular : .semibold)
                        .foregroundStyle(tint ?? .primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(width: col.width * columnScale, alignment: .trailing)
                }
                Text(String(format: "%.1f", points(log)))
                    .font(.caption.weight(.heavy).monospacedDigit())
                    .foregroundStyle(DuelStyle.purple)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: pointsWidth, alignment: .trailing)
            }
            .font(.caption.monospacedDigit())
            .padding(.vertical, 10)
            .background((log.extraStats?["_LIVE"] ?? 0) == 1 ? Color.red.opacity(0.04) : Color.clear)
    }
}

extension GameLogColumn {
    /// Football log (NFL/CFB), the position's scoring line first: QB
    /// passing → rushing; RB rushing → receiving; WR/TE targets/receiving →
    /// rushing; lost fumbles last. Mapping from parseFootballGameLog:
    /// points=PaYd, rebounds=PaTD, assists=INT, steals=RuYd, blocks=RuTD,
    /// turnovers=REC, fgm=ReYd, fga=ReTD, threePM=FumL; CAR/TGT in
    /// extraStats (TGT is NFL-only — "-" when ESPN didn't send it).
    /// `fumbles` lets Best Ball substitute its box-score count.
    static func football(position: String, fumbles: @escaping (DFSPlayerGameLog) -> Int = { $0.threePM }) -> [GameLogColumn] {
        let car = GameLogColumn(label: "CAR", width: 28, value: { Double($0.extraStats?["CAR"] ?? 0) })
        let ruYd = GameLogColumn(label: "RuYD", width: 34, decimals: false, value: { Double($0.steals) })
        let ruTD = GameLogColumn(label: "RuTD", width: 30, value: { Double($0.blocks) })
        let tgt = GameLogColumn(label: "TGT", width: 28, value: { Double($0.extraStats?["TGT"] ?? 0) },
                                display: { $0.extraStats?["TGT"].map(String.init) ?? "-" })
        let rec = GameLogColumn(label: "REC", width: 28, value: { Double($0.turnovers) })
        let reYd = GameLogColumn(label: "ReYD", width: 34, decimals: false, value: { Double($0.fgm) })
        let reTD = GameLogColumn(label: "ReTD", width: 30, value: { Double($0.fga) })
        let fl = GameLogColumn(label: "FL", width: 24, value: { Double(fumbles($0)) },
                               tint: { fumbles($0) > 0 ? .red : nil })
        switch position.uppercased() {
        case "QB":
            return [
                GameLogColumn(label: "PaYD", width: 34, decimals: false, value: { Double($0.points) }),
                GameLogColumn(label: "PaTD", width: 30, value: { Double($0.rebounds) }),
                GameLogColumn(label: "INT", width: 24, value: { Double($0.assists) },
                              tint: { $0.assists > 0 ? .red : nil }),
                ruYd, ruTD, car, fl
            ]
        case "RB":
            return [car, ruYd, ruTD, tgt, rec, reYd, reTD, fl]
        default:
            return [tgt, rec, reYd, reTD, car, ruYd, ruTD, fl]
        }
    }

    /// Soccer outfield log, in DK scoring order: the attacking line first,
    /// then defensive work, then passing/fouls/cards. Field mapping from the
    /// soccer parser: points=G, assists=A, rebounds=SOT, turnovers=SH,
    /// threePM=TKL, fgm=YC, fga=RC; INT/CRS/SA/PAS/FD/FC in extraStats.
    static let soccerOutfield: [GameLogColumn] = {
        func ex(_ k: String) -> (DFSPlayerGameLog) -> Double { { Double($0.extraStats?[k] ?? 0) } }
        let purple = Color(red: 0.48, green: 0.23, blue: 0.93)
        return [
            GameLogColumn(label: "MIN", value: { Double($0.minutes) ?? 0 }, display: { $0.minutes.isEmpty ? "-" : $0.minutes }),
            GameLogColumn(label: "G", value: { Double($0.points) }, tint: { $0.points > 0 ? purple : nil }),
            GameLogColumn(label: "A", value: { Double($0.assists) }, tint: { $0.assists > 0 ? purple : nil }),
            GameLogColumn(label: "SOT", value: { Double($0.rebounds) }),
            GameLogColumn(label: "SH", value: { Double($0.turnovers) }),
            GameLogColumn(label: "TKL", value: { Double($0.threePM) }),
            GameLogColumn(label: "INT", value: ex("INT")),
            GameLogColumn(label: "CRS", value: ex("CRS")),
            GameLogColumn(label: "SA", value: ex("SA")),
            GameLogColumn(label: "PAS", width: 32, value: ex("PAS")),
            GameLogColumn(label: "FD", value: ex("FD")),
            GameLogColumn(label: "FC", value: ex("FC")),
            GameLogColumn(label: "YC", value: { Double($0.fgm) }, tint: { $0.fgm > 0 ? .orange : nil }),
            GameLogColumn(label: "RC", value: { Double($0.fga) }, tint: { $0.fga > 0 ? .red : nil })
        ]
    }()

    /// Goalkeeper log: saves/goals against/clean sheet/win first (the GK
    /// scoring line), then the rare outfield-style stats. blocks=SV,
    /// ftm=clean sheet; GA and W ride in extraStats.
    static let soccerKeeper: [GameLogColumn] = {
        let purple = Color(red: 0.48, green: 0.23, blue: 0.93)
        return [
            GameLogColumn(label: "MIN", value: { Double($0.minutes) ?? 0 }, display: { $0.minutes.isEmpty ? "-" : $0.minutes }),
            GameLogColumn(label: "SV", value: { Double($0.blocks) }),
            GameLogColumn(label: "GA", value: { Double($0.extraStats?["GA"] ?? 0) }),
            GameLogColumn(label: "CS", value: { Double($0.ftm) }, display: { $0.ftm > 0 ? "✓" : "-" },
                          tint: { $0.ftm > 0 ? purple : nil }),
            GameLogColumn(label: "W", value: { Double($0.extraStats?["W"] ?? 0) },
                          display: { $0.extraStats?["W"] == 1 ? "W" : "-" }),
            GameLogColumn(label: "PAS", width: 32, value: { Double($0.extraStats?["PAS"] ?? 0) }),
            GameLogColumn(label: "G", value: { Double($0.points) }, tint: { $0.points > 0 ? purple : nil }),
            GameLogColumn(label: "A", value: { Double($0.assists) }, tint: { $0.assists > 0 ? purple : nil }),
            GameLogColumn(label: "YC", value: { Double($0.fgm) }, tint: { $0.fgm > 0 ? .orange : nil }),
            GameLogColumn(label: "RC", value: { Double($0.fga) }, tint: { $0.fga > 0 ? .red : nil })
        ]
    }()
}

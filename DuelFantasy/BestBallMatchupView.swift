import SwiftUI

struct BestBallMatchupView: View {
    @Bindable var viewModel: BestBallViewModel
    let memberID: String
    let onShowAllMatchups: () -> Void
    @Environment(\.scenePhase) private var scenePhase

    private var brandPurple: Color {
        DuelStyle.purple
    }

    private var weekSelection: Binding<Int> {
        Binding(get: { viewModel.selectedWeek }, set: { week in
            viewModel.selectedWeek = week
            if let league = viewModel.currentLeague {
                viewModel.loadMatchupsForWeek(week: week, league: league)
            }
        })
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    BestBallMatchupWeekPicker(week: weekSelection, totalWeeks: viewModel.currentLeague?.totalWeeks ?? 1)
                    Spacer(minLength: 0)
                    Button(action: onShowAllMatchups) {
                        Text("All Matchups")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(brandPurple.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("bestBallAllMatchups")
                }
                .foregroundStyle(brandPurple)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(.systemBackground))

                if let matchup = viewModel.matchupForMember(memberID, week: viewModel.selectedWeek) {
                    if let title = matchup.roundTitle {
                        VStack(spacing: 4) {
                            Text(title).font(.headline).foregroundStyle(brandPurple)
                            if let weeks = matchup.scoringWeeks, weeks.lowerBound != weeks.upperBound {
                                Text("Combined score · Weeks \(weeks.lowerBound)–\(weeks.upperBound). Player details show Week \(viewModel.selectedWeek).")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(12)
                    }
                    BestBallMatchupContent(viewModel: viewModel, matchup: matchup)
                } else {
                    ContentUnavailableView("No matchup this week", systemImage: "sportscourt",
                                           description: Text(viewModel.playoffSnapshot.map { viewModel.selectedWeek > $0.regularEndWeek }
                                               == true ? "Your team has a bye or is outside this round. Open Playoffs to see the bracket."
                                               : "Choose another week or open All Matchups to see the league schedule."))
                }
            }
        }
        .navigationTitle("Week \(viewModel.selectedWeek) Matchup")
        .navigationBarTitleDisplayMode(.inline)
        .background(DuelStyle.page)
        .task(id: "\(viewModel.matchupContextKey)|\(scenePhase)") {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await viewModel.refreshMatchupPresentation()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }
}

private struct BestBallMatchupContent: View {
    @Bindable var viewModel: BestBallViewModel
    let matchup: BestBallMatchup
    @State private var detailPlayer: BBPlayerRef?
    @State private var showProjectionInfo = false
    @ScaledMetric(relativeTo: .caption) private var playerNameSize = 12.0
    @ScaledMetric(relativeTo: .caption2) private var detailSize = 10.0
    @ScaledMetric(relativeTo: .caption2) private var statSize = 10.5

    private var brandPurple: Color {
        DuelStyle.purple
    }

    private var roster1: [BestBallPick] {
        viewModel.draftState?.roster(for: matchup.member1ID) ?? []
    }

    private var roster2: [BestBallPick] {
        viewModel.draftState?.roster(for: matchup.member2ID) ?? []
    }

    private var weekScore1: BestBallWeeklyScore? {
        viewModel.weeklyScores.first(where: { $0.leagueID == viewModel.currentLeague?.id && $0.memberID == matchup.member1ID && $0.week == matchup.week })
    }

    private var weekScore2: BestBallWeeklyScore? {
        viewModel.weeklyScores.first(where: { $0.leagueID == viewModel.currentLeague?.id && $0.memberID == matchup.member2ID && $0.week == matchup.week })
    }

    private var scoringSet1: Set<String> {
        Set(weekScore1?.scoringPlayerIDs ?? [])
    }

    private var scoringSet2: Set<String> {
        Set(weekScore2?.scoringPlayerIDs ?? [])
    }

    var body: some View {
        VStack(spacing: 0) {
            scoreBanner
            weekInfoBar
            positionComparison
            benchComparison
            if ["NFL", "NBA"].contains(sport) {
                Button { showProjectionInfo = true } label: {
                    Label("About projections", systemImage: "info.circle").font(.caption).padding(12)
                }.tint(brandPurple)
            }
        }
        .sheet(item: $detailPlayer) { ref in
            BestBallPlayerDetailSheet(viewModel: viewModel, player: ref)
        }
        .alert("Projections & live estimates", isPresented: $showProjectionInfo) {
            Button("Got it", role: .cancel) { }
        } message: {
            Text("NFL uses Sleeper's weekly player projections; NBA uses ESPN projected per-game stats and the week's schedule, scored with your league's rules. Live estimates add points earned to the pregame scoring pace for time remaining. They don't predict injuries, usage changes, overtime, or bonuses. Final points stay actual. A dash means data is unavailable.")
        }
    }

    // MARK: - Score Banner

    private var scoreBanner: some View {
        VStack(spacing: 14) {
            HStack {
                DuelEyebrow(text: "Head to head", color: DuelStyle.lime)
                Spacer()
                Text("Week \(matchup.week)").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
            }
            HStack(alignment: .center) {
                teamColumn(memberID: matchup.member1ID, score: matchup.member1Score, weekScore: weekScore1)

                // VS divider
                VStack(spacing: 4) {
                    if matchup.winnerID == matchup.member1ID {
                        Image(systemName: "arrowtriangle.left.fill")
                            .font(.caption2)
                            .foregroundStyle(DuelStyle.lime)
                    } else if matchup.winnerID == matchup.member2ID {
                        Image(systemName: "arrowtriangle.right.fill")
                            .font(.caption2)
                            .foregroundStyle(DuelStyle.lime)
                    }
                    Text("VS")
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(.white.opacity(0.6))
                }

                teamColumn(memberID: matchup.member2ID, score: matchup.member2Score, weekScore: weekScore2)
            }
        }
        .padding(20)
        .foregroundStyle(.white)
        .background(DuelHeroBackground())
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 16)
    }

    /// One side of the banner; tapping it opens that team's roster, the same
    /// screen a Standings row opens.
    private func teamColumn(memberID: String, score: Double, weekScore: BestBallWeeklyScore?) -> some View {
        NavigationLink {
            BestBallRosterView(viewModel: viewModel, memberID: memberID)
        } label: {
            VStack(spacing: 4) {
                HStack(spacing: 3) {
                    Text(viewModel.memberName(for: memberID))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.6))
                }
                Text(String(format: "%.1f", score))
                    .font(.system(.largeTitle, design: .rounded, weight: .heavy).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .foregroundStyle(matchup.winnerID == memberID ? DuelStyle.lime : .white)
                if let forecast = viewModel.teamForecast(memberID: memberID, week: matchup.week) {
                    Text("\(matchup.scoringWeeks.map { $0.lowerBound != $0.upperBound } == true ? "Week \(matchup.week) " : "")\(forecast.live ? "Live est." : "Proj") \(String(format: "%.1f", forecast.points))")
                        .font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(DuelStyle.lime)
                }
                if let ws = weekScore {
                    let playersScored = ws.playerPoints.count
                    Text("\(playersScored) players scored")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows this team's roster")
    }

    // MARK: - Week Info Bar

    private var weekInfoBar: some View {
        HStack {
            Text("Matchup Totals")
                .font(.caption.weight(.semibold))
            Spacer()
            Text("Week \(matchup.week)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .foregroundStyle(.secondary)
    }

    // MARK: - Starter Comparison

    private var sport: String {
        viewModel.currentLeague?.sport ?? "NBA"
    }

    private var positionComparison: some View {
        let slots1 = buildScoringSlots(roster: roster1, scoringSet: scoringSet1, weekScore: weekScore1)
        let slots2 = buildScoringSlots(roster: roster2, scoringSet: scoringSet2, weekScore: weekScore2)

        return VStack(spacing: 0) {
            if sport == "MLB" {
                // Split into pitchers and batters
                let pitchers1 = slots1.filter { BestBallLineupConfig.isPitcher($0.pick.playerPosition) }
                let pitchers2 = slots2.filter { BestBallLineupConfig.isPitcher($0.pick.playerPosition) }
                let batters1 = slots1.filter { !BestBallLineupConfig.isPitcher($0.pick.playerPosition) }
                let batters2 = slots2.filter { !BestBallLineupConfig.isPitcher($0.pick.playerPosition) }

                mlbMatchupSection(title: "PITCHERS", badge: "P", slots1: pitchers1, slots2: pitchers2)
                mlbMatchupSection(title: "BATTERS", badge: "UTIL", slots1: batters1, slots2: batters2)
                    .padding(.top, 12)
            } else if ["NFL", "CFB", "EPL", "NHL", "NBA", "NCAAB"].contains(sport), let league = viewModel.currentLeague {
                // For NFL/EPL we render starters by their lineup slot
                // (QB → RB → … / GK → DEF → MID → FWD → FLEX) so the matchup
                // reads like a standard fantasy box score rather than a
                // flat FLEX list.
                let constraints = BestBallLineupConfig.requirements(for: league).constraints
                let fullLabels = constraints.flatMap { Array(repeating: $0.label, count: $0.count) }
                let eligibleByLabel = Dictionary(constraints.map { ($0.label, $0.eligible) }, uniquingKeysWith: { a, _ in a })
                let rawOrdered1 = orderedSlots(team: slots1, constraints: constraints)
                let rawOrdered2 = orderedSlots(team: slots2, constraints: constraints)
                let ordered1 = padSlots(rawOrdered1, fullLabels: fullLabels, eligibleByLabel: eligibleByLabel, roster: roster1, weekScore: weekScore1)
                let ordered2 = padSlots(rawOrdered2, fullLabels: fullLabels, eligibleByLabel: eligibleByLabel, roster: roster2, weekScore: weekScore2)
                let count = max(ordered1.count, ordered2.count)
                VStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { index in
                        let row1 = index < ordered1.count ? ordered1[index] : nil
                        let row2 = index < ordered2.count ? ordered2[index] : nil
                        // Same constraint ordering on both sides means both
                        // teams hit each slot label in sync; fall back to
                        // either side's label if one team has no scoring
                        // player for that row.
                        let badge = row1?.label ?? row2?.label ?? "FLEX"
                        matchupRow(badge: badge, player1: row1?.entry ?? nil, player2: row2?.entry ?? nil)
                        if index < count - 1 { Divider() }
                    }
                }
                .background(Color.card)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .shadow(color: .black.opacity(0.04), radius: 6, y: 2)
                .padding(.horizontal, 16)
                .padding(.top, 12)
            } else {
                let starterTarget = viewModel.currentLeague.map { BestBallLineupConfig.requirements(for: $0).starters } ?? 0
                let count = max(max(slots1.count, slots2.count), starterTarget)
                let filled1 = padEntries(slots1, to: count, roster: roster1, weekScore: weekScore1)
                let filled2 = padEntries(slots2, to: count, roster: roster2, weekScore: weekScore2)
                VStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { index in
                        let player1 = index < filled1.count ? filled1[index] : nil
                        let player2 = index < filled2.count ? filled2[index] : nil

                        matchupRow(badge: "FLEX", player1: player1, player2: player2)

                        if index < count - 1 {
                            Divider()
                        }
                    }
                }
                .background(Color.card)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .shadow(color: .black.opacity(0.04), radius: 6, y: 2)
                .padding(.horizontal, 16)
                .padding(.top, 12)
            }
        }
    }

    /// Mid-week a team often has fewer scoring starters than its lineup has
    /// slots (players haven't played yet), leaving rows missing or half-empty.
    /// Emit the FULL canonical lineup: walk the league's slot labels in order,
    /// consume the team's scoring starters by label, and fill every gap with
    /// an unused roster player (shown with "-" points). Both sides produce the
    /// same slot sequence, so rows align by label and the row count always
    /// equals the league's starter count — one side can't render 8 rows while
    /// its opponent renders 9.
    private func padSlots(
        _ slots: [(label: String, entry: (pick: BestBallPick, pts: Double))],
        fullLabels: [String],
        eligibleByLabel: [String: Set<String>],
        roster: [BestBallPick],
        weekScore: BestBallWeeklyScore?
    ) -> [(label: String, entry: (pick: BestBallPick, pts: Double)?)] {
        var pool = slots
        var used = Set(slots.map { $0.entry.pick.playerID })
        var out: [(label: String, entry: (pick: BestBallPick, pts: Double)?)] = []
        for label in fullLabels {
            if let i = pool.firstIndex(where: { $0.label == label }) {
                out.append(pool.remove(at: i))
                continue
            }
            // Real eligibility from the lineup config — a label-string
            // heuristic put a GOALKEEPER in an EPL FLEX slot. A slot with
            // no eligible roster player stays empty rather than taking an
            // ineligible one — but keeps its row, so both teams' rows stay
            // paired by label (a skipped label shifted one whole side up a
            // row: Durant in the SG row, Gobert at PF).
            let candidate = roster.first(where: { p in
                guard !used.contains(p.playerID) else { return false }
                guard let eligible = eligibleByLabel[label] else { return true }
                return BestBallLineupConfig.fits(p.playerPosition.uppercased(), eligible)
            })
            guard let filler = candidate else {
                out.append((label: label, entry: nil))
                continue
            }
            used.insert(filler.playerID)
            let pts = weekScore?.playerPoints[filler.playerID] ?? 0
            out.append((label: label, entry: (pick: filler, pts: pts)))
        }
        // Any assigned slots whose label isn't in the canonical list (shouldn't
        // happen, but never drop a real scorer).
        out.append(contentsOf: pool.map { (label: $0.label, entry: Optional($0.entry)) })
        return out
    }

    /// Label-free variant for the flat-list sports (and MLB sections).
    private func padEntries(
        _ entries: [(pick: BestBallPick, pts: Double)],
        to count: Int,
        roster: [BestBallPick],
        weekScore: BestBallWeeklyScore?,
        eligible: (BestBallPick) -> Bool = { _ in true }
    ) -> [(pick: BestBallPick, pts: Double)] {
        guard entries.count < count else { return entries }
        var out = entries
        var used = Set(entries.map { $0.pick.playerID })
        for pick in roster where out.count < count {
            guard !used.contains(pick.playerID), eligible(pick) else { continue }
            used.insert(pick.playerID)
            out.append((pick: pick, pts: weekScore?.playerPoints[pick.playerID] ?? 0))
        }
        return out
    }

    /// Assigns a team's scoring starters to canonical NFL lineup slots
    /// (QB, RB, RB, WR, WR, TE, FLEX, FLEX) so the matchup rows pair like
    /// slots across both sides.
    private func orderedSlots(
        team: [(pick: BestBallPick, pts: Double)],
        constraints: [BestBallPositionRequirement]
    ) -> [(label: String, entry: (pick: BestBallPick, pts: Double))] {
        let positions = Dictionary(uniqueKeysWithValues: team.map { ($0.pick.playerID, $0.pick.playerPosition) })
        let points = Dictionary(uniqueKeysWithValues: team.map { ($0.pick.playerID, $0.pts) })
        let byID = Dictionary(uniqueKeysWithValues: team.map { ($0.pick.playerID, $0) })
        let assigned = BestBallLineupConfig.assignStartersToSlots(
            scoringIDs: team.map { $0.pick.playerID },
            positions: positions,
            points: points,
            constraints: constraints
        )
        return assigned.compactMap { slot in
            guard let entry = byID[slot.playerID] else { return nil }
            return (label: slot.label, entry: entry)
        }
    }

    private func mlbMatchupSection(
        title: String,
        badge: String,
        slots1: [(pick: BestBallPick, pts: Double)],
        slots2: [(pick: BestBallPick, pts: Double)]
    ) -> some View {
        let isPitcherSection = title == "PITCHERS"
        let sectionTarget: Int = {
            guard let league = viewModel.currentLeague else { return 0 }
            let constraints = BestBallLineupConfig.requirements(for: league).constraints
            return constraints.first(where: { (($0.label == "P") == isPitcherSection) })?.count ?? 0
        }()
        let count = max(max(slots1.count, slots2.count), sectionTarget)
        let filled1 = padEntries(slots1, to: count, roster: roster1, weekScore: weekScore1) {
            BestBallLineupConfig.isPitcher($0.playerPosition) == isPitcherSection
        }
        let filled2 = padEntries(slots2, to: count, roster: roster2, weekScore: weekScore2) {
            BestBallLineupConfig.isPitcher($0.playerPosition) == isPitcherSection
        }

        return VStack(spacing: 0) {
            // Section header
            HStack {
                Text(title)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                Rectangle()
                    .fill(Color(.systemGray4))
                    .frame(height: 1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            ForEach(0..<count, id: \.self) { index in
                let player1 = index < filled1.count ? filled1[index] : nil
                let player2 = index < filled2.count ? filled2[index] : nil

                matchupRow(badge: badge, player1: player1, player2: player2)

                if index < count - 1 {
                    Divider()
                }
            }
        }
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.04), radius: 6, y: 2)
        .padding(.horizontal, 16)
    }

    // MARK: - Bench Comparison

    /// IDs actually rendered in the starters section above. Before a week
    /// has scores, `scoringSet` is EMPTY — the old bench filter
    /// (roster minus scoring set) therefore excluded nobody and the bench
    /// listed the entire roster under the projected lineup.
    private func displayedStarterIDs(
        roster: [BestBallPick], scoringSet: Set<String>, weekScore: BestBallWeeklyScore?
    ) -> Set<String> {
        if !scoringSet.isEmpty { return scoringSet }
        let slots = buildScoringSlots(roster: roster, scoringSet: scoringSet, weekScore: weekScore)
        if ["NFL", "CFB", "EPL", "NHL", "NBA", "NCAAB"].contains(sport), let league = viewModel.currentLeague {
            let constraints = BestBallLineupConfig.requirements(for: league).constraints
            return Set(orderedSlots(team: slots, constraints: constraints).map { $0.entry.pick.playerID })
        }
        // Other sports display the full pre-score pool as "starters" —
        // mirror that so the bench is empty rather than a duplicate list.
        return Set(slots.map { $0.pick.playerID })
    }

    /// Player IDs the padding pulled up into the starter rows (per team) —
    /// the bench must exclude them or fillers render twice. Mirrors each
    /// positionComparison branch; deterministic because the padders walk the
    /// roster in stable order.
    private func fillerStarterIDs() -> (Set<String>, Set<String>) {
        let slots1 = buildScoringSlots(roster: roster1, scoringSet: scoringSet1, weekScore: weekScore1)
        let slots2 = buildScoringSlots(roster: roster2, scoringSet: scoringSet2, weekScore: weekScore2)
        if sport == "MLB" {
            var f1 = Set<String>(), f2 = Set<String>()
            for isPitcher in [true, false] {
                let a1 = slots1.filter { BestBallLineupConfig.isPitcher($0.pick.playerPosition) == isPitcher }
                let a2 = slots2.filter { BestBallLineupConfig.isPitcher($0.pick.playerPosition) == isPitcher }
                let sectionTarget: Int = {
                    guard let league = viewModel.currentLeague else { return 0 }
                    let constraints = BestBallLineupConfig.requirements(for: league).constraints
                    return constraints.first(where: { (($0.label == "P") == isPitcher) })?.count ?? 0
                }()
                let n = max(max(a1.count, a2.count), sectionTarget)
                let p1 = padEntries(a1, to: n, roster: roster1, weekScore: weekScore1) { BestBallLineupConfig.isPitcher($0.playerPosition) == isPitcher }
                let p2 = padEntries(a2, to: n, roster: roster2, weekScore: weekScore2) { BestBallLineupConfig.isPitcher($0.playerPosition) == isPitcher }
                f1.formUnion(Set(p1.map { $0.pick.playerID }).subtracting(a1.map { $0.pick.playerID }))
                f2.formUnion(Set(p2.map { $0.pick.playerID }).subtracting(a2.map { $0.pick.playerID }))
            }
            return (f1, f2)
        }
        if ["NFL", "CFB", "EPL", "NHL", "NBA", "NCAAB"].contains(sport), let league = viewModel.currentLeague {
            let constraints = BestBallLineupConfig.requirements(for: league).constraints
            let fullLabels = constraints.flatMap { Array(repeating: $0.label, count: $0.count) }
            let eligibleByLabel = Dictionary(constraints.map { ($0.label, $0.eligible) }, uniquingKeysWith: { a, _ in a })
            let o1 = orderedSlots(team: slots1, constraints: constraints)
            let o2 = orderedSlots(team: slots2, constraints: constraints)
            let p1 = padSlots(o1, fullLabels: fullLabels, eligibleByLabel: eligibleByLabel, roster: roster1, weekScore: weekScore1)
            let p2 = padSlots(o2, fullLabels: fullLabels, eligibleByLabel: eligibleByLabel, roster: roster2, weekScore: weekScore2)
            return (Set(p1.compactMap { $0.entry?.pick.playerID }).subtracting(o1.map { $0.entry.pick.playerID }),
                    Set(p2.compactMap { $0.entry?.pick.playerID }).subtracting(o2.map { $0.entry.pick.playerID }))
        }
        let starterTarget = viewModel.currentLeague.map { BestBallLineupConfig.requirements(for: $0).starters } ?? 0
        let n = max(max(slots1.count, slots2.count), starterTarget)
        let p1 = padEntries(slots1, to: n, roster: roster1, weekScore: weekScore1)
        let p2 = padEntries(slots2, to: n, roster: roster2, weekScore: weekScore2)
        return (Set(p1.map { $0.pick.playerID }).subtracting(slots1.map { $0.pick.playerID }),
                Set(p2.map { $0.pick.playerID }).subtracting(slots2.map { $0.pick.playerID }))
    }

    private var benchComparison: some View {
        let fillers = fillerStarterIDs()
        let starterIDs1 = displayedStarterIDs(roster: roster1, scoringSet: scoringSet1, weekScore: weekScore1).union(fillers.0)
        let starterIDs2 = displayedStarterIDs(roster: roster2, scoringSet: scoringSet2, weekScore: weekScore2).union(fillers.1)
        let bench1 = roster1.filter { !starterIDs1.contains($0.playerID) }
        let bench2 = roster2.filter { !starterIDs2.contains($0.playerID) }
        let maxBench = max(bench1.count, bench2.count)

        return VStack(spacing: 0) {
            // Bench header
            HStack {
                Text("BENCH")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                Rectangle()
                    .fill(Color(.systemGray4))
                    .frame(height: 1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            ForEach(0..<maxBench, id: \.self) { index in
                let p1 = index < bench1.count ? bench1[index] : nil
                let p2 = index < bench2.count ? bench2[index] : nil
                benchRow(player1: p1, player2: p2)

                if index < maxBench - 1 {
                    Divider()
                }
            }
        }
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.04), radius: 6, y: 2)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Matchup Row (Side-by-Side)

    private func matchupRow(
        badge: String,
        player1: (pick: BestBallPick, pts: Double)?,
        player2: (pick: BestBallPick, pts: Double)?
    ) -> some View {
        HStack(alignment: .top, spacing: 7) {
            playerColumn(player1?.pick, memberID: matchup.member1ID, score: weekScore1,
                         leading: true, highlighted: (player1?.pts ?? 0) > (player2?.pts ?? 0))
            Text(badge)
                .font(.system(size: 8, weight: .heavy)).foregroundStyle(brandPurple)
                .frame(width: 29, height: 23).background(brandPurple.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                .padding(.top, 3)
            playerColumn(player2?.pick, memberID: matchup.member2ID, score: weekScore2,
                         leading: false, highlighted: (player2?.pts ?? 0) > (player1?.pts ?? 0))
        }
        .padding(.horizontal, 10).padding(.vertical, 11)
    }

    private func playerColumn(_ pick: BestBallPick?, memberID: String, score: BestBallWeeklyScore?,
                              leading: Bool, highlighted: Bool) -> some View {
        Group {
            if let pick {
                let points = score?.playerPoints[pick.playerID]
                let stats = score?.playerStats[pick.playerID] ?? [:]
                let fixture = viewModel.matchupFixture(for: pick, week: matchup.week)
                let forecast = viewModel.playerForecast(pick, memberID: memberID, week: matchup.week)
                Button {
                    detailPlayer = BBPlayerRef(playerID: pick.playerID, name: pick.playerName,
                                              team: pick.playerTeam, position: pick.playerPosition)
                } label: {
                    VStack(alignment: leading ? .leading : .trailing, spacing: 5) {
                        HStack(alignment: .top, spacing: 4) {
                            if !leading { playerPoints(points, forecast: forecast, highlighted: highlighted) }
                            VStack(alignment: leading ? .leading : .trailing, spacing: 3) {
                                Text(BestBallMatchupStats.shortName(pick.playerName))
                                    .font(.system(size: playerNameSize, weight: .semibold)).foregroundStyle(.primary).lineLimit(2)
                                Text("\(pick.playerPosition) · \(pick.playerTeam)")
                                    .font(.system(size: detailSize)).foregroundStyle(.secondary).lineLimit(1)
                            }.frame(minWidth: 0, maxWidth: .infinity, alignment: leading ? .leading : .trailing)
                            if leading { playerPoints(points, forecast: forecast, highlighted: highlighted) }
                        }
                        if let fixture {
                            Text("\(fixture.status(sport: sport)) \(fixture.matchup)")
                                .font(.system(size: detailSize, weight: .medium))
                                .foregroundStyle(fixture.state == "in" ? brandPurple : .secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if stats["_ST"] == 2 {
                            Text("Final").font(.system(size: detailSize)).foregroundStyle(.secondary)
                        }
                        Text(BestBallMatchupStats.summary(sport: sport, position: pick.playerPosition, stats: stats) ?? "No stats yet")
                            .font(.system(size: statSize)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .multilineTextAlignment(leading ? .leading : .trailing)
                    .frame(maxWidth: .infinity, alignment: leading ? .leading : .trailing)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(pick.playerName)
                .accessibilityValue("\(points.map { String(format: "%.1f points", $0) } ?? "No points yet"). \(BestBallMatchupStats.summary(sport: sport, position: pick.playerPosition, stats: stats) ?? "No stats yet")")
                .accessibilityHint("Opens player details and game logs")
            } else {
                Text("—").font(.subheadline).foregroundStyle(.tertiary).frame(maxWidth: .infinity)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: leading ? .leading : .trailing)
    }

    private func playerPoints(_ points: Double?, forecast: BBPlayerForecast?, highlighted: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(points.map { String(format: "%.1f", $0) } ?? "—")
                .font(.system(size: 15, weight: .bold).monospacedDigit())
                .foregroundStyle(highlighted ? brandPurple : .primary)
            if let forecast {
                Text(String(format: "%.1f", forecast.displayed))
                    .font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(.secondary)
                Text(forecast.label).font(.system(size: 8)).foregroundStyle(.secondary)
            }
        }.fixedSize(horizontal: true, vertical: false)
    }

    private func benchRow(player1: BestBallPick?, player2: BestBallPick?) -> some View {
        matchupRow(badge: "BN", player1: player1.map { ($0, weekScore1?.playerPoints[$0.playerID] ?? 0) },
                   player2: player2.map { ($0, weekScore2?.playerPoints[$0.playerID] ?? 0) })
    }

    // MARK: - Build Scoring Slots

    /// Returns roster players with their points, sorted by pts desc.
    /// If scoringSet is empty (no scoring data yet), includes ALL roster players.
    /// Otherwise includes only scoring starters.
    private func buildScoringSlots(
        roster: [BestBallPick],
        scoringSet: Set<String>,
        weekScore: BestBallWeeklyScore?
    ) -> [(pick: BestBallPick, pts: Double)] {
        let eligible = scoringSet.isEmpty ? roster : roster.filter { scoringSet.contains($0.playerID) }
        return eligible
            .map { pick in (pick: pick, pts: weekScore?.playerPoints[pick.playerID] ?? 0) }
            .sorted { $0.pts > $1.pts }
    }

}

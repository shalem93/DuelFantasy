import SwiftUI

/// Wrapper to disambiguate NavigationLink values from matchup IDs (both are String)
struct BestBallMemberNavID: Hashable {
    let memberID: String
}

/// Presentation order never changes league ranks or playoff seeds.
enum BestBallStandingsDisplay {
    static func byPoints(_ standings: [BestBallStanding]) -> [BestBallStanding] {
        standings.sorted {
            $0.totalPoints == $1.totalPoints ? $0.rank < $1.rank : $0.totalPoints > $1.totalPoints
        }
    }

    static func cutoff(league: BestBallLeague?, members: Int, rows: [BestBallStanding],
                       isFinal: Bool, byPoints: Bool) -> Int? {
        guard let league, league.hasPlayoffs, !isFinal, !byPoints, members >= 4,
              rows.count == members, rows.enumerated().allSatisfy({ $0.element.rank == $0.offset + 1 })
        else { return nil }
        return BestBallPlayoffFormat(teams: members).qualifiers
    }

    static func lastBrowsableWeek(_ league: BestBallLeague, current: Int) -> Int {
        // Keep the existing one-week preview, including after a season rollover.
        max(1, min(max(league.currentWeek, current) + 1, league.totalWeeks))
    }
}

struct BestBallStandingsView: View {
    @State private var sortByPoints = false
    @Environment(\.dynamicTypeSize) private var textSize
    @Bindable var viewModel: BestBallViewModel
    let leagueID: String
    var onSelectMatchup: ((BestBallMatchup) -> Void)? = nil
    var onShowAllMatchups: (() -> Void)? = nil
    @EnvironmentObject private var auth: AuthViewModel
    @State private var previewedUser: PlayerProfileTarget?
    @State private var memberAvatars: [String: String] = [:]

    private var brandPurple: Color {
        DuelStyle.purple
    }

    private func refreshScores(_ league: BestBallLeague, weeksBehind: Int) async {
        if league.isDingersOnly {
            await viewModel.refreshDingersLive(leagueID: leagueID, forceRefresh: true)
        } else if weeksBehind > 0 {
            await viewModel.catchUpScoring(leagueID: leagueID)
        } else {
            await viewModel.computeWeeklyScores(leagueID: leagueID)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                // Week navigation (hidden for dingers-only since there are no weekly matchups)
                if let league = viewModel.currentLeague, !league.isDingersOnly {
                    weekNavigator(league)
                }

                // Standings table
                standingsTable

                // This week's matchups (hidden for dingers-only)
                if !viewModel.currentWeekMatchups.isEmpty,
                   viewModel.currentLeague?.scoringMode == .normal {
                    matchupsSection
                }

                // Manual refresh button — kept as a fallback for the
                // automatic catch-up flow (which runs on LeagueDetail
                // view appearance). Available to any member: gives them
                // a way to force-pull live scores mid-week without
                // waiting for the next view re-mount, and lets the host
                // force a redo if a previous compute hit transient ESPN
                // errors. Idempotent — `batchUpsertWeeklyScores`
                // converges multiple concurrent computes on the same
                // canonical values.
                if let league = viewModel.currentLeague, league.status == "active" {
                    let realWeek = BestBallSeasonHelper.currentWeekNumber(for: league.sport)
                    let weeksBehind = max(0, realWeek - league.currentWeek)

                    Button {
                        Task { await refreshScores(league, weeksBehind: weeksBehind) }
                    } label: {
                        HStack(spacing: 6) {
                            if !viewModel.catchUpProgress.isEmpty {
                                ProgressView()
                                    .scaleEffect(0.7)
                                Text(viewModel.catchUpProgress)
                                    .font(.caption.weight(.medium))
                            } else if league.isDingersOnly && viewModel.isLoadingDingersHR {
                                ProgressView()
                                    .scaleEffect(0.7)
                                Text("Loading HR…")
                                    .font(.caption.weight(.medium))
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.caption.weight(.semibold))
                                Text(league.isDingersOnly ? "Refresh HR Counts" : "Refresh Scores")
                                    .font(.caption.weight(.medium))
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundStyle(brandPurple)
                        .background(brandPurple.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 24)
        }
        .background(DuelStyle.page)
        .onChange(of: leagueID) { _, _ in sortByPoints = false }
        .sheet(item: $previewedUser) { target in
            PlayerProfilePreviewSheet(target: target).environmentObject(auth)
        }
        .task(id: viewModel.currentMembers.compactMap(\.userID).sorted().joined(separator: "|")) {
            guard let token = auth.accessToken else { return }
            let ids = Array(Set(viewModel.currentMembers.filter { !$0.isBot }.compactMap(\.userID)))
            guard !ids.isEmpty, let profiles = try? await SupabaseService.shared.fetchProfiles(userIDs: ids, accessToken: token),
                  !Task.isCancelled else { return }
            memberAvatars = Dictionary(profiles.map { ($0.id.lowercased(), $0.avatarUrl ?? "") }, uniquingKeysWith: { first, _ in first })
        }
        // Pull to refresh does what the Refresh Scores button does.
        .pullToRefresh {
            guard let league = viewModel.currentLeague, league.status == "active" else { return }
            let realWeek = BestBallSeasonHelper.currentWeekNumber(for: league.sport)
            await refreshScores(league, weeksBehind: max(0, realWeek - league.currentWeek))
        }
        .task {
            // For dingers-only, fetch live HR data on load
            if viewModel.currentLeague?.isDingersOnly == true {
                await viewModel.refreshDingersLive(leagueID: leagueID)
            }
        }
    }

    // MARK: - Weekly scoreboard

    private func weekNavigator(_ league: BestBallLeague) -> some View {
        let week = viewModel.selectedWeek
        let current = BestBallSeasonHelper.currentWeekNumber(for: league.sport)
        let upper = BestBallStandingsDisplay.lastBrowsableWeek(league, current: current)
        let matchup = viewModel.myMatchup
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                weekArrow("chevron.left", label: "Previous week", enabled: week > 1) {
                    selectWeek(week - 1, league)
                }
                Spacer(minLength: 0)
                Menu {
                    Picker("Matchup week", selection: Binding(get: { week }, set: { selectWeek($0, league) })) {
                        ForEach(1...upper, id: \.self) { number in
                            Text("Week \(number)").tag(number)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        DuelSportIcon(sport: league.sport, selected: true)
                        Text("\(displaySportLabel(league.sport)) · Week \(week) of \(league.totalWeeks)")
                            .font(.subheadline.weight(.bold)).fontWidth(.condensed)
                        Image(systemName: "chevron.down").font(.caption2.bold())
                    }
                    .foregroundStyle(.white).frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityHint("Choose a matchup week")
                Spacer(minLength: 0)
                weekArrow("chevron.right", label: "Next week", enabled: week < upper) {
                    selectWeek(week + 1, league)
                }
            }

            if let matchup, let me = viewModel.myMemberID, matchup.week == week,
               matchup.member1ID == me || matchup.member2ID == me, let onSelectMatchup {
                Rectangle().fill(.white.opacity(0.16)).frame(height: 1).padding(.horizontal, 14)
                Button {
                    Haptics.light()
                    onSelectMatchup(matchup)
                } label: {
                    matchupSummary(matchup, me: me)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Open your matchup")
                .accessibilityIdentifier("standings-week-matchup")
            }
        }
        .background { DuelHeroBackground() }
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    private func selectWeek(_ week: Int, _ league: BestBallLeague) {
        guard week != viewModel.selectedWeek else { return }
        Haptics.light()
        viewModel.selectedWeek = week
        viewModel.loadMatchupsForWeek(week: week, league: league)
    }

    private func weekArrow(_ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.subheadline.bold())
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.35))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).accessibilityLabel(label)
    }

    private func matchupSummary(_ matchup: BestBallMatchup, me: String) -> some View {
        let first = matchup.member1ID == me
        let opponent = first ? matchup.member2ID : matchup.member1ID
        let mine = first ? matchup.member1Score : matchup.member2Score
        let theirs = first ? matchup.member2Score : matchup.member1Score
        let weeks = matchup.scoringWeeks ?? matchup.week...matchup.week
        let hasScore = mine != 0 || theirs != 0 || viewModel.weeklyScores.contains {
            $0.leagueID == leagueID && weeks.contains($0.week) && ($0.memberID == me || $0.memberID == opponent)
        }
        let stacked = textSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
        func column(_ id: String, points: Double, ahead: Bool) -> some View {
            VStack(spacing: 1) {
                Text(viewModel.memberName(for: id)).font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1).minimumScaleFactor(0.78)
                Text(hasScore ? points.formatted(.number.precision(.fractionLength(1))) : "—")
                    .font(.duelScore(.title)).foregroundStyle(ahead ? DuelStyle.lime : .white)
                    .lineLimit(1).minimumScaleFactor(0.72)
            }
            .frame(maxWidth: .infinity)
        }
        return layout {
            column(me, points: mine, ahead: mine > theirs)
            Text("VS").font(.duelDisplay(16, relativeTo: .caption)).foregroundStyle(.white.opacity(0.72))
                .accessibilityLabel("versus")
            column(opponent, points: theirs, ahead: theirs > mine)
        }
        .padding(.horizontal, 22).padding(.vertical, 10)
        .overlay(alignment: .trailing) {
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.white.opacity(0.7))
                .padding(.trailing, 12).accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    // MARK: - Standings Table

    /// Gold/silver/bronze medal circles for the podium, plain numbers below.
    private func rankBadge(_ rank: Int) -> some View {
        let medal: [Color]? = {
            switch rank {
            case 1: return [Color(red: 1.00, green: 0.84, blue: 0.30), Color(red: 0.90, green: 0.62, blue: 0.10)]
            case 2: return [Color(red: 0.82, green: 0.84, blue: 0.88), Color(red: 0.62, green: 0.66, blue: 0.72)]
            case 3: return [Color(red: 0.85, green: 0.58, blue: 0.32), Color(red: 0.65, green: 0.40, blue: 0.18)]
            default: return nil
            }
        }()
        return Group {
            if let medal {
                Text("\(rank)")
                    .font(.system(size: 12, weight: .heavy).monospacedDigit())
                    .foregroundStyle(DuelStyle.ink)
                    .frame(width: 24, height: 24)
                    .background(
                        LinearGradient(colors: medal, startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 7))
            } else {
                Text("\(rank)")
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
        }
    }

    /// Colored initials avatar — deterministic per name.
    private func teamAvatar(_ name: String, isMe: Bool) -> some View {
        let initials = String(name.prefix(2)).uppercased()
        let palettes: [[Color]] = [
            [Color(red: 0.48, green: 0.23, blue: 0.93), Color(red: 0.30, green: 0.35, blue: 0.90)],
            [Color(red: 0.10, green: 0.55, blue: 0.45), Color(red: 0.05, green: 0.40, blue: 0.55)],
            [Color(red: 0.85, green: 0.40, blue: 0.20), Color(red: 0.75, green: 0.25, blue: 0.35)],
            [Color(red: 0.20, green: 0.45, blue: 0.85), Color(red: 0.30, green: 0.25, blue: 0.75)],
            [Color(red: 0.60, green: 0.20, blue: 0.65), Color(red: 0.40, green: 0.15, blue: 0.70)]
        ]
        let seed = name.utf8.reduce(0) { ($0 * 31 + Int($1)) % palettes.count }
        let palette = isMe
            ? [brandPurple, Color(red: 0.35, green: 0.18, blue: 0.80)]
            : palettes[seed]
        return Text(initials)
            .font(.system(size: 11, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(
                LinearGradient(colors: palette, startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            .clipShape(Circle())
    }

    private var usesLiveDingersStandings: Bool {
        guard let league = viewModel.currentLeague, league.isDingersOnly else { return false }
        guard league.hasPlayoffs else { return true }
        return BestBallSeasonHelper.currentWeekNumber(for: league.sport)
            <= BestBallPlayoffFormat(teams: league.maxMembers).regularSeasonEnd(totalWeeks: league.totalWeeks)
            && viewModel.playoffSnapshot?.isSeeded != true
    }

    private var standingsTable: some View {
        let league = viewModel.currentLeague
        let dingers = league?.isDingersOnly == true
        let liveHR = usesLiveDingersStandings && !viewModel.liveHRByMember.isEmpty
        let members = Dictionary(viewModel.currentMembers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let rows = viewModel.standings.filter { members[$0.memberID] != nil && $0.leagueID == leagueID }
        let final = league?.status == "completed" || viewModel.playoffSnapshot?.isComplete == true
        let title = rows.isEmpty && !liveHR ? "Teams" : final ? "Final standings" :
            league?.hasPlayoffs == true ? "Regular season" : "Standings"
        let canSort = !dingers && rows.count > 1
        let ordered = sortByPoints && canSort ? BestBallStandingsDisplay.byPoints(rows) : rows
        let cut = BestBallStandingsDisplay.cutoff(league: league, members: members.count, rows: ordered,
                                                 isFinal: final, byPoints: sortByPoints)

        return VStack(spacing: 0) {
            let heading = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                                                       : AnyLayout(HStackLayout(spacing: 8))
            heading {
                Text(title.uppercased()).font(.duelDisplay(21, relativeTo: .headline))
                    .lineLimit(2).minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if canSort {
                    Button {
                        Haptics.light()
                        sortByPoints.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.arrow.down").font(.caption2.bold())
                            Text(sortByPoints ? "By points" : "By rank").font(.caption.bold())
                        }
                        .foregroundStyle(DuelStyle.purple)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(DuelStyle.purple.opacity(0.11), in: Capsule())
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(sortByPoints ? "Sorted by points" : "Sorted by rank")
                    .accessibilityHint(sortByPoints ? "Restore league order" : "Show highest point totals first")
                }
            }
            .frame(minHeight: 44)
            .padding(.top, 4)

            if liveHR {
                let scores = viewModel.currentMembers.map { member in
                    (member: member, hr: viewModel.liveHRByMember[member.id]?.values.reduce(0, +) ?? 0)
                }.sorted { $0.hr > $1.hr }
                columnHeadings(hr: true, teams: members.count)
                ForEach(Array(scores.enumerated()), id: \.element.member.id) { idx, entry in
                    standingMemberRow(entry.member, rank: idx + 1) {
                        pointsText(Double(entry.hr), hr: true)
                    }
                }
            } else if !ordered.isEmpty {
                columnHeadings(hr: dingers, teams: members.count)
                ForEach(ordered) { standing in
                    if let member = members[standing.memberID] {
                        let record = "\(standing.wins)–\(standing.losses)"
                        standingMemberRow(member, rank: standing.rank,
                                          record: dingers ? nil : record) {
                            pointsText(standing.totalPoints, hr: dingers)
                        }
                        if standing.rank == cut {
                            HStack(spacing: 8) {
                                Rectangle().frame(height: 1)
                                Text("TOP \(standing.rank) ADVANCE").font(.caption2.weight(.heavy)).tracking(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                Rectangle().frame(height: 1)
                            }
                            .foregroundStyle(DuelStyle.purple).padding(.vertical, 5)
                            .accessibilityLabel("Top \(standing.rank) teams advance to the playoffs")
                        }
                    }
                }
            } else if dingers {
                if viewModel.isLoadingDingersHR {
                    ProgressView("Loading HR counts…").padding(.vertical, 28)
                } else {
                    Text("Refresh HR counts to load standings").font(.subheadline)
                        .foregroundStyle(.secondary).padding(.vertical, 28)
                }
            } else {
                Text("Tap a team to view its roster before scoring starts.")
                    .font(.caption).foregroundStyle(.secondary).padding(.bottom, 6)
                ForEach(viewModel.currentMembers) { member in
                    standingMemberRow(member) {
                        let count = viewModel.draftState?.roster(for: member.id).count ?? 0
                        Text("\(count) players").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 6)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(DuelStyle.border))
    }

    private var stackedScores: Bool { textSize >= .xxLarge }

    private func columnHeadings(hr: Bool, teams: Int) -> some View {
        HStack(spacing: 6) {
            Text("#").frame(width: 24)
            Text("TEAM (\(teams))")
            Spacer(minLength: 0)
            if !hr && !stackedScores { Text("W–L").frame(width: 44, alignment: .trailing) }
            if !textSize.isAccessibilitySize { Text(hr ? "HR" : "PTS").frame(width: 74, alignment: .trailing) }
        }
        .font(.caption2.weight(.heavy)).tracking(0.6).foregroundStyle(.secondary)
        .padding(.bottom, 7)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func pointsText(_ value: Double, hr: Bool) -> some View {
        let unit = hr ? "HR" : "pts"
        let number = value.formatted(.number.precision(.fractionLength(hr ? 0 : 1)))
        return Text(textSize.isAccessibilitySize ? "\(number) \(unit)" : number)
            .font(.duelScore(.body))
            .lineLimit(1).minimumScaleFactor(0.70)
            .frame(width: textSize.isAccessibilitySize ? nil : 74, alignment: .trailing)
            .accessibilityLabel("\(value.formatted()) \(hr ? "home runs" : "points")")
    }

    private var youLabel: some View {
        Text("YOU").font(.system(size: 9, weight: .black)).tracking(0.4)
            .foregroundStyle(DuelStyle.ink).padding(.horizontal, 5).padding(.vertical, 2)
            .background(DuelStyle.lime, in: RoundedRectangle(cornerRadius: 4)).fixedSize()
    }

    /// Avatar and roster have separate tap targets, including on the highlighted row.
    private func standingMemberRow<Score: View>(_ member: BestBallMember, rank: Int? = nil,
                                                record: String? = nil,
                                                @ViewBuilder score: () -> Score) -> some View {
        let isMe = member.id == viewModel.myMemberID
        let avatarURL = member.userID.flatMap { memberAvatars[$0.lowercased()] } ?? ""
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                                                  : AnyLayout(HStackLayout(spacing: 6))
        return HStack(spacing: 3) {
            if let rank { rankBadge(rank).accessibilityLabel("Rank \(rank)") }
            if let target = PlayerProfileTarget.member(member, viewerID: auth.userID ?? viewModel.userID, avatarURL: avatarURL) {
                Button {
                    Haptics.light()
                    previewedUser = target
                } label: {
                    memberAvatar(member, url: avatarURL, isMe: isMe)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel("View \(member.displayName)’s player card")
                    .accessibilityIdentifier("standingsProfile-\(member.id)")
            } else {
                NavigationLink { BestBallRosterView(viewModel: viewModel, memberID: member.id) } label: {
                    memberAvatar(member, url: avatarURL, isMe: isMe)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("View \(member.displayName)’s roster")
            }
            NavigationLink { BestBallRosterView(viewModel: viewModel, memberID: member.id) } label: {
                layout {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(member.displayName).font(.subheadline.weight(isMe ? .heavy : .semibold))
                                .lineLimit(2).minimumScaleFactor(0.85)
                            if isMe && (!stackedScores || record == nil) { youLabel }
                        }
                        if let record, stackedScores {
                            HStack(spacing: 4) {
                                if isMe { youLabel }
                                Text("W–L \(record)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let record, !stackedScores {
                        Text(record).font(.subheadline.weight(.semibold).monospacedDigit())
                            .lineLimit(1).minimumScaleFactor(0.75)
                            .frame(width: 44, alignment: .trailing)
                    }
                    score()
                }
                .foregroundStyle(isMe ? DuelStyle.purple : .primary)
                .multilineTextAlignment(.leading)
                .padding(.vertical, 4).frame(minHeight: 46).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityHint("View roster")
                .accessibilityIdentifier("standingsRoster-\(member.id)")
        }
        .padding(.horizontal, 7)
        .background {
            if isMe {
                RoundedRectangle(cornerRadius: 10).fill(DuelStyle.purple.opacity(0.14))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DuelStyle.purple.opacity(0.32)))
            }
        }
        .padding(.horizontal, -7)
    }

    @ViewBuilder private func memberAvatar(_ member: BestBallMember, url: String, isMe: Bool) -> some View {
        if member.isBot {
            Image(systemName: "cpu").font(.caption.weight(.bold)).foregroundStyle(.orange)
                .frame(width: 28, height: 28).background(.orange.opacity(0.12), in: Circle())
        } else if !url.isEmpty {
            DuelAvatar(name: member.displayName, size: 28, url: URL(string: url))
        } else {
            teamAvatar(member.displayName, isMe: isMe)
        }
    }

    // MARK: - Matchups Section

    private var matchupsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Week \(viewModel.selectedWeek) Matchups")
                    .font(.headline)
                Spacer()
                if let onShowAllMatchups {
                    Button("All Matchups", action: onShowAllMatchups)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(brandPurple)
                }
            }

            ForEach(viewModel.currentWeekMatchups) { matchup in
                Button {
                    onSelectMatchup?(matchup)
                } label: {
                    matchupCard(matchup)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    private func matchupCard(_ matchup: BestBallMatchup) -> some View {
        let m1Name = viewModel.memberName(for: matchup.member1ID)
        let m2Name = viewModel.memberName(for: matchup.member2ID)
        let hasScores = matchup.member1Score > 0 || matchup.member2Score > 0
        let isMyMatchup = matchup.member1ID == viewModel.myMemberID || matchup.member2ID == viewModel.myMemberID

        func sideRow(name: String, memberID: String, score: Double) -> some View {
            HStack(spacing: 8) {
                teamAvatar(name, isMe: memberID == viewModel.myMemberID)
                if matchup.winnerID == memberID {
                    Image(systemName: "crown.fill")
                        .font(.caption2)
                        .foregroundStyle(Color(red: 0.95, green: 0.78, blue: 0.20))
                }
                Text(name)
                    .font(.subheadline.weight(memberID == viewModel.myMemberID ? .bold : .medium))
                    .foregroundStyle(memberID == viewModel.myMemberID ? brandPurple : .primary)
                    .lineLimit(1)
                Spacer()
                if hasScores {
                    Text(String(format: "%.1f", score))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(matchup.winnerID == memberID ? brandPurple : .primary)
                }
            }
        }

        return HStack(spacing: 10) {
            VStack(spacing: 8) {
                sideRow(name: m1Name, memberID: matchup.member1ID, score: matchup.member1Score)
                HStack(spacing: 8) {
                    Rectangle()
                        .fill(Color(.systemGray4))
                        .frame(height: 1)
                    Text("VS")
                        .font(.system(size: 8, weight: .heavy))
                        .foregroundStyle(.tertiary)
                    Rectangle()
                        .fill(Color(.systemGray4))
                        .frame(height: 1)
                }
                sideRow(name: m2Name, memberID: matchup.member2ID, score: matchup.member2Score)
            }
            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(isMyMatchup ? brandPurple.opacity(0.06) : Color.chip.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(isMyMatchup ? brandPurple.opacity(0.25) : Color.clear, lineWidth: 1.5)
        )
    }
}

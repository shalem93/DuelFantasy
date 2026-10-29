import SwiftUI

/// Wrapper to disambiguate NavigationLink values from matchup IDs (both are String)
struct BestBallMemberNavID: Hashable {
    let memberID: String
}

struct BestBallStandingsView: View {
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
            VStack(spacing: 16) {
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
            .padding(16)
        }
        .background(DuelStyle.page)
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

    // MARK: - Week Navigator

    private func weekNavigator(_ league: BestBallLeague) -> some View {
        HStack {
            Button {
                if viewModel.selectedWeek > 1 {
                    viewModel.selectedWeek -= 1
                    viewModel.loadMatchupsForWeek(week: viewModel.selectedWeek, league: league)
                }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.headline)
                    .foregroundStyle(viewModel.selectedWeek > 1 ? brandPurple : .secondary)
                    .frame(width: 44, height: 44)
            }
            .disabled(viewModel.selectedWeek <= 1)

            Spacer()

            VStack(spacing: 2) {
                Text("Week \(viewModel.selectedWeek) of \(league.totalWeeks)")
                    .font(.headline)
                Label(league.sport, systemImage: sportIcon(league.sport))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                let realWeek = BestBallSeasonHelper.currentWeekNumber(for: league.sport)
                // One week past the current one is browsable so next week's
                // matchups are visible before they start.
                let maxWeek = min(max(league.currentWeek, realWeek) + 1, league.totalWeeks)
                if viewModel.selectedWeek < maxWeek {
                    viewModel.selectedWeek += 1
                    viewModel.loadMatchupsForWeek(week: viewModel.selectedWeek, league: league)
                }
            } label: {
                let realWeek = BestBallSeasonHelper.currentWeekNumber(for: league.sport)
                let maxWeek = min(max(league.currentWeek, realWeek) + 1, league.totalWeeks)
                Image(systemName: "chevron.right")
                    .font(.headline)
                    .foregroundStyle(viewModel.selectedWeek < maxWeek ? brandPurple : .secondary)
                    .frame(width: 44, height: 44)
            }
            .disabled(viewModel.selectedWeek >= min(max(league.currentWeek, BestBallSeasonHelper.currentWeekNumber(for: league.sport)) + 1, league.totalWeeks))
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(DuelStyle.border, lineWidth: 1))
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
        let palette = isMe
            ? [brandPurple, Color(red: 0.35, green: 0.18, blue: 0.80)]
            : palettes[abs(name.hashValue) % palettes.count]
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
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(viewModel.standings.isEmpty ? "Teams" : viewModel.playoffSnapshot?.isComplete == true ? "Final standings" : viewModel.currentLeague?.hasPlayoffs == true ? "Regular season" : "Standings").font(.title3.weight(.heavy))
                Spacer()
                Text("\(viewModel.currentMembers.count) teams").font(.caption).foregroundStyle(.secondary)
            }.padding(.bottom, 4)

            if usesLiveDingersStandings && !viewModel.liveHRByMember.isEmpty {
                // Dingers-only: always prefer live HR counts when available
                let liveStandings = viewModel.currentMembers.map { member -> (member: BestBallMember, hr: Int) in
                    let hr = viewModel.liveHRByMember[member.id]?.values.reduce(0, +) ?? 0
                    return (member, Int(hr))
                }.sorted { $0.hr > $1.hr }

                // Header
                HStack {
                    Text("#")
                        .frame(width: 24, alignment: .leading)
                    Text("TEAM")
                    Spacer()
                    Text("HR")
                        .frame(width: 56, alignment: .trailing)
                }
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)

                ForEach(Array(liveStandings.enumerated()), id: \.element.member.id) { idx, entry in
                    standingMemberRow(entry.member, rank: idx + 1) {
                        Text("\(entry.hr)").font(.subheadline.weight(.semibold).monospacedDigit())
                            .frame(width: 56, alignment: .trailing)
                    }
                }
            } else if !viewModel.standings.isEmpty {
                // Normal (non-dingers) standings from DB
                // Filter to only members that exist in this league
                let validMemberIDs = Set(viewModel.currentMembers.map(\.id))
                let filteredStandings = viewModel.standings.filter { validMemberIDs.contains($0.memberID) }

                // Header
                HStack {
                    Text("#")
                        .frame(width: 24, alignment: .leading)
                    Text("TEAM")
                    Spacer()
                    if viewModel.currentLeague?.isDingersOnly != true {
                        Text("W-L").frame(width: 42, alignment: .trailing)
                    }
                    Text(viewModel.currentLeague?.isDingersOnly == true ? "HR" : "PTS")
                        .frame(width: 60, alignment: .trailing)
                }
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)

                ForEach(filteredStandings) { standing in
                    // Keep the score visible while member details are loading.
                    let member = viewModel.currentMembers.first(where: { $0.id == standing.memberID })
                        ?? BestBallMember(id: standing.memberID, leagueID: standing.leagueID, userID: nil,
                                          slotIndex: 0, displayName: viewModel.memberName(for: standing.memberID), isBot: false)
                    standingMemberRow(member, rank: standing.rank) {
                        if viewModel.currentLeague?.isDingersOnly != true {
                            Text("\(standing.wins)-\(standing.losses)")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.primary).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                .frame(width: 42, alignment: .trailing)
                        }
                        Text(String(format: viewModel.currentLeague?.isDingersOnly == true ? "%.0f" : "%.1f", standing.totalPoints))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                            .frame(width: 60, alignment: .trailing)
                    }
                }
            } else if viewModel.currentLeague?.isDingersOnly == true && viewModel.liveHRByMember.isEmpty {
                // Loading state for dingers-only before any data arrives
                VStack(spacing: 12) {
                    if viewModel.isLoadingDingersHR {
                        ProgressView()
                            .tint(brandPurple)
                        Text("Loading HR counts…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Tap \"Refresh HR Counts\" to load standings")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
            } else {
                // No standings yet — show members with tap to view roster
                Text("No weekly scores yet — tap a team to view their roster")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 4)

                ForEach(viewModel.currentMembers) { member in
                    standingMemberRow(member) {
                        let count = viewModel.draftState?.roster(for: member.id).count ?? 0
                        Text("\(count) players").font(.caption).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(16)
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    /// Avatar opens the social card; the name/score still opens the roster.
    /// Keep these separate controls so a profile tap cannot also navigate away.
    private func standingMemberRow<Score: View>(_ member: BestBallMember, rank: Int? = nil,
                                                 @ViewBuilder score: () -> Score) -> some View {
        let isMe = member.id == viewModel.myMemberID
        let avatarURL = member.userID.flatMap { memberAvatars[$0.lowercased()] } ?? ""
        return HStack(spacing: 6) {
            if let rank { rankBadge(rank) }
            if let target = PlayerProfileTarget.member(member, viewerID: auth.userID ?? viewModel.userID, avatarURL: avatarURL) {
                Button {
                    Haptics.light()
                    previewedUser = target
                } label: {
                    memberAvatar(member, url: avatarURL, isMe: isMe)
                        .frame(width: 40, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel("View \(member.displayName)’s player card")
                    .accessibilityIdentifier("standingsProfile-\(member.id)")
            } else {
                NavigationLink { BestBallRosterView(viewModel: viewModel, memberID: member.id) } label: {
                    memberAvatar(member, url: avatarURL, isMe: isMe).frame(width: 40, height: 44)
                }.buttonStyle(.plain).accessibilityLabel("View \(member.displayName)’s roster")
            }
            NavigationLink { BestBallRosterView(viewModel: viewModel, memberID: member.id) } label: {
                HStack(spacing: 8) {
                    Text(member.displayName).font(.subheadline.weight(isMe ? .bold : .medium)).lineLimit(1)
                    Spacer(minLength: 0)
                    score()
                }.foregroundStyle(isMe ? brandPurple : .primary)
                    .frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityIdentifier("standingsRoster-\(member.id)")
        }
        .padding(.horizontal, 6)
        .background(isMe ? brandPurple.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, -6)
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

    private func sportIcon(_ sport: String) -> String {
        switch sport {
        case "NBA", "NCAAB": return "basketball"
        case "NHL": return "hockey.puck"
        case "MLB": return "baseball"
        case "NFL", "CFB": return "football"
        case "EPL": return "soccerball"
        default: return "sportscourt"
        }
    }
}

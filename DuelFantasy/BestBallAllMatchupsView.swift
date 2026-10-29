import SwiftUI

struct BestBallAllMatchupsView: View {
    @Bindable var viewModel: BestBallViewModel
    let onSelectMatchup: (BestBallMatchup) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var week: Int
    @State private var refreshError: String?

    init(viewModel: BestBallViewModel, onSelectMatchup: @escaping (BestBallMatchup) -> Void) {
        self.viewModel = viewModel
        self.onSelectMatchup = onSelectMatchup
        _week = State(initialValue: max(1, min(viewModel.selectedWeek, viewModel.currentLeague?.totalWeeks ?? 1)))
    }

    private var brandPurple: Color { Color(red: 0.48, green: 0.23, blue: 0.93) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let league = viewModel.currentLeague, !league.isDingersOnly || league.hasPlayoffs {
                    HStack {
                        BestBallMatchupWeekPicker(week: $week, totalWeeks: league.totalWeeks)
                        Spacer()
                        Text(league.isDingersOnly ? "HR" : "FPTS")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .background(Color(.systemBackground))

                    ScrollView {
                        matchupList(league)
                            .padding(16)
                    }
                    .pullToRefresh {
                        do {
                            try await viewModel.refreshMatchupScores(leagueID: league.id)
                            refreshError = nil
                        } catch is CancellationError {
                        } catch {
                            refreshError = "Couldn’t refresh scores. Pull down to try again."
                        }
                    }
                } else {
                    ContentUnavailableView("No head-to-head matchups", systemImage: "sportscourt",
                                           description: Text("This league uses season-long standings."))
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 2) {
                        Text("All Matchups").font(.headline)
                        Text(viewModel.currentLeague?.title ?? "League")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
        }
        .tint(brandPurple)
    }

    private func matchupList(_ league: BestBallLeague) -> some View {
        let matchups = viewModel.matchupsForWeek(week, league: league)
        // Put the user's pairing first, preserving schedule order for everyone else.
        let ordered = matchups.filter(isMyMatchup) + matchups.filter { !isMyMatchup($0) }
        let pairedMembers = Set(matchups.flatMap { [$0.member1ID, $0.member2ID] })
        let playoff = viewModel.playoffSnapshot
        let inPlayoffs = playoff.map { week > $0.regularEndWeek } ?? false
        let byes = matchups.isEmpty ? [] : viewModel.currentMembers.filter { member in
            guard !pairedMembers.contains(member.id) else { return false }
            if inPlayoffs {
                return playoff?.format.qualifiers == 6 && week == (playoff?.regularEndWeek ?? 0) + 1
                    && playoff?.seeds.prefix(2).contains(member.id) == true
            }
            return true
        }

        return LazyVStack(spacing: 14) {
            if let refreshError {
                Text(refreshError)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if ordered.isEmpty {
                ContentUnavailableView("No matchups scheduled", systemImage: "calendar",
                                       description: Text("There are no matchups for Week \(week). Choose another week to browse the schedule."))
            } else {
                ForEach(ordered) { matchup in
                    Button {
                        Haptics.light()
                        onSelectMatchup(matchup)
                        dismiss()
                    } label: {
                        matchupCard(matchup)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Open this Week \(week) matchup")
                }
                ForEach(byes) { member in
                    HStack {
                        Text(member.displayName).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(inPlayoffs ? "First-round bye" : "Bye week").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
    }

    private func isMyMatchup(_ matchup: BestBallMatchup) -> Bool {
        matchup.member1ID == viewModel.myMemberID || matchup.member2ID == viewModel.myMemberID
    }

    private func matchupCard(_ matchup: BestBallMatchup) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if isMyMatchup(matchup) {
                Label("Your matchup", systemImage: "person.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(brandPurple)
            }
            teamRow(memberID: matchup.member1ID, score: matchup.member1Score)
            Divider().padding(.leading, 52)
            teamRow(memberID: matchup.member2ID, score: matchup.member2Score)
        }
        .padding(16)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(isMyMatchup(matchup) ? brandPurple.opacity(0.3) : .clear, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.04), radius: 8, y: 3)
    }

    private func teamRow(memberID: String, score: Double) -> some View {
        let name = viewModel.memberName(for: memberID)
        let isMe = memberID == viewModel.myMemberID
        let standing = viewModel.standings.first { $0.memberID == memberID }
        let initialWords = name.split(separator: " ").prefix(2).compactMap(\.first)
        let initials = initialWords.count > 1 ? String(initialWords) : String(name.prefix(2))

        return HStack(spacing: 12) {
            Text(initials.uppercased())
                .font(.caption.weight(.bold))
                .foregroundStyle(isMe ? .white : brandPurple)
                .frame(width: 40, height: 40)
                .background(isMe ? brandPurple : brandPurple.opacity(0.1), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(isMe ? brandPurple : .primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let standing {
                    Text("\(standing.wins)-\(standing.losses)\(isMe ? " · You" : "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if isMe {
                    Text("You").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Text(score, format: .number.precision(.fractionLength(1)))
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(.primary)
                .fixedSize()
                .accessibilityLabel("\(score.formatted(.number.precision(.fractionLength(1)))) fantasy points")
        }
    }
}

/// Shared compact week control for the matchup and the full league schedule.
struct BestBallMatchupWeekPicker: View {
    @Binding var week: Int
    let totalWeeks: Int

    var body: some View {
        HStack(spacing: 0) {
            Button {
                Haptics.light()
                week = max(1, week - 1)
            } label: {
                Image(systemName: "chevron.left").frame(width: 36, height: 44)
            }
            .disabled(week <= 1)
            .accessibilityLabel("Previous week")

            Menu {
                Picker("Week", selection: $week) {
                    ForEach(1...max(1, totalWeeks), id: \.self) { value in
                        Text("Week \(value)").tag(value)
                    }
                }
            } label: {
                Text("Week \(week)")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .frame(minWidth: 68, minHeight: 44)
            }
            .accessibilityLabel("Select week, Week \(week)")

            Button {
                Haptics.light()
                week = min(max(1, totalWeeks), week + 1)
            } label: {
                Image(systemName: "chevron.right").frame(width: 36, height: 44)
            }
            .disabled(week >= max(1, totalWeeks))
            .accessibilityLabel("Next week")
        }
        .buttonStyle(.plain)
        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
        .overlay { Capsule().strokeBorder(Color(.systemGray4).opacity(0.6), lineWidth: 1) }
        .fixedSize(horizontal: true, vertical: false)
    }
}

import SwiftUI

/// A finished DFS entry, read-only: the lineup with each pick's points,
/// salary and field ownership, then the contest standings with that entry
/// pinned. Opened from a profile's DFS results (anyone's), so unlike
/// DFSPastStandingsView it never runs the settlement repairs and RR
/// corrections that screen applies to the viewer's own entries.
struct DFSEntryResultView: View {
    let tournamentID: String
    /// dfs_tournament_results.id of the entry that was tapped.
    let entryID: String
    let accessToken: String

    @State private var tournament: DFSTournamentRecord?
    @State private var standings: [Standing] = []
    @State private var ownershipByKey: [String: Int] = [:]
    @State private var isLoading = true
    @State private var visibleCount = 25
    @State private var expandedID: String?

    private struct Standing: Identifiable {
        let record: DFSTournamentResultRecord
        let rank: Int
        var id: String { record.id }
    }

    private var brandPurple: Color {
        Color(red: 0.48, green: 0.23, blue: 0.93)
    }

    private var focused: Standing? {
        standings.first { $0.id == entryID }
    }

    private var isCaptainMode: Bool {
        tournament?.isSingleGame ?? (tournamentID.contains("-sg-") || tournamentID.hasPrefix("ufc-"))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if isLoading {
                    ProgressView()
                        .padding(.top, 60)
                } else if let focused {
                    header(focused)
                    lineupCard(focused)
                    standingsCard(focused)
                } else {
                    ContentUnavailableView("Results unavailable", systemImage: "trophy",
                                           description: Text("This contest's standings couldn't be loaded."))
                        .padding(.top, 40)
                }
            }
            .padding(16)
        }
        .background(
            LinearGradient(
                colors: [
                    Color.wash(red: 0.94, green: 0.98, blue: 0.95),
                    Color.wash(red: 0.95, green: 0.97, blue: 1.00),
                    Color.wash(red: 0.98, green: 0.99, blue: 1.00)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
        .navigationTitle(focused?.record.entryName ?? "Result")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    // MARK: - Header

    private func header(_ entry: Standing) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if let league = tournament?.league {
                    Text(league)
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.2))
                        .clipShape(Capsule())
                }
                Text(tournament?.title ?? "Contest")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                if let lock = tournament?.lockTime {
                    Text(lock.formatted(date: .abbreviated, time: .omitted))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text("#\(entry.rank.formatted())")
                    .font(.system(size: 34, weight: .bold).monospacedDigit())
                Text("of \(standings.count.formatted())")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(String(format: "%.1f pts", entry.record.totalPoints))
                        .font(.headline.monospacedDigit())
                    Text("\(entry.record.rrDelta >= 0 ? "+" : "")\(entry.record.rrDelta) RR")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(entry.record.rrDelta >= 0 ? .green : Color(red: 1, green: 0.45, blue: 0.45))
                }
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .background(
            LinearGradient(
                colors: [Color(red: 0.10, green: 0.12, blue: 0.22), Color(red: 0.15, green: 0.20, blue: 0.35)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 6)
    }

    // MARK: - Lineup

    private func lineupCard(_ entry: Standing) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Lineup")
                    .font(.headline)
                Spacer()
                Text("OWN · PTS")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, 8)
            lineupRows(entry.record, compact: false)
        }
        .padding(16)
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    private func lineupRows(_ record: DFSTournamentResultRecord, compact: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(record.lineupPlayerIDs.enumerated()), id: \.offset) { index, pid in
                let name = index < record.lineupPlayerNames.count && !record.lineupPlayerNames[index].isEmpty
                    ? record.lineupPlayerNames[index] : pid
                let isMVP = isCaptainMode && index == 0
                let slot = isMVP ? "MVP" : (tournament?.playerPositions?[pid] ?? "")
                let pts = record.playerPoints?[pid]
                HStack(spacing: 10) {
                    Text(slot.isEmpty ? "–" : slot)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(isMVP ? .black : .secondary)
                        .frame(width: 34, height: 20)
                        .background(isMVP ? Color.yellow : Color.chip)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name)
                            .font(compact ? .caption.weight(.medium) : .subheadline.weight(.medium))
                            .lineLimit(1)
                        if let sal = salary(pid, in: record) {
                            Text("$\(sal.formatted())")
                                .font(compact ? .system(size: 10).monospacedDigit() : .caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let pct = ownershipByKey[dfsOwnershipNameKey(name)] {
                        Text("\(pct)%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(pts.map { String(format: "%.1f", $0) } ?? "–")
                        .font((compact ? Font.caption : .subheadline).weight(.semibold).monospacedDigit())
                        .foregroundStyle((pts ?? 0) > 0 ? brandPurple : .secondary)
                        .frame(minWidth: 42, alignment: .trailing)
                }
                .padding(.vertical, compact ? 4 : 7)
                if index < record.lineupPlayerIDs.count - 1 {
                    Divider().padding(.leading, 44)
                }
            }
            let salaries = record.lineupPlayerIDs.compactMap { salary($0, in: record) }
            if !salaries.isEmpty {
                Divider()
                HStack {
                    Text("Total salary")
                    Spacer()
                    Text("$\(salaries.reduce(0, +).formatted())")
                        .fontWeight(.semibold)
                        .monospacedDigit()
                }
                .font(compact ? .caption : .subheadline)
                .foregroundStyle(.secondary)
                .padding(.top, compact ? 4 : 8)
            }
        }
    }

    /// The entry's own salary, else the contest's price list (entries saved
    /// before salaries were stored per lineup).
    private func salary(_ pid: String, in record: DFSTournamentResultRecord) -> Int? {
        if let sal = record.playerSalaries?[pid], sal > 0 { return sal }
        if let sal = tournament?.playerSalaries?[pid], sal > 0 { return sal }
        return nil
    }

    // MARK: - Standings

    private func standingsCard(_ entry: Standing) -> some View {
        let top = Array(standings.prefix(visibleCount))
        let pinned = top.contains { $0.id == entry.id } ? nil : entry
        return VStack(alignment: .leading, spacing: 6) {
            Text("Standings")
                .font(.headline)
                .padding(.bottom, 4)
            ForEach(top) { standingRow($0, isFocused: $0.id == entry.id) }
            if visibleCount < standings.count {
                Button {
                    visibleCount += 25
                } label: {
                    Text("Show more")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(brandPurple)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
            }
            if let pinned {
                Divider()
                standingRow(pinned, isFocused: true)
            }
        }
        .padding(16)
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 4)
    }

    private func standingRow(_ s: Standing, isFocused: Bool) -> some View {
        VStack(spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    expandedID = expandedID == s.id ? nil : s.id
                }
            } label: {
                HStack(spacing: 8) {
                    Text("\(s.rank)")
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 36, alignment: .leading)
                    Text(s.record.entryName)
                        .font(.subheadline.weight(isFocused ? .bold : .medium))
                        .foregroundStyle(isFocused ? brandPurple : .primary)
                        .lineLimit(1)
                    Spacer()
                    Text(String(format: "%.1f", s.record.totalPoints))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                    Image(systemName: expandedID == s.id ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 6)
                .background(isFocused ? brandPurple.opacity(0.08) : .clear)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expandedID == s.id {
                lineupRows(s.record, compact: true)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 6)
            }
        }
    }

    // MARK: - Loading

    private func load() async {
        defer { isLoading = false }
        async let meta = try? SupabaseService.shared.fetchTournamentWithPositions(id: tournamentID, accessToken: accessToken)
        async let rows = try? SupabaseService.shared.fetchTournamentResults(tournamentID: tournamentID, accessToken: accessToken)
        let (t, results) = await (meta, rows)
        tournament = t ?? nil
        let sorted = (results ?? []).sorted { $0.totalPoints > $1.totalPoints }

        // Ties share a rank, like the contest's own standings.
        var ranked: [Standing] = []
        for (i, r) in sorted.enumerated() {
            let rank = i > 0 && abs(r.totalPoints - sorted[i - 1].totalPoints) < 0.001 ? ranked[i - 1].rank : i + 1
            ranked.append(Standing(record: r, rank: rank))
        }
        standings = ranked

        // Ownership by name (dk-slug and two-way ids share a person), one
        // count per lineup.
        var counts: [String: Int] = [:]
        for r in sorted {
            var seen = Set<String>()
            for (i, pid) in r.lineupPlayerIDs.enumerated() {
                let name = i < r.lineupPlayerNames.count && !r.lineupPlayerNames[i].isEmpty ? r.lineupPlayerNames[i] : pid
                let key = dfsOwnershipNameKey(name)
                if seen.insert(key).inserted { counts[key, default: 0] += 1 }
            }
        }
        let field = Double(max(sorted.count, 1))
        ownershipByKey = counts.mapValues { Int((Double($0) / field * 100).rounded()) }
    }
}

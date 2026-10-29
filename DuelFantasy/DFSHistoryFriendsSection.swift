import SwiftUI

struct DFSHistoryFriendsSection<Lineup: View>: View {
    let viewModel: DFSViewModel
    let tournamentID: String
    var refreshID: Int = 0
    var preferStoredRanks = false
    @ViewBuilder var lineup: (DFSTournamentResultRecord) -> Lineup
    @State private var store: DFSHistoryFriendsStore
    @State private var expanded: Set<String> = []

    init(viewModel: DFSViewModel, tournamentID: String, refreshID: Int = 0, preferStoredRanks: Bool = false,
         store: DFSHistoryFriendsStore? = nil, @ViewBuilder lineup: @escaping (DFSTournamentResultRecord) -> Lineup) {
        self.viewModel = viewModel; self.tournamentID = tournamentID; self.refreshID = refreshID; self.lineup = lineup
        self.preferStoredRanks = preferStoredRanks
        _store = State(initialValue: store ?? DFSHistoryFriendsStore())
    }

    private var records: [DFSTournamentResultRecord] { viewModel.pastTournamentResultRecords }
    private var rows: [DFSHistoryFriendResult] {
        DFSHistoryFriends.rows(tournamentID: tournamentID, friends: store.friends, records: records, entries: store.entries, preferStoredRanks: preferStoredRanks)
    }
    private var loadKey: Int {
        var hash = Hasher()
        hash.combine(tournamentID); hash.combine(viewModel.userID); hash.combine(viewModel.accessToken != nil); hash.combine(refreshID)
        for record in records {
            hash.combine(record.id); hash.combine(record.userID); hash.combine(record.entryName)
        }
        return hash.finalize()
    }

    var body: some View {
        // Keep a mounted container so the initial lookup runs before any rows exist.
        VStack(spacing: 0) {
            if store.isLoading || !rows.isEmpty || store.error != nil {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("Friends in this contest", systemImage: "person.2.fill")
                            .font(.headline).foregroundStyle(DuelStyle.purple)
                            .accessibilityIdentifier("dfs-history-friends")
                        Spacer()
                        if store.isLoading { ProgressView().controlSize(.small) }
                    }
                    if let error = store.error {
                        HStack {
                            Text(error).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Retry") { Task { await load() } }.font(.caption.weight(.bold))
                        }
                    }
                    ForEach(rows) { row in
                        resultRow(row)
                    }
                }
                .padding(16).background(Color.card, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(DuelStyle.purple.opacity(0.18)))
            }
        }
        .task(id: loadKey) { await load() }
    }

    private func resultRow(_ row: DFSHistoryFriendResult) -> some View {
        VStack(spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if expanded.contains(row.id) { expanded.remove(row.id) }
                    else { expanded.insert(row.id) }
                }
            } label: {
                HStack(spacing: 10) {
                    DuelAvatar(name: row.friend.name, size: 38, url: row.friend.avatarURL)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.friend.name).font(.subheadline.weight(.bold)).lineLimit(1)
                        Text(row.rank.map { "#\($0.formatted()) · Lineup \(row.lineupNumber)" }
                             ?? "Lineup \(row.lineupNumber) · Placement unavailable")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(row.points.map { String(format: "%.1f", $0) } ?? "—")
                            .font(.title3.weight(.heavy).monospacedDigit())
                        Text(row.record != nil ? "FINAL FPTS" : "SAVED FPTS")
                            .font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                    }
                    Image(systemName: expanded.contains(row.id) ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.bold)).foregroundStyle(DuelStyle.purple)
                }.padding(.vertical, 6).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityIdentifier("dfs-history-friend-\(row.friend.id)-\(row.lineupNumber)")
                .accessibilityHint("Show players and final scores")
            if expanded.contains(row.id) {
                if let record = row.record {
                    lineup(record)
                } else if let entry = row.submitted {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("The final result isn't available yet. This is the submitted lineup.")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(Array(entry.lineupPlayerIDs.enumerated()), id: \.offset) { index, id in
                            let name = entry.lineupPlayerNames.flatMap { index < $0.count ? $0[index] : nil } ?? "Player"
                            HStack(spacing: 10) {
                                PlayerPortrait(playerID: id, name: name, team: "", position: "", size: 32)
                                Text(name).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text("—").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }.padding(10).background(DuelStyle.purple.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
    }

    private func load() async {
        await store.load(tournamentID: tournamentID, records: records,
                         userID: viewModel.userID, accessToken: viewModel.accessToken)
    }
}

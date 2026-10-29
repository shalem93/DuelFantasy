import SwiftUI

/// The same detailed final standings used by My Contests, with a read-only
/// archive loader and the exact profile entry pinned and highlighted.
struct DFSEntryResultView: View {
    let tournamentID: String
    let entryID: String
    let accessToken: String
    var entryName: String?
    @EnvironmentObject private var auth: AuthViewModel
    @State private var store: DFSArchivedStandingsStore

    init(tournamentID: String, entryID: String, accessToken: String, entryName: String? = nil,
         initialRecord: DFSTournamentResultRecord? = nil, initialTournament: DFSTournamentRecord? = nil) {
        self.tournamentID = tournamentID; self.entryID = entryID
        self.accessToken = accessToken; self.entryName = entryName
        _store = State(initialValue: DFSArchivedStandingsStore(tournamentID: tournamentID, entryID: entryID,
            initialRecord: initialRecord, initialTournament: initialTournament))
    }

    var body: some View {
        Group {
            if let result = store.result {
                DFSPastStandingsView(viewModel: store.viewModel, result: result,
                    archivedEntryID: store.focusedRecord?.id ?? entryID,
                    archivedEntryName: store.focusedRecord?.entryName ?? entryName,
                    archiveError: store.error, refreshArchive: { await load() })
            } else if let error = store.error {
                ContentUnavailableView {
                    Label("Standings unavailable", systemImage: "trophy")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try again") { Task { await load() } }
                        .buttonStyle(.borderedProminent).tint(DuelStyle.purple)
                }
            } else {
                VStack(spacing: 14) {
                    ProgressView().tint(DuelStyle.purple)
                    Text("Loading final standings…").font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(DuelStyle.page.ignoresSafeArea())
        .navigationTitle("Standings")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(auth.userID ?? "")|\(tournamentID)|\(entryID)") { await load() }
    }

    private func load() async {
        await store.load(viewerID: auth.userID, accessToken: auth.accessToken ?? accessToken)
    }
}

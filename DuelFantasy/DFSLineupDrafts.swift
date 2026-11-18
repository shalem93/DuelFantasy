import Foundation
import CryptoKit

/// An unfinished entry is separate from submitted lineups and from other
/// public formats or private contests on the same slate.
nonisolated struct DFSLineupDraftContext: Codable, Hashable {
    let userID: String
    let tournamentID: String
    let editingLineupNumber: Int?
    let privateContestID: UUID?
    let privateLineupNumber: Int?
}

nonisolated struct DFSLineupDraft: Codable {
    let context: DFSLineupDraftContext
    let playerIDs: Set<String>
    let players: [String: DFSSubmittedPlayer]
    let mvpPlayerID: String?
    let positionFilter: String?
    let gameFilter: String?
    let savedAt: Date
}

/// Small files in Application Support survive navigation and app restarts
/// without putting lineup blobs into the shared preferences domain.
@MainActor final class DFSLineupDraftStore {
    static let shared = DFSLineupDraftStore()
    private let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? URL.applicationSupportDirectory.appendingPathComponent("DFSLineupDrafts", isDirectory: true)
    }

    private func url(for context: DFSLineupDraftContext) -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let name = SHA256.hash(data: (try? encoder.encode(context)) ?? Data())
            .map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name).appendingPathExtension("json")
    }

    func load(_ context: DFSLineupDraftContext, now: Date = Date()) -> DFSLineupDraft? {
        guard let data = try? Data(contentsOf: url(for: context)),
              let draft = try? JSONDecoder().decode(DFSLineupDraft.self, from: data),
              draft.context == context else { return nil }
        guard now.timeIntervalSince(draft.savedAt) < 30 * 24 * 3600 else {
            remove(context)
            return nil
        }
        return draft
    }

    func save(_ draft: DFSLineupDraft) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(draft).write(to: url(for: draft.context), options: .atomic)
        } catch {
            print("[DFS] Couldn't save unfinished lineup: \(error.localizedDescription)")
        }
    }

    func remove(_ context: DFSLineupDraftContext) {
        try? FileManager.default.removeItem(at: url(for: context))
    }
}

extension DFSViewModel {
    private var currentLineupDraftContext: DFSLineupDraftContext? {
        guard let userID, let tournament else { return nil }
        return .init(userID: userID.lowercased(), tournamentID: tournament.id,
            editingLineupNumber: activePrivateContest == nil ? editingLineupNumber : nil,
            privateContestID: activePrivateContest?.id,
            privateLineupNumber: activePrivateContest == nil ? nil : activePrivateContestLineupNumber)
    }

    /// Called by the shared builder, after each route has selected its exact
    /// tournament and established whether this is a new entry or an edit.
    @discardableResult func beginLineupEditing() -> DFSLineupDraftContext? {
        isEditingLineup = true
        guard let context = currentLineupDraftContext, let tournament,
              !isTournamentLocked(tournament) else { return nil }
        guard lineupDraftContext != context else { return context }
        lineupDraftContext = context
        if let draft = lineupDraftStore.load(context) {
            selectedSubmittedPlayers = draft.players.filter { draft.playerIDs.contains($0.key) }
            selectedPlayerIDs = draft.playerIDs
            mvpPlayerID = tournament.isSingleGame && draft.playerIDs.contains(draft.mvpPlayerID ?? "") ? draft.mvpPlayerID : nil
            selectedPositionFilter = draft.positionFilter
            selectedGameFilter = draft.gameFilter
        }
        saveLineupDraft(context)
        return context
    }

    func saveLineupDraft(_ context: DFSLineupDraftContext?) {
        guard let context, isEditingLineup, lineupDraftContext == context,
              currentLineupDraftContext == context, let tournament,
              !isTournamentLocked(tournament) else { return }
        let identities = Dictionary(selectedPlayers.map { ($0.id, DFSSubmittedPlayer($0)) }, uniquingKeysWith: { a, _ in a })
        lineupDraftStore.save(.init(context: context, playerIDs: selectedPlayerIDs,
            players: identities, mvpPlayerID: mvpPlayerID, positionFilter: selectedPositionFilter,
            gameFilter: selectedGameFilter, savedAt: Date()))
    }

    func endLineupEditing(_ context: DFSLineupDraftContext?) {
        // A dismissed builder must not save or clear another account/contest.
        guard context == lineupDraftContext else { return }
        saveLineupDraft(context)
        lineupDraftContext = nil
        isEditingLineup = false
        editingLineupNumber = nil
        searchText = ""
    }

    /// Only a successful save consumes the draft. Invalidated immediately so
    /// the builder's disappearing/onChange callbacks cannot recreate it.
    func discardLineupDraft(_ context: DFSLineupDraftContext?) {
        guard let context else { return }
        lineupDraftStore.remove(context)
        if lineupDraftContext == context {
            lineupDraftContext = nil
            isEditingLineup = false
            editingLineupNumber = nil
            searchText = ""
        }
    }
}

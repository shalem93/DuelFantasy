import Foundation
import SwiftUI

extension DFSViewModel {
    /// Read schedule-only data for entered future dates. Keep it separate from
    /// the active slate's games, players, scoring and upcoming-date discovery.
    func refreshUpcomingContestSchedules(force: Bool = false, session: URLSession = .shared) async {
        guard let league = DFSSport(rawValue: sport) else { return }
        let today = DFSSlateDateScope.slateDay(Date())
        let dates = Set(enteredTournamentIDs.compactMap { Self.embeddedSlateDay(from: $0) }.filter { $0 > today })
        for day in dates.sorted() {
            guard !Task.isCancelled else { return }
            if !force, Date().timeIntervalSince(upcomingScheduleCheckedAt[day] ?? .distantPast) < 300 { continue }
            do {
                let games = try await DFSDatedGame.fetch(sport: league, date: day, session: session)
                guard !Task.isCancelled else { return }
                for game in games {
                    upcomingContestGames[game.id] = .init(id: game.id, awayTeam: game.awayTeam,
                        homeTeam: game.homeTeam, startTime: game.startTime, state: game.state)
                }
                upcomingScheduleCheckedAt[day] = Date()
            } catch {
                // Retain the last verified kickoff during a transient failure.
                print("[DFS-\(sport)] Upcoming schedule unavailable: \(error.localizedDescription)")
            }
        }
    }

    func upcomingStartLabel(for tournament: DFSTournament) -> String {
        let start = lockTimeForTournament(tournament)
        guard start != .distantFuture, start != .distantPast else { return "Kickoff pending" }
        return Calendar.current.isDateInToday(start)
            ? start.formatted(date: .omitted, time: .shortened)
            : start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
    }

    /// An entered future lineup may be visible while a different date is
    /// loaded. Open its own provider/model rather than today's player pool.
    func editorForUpcomingEntry(_ entry: DFSEntryRecord) async throws -> DFSViewModel {
        guard let userID, entry.userID.caseInsensitiveCompare(userID) == .orderedSame,
              entry.tournamentID.hasPrefix("\(sport.lowercased())-") else {
            throw NSError(domain: "DFS", code: 403, userInfo: [NSLocalizedDescriptionKey: "This lineup isn't available for the signed-in account."])
        }
        let needsDate = Self.embeddedSlateDay(from: entry.tournamentID).flatMap { day in
            if let target = tournaments.first(where: { $0.id == entry.tournamentID }), let id = singleGameID(for: target),
               !slateGames.contains(where: { $0.id == id }) { return day }
            return slateGames.contains { DFSSlateDateScope.slateDay($0.startTime) == day } ? nil : day
        }
        let editor: DFSViewModel
        if let day = needsDate {
            editor = modelForSlateDate(day)
            await editor.loadSlate(force: true)
            guard editor.error == nil else { throw NSError(domain: "DFS", code: 404,
                userInfo: [NSLocalizedDescriptionKey: editor.error ?? "This slate is not available yet."]) }
        } else { editor = self }
        guard self.userID == userID else { throw CancellationError() }
        if let target = editor.tournaments.first(where: { $0.id == entry.tournamentID }), let id = editor.singleGameID(for: target),
           (editor.singleGamePlayers[id]?.count ?? 0) < target.lineupSize {
            throw NSError(domain: "DFS", code: 404, userInfo: [NSLocalizedDescriptionKey: "This game's player prices aren't available yet."])
        }
        await editor.restoreSubmittedPlayers(entry)
        guard self.userID == userID else { throw CancellationError() }
        guard editor.prepareUpcomingLineupEdit(entry) else {
            throw NSError(domain: "DFS", code: 409,
                userInfo: [NSLocalizedDescriptionKey: editor.error ?? "This lineup is no longer available to edit."])
        }
        return editor
    }
}

/// Independent future builders share account and result updates with the
/// sport's live VM; they never replace its current player pool or selection.
struct DFSUpcomingEntryEditorView: View {
    let model: DFSViewModel
    let source: DFSViewModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        DFSLineupBuilderView(viewModel: model)
            .onChange(of: source.userID, initial: true) { _, id in if id != model.userID { dismiss() } }
            .onChange(of: source.accessToken) { _, token in if source.userID == model.userID { model.accessToken = token } }
            .onChange(of: model.rrScore) { _, value in if source.userID == model.userID { source.rrScore = value } }
            .onChange(of: model.dfsHistoryData) { _, value in if source.userID == model.userID { source.dfsHistoryData = value } }
            .onChange(of: model.settledTournamentData) { _, value in if source.userID == model.userID { source.settledTournamentData = value } }
            .onChange(of: source.rrScore) { _, value in model.rrScore = value }
            .onChange(of: source.dfsHistoryData) { _, value in model.dfsHistoryData = value }
            .onChange(of: source.settledTournamentData) { _, value in model.settledTournamentData = value }
            .onDisappear { Task { await source.fetchEntriesIfNeeded(force: true) } }
    }
}

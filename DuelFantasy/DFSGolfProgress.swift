import Foundation

/// Holes completed in this golfer's own round, including back-nine starts.
/// Never divide strokes by par or use the last hole number as "thru".
nonisolated struct DFSGolfProgress: Equatable, Sendable {
    enum Status: Equatable, Sendable { case playing, notStarted, roundComplete, final, cut, withdrawn, disqualified, unknown }
    let eventID: String
    let round: Int
    let thru: Int?
    let status: Status
    let holesRemaining: Int?

    var label: String {
        switch status {
        case .cut: return "Missed cut"
        case .withdrawn: return "Withdrawn"
        case .disqualified: return "Disqualified"
        case .final: return "Final"
        case .roundComplete: return "R\(round) · Complete"
        case .notStarted: return "R\(round) · Not started"
        case .playing: return thru.map { "R\(round) · Thru \($0)" } ?? "R\(round) · Progress pending"
        case .unknown: return "R\(round) · Progress pending"
        }
    }
    var isTerminal: Bool { [.cut, .withdrawn, .disqualified, .final].contains(status) }

    init(eventID: String, round: Int, thru: Int, status: Status, regulationRounds: Int) {
        self.eventID = eventID
        self.round = round
        self.thru = status == .unknown ? nil : thru
        self.status = status
        switch status {
        case .cut, .withdrawn, .disqualified, .final: holesRemaining = 0
        case .unknown: holesRemaining = nil
        default: holesRemaining = max(0, (regulationRounds - round + 1) * 18 - thru)
        }
    }

    init(competitor: ESPNPGACompetitor, status golferStatus: ESPNPGACompetitorStatus?, eventID: String,
         currentRound: Int, tournamentFinal: Bool, isCut: Bool, isWithdrawn: Bool) {
        self.eventID = eventID
        let statusName = golferStatus?.type?.name ?? ""
        let roundNumber = min(4, max(1, golferStatus?.period ?? currentRound))
        round = roundNumber
        if statusName == "STATUS_DISQUALIFIED" {
            status = .disqualified; thru = nil; holesRemaining = 0; return
        }
        if isWithdrawn { status = .withdrawn; thru = nil; holesRemaining = 0; return }
        if isCut { status = .cut; thru = nil; holesRemaining = 0; return }
        if tournamentFinal { status = .final; thru = 18; holesRemaining = 0; return }
        let line = competitor.linescores?.enumerated().first { ($0.element.period ?? $0.offset + 1) == roundNumber }?.element
        let scored = (line?.linescores ?? []).filter { ($0.value ?? 0) > 0 }
        let holeIDs = Set(scored.compactMap(\.period).filter { (1...18).contains($0) })
        let count: Int?
        if !scored.isEmpty, holeIDs.count == scored.count { count = holeIDs.count }
        else if let value = golferStatus?.thru, (0...18).contains(value) { count = value }
        else if golferStatus?.type?.name == "STATUS_SCHEDULED" { count = 0 }
        else if golferStatus?.type?.state == "in", (line?.value ?? 0) == 0 { count = 0 }
        else { count = nil }
        thru = count
        if let count {
            holesRemaining = max(0, 72 - ((round - 1) * 18 + count))
            status = count == 18 ? .roundComplete : count == 0 ? .notStarted : .playing
        } else { holesRemaining = nil; status = .unknown }
    }

    static func total(playerIDs: [String], stats: [String: DFSPlayerLiveStats], eventID: String) -> DFSTimeRemaining.Total? {
        guard !playerIDs.isEmpty else { return nil }
        var remaining = 0
        for id in playerIDs {
            guard let progress = stats[id]?.golfProgress, progress.eventID == eventID,
                  let holes = progress.holesRemaining else { return nil }
            remaining += holes
        }
        let rounds = eventID == GrantThorntonDFS.eventID ? GrantThorntonDFS.rounds : 4
        return .init(value: Double(remaining), unit: "holes", capacity: Double(playerIDs.count * rounds * 18))
    }
}

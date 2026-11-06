import Foundation

extension DFSPlayerLiveStats {
    /// Summary athletes and team blocks describe the game being scored, so
    /// they remain valid when the live salary pool or a player's team changes.
    nonisolated func withBoxScoreIdentity(athlete: [String: Any], team: [String: Any]?) -> DFSPlayerLiveStats {
        var tagged = self
        if let abbreviation = team?["abbreviation"] as? String, !abbreviation.isEmpty { tagged.team = abbreviation }
        if let number = athlete["jersey"] as? String,
           !number.isEmpty, number.count <= 3, number.allSatisfy(\.isNumber) { tagged.jersey = number }
        if let color = team?["color"] as? String, color.count == 6, UInt(color, radix: 16) != nil { tagged.teamColorHex = color }
        return tagged
    }

    nonisolated var portraitIdentity: PlayerIdentity? {
        guard team != nil, jersey != nil || teamColorHex != nil else { return nil }
        return .init(jersey: jersey, team: team, colorHex: teamColorHex, name: name)
    }
}

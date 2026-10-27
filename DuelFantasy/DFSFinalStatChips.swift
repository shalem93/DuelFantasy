import Foundation

// The final lineup uses the same provider fields as the live sport tables.
// Keep the full box score accessible in a horizontal strip beneath each player.
extension DFSStatChipBuilder {
    static func baseball(_ s: DFSPlayerLiveStats, isPitcher: Bool) -> [DFSStatChip] {
        if isPitcher {
            return [.init(value: s.minutes.replacingOccurrences(of: " IP", with: ""), label: "IP"),
                    .init(value: "\(s.points)", label: "K"), .init(value: "\(s.rebounds)", label: "ER"),
                    .init(value: "\(s.assists)", label: "W")]
        }
        let ab = s.minutes.contains("AB") ? Int(s.minutes.trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? "") : nil
        return [.init(value: ab.map { "\(s.points)/\($0)" } ?? "\(s.points)", label: ab == nil ? "H" : "H/AB"),
                .init(value: "\(s.rebounds)", label: "HR"), .init(value: "\(s.assists)", label: "RBI"),
                .init(value: "\(s.steals)", label: "R"), .init(value: "\(s.turnovers)", label: "SB")]
    }

    static func golf(_ s: DFSPlayerLiveStats) -> [DFSStatChip] {
        var chips: [DFSStatChip] = []
        if !s.minutes.isEmpty && s.minutes != "-" { chips.append(.init(value: s.minutes, label: "FINISH")) }
        chips.append(.init(value: s.points == 0 ? "E" : "\(s.points > 0 ? "+" : "")\(s.points)", label: "PAR"))
        for (index, round) in [s.fgm, s.fga, s.threePM, s.threePA].enumerated() {
            chips.append(.init(value: round > 0 ? "\(round)" : "—", label: "R\(index + 1)"))
        }
        if s.ftm > 0 && s.ftm < 51 {
            let bonus = Int(DFSEngine.dkPositionPoints(s.ftm))
            if bonus > 0 { chips.append(.init(value: "+\(bonus)", label: "POSITION")) }
        }
        return chips
    }

    static func racing(_ s: DFSPlayerLiveStats) -> [DFSStatChip] {
        guard s.points >= 1 else { return [.init(value: "DNS", label: "FINISH")] }
        let diff = s.ftm - s.points
        return [.init(value: "P\(s.points)", label: "FINISH"),
                .init(value: s.ftm >= 1 ? "\(s.ftm)" : "—", label: "START"),
                .init(value: s.ftm >= 1 ? "\(diff >= 0 ? "+" : "")\(diff)" : "—", label: "+/−"),
                .init(value: "\(s.rebounds)", label: "LAPS LED")]
    }

    static func mma(_ s: DFSPlayerLiveStats) -> [DFSStatChip] {
        [.init(value: "\(s.points)", label: "SIG"), .init(value: "\(s.rebounds)", label: "TD"),
         .init(value: "\(s.assists)", label: "KD"), .init(value: "\(s.steals)", label: "SUB"),
         .init(value: "\(s.blocks / 60):\(String(format: "%02d", s.blocks % 60))", label: "CTRL")]
    }
}

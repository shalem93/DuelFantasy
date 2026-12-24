import Foundation

enum StoreRoster {
    static func uniform(for id: String) -> PlayerIdentity? {
        let key = id.split(separator: "-")
        guard key.count == 4, key[1] == "sample" else { return nil }
        return PlayerIdentity(jersey: String(key[2]), colorHex: String(key[3]))
    }

    static let football = [
        ("Jalen Cross", "TEX", "QB", 11400, 26.8, "7"),
        ("Malik Harper", "UGA", "RB", 10200, 23.1, "2"),
        ("Trey Bennett", "UGA", "QB", 9600, 22.6, "12"),
        ("Asher Hayes", "TEX", "WR", 8400, 18.4, "18"),
        ("Noah Brooks", "UGA", "WR", 7700, 16.8, "3"),
        ("Devin Wright", "TEX", "RB", 7200, 15.3, "24"),
        ("Theo Rivers", "TEX", "TE", 5800, 12.8, "87"),
        ("Eli Walker", "UGA", "WR", 5500, 11.5, "10"),
        ("Miles Price", "TEX", "WR", 4400, 9.1, "21"),
        ("Luke Green", "UGA", "TE", 3900, 8.4, "81"),
        ("Carter Lane", "UGA", "K", 3600, 8.0, "17"),
        ("Jay Edwards", "TEX", "WR", 3100, 7.3, "4")
    ]

    static let hoops = [
        ("Jordan Ellis", "NY", "PG", 10200, 43.8, "11"),
        ("Andre Brooks", "BOS", "SG", 8700, 39.7, "4"),
        ("Kai Foster", "NY", "SF", 7600, 35.4, "23"),
        ("Cameron Bell", "BOS", "PF", 6800, 29.7, "8"),
        ("Wes Carter", "NY", "C", 6300, 28.2, "32"),
        ("Isaiah Davis", "BOS", "PG", 5200, 24.5, "9"),
        ("James Torres", "NY", "SG", 4700, 17.6, "20"),
        ("Alex Young", "BOS", "SF", 3900, 14.1, "15"),
        ("Gabe Powell", "NY", "PF", 3100, 10.9, "5"),
        ("Max Evans", "BOS", "C", 2300, 8.4, "42")
    ]

    static func players(basketball: Bool) -> [DFSPlayer] {
        (basketball ? hoops : football).map { name, team, position, salary, average, number in
            let color = ["TEX": "D25B12", "UGA": "D41236", "NY": "2360D5", "BOS": "009865"][team]!
            let id = "\(basketball ? "nba" : "cfb")-sample-\(number)-\(color)"
            return DFSPlayer(id: id, name: name, team: team, position: position, salary: salary,
                             projectedPoints: average, gameID: "game")
        }
    }
}

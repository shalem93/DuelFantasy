import Foundation

/// Official three-round mixed-team event and its published full-event DraftKings board.
nonisolated enum GrantThorntonDFS {
    static let eventID = "R2026551"
    static let title = "Grant Thornton Invitational"
    static let rounds = 3
    static let startsAt = Date(timeIntervalSince1970: 1_796_997_600)
    private static let leaderboardURL = URL(string: "https://www.pgatour.com/tournaments/2026/grant-thornton-invitational/R2026551/leaderboard")!
    private static let pricesURL = URL(string: "https://s3.amazonaws.com/json.rotogrinders.com/v2.00/slates/draftkings/55/157955.json")!
    private static let scorecardURL = URL(string: "https://orchestrator.pgatour.com/graphql")!
    // Public client identifier shipped by the PGA Tour's public leaderboard.
    private static let scorecardKey = "da2-gsrx5bibzbb4njvhl7t37wqyl4"

    static func shouldLoad(requestedDay: Date?, now: Date = .now) -> Bool {
        let calendar = DFSSlateDateScope.calendar
        let eventDay = calendar.startOfDay(for: startsAt)
        let day = calendar.startOfDay(for: requestedDay ?? now)
        let offset = calendar.dateComponents([.day], from: eventDay, to: day).day ?? Int.max
        return requestedDay == nil ? (-1...3).contains(offset) : (0...2).contains(offset)
    }

    static func excludesFromLobby(_ event: ESPNPGAEvent) -> Bool {
        event.name.localizedCaseInsensitiveContains("q-school")
    }

    static func slate(session: URLSession) async throws -> DFSSlate {
        async let board = fetchBoard(session: session)
        async let pricesData = get(pricesURL, session: session)
        let (leaderboard, data) = try await (board, pricesData)
        let pricing = try JSONDecoder().decode([PriceRow].self, from: data)
        let prices = Dictionary(pricing.map { (Self.normalized($0.player.name), $0.schedule.salaries.first?.salary ?? 0) },
                                uniquingKeysWith: max)
        let players = leaderboard.teams.compactMap { team -> DFSPlayer? in
            let pair = team.players.compactMap { prices[normalized($0.displayName)] }
            guard pair.count == 2, pair[0] > 0, pair[0] == pair[1] else { return nil }
            let salary = pair[0]
            return DFSPlayer(id: team.entryID, name: team.name, team: "", position: "G", salary: salary,
                             projectedPoints: Double(salary) * 0.008, gameID: eventID)
        }
        let sixCheapest = players.map(\.salary).sorted().prefix(6)
        guard players.count == 16, sixCheapest.reduce(0, +) <= 50_000 else { throw URLError(.cannotParseResponse) }
        let game = DFSSlateGame(id: eventID, awayTeam: "Tiburón Golf Club", homeTeam: title,
                               startTime: startsAt, state: leaderboard.state)
        return await MainActor.run {
            let contests = [2, 3, 5, 10, 2000].map { size in
                DFSTournament(id: "pga-\(eventID)-\(size)", title: title, league: "PGA",
                              entryCount: size, lineupSize: 6, salaryCap: 50_000)
            }
            return DFSSlate(tournaments: contests, includedGames: [game], players: players.sorted { $0.salary > $1.salary })
        }
    }

    static func snapshot(session: URLSession) async throws -> DFSScoreSnapshot {
        let board = try await fetchBoard(session: session)
        let round = min(rounds, max(1, board.currentRound))
        var cards = [Int: [String: Scorecard]]()
        if board.state != "pre" {
            cards = await withTaskGroup(of: (Int, [String: Scorecard]).self) { group in
                for number in 1...round {
                    group.addTask {
                        let cards = await scorecards(round: number, teams: board.teams, session: session)
                        return (number, cards)
                    }
                }
                var result = [Int: [String: Scorecard]]()
                for await (number, scores) in group { result[number] = scores }
                return result
            }
        }
        let offers = board.teams.map { team in
            let rounds = (1...round).map { cards[$0]?[team.teamId] }
            return (team: team, rounds: rounds)
        }
        let final = board.state == "post" && round == rounds && offers.allSatisfy { offer in
            if offer.team.withdrew { return offer.rounds.allSatisfy { $0 != nil } }
            return offer.rounds.allSatisfy { $0?.scoredHoles.count == 18 }
                && offer.team.rank != nil
        }
        var points: [String: Double] = [:]
        var stats: [String: DFSPlayerLiveStats] = [:]
        for (team, rounds) in offers {
            let entry = team.entryID
            if board.state != "pre", rounds.allSatisfy({ $0 == nil }) { continue }
            let holesByRound = rounds.map { $0?.scoredHoles ?? [] }
            let totals = holesByRound.map { $0.reduce(0) { $0 + $1.strokes } }
            let holeTypes = holesByRound.enumerated().map { index, holes in
                GolfRoundHoleData(holeScoreTypes: holes.map { hole in
                    switch hole.strokes - hole.par {
                    case ...(-3): "DOUBLE_EAGLE"
                    case -2: "EAGLE"
                    case -1: "BIRDIE"
                    case 0: "PAR"
                    case 1: "BOGEY"
                    case 2: "DOUBLE_BOGEY"
                    default: "TRIPLE_BOGEY"
                    }
                }, roundScore: totals[index])
            }
            let score = DFSEngine.golfFantasyPoints(rounds: holeTypes, isCut: false, isWithdrawn: team.withdrew,
                                                       finalPosition: team.withdrew ? nil : team.rank, regulationRounds: Self.rounds)
            let activeHoles = cards[round]?[team.teamId]?.scoredHoles.count ?? 0
            let status: DFSGolfProgress.Status
            if team.withdrew { status = .withdrawn }
            else if final { status = .final }
            else if board.state == "pre" { status = .notStarted }
            else if cards[round]?[team.teamId] == nil { status = .unknown }
            else if activeHoles == 18 { status = .roundComplete }
            else { status = activeHoles == 0 ? .notStarted : .playing }
            let progress = DFSGolfProgress(eventID: eventID, round: round, thru: activeHoles,
                                           status: status, regulationRounds: Self.rounds)
            points[entry] = score
            var line = DFSPlayerLiveStats(name: team.name, points: team.totalSort, rebounds: round,
                assists: 0, steals: 0, blocks: team.withdrew ? 1 : 0, turnovers: 0,
                minutes: team.position, fgm: totals.first ?? 0, fga: totals.dropFirst().first ?? 0,
                threePM: totals.dropFirst(2).first ?? 0, threePA: 0, ftm: team.rank ?? 999,
                fta: totals.reduce(0, +), fantasyPoints: score, gameStatus: progress.label, gameFinal: final)
            line.golfProgress = progress
            stats[entry] = line
        }
        let state = final ? "post" : (board.state == "pre" ? "pre" : "in")
        let info = await DFSGameLiveInfo(id: eventID, awayTeam: "Tiburón Golf Club", homeTeam: title,
                                  awayScore: 0, homeScore: 0, clock: final ? "Final" : "Round \(round)",
                                  period: round, state: state)
        return DFSScoreSnapshot(playerFantasyPoints: points, playerLiveStats: stats, gameLiveInfo: [eventID: info], allGamesFinal: final)
    }

    private static func fetchBoard(session: URLSession) async throws -> Board {
        let data = try await get(leaderboardURL, session: session)
        return try parseBoard(data)
    }

    static func parseBoard(_ data: Data) throws -> Board {
        let html = String(decoding: data, as: UTF8.self)
        let marker = "<script id=\"__NEXT_DATA__\" type=\"application/json\">"
        guard let script = html.range(of: marker), let end = html.range(of: "</script>", range: script.upperBound..<html.endIndex),
              let root = try JSONSerialization.jsonObject(with: Data(html[script.upperBound..<end.lowerBound].utf8)) as? [String: Any],
              let props = root["props"] as? [String: Any],
              let page = props["pageProps"] as? [String: Any],
              let tournament = page["tournament"] as? [String: Any],
              tournament["tournamentId"] as? String == eventID,
              let status = tournament["tournamentStatus"] as? String,
              let cache = page["dehydratedState"] as? [String: Any],
              let queries = cache["queries"] as? [[String: Any]] else { throw URLError(.cannotParseResponse) }
        for query in queries {
            guard (query["queryKey"] as? [Any])?.first as? String == "teamStrokePlayLeaderboard",
                  let queryState = query["state"] as? [String: Any],
                  let payload = queryState["data"] as? [String: Any], payload["id"] as? String == eventID,
                  let currentRound = payload["currentRound"] as? Int,
                  let rows = payload["leaderboard"] as? [[String: Any]] else { continue }
            let teams = try JSONDecoder().decode([Team].self, from: JSONSerialization.data(withJSONObject: rows))
            guard teams.count == 16, Set(teams.map(\.teamId)).count == teams.count,
                  teams.allSatisfy({ $0.players.count == 2 && !$0.teamId.isEmpty && $0.teamId.allSatisfy(\.isNumber) }),
                  currentRound >= 1 else { throw URLError(.cannotParseResponse) }
            let state = status == "COMPLETED" ? "post" : (status == "NOT_STARTED" ? "pre" : "in")
            return Board(state: state, currentRound: currentRound, teams: teams)
        }
        throw URLError(.cannotParseResponse)
    }

    private static func scorecards(round: Int, teams: [Team], session: URLSession) async -> [String: Scorecard] {
        let fields = "id roundNumber backNine firstNine { holes { holeNumber parValue teamplayHoleScore { teamId strokesValue playComplete } } } secondNine { holes { holeNumber parValue teamplayHoleScore { teamId strokesValue playComplete } } }"
        let calls = teams.enumerated().map { index, team in
            "team\(index): teamStrokePlayScorecard(tournamentId: \"\(eventID)\", roundNum: \(round), teamId: \"\(team.teamId)\") { \(fields) }"
        }
        var request = URLRequest(url: scorecardURL, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue(scorecardKey, forHTTPHeaderField: "x-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["query": "query DuelFantasyScorecards { \(calls.joined(separator: "\n")) }"])
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let cards = try? JSONDecoder().decode(ScorecardResponse.self, from: data) else { return [:] }
        var result: [String: Scorecard] = [:]
        for (index, team) in teams.enumerated() {
            guard let card = cards.data["team\(index)"] ?? nil,
                  card.roundNumber == round || card.roundNumber == -1,
                  card.id == "\(eventID)-\(round)-\(team.teamId)" else { continue }
            result[team.teamId] = card
        }
        return result
    }

    private static func get(_ url: URL, session: URLSession) async throws -> Data {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    private static func normalized(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter(\.isLetter)
    }

    struct Board {
        let state: String
        let currentRound: Int
        let teams: [Team]
    }

    struct Team: Decodable {
        struct Player: Decodable { let displayName: String }
        let teamId: String
        let players: [Player]
        let position: String
        let status: String
        let totalSort: Int
        var name: String { players.map(\.displayName).joined(separator: " / ") }
        var entryID: String { "pga-\(eventID)team\(teamId)" }
        var rank: Int? { Int(position.trimmingCharacters(in: CharacterSet(charactersIn: "T"))) }
        var withdrew: Bool { ["WD", "DQ"].contains(position) || ["WITHDRAWN", "DISQUALIFIED"].contains(status) }
    }

    private struct PriceRow: Decodable {
        struct Player: Decodable {
            let first_name: String
            let last_name: String
            var name: String { "\(first_name) \(last_name)" }
        }
        struct Schedule: Decodable {
            struct Price: Decodable { let salary: Int }
            let salaries: [Price]
        }
        let player: Player
        let schedule: Schedule
    }

    private struct ScorecardResponse: Decodable { let data: [String: Scorecard?] }
    private struct Scorecard: Decodable {
        struct Nine: Decodable { let holes: [Hole] }
        struct Hole: Decodable {
            struct TeamScore: Decodable {
                let teamId: String?
                let strokesValue: String?
                let playComplete: Bool?
            }
            let holeNumber: String
            let parValue: String
            let teamplayHoleScore: TeamScore?
        }
        let id: String
        let roundNumber: Int
        let backNine: Bool?
        let firstNine: Nine
        let secondNine: Nine

        var scoredHoles: [(par: Int, strokes: Int)] {
            var seen = Set<Int>()
            let holes = backNine == true ? secondNine.holes + firstNine.holes : firstNine.holes + secondNine.holes
            return holes.compactMap { hole in
                guard let score = hole.teamplayHoleScore, score.playComplete == true,
                      let team = score.teamId, id.hasSuffix("-\(team)"),
                      let raw = score.strokesValue, let strokes = Int(raw), strokes > 0,
                      let par = Int(hole.parValue), (3...6).contains(par),
                      let number = Int(hole.holeNumber), (1...18).contains(number),
                      seen.insert(number).inserted else { return nil }
                return (par, strokes)
            }
        }
    }
}

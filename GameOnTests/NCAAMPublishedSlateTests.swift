import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized)
struct NCAAMPublishedSlateTests {
    private let day = DFSSlateDateScope.parseInstant("2026-11-18T17:00:00Z")!
    private let mainGames: Set<String> = ["401920515", "401911232", "401909742", "401920516"]
    private func fixture() throws -> [String: Any] {
        let url = try #require(Bundle(for: NCAAMPublishedProtocol.self).url(forResource: "ncaam-nov18-published", withExtension: "json"))
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }
    private func slate(_ response: [String: Any]) async throws -> DFSSlate {
        NCAAMPublishedProtocol.install(try response.mapValues { try JSONSerialization.data(withJSONObject: $0) })
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NCAAMPublishedProtocol.self]
        return try await DFSSlateDateScope.$selectedDate.withValue(day) {
            try await ESPNNCAAMDFSSlateProvider(session: URLSession(configuration: config)).fetchSlate()
        }
    }

    @Test func regularSeasonMainAndUConnArizonaShowdownLoadFromPublishedBoards() async throws {
        let slate = try await slate(fixture())
        let main = try #require(slate.tournaments.first { $0.id == "ncaam-20261118-2000" })
        #expect(main.rosterSlots == NBARosterSlots.collegeClassic)
        #expect(Set(main.windowGameIDs ?? []) == mainGames)
        #expect(slate.includedGames.count == 6) // Seven scheduled events, six DK games.
        let showdown = try #require(slate.tournaments.first { $0.gameID == "401909742" && $0.entryCount == 2000 })
        #expect(showdown.title == "CONN @ ARIZ")
        #expect(showdown.isSingleGame && showdown.lineupSize == 6)
        let pool = try #require(slate.singleGamePlayers["401909742"])
        let krivas = try #require(pool.first { $0.name == "Motiejus Krivas" })
        #expect(krivas.id == "ncaam-5174954")
        #expect(krivas.salary == 10600)
        #expect(slate.players.first { $0.id == krivas.id }?.salary == 9700)
        #expect(pool.count >= 20 && pool.allSatisfy { $0.id.hasPrefix("ncaam-") && $0.gameID == "401909742" })
        let requests = NCAAMPublishedProtocol.requestURLs()
        let scoreboards = requests.filter { $0.path.hasSuffix("scoreboard") }
        #expect(!scoreboards.isEmpty)
        for url in scoreboards {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(query.contains { $0.name == "groups" && $0.value == "50" })
            #expect(query.contains { $0.name == "limit" && $0.value == "500" })
        }
        #expect(!requests.contains { $0.absoluteString.contains("ncaab-master") })
        #expect(!slate.tournaments.contains { $0.title.contains("March Madness") })
    }

    @Test func oneMissingScheduledGameDoesNotShrinkTheMainSlate() async throws {
        var data = try fixture()
        var board = data["scoreboard"] as! [String: Any]
        board["events"] = (board["events"] as! [[String: Any]]).filter { $0["id"] as? String != "401911232" }
        data["scoreboard"] = board
        let partial = try await slate(data)
        #expect(!partial.tournaments.contains { Set($0.windowGameIDs ?? []) == mainGames.subtracting(["401911232"]) })
        #expect(partial.tournaments.contains { $0.gameID == "401909742" && $0.isSingleGame })
        #expect(partial.includedGames.count == 3) // Complete Early + the separately priced showdown.
    }

    @Test func salaryOutageDoesNotAdvertiseUnpricedRegularSeasonGames() async throws {
        var data = try fixture()
        data["cbb-master.json"] = ["draftkings": [String: String]()]
        do {
            _ = try await slate(data)
            Issue.record("No salary boards should not yield an enterable slate")
        } catch {
            #expect((error as NSError).domain == "NCAAMDFS")
            #expect(!error.localizedDescription.contains("March Madness"))
        }
    }
}

private final class NCAAMPublishedProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var responses: [String: Data] = [:]
    nonisolated(unsafe) private static var requests: [URL] = []
    static func install(_ payloads: [String: Data]) {
        lock.lock(); defer { lock.unlock() }
        responses = payloads; requests = []
    }
    static func requestURLs() -> [URL] {
        lock.lock(); defer { lock.unlock() }
        return requests
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let key: String
        if url.path.contains("/teams/"), let range = url.path.range(of: "teams/") { key = String(url.path[range.lowerBound...]) }
        else if url.path.hasSuffix("scoreboard") { key = "scoreboard" }
        else { key = url.lastPathComponent }
        Self.lock.lock()
        Self.requests.append(url)
        let data = Self.responses[key]
        Self.lock.unlock()
        guard let data else { client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable)); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

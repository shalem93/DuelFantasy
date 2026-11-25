import Foundation
import Testing
@testable import DuelFantasy

@MainActor @Suite(.serialized)
struct PlayerNewsTests {
    private let now = ISO8601DateFormatter().date(from: "2026-11-24T17:00:00Z")!
    private let mobley = "nba-4432158"

    private func item(_ headline: String, _ date: String, type: String = "Rotowire", athlete: String = "4432158") -> [String: Any] {
        ["headline": headline, "published": date, "type": type,
         "description": "Brief update", "story": "<p>Additional analysis &amp; context.</p>",
         "categories": [["type": "athlete", "athleteId": athlete]]]
    }
    private func provider(feed: [[String: Any]], overview: [[String: Any]] = []) throws -> ESPNPlayerGameLogProvider {
        PlayerNewsFixtureProtocol.feed = try JSONSerialization.data(withJSONObject: ["feed": feed])
        PlayerNewsFixtureProtocol.overview = try JSONSerialization.data(withJSONObject: ["news": overview])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PlayerNewsFixtureProtocol.self]
        return ESPNPlayerGameLogProvider(session: URLSession(configuration: config))
    }

    @Test func picturedPlayerShowsTheLatestTwoNotesEvenWhenBothAreOverAWeekOld() async throws {
        // Publication times from Mobley's actual Nov 24 ESPN response. The old
        // seven-day cutoff hid his Nov 16 rehab and Nov 15 availability notes.
        let rows = [item("Older availability note", "2026-11-14T18:33:51Z"),
                    item("Rehab update", "2026-11-16T22:06:05Z"),
                    item("Availability update", "2026-11-15T21:58:39Z")]
        let result = await (try provider(feed: rows)).fetchPlayerNotes(playerID: mobley, now: now)
        #expect(result.map(\.headline) == ["Rehab update", "Availability update"])
        #expect(result.allSatisfy { $0.publishedAt! < now.addingTimeInterval(-7 * 86400) })
        #expect(result.first?.story == "Additional analysis & context.")
    }

    @Test func exactTwoWeekBoundaryCountsButStaleFutureAndUndatedItemsDoNot() async throws {
        let rows = [item("Old", "2026-11-10T16:59:59Z"), item("Boundary", "2026-11-10T17:00:00Z"),
                    item("Future", "2026-11-24T17:00:01Z"), item("Unknown date", ""),
                    item("Current", "2026-11-24T17:00:00.000+00:00")]
        let result = await (try provider(feed: rows)).fetchPlayerNotes(playerID: mobley, now: now)
        #expect(result.map(\.headline) == ["Current", "Boundary"])
        let oldOnly = try provider(feed: [item("Old", "2026-11-01T12:00:00Z")])
        #expect(await oldOnly.fetchPlayerNotes(playerID: mobley, now: now).isEmpty)
    }

    @Test func newestTaggedStoryPrecedesAnOlderNoteAndTheCapRemainsTwo() async throws {
        let rows = [item("Older note", "2026-11-14T12:00:00Z"),
                    item("Newest story", "2026-11-23T12:00:00Z", type: "Story"),
                    item("Newer note", "2026-11-20T12:00:00Z"),
                    item("Unrelated story", "2026-11-24T12:00:00Z", type: "Story", athlete: "other"),
                    item("Video", "2026-11-24T12:00:00Z", type: "Media")]
        let p = try provider(feed: rows)
        let result = await p.fetchPlayerNotes(playerID: mobley, limit: 10, now: now)
        #expect(result.map(\.headline) == ["Newest story", "Newer note"])
        #expect(result.first?.story == nil && result.first?.description == "Brief update")
        #expect(await p.fetchPlayerNotes(playerID: mobley, limit: 1, now: now).count == 1)
        #expect(await p.fetchPlayerNotes(playerID: mobley, limit: 0, now: now).isEmpty)
    }

    @Test func collegeAndMediaOnlyFeedsUseAthleteTaggedOverviewStories() async throws {
        let stories = [item("Other player", "2026-11-24T12:00:00Z", type: "Story", athlete: "other"),
                       item("Player update", "2026-11-18T12:00:00Z", type: "Story", athlete: "123")]
        let p = try provider(feed: [item("Video", "2026-11-23T12:00:00Z", type: "Media")], overview: stories)
        #expect(await p.fetchPlayerNotes(playerID: "cfb-123", now: now).map(\.headline) == ["Player update"])
        #expect(await p.fetchPlayerNotes(playerID: "nba-123", now: now).map(\.headline) == ["Player update"])
    }
}

private final class PlayerNewsFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var feed = Data()
    nonisolated(unsafe) static var overview = Data()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let data = request.url!.path.hasSuffix("/overview") ? Self.overview : Self.feed
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

import Foundation
import Testing
@testable import DuelFantasy

@MainActor struct AccountRRTests {
    // Different rosters with ambiguous old display names are assigned by
    // submission on the server. A lower regrade must replace a higher cache.
    private func fixture(dfs: Int = 315, count: Int = 3) throws -> AccountRRResponse {
        let json = """
        {"user_id":"PLAYER","pickem":179,"dfs":\(dfs),"fantasy":-110,"total":\(3069+dfs),"dfs_count":\(count),
        "history":[
          {"id":"10000000-0000-4000-8000-000000000001","tid":"ncaam-20261129-2000","slot":1,"rank":5,"points":200,"rr":270,"played":1234},
          {"id":"10000000-0000-4000-8000-000000000002","tid":"nfl-20261025-2000","slot":1,"rank":560,"points":121.8,"rr":-10,"played":1233},
          {"id":"10000000-0000-4000-8000-000000000003","tid":"nfl-20261025-2000","slot":2,"rank":35,"points":157.1,"rr":55,"played":1233}
        ]}
        """
        return try JSONDecoder().decode(AccountRRResponse.self, from: Data(json.utf8))
    }

    @Test func completeHistoryIncludesCollegeAndBothNFLSlots() throws {
        let result = try fixture()
        let rows = try result.validatedHistory(owner: "player")
        #expect(rows.map(\.lineupNumber) == [1, 1, 2])
        #expect(rows.map(\.rrDelta) == [270, -10, 55])
        #expect(rows.reduce(0) { $0 + $1.rrDelta } == result.summary.dfs)
        #expect(throws: URLError.self) { try fixture(count: 4).validatedHistory(owner: "player") }
        #expect(throws: URLError.self) { try fixture(dfs: 380).validatedHistory(owner: "player") }
        #expect(throws: URLError.self) { try result.validatedHistory(owner: "someone-else") }
    }

    @Test func relaunchShowsVerifiedScoreBeforeNetworkAndSurvivesFailure() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(1529, forKey: "last_stable_dfs_rr")
        let response = try fixture()
        var reads = 0
        let store = AccountRRStore(defaults: defaults) { _ in reads += 1; return response }
        #expect(store.snapshot(for: "player") == nil)
        for _ in 0..<3 {
            await store.refresh(owner: "player", token: "t", activeUser: { "player" }) { _, _ in }
        }
        #expect(reads == 1)
        let restored = AccountRRStore(defaults: defaults) { _ in throw URLError(.notConnectedToInternet) }
        #expect(restored.snapshot(for: "player")?.dfs == 315)
        #expect(restored.snapshot(for: "other") == nil)
        await restored.refresh(owner: "player", token: "t", activeUser: { "player" }) { _, _ in Issue.record("Published an error") }
        #expect(restored.snapshot(for: "player") == response.summary)
    }

    @Test func switchedAccountAndPartialHistoryDoNotPublish() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let response = try fixture()
        let bad = try fixture(count: 4)
        let store = AccountRRStore(defaults: defaults) { $0 == "partial" ? bad : response }
        await store.refresh(owner: "player", token: "old", activeUser: { "other" }) { _, _ in Issue.record("Stale account") }
        #expect(store.snapshot(for: "player") == nil)
        await store.refresh(owner: "player", token: "valid", activeUser: { "player" }) { _, _ in }
        await store.refresh(owner: "player", token: "partial", force: true, activeUser: { "player" }) { _, _ in Issue.record("Incomplete result") }
        #expect(store.snapshot(for: "player") == response.summary)
    }

    @Test func laterRegradeBeatsSlowEarlierRequest() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previous = try fixture()
        let empty = try JSONDecoder().decode(AccountRRResponse.self, from: Data("""
            {"user_id":"player","pickem":0,"dfs":0,"fantasy":0,"total":3000,"dfs_count":0,"history":[]}
            """.utf8))
        var pending: CheckedContinuation<AccountRRResponse, Never>?
        let store = AccountRRStore(defaults: defaults) { token in
            if token == "slow" { return await withCheckedContinuation { pending = $0 } }
            return empty
        }
        var published: [Int] = []
        let earlier = Task {
            await store.refresh(owner: "player", token: "slow", activeUser: { "player" }) {
                _, summary in published.append(summary.dfs)
            }
        }
        while pending == nil { await Task.yield() }
        await store.refresh(owner: "player", token: "regraded", force: true, activeUser: { "player" }) {
            _, summary in published.append(summary.dfs)
        }
        pending?.resume(returning: previous)
        await earlier.value
        #expect(published == [0])
        #expect(store.snapshot(for: "player") == empty.summary)
        #expect(store.completeResultIDs(for: "player")?.isEmpty == true)
        #expect(store.completeResultIDs(for: "other") == nil)
    }
}

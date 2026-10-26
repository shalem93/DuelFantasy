import Foundation
import Testing
@testable import DuelFantasy

struct PlayerIdentityTests {
    private func payload(id: String = "3139477", jersey: String = "15", image: String = "https://a.espncdn.com/i/headshots/nfl/players/full/3139477.png") throws -> Data {
        try JSONSerialization.data(withJSONObject: ["athlete": ["id": id, "displayName": "Patrick Mahomes", "jersey": jersey,
            "headshot": ["href": image], "team": ["abbreviation": "KC", "color": "e31837"]]])
    }

    @Test func routesOnlySupportedESPNIdentities() {
        #expect(PlayerIdentity.endpoint(for: "nfl-3139477")?.path == "/apis/common/v3/sports/football/nfl/athletes/3139477")
        for id in ["nfl-dk-patrick-mahomes", "nfl-def-12", "nba-", "3139477", "unknown-123", "nfl-123-extra"] {
            #expect(PlayerIdentity.endpoint(for: id) == nil)
        }
    }

    @Test func twoWayPitcherUsesTheSameAthlete() throws {
        #expect(PlayerIdentity.endpoint(for: "mlb-39832-sp") == PlayerIdentity.endpoint(for: "mlb-39832"))
        #expect(try PlayerIdentity.decode(payload(id: "39832"), playerID: "mlb-39832-sp") != nil)
    }

    @Test func parsesVerifiedPortraitAndJerseyWithoutCrossPlayerFallback() throws {
        let identity = try #require(PlayerIdentity.decode(payload(), playerID: "nfl-3139477"))
        #expect(identity.jersey == "15")
        #expect(identity.headshot?.scheme == "https")
        #expect(identity.colorHex == "e31837")
        #expect(identity.matches(team: "KC"))
        #expect(identity.matches(name: "Patrick Mahomes"))
        #expect(!identity.matches(name: "Ja'Marr Chase"))
        #expect(!identity.matches(team: "BUF"))
        #expect(try PlayerIdentity.decode(payload(id: "999"), playerID: "nfl-3139477") == nil)
    }

    @Test func missingOrInvalidDataKeepsTheJerseyFallbackHonest() throws {
        let identity = try #require(PlayerIdentity.decode(payload(jersey: "unknown", image: "http://example.com/face.png"), playerID: "nfl-3139477"))
        #expect(identity.jersey == nil)
        #expect(identity.headshot == nil)
        #expect(PlayerIdentity.decode(Data("{}".utf8), playerID: "nfl-3139477") == nil)
        #expect(try PlayerIdentity.decode(payload(jersey: "0"), playerID: "nfl-3139477")?.jersey == "0")
    }

    @Test func collegeUsesJerseyAndTeamAliasesRemainConservative() throws {
        let college = try #require(PlayerIdentity.decode(payload(), playerID: "cfb-3139477"))
        #expect(college.headshot == nil)
        #expect(college.jersey == "15")
        #expect(PlayerIdentity.endpoint(for: "ncaab-123")?.path.contains("mens-college-basketball") == true)
        #expect(try PlayerIdentity.decode(payload(), playerID: "ncaab-3139477")?.headshot == nil)
        #expect(PlayerIdentity(team: "WSH").matches(team: "WAS"))
        #expect(!PlayerIdentity(team: "KC").matches(team: "KCC"))
        #expect(PlayerIdentity(name: "Kenneth Walker III").matches(name: "Kenneth Walker"))
    }
}

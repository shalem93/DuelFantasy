import SwiftUI

nonisolated struct PlayerIdentity: Sendable {
    var headshot: URL?
    var jersey: String?
    var team: String?
    var colorHex: String?
    var name: String?

    static func athleteID(for playerID: String) -> String? {
        let clean = playerID.hasPrefix("mlb-") && playerID.hasSuffix("-sp") ? String(playerID.dropLast(3)) : playerID
        let parts = clean.split(separator: "-")
        guard parts.count == 2, !parts[1].isEmpty, parts[1].allSatisfy(\.isNumber) else { return nil }
        return String(parts[1])
    }

    static func endpoint(for playerID: String) -> URL? {
        // Do not treat DK IDs, defense IDs, or name slugs as ESPN athletes.
        guard let id = athleteID(for: playerID), let prefix = playerID.split(separator: "-").first else { return nil }
        let paths = ["nfl": "football/nfl", "nba": "basketball/nba", "wnba": "basketball/wnba",
                     "mlb": "baseball/mlb", "nhl": "hockey/nhl", "cfb": "football/college-football",
                     "ncaab": "basketball/mens-college-basketball", "ncaam": "basketball/mens-college-basketball", "epl": "soccer/eng.1",
                     "ucl": "soccer/uefa.champions", "wc": "soccer/fifa.world"]
        guard let path = paths[String(prefix)] else { return nil }
        return URL(string: "https://site.web.api.espn.com/apis/common/v3/sports/\(path)/athletes/\(id)")
    }

    static func decode(_ data: Data, playerID: String) -> PlayerIdentity? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let athlete = json["athlete"] as? [String: Any],
              let id = athlete["id"] as? String, athleteID(for: playerID) == id else { return nil }
        let team = athlete["team"] as? [String: Any]
        let headshot = (athlete["headshot"] as? [String: Any])?["href"] as? String
        let isCollege = playerID.hasPrefix("cfb-") || playerID.hasPrefix("ncaab-") || playerID.hasPrefix("ncaam-")
        let imageURL = headshot.flatMap(URL.init(string:))
        let jersey = (athlete["jersey"] as? String).flatMap { value in
            !value.isEmpty && value.count <= 3 && value.allSatisfy(\.isNumber) ? value : nil
        }
        return PlayerIdentity(headshot: !isCollege && imageURL?.scheme == "https" ? imageURL : nil,
                              jersey: jersey, team: team?["abbreviation"] as? String,
                              colorHex: team?["color"] as? String, name: athlete["displayName"] as? String)
    }

    func matches(name expected: String) -> Bool {
        func normalized(_ name: String) -> String {
            var value = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            for suffix in [" jr.", " jr", " sr.", " sr", " iii", " ii", " iv"] where value.hasSuffix(suffix) {
                value.removeLast(suffix.count)
            }
            return value.filter(\.isLetter)
        }
        return name.map { normalized($0) == normalized(expected) } ?? false
    }

    /// Historical rosters may have a different team than today's athlete feed.
    /// A face remains valid; a new team's jersey/color must not be presented as the old one.
    func matches(team expected: String) -> Bool {
        let aliases = ["WSH": "WAS", "JAC": "JAX", "LA": "LAR", "GS": "GSW", "NY": "NYK", "NO": "NOP", "SA": "SAS"]
        func normalized(_ value: String) -> String { aliases[value.uppercased()] ?? value.uppercased() }
        return team.map { normalized($0) == normalized(expected) } ?? false
    }
}

actor PlayerIdentityStore {
    static let shared = PlayerIdentityStore()
    private var cache: [String: (PlayerIdentity?, Date)] = [:]
    private var pending: [String: Task<PlayerIdentity?, Never>] = [:]

    func identity(for id: String) async -> PlayerIdentity? {
        if let (identity, expiry) = cache[id], expiry > Date() { return identity }
        if let task = pending[id] { return await task.value }
        guard let url = PlayerIdentity.endpoint(for: id) else { return nil }
        let task = Task<PlayerIdentity?, Never> {
            var request = URLRequest(url: url)
            request.timeoutInterval = 10
            request.cachePolicy = .returnCacheDataElseLoad
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let response = response as? HTTPURLResponse, response.statusCode == 200 else { return nil }
            return PlayerIdentity.decode(data, playerID: id)
        }
        pending[id] = task
        let value = await task.value
        pending[id] = nil
        if cache.count > 512 { cache = cache.filter { $0.value.1 > Date() }; if cache.count > 512 { cache.removeAll() } }
        cache[id] = (value, Date().addingTimeInterval(value == nil ? 300 : 86_400))
        return value
    }
}

private struct PlayerJersey: Shape {
    func path(in rect: CGRect) -> Path {
        let points: [CGPoint] = [.init(x: 0.30, y: 0.06), .init(x: 0.40, y: 0.13), .init(x: 0.60, y: 0.13),
            .init(x: 0.70, y: 0.06), .init(x: 1, y: 0.25), .init(x: 0.85, y: 0.47), .init(x: 0.73, y: 0.39),
            .init(x: 0.73, y: 0.94), .init(x: 0.27, y: 0.94), .init(x: 0.27, y: 0.39),
            .init(x: 0.15, y: 0.47), .init(x: 0, y: 0.25)]
        var path = Path()
        path.addLines(points.map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height) })
        path.closeSubpath()
        return path
    }
}

struct PlayerPortrait: View {
    let playerID: String
    let name: String
    let team: String
    let position: String
    var size: CGFloat = 48
    @State private var identity: PlayerIdentity?

    private var matchingPlayer: Bool { identity?.matches(name: name) == true }
    private var matchingTeam: Bool { matchingPlayer && identity?.matches(team: team) == true }
    private var teamColor: Color {
        guard matchingTeam, let hex = identity?.colorHex, hex.count == 6, let value = UInt(hex, radix: 16) else { return DuelStyle.violet }
        return Color(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.25).fill(teamColor.opacity(0.18))
                if matchingPlayer, let url = identity?.headshot {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() }
                        else { jerseyFallback }
                    }.frame(width: size, height: size).clipped()
                } else { jerseyFallback }
            }
            .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size * 0.25))
            if matchingTeam, let number = identity?.jersey, size >= 48 {
                Text("#\(number)").font(.system(size: max(9, size * 0.13), weight: .heavy).monospacedDigit())
                    .foregroundStyle(.white).padding(.horizontal, 5).padding(.vertical, 3)
                    .background(DuelStyle.ink, in: Capsule()).offset(x: 3, y: 3)
            }
        }
        .accessibilityHidden(true)
        .task(id: playerID) {
            identity = nil
            let loaded = await PlayerIdentityStore.shared.identity(for: playerID)
            guard !Task.isCancelled else { return }
            identity = loaded
        }
    }
}

private extension PlayerPortrait {
    var jerseyFallback: some View {
        ZStack {
            PlayerJersey().fill(teamColor).padding(size * 0.13)
            Text(matchingTeam ? (identity?.jersey ?? position) : position)
                .font(.system(size: size * 0.23, weight: .black, design: .rounded))
                .foregroundStyle(.white).offset(y: size * 0.06)
        }
    }
}

struct PlayerIdentityHeading: View {
    let playerID: String
    let name: String
    let team: String
    let position: String
    var subtitle: String? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
            : AnyLayout(HStackLayout(spacing: 16))
        layout {
            PlayerPortrait(playerID: playerID, name: name, team: team, position: position, size: 80)
            VStack(alignment: .leading, spacing: 7) {
                DuelEyebrow(text: "\(team) / \(position)", color: DuelStyle.lime)
                Text(name).font(.title2.weight(.heavy)).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.white.opacity(0.75)) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

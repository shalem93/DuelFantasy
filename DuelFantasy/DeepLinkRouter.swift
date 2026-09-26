import Foundation
import Observation

/// Deep links into the app. Custom scheme today (`duelfantasy://join?code=X`,
/// `duelfantasy://contest?id=<tournamentID>`); `handle` also accepts the
/// https universal-link forms `https://<host>/join/<code>` and
/// `https://<host>/contest/<tournamentID>` so a domain can be wired later
/// without touching call sites.
@Observable
final class DeepLinkRouter {
    static let shared = DeepLinkRouter()

    static let scheme = "duelfantasy"
    /// Set to a domain hosting apple-app-site-association to switch invites to
    /// tappable universal links (iMessage doesn't linkify custom schemes).
    static let webBase: String? = "https://duelfantasy.com"

    /// A private-contest invite code waiting to be opened once the user is
    /// signed in and the DFS tab is up.
    var pendingInviteCode: String?

    /// A public tournament (from an invite push) waiting to open in its
    /// lineup builder once the user is signed in and the DFS tab is up.
    var pendingTournamentID: String?

    /// Sport pill the DFS tab should switch to for `pendingTournamentID`
    /// (DFSSport raw value, e.g. "CFB"). Set by ContentView, consumed by
    /// DFSContestView, which owns the pill selection.
    var requestedSport: String?

    static func inviteURL(code: String) -> URL {
        if let web = webBase, let url = URL(string: "\(web)/join/\(code)") { return url }
        return URL(string: "\(scheme)://join?code=\(code)")!
    }

    static func inviteMessage(contestTitle: String, code: String) -> String {
        "Join my DFS contest \"\(contestTitle)\" on DuelFantasy — invite code \(code)\n\(inviteURL(code: code).absoluteString)"
    }

    /// Link straight to a public tournament's lineup builder. The custom
    /// scheme is what the invite push carries (it's opened by the app
    /// itself, so it doesn't need to be tappable in Messages).
    static func contestURL(tournamentID: String) -> URL {
        let escaped = tournamentID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? tournamentID
        return URL(string: "\(scheme)://contest?id=\(escaped)")!
    }

    func handle(_ url: URL) {
        print("[DeepLink] handle \(url.absoluteString)")
        var code: String?
        var tournamentID: String?
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if url.scheme?.lowercased() == Self.scheme {
            switch url.host?.lowercased() {
            case "join":
                code = query.first(where: { $0.name == "code" })?.value
            case "contest":
                tournamentID = query.first(where: { $0.name == "id" })?.value
            default:
                break
            }
        } else {
            // Universal link: https://duelfantasy.com/join/<code> (also ?code=)
            // or https://duelfantasy.com/contest/<tournamentID>.
            let parts = url.pathComponents.filter { $0 != "/" }
            if parts.count >= 2, parts[0].lowercased() == "join" { code = parts[1] }
            if parts.count >= 2, parts[0].lowercased() == "contest" { tournamentID = parts[1] }
            if code == nil {
                code = query.first(where: { $0.name == "code" })?.value
            }
        }
        if let code, !code.isEmpty {
            pendingInviteCode = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        }
        if let tournamentID, !tournamentID.isEmpty {
            pendingTournamentID = tournamentID.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

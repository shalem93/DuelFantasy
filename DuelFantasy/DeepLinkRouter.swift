import Foundation
import Observation

/// Deep links into the app. Custom scheme today (`duelfantasy://join?code=X`);
/// `handle` also accepts an https universal link of the form
/// `https://<host>/join/<code>` so a domain can be wired later without
/// touching call sites.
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

    static func inviteURL(code: String) -> URL {
        if let web = webBase, let url = URL(string: "\(web)/join/\(code)") { return url }
        return URL(string: "\(scheme)://join?code=\(code)")!
    }

    static func inviteMessage(contestTitle: String, code: String) -> String {
        "Join my DFS contest \"\(contestTitle)\" on DuelFantasy — invite code \(code)\n\(inviteURL(code: code).absoluteString)"
    }

    func handle(_ url: URL) {
        print("[DeepLink] handle \(url.absoluteString)")
        var code: String?
        if url.scheme?.lowercased() == Self.scheme {
            if url.host?.lowercased() == "join" {
                code = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "code" })?.value
            }
        } else {
            // Universal link: https://duelfantasy.com/join/<code> (also ?code=)
            let parts = url.pathComponents.filter { $0 != "/" }
            if parts.count >= 2, parts[0].lowercased() == "join" { code = parts[1] }
            if code == nil {
                code = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "code" })?.value
            }
        }
        if let code, !code.isEmpty {
            pendingInviteCode = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        }
    }
}

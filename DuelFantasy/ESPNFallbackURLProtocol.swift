import Foundation

/// App-wide safety net for ESPN's `site.api.espn.com` edge, which rate-limits
/// a device that has just made a burst of requests by answering with an
/// "Access Denied" HTML page (sometimes with a 200 status). Every scoreboard,
/// roster and box score then fails at once and every DFS contest sits on
/// "Loading contest…". `site.web.api.espn.com` serves the same JSON, so a
/// refused request is retried there transparently.
///
/// Registered for `URLSession.shared` in `GameOnApp.init`; sessions built
/// from a custom configuration add it via `ESPNFallbackURLProtocol.install(in:)`.
nonisolated final class ESPNFallbackURLProtocol: URLProtocol, @unchecked Sendable {
    private static let handledKey = "ESPNFallbackHandled"
    private static let primaryHost = "site.api.espn.com"
    private static let fallbackHost = "site.web.api.espn.com"

    /// Plain session (no custom protocols) for the actual fetches.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.protocolClasses = []
        return URLSession(configuration: config)
    }()

    private var fetchTask: URLSessionDataTask?

    static func install(in config: URLSessionConfiguration) {
        config.protocolClasses = [ESPNFallbackURLProtocol.self] + (config.protocolClasses ?? [])
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard request.url?.host == primaryHost else { return false }
        return URLProtocol.property(forKey: handledKey, in: request) == nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let marked = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else { return }
        URLProtocol.setProperty(true, forKey: Self.handledKey, in: marked)
        let primary = marked as URLRequest
        fetchTask = Self.session.dataTask(with: primary) { [weak self] data, response, error in
            guard let self else { return }
            if Self.isUsable(data: data, response: response, error: error) {
                self.deliver(data: data, response: response, error: error)
                return
            }
            var alt = primary
            var comps = alt.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
            comps?.host = Self.fallbackHost
            guard let altURL = comps?.url else {
                self.deliver(data: data, response: response, error: error)
                return
            }
            alt.url = altURL
            self.fetchTask = Self.session.dataTask(with: alt) { altData, altResponse, altError in
                if Self.isUsable(data: altData, response: altResponse, error: altError) {
                    self.deliver(data: altData, response: altResponse, error: altError)
                } else {
                    self.deliver(data: data, response: response, error: error)
                }
            }
            self.fetchTask?.resume()
        }
        fetchTask?.resume()
    }

    override func stopLoading() {
        fetchTask?.cancel()
    }

    /// 2xx and not an HTML denial page.
    private static func isUsable(data: Data?, response: URLResponse?, error: Error?) -> Bool {
        guard error == nil, let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let data, !data.isEmpty else { return false }
        let firstByte = data.first(where: { $0 != 0x20 && $0 != 0x0A && $0 != 0x0D && $0 != 0x09 })
        return firstByte != UInt8(ascii: "<")
    }

    private func deliver(data: Data?, response: URLResponse?, error: Error?) {
        if let error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        if let response {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        if let data {
            client?.urlProtocol(self, didLoad: data)
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

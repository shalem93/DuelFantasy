import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Preview only the first public web link. The original destination stays intact
/// for opening; removing its visible range leaves the sender's caption and any
/// additional links untouched. Attachments take precedence in ChatRoomView.
nonisolated struct ChatPreviewLink: Equatable {
    let url: URL
    let caption: String

    init?(body: String) {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue),
              let match = detector.matches(in: body, range: NSRange(body.startIndex..., in: body))
                .first(where: { $0.url.map(Self.isPublicWebURL) == true }),
              let url = match.url, let range = Range(match.range, in: body) else { return nil }
        self.url = url
        var caption = body
        caption.removeSubrange(range)
        self.caption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var host: String { Self.displayHost(url) }
    var isXPost: Bool { Self.xPostID(url) != nil }
    var cacheKey: String { Self.xPostID(url).map { "x-post:\($0)" } ?? url.absoluteString }
    var fetchURL: URL {
        guard isXPost, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        c.scheme = "https"; c.host = "x.com"; c.query = nil; c.fragment = nil
        return c.url ?? url
    }

    static func displayHost(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? "Link"
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    static func xPostID(_ url: URL) -> String? {
        guard let host = url.host?.lowercased(),
              ["x.com", "www.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com", "mobile.x.com"].contains(host) else { return nil }
        let parts = url.path.split(separator: "/")
        guard let status = parts.firstIndex(of: "status"), status + 1 < parts.count else { return nil }
        let id = String(parts[status + 1])
        return (10...25).contains(id.count) && id.allSatisfy(\.isNumber) ? id : nil
    }

    /// Never automatically request local files, authenticated URLs, device/LAN
    /// addresses or custom ports. The redirect delegate applies the same rule.
    static func isPublicWebURL(_ url: URL) -> Bool {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["https", "http"].contains(c.scheme?.lowercased() ?? ""),
              c.user == nil, c.password == nil,
              c.port == nil || c.port == 443 || c.port == 80,
              let host = c.host?.lowercased(), host.contains("."), !host.contains(":"),
              let suffix = host.split(separator: ".").last,
              suffix.contains(where: \.isLetter) else { return false }
        return !["localhost", "local", "internal", "test", "invalid", "home", "lan"].contains(String(suffix))
    }
}

nonisolated struct ChatLinkMetadata: Equatable {
    var title: String?
    var summary: String?
    var author: String?
    var imageURL: URL?

    var hasText: Bool { title != nil || summary != nil }

    /// Only reads head metadata; it never renders HTML, executes scripts or
    /// downloads resources from an HTML importer. Attribute order is irrelevant.
    static func parse(html: String, baseURL: URL) -> Self {
        let headEnd = html.range(of: "</head>", options: .caseInsensitive)?.lowerBound ?? html.endIndex
        let head = String(html[..<headEnd]).replacingOccurrences(
            of: #"<!--[\s\S]*?-->|<script\b[^>]*>[\s\S]*?</script>"#, with: "", options: [.regularExpression, .caseInsensitive])
        var fields: [String: String] = [:]
        for tag in matches(#"<meta\b(?:[^>"']|"[^"]*"|'[^']*')*>"#, in: head) {
            var attrs: [String: String] = [:]
            for match in captures(#"([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#, in: tag) {
                guard match.count == 5 else { continue }
                attrs[match[1].lowercased()] = decodeEntities(match[2...4].first(where: { !$0.isEmpty }) ?? "")
            }
            if let key = attrs["property"] ?? attrs["name"], let value = attrs["content"], !value.isEmpty {
                fields[key.lowercased()] = value
            }
        }
        let titleTag = captures(#"<title\b[^>]*>([\s\S]*?)</title>"#, in: head).first?.dropFirst().first
        let title = clean(fields["og:title"] ?? fields["twitter:title"] ?? titleTag.map(decodeEntities))
        let summary = clean(fields["og:description"] ?? fields["twitter:description"] ?? fields["description"])
        let image = fields["og:image:secure_url"] ?? fields["og:image"] ?? fields["twitter:image"] ?? fields["twitter:image:src"]
        let imageURL = image.flatMap { URL(string: $0, relativeTo: baseURL)?.absoluteURL }.flatMap { ChatPreviewLink.isPublicWebURL($0) ? $0 : nil }
        let author = clean(fields["author"] ?? fields["twitter:creator"])
        return Self(title: title, summary: summary == title ? nil : summary, author: author, imageURL: imageURL)
    }

    /// X's official oEmbed response supplies post text when its web page only
    /// returns a sign-in shell. Decode the paragraph, not the widget script.
    static func xEmbed(_ data: Data) -> Self? {
        struct Embed: Decodable { let author_name: String; let html: String }
        guard let embed = try? JSONDecoder().decode(Embed.self, from: data),
              let paragraph = captures(#"<p\b[^>]*>([\s\S]*?)</p>"#, in: embed.html).first?[1] else { return nil }
        let text = paragraph.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        guard let summary = clean(decodeEntities(text)) else { return nil }
        return Self(title: clean(embed.author_name), summary: summary, author: clean(embed.author_name))
    }

    private static func clean(_ value: String?) -> String? {
        guard let value else { return nil }
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : String(clean.prefix(1800))
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        captures(pattern, in: text).compactMap(\.first)
    }

    private static func captures(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }
    }

    static func decodeEntities(_ text: String) -> String {
        let named = ["amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">", "nbsp": " ",
                     "mdash": "—", "ndash": "–", "hellip": "…", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”"]
        guard let regex = try? NSRegularExpression(pattern: #"&(#x[0-9a-fA-F]+|#\d+|[a-zA-Z]+);"#) else { return text }
        var output = text
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: output), let tokenRange = Range(match.range(at: 1), in: text) else { continue }
            let token = String(text[tokenRange])
            let scalar: UnicodeScalar? = token.hasPrefix("#x") ? UInt32(token.dropFirst(2), radix: 16).flatMap(UnicodeScalar.init)
                : token.hasPrefix("#") ? UInt32(token.dropFirst()).flatMap(UnicodeScalar.init) : nil
            if let value = scalar.map(String.init) ?? named[token] { output.replaceSubrange(range, with: value) }
        }
        return output
    }
}

nonisolated struct ChatLinkPreviewContent {
    let metadata: ChatLinkMetadata
    let imageData: Data?
}

/// Bounded, shared cache and coalesced requests keep scrolling/polling from
/// repeatedly fetching links. Failed previews expire sooner and remain tappable.
actor ChatLinkPreviewStore {
    static let shared = ChatLinkPreviewStore()
    private struct Entry { let content: ChatLinkPreviewContent?; let expires: Date; let stored: Date }
    private var cache: [String: Entry] = [:]
    private var pending: [String: Task<ChatLinkPreviewContent?, Never>] = [:]

    func preview(for link: ChatPreviewLink) async -> ChatLinkPreviewContent? {
        let key = link.cacheKey
        if let cached = cache[key], cached.expires > Date() { return cached.content }
        if let task = pending[key] { return await task.value }
        let task = Task { await Self.fetch(link) }
        pending[key] = task
        let content = await task.value
        pending[key] = nil
        cache[key] = Entry(content: content, expires: Date().addingTimeInterval(content == nil ? 300 : 21600), stored: Date())
        if cache.count > 48, let oldest = cache.min(by: { $0.value.stored < $1.value.stored })?.key { cache[oldest] = nil }
        return content
    }

    private nonisolated static func fetch(_ link: ChatPreviewLink) async -> ChatLinkPreviewContent? {
        var metadata = ChatLinkMetadata()
        if let response = await ChatPreviewNetwork.read(link.fetchURL, image: false),
           let html = String(data: response.data, encoding: .utf8) ?? String(data: response.data, encoding: .isoLatin1) {
            metadata = .parse(html: html, baseURL: response.url)
        }
        if link.isXPost, metadata.summary == nil {
            var c = URLComponents(string: "https://publish.twitter.com/oembed")!
            c.queryItems = [URLQueryItem(name: "url", value: link.fetchURL.absoluteString),
                            .init(name: "omit_script", value: "true"), .init(name: "dnt", value: "true")]
            if let url = c.url, let response = await ChatPreviewNetwork.read(url, image: false, json: true),
               let embed = ChatLinkMetadata.xEmbed(response.data) { metadata = embed }
        }
        // A login page's title is not a preview of a private/deleted post.
        if link.isXPost, metadata.summary == nil, metadata.imageURL == nil { return nil }
        guard metadata.hasText || metadata.imageURL != nil else { return nil }
        var imageData: Data?
        if let url = metadata.imageURL, let response = await ChatPreviewNetwork.read(url, image: true) {
            imageData = thumbnail(response.data)
        }
        return ChatLinkPreviewContent(metadata: metadata, imageData: imageData)
    }

    private nonisolated static func thumbnail(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 720
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? output as Data : nil
    }
}

/// Preview requests carry no chat credentials/cookies, have short timeouts and
/// bounded response sizes, and refuse redirects to non-public destinations.
private nonisolated final class ChatPreviewNetwork: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private static let delegate = ChatPreviewNetwork()
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpMaximumConnectionsPerHost = 3
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }()
    struct Response { let data: Data; let url: URL }

    static func read(_ url: URL, image: Bool, json: Bool = false) async -> Response? {
        guard ChatPreviewLink.isPublicWebURL(url) else { return nil }
        var request = URLRequest(url: url)
        request.setValue(image ? "image/*" : json ? "application/json" : "text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let finalURL = response.url, ChatPreviewLink.isPublicWebURL(finalURL) else { bytes.task.cancel(); return nil }
            let mime = response.mimeType?.lowercased() ?? ""
            guard image ? mime.hasPrefix("image/") : json ? mime.contains("json") : (mime.contains("html")) else { bytes.task.cancel(); return nil }
            var data = Data()
            let limit = image ? 4 * 1024 * 1024 : 512 * 1024
            for try await byte in bytes {
                data.append(byte)
                if data.count >= limit { bytes.task.cancel(); return image || json ? nil : Response(data: data, url: finalURL) }
            }
            return Response(data: data, url: finalURL)
        } catch { return nil }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(ChatPreviewLink.isPublicWebURL) == true ? request : nil)
    }
}

import SwiftUI
import UIKit
import ImageIO
import PhotosUI

// MARK: - Media message encoding

/// A chat message whose whole body is one media URL carrying its pixel size
/// in the fragment: `https://…/x.gif#w=200&h=150`. No schema change — older
/// builds just show the URL as a tappable link — and the size lets the
/// bubble reserve its frame before the image arrives, so the list doesn't
/// jump as GIFs load.
struct ChatMedia: Equatable {
    let url: URL
    let width: CGFloat
    let height: CGFloat

    var body: String {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        c?.fragment = "w=\(Int(width))&h=\(Int(height))"
        return c?.url?.absoluteString ?? url.absoluteString
    }

    /// Only our storage and GIPHY's CDN render inline; any other URL stays
    /// a plain link so a pasted URL can't masquerade as an attachment.
    init?(body: String) {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace),
              let comps = URLComponents(string: trimmed),
              comps.scheme == "https", let host = comps.host,
              host == SupabaseConfig.url.host || (host.hasPrefix("media") && host.hasSuffix(".giphy.com")),
              let fragment = comps.fragment else { return nil }
        var w: CGFloat = 0, h: CGFloat = 0
        for pair in fragment.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard kv.count == 2, let v = Double(kv[1]) else { continue }
            if kv[0] == "w" { w = v } else if kv[0] == "h" { h = v }
        }
        var clean = comps
        clean.fragment = nil
        guard w > 0, h > 0, let url = clean.url else { return nil }
        self.init(url: url, width: w, height: h)
    }

    init(url: URL, width: CGFloat, height: CGFloat) {
        self.url = url
        self.width = width
        self.height = height
    }

    var isGIF: Bool { url.host?.hasSuffix(".giphy.com") == true }

    /// Chat-list preview text: "GIF" / "Photo" instead of the raw URL.
    static func previewText(_ body: String) -> String {
        guard let media = ChatMedia(body: body) else { return body }
        return media.isGIF ? "GIF" : "Photo"
    }

    /// Bubble size: fit inside maxWidth × maxHeight, keeping aspect ratio.
    func displaySize(maxWidth: CGFloat = 220, maxHeight: CGFloat = 260) -> CGSize {
        let scale = min(maxWidth / width, maxHeight / height)
        return CGSize(width: (width * scale).rounded(), height: (height * scale).rounded())
    }
}

// MARK: - Animated image loading

/// Downloads + decodes (animated) images off the main actor. GIF frames are
/// downsampled to `maxPixel` so a grid of trending GIFs doesn't balloon
/// memory; results are cached by URL.
nonisolated enum AnimatedImageLoader {
    nonisolated(unsafe) private static let cache: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.totalCostLimit = 80 * 1024 * 1024
        return c
    }()

    static func cached(_ url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    static func load(_ url: URL, maxPixel: CGFloat = 480) async -> UIImage? {
        if let hit = cached(url) { return hit }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let image = decode(data, maxPixel: maxPixel) else { return nil }
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4) * max(1, image.images?.count ?? 1)
        cache.setObject(image, forKey: url as NSURL, cost: cost)
        return image
    }

    private static func decode(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        if count <= 1 {
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }
        var frames: [UIImage] = []
        var duration: Double = 0
        for i in 0..<count {
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, i, options as CFDictionary) else { continue }
            frames.append(UIImage(cgImage: cg))
            duration += frameDelay(source, i)
        }
        guard !frames.isEmpty else { return nil }
        return UIImage.animatedImage(with: frames, duration: duration > 0 ? duration : Double(frames.count) * 0.1)
    }

    private static func frameDelay(_ source: CGImageSource, _ i: Int) -> Double {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
              let gif = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] else { return 0.1 }
        let delay = (gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
            ?? (gif[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
        // Browsers clamp tiny delays to 0.1s; GIPHY files rely on it.
        return delay < 0.02 ? 0.1 : delay
    }
}

/// UIImageView wrapper — SwiftUI's Image/AsyncImage don't animate GIFs.
private struct AnimatedImageView: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        if view.image !== image {
            view.image = image
            if image.images != nil { view.startAnimating() }
        }
    }
}

/// Remote (possibly animated) image filling whatever frame it's given.
struct RemoteAnimatedImage: View {
    let url: URL
    var maxPixel: CGFloat = 480
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color(.systemGray5)
            if let image {
                AnimatedImageView(image: image)
            } else if failed {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task(id: url) {
            if let hit = AnimatedImageLoader.cached(url) { image = hit; return }
            image = await AnimatedImageLoader.load(url, maxPixel: maxPixel)
            failed = image == nil
        }
    }
}

// MARK: - GIPHY

struct GiphyGIF: Identifiable, Equatable {
    let id: String
    /// ~200px-wide rendition: what the grid shows and what gets sent.
    let url: URL
    let width: CGFloat
    let height: CGFloat

    var media: ChatMedia { ChatMedia(url: url, width: width, height: height) }
}

nonisolated enum GiphyService {
    private struct Response: Decodable {
        struct Item: Decodable {
            struct Images: Decodable {
                struct Rendition: Decodable { let url: String?; let width: String?; let height: String? }
                let fixed_width: Rendition?
            }
            let id: String
            let images: Images
        }
        let data: [Item]
    }

    /// Trending when `query` is empty. PG-13 cap keeps it workplace-ish.
    static func fetch(query: String, offset: Int = 0) async throws -> [GiphyGIF] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var comps = URLComponents(string: "https://api.giphy.com/v1/gifs/\(trimmed.isEmpty ? "trending" : "search")")!
        comps.queryItems = [
            URLQueryItem(name: "api_key", value: AppSecrets.giphyAPIKey),
            URLQueryItem(name: "limit", value: "30"),
            URLQueryItem(name: "offset", value: "\(offset)"),
            URLQueryItem(name: "rating", value: "pg-13"),
            URLQueryItem(name: "bundle", value: "messaging_non_clips")
        ]
        if !trimmed.isEmpty { comps.queryItems?.append(URLQueryItem(name: "q", value: trimmed)) }
        let (data, response) = try await URLSession.shared.data(from: comps.url!)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw URLError(.badServerResponse) }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        return decoded.data.compactMap { item in
            guard let r = item.images.fixed_width, let s = r.url,
                  // Strip GIPHY's tracking query; the bare CDN path serves the same file.
                  var comps = URLComponents(string: s) else { return nil }
            comps.query = nil
            guard let url = comps.url,
                  let w = Double(r.width ?? ""), let h = Double(r.height ?? ""), w > 0, h > 0 else { return nil }
            return GiphyGIF(id: item.id, url: url, width: w, height: h)
        }
    }
}

/// Bottom-sheet GIF picker: search + Recent / Trending chips + a two-column
/// grid. Tapping a GIF hands it back and dismisses.
struct GIFPickerSheet: View {
    let onPick: (ChatMedia) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var gifs: [GiphyGIF] = []
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var showRecent = false
    @AppStorage("chat_recent_gifs") private var recentBlob: String = ""

    private static let quickTags = ["happy", "lets go", "fail", "celebrate", "sad", "lol"]

    private var recent: [ChatMedia] {
        recentBlob.split(separator: "\n").compactMap { ChatMedia(body: String($0)) }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search GIPHY", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(.systemGray6))
            .clipShape(Capsule())
            .padding(.horizontal, 16)
            .padding(.top, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if !recent.isEmpty {
                        chip("Recent", icon: "clock", selected: showRecent) { showRecent = true }
                    }
                    chip("Trending", icon: "flame", selected: !showRecent && query.isEmpty) {
                        showRecent = false; query = ""
                    }
                    ForEach(Self.quickTags, id: \.self) { tag in
                        chip("#\(tag)", icon: nil, selected: !showRecent && query == tag) {
                            showRecent = false; query = tag
                        }
                    }
                }
                .padding(.horizontal, 16)
            }

            ScrollView {
                if showRecent {
                    grid(recent.map { ($0.url.absoluteString, $0) })
                } else if let errorText, gifs.isEmpty {
                    Text(errorText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 40)
                        .padding(.horizontal, 24)
                } else if isLoading && gifs.isEmpty {
                    ProgressView().padding(.top, 40)
                } else {
                    grid(gifs.map { ($0.id, $0.media) })
                }
                Text("Powered by GIPHY")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 12)
            }
        }
        .task(id: query) {
            guard !AppSecrets.giphyAPIKey.isEmpty else {
                errorText = "GIFs aren't available yet."
                return
            }
            if !query.isEmpty {
                showRecent = false
                // Debounce typing.
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
            }
            isLoading = true
            defer { isLoading = false }
            do {
                let result = try await GiphyService.fetch(query: query)
                guard !Task.isCancelled else { return }
                gifs = result
                errorText = result.isEmpty ? "No GIFs found." : nil
            } catch {
                guard !Task.isCancelled else { return }
                gifs = []
                errorText = "Couldn't load GIFs. Check your connection."
            }
        }
    }

    private func chip(_ title: String, icon: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(selected ? Color(red: 0.48, green: 0.23, blue: 0.93) : Color(.systemGray6))
            .foregroundStyle(selected ? .white : .primary)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// Two independent columns (masonry) so mixed aspect ratios pack tightly.
    private func grid(_ items: [(id: String, media: ChatMedia)]) -> some View {
        let spacing: CGFloat = 8
        var columns: [[(id: String, media: ChatMedia)]] = [[], []]
        var heights: [CGFloat] = [0, 0]
        for item in items {
            let col = heights[0] <= heights[1] ? 0 : 1
            columns[col].append(item)
            heights[col] += item.media.height / item.media.width
        }
        return HStack(alignment: .top, spacing: spacing) {
            ForEach(0..<2, id: \.self) { col in
                LazyVStack(spacing: spacing) {
                    ForEach(columns[col], id: \.id) { item in
                        Button { pick(item.media) } label: {
                            RemoteAnimatedImage(url: item.media.url, maxPixel: 300)
                                .aspectRatio(item.media.width / item.media.height, contentMode: .fit)
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private func pick(_ media: ChatMedia) {
        Haptics.light()
        var list = recent.filter { $0.url != media.url }
        list.insert(media, at: 0)
        recentBlob = list.prefix(30).map(\.body).joined(separator: "\n")
        onPick(media)
        dismiss()
    }
}

// MARK: - Photo upload

enum ChatPhotoUpload {
    /// Loads the picked photo, downsizes it to ≤1600px, and uploads it as a
    /// JPEG to the public avatars bucket under `<uid>/chat/` (that bucket's
    /// RLS already scopes writes to the user's own folder).
    static func upload(item: PhotosPickerItem, userID: String, accessToken: String) async throws -> ChatMedia {
        guard let data = try await item.loadTransferable(type: Data.self),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1600
              ] as CFDictionary),
              let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.8) else {
            throw URLError(.cannotDecodeContentData)
        }
        let url = try await SupabaseService.shared.uploadChatImage(userID: userID, jpegData: jpeg, accessToken: accessToken)
        return ChatMedia(url: url, width: CGFloat(cg.width), height: CGFloat(cg.height))
    }
}

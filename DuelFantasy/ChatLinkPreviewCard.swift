import SwiftUI

struct ChatLinkPreviewCard: View {
    let link: ChatPreviewLink
    let isMe: Bool
    var onDoubleTap: () -> Void
    var onLongPress: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var content: ChatLinkPreviewContent?
    @State private var loading = true

    var body: some View {
        ChatLinkCardContent(link: link, content: content, loading: loading, isMe: isMe)
        .contentShape(Rectangle())
        // A native Link consumes long presses before the bubble can react.
        // Resolve the gestures together: hold = reactions, double tap = like,
        // single tap = open. No navigation fires after a hold or double tap.
        .gesture(LongPressGesture(minimumDuration: 0.35)
            .exclusively(before: TapGesture(count: 2).exclusively(before: TapGesture()))
            .onEnded { action in
                switch action {
                case .first: onLongPress()
                case .second(.first): onDoubleTap()
                case .second(.second): openURL(link.url)
                }
            })
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isLink)
        .accessibilityAction { openURL(link.url) }
        .accessibilityAction(named: "React to message") { onLongPress() }
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Opens the original link")
        .accessibilityIdentifier("chatLinkPreview")
        .task(id: link.cacheKey) {
            content = nil; loading = true
            let result = await ChatLinkPreviewStore.shared.preview(for: link)
            guard !Task.isCancelled else { return }
            content = result; loading = false
        }
    }

    private var accessibilityText: String {
        [content?.metadata.title ?? (link.isXPost ? "Post on X" : link.host), content?.metadata.summary, link.host]
            .compactMap { $0 }.joined(separator: ". ")
    }
}

/// Separate presentation from fetching so light/dark/long-text layouts use the
/// same card for every provider, including unavailable and text-only previews.
struct ChatLinkCardContent: View {
    let link: ChatPreviewLink
    let content: ChatLinkPreviewContent?
    let loading: Bool
    let isMe: Bool

    private var metadata: ChatLinkMetadata? { content?.metadata }
    private var image: UIImage? { content?.imageData.flatMap(UIImage.init(data:)) }
    private var title: String { metadata?.title ?? (link.isXPost ? "Post on X" : link.host) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let image {
                GeometryReader { proxy in
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: 155).clipped()
                }.frame(height: 155).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 10) {
                if link.isXPost, let post = metadata?.summary {
                    Text(post).font(.subheadline).lineLimit(8).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    if let summary = metadata?.summary {
                        Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
                HStack(spacing: 9) {
                    Group {
                        if link.isXPost { Text("𝕏").font(.system(size: 18, weight: .bold)) }
                        else { Image(systemName: "link").font(.system(size: 15, weight: .semibold)) }
                    }
                    .foregroundStyle(link.isXPost ? .white : DuelStyle.purple)
                    .frame(width: 32, height: 32)
                    .background(link.isXPost ? Color.black : DuelStyle.purple.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: 2) {
                        if link.isXPost, metadata?.hasText == true {
                            Text(title.replacingOccurrences(of: " on X", with: ""))
                                .font(.caption.weight(.semibold)).lineLimit(2)
                        }
                        Text(link.host).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        if content == nil {
                            Text(loading ? "Loading preview…" : "Open link")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if loading { ProgressView().controlSize(.mini).tint(DuelStyle.purple) }
                    else { Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(DuelStyle.purple) }
                }
            }.padding(12)
        }
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { Color.card.overlay(isMe ? DuelStyle.purple.opacity(0.05) : .clear) }
        .overlay(alignment: .leading) { Rectangle().fill(DuelStyle.purple).frame(width: 3) }
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(DuelStyle.purple.opacity(isMe ? 0.28 : 0.13)))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

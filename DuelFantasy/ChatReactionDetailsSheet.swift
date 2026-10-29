import SwiftUI

struct ChatReactionDetailsSheet: View {
    let target: ChatReactionDetailsTarget
    let chat: ChatViewModel
    @EnvironmentObject private var auth: AuthViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedEmoji: String?
    @State private var profiles = ChatReactionProfiles()

    init(target: ChatReactionDetailsTarget, chat: ChatViewModel) {
        self.target = target
        self.chat = chat
        _selectedEmoji = State(initialValue: target.emoji)
    }

    private var summary: ChatReactionSummary {
        .init(messageID: target.messageID, reactions: chat.reactionsByMessageID[target.messageID] ?? [])
    }
    private var knownNames: [String: String] {
        Dictionary(chat.messages.map { ($0.userId.lowercased(), $0.username) }, uniquingKeysWith: { _, latest in latest })
    }
    private func name(for person: ChatReactionSummary.Person) -> String {
        if let name = profiles.profiles[person.id]?.username, !name.isEmpty { return name }
        if let name = knownNames[person.id], !name.isEmpty { return name }
        return isMe(person) ? "You" : "Player"
    }
    private func isMe(_ person: ChatReactionSummary.Person) -> Bool { person.id == auth.userID?.lowercased() }
    private var people: [ChatReactionSummary.Person] {
        summary.people(reactingWith: selectedEmoji).sorted {
            if isMe($0) != isMe($1) { return isMe($0) }
            let order = name(for: $0).localizedStandardCompare(name(for: $1))
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
    private var profileRequest: String {
        "\(auth.userID ?? ""):\(target.messageID):\(summary.people.map(\.id).joined(separator: ","))"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(summary.count) \(summary.count == 1 ? "reaction" : "reactions") · \(summary.people.count) \(summary.people.count == 1 ? "person" : "people")")
                        .font(.subheadline).foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            filter("All \(summary.count)", emoji: nil)
                            ForEach(summary.groups) { group in filter("\(group.emoji) \(group.count)", emoji: group.emoji) }
                        }
                    }
                }.padding(16)
                if let error = profiles.error {
                    HStack(spacing: 8) {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button("Retry") { Task { await loadProfiles() } }.font(.caption.weight(.bold))
                    }.padding(.horizontal, 16).padding(.bottom, 10)
                }
                if summary.people.isEmpty {
                    ContentUnavailableView("No reactions yet", systemImage: "face.smiling",
                        description: Text("Reactions to this message will appear here."))
                } else {
                    List(people) { person in
                        personRow(person)
                            .listRowBackground(Color.card)
                    }
                    .listStyle(.plain).scrollContentBackground(.hidden)
                    .refreshable {
                        guard let token = auth.accessToken else { return }
                        await chat.refreshReactions(accessToken: token)
                        await loadProfiles()
                    }
                }
            }
            .background(DuelStyle.page)
            .navigationTitle("Reactions").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
            .overlay(alignment: .topTrailing) {
                if profiles.isLoading { ProgressView().padding(.trailing, 18).padding(.top, 18).accessibilityLabel("Loading names") }
            }
            .task(id: profileRequest) { await loadProfiles() }
            .task {
                guard let token = auth.accessToken else { return }
                await chat.refreshReactions(accessToken: token)
            }
            .onChange(of: summary.groups.map(\.emoji), initial: true) { _, emojis in
                if let selectedEmoji, !emojis.contains(selectedEmoji) { self.selectedEmoji = nil }
            }
            .onChange(of: auth.userID) { _, _ in dismiss() }
        }
        .tint(DuelStyle.purple)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func filter(_ title: String, emoji: String?) -> some View {
        Button { selectedEmoji = emoji; Haptics.light() } label: {
            Text(title).font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).frame(minHeight: 44)
                .foregroundStyle(selectedEmoji == emoji ? .white : .primary)
                .background(selectedEmoji == emoji ? DuelStyle.logoPurple : Color.card, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selectedEmoji == emoji ? .isSelected : [])
        .accessibilityIdentifier("reaction-filter-\(emoji ?? "all")")
    }

    private func personRow(_ person: ChatReactionSummary.Person) -> some View {
        let username = name(for: person)
        let displayedEmojis = selectedEmoji.map { [$0] } ?? person.emojis
        return HStack(spacing: 12) {
            DuelAvatar(name: username, size: 40, url: profiles.profiles[person.id]?.avatarUrl.flatMap(URL.init(string:)))
            VStack(alignment: .leading, spacing: 3) {
                Text(username).font(.subheadline.weight(.semibold)).lineLimit(2)
                if isMe(person), username != "You" {
                    Text("You").font(.caption).foregroundStyle(.secondary)
                } else if profiles.profiles[person.id] == nil && knownNames[person.id] == nil && !isMe(person) {
                    Text(profiles.isLoading ? "Loading name…" : "Name unavailable").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(displayedEmojis.joined(separator: " ")).font(.title3)
                .multilineTextAlignment(.trailing).frame(maxWidth: 112, alignment: .trailing)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(username)\(isMe(person) ? ", you" : ""), \(displayedEmojis.joined(separator: ", "))")
        .accessibilityIdentifier("reaction-person-\(person.id)")
    }

    private func loadProfiles() async {
        await profiles.load(userIDs: summary.people.map(\.id), messageID: target.messageID,
                            viewerID: auth.userID, token: auth.accessToken)
    }
}

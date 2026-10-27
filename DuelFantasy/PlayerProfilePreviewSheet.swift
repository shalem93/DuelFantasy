import SwiftUI

/// One player card shared by chat avatars and fantasy standings.
struct PlayerProfilePreviewSheet: View {
    let target: PlayerProfileTarget
    @EnvironmentObject private var auth: AuthViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var model: PlayerProfilePreviewModel

    init(target: PlayerProfileTarget, service: (any PlayerProfilePreviewService)? = nil) {
        self.target = target
        _model = State(initialValue: PlayerProfilePreviewModel(service: service))
    }

    private var name: String { model.profile?.username ?? target.name }
    private var avatarURL: URL? { URL(string: model.profile?.avatarUrl ?? target.avatarURL) }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                HStack {
                    DuelEyebrow(text: "Player card")
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.caption.weight(.bold))
                            .frame(width: 36, height: 36).background(Color.chip, in: Circle())
                    }.buttonStyle(.plain).accessibilityLabel("Close player card")
                }
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 14) {
                        DuelAvatar(name: name, size: 60, url: avatarURL)
                            .overlay(RoundedRectangle(cornerRadius: 19).stroke(.white.opacity(0.25), lineWidth: 1))
                        VStack(alignment: .leading, spacing: 5) {
                            Text(name).font(.title2.weight(.heavy)).foregroundStyle(.white)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("DuelFantasy").font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.72))
                        }
                        Spacer(minLength: 0)
                    }
                    HStack(alignment: .lastTextBaseline) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(model.profile?.rrScore.map { $0.formatted() } ?? "—")
                                .font(.system(.largeTitle, design: .rounded, weight: .heavy).monospacedDigit())
                                .foregroundStyle(DuelStyle.lime)
                            Text("TOTAL RR").font(.caption2.weight(.bold)).tracking(1).foregroundStyle(.white.opacity(0.7))
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(record).font(.title3.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                            Text("PICK’EM RECORD").font(.caption2.weight(.bold)).foregroundStyle(.white.opacity(0.7))
                        }
                    }
                }
                .padding(20).background(DuelHeroBackground()).clipShape(RoundedRectangle(cornerRadius: 22))
                .accessibilityElement(children: .combine)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("RR by game").font(.subheadline.weight(.bold))
                        Spacer()
                        if model.isLoadingScores { ProgressView().controlSize(.small) }
                    }
                    HStack(spacing: 8) {
                        score("Pick’em", icon: "checkmark.seal.fill", value: model.breakdown?.pickem)
                        score("DFS", icon: "sportscourt.fill", value: model.breakdown?.dfs)
                        score("Fantasy", icon: "star.fill", value: model.breakdown?.fantasy)
                    }
                    if let error = model.scoreError {
                        HStack(alignment: .top) {
                            Text(error).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Retry") { Task { await model.loadScores(userID: target.id, token: auth.accessToken) } }
                                .font(.caption.weight(.semibold))
                        }
                    }
                }
                friendAction
                if let error = model.friendError {
                    Text(error).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .accessibilityIdentifier("friendRequestError")
                }
            }.padding(20).padding(.top, 8)
        }
        .background(DuelStyle.page)
        .presentationBackground(DuelStyle.page)
        .presentationDetents([.height(520), .large])
        .presentationDragIndicator(.visible)
        .tint(DuelStyle.purple)
        .task(id: "\(target.id)|\(auth.userID ?? "")") {
            await model.load(userID: target.id, viewerID: auth.userID, token: auth.accessToken)
        }
    }

    private var record: String {
        guard let wins = model.profile?.wins, let losses = model.profile?.losses else { return "—" }
        return "\(wins)–\(losses)"
    }

    private func score(_ title: String, icon: String, value: Int?) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Image(systemName: icon).font(.subheadline).foregroundStyle(DuelStyle.purple)
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(value.map { "\($0 > 0 ? "+" : "")\($0.formatted())" } ?? "—")
                .font(.title3.weight(.heavy).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
                .foregroundStyle(value.map { $0 < 0 } == true ? .red : .primary)
        }.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(12).background(Color.card, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(DuelStyle.border, lineWidth: 1))
            .accessibilityElement(children: .combine)
    }

    private var friendAction: some View {
        let state = model.relationship
        let title: String = switch state {
        case .loading: "Checking friendship…"
        case .unavailable: "Retry connection"
        case .none: "Add Friend"
        case .outgoing: "Request Sent"
        case .incoming: "Accept Request"
        case .friends: "Friends"
        case .yourself: "This is you"
        }
        let icon: String = switch state {
        case .outgoing: "clock"
        case .friends: "person.crop.circle.badge.checkmark"
        case .incoming: "person.crop.circle.badge.plus"
        case .unavailable: "arrow.clockwise"
        default: "person.badge.plus"
        }
        let actionable = state == .none || state == .unavailable || { if case .incoming = state { return true }; return false }()
        return Button {
            Task {
                if state == .unavailable {
                    await model.loadFriendship(userID: target.id, viewerID: auth.userID, token: auth.accessToken)
                } else {
                    await model.addOrAccept(userID: target.id, viewerID: auth.userID, token: auth.accessToken)
                    if model.friendError == nil { Haptics.medium() }
                }
            }
        } label: {
            HStack(spacing: 8) {
                if model.isWorking || state == .loading { ProgressView().tint(actionable ? .white : DuelStyle.purple) }
                else { Image(systemName: icon) }
                Text(model.isWorking ? "Updating…" : title).font(.subheadline.weight(.bold))
            }.frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(actionable ? .white : DuelStyle.purple)
                .background(actionable ? DuelStyle.logoPurple : DuelStyle.purple.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(.plain).disabled(!actionable || model.isWorking)
            .accessibilityIdentifier("playerFriendAction")
    }
}

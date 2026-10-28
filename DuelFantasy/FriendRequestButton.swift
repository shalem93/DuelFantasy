import SwiftUI

/// The same row stays visible after sending, so the first tap has a clear result.
struct FriendRequestButton: View {
    let store: SocialInboxStore
    let userID: String
    let token: String?

    private var relationship: PlayerProfilePreviewModel.Relationship { store.relationship(with: userID) }
    private var isWorking: Bool { store.workingIDs.contains(userID) }
    private var isConfirmed: Bool { relationship == .outgoing || relationship == .friends }
    private var label: String {
        if isWorking { return "Sending…" }
        switch relationship {
        case .outgoing: return "Request sent"
        case .friends: return "Friends"
        case .incoming: return "Accept"
        default: return "Add"
        }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            if isConfirmed {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                    Text(label).lineLimit(1)
                }
                    .font(.caption.weight(.semibold))
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(DuelStyle.purple)
                    .padding(.horizontal, 12).frame(minHeight: 36)
                    .background(DuelStyle.purple.opacity(0.16), in: Capsule())
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("friend-confirmation-\(userID)")
            } else {
                Button {
                    guard let token else { return }
                    Haptics.medium()
                    Task { await store.addOrAccept(otherID: userID, token: token) }
                } label: {
                    HStack(spacing: 5) {
                        if isWorking { ProgressView().tint(.white) }
                        else { Image(systemName: "person.badge.plus") }
                        Text(label)
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12).frame(minHeight: 36)
                    .foregroundStyle(.white)
                    .background(DuelStyle.purple, in: Capsule())
                    .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .disabled(isWorking || token?.isEmpty != false || relationship == .unavailable || relationship == .yourself)
                .accessibilityIdentifier("friend-action-\(userID)")
            }
            if let error = store.errors[userID] {
                Text(error).font(.caption2).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 170, alignment: .trailing)
            }
        }
    }
}

import SwiftUI

/// One invitation treatment shared by Today and My Contests.
struct DFSInviteCard: View {
    let inviterName: String
    let contestTitle: String
    let onJoin: () -> Void
    let onDecline: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Button(action: onJoin) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "ticket.fill")
                        .font(.title3.weight(.semibold))
                        .rotationEffect(.degrees(-12))
                        .foregroundStyle(DuelStyle.lime)
                        .frame(width: 40, height: 44)
                        .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        DuelEyebrow(text: "You're invited", color: DuelStyle.lime)
                        Text(contestTitle)
                            .font(.subheadline.weight(.heavy))
                            .foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("\(inviterName) invited you")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(2)
                        HStack(spacing: 6) {
                            Text("Build lineup")
                            Image(systemName: "arrow.up.right")
                        }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(DuelStyle.lime)
                        .padding(.top, 3)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 16)
                .padding(.vertical, 16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Build lineup for \(contestTitle). Invited by \(inviterName)")

            Button(action: onDecline) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Decline invitation to \(contestTitle)")
        }
        .background(DuelHeroBackground())
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(.white.opacity(0.10)))
    }
}

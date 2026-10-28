import SwiftUI

struct BestBallDraftLobby: View {
    @Bindable var viewModel: BestBallViewModel
    let league: BestBallLeague
    @EnvironmentObject private var auth: AuthViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var rankings = false
    @State private var entering = false
    @State private var codePrompt = false
    @State private var code = ""

    private var joined: Bool { viewModel.currentMembers.contains { $0.userID == auth.userID } }
    private var spots: Int { max(0, league.maxMembers - viewModel.currentMembers.count) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 16) {
                    DuelEyebrow(text: "\(league.sport) / \(league.isDingersOnly ? "DINGERS ONLY" : "BEST BALL")", color: DuelStyle.lime)
                    Text(joined ? "Your room.\nYour next contender." : "Draft your team.\nOwn the season.")
                        .font(.system(size: 27, weight: .heavy)).foregroundStyle(.white)
                    HStack(spacing: 0) {
                        fact("30s", caption: "PER PICK")
                        fact("\(league.rosterSize)", caption: "ROUNDS")
                        fact(league.entryFee == 0 ? "FREE" : "\(league.entryFee) RR", caption: "ENTRY")
                    }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                    .background(DuelHeroBackground()).clipShape(RoundedRectangle(cornerRadius: 22))

                if let date = league.draftStartTime {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let seconds = Int(ceil(date.timeIntervalSince(context.date)))
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(seconds <= 0 ? "Getting the room ready…" : seconds <= 120 ? "Draft starts in \(seconds)s" : "Your draft is scheduled")
                                    .font(.subheadline.weight(.bold))
                                Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "clock.fill").foregroundStyle(DuelStyle.purple) }
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Color.card, in: RoundedRectangle(cornerRadius: 16))
                    }
                }

                HStack {
                    DuelSectionHeading(title: "The draft room", subtitle: "\(viewModel.currentMembers.count) of \(league.maxMembers) seats filled")
                    if joined { Label("You're in", systemImage: "checkmark.circle.fill").font(.caption.weight(.bold)).foregroundStyle(DuelStyle.purple).fixedSize() }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(0..<league.maxMembers, id: \.self) { slot in
                        let member = viewModel.currentMembers.first { $0.slotIndex == slot }
                        VStack(spacing: 7) {
                            if let member {
                                DuelAvatar(name: member.displayName, size: 34)
                                Text(member.displayName).font(.caption.weight(.bold)).lineLimit(1)
                                Text(member.isBot ? "BOT" : member.userID == league.createdBy ? "HOST" : "READY")
                                    .font(.system(size: 8, weight: .heavy)).foregroundStyle(DuelStyle.purple)
                            } else {
                                Image(systemName: "person.badge.plus").font(.title3).foregroundStyle(.tertiary).frame(height: 34)
                                Text("Open seat").font(.caption).foregroundStyle(.secondary)
                                Text("BOT IF UNFILLED").font(.system(size: 8, weight: .medium)).foregroundStyle(.tertiary)
                            }
                        }.frame(maxWidth: .infinity).padding(.vertical, 12)
                            .background(member == nil ? Color.card.opacity(0.5) : Color.card, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(member?.userID == auth.userID && member != nil ? DuelStyle.purple.opacity(0.4) : DuelStyle.border))
                    }
                }
                if joined, let inviteCode = league.inviteCode {
                    ShareLink(item: league.shareMessage(code: inviteCode)) {
                        HStack {
                            Label("Invite your friends", systemImage: "person.badge.plus")
                            Spacer()
                            Text(inviteCode).font(.caption.monospaced().bold())
                            Image(systemName: "square.and.arrow.up")
                        }.font(.subheadline.weight(.bold)).padding(14).background(DuelStyle.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                    }.tint(DuelStyle.purple)
                    .contextMenu {
                        Button("Copy invite code", systemImage: "doc.on.doc") { UIPasteboard.general.string = inviteCode }
                    }
                }
                Button { rankings = true } label: {
                    HStack {
                        Image(systemName: "list.number").foregroundStyle(DuelStyle.purple)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Scout your draft board").font(.subheadline.weight(.bold))
                            Text("Rankings, player details and game logs").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    }.padding(16).background(Color.card, in: RoundedRectangle(cornerRadius: 16))
                }.buttonStyle(.plain)
                VStack(alignment: .leading, spacing: 9) {
                    Label("Snake draft · 30 seconds per pick", systemImage: "arrow.left.arrow.right")
                    Label("Leave anytime. Auto-pick keeps you moving.", systemImage: "bolt.shield.fill")
                    Label("Your best lineup scores automatically each week.", systemImage: "sparkles")
                }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
                if joined && !viewModel.isHost {
                    Button("Leave league", role: .destructive) {
                        Task { if await viewModel.leaveLeague(league) { dismiss() } }
                    }.font(.caption.weight(.semibold)).padding(.top, 8)
                }
            }.padding(16)
        }
        .background(DuelStyle.page)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 7) {
                if let error = viewModel.error { Text(error).font(.caption).foregroundStyle(.red) }
                if !joined {
                    Button {
                        if league.isPrivate, league.inviteCode != nil { codePrompt = true }
                        else { join() }
                    } label: {
                        HStack { if entering { ProgressView().tint(.white) }; Text(entering ? "Joining…" : spots == 0 ? "Room full" : "Join draft · \(league.entryFee == 0 ? "Free" : "\(league.entryFee) RR")") }
                    }.buttonStyle(DuelPrimaryButtonStyle()).disabled(entering || spots == 0)
                } else if viewModel.isHost {
                    Button { Task { await viewModel.startDraft(leagueID: league.id) } } label: {
                        HStack { if viewModel.isStartingDraft { ProgressView().tint(.white) }; Text(viewModel.isStartingDraft ? "Preparing your draft…" : "Start draft") }
                    }.buttonStyle(DuelPrimaryButtonStyle()).disabled(viewModel.isStartingDraft)
                    Text(viewModel.isStartingDraft ? "Loading players before the clock starts" : "Bots fill open seats · 10-second warm-up")
                        .font(.caption2).foregroundStyle(.secondary)
                } else {
                    Label("You're ready. Waiting for the host.", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.bold)).foregroundStyle(DuelStyle.purple).padding(.vertical, 12)
                }
            }.padding(.horizontal, 16).padding(.vertical, 12).background(.regularMaterial)
        }
        .sheet(isPresented: $rankings) { BestBallRankingsSheet(viewModel: viewModel) }
        .alert("Private league", isPresented: $codePrompt) {
            TextField("Invite code", text: $code).textInputAutocapitalization(.characters).autocorrectionDisabled()
            Button("Join") {
                if code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == league.inviteCode?.uppercased() { join() }
                else { viewModel.error = "That invite code doesn't match. Ask the host for the current code." }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func fact(_ value: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.title3.weight(.heavy)).foregroundStyle(.white)
            Text(caption).font(.system(size: 9, weight: .bold)).tracking(0.5).foregroundStyle(.white.opacity(0.6))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func join() {
        entering = true
        Task { _ = await viewModel.joinLeague(league); entering = false }
    }
}

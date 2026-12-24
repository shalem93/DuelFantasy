import SwiftUI

/// The same field selector and entry actions for classic and single-game slates.
struct DFSTournamentCard: View {
    @Bindable var viewModel: DFSViewModel
    let title: String
    let startLabel: String?
    let icon: String
    let tournaments: [DFSTournament]
    @Binding var selectedSize: Int
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var showingDetails = false
    private var fieldSizes: [Int] { Set(tournaments.map(\.entryCount)).sorted() }
    private var selectedTournament: DFSTournament? {
        tournaments.first(where: { $0.entryCount == selectedSize }) ?? tournaments.first
    }

    var body: some View {
        if let t = selectedTournament {
            let games = Self.games(for: t, on: viewModel.slateGames)
            VStack(spacing: 0) {
                header(t, games: games)
                VStack(spacing: 10) {
                    if dynamicTypeSize >= .xxLarge || fieldSizes.count > 5 {
                        ScrollViewReader { proxy in
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(fieldSizes, id: \.self) { size in
                                        sizeOption(size).frame(minWidth: 90).id(size)
                                    }
                                }
                            }
                            .onAppear { proxy.scrollTo(t.entryCount, anchor: .center) }
                        }
                    } else {
                        HStack(spacing: 5) {
                            ForEach(fieldSizes, id: \.self) { size in sizeOption(size) }
                        }
                    }
                    let layout = dynamicTypeSize >= .xxLarge
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                        : AnyLayout(HStackLayout(spacing: 10))
                    layout {
                        payoutButton(t)
                        entryButton(t)
                    }
                    DFSContestFriendsButton(viewModel: viewModel,
                        tournamentIDs: viewModel.enteredPublicTournamentIDs(matching: t.id))
                    DFSChallengeFriendsButton(viewModel: viewModel, tournamentID: t.id)
                }
                .padding(12)
            }
            .background(Color.card)
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(DuelStyle.border))
            .sheet(isPresented: $showingDetails) {
                DFSFieldDetails(tournament: t, title: title, games: games)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
    }

    static func games(for t: DFSTournament, on games: [DFSSlateGame]) -> [DFSSlateGame] {
        let ids = t.windowGameIDs.map { Set($0) }
        // A refresh can temporarily include the next day's schedule.
        // Match the slate-day boundary used by the scoring provider.
        let day = ["NBA", "NFL", "CFB", "EPL", "UCL", "WC"].contains(t.league)
            ? DFSViewModel.embeddedSlateDay(from: t.id) : nil
        return games.filter { game in
            if t.isSingleGame && t.gameID != game.id { return false }
            if let ids, !ids.contains(game.id) { return false }
            return day.map { DFSSlateDateScope.slateDay(game.startTime) == $0 } ?? true
        }.sorted { $0.startTime < $1.startTime }
    }

    private func header(_ t: DFSTournament, games: [DFSSlateGame]) -> some View {
        let single = t.isSingleGame
        let layout = dynamicTypeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
        return VStack(alignment: .leading, spacing: 6) {
            layout {
                if single {
                    HStack(spacing: 8) {
                        DuelSportIcon(sport: viewModel.sport).font(.title2)
                        Text(title).font(.duelDisplay(24)).fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                    }
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: icon).accessibilityHidden(true)
                        Text(displaySportLabel(t.league))
                        if games.count > 1 {
                            Text("·")
                            Text("\(games.count) GAMES")
                        }
                    }.font(.caption.weight(.black)).tracking(0.8).foregroundStyle(DuelStyle.lime)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if dynamicTypeSize < .xxLarge { Spacer(minLength: 0) }
                if let startLabel {
                    Label(startLabel, systemImage: "clock")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(single ? DuelStyle.purple : Color.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !single {
                Text(title.uppercased()).font(.duelDisplay(32, relativeTo: .title))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Text(single ? "MVP + \(t.lineupSize - 1) FLEX" : "\(t.lineupSize) players")
                Text("·")
                Text("$\(viewModel.formatSalary(t.salaryCap)) cap")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(single ? Color.secondary : Color.white.opacity(0.85))
        }
        .foregroundStyle(single ? Color.primary : Color.white)
        .padding(.horizontal, 15).padding(.top, 13).padding(.bottom, single ? 0 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { if !single { DuelHeroBackground() } }
    }

    private func payoutButton(_ t: DFSTournament) -> some View {
        let first = DFSEngine.rrDelta(forRank: 1, entryCount: t.entryCount)
        return Button {
            Haptics.light()
            showingDetails = true
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: "trophy.fill")
                    Text("1ST PLACE")
                    Image(systemName: "chevron.down")
                }.font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                Text("\(ProfileResultStyle.signed(first)) RR")
                    .font(.duelScore(.headline)).foregroundStyle(DuelStyle.gain)
            }
            .padding(.horizontal, 3).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("First place \(first) RR. View payouts and games for \(t.entryCount) entries")
    }

    private func sizeOption(_ size: Int) -> some View {
        let tournament = tournaments.first { $0.entryCount == size }
        let count = tournament.map { viewModel.lineupsInTournament($0.id) } ?? 0
        let isSelected = selectedTournament?.entryCount == size
        return Button {
            Haptics.light()
            selectedSize = size
        } label: {
            VStack(spacing: 2) {
                Text(Self.sizeLabel(size))
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if count > 0 {
                    Text("\(count)/\(viewModel.maxLineupsPerTournament)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                }
            }
            .foregroundStyle(isSelected ? .white : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(isSelected ? DuelStyle.logoPurple : Color.chip, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 11))
            .opacity(tournament == nil ? 0.35 : 1)
        }
        .buttonStyle(.plain)
        .disabled(tournament == nil)
        .accessibilityLabel("\(Self.sizeLabel(size)), \(count) of \(viewModel.maxLineupsPerTournament) entries")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func entryButton(_ tournament: DFSTournament) -> some View {
        let count = viewModel.lineupsInTournament(tournament.id)
        let canEnter = viewModel.canAddLineup(to: tournament.id)
        return Button {
            Haptics.medium()
            viewModel.selectTournament(tournament.id)
            viewModel.editingLineupNumber = nil
            viewModel.clearLineupForNewEntry()
            viewModel.showLineupBuilder = true
        } label: {
            HStack(spacing: 5) {
                Text(!canEnter ? "Entries full" : count > 0 ? "Add #\(count + 1)" : "Enter \(Self.sizeLabel(tournament.entryCount))")
                if canEnter {
                    Text("·")
                    Text("\(tournament.entryFee) RR").monospacedDigit()
                }
                Image(systemName: canEnter ? "arrow.up.right" : "checkmark.circle.fill")
                    .font(.caption.weight(.black))
            }
            .font(.subheadline.weight(.heavy)).fontWidth(.condensed)
            .multilineTextAlignment(.center)
            .foregroundStyle(canEnter ? DuelStyle.ink : Color.secondary)
            .padding(.vertical, 8).padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(canEnter ? DuelStyle.lime : Color.chip, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(DuelStyle.border))
        }
        .buttonStyle(.plain)
        .disabled(!canEnter)
    }

    private static func sizeLabel(_ size: Int) -> String {
        switch size {
        case 2: "H2H"
        case 2000: "2K"
        case 3, 5, 10: "\(size)-Man"
        default: size.formatted()
        }
    }
}

private struct DFSFieldDetails: View {
    let tournament: DFSTournament
    let title: String
    let games: [DFSSlateGame]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(DFSEngine.payoutTiers(forEntryCount: tournament.entryCount), id: \.rankLabel) { tier in
                        HStack {
                            Text(tier.rankLabel).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(ProfileResultStyle.signed(tier.rrDelta)) RR")
                                .font(.headline.monospacedDigit()).foregroundStyle(ProfileResultStyle.color(tier.rrDelta))
                        }
                    }
                } header: {
                    Text("\(tournament.entryCount.formatted()) entries · \(tournament.entryFee) RR entry")
                } footer: {
                    Text("Net RR by finish. Tied entries share the rewards for the places they occupy.")
                }
                if !games.isEmpty && !["PGA", "NASCAR"].contains(tournament.league) {
                    Section("Schedule") {
                        ForEach(games) { game in
                            HStack {
                                Text([game.awayTeam, game.homeTeam].filter { !$0.isEmpty }.joined(separator: " @ ")).bold()
                                Spacer()
                                Text(game.startTime.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                                    .foregroundStyle(.secondary)
                            }.font(.subheadline)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden).background(DuelStyle.page)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

import SwiftUI

/// Only dates that already have posted, priced slates can appear here.
struct DFSUpcomingContestsView: View {
    let source: DFSViewModel
    @Bindable var catalog: DFSUpcomingCatalog
    @Environment(\.dismiss) private var dismiss
    @State private var clock = Date()

    private var slates: [DFSUpcomingSlate] {
        DFSUpcomingSlate.visible(catalog.slates[source.sport] ?? [], sport: source.sport, loadedGames: source.slateGames, now: clock)
    }
    private var days: [Date] { Set(slates.map(\.day)).sorted() }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(days, id: \.self) { day in
                    let posted = slates.filter { $0.day == day }
                    VStack(alignment: .leading, spacing: 10) {
                        Text(DFSSlateDateScope.label(day, template: "EEEE MMM d"))
                            .font(.headline).foregroundStyle(.secondary)
                        NavigationLink {
                            DFSUpcomingSlateView(source: source, day: day, published: posted)
                        } label: {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack(spacing: 12) {
                                    Image(systemName: "sportscourt.fill")
                                        .font(.title3).foregroundStyle(DuelStyle.purple)
                                        .frame(width: 46, height: 46)
                                        .background(DuelStyle.purple.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(title(posted)).font(.headline).foregroundStyle(.primary)
                                        Text("\(displaySportLabel(source.sport)) · \(posted.count) priced \(posted.count == 1 ? "slate" : "slates")")
                                            .font(.subheadline).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                                }
                                HStack {
                                    Label("Salaries posted", systemImage: "checkmark.circle.fill")
                                        .font(.caption.weight(.semibold)).foregroundStyle(.green)
                                    Spacer()
                                    Text("View contests").font(.subheadline.weight(.semibold)).foregroundStyle(DuelStyle.purple)
                                }
                            }
                            .padding(16)
                            .background(Color.card, in: RoundedRectangle(cornerRadius: 18))
                            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(DuelStyle.border))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("dfs-upcoming-\(DFSSlateDateScope.key(day))")
                    }
                }
            }
            .padding(16).padding(.bottom, 24)
        }
        .background(DuelStyle.page.ignoresSafeArea())
        .navigationTitle("Upcoming contests")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await refresh() }
        .task { await refresh(force: false) }
        .onChange(of: slates.isEmpty) { _, empty in if empty { dismiss() } }
    }

    private func title(_ posted: [DFSUpcomingSlate]) -> String {
        if posted.count == 1, let slate = posted.first, slate.isSingleGame, let game = slate.games.first {
            return "\(game.away) @ \(game.home)"
        }
        return "\(displaySportLabel(source.sport)) contests"
    }

    private func refresh(force: Bool = true) async {
        clock = Date()
        await catalog.refresh(sport: source.sport, force: force)
    }
}

/// A future slate keeps its own VM, preserving today's contest and builder.
private struct DFSUpcomingSlateView: View {
    let source: DFSViewModel
    let day: Date
    let published: [DFSUpcomingSlate]
    @State private var model: DFSViewModel?
    @State private var isLoading = true
    @State private var loadError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(DFSSlateDateScope.label(day, template: "EEEE MMM d")).font(.headline)
                    Text("\(displaySportLabel(source.sport)) · Upcoming contests").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }.padding(16)
            if isLoading {
                Spacer(); ProgressView("Loading contests…"); Spacer()
            } else if let model {
                DFSLobbyView(viewModel: model)
                    .refreshable { await load() }
                    .onChange(of: model.rrScore) { _, value in source.rrScore = value }
                    .onChange(of: model.dfsHistoryData) { _, value in source.dfsHistoryData = value }
                    .onChange(of: model.settledTournamentData) { _, value in source.settledTournamentData = value }
                    .onChange(of: source.rrScore) { _, value in model.rrScore = value }
                    .onChange(of: source.dfsHistoryData) { _, value in model.dfsHistoryData = value }
                    .onChange(of: source.settledTournamentData) { _, value in model.settledTournamentData = value }
                    .onChange(of: source.accessToken) { _, value in model.accessToken = value }
                    .onChange(of: model.showLineupBuilder) { _, shown in if !shown { refreshEntries() } }
                    .onDisappear { refreshEntries() }
            } else {
                ContentUnavailableView {
                    Label("Couldn’t load contests", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(loadError ?? "Please try again.")
                } actions: {
                    Button("Try again") { Task { await load() } }.buttonStyle(.bordered)
                }
            }
        }
        .background(DuelStyle.page.ignoresSafeArea())
        .navigationTitle("\(displaySportLabel(source.sport)) contests")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: source.userID) { await load() }
    }

    private func load() async {
        isLoading = true
        model = nil
        loadError = nil
        let viewerID = source.userID
        let next = source.modelForSlateDate(day)
        await next.loadSlate(force: true)
        guard !Task.isCancelled, source.userID == viewerID else { return }
        let scoped = DFSSlate(tournaments: next.tournaments, includedGames: next.slateGames,
            players: next.players, singleGamePlayers: next.singleGamePlayers)
        let supported = DFSUpcomingSlate.supportedTournaments(in: scoped, published: published.filter { $0.start > Date() })
        if let first = supported.first {
            next.tournaments = supported
            if !supported.contains(where: { $0.id == next.activeTournamentID }) { next.selectTournament(first.id) }
            model = next
        } else {
            loadError = "These posted slates couldn’t be loaded. Refresh to try again."
        }
        isLoading = false
    }

    private func refreshEntries() {
        Task { await source.fetchEntriesIfNeeded(force: true) }
    }
}

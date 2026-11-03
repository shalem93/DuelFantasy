import SwiftUI

/// Only dates that already have posted, priced slates can appear here.
struct DFSUpcomingContestsView: View {
    let source: DFSViewModel
    @Bindable var catalog: DFSUpcomingCatalog
    @Environment(\.dismiss) private var dismiss
    @State private var clock = Date()

    private var slates: [DFSUpcomingSlate] {
        DFSUpcomingSlate.visible(catalog.slates[source.sport] ?? [], sport: source.sport, loadedGames: source.slateGames, loadedTournaments: source.availableTournaments, now: clock)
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
                        if let prepared = catalog.slate(sport: source.sport, day: day, now: clock) {
                            NavigationLink {
                                DFSUpcomingSlateView(source: source, day: day, prepared: prepared, catalog: catalog)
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
        await catalog.refresh(source: source, force: force)
    }
}

/// A future slate keeps its own VM, preserving today's contest and builder.
private struct DFSUpcomingSlateView: View {
    let source: DFSViewModel
    let day: Date
    let prepared: DFSSlate
    let catalog: DFSUpcomingCatalog
    @Environment(\.dismiss) private var dismiss
    @State private var model: DFSViewModel?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(DFSSlateDateScope.label(day, template: "EEEE MMM d")).font(.headline)
                    Text("\(displaySportLabel(source.sport)) · Upcoming contests").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }.padding(16)
            if let model {
                DFSLobbyView(viewModel: model)
                    .refreshable { await refresh() }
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
                Spacer(); ProgressView("Loading contests…"); Spacer()
            }
        }
        .background(DuelStyle.page.ignoresSafeArea())
        .navigationTitle("\(displaySportLabel(source.sport)) contests")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: source.userID) { await load(prepared) }
    }

    private func load(_ slate: DFSSlate) async {
        let viewerID = source.userID
        let next = source.modelForSlateDate(day, preparedSlate: slate)
        await next.loadSlate(force: true)
        guard !Task.isCancelled, source.userID == viewerID else { return }
        model = next
    }

    private func refresh() async {
        await catalog.refresh(source: source, force: true)
        guard !Task.isCancelled else { return }
        guard let slate = catalog.slate(sport: source.sport, day: day) else {
            dismiss()
            return
        }
        await load(slate)
    }

    private func refreshEntries() {
        Task { await source.fetchEntriesIfNeeded(force: true) }
    }
}

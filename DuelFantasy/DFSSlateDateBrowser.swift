import SwiftUI

/// Browsing owns a separate VM so changing dates never interrupts a live contest.
struct DFSSlateDateBrowser: View {
    let sources: [DFSViewModel]
    @State private var sport: DFSSport
    @State private var date = DFSSlateDateScope.slateDay(Date())
    @State private var model: DFSViewModel?
    @State private var recentGames: [DFSDatedGame] = []
    @State private var loadError: String?
    @State private var isLoading = true
    @State private var showCalendar = false
    @State private var reloadID = 0

    init(sources: [DFSViewModel], initialSport: DFSSport, initialDate: Date = DFSSlateDateScope.slateDay(Date())) {
        self.sources = sources
        _sport = State(initialValue: initialSport)
        _date = State(initialValue: DFSSlateDateScope.day(initialDate))
    }

    private var source: DFSViewModel? { sources.first { $0.sport == sport.rawValue } }
    private var today: Date { DFSSlateDateScope.slateDay(Date()) }
    private var isRecent: Bool { date < today }
    private var requestKey: String { "\(sport.rawValue)-\(DFSSlateDateScope.key(date))-\(reloadID)" }
    private var dates: [Date] {
        (-7...14).compactMap { DFSSlateDateScope.calendar.date(byAdding: .day, value: $0, to: today) }
    }
    private var dateRange: ClosedRange<Date> { dates.first!...dates.last! }
    private var results: [DFSResult] {
        guard let source else { return [] }
        return source.dfsHistory.filter { result in
            guard let tid = result.tournamentId, tid.hasPrefix(sport.rawValue.lowercased() + "-"),
                  !tid.isEmpty else { return false }
            let day = DFSViewModel.embeddedSlateDay(from: tid) ?? DFSSlateDateScope.slateDay(result.loggedAt)
            return day == date
        }.sorted { $0.loggedAt > $1.loggedAt }
    }

    var body: some View {
        VStack(spacing: 12) {
            dateHeader
            sportPicker
            if isLoading {
                Spacer()
                ProgressView("Loading \(displaySportLabel(sport.rawValue)) slates…")
                Spacer()
            } else if let model, !model.slateGames.isEmpty, !isRecent {
                DFSLobbyView(viewModel: model)
                    .refreshable { await load() }
                    .onChange(of: model.rrScore) { _, value in source?.rrScore = value }
                    .onChange(of: model.dfsHistoryData) { _, value in source?.dfsHistoryData = value }
                    .onChange(of: model.settledTournamentData) { _, value in source?.settledTournamentData = value }
                    .onChange(of: source?.rrScore) { _, value in if let value { model.rrScore = value } }
                    .onChange(of: source?.dfsHistoryData) { _, value in if let value { model.dfsHistoryData = value } }
                    .onChange(of: source?.settledTournamentData) { _, value in if let value { model.settledTournamentData = value } }
                    .onChange(of: source?.accessToken) { _, value in model.accessToken = value }
                    .onChange(of: model.showLineupBuilder) { _, shown in if !shown { refreshSourceEntries() } }
                    .onDisappear { refreshSourceEntries() }
            } else {
                recentOrEmptyContent
            }
        }
        .background(DuelStyle.page.ignoresSafeArea())
        .navigationTitle("Slate dates")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: requestKey) { await load() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { reloadID += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Refresh selected slate date")
                    .disabled(isLoading)
            }
        }
        .sheet(isPresented: $showCalendar) {
            NavigationStack {
                DatePicker("Slate date", selection: $date, in: dateRange, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .environment(\.timeZone, DFSSlateDateScope.calendar.timeZone)
                    .environment(\.calendar, DFSSlateDateScope.calendar)
                    .padding()
                    .navigationTitle("Choose a slate date")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showCalendar = false } } }
            }
            .presentationDetents([.medium, .large])
        }
        .onChange(of: date) { _, value in
            let day = DFSSlateDateScope.day(value)
            if day != value { date = day }
        }
    }

    private var dateHeader: some View {
        VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(DFSSlateDateScope.label(date, template: "EEEE MMM d"))
                        .font(.headline)
                    Text(isRecent ? "Recent games & your results · ET" : "Find your next contest · Dates in ET")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { showCalendar = true } label: {
                    Image(systemName: "calendar").font(.title3)
                        .frame(width: 44, height: 44)
                        .background(DuelStyle.purple.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                }
                .foregroundStyle(DuelStyle.purple)
                .accessibilityLabel("Choose slate date")
            }
            .padding(.horizontal, 16)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(dates, id: \.self) { day in
                            Button { date = day } label: {
                                VStack(spacing: 5) {
                                    Text(day == today ? "TODAY" : DFSSlateDateScope.label(day, template: "EEE").uppercased())
                                        .font(.caption2.weight(.bold))
                                    Text(DFSSlateDateScope.label(day, template: "d")).font(.title3.weight(.bold)).monospacedDigit()
                                }
                                .frame(minWidth: 60, minHeight: 62)
                                .foregroundStyle(day == date ? DuelStyle.lime : Color.primary)
                                .background(day == date ? DuelStyle.ink : Color.card, in: RoundedRectangle(cornerRadius: 14))
                                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(DuelStyle.border))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(DFSSlateDateScope.label(day, template: "EEEE MMMM d yyyy"))
                            .accessibilityAddTraits(day == date ? .isSelected : [])
                            .id(day)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .onAppear { proxy.scrollTo(date, anchor: .center) }
                .onChange(of: date) { _, value in withAnimation { proxy.scrollTo(value, anchor: .center) } }
            }
        }
        .padding(.top, 8)
        .environment(\.timeZone, DFSSlateDateScope.calendar.timeZone)
    }

    private var sportPicker: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(DFSSport.orderedForToday(date), id: \.self) { item in
                        Button { sport = item } label: {
                            Text(displaySportLabel(item.rawValue)).font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 16).frame(minHeight: 40)
                                .foregroundStyle(sport == item ? DuelStyle.purple : .secondary)
                                .background(sport == item ? DuelStyle.purple.opacity(0.12) : Color.card, in: Capsule())
                        }.buttonStyle(.plain)
                        .accessibilityAddTraits(sport == item ? .isSelected : [])
                        .id(item)
                    }
                }.padding(.horizontal, 16)
            }
            .onAppear { proxy.scrollTo(sport, anchor: .center) }
            .onChange(of: sport) { _, value in withAnimation { proxy.scrollTo(value, anchor: .center) } }
            .onChange(of: date) { _, _ in proxy.scrollTo(sport, anchor: .center) }
        }
    }

    private var recentOrEmptyContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !results.isEmpty {
                    Text("Your results").font(.title3.weight(.bold))
                    ForEach(results) { result in
                        NavigationLink(value: result) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(result.tournamentTitle).font(.headline)
                                    Text("#\(result.rank.formatted()) of \(result.totalEntries.formatted()) · \(result.lineupPoints, specifier: "%.1f") FPTS")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(result.rrDelta >= 0 ? "+\(result.rrDelta) RR" : "\(result.rrDelta) RR")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(result.rrDelta >= 0 ? .green : .red)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }.padding(16).background(Color.card, in: RoundedRectangle(cornerRadius: 16))
                        }.buttonStyle(.plain)
                    }
                }
                if !recentGames.isEmpty {
                    Text("Games on this date").font(.title3.weight(.bold))
                    Text("Entry is closed for this date. Completed entries above open the final standings.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    // One row per game; no synthetic historical field is generated.
                    ForEach(recentGames) { game in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(game.title).font(.headline)
                                Text(game.startTime.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Label(game.state == "post" ? "Final" : "Closed", systemImage: "lock.fill")
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }.padding(16).background(Color.card, in: RoundedRectangle(cornerRadius: 16))
                    }
                } else {
                    ContentUnavailableView {
                        Label(loadError == nil ? (isRecent ? "No games on this date" : "No slates posted yet") : "Couldn’t load slates", systemImage: "calendar.badge.clock")
                    } description: {
                        Text(loadError ?? "\(displaySportLabel(sport.rawValue)) slates for \(DFSSlateDateScope.label(date, template: "MMM d")) aren’t available. Try another date or check again when salaries are posted.")
                    } actions: {
                        Button("Try again") { reloadID += 1 }.buttonStyle(.bordered)
                    }
                }
            }.padding(16).padding(.bottom, 24)
        }
        .refreshable { await load() }
    }

    private func load() async {
        let key = requestKey
        isLoading = true
        model = nil
        recentGames = []
        loadError = nil
        if isRecent {
            do {
                let games = try await DFSDatedGame.fetch(sport: sport, date: date)
                guard !Task.isCancelled, key == requestKey else { return }
                recentGames = games
            } catch {
                guard !Task.isCancelled, key == requestKey else { return }
                loadError = "We couldn’t load games for this date. Please try again."
            }
            isLoading = false
            return
        }
        guard let source else { isLoading = false; return }
        let next = source.modelForSlateDate(date)
        await next.loadSlate(force: true)
        guard !Task.isCancelled, key == requestKey else { return }
        model = next
        if next.slateGames.isEmpty {
            let error = next.error ?? ""
            if error == "Unable to load DFS slate." { loadError = "We couldn’t load slates for this date. Please try again." }
        }
        isLoading = false
    }

    private func refreshSourceEntries() {
        guard let source else { return }
        Task { await source.fetchEntriesIfNeeded(force: true) }
    }
}

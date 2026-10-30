import SwiftUI

struct BestBallContestView: View {
    @Bindable var viewModel: BestBallViewModel
    @State private var selectedTab: BBTab = .browse

    private enum BBTab: String, CaseIterable {
        case browse = "Browse"
        case myLeagues = "My Leagues"
    }

    var body: some View {
        VStack(spacing: 0) {
            DuelSegmentedControl(options: BBTab.allCases, selection: $selectedTab) { $0.rawValue }
                .padding(.horizontal, 16).padding(.vertical, 8)

            Group {
                if selectedTab == .browse {
                    BestBallBrowseView(viewModel: viewModel)
                } else {
                    myLeaguesContent
                }
            }
        }
        .background(DuelStyle.page.ignoresSafeArea())
        .navigationTitle("Best Ball")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.light()
                    Task {
                        await viewModel.loadOpenLeagues()
                        await viewModel.loadMyLeagues()
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
        }
        .task {
            await viewModel.loadOpenLeagues()
            await viewModel.loadMyLeagues()
        }
    }

    // MARK: - My Leagues

    private var myLeaguesContent: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                if !viewModel.myLeagues.isEmpty {
                    DuelSectionHeading(title: "Your leagues", subtitle: "\(viewModel.myLeagues.count) competitions · \(viewModel.myLeagues.filter { $0.status == "active" }.count) active")
                        .padding(.bottom, 2)
                }
                if viewModel.myLeagues.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "trophy")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("No leagues yet")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        Text("Browse open leagues or create your own")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("Find a league") { selectedTab = .browse }
                            .buttonStyle(DuelPrimaryButtonStyle()).padding(.horizontal, 24)
                    }
                    .padding(.top, 60)
                } else {
                    ForEach(viewModel.myLeagues) { league in
                        NavigationLink {
                            BestBallLeagueDetailView(viewModel: viewModel, leagueID: league.id)
                        } label: {
                            BestBallLeagueCard(league: league, preview: viewModel.leagueMatchupPreviews[league.id],
                                               isWinner: viewModel.wonLeagueIDs.contains(league.id))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16).padding(.bottom, 24)
        }
        .pullToRefresh {
            await viewModel.loadMyLeagues()
            await viewModel.refreshLivePreviews()
        }
    }

}


extension DFSPlayerDetailView {
    init(storePlayer: DFSPlayer, logs: [DFSPlayerGameLog]) {
        self.init(player: storePlayer, isSelected: false, onToggle: {})
        _gameLogs = State(initialValue: logs)
        _isLoading = State(initialValue: false)
    }

    var storeContent: some View {
        VStack(spacing: 16) {
            playerHeader
            PlayerFormCard(scores: gameLogs.map(\.fantasyPoints))
            if let averages { averagesCard(averages) }
            gameLogSection
        }
    }
}

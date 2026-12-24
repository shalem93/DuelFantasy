
extension DFSLineupBuilderView {
    var storeContent: some View {
        VStack(spacing: 0) {
            salaryBar
            lineupSlots
            if viewModel.tournament?.isSingleGame != true {
                positionFilters
                gameFilters
            }
            Divider()
            playerList.frame(height: 920)
        }
    }
}

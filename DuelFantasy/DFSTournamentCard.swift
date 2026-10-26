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

    private let fieldSizes = [2, 3, 5, 10, 2000]
    private var selectedTournament: DFSTournament? {
        tournaments.first(where: { $0.entryCount == selectedSize }) ?? tournaments.first
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(DuelStyle.lime)
                    .frame(width: 32, height: 36)
                    .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline.weight(.heavy))
                        .foregroundStyle(.white)
                    if let t = selectedTournament {
                        Text("\(t.isSingleGame ? "MVP + \(t.lineupSize - 1) FLEX" : "\(t.lineupSize) players") · $\(viewModel.formatSalary(t.salaryCap))")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
                Spacer(minLength: 4)
                if let startLabel {
                    Text(startLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 3)
                }
            }
            .padding(14)
            .background(DuelHeroBackground())
            .clipped()

            VStack(spacing: 10) {
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        ScrollViewReader { proxy in
                            ScrollView(.horizontal) {
                                HStack(spacing: 6) {
                                    ForEach(fieldSizes, id: \.self) { size in
                                        sizeOption(size).frame(minWidth: 90).id(size)
                                    }
                                }
                            }
                            .onAppear {
                                if let size = selectedTournament?.entryCount {
                                    proxy.scrollTo(size, anchor: .center)
                                }
                            }
                        }
                    } else {
                        HStack(spacing: 3) {
                            ForEach(fieldSizes, id: \.self) { size in
                                sizeOption(size)
                            }
                        }
                    }
                }
                .padding(3)
                .background(Color.chip, in: RoundedRectangle(cornerRadius: 14))

                if let t = selectedTournament {
                    entryButton(t)
                    HStack(spacing: 8) {
                        DFSChallengeFriendsButton(viewModel: viewModel, tournamentID: t.id)
                        DFSContestFriendsButton(viewModel: viewModel,
                            tournamentIDs: viewModel.enteredPublicTournamentIDs(matching: t.id))
                    }
                }
            }
            .padding(12)
        }
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(DuelStyle.border))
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
            .foregroundStyle(isSelected ? DuelStyle.lime : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(isSelected ? DuelStyle.ink : Color.clear, in: RoundedRectangle(cornerRadius: 11))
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
            HStack(spacing: 8) {
                Text(!canEnter ? "All \(viewModel.maxLineupsPerTournament) entries in"
                     : count > 0 ? "Add lineup #\(count + 1)" : "Enter \(Self.sizeLabel(tournament.entryCount))")
                    .font(.subheadline.weight(.bold))
                Spacer(minLength: 0)
                Text("\(tournament.entryFee) RR")
                    .font(.caption.weight(.semibold).monospacedDigit())
                Image(systemName: canEnter ? "arrow.right" : "checkmark.circle.fill")
                    .font(.caption.weight(.bold))
            }
            .foregroundStyle(canEnter ? Color.white : Color.secondary)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background {
                if canEnter {
                    LinearGradient(colors: [DuelStyle.violet, Color(red: 0.39, green: 0.17, blue: 0.80)],
                                   startPoint: .leading, endPoint: .trailing)
                } else {
                    Color.chip
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(!canEnter)
    }

    private static func sizeLabel(_ size: Int) -> String {
        switch size {
        case 2: "H2H"
        case 2000: "2K"
        default: "\(size)-Man"
        }
    }
}

import SwiftUI

extension View {
    /// Pull to refresh for a ScrollView whose rows are tappable. Use it in
    /// place of `.refreshable`.
    ///
    /// While the system refresh control holds a ScrollView pulled open,
    /// SwiftUI hit-tests taps against the un-pulled layout, about 60pt
    /// higher than what's on screen. Tapping a Fantasy hub row mid-refresh
    /// opened the row below it. Here the pull returns at once, so the content
    /// springs back into place, and a small spinner floats over the top
    /// (outside the layout) until the action finishes. The action runs in its
    /// own task, so a re-render mid-refresh can't cancel its fetches.
    func pullToRefresh(_ action: @escaping @MainActor () async -> Void) -> some View {
        modifier(PullToRefreshModifier(action: action))
    }
}

private struct PullToRefreshModifier: ViewModifier {
    let action: @MainActor () async -> Void
    @State private var isRefreshing = false

    func body(content: Content) -> some View {
        content
            .refreshable {
                guard !isRefreshing else { return }
                isRefreshing = true
                Task {
                    await action()
                    isRefreshing = false
                }
            }
            .overlay(alignment: .top) {
                ZStack {
                    if isRefreshing {
                        ProgressView()
                            .padding(10)
                            .background(.regularMaterial, in: Circle())
                            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                            .padding(.top, 8)
                            .transition(.opacity.combined(with: .scale(scale: 0.6)))
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: isRefreshing)
                .allowsHitTesting(false)
            }
    }
}

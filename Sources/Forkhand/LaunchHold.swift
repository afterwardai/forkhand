import SwiftUI
import ForkhandCore

/// Shown when the app opens with steps that were waiting for a turn. Opening Forkhand never starts agents on its own.
struct LaunchHoldBanner: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let n = state.launchHeld.count
        if n > 0 && !state.launchBannerDismissed {
            HStack(spacing: 12) {
                Image(systemName: "pause.circle").foregroundStyle(Theme.warning).accessibilityHidden(true)
                (Text("\(n) step\(n == 1 ? " was" : "s were") waiting when Forkhand closed. ").fontWeight(.medium)
                    + Text("They stay paused until you say so, so nothing spends money on its own.").foregroundStyle(Theme.dim))
                    .font(Theme.Font.body).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Resume \(n)") { state.resumeHeld(); state.toast(.success, "Resumed \(n) step\(n == 1 ? "" : "s")") }
                    .buttonStyle(PrimerButtonStyle(variant: .default, size: .sm)).fixedSize().disabled(!state.scanProvider.ready)
                Button("Review each") { state.launchBannerDismissed = true; state.section = .pipeline }.buttonStyle(PrimerButtonStyle(variant: .outline, size: .sm)).fixedSize()
                Button("Leave paused") { state.launchBannerDismissed = true; state.toast(.info, "Left paused", "Choose Resume held steps in the command palette (⌘K) when you are ready.") }
                    .buttonStyle(PrimerButtonStyle(variant: .ghost, size: .sm)).fixedSize()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Theme.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).strokeBorder(Theme.warning.opacity(0.35)))
        }
    }
}

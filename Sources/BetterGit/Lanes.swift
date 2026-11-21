import SwiftUI
import BetterGitCore

extension AppState {
    /// The lane colour of the stack a pull request belongs to, or nil when it stands alone. Stacks take the lane hues in order,
    /// so two stacks next to each other in a list are never the same colour.
    func laneColor(forPR number: Int) -> Color? {
        let stacked = stacks.filter(\.isStacked)
        guard let i = stacked.firstIndex(where: { $0.entries.contains { $0.pr.number == number } }) else { return nil }
        return Theme.lane(i)
    }
}

/// The thin rail that marks which stream of work a row or a card belongs to.
struct LaneRail: View {
    let color: Color
    var width: CGFloat = 2
    var body: some View { Rectangle().fill(color).frame(width: width).frame(maxHeight: .infinity) }
}

extension View {
    /// A card in Graphite: told apart by its tone, with one left edge that carries a lane colour or says it needs you.
    func laneCard(edge: Color = Theme.border) -> some View {
        padding(11).frame(maxWidth: .infinity, alignment: .leading).background(Theme.panel)
            .overlay(alignment: .leading) { LaneRail(color: edge) }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row))
    }
}

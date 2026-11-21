import Foundation
import Sparkle

/// Checking for a newer forkhand. Sparkle needs two values in Info.plist, `SUFeedURL` and `SUPublicEDKey`; `scripts/release.sh` writes them
/// when it is given a key. Without them (a `swift run`, a local build) there is nothing to check against, so this stays off and the menu
/// item is hidden rather than offering something that cannot work.
@MainActor
final class Updates {
    private let controller: SPUStandardUpdaterController?

    init() {
        let info = Bundle.main.infoDictionary
        let configured = [info?["SUFeedURL"], info?["SUPublicEDKey"]].allSatisfy { ($0 as? String)?.isEmpty == false }
        controller = configured ? SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil) : nil
    }

    var isAvailable: Bool { controller != nil }

    func checkForUpdates() { controller?.checkForUpdates(nil) }
}

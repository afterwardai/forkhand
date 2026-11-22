import Foundation
import Observation
import ForkhandCore

/// What a running run has done since it started, kept apart from the saved runs so each change redraws only the views that show that run.
@Observable final class LiveEvents {
    var events: [JobEvent] = []
    var reply = LiveReply()
}

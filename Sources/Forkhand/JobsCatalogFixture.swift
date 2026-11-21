import SwiftUI
import ForkhandCore

/// Snapshot fixture for the "Run a job" page: sample pull requests, a few past runs and one job of the team's own.
@MainActor func jobsCatalogFixture(_ state: AppState, pr: Int?) -> AnyView {
    state.injectSamplePRs()
    func run(_ k: JobKind, _ n: Int?, _ st: JobRun.Status, ago: Double) -> JobRun {
        var r = JobRun(kind: k, prNumber: n, title: k.title)
        r.status = st; r.startedAt = .now.addingTimeInterval(-ago); if st != .running { r.finishedAt = r.startedAt.addingTimeInterval(120) }
        return r
    }
    state.jobRuns = [
        run(.reviewPR, 102, .running, ago: 40), run(.visualizePR, 102, .done, ago: 5400), run(.writeDescription, 102, .failed, ago: 9000),
        run(.reviewPR, 101, .done, ago: 86400), run(.improveArchitecture, nil, .done, ago: 3 * 86400),
    ]
    state.customJobs = [JobTemplate(id: "security-audit", name: "Security audit", icon: "lock.shield", summary: "Look for injection, auth gaps and secrets in what the pull request changes.", scope: .pullRequest, instructions: "Audit the change for security problems.")]
    state.prRisks = [:]
    return AnyView(JobsCatalog(initialPR: pr).environment(state))
}

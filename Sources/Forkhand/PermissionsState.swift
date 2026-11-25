import Foundation
import ForkhandCore

// What agents may do without asking: the app's own rules and YOLO switch, an agent's, and what a run ends up with.

extension AppState {
    /// The rules and the YOLO switch set for the whole app (Settings → Permissions).
    var globalPermissions: AgentPermissions {
        get { AgentPermissions(allow: agentAllow, yolo: agentYolo) }
        set { agentAllow = newValue.allow; agentYolo = newValue.yolo }
    }

    /// What a run is allowed: the app's rules, the agent's, and whatever was approved for the run itself. Computed when the run is made and
    /// kept on it, so a run's page shows what it really had even after the settings change.
    func effectiveGrants(_ run: JobGrants, by agentID: String?) -> JobGrants {
        AgentPermissions.effective(global: globalPermissions, agent: agentID.flatMap { FactoryAgent.named($0) }?.permissions, run: run)
    }

    /// Approves the commands a run was refused for good, not only for the next attempt, then runs the job again with them. `forAgent` keeps
    /// the rules to the agent that was refused (when the run belongs to one); otherwise they go to the app's list, for every agent.
    @discardableResult
    func alwaysAllow(_ run: JobRun, pr: PullRequest?, forAgent: Bool) -> String? {
        let rules = run.denials.map(\.rule).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        if forAgent, let id = run.by, var agent = FactoryAgent.named(id) {
            var p = agent.permissions ?? .none
            for r in rules where !p.allow.contains(r) { p.allow.append(r) }
            agent.permissions = p
            saveAgent(agent)
        } else {
            for r in rules where !agentAllow.contains(r) { agentAllow.append(r) }
        }
        return resolveDenials(run, pr: pr, yolo: false)
    }

    /// Allows exactly these rules for every agent, nothing else the runs were refused, then runs each refused run again.
    /// What a run was refused beyond them comes back as its own question.
    func allowRules(_ rules: [String], in runs: [JobRun]) {
        for r in rules where !agentAllow.contains(r) { agentAllow.append(r) }
        for run in runs { _ = resolveDenials(run, pr: run.prNumber.flatMap { pullRequest($0) }, yolo: false) }
    }
}

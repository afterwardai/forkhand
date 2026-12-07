//! `Team.swift`: how the agents on a goal work as a team. Each step is one agent's run, so they cannot talk live; they have a
//! shared channel attached to the goal, the right to ask a teammate for something, and a reviewer who can send work back. All of it
//! is bounded, so a team cannot keep itself busy for ever.

use std::collections::{BTreeSet, HashSet};

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::goals::{FactoryAgent, FactoryGoal, GoalPlan, Step};
use crate::jobs::prefix;
use crate::pr_report::JSONText;
use crate::swift_json;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum MessageKind {
    Note,
    Request,
    Review,
    System,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct TeamMessage {
    pub id: String,
    /// An agent's id, "you", or "factory" for what the app did.
    pub from: String,
    /// An agent's id, "team" for everyone, or "you".
    pub to: String,
    pub kind: MessageKind,
    pub text: String,
    /// The step it was said from.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub step: Option<i64>,
    #[serde(with = "swift_json::iso8601")]
    pub at: DateTime<Utc>,
}

impl TeamMessage {
    pub fn new(from: &str, to: &str, kind: MessageKind, text: impl Into<String>) -> Self {
        Self {
            id: swift_json::new_id(),
            from: from.into(),
            to: to.into(),
            kind,
            text: text.into(),
            step: None,
            at: Utc::now(),
        }
    }

    pub fn name(id: &str) -> String {
        match id {
            "you" => "You".into(),
            "team" => "the team".into(),
            "factory" => "Factory".into(),
            _ => FactoryAgent::named(id).map_or_else(|| id.to_string(), |a| a.name),
        }
    }
}

/// `TeamSignal.Note`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SignalNote {
    pub to: String,
    pub text: String,
}

/// Work for a teammate. `resume` brings the asker back afterwards to carry on with the answer.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Request {
    pub to: String,
    pub title: String,
    pub description: String,
    pub resume: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Change {
    pub to: String,
    pub title: String,
    pub description: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Extracted {
    pub signal: TeamSignal,
    /// The report without the block.
    pub rest: String,
}

/// What an agent asked of the team at the end of a step.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct TeamSignal {
    pub notes: Vec<SignalNote>,
    pub requests: Vec<Request>,
    /// A reviewer's decision: `None` when the step wasn't a review.
    pub approved: Option<bool>,
    pub changes: Vec<Change>,
}

fn text_of(o: &Map<String, Value>, keys: &[&str], n: usize) -> String {
    let value = keys.iter().find_map(|k| o.get(*k));
    prefix(value.and_then(Value::as_str).unwrap_or("").trim(), n).to_string()
}

fn who(o: &Map<String, Value>) -> String {
    let raw = text_of(o, &["to"], 40).to_lowercase();
    match raw.as_str() {
        "" | "team" | "all" | "everyone" => "team".into(),
        "you" | "human" | "user" | "person" => "you".into(),
        _ => FactoryAgent::resolve(&raw).id,
    }
}

impl TeamSignal {
    pub fn is_empty(&self) -> bool {
        self.notes.is_empty() && self.requests.is_empty() && self.changes.is_empty() && self.approved.is_none()
    }

    /// Finds the team block in a report, and gives the report back without it. A report with no block, or a block that isn't
    /// valid, is `None`: an agent that says nothing to the team has simply finished its step.
    pub fn extract(text: &str) -> Option<Extracted> {
        let fence = regex::Regex::new(r"```team\s*\n([\s\S]*?)```").expect("fixed pattern");
        let found = fence.captures_iter(text).last()?;
        let o = JSONText::object(&found[1])?;
        let list = |key: &str, n: usize| {
            o.get(key).and_then(Value::as_array).map(Vec::as_slice).unwrap_or_default().iter().filter_map(Value::as_object).take(n)
        };
        let mut out = TeamSignal::default();
        for n in list("notes", 6) {
            let t = text_of(n, &["text", "message"], 700);
            if !t.is_empty() {
                out.notes.push(SignalNote { to: who(n), text: t });
            }
        }
        for r in list("requests", 4) {
            let title = text_of(r, &["title"], 120);
            let to = who(r);
            // Work goes to one teammate; a person is asked with NEEDS_INPUT.
            if title.is_empty() || to == "team" || to == "you" {
                continue;
            }
            let resume = r.get("resume").and_then(Value::as_bool).unwrap_or(false);
            out.requests.push(Request { to, title, description: text_of(r, &["description"], 1200), resume });
        }
        let verdict = text_of(&o, &["verdict"], 20).to_lowercase();
        if ["approve", "approved", "pass", "passes", "ok"].contains(&verdict.as_str()) {
            out.approved = Some(true);
        }
        if ["changes", "changes_requested", "request_changes", "reject", "fail", "fails"].contains(&verdict.as_str()) {
            out.approved = Some(false);
        }
        for c in list("changes", 5) {
            let title = text_of(c, &["title"], 120);
            if title.is_empty() {
                continue;
            }
            let mut to = who(c);
            if to == "team" || to == "you" {
                to = FactoryAgent::engineer().id;
            }
            out.changes.push(Change { to, title, description: text_of(c, &["description"], 1200) });
        }
        if !out.changes.is_empty() && out.approved.is_none() {
            out.approved = Some(false);
        }
        if out.is_empty() {
            return None;
        }
        let block = found.get(0)?;
        let rest = format!("{}{}", &text[..block.start()], &text[block.end()..]);
        Some(Extracted { signal: out, rest: rest.trim().to_string() })
    }
}

/// `Team.Outcome`.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Outcome {
    /// The numbers of the steps added to the plan.
    pub added: Vec<i64>,
    pub messages: Vec<TeamMessage>,
}

/// The steps being added by one `Team::apply`.
struct Adding<'a> {
    plan: &'a mut GoalPlan,
    added: Vec<i64>,
    next: i64,
    budget: i64,
    by: String,
}

impl Adding<'_> {
    #[allow(clippy::too_many_arguments)]
    fn add(
        &mut self,
        agent: &str,
        title: String,
        description: String,
        after: Vec<i64>,
        round: Option<i64>,
        acceptance: Vec<String>,
        verification: String,
    ) -> Option<i64> {
        if self.budget <= 0 {
            return None;
        }
        self.budget -= 1;
        let n = self.next;
        self.plan.steps.push(Step {
            n,
            title,
            agent: agent.to_string(),
            description,
            acceptance,
            verification,
            depends_on: after,
            files: Vec::new(),
            size: "S".into(),
            added_by: Some(self.by.clone()),
            round,
        });
        self.added.push(n);
        self.next += 1;
        Some(n)
    }
}

fn union(a: &[i64], b: &[i64]) -> Vec<i64> {
    a.iter().chain(b).copied().collect::<BTreeSet<_>>().into_iter().collect()
}

pub struct Team;

impl Team {
    /// How many steps a team may add to a goal, and how many times one piece of work may be sent back.
    pub const MAX_ADDED: i64 = 8;
    pub const MAX_ROUNDS: i64 = 2;

    /// The part of every agent's brief that says who is on the team and how to reach them.
    pub fn protocol_text(me: &FactoryAgent) -> String {
        let others = FactoryAgent::team()
            .iter()
            .filter(|a| a.id != me.id)
            .map(|a| format!("- {}: {}. {}", a.id, a.name, a.summary))
            .collect::<Vec<_>>()
            .join("\n");
        format!(
            "You are one of a team. Your teammates:
{others}
You cannot talk to them while you work, but you can leave them word and ask them for work. If, and only if, you have something for the team, end your report with one block like this:
```team
{{\"notes\":[{{\"to\":\"qa\",\"text\":\"what they need to know to do their part, such as a decision you made or where the tricky case is\"}}],
 \"requests\":[{{\"to\":\"staff\",\"title\":\"short title of the work\",\"description\":\"exactly what you need from them\",\"resume\":true}}],
 \"verdict\":\"approve\",
 \"changes\":[{{\"to\":\"engineer\",\"title\":\"what must change\",\"description\":\"where, why, and what done looks like\"}}]}}
```
- notes: a message for one teammate (by id) or for \"team\". Use it to pass on what the next person would otherwise have to rediscover. To tell the person running this something, use \"you\".
- requests: work you need from a teammate before the goal can go on, which is not already a step in the plan. Set \"resume\" true if you must carry on yourself once they have done it. Do not ask for work that is already planned.
- verdict and changes: only if your step is a review or a check. \"approve\" if the work meets its criteria; otherwise \"changes\" with each thing that must be fixed, addressed to who should fix it. Be specific enough that they can do it without asking you.
Leave out any key you have nothing for, and leave the block out entirely when you have nothing to say. Never use it to hand off your own step."
        )
    }

    /// What was addressed to an agent or to the whole team, newest last. Swift default `limit`: 12.
    pub fn inbox(agent: &str, messages: &[TeamMessage], limit: usize) -> Vec<TeamMessage> {
        let mine: Vec<&TeamMessage> = messages
            .iter()
            .filter(|m| (m.to == agent || m.to == "team") && m.from != agent && m.kind != MessageKind::System)
            .collect();
        mine[mine.len().saturating_sub(limit)..].iter().map(|m| (*m).clone()).collect()
    }

    /// Carries out what an agent asked for at the end of step `n`: posts its notes, adds the work it asked teammates for, and, for
    /// a review that didn't pass, adds the fixes and a re-check. Steps that waited on step `n` now also wait on what was added.
    /// `asking`: step `n` also stopped to ask the person. Returns what changed; the caller makes tasks for the new steps.
    pub fn apply(
        signal: &TeamSignal,
        from_step: i64,
        goal: &mut FactoryGoal,
        asking: bool,
        now: DateTime<Utc>,
    ) -> Outcome {
        let n = from_step;
        let Some(mut plan) = goal.plan.clone() else { return Outcome::default() };
        let Some(origin) = plan.steps.iter().find(|s| s.n == n).cloned() else { return Outcome::default() };
        let me = origin.agent.clone();
        let mut messages: Vec<TeamMessage> = Vec::new();
        let mut say = |from: &str, to: &str, kind: MessageKind, text: String| {
            messages.push(TeamMessage { step: Some(n), at: now, ..TeamMessage::new(from, to, kind, text) });
        };
        for note in &signal.notes {
            say(&me, &note.to, MessageKind::Note, note.text.clone());
        }

        let next = plan.steps.iter().map(|s| s.n).max().unwrap_or(0) + 1;
        let budget = Self::MAX_ADDED - plan.steps.iter().filter(|s| s.added_by.is_some()).count() as i64;
        let mut work = Adding { plan: &mut plan, added: Vec::new(), next, budget, by: me.clone() };
        // What the steps after `n` must now also wait for.
        let mut tails = Vec::new();
        let or_title = |description: &str, title: &str| {
            if description.is_empty() { title.to_string() } else { description.to_string() }
        };
        let detail = |description: &str| {
            if description.is_empty() { String::new() } else { format!(". {description}") }
        };

        // When step `n` also stopped to ask the person, it is not finished: what it asked teammates for starts now, and step `n`,
        // picked up again after the answer, waits for it instead.
        let mut must_wait = Vec::new();
        for r in signal.requests.iter().filter(|r| r.to != me) {
            let after = if asking { Vec::new() } else { vec![n] };
            let description = or_title(&r.description, &r.title);
            let Some(asked) = work.add(&r.to, r.title.clone(), description, after, None, Vec::new(), String::new()) else {
                break;
            };
            if asking {
                must_wait.push(asked);
            }
            say(&me, &r.to, MessageKind::Request, format!("Asked for: {}{}", r.title, detail(&r.description)));
            let mut back = None;
            if r.resume && !asking {
                let text = format!(
                    "Carry on with your step now that {} has done what you asked (\"{}\"). Their result is in what came before. The step was:\n{}",
                    TeamMessage::name(&r.to),
                    r.title,
                    origin.description
                );
                back = work.add(
                    &me,
                    format!("Continue: {}", origin.title),
                    text,
                    vec![asked],
                    None,
                    origin.acceptance.clone(),
                    origin.verification.clone(),
                );
            }
            tails.push(back.unwrap_or(asked));
        }

        if signal.approved == Some(false) && !signal.changes.is_empty() {
            let round = origin.round.unwrap_or(0) + 1;
            if round > Self::MAX_ROUNDS {
                let titles: Vec<&str> = signal.changes.iter().map(|c| c.title.as_str()).collect();
                let text = format!(
                    "This has been sent back {} times and still doesn't pass: {}. It needs your decision.",
                    Self::MAX_ROUNDS,
                    titles.join("; ")
                );
                say("factory", "you", MessageKind::System, text);
            } else {
                let mut fixes = Vec::new();
                for c in &signal.changes {
                    let description = or_title(&c.description, &c.title);
                    let title = format!("Fix: {}", c.title);
                    let Some(fix) = work.add(&c.to, title, description, vec![n], None, Vec::new(), String::new()) else {
                        break;
                    };
                    fixes.push(fix);
                    say(&me, &c.to, MessageKind::Review, format!("Sent back: {}{}", c.title, detail(&c.description)));
                }
                let mut again = None;
                if !fixes.is_empty() {
                    let text = format!(
                        "The fixes you asked for have been made. Check again, against the same criteria and against each thing you sent back. The step was:\n{}",
                        origin.description
                    );
                    again = work.add(
                        &me,
                        format!("Re-check: {}", origin.title.replace("Re-check: ", "")),
                        text,
                        fixes.clone(),
                        Some(round),
                        origin.acceptance.clone(),
                        origin.verification.clone(),
                    );
                }
                match again {
                    Some(again) => tails.push(again),
                    None => tails.extend(fixes),
                }
            }
        } else if signal.approved == Some(true) {
            say(&me, "team", MessageKind::Review, format!("Approved: {}", origin.title));
        }

        let (budget, added) = (work.budget, work.added);
        if budget == 0 && added.len() < signal.requests.len() + signal.changes.len() {
            let text = format!(
                "The team has added {} steps to this goal, which is the limit. More was asked for and not added; look at the channel and decide.",
                Self::MAX_ADDED
            );
            say("factory", "you", MessageKind::System, text);
        }
        if !must_wait.is_empty() {
            if let Some(step) = plan.steps.iter_mut().find(|s| s.n == n) {
                step.depends_on = union(&step.depends_on, &must_wait);
            }
        }
        // Whatever waited on this step now waits on what it led to as well.
        if !tails.is_empty() {
            let fresh: HashSet<i64> = added.iter().copied().collect();
            for step in plan.steps.iter_mut().filter(|s| s.depends_on.contains(&n) && !fresh.contains(&s.n)) {
                step.depends_on = union(&step.depends_on, &tails);
            }
        }
        goal.plan = Some(plan);
        let mut channel = goal.messages().to_vec();
        channel.extend(messages.iter().cloned());
        goal.channel = Some(channel);
        Outcome { added, messages }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::goals::{GoalState, Goals};

    fn goal() -> FactoryGoal {
        let mut g = FactoryGoal::new("Add rate limits");
        g.plan = Some(GoalPlan::parse(r#"{"steps":[{"n":1,"title":"Build the limiter","agent":"engineer","description":"Build it.","acceptance":["a"],"verification":"cargo test"},{"n":2,"title":"Check it","agent":"qa","description":"Check.","acceptance":["met"],"depends_on":[1]},{"n":3,"title":"Review","agent":"staff","depends_on":[2]}]}"#).unwrap());
        g.state = GoalState::Running;
        g
    }

    fn steps(g: &FactoryGoal) -> &[Step] {
        &g.plan.as_ref().unwrap().steps
    }

    fn apply(signal: &TeamSignal, n: i64, g: &mut FactoryGoal) -> Outcome {
        Team::apply(signal, n, g, false, Utc::now())
    }

    fn request(to: &str, title: &str, description: &str, resume: bool) -> Request {
        Request { to: to.into(), title: title.into(), description: description.into(), resume }
    }

    #[test]
    fn the_team_block_is_read_and_taken_out_of_the_report() {
        let report = "Built the limiter.\n\n```team\n{\"notes\":[{\"to\":\"QA Engineer\",\"text\":\"The burst case is in limiter.rs:40\"},{\"to\":\"all\",\"text\":\"Limits are per replica\"},{\"text\":\"\"}],\n \"requests\":[{\"to\":\"staff\",\"title\":\"Decide the store\",\"description\":\"Memory or Redis\",\"resume\":true},{\"to\":\"you\",\"title\":\"no\"}]}\n```\n\n---\n\n**Branch** `x`";
        let e = TeamSignal::extract(report).unwrap();
        assert_eq!(e.signal.notes.iter().map(|n| n.to.as_str()).collect::<Vec<_>>(), ["qa", "team"]);
        assert_eq!(e.signal.requests.len(), 1); // work goes to a teammate, not to the person
        assert_eq!(e.signal.requests[0].to, "staff");
        assert!(e.signal.requests[0].resume);
        assert!(e.signal.approved.is_none());
        assert_eq!(e.rest, "Built the limiter.\n\n\n\n---\n\n**Branch** `x`");
        assert!(TeamSignal::extract("No block here.").is_none());
        assert!(TeamSignal::extract("```team\nnot json\n```").is_none());
        assert!(TeamSignal::extract("```team\n{}\n```").is_none());
        let review = TeamSignal::extract("```team\n{\"changes\":[{\"title\":\"Clamp after the floor\"}]}\n```").unwrap().signal;
        assert_eq!(review.approved, Some(false)); // asking for changes is a verdict
        assert_eq!(review.changes[0].to, "engineer");
        let ok = TeamSignal::extract("```team\n{\"verdict\":\"approve\"}\n```").unwrap();
        assert_eq!(ok.signal.approved, Some(true));
    }

    #[test]
    fn asking_a_teammate_adds_their_step_and_brings_the_asker_back() {
        let mut g = goal();
        let s = TeamSignal {
            requests: vec![request("staff", "Decide the store", "Memory or Redis", true)],
            notes: vec![SignalNote { to: "qa".into(), text: "Watch the burst case".into() }],
            ..Default::default()
        };
        let out = apply(&s, 1, &mut g);
        assert_eq!(out.added, [4, 5]);
        let all = steps(&g);
        assert_eq!(all[3].agent, "staff");
        assert_eq!(all[3].depends_on, [1]);
        assert_eq!(all[3].added_by.as_deref(), Some("engineer"));
        assert_eq!(all[4].title, "Continue: Build the limiter");
        assert_eq!(all[4].agent, "engineer");
        assert_eq!(all[4].depends_on, [4]);
        assert_eq!(all[1].depends_on, [1, 5]); // the check now waits for the continued work
        assert_eq!(all[2].depends_on, [2]);
        assert_eq!(g.messages().iter().map(|m| m.kind).collect::<Vec<_>>(), [MessageKind::Note, MessageKind::Request]);
        let inbox: Vec<String> = Team::inbox("qa", g.messages(), 12).into_iter().map(|m| m.text).collect();
        assert_eq!(inbox, ["Watch the burst case"]);
        assert!(Team::inbox("engineer", g.messages(), 12).is_empty()); // not told what it said itself
    }

    #[test]
    fn a_step_that_also_asked_the_person_waits_for_the_teammate() {
        let mut g = goal();
        let s = TeamSignal { requests: vec![request("staff", "Decide", "", true)], ..Default::default() };
        let out = Team::apply(&s, 1, &mut g, true, Utc::now());
        assert_eq!(out.added, [4]);
        assert!(steps(&g)[3].depends_on.is_empty());
        assert_eq!(steps(&g)[0].depends_on, [4]);
    }

    #[test]
    fn a_review_that_fails_sends_the_work_back_then_checks_again_up_to_a_limit() {
        let mut g = goal();
        let change = |title: &str, description: &str| Change {
            to: "engineer".into(),
            title: title.into(),
            description: description.into(),
        };
        let s = TeamSignal {
            approved: Some(false),
            changes: vec![change("Clamp after the floor", "In schema.rs"), change("Add the burst test", "")],
            ..Default::default()
        };
        let out = apply(&s, 2, &mut g);
        assert_eq!(out.added, [4, 5, 6]);
        assert_eq!(steps(&g)[3].title, "Fix: Clamp after the floor");
        assert_eq!(steps(&g)[5].title, "Re-check: Check it");
        assert_eq!(steps(&g)[5].agent, "qa");
        assert_eq!(steps(&g)[5].depends_on, [4, 5]);
        assert_eq!(steps(&g)[5].round, Some(1));
        assert_eq!(steps(&g)[2].depends_on, [2, 6]); // the final review waits for the re-check
        apply(&s, 6, &mut g); // sent back a second time
        assert_eq!(steps(&g).last().unwrap().title, "Re-check: Check it");
        assert_eq!(steps(&g).last().unwrap().round, Some(2));
        let before = steps(&g).len();
        let last = steps(&g).last().unwrap().n;
        let out = apply(&s, last, &mut g); // a third time is a person's call
        assert!(out.added.is_empty());
        assert_eq!(steps(&g).len(), before);
        assert_eq!(out.messages.last().unwrap().to, "you");
        assert!(out.messages.last().unwrap().text.contains("sent back 2 times"));
    }

    #[test]
    fn a_team_cannot_add_steps_for_ever() {
        let mut g = goal();
        let s = TeamSignal {
            requests: (1..=4).map(|i| request("staff", &format!("Ask {i}"), "", false)).collect(),
            ..Default::default()
        };
        apply(&s, 1, &mut g);
        apply(&s, 1, &mut g);
        let out = apply(&s, 1, &mut g);
        assert_eq!(steps(&g).iter().filter(|s| s.added_by.is_some()).count() as i64, Team::MAX_ADDED);
        assert!(out.added.is_empty());
        assert_eq!(out.messages.last().unwrap().from, "factory");
        let approve = TeamSignal { approved: Some(true), ..Default::default() };
        let texts: Vec<String> = apply(&approve, 2, &mut g).messages.into_iter().map(|m| m.text).collect();
        assert_eq!(texts, ["Approved: Check it"]);
        assert!(apply(&s, 99, &mut g).added.is_empty());
    }

    #[test]
    fn every_agent_is_told_who_is_on_the_team_and_what_was_said_to_it() {
        let mut g = goal();
        g.channel = Some(vec![
            TeamMessage::new("engineer", "qa", MessageKind::Note, "Watch the burst case"),
            TeamMessage::new("you", "team", MessageKind::Note, "Keep it in memory"),
            TeamMessage::new("factory", "you", MessageKind::System, "x"),
        ]);
        let step = steps(&g)[1].clone();
        let text = Goals::step_instructions(&FactoryAgent::qa(), &g, &step, &[], true);
        assert!(text.contains("- Software Engineer to you: Watch the burst case"));
        assert!(text.contains("- You to everyone: Keep it in memory"));
        assert!(text.contains("```team"));
        assert!(text.contains("- engineer: Software Engineer."));
        assert!(!text.contains("- qa: QA Engineer.")); // its own role isn't listed as a teammate
    }
}

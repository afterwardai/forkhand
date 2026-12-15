//! The runner against a real git repository and a scripted agent. No model is called.

#![cfg(unix)]

use std::collections::BTreeMap;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

use forkhand_engine::{Action, Check, Event, Pack, Why};
use forkhand_runner::{git, today, Runner, Stop};

/// The shipped pack with commands that need no package manager or network.
fn pack() -> Pack {
    let text = include_str!("../../engine/packs/product-care.toml")
        .replace("pnpm install --frozen-lockfile", "true")
        .replace("pnpm test", "sh check_test.sh")
        .replace(
            "git push -u origin HEAD && gh pr create --fill",
            "echo opened > ../../shipped",
        )
        .replace("gh pr checks --watch", "true");
    Pack::parse(&text).unwrap()
}

struct Fixture {
    _tmp: tempfile::TempDir,
    repo: PathBuf,
    state: PathBuf,
    agent: PathBuf,
}

impl Fixture {
    /// `script` runs in the worktree with the prompt in `$p`.
    fn new(script: &str) -> Fixture {
        let tmp = tempfile::tempdir().unwrap();
        let repo = tmp.path().join("repo");
        std::fs::create_dir(&repo).unwrap();
        git(&repo, &["init", "-q", "-b", "main"]).unwrap();
        git(&repo, &["config", "user.email", "t@example.com"]).unwrap();
        git(&repo, &["config", "user.name", "Test"]).unwrap();
        std::fs::write(repo.join("app.txt"), "broken\n").unwrap();
        git(&repo, &["add", "-A"]).unwrap();
        git(&repo, &["commit", "-qm", "start"]).unwrap();
        let agent = tmp.path().join("agent.sh");
        let text = format!("#!/bin/sh\np=$(cat)\n{script}\necho '{{\"total_cost_usd\":0.10}}'\n");
        std::fs::write(&agent, text).unwrap();
        std::fs::set_permissions(&agent, std::fs::Permissions::from_mode(0o755)).unwrap();
        let state = tmp.path().join("state");
        Fixture {
            _tmp: tmp,
            repo,
            state,
            agent,
        }
    }

    fn open(&self) -> Runner {
        Runner::open(
            pack(),
            &self.repo,
            &self.state,
            &self.agent.to_string_lossy(),
        )
        .unwrap()
    }

    fn queued(&self) -> (Runner, String) {
        let mut runner = self.open();
        let id = runner.add("Fix the app", BTreeMap::new()).unwrap();
        (runner, id)
    }
}

const TRIAGE: &str = "echo 'grep -q fixed app.txt' > check_test.sh";

fn agent(build: &str, fix: &str) -> String {
    format!("case \"$p\" in\n*'checks failed'*) {fix} ;;\n*researcher*) {TRIAGE} ;;\n*) {build} ;;\nesac")
}

fn ship() -> Why {
    Why::Action(Action::PublicPost)
}

#[test]
fn a_change_goes_from_report_to_shipped_with_one_approval() {
    let fixture = Fixture::new(&agent("echo fixed > app.txt", "false"));
    let (mut runner, id) = fixture.queued();
    assert_eq!(runner.drive(&id).unwrap(), Stop::Asks(ship()));
    assert!(!fixture.state.join("shipped").exists());
    assert_eq!(runner.approve(&id).unwrap(), ship());
    assert_eq!(runner.drive(&id).unwrap(), Stop::Done);
    assert!(fixture.state.join("shipped").exists());
    assert_eq!(runner.journal.state.items[&id].spent_cents, 20);
    // The person's own checkout is left alone.
    assert_eq!(
        std::fs::read_to_string(fixture.repo.join("app.txt")).unwrap(),
        "broken\n"
    );
}

#[test]
fn a_failed_check_goes_back_to_the_agent() {
    let fixture = Fixture::new(&agent("echo wrong > app.txt", "echo fixed > app.txt"));
    let (mut runner, id) = fixture.queued();
    assert_eq!(runner.drive(&id).unwrap(), Stop::Asks(ship()));
    assert_eq!(runner.journal.state.items[&id].spent_cents, 30);
}

#[test]
fn work_that_never_passes_stops_and_asks() {
    let fixture = Fixture::new(&agent("echo wrong > app.txt", "echo again >> app.txt"));
    let (mut runner, id) = fixture.queued();
    assert_eq!(runner.drive(&id).unwrap(), Stop::Asks(Why::OutOfTries));
}

#[test]
fn saying_it_is_done_changes_nothing() {
    let fixture = Fixture::new("echo 'All fixed and tested!'");
    let (mut runner, id) = fixture.queued();
    assert!(matches!(runner.drive(&id).unwrap(), Stop::Blocked(_)));
    assert_eq!(runner.journal.state.items[&id].stage, 0);
}

#[test]
fn a_gated_file_holds_the_item_and_is_not_redone_after_approval() {
    let fixture = Fixture::new(&agent(
        "mkdir billing && echo x > billing/pay.txt && echo fixed > app.txt",
        "false",
    ));
    let (mut runner, id) = fixture.queued();
    let gate = Why::Gate("Touches money or sign-in".into());
    assert_eq!(runner.drive(&id).unwrap(), Stop::Asks(gate.clone()));
    drop(runner);
    // A new process picks up from the journal.
    let mut runner = fixture.open();
    assert_eq!(runner.approve(&id).unwrap(), gate);
    assert_eq!(runner.drive(&id).unwrap(), Stop::Asks(ship()));
    assert_eq!(runner.journal.state.items[&id].spent_cents, 20);
}

#[test]
fn a_step_that_died_is_charged_in_full_and_half_a_line_is_dropped() {
    let fixture = Fixture::new("true");
    let (mut runner, id) = fixture.queued();
    let pack = pack();
    runner
        .journal
        .push(
            &pack,
            Event::Reserved {
                item: id.clone(),
                cents: 150,
                day: today(),
            },
        )
        .unwrap();
    drop(runner);
    let path = fixture.state.join("journal.jsonl");
    let mut text = std::fs::read_to_string(&path).unwrap();
    text.push_str("{\"event\":\"appro");
    std::fs::write(&path, text).unwrap();
    let runner = fixture.open();
    let item = &runner.journal.state.items[&id];
    assert_eq!((item.spent_cents, item.reserved_cents), (150, 0));
}

#[test]
fn one_runner_at_a_time_and_state_stays_outside_the_repository() {
    let fixture = Fixture::new("true");
    let _first = fixture.open();
    let agent = fixture.agent.to_string_lossy().into_owned();
    assert!(Runner::open(pack(), &fixture.repo, &fixture.state, &agent).is_err());
    let inside: &Path = &fixture.repo.join(".state");
    assert!(Runner::open(pack(), &fixture.repo, inside, &agent).is_err());
}

#[test]
fn nothing_is_rewritten_after_the_tests_have_passed() {
    let fixture = Fixture::new(&agent("echo fixed > app.txt", "echo untested > app.txt"));
    let mut pack = pack();
    let ship_stage = pack.stages.last_mut().unwrap();
    ship_stage.check = Check::ExitZero {
        command: "false".into(),
    };
    let agent = fixture.agent.to_string_lossy().into_owned();
    let mut runner = Runner::open(pack, &fixture.repo, &fixture.state, &agent).unwrap();
    let id = runner.add("Fix the app", BTreeMap::new()).unwrap();
    runner.drive(&id).unwrap();
    runner.approve(&id).unwrap();
    assert!(matches!(runner.drive(&id).unwrap(), Stop::Blocked(_)));
    let shipped = std::fs::read_to_string(runner.worktree(&id).join("app.txt")).unwrap();
    assert_eq!(shipped, "fixed\n");
    assert_eq!(runner.journal.state.items[&id].spent_cents, 20);
}

#[test]
fn work_that_misses_the_check_is_tried_again_and_leftovers_are_not_committed() {
    // The first triage writes no test. The first build leaves the check failing.
    let script = "case \"$p\" in
*'checks failed'*) echo fixed > app.txt ;;
*researcher*) if [ -e ../../seen ]; then echo 'echo junk > junk.log; grep -q fixed app.txt' > check_test.sh; else touch ../../seen; echo note > note.txt; fi ;;
*) echo wrong > app.txt ;;
esac";
    let fixture = Fixture::new(script);
    let (mut runner, id) = fixture.queued();
    assert!(matches!(runner.drive(&id).unwrap(), Stop::Blocked(_)));
    assert_eq!(runner.drive(&id).unwrap(), Stop::Asks(ship()));
    let files = git(&runner.worktree(&id), &["log", "--name-only", "--format="]).unwrap();
    assert!(!files.contains("junk.log"), "{files}");
}

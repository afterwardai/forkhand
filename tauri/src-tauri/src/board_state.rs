//! Mirroring tasks to a Vercel Board (`BoardState.swift`).

use std::{collections::HashMap, time::Instant};

use forkhand_core::{
    board_mirror::{BoardClient, BoardCommand, BoardConfig, BoardOp},
    tasks::{Hold, TaskBoard, TaskState},
};
use serde::Serialize;
use tokio::task::JoinHandle;

use crate::app::{App, Slice, State};

/// What happened to a task, to be told to the board.
#[derive(Debug, Clone)]
pub enum Mirror {
    Created { claimed: bool },
    Claimed,
    Blocked(String, Hold),
    Answered(String),
    Completed(String),
    Failed(String),
    Reopened,
    Cancelled { board_id: String },
}

#[derive(Default)]
pub struct BoardLink {
    pub config: BoardConfig,
    pub problems: Vec<String>,
    pub file_exists: bool,
    /// "Board General, writing as forkhand", once checked.
    pub identity: Option<String>,
    pub last_error: Option<String>,
    pub checking: bool,
    pub sent: usize,
    /// The last message on its way, which the next one waits for.
    queue: Option<JoinHandle<()>>,
    last_renew: HashMap<String, Instant>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BoardView<'a> {
    pub config: &'a BoardConfig,
    pub problems: &'a [String],
    pub file_exists: bool,
    pub identity: &'a Option<String>,
    pub last_error: &'a Option<String>,
    pub checking: bool,
    pub sent: usize,
}

impl BoardLink {
    pub fn view(&self) -> BoardView<'_> {
        BoardView {
            config: &self.config,
            problems: &self.problems,
            file_exists: self.file_exists,
            identity: &self.identity,
            last_error: &self.last_error,
            checking: self.checking,
            sent: self.sent,
        }
    }
}

fn hold_name(hold: Hold) -> String {
    serde_json::to_value(hold).ok().and_then(|v| v.as_str().map(str::to_string)).unwrap_or_default()
}

impl State {
    pub fn load_board_config(&mut self) {
        let Some(root) = self.factory_root() else { return };
        match std::fs::read_to_string(root.join(BoardConfig::PATH)) {
            Ok(text) => {
                let (config, problems) = BoardConfig::parse(&text);
                self.r.board.config = config;
                self.r.board.problems = problems;
                self.r.board.file_exists = true;
            }
            Err(_) => {
                self.r.board.config = BoardConfig::default();
                self.r.board.problems = Vec::new();
                self.r.board.file_exists = false;
            }
        }
        self.mark(Slice::Board);
    }

    pub fn save_board_config(&mut self, text: &str) -> Result<(), String> {
        self.save_factory_file(BoardConfig::PATH, text)?;
        self.load_board_config();
        if self.r.board.config.enabled {
            self.spawn(|app| async move { app.check_board().await });
        } else {
            self.r.board.identity = None;
            self.r.board.last_error = None;
        }
        Ok(())
    }

    /// Tells the board what happened to a task. One at a time, in order, and never in the way of local work: a failure is shown.
    pub fn mirror(&mut self, event: Mirror, task_id: &str) {
        if !self.r.board.config.enabled {
            return;
        }
        let Some(repo) = self.r.url() else { return };
        // The app's own timers aren't team business.
        if self.task(task_id).is_some_and(|t| t.job == "follow-up") {
            return;
        }
        let client = BoardClient::new(repo, self.r.board.config.clone());
        let repo_name = self.r.display_name();
        let previous = self.r.board.queue.take();
        let (epoch, id) = (self.epoch, task_id.to_string());
        let Some(app) = self.app() else { return };
        self.r.board.queue = Some(tokio::spawn(async move {
            if let Some(previous) = previous {
                let _ = previous.await;
            }
            app.send_to_board(client, epoch, id, event, repo_name).await;
        }));
    }
}

impl App {
    /// Asks the board who we are. Nothing is written.
    pub async fn check_board(&self) {
        let Some((epoch, repo)) = self.current() else { return };
        let config = self.with(|s| {
            s.r.board.checking = true;
            s.mark(Slice::Board);
            s.r.board.config.clone()
        });
        let outcome = match BoardClient::cli_status(&repo.url).await {
            Some(missing) => Err(missing.to_string()),
            None => BoardClient::new(&repo.url, config).run(&BoardOp::Whoami).await.map_err(|f| f.message),
        };
        self.with_repo(epoch, |s| {
            s.r.board.checking = false;
            match outcome {
                Ok(out) => {
                    s.r.board.identity = Some(BoardCommand::identity(&out).unwrap_or_else(|| "Connected".into()));
                    s.r.board.last_error = None;
                }
                Err(message) => {
                    s.r.board.identity = None;
                    s.r.board.last_error = Some(message);
                }
            }
            s.mark(Slice::Board);
        });
    }

    /// "Check the connection" in the setup sheet: asks with what is in the form, then goes back to what is saved. Nothing is written.
    pub async fn check_board_form(&self, text: &str) {
        self.with(|s| s.r.board.config = BoardConfig::parse(text).0);
        self.check_board().await;
        self.with(|s| s.load_board_config());
    }

    async fn board_send(&self, client: &BoardClient, epoch: u64, op: BoardOp) -> Option<String> {
        let result = client.run(&op).await;
        self.with_repo(epoch, |s| {
            s.mark(Slice::Board);
            match result {
                Ok(out) => {
                    s.r.board.sent += 1;
                    s.r.board.last_error = None;
                    Some(out)
                }
                Err(f) => {
                    s.r.board.last_error = Some(f.message);
                    None
                }
            }
        })
        .flatten()
    }

    fn renewed(&self, epoch: u64, task_id: &str, held: bool) {
        self.with_repo(epoch, |s| {
            if held {
                s.r.board.last_renew.insert(task_id.to_string(), Instant::now());
            } else {
                s.r.board.last_renew.remove(task_id);
            }
        });
    }

    async fn send_to_board(&self, client: BoardClient, epoch: u64, id: String, event: Mirror, repo_name: String) {
        match event {
            Mirror::Created { claimed } => {
                let op = self.read(|s| {
                    let t = s.task(&id).filter(|t| s.epoch == epoch && t.board_id.is_none())?;
                    let needs = t.needs.iter().filter_map(|n| s.task(n).and_then(|t| t.board_id.clone())).collect();
                    Some(BoardOp::Create {
                        key: t.id.clone(),
                        text: BoardCommand::text(t),
                        labels: BoardCommand::labels(t, &repo_name),
                        needs,
                        claim: claimed,
                    })
                });
                let Some(op) = op else { return };
                if let Some(remote) = self.board_send(&client, epoch, op).await.and_then(|out| BoardCommand::task_id(&out)) {
                    self.with_repo(epoch, |s| {
                        TaskBoard::change(&id, &mut s.r.tasks, |t| t.board_id = Some(remote));
                        s.save_tasks();
                    });
                    if claimed {
                        self.renewed(epoch, &id, true);
                    }
                }
            }
            Mirror::Cancelled { board_id } => {
                self.board_send(&client, epoch, BoardOp::Cancel { id: board_id, reason: "Removed in forkhand.".into() }).await;
            }
            event => {
                let Some(remote) = self.read(|s| s.task(&id).filter(|_| s.epoch == epoch).and_then(|t| t.board_id.clone())) else { return };
                match event {
                    Mirror::Claimed => {
                        if self.board_send(&client, epoch, BoardOp::Claim(remote)).await.is_some() {
                            self.renewed(epoch, &id, true);
                        }
                    }
                    Mirror::Blocked(question, hold) => {
                        // The question, where people read; then the hold, so the board lists it as waiting.
                        self.board_send(&client, epoch, BoardOp::Reply { id: remote.clone(), text: question.clone() }).await;
                        self.board_send(&client, epoch, BoardOp::Block { id: remote, question, kind: hold_name(hold) }).await;
                        self.renewed(epoch, &id, false);
                    }
                    Mirror::Answered(text) => {
                        self.board_send(&client, epoch, BoardOp::Reply { id: remote.clone(), text }).await;
                        self.board_send(&client, epoch, BoardOp::Unblock(remote)).await;
                    }
                    Mirror::Completed(result) => {
                        self.board_send(&client, epoch, BoardOp::Complete { id: remote, result }).await;
                        self.renewed(epoch, &id, false);
                    }
                    Mirror::Failed(reason) => {
                        self.board_send(&client, epoch, BoardOp::Fail { id: remote, reason }).await;
                        self.renewed(epoch, &id, false);
                    }
                    Mirror::Reopened => {
                        self.board_send(&client, epoch, BoardOp::Reopen(remote)).await;
                    }
                    Mirror::Created { .. } | Mirror::Cancelled { .. } => {}
                }
            }
        }
    }

    /// A claim on the board is a lease of a few minutes. While a task runs here, keep it, or the board hands it to someone else.
    pub async fn renew_board_leases(&self) {
        let Some((epoch, repo)) = self.current() else { return };
        let (config, due) = self.with(|s| {
            if !s.r.board.config.enabled {
                return (None, Vec::new());
            }
            let due: Vec<(String, String)> = s
                .r
                .tasks
                .iter()
                .filter(|t| t.state == TaskState::Claimed)
                .filter(|t| s.r.board.last_renew.get(&t.id).is_none_or(|at| at.elapsed().as_secs() > 150))
                .filter_map(|t| t.board_id.clone().map(|remote| (t.id.clone(), remote)))
                .collect();
            for (id, _) in &due {
                s.r.board.last_renew.insert(id.clone(), Instant::now());
            }
            (Some(s.r.board.config.clone()), due)
        });
        let Some(config) = config else { return };
        let client = BoardClient::new(&repo.url, config);
        for (_, remote) in due {
            if let Err(f) = client.run(&BoardOp::Renew(remote)).await {
                self.with_repo(epoch, |s| {
                    s.r.board.last_error = Some(f.message);
                    s.mark(Slice::Board);
                });
            }
        }
    }
}

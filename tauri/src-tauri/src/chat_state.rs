//! Talking to an agent about a pull request or about a job's result, and posting reviews (`ChatState.swift`).

use std::{path::PathBuf, sync::Arc};

use forkhand_core::{
    agent_choice::AgentChoice,
    chat::{ChatMessage, ChatPrompts, ChatStore, ChatThread, LiveReply, Role, Subject},
    github_client::GitHubClient,
    jobs::{JobContext, JobKind, JobOutput, JobRunner, Post, RunOptions},
    process::CancelToken,
    review_inline::InlineDraft,
    review_post::Event,
};
use serde::Serialize;

use crate::{
    app::{App, Slice, State, ToastKind},
    app_state::{first_line, pr_number},
};

/// What has been put on GitHub for a pull request from this app.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum PostKind {
    Preview,
    Comment,
    Description,
    Review,
    Push,
}

impl PostKind {
    pub const ALL: [PostKind; 5] = [Self::Preview, Self::Comment, Self::Description, Self::Review, Self::Push];

    pub fn raw(self) -> &'static str {
        match self {
            Self::Preview => "preview",
            Self::Comment => "comment",
            Self::Description => "description",
            Self::Review => "review",
            Self::Push => "push",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Posted {
    pub kind: PostKind,
    pub url: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ChatView {
    pub thread: ChatThread,
    pub busy: Option<String>,
    pub live: Option<LiveReply>,
    pub agent: Option<AgentChoice>,
}

impl State {
    pub fn load_chats(&mut self) {
        if self.r.chats_loaded {
            return;
        }
        let Some(root) = self.r.root() else { return };
        self.r.chats_loaded = true;
        self.r.chats = ChatStore::load(&self.paths.chats_file(&root)).into_iter().collect();
        self.mark(Slice::Runs);
    }

    fn save_chats(&mut self) {
        if let Some(root) = self.r.root() {
            ChatStore::save(&self.r.chats.clone().into_iter().collect(), &self.paths.chats_file(&root));
        }
        // Chats count against the day's budget.
        self.mark(Slice::Runs);
    }

    fn thread(&self, key: &str) -> ChatThread {
        self.r.chats.get(key).cloned().unwrap_or_else(|| ChatThread { key: key.to_string(), messages: Vec::new() })
    }

    pub fn chat_view(&self, key: &str) -> ChatView {
        ChatView {
            thread: self.thread(key),
            busy: self.chat_busy.get(key).cloned(),
            live: self.chat_live.get(key).cloned(),
            agent: self.r.chat_agents.get(key).cloned(),
        }
    }

    pub fn clear_chat(&mut self, key: &str) {
        self.r.chats.remove(key);
        self.save_chats();
        self.chat_changed(key);
    }

    /// Changes a thread by hand: not while a reply is being written to it.
    fn change_thread(&mut self, key: &str, change: impl FnOnce(&mut Vec<ChatMessage>)) {
        if self.chat_busy.contains_key(key) {
            return;
        }
        self.load_chats();
        let mut thread = self.thread(key);
        change(&mut thread.messages);
        self.r.chats.insert(key.to_string(), thread);
        self.save_chats();
        self.chat_changed(key);
    }

    /// Takes a message and everything after it out of the thread.
    pub fn edit_chat(&mut self, key: &str, id: &str) {
        self.change_thread(key, |messages| {
            if let Some(i) = messages.iter().position(|m| m.id == id) {
                messages.truncate(i);
            }
        });
    }

    /// Removes a message you sent, and the reply to it.
    pub fn remove_chat_message(&mut self, key: &str, id: &str) {
        self.change_thread(key, |messages| {
            let Some(i) = messages.iter().position(|m| m.id == id) else { return };
            let replied = messages.get(i + 1).is_some_and(|m| m.role == Role::Assistant);
            messages.drain(i..=i + usize::from(replied));
        });
    }

    /// The reply and its question are removed first, so the thread doesn't repeat itself.
    pub fn drop_chat_reply(&mut self, key: &str, id: &str, question: &str) {
        self.change_thread(key, |messages| {
            messages.retain(|m| m.id != id);
            if messages.last().is_some_and(|m| m.role == Role::User && m.text == question) {
                messages.pop();
            }
        });
    }

    pub fn retry_chat(&mut self, key: &str, id: &str, subject: Subject, pr_number: Option<i64>, question: &str, agent: Option<AgentChoice>) {
        self.drop_chat_reply(key, id, question);
        self.send_chat(key, subject, pr_number, question, agent);
    }

    pub fn note_chat(&mut self, key: &str, text: &str) {
        let text = text.trim();
        if !text.is_empty() {
            self.change_thread(key, |messages| messages.push(ChatMessage::new(Role::User, text.to_string())));
        }
    }

    pub fn set_chat_agent(&mut self, key: &str, agent: Option<AgentChoice>) {
        match agent {
            Some(a) => self.r.chat_agents.insert(key.to_string(), a),
            None => self.r.chat_agents.remove(key),
        };
        self.chat_changed(key);
    }

    /// Stops the reply being written.
    pub fn stop_chat(&mut self, key: &str) {
        if let Some(t) = self.chat_tasks.get(key) {
            t.cancel();
        }
    }

    /// Sends a question. The reply arrives when the agent finishes; until then the chat says what it is doing.
    pub fn send_chat(&mut self, key: &str, subject: Subject, pr_number: Option<i64>, question: &str, agent: Option<AgentChoice>) {
        let q = question.trim().to_string();
        let Some(repo) = self.r.url() else { return };
        if q.is_empty() || self.chat_busy.contains_key(key) {
            return;
        }
        let choice = self.r.chat_agents.get(key).cloned().or(agent);
        let provider = self.provider_for(choice.as_ref());
        if !provider.ready() {
            self.toast(ToastKind::Warning, "Add an API key first", "This model's account needs one in Settings.".to_string());
            return;
        }
        if self.spent_today() >= self.r.factory.daily_usd {
            self.toast(ToastKind::Warning, "Today's budget is spent", "Raise daily_usd in .factory/budgets.yml to keep chatting.".to_string());
            return;
        }
        self.load_chats();
        let mut thread = self.thread(key);
        let history = thread.messages.clone();
        // A question left unanswered (the app was quit mid-reply) is asked again, not written twice.
        if !thread.messages.last().is_some_and(|m| m.role == Role::User && m.text == q) {
            thread.messages.push(ChatMessage::new(Role::User, q.clone()));
        }
        self.r.chats.insert(key.to_string(), thread);
        self.chat_busy.insert(key.to_string(), "Thinking…".into());
        self.chat_live.insert(key.to_string(), LiveReply::default());
        self.save_chats();
        self.chat_changed(key);
        let budget = if self.r.factory_has_budgets { self.r.factory.per_run_usd / 2.0 } else { self.settings.float("agentScanBudget", 0.75) }.max(0.25);
        let cancel = CancelToken::new();
        self.chat_tasks.insert(key.to_string(), cancel.clone());
        let work = ChatWork {
            key: key.to_string(),
            repo,
            name: self.r.display_name(),
            subject,
            pr_number,
            question: q,
            history,
            epoch: self.epoch,
            chats_file: self.r.root().map(|r| self.paths.chats_file(&r)),
        };
        self.spawn(move |app| async move {
            let mut options = RunOptions::new(budget);
            options.cancel = Some(cancel.clone());
            let answer = tokio::select! {
                _ = cancel.cancelled() => Err("You stopped this reply.".to_string()),
                a = app.answer(&work, &provider, options) => a,
            };
            let answer = if cancel.is_cancelled() { Err("You stopped this reply.".to_string()) } else { answer };
            app.with(|s| s.finish_chat(&work, answer));
        });
    }

    fn finish_chat(&mut self, work: &ChatWork, answer: Result<ChatMessage, String>) {
        let key = work.key.as_str();
        self.chat_live.remove(key);
        self.chat_busy.remove(key);
        self.chat_tasks.remove(key);
        let reply = match answer {
            Ok(m) => m,
            Err(message) => {
                let mut m = ChatMessage::new(Role::Assistant, first_line(&message, "The agent didn't answer."));
                m.is_error = true;
                m
            }
        };
        if self.epoch == work.epoch {
            let mut thread = self.thread(key);
            thread.messages.push(reply);
            self.r.chats.insert(key.to_string(), thread);
            self.save_chats();
            self.chat_changed(key);
        } else if let Some(file) = &work.chats_file {
            // Another repository is open now: the reply still lands in the one it was asked in.
            let mut chats = ChatStore::load(file);
            if let Some(thread) = chats.get_mut(key) {
                thread.messages.push(reply);
                ChatStore::save(&chats, file);
            }
        }
    }

    // MARK: What has been posted

    /// Where a post is on GitHub. Previews posted by older versions recorded the image's address, which isn't the comment.
    pub fn post_link(&self, post: &Post, number: Option<i64>) -> Option<String> {
        let pr = || number.and_then(|n| self.r.pr_url(n));
        if post.kind == "preview" && !post.url.as_deref().unwrap_or("").contains("#issuecomment") {
            return pr();
        }
        post.url.clone().or_else(pr)
    }

    /// Everything this app has posted to a pull request, each with where the latest of its kind is.
    pub fn posted(&self, number: i64) -> Vec<Posted> {
        let mut posts: Vec<&Post> = self.r.job_runs.iter().filter(|r| r.pr_number == Some(number)).flat_map(|r| &r.posts).collect();
        posts.sort_by(|a, b| b.at.cmp(&a.at));
        let reviewed = self.r.agent_verdicts.get(&number).is_some_and(|v| v.posted_at.is_some());
        PostKind::ALL
            .into_iter()
            .filter(|k| posts.iter().any(|p| p.kind == k.raw()) || (*k == PostKind::Review && reviewed))
            .map(|kind| Posted {
                kind,
                url: posts
                    .iter()
                    .filter(|p| p.kind == kind.raw())
                    .find_map(|p| self.post_link(p, Some(number)))
                    .or_else(|| self.r.pr_url(number)),
            })
            .collect()
    }

    /// Replaces a finished job's result with an agent's revised version of it.
    pub fn use_as_result(&mut self, run_id: &str, text: String) {
        self.update_run(run_id, |r| r.output = Some(text));
        self.toast(ToastKind::Success, "Result updated", "The job now shows the revised version.".to_string());
    }
}

struct ChatWork {
    key: String,
    repo: PathBuf,
    name: String,
    subject: Subject,
    pr_number: Option<i64>,
    question: String,
    history: Vec<ChatMessage>,
    epoch: u64,
    chats_file: Option<PathBuf>,
}

impl App {
    async fn answer(
        self: &Arc<Self>,
        work: &ChatWork,
        provider: &forkhand_core::agent_scan::ScanProvider,
        options: RunOptions,
    ) -> Result<ChatMessage, String> {
        let mut ctx = JobContext::default();
        let pr = self.read(|s| work.pr_number.and_then(|n| s.r.pull_request(n).cloned()));
        if let Some(pr) = pr {
            ctx = match self.read(|s| s.r.chat_contexts.get(&pr.number).cloned()) {
                Some(c) => c,
                None => {
                    let c = GitHubClient::new(&work.repo).job_context(pr.number).await.map_err(|e| e.to_string())?;
                    self.with_repo(work.epoch, |s| s.r.chat_contexts.insert(pr.number, c.clone()));
                    c
                }
            };
            (ctx.risk_summary, ctx.conflict_summary) = self.read(|s| (s.risk_summary(pr.number), s.conflict_summary(pr.number)));
            ctx.status = self.status_brief(&pr).await;
        }
        ctx.repo_name = work.name.clone();
        let prompt = ChatPrompts::prompt(&work.subject, &ctx, &work.history, &work.question);
        let app = Arc::downgrade(self);
        let key = work.key.clone();
        // Everything is passed on as it happens: thinking, each tool call, and the words of the answer as they are written.
        let result = JobRunner::run(&prompt, JobKind::Custom, &work.repo, provider, options, move |e| {
            let Some(app) = app.upgrade() else { return };
            app.with(|s| {
                if !s.chat_busy.contains_key(&key) {
                    return;
                }
                let live = s.chat_live.entry(key.clone()).or_default();
                live.take(&e, true);
                let status = live.status();
                s.chat_busy.insert(key.clone(), status.clone());
                let payload = serde_json::json!({ "key": key, "busy": status, "live": s.chat_live.get(&key) });
                s.emit("chat-live", payload);
            });
        })
        .await
        .map_err(|e| e.to_string())?;
        self.with(|s| s.agent_spend += result.cost.unwrap_or(0.0));
        let mut message = ChatMessage::new(Role::Assistant, JobOutput::markdown(&result.text));
        message.cost_usd = result.cost;
        message.model = result.model;
        // Compared with the words as the model wrote them, not the Markdown made from them.
        message.steps = self.read(|s| s.chat_live.get(&work.key).map(|l| l.kept(&result.text)));
        Ok(message)
    }

    /// Posts a review with its findings on the lines they are about. If GitHub refuses a line, the review is posted without them
    /// and the comments are listed in its text, so nothing is lost.
    pub async fn post_review_with_comments(&self, run_id: &str, body: &str, event: Event, comments: Vec<InlineDraft>) -> Option<String> {
        let (epoch, repo) = self.current()?;
        let n = self.with(|s| {
            let n = s.r.job_run(run_id)?.pr_number?;
            if !s.r.job_posting.insert(run_id.to_string()) {
                return None;
            }
            s.mark(Slice::Runs);
            Some(n)
        })?;
        let outcome = match self.ensure_slug().await {
            None => Err("This repository has no GitHub remote.".to_string()),
            Some(slug) => {
                let gh = GitHubClient::new(&repo.url);
                match gh.post_review_with_comments(n, &slug, body, event, &comments).await {
                    Ok(link) => Ok((link, false)),
                    Err(e) => {
                        let message = e.to_string();
                        let lower = message.to_lowercase();
                        let line_problem = message.contains("422") || lower.contains("could not be resolved") || lower.contains("line");
                        if comments.is_empty() || !line_problem {
                            Err(first_line(&message, "GitHub refused the review."))
                        } else {
                            let listed: Vec<String> =
                                comments.iter().map(|c| format!("- `{}:{}` {}", c.path, c.line, c.body.replace('\n', " "))).collect();
                            let whole = format!("{body}\n\n**Comments that couldn't be placed on a line**\n{}", listed.join("\n"));
                            gh.post_review_with_comments(n, &slug, &whole, event, &[])
                                .await
                                .map(|link| (link, true))
                                .map_err(|e| first_line(&e.to_string(), "GitHub refused the review."))
                        }
                    }
                }
            }
        };
        self.with_repo(epoch, |s| {
            s.r.job_posting.remove(run_id);
            s.mark(Slice::Runs);
            match outcome {
                Ok((link, without_lines)) => {
                    let url = link.or_else(|| s.r.pr_url(n));
                    s.record_post(run_id, "review", url);
                    if without_lines {
                        s.toast(
                            ToastKind::Warning,
                            "Review posted without line comments",
                            "GitHub couldn't place them, so they are in the review text.".to_string(),
                        );
                    } else {
                        let detail = if comments.is_empty() {
                            format!("On {}.", pr_number(n))
                        } else {
                            format!("With {} comment{} on the lines they are about.", comments.len(), if comments.len() == 1 { "" } else { "s" })
                        };
                        s.toast(ToastKind::Success, "Review posted", detail);
                    }
                    None
                }
                Err(e) => Some(e),
            }
        })
        .flatten()
    }
}

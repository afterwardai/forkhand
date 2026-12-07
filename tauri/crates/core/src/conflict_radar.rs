//! Port of `ConflictRadar.swift`: which open pull requests are likely to conflict, a deterministic layout for the canvas, and
//! the real merge.

use std::cmp::Reverse;
use std::collections::{BTreeMap, HashMap, HashSet};

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

use crate::activity::GeneratedFiles;
use crate::git_repository::GitRepository;
use crate::jobs::prefix;
use crate::pr_detail::PRFileStat;
use crate::process::{CaptureOptions, Shell};
use crate::pull_request::PullRequest;
use crate::risk::{RiskCategory, RiskRanker};

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SharedFile {
    pub path: String,
    pub churn_a: i64,
    pub churn_b: i64,
    /// Lockfiles and the like: they conflict on rebase, not in review.
    pub generated: bool,
}

impl SharedFile {
    /// How much of the smaller change is at stake.
    pub fn weight(&self) -> i64 {
        self.churn_a.min(self.churn_b)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ConflictSeverity {
    Low,
    Medium,
    High,
}

impl ConflictSeverity {
    pub fn title(self) -> &'static str {
        match self {
            Self::Low => "Low",
            Self::Medium => "Medium",
            Self::High => "High",
        }
    }
}

/// Two open pull requests that change some of the same files. This is a prediction from file lists, not a merge:
/// two PRs can touch one file in different places and merge cleanly. `mergeConflicts` runs the real merge.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PRConflict {
    /// The lower number.
    pub a: i64,
    pub b: i64,
    /// Heaviest first.
    pub files: Vec<SharedFile>,
    pub severity: ConflictSeverity,
}

impl PRConflict {
    pub fn id(&self) -> String {
        format!("{}-{}", self.a, self.b)
    }
    pub fn real_files(&self) -> impl Iterator<Item = &SharedFile> {
        self.files.iter().filter(|f| !f.generated)
    }
    pub fn weight(&self) -> i64 {
        self.real_files().map(SharedFile::weight).sum()
    }
    pub fn other(&self, than: i64) -> i64 {
        if than == self.a {
            self.b
        } else {
            self.a
        }
    }
    pub fn involves(&self, n: i64) -> bool {
        self.a == n || self.b == n
    }
}

pub struct ConflictRadar;

impl ConflictRadar {
    /// `files` maps a PR number to its changed files. PRs without a file list are skipped, never assumed clean.
    /// A PR and the PRs it is stacked on (directly or further down) overlap by design, so those pairs are left out.
    pub fn compute(prs: &[PullRequest], files: &HashMap<i64, Vec<PRFileStat>>) -> Vec<PRConflict> {
        let mut known: Vec<i64> = prs.iter().map(|p| p.number).filter(|n| files.contains_key(n)).collect();
        known.sort_unstable();
        let lineage = Self::ancestors(prs);
        let stacked = |x: i64, y: i64| lineage.get(&x).is_some_and(|s| s.contains(&y));

        // path -> [(pr, churn)] so only PRs that share a file are ever compared.
        let mut by_path: BTreeMap<&str, Vec<(i64, i64)>> = BTreeMap::new();
        for n in known {
            for f in &files[&n] {
                by_path.entry(&f.path).or_default().push((n, f.additions + f.deletions));
            }
        }
        let mut shared: BTreeMap<(i64, i64), Vec<SharedFile>> = BTreeMap::new();
        for (path, owners) in by_path.into_iter().filter(|(_, o)| o.len() > 1) {
            let generated = GeneratedFiles::is_generated(path);
            for (i, first) in owners.iter().enumerate() {
                for second in &owners[i + 1..] {
                    let (x, y) = if first.0 < second.0 { (first, second) } else { (second, first) };
                    if stacked(x.0, y.0) || stacked(y.0, x.0) {
                        continue;
                    }
                    let file = SharedFile { path: path.to_string(), churn_a: x.1, churn_b: y.1, generated };
                    shared.entry((x.0, y.0)).or_default().push(file);
                }
            }
        }
        let mut out: Vec<PRConflict> = shared
            .into_iter()
            .map(|((a, b), mut files)| {
                files.sort_by(|p, q| (p.generated, Reverse(p.weight()), &p.path).cmp(&(q.generated, Reverse(q.weight()), &q.path)));
                let severity = Self::severity(&files);
                PRConflict { a, b, files, severity }
            })
            .collect();
        out.sort_by_key(|c| (Reverse(c.severity), Reverse(c.weight()), c.a));
        out
    }

    pub(crate) fn severity(files: &[SharedFile]) -> ConflictSeverity {
        let real: Vec<&SharedFile> = files.iter().filter(|f| !f.generated).collect();
        // Only lockfiles: annoying, not dangerous.
        if real.is_empty() {
            return ConflictSeverity::Low;
        }
        let weight: i64 = real.iter().map(|f| f.weight()).sum();
        let critical = real.iter().any(|f| {
            RiskRanker::rank([(f.path.as_str(), f.churn_a, 0)])
                .first()
                .is_some_and(|r| matches!(r.category, RiskCategory::Migration | RiskCategory::Security))
        });
        if critical || real.len() >= 4 || weight >= 200 {
            ConflictSeverity::High
        } else if real.len() >= 2 || weight >= 30 {
            ConflictSeverity::Medium
        } else {
            ConflictSeverity::Low
        }
    }

    /// For each PR, the PRs it is stacked on, directly or not.
    pub(crate) fn ancestors(prs: &[PullRequest]) -> HashMap<i64, HashSet<i64>> {
        let mut sorted: Vec<&PullRequest> = prs.iter().collect();
        sorted.sort_by_key(|p| p.number);
        let mut by_head: HashMap<&str, i64> = HashMap::new();
        for pr in sorted {
            by_head.entry(&pr.head).or_insert(pr.number);
        }
        let parent: HashMap<i64, i64> = prs
            .iter()
            .filter_map(|pr| by_head.get(pr.base.as_str()).filter(|p| **p != pr.number).map(|p| (pr.number, *p)))
            .collect();
        prs.iter()
            .map(|pr| {
                let mut seen = HashSet::new();
                let mut current = pr.number;
                while let Some(p) = parent.get(&current) {
                    if !seen.insert(*p) {
                        break;
                    }
                    current = *p;
                }
                (pr.number, seen)
            })
            .collect()
    }
}

// Layout for the canvas

#[derive(Debug, Clone, Copy, Default, PartialEq, Serialize, Deserialize)]
pub struct Vec2 {
    pub x: f64,
    pub y: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum EdgeKind {
    Stack,
    Conflict,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GraphEdge {
    pub a: i64,
    pub b: i64,
    pub kind: EdgeKind,
    /// 0...1
    pub strength: f64,
}

/// Places nodes with a small force simulation: every pair repels, every edge pulls (stack edges harder), and a weak pull to the
/// middle keeps components together. It is deterministic (no randomness), so the same PRs always land in the same places.
pub struct ConflictLayout;

impl ConflictLayout {
    /// The Swift default for `iterations` is 320.
    pub fn layout(nodes: &[i64], edges: &[GraphEdge], iterations: usize) -> BTreeMap<i64, Vec2> {
        let mut ids = nodes.to_vec();
        ids.sort_unstable();
        let n = ids.len();
        if n < 2 {
            return ids.into_iter().map(|id| (id, Vec2 { x: 0.5, y: 0.5 })).collect();
        }
        let index: HashMap<i64, usize> = ids.iter().enumerate().map(|(i, id)| (*id, i)).collect();
        // Start on a spiral so no two nodes begin on top of each other.
        let mut pos: Vec<Vec2> = (0..n)
            .map(|i| {
                let (a, r) = (i as f64 * 2.39996, 0.08 + 0.4 * (i as f64 / n as f64).sqrt());
                Vec2 { x: 0.5 + r * a.cos(), y: 0.5 + r * a.sin() }
            })
            .collect();
        let k = (1.0 / n as f64).sqrt() * 0.9; // ideal distance
        let mut temp: f64 = 0.12;
        for _ in 0..iterations {
            let mut disp = vec![Vec2::default(); n];
            for i in 0..n {
                for j in i + 1..n {
                    let (mut dx, mut dy) = (pos[i].x - pos[j].x, pos[i].y - pos[j].y);
                    let mut d = (dx * dx + dy * dy).sqrt();
                    if d < 1e-4 {
                        dx = 1e-3 * (i as f64 - j as f64);
                        dy = 1e-3;
                        d = 1e-3;
                    }
                    let f = (k * k) / d;
                    disp[i].x += dx / d * f;
                    disp[i].y += dy / d * f;
                    disp[j].x -= dx / d * f;
                    disp[j].y -= dy / d * f;
                }
            }
            for e in edges {
                let (Some(&i), Some(&j)) = (index.get(&e.a), index.get(&e.b)) else { continue };
                let (dx, dy) = (pos[i].x - pos[j].x, pos[i].y - pos[j].y);
                let d = (dx * dx + dy * dy).sqrt().max(1e-4);
                let pull = if e.kind == EdgeKind::Stack { 2.2 } else { 0.6 + 1.6 * e.strength };
                let f = (d * d) / k * pull;
                disp[i].x -= dx / d * f;
                disp[i].y -= dy / d * f;
                disp[j].x += dx / d * f;
                disp[j].y += dy / d * f;
            }
            for (p, v) in pos.iter_mut().zip(&mut disp) {
                v.x += (0.5 - p.x) * 0.35 * k;
                v.y += (0.5 - p.y) * 0.35 * k;
                let d = (v.x * v.x + v.y * v.y).sqrt().max(1e-9);
                let step = d.min(temp);
                p.x += v.x / d * step;
                p.y += v.y / d * step;
            }
            temp = (temp * 0.985).max(0.002);
        }
        // Scale into the unit square, keeping the aspect ratio.
        let min_x = pos.iter().map(|p| p.x).fold(f64::INFINITY, f64::min);
        let max_x = pos.iter().map(|p| p.x).fold(f64::NEG_INFINITY, f64::max);
        let min_y = pos.iter().map(|p| p.y).fold(f64::INFINITY, f64::min);
        let max_y = pos.iter().map(|p| p.y).fold(f64::NEG_INFINITY, f64::max);
        let span = (max_x - min_x).max(max_y - min_y).max(1e-6);
        let (off_x, off_y) = ((1.0 - (max_x - min_x) / span) / 2.0, (1.0 - (max_y - min_y) / span) / 2.0);
        ids.into_iter()
            .zip(pos)
            .map(|(id, p)| (id, Vec2 { x: (p.x - min_x) / span + off_x, y: (p.y - min_y) / span + off_y }))
            .collect()
    }
}

// The real merge

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", tag = "outcome", content = "value")]
pub enum Outcome {
    Clean,
    Conflicts(Vec<String>),
    CouldNotCheck(String),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ConflictCheck {
    pub outcome: Outcome,
    pub checked_at: DateTime<Utc>,
}

impl GitRepository {
    /// Merges two refs in memory with `git merge-tree` (nothing is checked out or changed) and reports the conflicted paths.
    pub async fn merge_conflicts(&self, a: &str, b: &str) -> Outcome {
        // Exit 0 is a clean merge and exit 1 is a conflict (the paths are on stdout), so the output is needed either way.
        let args = ["merge-tree", "--write-tree", "--name-only", "--no-messages", a, b];
        let out = Shell::capture("git", &args, &self.url, CaptureOptions::timeout(60)).await;
        if out.timed_out {
            return Outcome::CouldNotCheck("git took too long".into());
        }
        let short = |s: &str| prefix(s.trim(), 160).to_string();
        match out.status {
            0 => Outcome::Clean,
            1 => {
                // A real conflict starts with the result tree's id; a bad ref also exits 1, with its complaint on stderr.
                let first = out.stdout.split('\n').find(|l| !l.is_empty()).unwrap_or("");
                if first.len() >= 40 && first.chars().all(|c| c.is_ascii_hexdigit()) {
                    Outcome::Conflicts(Self::parse_conflicted_paths(&out.stdout))
                } else {
                    Outcome::CouldNotCheck(short(if out.stderr.is_empty() { &out.stdout } else { &out.stderr }))
                }
            }
            _ => Outcome::CouldNotCheck(short(&out.stderr)),
        }
    }

    /// `--name-only` prints the result tree id, then one conflicted path per line, then a blank line and messages.
    pub(crate) fn parse_conflicted_paths(text: &str) -> Vec<String> {
        let mut seen = HashSet::new();
        text.split('\n')
            .skip(1)
            .map(|l| l.trim_end_matches('\r'))
            .take_while(|l| !l.is_empty())
            .filter(|l| seen.insert(*l))
            .map(String::from)
            .collect()
    }

    /// A ref for a PR's head: the remote-tracking branch when there is one, otherwise the PR ref fetched into
    /// `refs/forkhand/pr/N`.
    pub async fn ensure_pr_ref(&self, number: i64, head: &str) -> Option<String> {
        let remote = format!("refs/remotes/origin/{head}");
        if self.git(&["rev-parse", "--verify", "--quiet", &remote]).await.is_ok() {
            return Some(remote);
        }
        let local = format!("refs/forkhand/pr/{number}");
        let spec = format!("+pull/{number}/head:{local}");
        self.git(&["fetch", "--quiet", "origin", &spec]).await.is_ok().then_some(local)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pr(n: i64, head: &str, base: &str) -> PullRequest {
        PullRequest::new(n, format!("t{n}"), head, base, "a")
    }

    fn f(path: &str, additions: i64, deletions: i64) -> PRFileStat {
        PRFileStat { path: path.into(), additions, deletions }
    }

    #[test]
    fn prs_that_share_files_are_flagged() {
        let prs = [pr(1, "a", "main"), pr(2, "b", "main"), pr(3, "c", "main")];
        let files = HashMap::from([
            (1, vec![f("rs/x.rs", 40, 0), f("rs/y.rs", 5, 0)]),
            (2, vec![f("rs/x.rs", 10, 10)]),
            (3, vec![f("web/z.ts", 9, 0)]),
        ]);
        let r = ConflictRadar::compute(&prs, &files);
        assert_eq!(r.len(), 1);
        assert_eq!(r[0].id(), "1-2");
        assert_eq!(r[0].files.iter().map(|f| f.path.as_str()).collect::<Vec<_>>(), ["rs/x.rs"]);
        assert_eq!(r[0].files[0].weight(), 20); // the smaller of 40 and 20
        assert_eq!(r[0].severity, ConflictSeverity::Low);
        assert_eq!(r[0].other(1), 2);
        assert!(r[0].involves(2) && !r[0].involves(3));
    }

    #[test]
    fn a_pr_and_the_prs_it_is_stacked_on_are_not_compared() {
        let prs = [pr(1, "a", "main"), pr(2, "b", "a"), pr(3, "c", "b"), pr(4, "d", "a")];
        let files = (1..=4).map(|n| (n, vec![f("rs/x.rs", 50, 0)])).collect();
        let r = ConflictRadar::compute(&prs, &files);
        // 1-2, 1-3, 2-3 are lineage; 4 and 2 are siblings on the same parent, and 4 and 3 are unrelated branches of it.
        let ids: HashSet<String> = r.iter().map(PRConflict::id).collect();
        assert_eq!(ids, HashSet::from(["2-4".to_string(), "3-4".to_string()]));
    }

    #[test]
    fn severity_follows_what_is_shared_and_how_much() {
        let sf = |p: &str, w, generated| SharedFile { path: p.into(), churn_a: w, churn_b: w, generated };
        let sev = |files: &[SharedFile]| ConflictRadar::severity(files);
        assert_eq!(sev(&[sf("Cargo.lock", 900, true)]), ConflictSeverity::Low); // lockfile only
        assert_eq!(sev(&[sf("rs/a.rs", 5, false)]), ConflictSeverity::Low);
        assert_eq!(sev(&[sf("rs/a.rs", 40, false)]), ConflictSeverity::Medium);
        assert_eq!(sev(&[sf("rs/a.rs", 5, false), sf("rs/b.rs", 5, false)]), ConflictSeverity::Medium);
        assert_eq!(sev(&[sf("rs/a.rs", 250, false)]), ConflictSeverity::High);
        let four: Vec<SharedFile> = (0..4).map(|i| sf(&format!("rs/f{i}.rs"), 3, false)).collect();
        assert_eq!(sev(&four), ConflictSeverity::High);
        // a migration is always serious
        assert_eq!(sev(&[sf("db/migrations/0042.sql", 2, false)]), ConflictSeverity::High);
    }

    #[test]
    fn prs_without_a_file_list_are_skipped_not_assumed_clean() {
        let files = HashMap::from([(1, vec![f("x", 9, 0)])]);
        assert!(ConflictRadar::compute(&[pr(1, "a", "main"), pr(2, "b", "main")], &files).is_empty());
    }

    #[test]
    fn layout_is_deterministic_bounded_and_keeps_stacks_together() {
        let nodes: Vec<i64> = (1..=12).collect();
        // a stack of five
        let mut edges: Vec<GraphEdge> =
            (1..5).map(|i| GraphEdge { a: i, b: i + 1, kind: EdgeKind::Stack, strength: 1.0 }).collect();
        edges.push(GraphEdge { a: 8, b: 9, kind: EdgeKind::Conflict, strength: 0.9 });
        edges.push(GraphEdge { a: 3, b: 10, kind: EdgeKind::Conflict, strength: 0.4 });
        let a = ConflictLayout::layout(&nodes, &edges, 320);
        assert_eq!(a, ConflictLayout::layout(&nodes, &edges, 320));
        for p in a.values() {
            assert!(p.x >= -0.001 && p.x <= 1.001 && p.y >= -0.001 && p.y <= 1.001);
        }
        let d = |x: i64, y: i64| (a[&x].x - a[&y].x).hypot(a[&x].y - a[&y].y);
        assert!(d(1, 2) < d(1, 12)); // stack neighbours sit closer than strangers
        assert!(d(8, 9) < d(8, 12));
        let mut seen = HashSet::new();
        for p in a.values() {
            assert!(seen.insert(((p.x * 1000.0) as i64, (p.y * 1000.0) as i64))); // nothing sits on top of anything
        }
        assert!(ConflictLayout::layout(&[], &[], 320).is_empty());
        assert_eq!(ConflictLayout::layout(&[7], &[], 320)[&7], Vec2 { x: 0.5, y: 0.5 });
    }

    #[test]
    fn conflicted_paths_are_read_from_merge_tree_output() {
        let parse = GitRepository::parse_conflicted_paths;
        assert_eq!(parse("4f2a9c\nrs/a.rs\nrs/b.rs\n\nAuto-merging rs/a.rs\n"), ["rs/a.rs", "rs/b.rs"]);
        assert!(parse("4f2a9c\n").is_empty());
    }

    #[tokio::test]
    async fn real_merge_separates_clean_from_conflicting() {
        let dir = tempfile::tempdir().unwrap();
        let repo = GitRepository::new(dir.path());
        let git = |args: &'static [&str]| {
            let repo = &repo;
            async move { repo.git(args).await.unwrap() }
        };
        git(&["init", "-q", "-b", "main"]).await;
        git(&["config", "user.email", "t@x.io"]).await;
        git(&["config", "user.name", "T"]).await;
        git(&["config", "commit.gpgsign", "false"]).await;
        git(&["config", "core.autocrlf", "false"]).await;
        let lines: String = (1..=30).map(|i| format!("line {i}\n")).collect();
        let shared = dir.path().join("shared.txt");
        std::fs::write(&shared, &lines).unwrap();
        git(&["add", "-A"]).await;
        git(&["commit", "-q", "-m", "base"]).await;
        // "bottom" edits the same file far away, so it merges cleanly; "clash" edits the same line as "top".
        for (name, from, to) in [
            ("top", "line 2\n", "line 2 changed by top\n"),
            ("bottom", "line 29\n", "line 29 changed by bottom\n"),
            ("clash", "line 2\n", "line 2 changed by clash\n"),
        ] {
            repo.git(&["checkout", "-q", "-b", name, "main"]).await.unwrap();
            std::fs::write(&shared, lines.replace(from, to)).unwrap();
            repo.git(&["commit", "-q", "-am", name]).await.unwrap();
        }
        assert_eq!(repo.merge_conflicts("top", "bottom").await, Outcome::Clean);
        assert_eq!(repo.merge_conflicts("top", "clash").await, Outcome::Conflicts(vec!["shared.txt".into()]));
        assert!(matches!(repo.merge_conflicts("top", "no-such-branch").await, Outcome::CouldNotCheck(_)));
    }
}

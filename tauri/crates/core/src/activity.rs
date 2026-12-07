//! Port of `Activity.swift`: per-commit stats from `git log --numstat`, and who did how much over a period.
//!
//! Calendar functions take the time zone (normally `chrono::Local`) and the day a week starts on (Swift uses the locale's).

use std::collections::{BTreeMap, HashMap};

use chrono::{DateTime, Datelike, Duration, TimeZone, Utc, Weekday};
use serde::{Deserialize, Serialize};

use crate::agent_detector::{AgentDetector, Attribution, Role};
use crate::git_repository::GitRepository;
use crate::process::CommandError;
use crate::run_ledger::midnight;
use crate::swift_json::iso_string;

// Raw per-commit stats

#[derive(Debug, Clone, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CommitStat {
    pub hash: String,
    pub name: String,
    pub email: String,
    pub date: DateTime<Utc>,
    /// Lines across every file in the commit.
    pub additions: i64,
    pub deletions: i64,
    pub files: i64,
    /// The same, excluding lockfiles and generated files.
    pub kept_additions: i64,
    pub kept_deletions: i64,
    pub kept_files: i64,
    /// First line of the message. Only filled when the log format asks for it.
    pub subject: String,
    pub attribution: Attribution,
}

pub struct GeneratedFiles;

const LOCK_NAMES: [&str; 16] = [
    "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "npm-shrinkwrap.json", "cargo.lock", "go.sum", "gemfile.lock", "poetry.lock",
    "pipfile.lock", "podfile.lock", "composer.lock", "uv.lock", "bun.lockb", "flake.lock", "mix.lock", "packages.lock.json",
];

impl GeneratedFiles {
    /// Lockfiles, minified/compiled output, snapshots, protobuf output, and vendored or build directories.
    pub fn is_generated(path: &str) -> bool {
        let lower = path.to_lowercase();
        let comps: Vec<&str> = lower.split('/').filter(|c| !c.is_empty()).collect();
        let Some((name, dirs)) = comps.split_last() else { return false };
        LOCK_NAMES.contains(name)
            || [".lock", ".min.js", ".min.css", ".map", ".snap", ".pb.go", "_pb2.py", "_generated.go"].iter().any(|s| name.ends_with(s))
            || name.contains(".generated.")
            || dirs.iter().any(|d| ["node_modules", "vendor", "dist", ".next", "__snapshots__"].contains(d))
    }
}

pub struct ActivityParser;

impl ActivityParser {
    /// `%x1d` ends the header so a multi-line body can't be mistaken for numstat lines.
    pub const LOG_FORMAT: &'static str = "%x1e%H%x1f%aN%x1f%aE%x1f%at%x1f%s%x1f%b%x1d";

    /// Parses `git log --numstat --format=<LOG_FORMAT>` (older 4/5-field headers without a body still parse).
    pub fn parse(output: &str) -> Vec<CommitStat> {
        let mut result = Vec::new();
        for record in output.split('\u{1e}').filter(|r| !r.is_empty()) {
            let (header, stats) = match record.split_once('\u{1d}') {
                Some(parts) => parts,
                None => {
                    let record = record.trim_start_matches('\n');
                    record.split_once('\n').unwrap_or((record, ""))
                }
            };
            let f: Vec<&str> = header.splitn(6, '\u{1f}').collect();
            if f.len() < 4 {
                continue;
            }
            let Ok(seconds) = f[3].trim().parse::<f64>() else { continue };
            let (name, email) = (f[1], f[2]);
            let body = if f.len() == 6 { f[5] } else { "" };
            let mut stat = CommitStat {
                hash: f[0].trim().to_string(),
                name: name.to_string(),
                email: email.to_string(),
                date: DateTime::from_timestamp(seconds as i64, 0).unwrap_or_default(),
                subject: f.get(4).copied().unwrap_or("").to_string(),
                attribution: AgentDetector::attribution(name, email, body),
                ..CommitStat::default()
            };
            for line in stats.lines() {
                let p: Vec<&str> = line.splitn(3, '\t').collect();
                // "-" is a binary file.
                let (3, Some(Ok(a)), Some(Ok(d))) = (p.len(), p.first().map(|s| s.parse::<i64>()), p.get(1).map(|s| s.parse::<i64>()))
                else {
                    continue;
                };
                stat.additions += a;
                stat.deletions += d;
                stat.files += 1;
                if !GeneratedFiles::is_generated(&Self::normalized_path(p[2])) {
                    stat.kept_additions += a;
                    stat.kept_deletions += d;
                    stat.kept_files += 1;
                }
            }
            result.push(stat);
        }
        result
    }

    /// Resolves numstat rename syntax: `src/{old => new}/f.ts` and `old.ts => new.ts` both become the new path.
    pub fn normalized_path(p: &str) -> String {
        if !p.contains(" => ") {
            return p.to_string();
        }
        if let (Some(open), Some(close)) = (p.find('{'), p.find('}')) {
            if open < close {
                let new = p[open + 1..close].rsplit(" => ").next().unwrap_or("");
                return format!("{}{new}{}", &p[..open], &p[close + 1..]).replace("//", "/");
            }
        }
        p.rsplit(" => ").next().unwrap_or(p).to_string()
    }
}

impl GitRepository {
    /// Non-merge commits since `since` (all branches, or just the current one). The Swift default for `max_count` is 30000.
    pub async fn activity(
        &self,
        since: Option<DateTime<Utc>>,
        all_branches: bool,
        max_count: usize,
    ) -> Result<Vec<CommitStat>, CommandError> {
        let mut args: Vec<String> = vec!["log".into()];
        if all_branches {
            args.push("--all".into());
        }
        args.extend(["--no-merges", "--use-mailmap", "--numstat", "-n"].map(String::from));
        args.push(max_count.to_string());
        args.push(format!("--format={}", ActivityParser::LOG_FORMAT));
        if let Some(since) = since {
            // Pad a day so author-date filtering in the analyzer (not git's committer-date filter) decides.
            args.push(format!("--since={}", iso_string(&(since - Duration::days(1)))));
        }
        Ok(ActivityParser::parse(&self.git(&args).await?))
    }
}

// Aggregation

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DayStat {
    pub commits: i64,
    pub additions: i64,
    pub deletions: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Bucket {
    pub start: DateTime<Utc>,
    pub commits: i64,
    pub additions: i64,
    pub deletions: i64,
}

impl Bucket {
    fn empty(start: DateTime<Utc>) -> Self {
        Self { start, commits: 0, additions: 0, deletions: 0 }
    }

    fn add(&mut self, s: &DayStat) {
        self.commits += s.commits;
        self.additions += s.additions;
        self.deletions += s.deletions;
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Contributor {
    pub id: String,
    pub name: String,
    pub email: String,
    pub commits: i64,
    pub additions: i64,
    pub deletions: i64,
    pub files: i64,
    pub active_days: i64,
    pub first: DateTime<Utc>,
    pub last: DateTime<Utc>,
    /// Keyed by the start of the day.
    pub daily: BTreeMap<DateTime<Utc>, DayStat>,
    /// Commits that had an agent involved (co-authored or authored by one).
    pub agent_commits: i64,
    /// 0–100 blend of commits, lines changed (log-scaled) and consistency, relative to the busiest contributor.
    pub score: f64,
}

fn ratio(a: i64, b: i64) -> f64 {
    if b == 0 {
        0.0
    } else {
        a as f64 / b as f64
    }
}

impl Contributor {
    pub fn agent_share(&self) -> f64 {
        ratio(self.agent_commits, self.commits)
    }
    pub fn net(&self) -> i64 {
        self.additions - self.deletions
    }
    pub fn churn(&self) -> i64 {
        self.additions + self.deletions
    }
    pub fn lines_per_commit(&self) -> f64 {
        ratio(self.churn(), self.commits)
    }
    pub fn commits_per_active_day(&self) -> f64 {
        ratio(self.commits, self.active_days)
    }
    pub fn lines_per_active_day(&self) -> f64 {
        ratio(self.churn(), self.active_days)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelCount {
    pub model: String,
    pub commits: i64,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ActivityFilter {
    #[default]
    All,
    Humans,
    Agents,
    Bots,
}

impl ActivityFilter {
    pub const ALL: [ActivityFilter; 4] = [Self::All, Self::Humans, Self::Agents, Self::Bots];

    pub fn matches(self, a: &Attribution) -> bool {
        match self {
            Self::All => true,
            Self::Humans => a.role == Role::Human,
            Self::Agents => a.is_agent_involved(),
            Self::Bots => a.role == Role::Bot,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BucketUnit {
    Day,
    WeekOfYear,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ActivitySummary {
    pub start: DateTime<Utc>,
    pub end: DateTime<Utc>,
    /// Best score first.
    pub contributors: Vec<Contributor>,
    pub total_commits: i64,
    pub total_additions: i64,
    pub total_deletions: i64,
    pub total_files: i64,
    pub buckets: Vec<Bucket>,
    pub unit: BucketUnit,
    /// Commits by who wrote them, over the whole period and ignoring the filter, so the share stays visible while filtered.
    pub role_counts: HashMap<Role, i64>,
    /// Agent models named in co-author trailers, most used first (also ignoring the filter).
    pub models: Vec<ModelCount>,
}

impl ActivitySummary {
    pub fn all_commits(&self) -> i64 {
        self.role_counts.values().sum()
    }
    pub fn agent_involved_commits(&self) -> i64 {
        [Role::Assisted, Role::Agent].iter().filter_map(|r| self.role_counts.get(r)).sum()
    }
    pub fn agent_share(&self) -> f64 {
        ratio(self.agent_involved_commits(), self.all_commits())
    }

    /// The contributor's activity folded into the team's bucket grid (zero-filled), for sparklines and charts.
    pub fn series<Tz: TimeZone>(&self, c: &Contributor, tz: &Tz, week_start: Weekday) -> Vec<Bucket> {
        let mut out: Vec<Bucket> = self.buckets.iter().map(|b| Bucket::empty(b.start)).collect();
        fill_buckets(&mut out, std::slice::from_ref(c), self.unit, tz, week_start);
        out
    }

    /// Commits per weekday, Monday first.
    pub fn weekday_commits<Tz: TimeZone>(&self, c: &Contributor, tz: &Tz) -> [i64; 7] {
        let mut counts = [0; 7];
        for (day, s) in &c.daily {
            counts[day.with_timezone(tz).weekday().num_days_from_monday() as usize] += s.commits;
        }
        counts
    }
}

fn fill_buckets<Tz: TimeZone>(buckets: &mut [Bucket], contributors: &[Contributor], unit: BucketUnit, tz: &Tz, week_start: Weekday) {
    let index: HashMap<DateTime<Utc>, usize> = buckets.iter().enumerate().map(|(i, b)| (b.start, i)).collect();
    for c in contributors {
        for (day, s) in &c.daily {
            if let Some(i) = index.get(&ActivityAnalyzer::bucket_start(*day, unit, tz, week_start)) {
                buckets[*i].add(s);
            }
        }
    }
}

/// Shared or placeholder addresses ("git@…", "dev@…", "x@x") stand for many people or none, so they never link identities.
const GENERIC_LOCAL_PARTS: [&str; 17] = [
    "git", "dev", "team", "info", "admin", "root", "ci", "bot", "hello", "support", "unknown", "none", "user", "me", "noreply",
    "no-reply", "nobody",
];

/// Union-find over names and emails.
#[derive(Default)]
struct IdentityResolver {
    parent: HashMap<String, String>,
}

impl IdentityResolver {
    fn name_key(name: &str) -> Option<String> {
        (!name.is_empty()).then(|| format!("n:{}", name.to_lowercase()))
    }

    fn email_key(email: &str) -> Option<String> {
        let e = email.to_lowercase();
        let (local, domain) = e.split_once('@')?;
        let personal = domain.contains('.')
            && !e.contains("noreply")
            && !GENERIC_LOCAL_PARTS.contains(&local)
            && local != "test"
            && domain != "localhost";
        personal.then(|| format!("e:{e}"))
    }

    fn find(&mut self, k: &str) -> String {
        let mut root = k.to_string();
        while let Some(p) = self.parent.get(&root).filter(|p| **p != root) {
            root = p.clone();
        }
        let mut current = k.to_string();
        while let Some(p) = self.parent.get(&current).filter(|p| **p != root).cloned() {
            self.parent.insert(current, root.clone()); // path compression
            current = p;
        }
        root
    }

    fn union(&mut self, a: &str, b: &str) {
        let (ra, rb) = (self.find(a), self.find(b));
        // Names make better ids than emails, so a name key always wins; ties go to the smaller key.
        let rank = |k: &str| (!k.starts_with("n:"), k.to_string());
        if ra != rb {
            if rank(&ra) < rank(&rb) {
                self.parent.insert(rb, ra);
            } else {
                self.parent.insert(ra, rb);
            }
        }
    }

    fn link(&mut self, name: &str, email: &str) {
        let (n, e) = (Self::name_key(name), Self::email_key(email));
        for k in [&n, &e].into_iter().flatten() {
            self.parent.entry(k.clone()).or_insert_with(|| k.clone());
        }
        if let (Some(n), Some(e)) = (n, e) {
            self.union(&n, &e);
        }
    }

    /// The person's id: their lowest-sorting name (without the prefix), falling back to the email.
    fn id(&mut self, name: &str, email: &str) -> String {
        match Self::name_key(name).or_else(|| Self::email_key(email)) {
            Some(k) => self.find(&k)[2..].to_string(),
            None => "unknown".into(),
        }
    }
}

#[derive(Default)]
struct Totals {
    names: BTreeMap<String, i64>,
    emails: BTreeMap<String, i64>,
    commits: i64,
    additions: i64,
    deletions: i64,
    files: i64,
    agent: i64,
    daily: BTreeMap<DateTime<Utc>, DayStat>,
    first: Option<DateTime<Utc>>,
    last: Option<DateTime<Utc>>,
}

/// The most used value; a tie goes to the first in order.
fn most_used(counts: &BTreeMap<String, i64>) -> Option<String> {
    counts.iter().rev().max_by_key(|(_, n)| **n).map(|(k, _)| k.clone())
}

pub struct ActivityAnalyzer;

impl ActivityAnalyzer {
    pub fn bucket_start<Tz: TimeZone>(date: DateTime<Utc>, unit: BucketUnit, tz: &Tz, week_start: Weekday) -> DateTime<Utc> {
        let mut day = date.with_timezone(tz).date_naive();
        if unit == BucketUnit::WeekOfYear {
            let back = (7 + day.weekday().num_days_from_monday() - week_start.num_days_from_monday()) % 7;
            day -= Duration::days(i64::from(back));
        }
        midnight(day, tz)
    }

    /// The Swift defaults: `until` now, generated files ignored, no filter.
    #[allow(clippy::too_many_arguments)]
    pub fn summarize<Tz: TimeZone>(
        commits: &[CommitStat],
        since: Option<DateTime<Utc>>,
        until: DateTime<Utc>,
        ignore_generated: bool,
        filter: ActivityFilter,
        tz: &Tz,
        week_start: Weekday,
    ) -> ActivitySummary {
        let upper = until + Duration::days(1);
        let in_range = commits.iter().filter(|c| c.date <= upper);
        let first = since.or_else(|| in_range.clone().map(|c| c.date).min()).unwrap_or(until);
        let start = Self::bucket_start(first, BucketUnit::Day, tz, week_start);
        let in_range: Vec<&CommitStat> = in_range.filter(|c| c.date >= start).collect();

        // Counted before filtering, so "84% agent-assisted" stays true while you look at one slice.
        let mut role_counts: HashMap<Role, i64> = HashMap::new();
        let mut model_tally: BTreeMap<String, i64> = BTreeMap::new();
        for c in &in_range {
            *role_counts.entry(c.attribution.role).or_default() += 1;
            if let Some(m) = c.attribution.model.as_ref().filter(|_| c.attribution.is_agent_involved()) {
                *model_tally.entry(m.clone()).or_default() += 1;
            }
        }
        let mut models: Vec<ModelCount> = model_tally.into_iter().map(|(model, commits)| ModelCount { model, commits }).collect();
        models.sort_by_key(|m| std::cmp::Reverse(m.commits));
        let in_range: Vec<&CommitStat> = in_range.into_iter().filter(|c| filter.matches(&c.attribution)).collect();

        // One person shows up as several identities ("Kira Novak" and "kira-novak-architect", or one name with
        // two emails). Identities that share a name or a real email are the same person.
        let mut resolver = IdentityResolver::default();
        for c in &in_range {
            resolver.link(&c.name, &c.email);
        }

        let mut people: BTreeMap<String, Totals> = BTreeMap::new();
        for c in &in_range {
            let a = people.entry(resolver.id(&c.name, &c.email)).or_default();
            let (add, del, files) = if ignore_generated {
                (c.kept_additions, c.kept_deletions, c.kept_files)
            } else {
                (c.additions, c.deletions, c.files)
            };
            *a.names.entry(c.name.clone()).or_default() += 1;
            *a.emails.entry(c.email.clone()).or_default() += 1;
            a.commits += 1;
            a.additions += add;
            a.deletions += del;
            a.files += files;
            a.agent += i64::from(c.attribution.is_agent_involved());
            a.first = Some(a.first.map_or(c.date, |d| d.min(c.date)));
            a.last = Some(a.last.map_or(c.date, |d| d.max(c.date)));
            let day = a.daily.entry(Self::bucket_start(c.date, BucketUnit::Day, tz, week_start)).or_default();
            day.commits += 1;
            day.additions += add;
            day.deletions += del;
        }

        let max_commits = people.values().map(|a| a.commits).max().unwrap_or(1) as f64;
        let max_lines = people.values().map(|a| a.additions + a.deletions).max().unwrap_or(1) as f64;
        let max_active = people.values().map(|a| a.daily.len()).max().unwrap_or(1) as f64;
        let score = |a: &Totals| {
            let c = a.commits as f64 / max_commits.max(1.0);
            let l = ((a.additions + a.deletions) as f64).ln_1p() / max_lines.ln_1p().max(0.0001);
            let d = a.daily.len() as f64 / max_active.max(1.0);
            100.0 * (0.4 * c + 0.4 * l + 0.2 * d)
        };

        let mut contributors: Vec<Contributor> = people
            .into_iter()
            .map(|(id, a)| Contributor {
                score: score(&a),
                name: most_used(&a.names).unwrap_or_else(|| id.clone()),
                email: most_used(&a.emails).unwrap_or_default(),
                id,
                commits: a.commits,
                additions: a.additions,
                deletions: a.deletions,
                files: a.files,
                active_days: a.daily.len() as i64,
                first: a.first.unwrap_or(until),
                last: a.last.unwrap_or(until),
                daily: a.daily,
                agent_commits: a.agent,
            })
            .collect();
        contributors.sort_by(|a, b| b.score.total_cmp(&a.score).then(b.commits.cmp(&a.commits)).then(a.id.cmp(&b.id)));

        // Team time series, zero-filled so charts show quiet days.
        let span_days = (until.with_timezone(tz).naive_local() - start.with_timezone(tz).naive_local()).num_days();
        let unit = if span_days <= 45 { BucketUnit::Day } else { BucketUnit::WeekOfYear };
        let mut buckets = Vec::new();
        let mut cursor = Self::bucket_start(start, unit, tz, week_start);
        let step = Duration::days(if unit == BucketUnit::Day { 1 } else { 7 });
        while cursor <= until {
            buckets.push(Bucket::empty(cursor));
            cursor = midnight(cursor.with_timezone(tz).date_naive() + step, tz);
        }
        fill_buckets(&mut buckets, &contributors, unit, tz, week_start);

        ActivitySummary {
            start,
            end: until,
            total_commits: contributors.iter().map(|c| c.commits).sum(),
            total_additions: contributors.iter().map(|c| c.additions).sum(),
            total_deletions: contributors.iter().map(|c| c.deletions).sum(),
            total_files: contributors.iter().map(|c| c.files).sum(),
            contributors,
            buckets,
            unit,
            role_counts,
            models,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::agent_detector::AgentKind;

    fn day(d: u32) -> DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 3, d, 12, 0, 0).unwrap()
    }

    fn stat(name: &str, email: &str, d: u32, additions: i64, deletions: i64) -> CommitStat {
        CommitStat {
            hash: crate::swift_json::new_id(),
            name: name.into(),
            email: email.into(),
            date: day(d),
            additions,
            deletions,
            files: 1,
            kept_additions: additions,
            kept_deletions: deletions,
            kept_files: 1,
            ..CommitStat::default()
        }
    }

    fn sum(commits: &[CommitStat], since: u32, until: u32) -> ActivitySummary {
        ActivityAnalyzer::summarize(commits, Some(day(since)), day(until), true, ActivityFilter::All, &Utc, Weekday::Sun)
    }

    #[test]
    fn parses_numstat_with_renames_and_binaries() {
        let out = "\u{1e}h1\u{1f}Ann Lee\u{1f}ann@x.co\u{1f}1700000000\n\n10\t2\tsrc/a.swift\n-\t-\tlogo.png\n100\t50\tpackage-lock.json\n\
                   3\t3\tsrc/{old => new}/b.swift\n\u{1e}h2\u{1f}Bob\u{1f}bob@x.co\u{1f}1700086400\n\n1\t0\tREADME.md\n";
        let c = ActivityParser::parse(out);
        assert_eq!(c.len(), 2);
        assert_eq!((c[0].additions, c[0].deletions), (113, 55)); // binary skipped, lockfile counted in the "all" total
        assert_eq!((c[0].kept_additions, c[0].kept_deletions), (13, 5)); // lockfile excluded from the "kept" total
        assert_eq!(c[0].files, 3);
        assert_eq!(c[1].name, "Bob");
    }

    #[test]
    fn rename_path_normalization() {
        let n = ActivityParser::normalized_path;
        assert_eq!(n("src/{old => new}/b.swift"), "src/new/b.swift");
        assert_eq!(n("a.ts => b.ts"), "b.ts");
        assert_eq!(n("{ => sub}/f"), "sub/f");
        assert_eq!(n("plain/path.txt"), "plain/path.txt");
    }

    #[test]
    fn generated_file_detection() {
        for p in [
            "package-lock.json", "web/yarn.lock", "Cargo.lock", "app.min.js", "x/node_modules/y/z.js", "vendor/lib/a.go",
            "api/foo.pb.go", "dist/main.js", "__snapshots__/a.snap",
        ] {
            assert!(GeneratedFiles::is_generated(p), "{p}");
        }
        for p in ["src/main.swift", "README.md", "docs/locks.md", "lib/vendorish.rs"] {
            assert!(!GeneratedFiles::is_generated(p), "{p}");
        }
    }

    #[test]
    fn merges_identities_by_name_and_counts() {
        let s = sum(&[stat("Ann Lee", "ann@home", 3, 10, 2), stat("ann lee", "ann@work", 4, 5, 1), stat("Bob", "x@x", 4, 1, 1)], 1, 10);
        assert_eq!(s.contributors.len(), 2);
        let ann = s.contributors.iter().find(|c| c.id == "ann lee").unwrap();
        assert_eq!((ann.commits, ann.additions, ann.active_days), (2, 15, 2));
        assert_eq!((s.total_commits, s.total_additions), (3, 16));
    }

    #[test]
    fn ignore_generated_uses_kept_numbers() {
        let commits = [CommitStat { kept_additions: 50, kept_deletions: 10, ..stat("Ann", "x@x", 3, 5000, 100) }];
        let total = |ignore| {
            ActivityAnalyzer::summarize(&commits, Some(day(1)), day(10), ignore, ActivityFilter::All, &Utc, Weekday::Sun).total_additions
        };
        assert_eq!(total(true), 50);
        assert_eq!(total(false), 5000);
    }

    #[test]
    fn buckets_are_zero_filled_and_daily_for_short_ranges() {
        let s = sum(&[stat("Ann", "x@x", 5, 1, 0)], 1, 10);
        assert_eq!(s.unit, BucketUnit::Day);
        assert_eq!(s.buckets.len(), 10);
        assert_eq!(s.buckets.iter().map(|b| b.commits).sum::<i64>(), 1);
        assert_eq!((s.buckets[4].commits, s.buckets[0].commits), (1, 0));
    }

    #[test]
    fn long_ranges_use_weekly_buckets() {
        let since = day(1) - Duration::days(120);
        let s = ActivityAnalyzer::summarize(&[stat("Ann", "x@x", 5, 1, 0)], Some(since), day(10), true, ActivityFilter::All, &Utc, Weekday::Sun);
        assert_eq!(s.unit, BucketUnit::WeekOfYear);
        assert!(s.buckets.len() >= 17 && s.buckets.len() <= 20);
        assert_eq!(s.buckets.iter().map(|b| b.commits).sum::<i64>(), 1);
    }

    #[test]
    fn score_ranks_the_busier_consistent_contributor_first_and_the_top_scores_near_100() {
        let mut commits: Vec<CommitStat> = (1..=9).map(|d| stat("Busy", "x@x", d, 200, 50)).collect();
        commits.push(stat("Quiet", "x@x", 2, 3, 0));
        let s = sum(&commits, 1, 10);
        assert_eq!(s.contributors[0].name, "Busy");
        assert!((s.contributors[0].score - 100.0).abs() < 0.001);
        assert!(s.contributors.last().unwrap().score < 30.0);
    }

    #[test]
    fn series_and_weekdays() {
        let s = sum(&[stat("Ann", "x@x", 2, 4, 1), stat("Ann", "x@x", 2, 1, 1)], 1, 7);
        let ann = &s.contributors[0];
        let series = s.series(ann, &Utc, Weekday::Sun);
        assert_eq!(series.iter().map(|b| b.commits).sum::<i64>(), 2);
        assert_eq!(series.len(), s.buckets.len());
        assert_eq!(s.weekday_commits(ann, &Utc).iter().sum::<i64>(), 2);
    }

    #[test]
    fn activity_parser_handles_body_and_end_marker() {
        let out = "\u{1e}h1\u{1f}Ann\u{1f}a@x\u{1f}1700000000\u{1f}Subj\u{1f}Line one\n\nCo-authored-by: Claude Opus 5.5 <noreply@anthropic.com>\n\u{1d}\n\n10\t2\tsrc/a.rs\n";
        let c = ActivityParser::parse(out);
        assert_eq!(c.len(), 1);
        assert_eq!((c[0].additions, c[0].files), (10, 1));
        assert_eq!(c[0].attribution.role, Role::Assisted);
        assert_eq!(c[0].subject, "Subj");
    }

    #[test]
    fn parser_reads_the_optional_subject() {
        let c = ActivityParser::parse("\u{1e}abc\u{1f}Ann\u{1f}a@x\u{1f}1700000000\u{1f}Fix the thing, again\n\n3\t1\tsrc/a.rs\n");
        assert_eq!(c.len(), 1);
        assert_eq!(c[0].subject, "Fix the thing, again");
        assert_eq!((c[0].additions, c[0].files), (3, 1));
        // the 4-field activity format still parses, with no subject
        assert_eq!(ActivityParser::parse("\u{1e}abc\u{1f}Ann\u{1f}a@x\u{1f}1700000000\n")[0].subject, "");
    }

    #[test]
    fn filter_and_shares_ignore_the_filter_for_counts() {
        let with = |name: &str, role, model: Option<&str>| CommitStat {
            attribution: Attribution { role, agent: model.map(|_| AgentKind::Claude), model: model.map(String::from) },
            ..stat(name, "x", 5, 5, 1)
        };
        let opus = Some("Claude Opus 5.5");
        let commits = [
            with("Ann", Role::Assisted, opus),
            with("Ann", Role::Assisted, opus),
            with("Ann", Role::Assisted, Some("Claude Sonnet 5.5")),
            with("Bob", Role::Human, None),
            with("dependabot[bot]", Role::Bot, None),
        ];
        let run = |filter| {
            let since = Utc.with_ymd_and_hms(2026, 3, 1, 0, 0, 0).unwrap();
            let until = Utc.with_ymd_and_hms(2026, 3, 10, 0, 0, 0).unwrap();
            ActivityAnalyzer::summarize(&commits, Some(since), until, true, filter, &Utc, Weekday::Sun)
        };
        let all = run(ActivityFilter::All);
        assert_eq!((all.total_commits, all.agent_involved_commits()), (5, 3));
        assert!((all.agent_share() - 0.6).abs() < 0.0001);
        assert_eq!(all.models.iter().map(|m| m.model.as_str()).collect::<Vec<_>>(), ["Claude Opus 5.5", "Claude Sonnet 5.5"]);
        assert_eq!(all.models[0].commits, 2);
        assert_eq!(all.contributors.iter().find(|c| c.name == "Ann").unwrap().agent_commits, 3);

        let humans = run(ActivityFilter::Humans);
        assert_eq!(humans.total_commits, 1);
        assert_eq!(humans.contributors.iter().map(|c| c.name.as_str()).collect::<Vec<_>>(), ["Bob"]);
        assert_eq!(humans.all_commits(), 5); // share still computed over everything
        assert!((humans.agent_share() - 0.6).abs() < 0.0001);
        assert_eq!(run(ActivityFilter::Agents).total_commits, 3);
        assert_eq!(run(ActivityFilter::Bots).total_commits, 1);
    }

    #[test]
    fn same_email_merges_different_names() {
        let s = sum(
            &[stat("Kira Novak", "kira@a.co", 5, 1, 0), stat("kira-novak-architect", "kira@a.co", 5, 1, 0), stat("Alex", "alex@a.co", 5, 1, 0)],
            1,
            10,
        );
        assert_eq!(s.contributors.len(), 2);
        assert!(s.contributors.iter().any(|c| c.commits == 2));
    }

    #[test]
    fn shared_or_placeholder_emails_do_not_merge_strangers() {
        for shared in ["git@company.com", "dev@company.com", "x@x", "unknown@localhost", "noreply@github.com", "test@company.com"] {
            let s = sum(&[stat("Ann", shared, 5, 1, 0), stat("Bob", shared, 5, 1, 0)], 1, 10);
            assert_eq!(s.contributors.len(), 2, "{shared}");
        }
    }
}

//! Port of `ViewsList.swift`.

use std::cmp::Reverse;
use std::collections::{BTreeMap, HashMap, HashSet};

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

use crate::pull_request::PullRequest;
use crate::stack_detector::StackDetector;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Sort {
    #[default]
    Newest,
    Number,
}

/// One thing you have open: a pull request, or an agent run (which may belong to a pull request).
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Item {
    pub id: String,
    pub pr: Option<i64>,
    pub is_run: bool,
    /// What the row says.
    pub title: String,
    /// The words a search also looks in (a run's job and status, for one).
    #[serde(default)]
    pub extra: String,
    pub date: Option<DateTime<Utc>>,
}

/// One pull request as it appears in the list: its own view (if it is one), the runs on it, and where it sits in its stack.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Group {
    pub pr: Option<i64>,
    pub pr_item: Option<Item>,
    pub runs: Vec<Item>,
    pub depth: usize,
}

impl Group {
    pub fn id(&self) -> String {
        self.pr.map_or_else(|| "repo".to_string(), |n| format!("pr:{n}"))
    }

    pub fn items(&self) -> impl Iterator<Item = &Item> {
        self.pr_item.iter().chain(&self.runs)
    }

    /// `None` when nothing is dated, which sorts as the oldest.
    pub fn latest(&self) -> Option<DateTime<Utc>> {
        self.items().filter_map(|i| i.date).max()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SectionKind {
    Stack,
    Single,
    Repo,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Section {
    pub id: String,
    pub kind: SectionKind,
    /// Bottom of the stack first, as a stack reads.
    pub groups: Vec<Group>,
    /// How many pull requests the whole stack has, which may be more than are open as views.
    pub stack_size: usize,
    pub trunk: Option<String>,
}

impl Section {
    pub fn latest(&self) -> Option<DateTime<Utc>> {
        self.groups.iter().filter_map(Group::latest).max()
    }

    pub fn top_number(&self) -> i64 {
        self.groups.iter().filter_map(|g| g.pr).max().unwrap_or(0)
    }
}

/// The list behind the Views menu: pull requests and runs you have opened, searched, sorted, and gathered into their stacks.
pub struct ViewsList;

impl ViewsList {
    /// Whether `item` matches every word of `query`, in its title, its pull request's number, title, author and branch, or
    /// its extra words.
    pub fn matches(item: &Item, query: &str, prs: &HashMap<i64, &PullRequest>) -> bool {
        let query = query.to_lowercase();
        let mut words = query.split(' ').filter(|w| !w.is_empty()).peekable();
        if words.peek().is_none() {
            return true;
        }
        let mut hay = format!("{} {}", item.title.to_lowercase(), item.extra.to_lowercase());
        if let Some(n) = item.pr {
            hay.push_str(&format!(" #{n} {n}"));
            if let Some(p) = prs.get(&n) {
                hay.push_str(&format!(" {} {} {}", p.title, p.author, p.head).to_lowercase());
            }
        }
        words.all(|w| hay.contains(w))
    }

    pub fn sections(items: &[Item], prs: &[PullRequest], query: &str, sort: Sort) -> Vec<Section> {
        let mut by_number: HashMap<i64, &PullRequest> = HashMap::new();
        for p in prs {
            by_number.entry(p.number).or_insert(p);
        }
        // Group by pull request: its own view first, then the runs on it, newest first.
        let mut groups: BTreeMap<i64, Group> = BTreeMap::new();
        let mut repo_runs = Vec::new();
        for item in items.iter().filter(|i| Self::matches(i, query, &by_number)) {
            let Some(n) = item.pr else {
                repo_runs.push(item.clone());
                continue;
            };
            let g = groups.entry(n).or_insert_with(|| Group { pr: Some(n), pr_item: None, runs: Vec::new(), depth: 0 });
            if item.is_run {
                g.runs.push(item.clone());
            } else {
                g.pr_item = Some(item.clone());
            }
        }
        for g in groups.values_mut() {
            g.runs.sort_by_key(|i| Reverse(i.date));
        }

        // Stacks come from every open pull request, not only the ones you have opened, so two views of one stack stay
        // together.
        let mut out = Vec::new();
        let mut placed = HashSet::new();
        for stack in StackDetector::stacks(prs).iter().filter(|s| s.is_stacked()) {
            let found: Vec<Group> = stack
                .entries
                .iter()
                .filter_map(|e| groups.get(&e.pr.number).map(|g| Group { depth: e.depth, ..g.clone() }))
                .collect();
            // One view of a stack is just a pull request; the stack is shown when two or more of its pull requests are open.
            if found.len() >= 2 {
                placed.extend(found.iter().filter_map(|g| g.pr));
                out.push(Section {
                    id: format!("stack:{}", stack.id()),
                    kind: SectionKind::Stack,
                    groups: found,
                    stack_size: stack.entries.len(),
                    trunk: Some(stack.trunk().to_string()),
                });
            }
        }
        for (n, g) in groups.into_iter().filter(|(n, _)| !placed.contains(n)) {
            out.push(Section { id: format!("pr:{n}"), kind: SectionKind::Single, groups: vec![g], stack_size: 1, trunk: None });
        }
        match sort {
            Sort::Newest => out.sort_by_key(|s| Reverse((s.latest(), s.top_number()))),
            Sort::Number => out.sort_by_key(|s| Reverse(s.top_number())),
        }
        if !repo_runs.is_empty() {
            repo_runs.sort_by_key(|i| Reverse(i.date));
            let group = Group { pr: None, pr_item: None, runs: repo_runs, depth: 0 };
            out.push(Section { id: "repo".into(), kind: SectionKind::Repo, groups: vec![group], stack_size: 0, trunk: None });
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::Duration;

    fn ago(hours: f64) -> Option<DateTime<Utc>> {
        DateTime::from_timestamp(1_800_000_000, 0).map(|now| now - Duration::seconds((hours * 3600.0).round() as i64))
    }

    fn pr(n: i64, head: &str, base: &str, author: &str) -> PullRequest {
        PullRequest::new(n, format!("Change {n}"), head, base, author)
    }

    fn view(n: i64, hours_ago: f64) -> Item {
        Item { id: format!("pr{n}"), pr: Some(n), is_run: false, title: format!("Change {n}"), extra: String::new(), date: ago(hours_ago) }
    }

    fn run(id: &str, on: Option<i64>, hours_ago: f64) -> Item {
        Item { id: id.into(), pr: on, is_run: true, title: "Review PR".into(), extra: "running".into(), date: ago(hours_ago) }
    }

    fn sections(items: &[Item], prs: &[PullRequest]) -> Vec<Section> {
        ViewsList::sections(items, prs, "", Sort::Newest)
    }

    #[test]
    fn pull_requests_of_one_stack_are_gathered_bottom_first() {
        let prs = [pr(11, "a", "main", "ann"), pr(12, "b", "a", "ann"), pr(13, "c", "b", "ann"), pr(20, "z", "main", "ann")];
        let s = sections(&[view(13, 1.0), view(20, 2.0), view(11, 3.0)], &prs);
        assert_eq!(s.len(), 2);
        assert_eq!(s[0].kind, SectionKind::Stack);
        assert_eq!(s[0].groups.iter().filter_map(|g| g.pr).collect::<Vec<_>>(), [11, 13]);
        assert_eq!(s[0].groups.iter().map(|g| g.depth).collect::<Vec<_>>(), [0, 2]);
        assert_eq!(s[0].stack_size, 3);
        assert_eq!(s[1].kind, SectionKind::Single);
    }

    #[test]
    fn one_open_view_of_a_stack_is_just_a_pull_request() {
        let s = sections(&[view(12, 1.0)], &[pr(11, "a", "main", "ann"), pr(12, "b", "a", "ann")]);
        assert_eq!(s.len(), 1);
        assert_eq!(s[0].kind, SectionKind::Single);
    }

    #[test]
    fn runs_sit_under_their_pull_request_and_repository_runs_come_last() {
        let items = [run("r1", None, 0.1), run("r2", Some(5), 2.0), view(5, 5.0), run("r3", Some(5), 1.0)];
        let s = sections(&items, &[pr(5, "x", "main", "ann")]);
        assert_eq!(s.len(), 2);
        assert_eq!(s[0].groups[0].pr_item.as_ref().map(|i| i.id.as_str()), Some("pr5"));
        assert_eq!(s[0].groups[0].runs.iter().map(|i| i.id.as_str()).collect::<Vec<_>>(), ["r3", "r2"]);
        assert_eq!(s[1].kind, SectionKind::Repo);
    }

    #[test]
    fn sort_by_date_or_by_number() {
        let prs = [pr(1, "a", "main", "ann"), pr(2, "b", "main", "ann"), pr(3, "c", "main", "ann")];
        let items = [view(1, 1.0), view(2, 9.0), view(3, 5.0)];
        let numbers = |sort| ViewsList::sections(&items, &prs, "", sort).iter().map(Section::top_number).collect::<Vec<_>>();
        assert_eq!(numbers(Sort::Newest), [1, 3, 2]);
        assert_eq!(numbers(Sort::Number), [3, 2, 1]);
    }

    #[test]
    fn search_looks_in_number_title_author_and_branch() {
        let prs = [
            pr(3916, "sam/pull-token", "main", "sam"),
            pr(3887, "sam/pp9", "main", "sam"),
            pr(3946, "claude/gui", "main", "bot"),
        ];
        let items = [view(3916, 1.0), view(3887, 2.0), view(3946, 3.0)];
        let numbers = |q: &str| {
            let mut n: Vec<i64> = ViewsList::sections(&items, &prs, q, Sort::Newest).iter().map(Section::top_number).collect();
            n.sort();
            n
        };
        assert_eq!(numbers("3887"), [3887]);
        assert_eq!(numbers("#39"), [3916, 3946]);
        assert_eq!(numbers("bot"), [3946]);
        assert_eq!(numbers("pull-token"), [3916]);
        assert_eq!(numbers("sam change"), [3887, 3916]);
        assert!(numbers("nothing here").is_empty());
    }
}

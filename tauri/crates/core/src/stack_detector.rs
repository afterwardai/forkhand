//! Port of `StackDetector.swift`.

use std::collections::{HashMap, HashSet};

use crate::pull_request::{PRStack, PullRequest, StackEntry};

pub struct StackDetector;

impl StackDetector {
    /// Groups PRs into stacks. PR B is stacked on A when B's base branch equals A's head branch. A stack is rooted at a PR whose base
    /// is not the head of any other PR in the set (typically the trunk). Standalone PRs become single-entry stacks. Branching stacks
    /// (two PRs on one parent) are kept in one stack, depth-first.
    pub fn stacks(prs: &[PullRequest]) -> Vec<PRStack> {
        let mut sorted: Vec<&PullRequest> = prs.iter().collect();
        sorted.sort_by_key(|p| p.number);
        // head branch -> PR. If several PRs share a head, prefer the lowest number.
        let mut by_head: HashMap<&str, &PullRequest> = HashMap::new();
        for pr in &sorted {
            by_head.entry(pr.head.as_str()).or_insert(pr);
        }
        let mut children: HashMap<i64, Vec<&PullRequest>> = HashMap::new();
        let mut roots = Vec::new();
        for pr in &sorted {
            match by_head.get(pr.base.as_str()).filter(|p| p.number != pr.number) {
                Some(parent) => children.entry(parent.number).or_default().push(pr),
                None => roots.push(*pr),
            }
        }

        fn walk(
            pr: &PullRequest,
            depth: usize,
            children: &HashMap<i64, Vec<&PullRequest>>,
            visited: &mut HashSet<i64>,
            out: &mut Vec<StackEntry>,
        ) {
            if !visited.insert(pr.number) {
                return; // cycle guard
            }
            out.push(StackEntry { pr: pr.clone(), depth });
            for child in children.get(&pr.number).into_iter().flatten() {
                walk(child, depth + 1, children, visited, out);
            }
        }

        let mut visited = HashSet::new();
        let mut result = Vec::new();
        // PRs only reachable through a cycle never become roots; surface them standalone.
        for pr in roots.iter().chain(sorted.iter()) {
            let mut entries = Vec::new();
            walk(pr, 0, &children, &mut visited, &mut entries);
            if !entries.is_empty() {
                result.push(PRStack { entries });
            }
        }
        // Stacked ones first, then biggest, then most recent root.
        result.sort_by(|a, b| {
            b.is_stacked()
                .cmp(&a.is_stacked())
                .then_with(|| b.entries.len().cmp(&a.entries.len()))
                .then_with(|| b.root().number.cmp(&a.root().number))
        });
        result
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pr(n: i64, head: &str, base: &str) -> PullRequest {
        PullRequest::new(n, format!("PR {n}"), head, base, "a")
    }

    fn numbers(s: &PRStack) -> Vec<i64> {
        s.entries.iter().map(|e| e.pr.number).collect()
    }

    #[test]
    fn chains_stacked_prs() {
        let s = StackDetector::stacks(&[pr(3, "c", "b"), pr(1, "a", "main"), pr(2, "b", "a"), pr(9, "solo", "main")]);
        assert_eq!(s.len(), 2);
        assert_eq!(numbers(&s[0]), [1, 2, 3]);
        assert_eq!(s[0].entries.iter().map(|e| e.depth).collect::<Vec<_>>(), [0, 1, 2]);
        assert_eq!(s[0].trunk(), "main");
        assert!(!s[1].is_stacked());
    }

    #[test]
    fn branching_stack_stays_together() {
        let s = StackDetector::stacks(&[pr(1, "a", "main"), pr(2, "b", "a"), pr(3, "c", "a")]);
        assert_eq!(s.len(), 1);
        assert_eq!(numbers(&s[0]), [1, 2, 3]);
    }

    #[test]
    fn cycle_does_not_hang() {
        let s = StackDetector::stacks(&[pr(1, "a", "b"), pr(2, "b", "a")]);
        assert_eq!(s.iter().map(|s| s.entries.len()).sum::<usize>(), 2);
    }

    #[test]
    fn self_base_is_standalone() {
        assert_eq!(StackDetector::stacks(&[pr(1, "a", "a")]).len(), 1);
    }
}

//! Port of `GraphLayout.swift`.

use serde::{Deserialize, Serialize};

use crate::models::Commit;

/// One row of the commit graph. Lane numbers are column indices.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GraphRow {
    pub commit: Commit,
    /// Column of this commit's node.
    pub lane: usize,
    /// Lanes with a line arriving from above into this node (may include `lane`).
    pub incoming: Vec<usize>,
    /// Lanes whose line passes straight through this row untouched.
    pub passing: Vec<usize>,
    /// Lanes that receive a line leaving this node downward (one per parent).
    pub outgoing: Vec<usize>,
    pub lane_count: usize,
}

pub struct GraphLayout;

fn free_lane(lanes: &mut Vec<Option<String>>) -> usize {
    lanes.iter().position(Option::is_none).unwrap_or_else(|| {
        lanes.push(None);
        lanes.len() - 1
    })
}

impl GraphLayout {
    /// Assigns lanes for commits in topological (children-before-parents) order, as produced by `git log --date-order`.
    pub fn layout(commits: &[Commit]) -> Vec<GraphRow> {
        let mut lanes: Vec<Option<String>> = Vec::new();
        let mut rows = Vec::with_capacity(commits.len());

        for c in commits {
            let before = lanes.clone();
            let incoming: Vec<usize> = (0..before.len()).filter(|&i| before[i].as_deref() == Some(c.id())).collect();
            let lane = incoming.first().copied().unwrap_or_else(|| free_lane(&mut lanes));
            for &i in &incoming {
                lanes[i] = None;
            }

            let mut outgoing = Vec::new();
            for (n, parent) in c.parents.iter().enumerate() {
                if let Some(existing) = lanes.iter().position(|l| l.as_deref() == Some(parent.as_str())) {
                    outgoing.push(existing);
                } else {
                    let l = if n == 0 { lane } else { free_lane(&mut lanes) };
                    lanes[l] = Some(parent.clone());
                    outgoing.push(l);
                }
            }

            let passing: Vec<usize> =
                (0..before.len()).filter(|&i| before[i].as_deref().is_some_and(|h| h != c.id())).collect();
            while lanes.last() == Some(&None) {
                lanes.pop();
            }
            let lane_count = incoming.iter().chain(&passing).chain(&outgoing).copied().fold(lane, usize::max) + 1;
            rows.push(GraphRow { commit: c.clone(), lane, incoming, passing, outgoing, lane_count });
        }
        rows
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn c(hash: &str, parents: &[&str]) -> Commit {
        Commit {
            hash: hash.into(),
            parents: parents.iter().map(|p| p.to_string()).collect(),
            author: "x".into(),
            email: "x".into(),
            date: chrono::Utc::now(),
            subject: hash.into(),
            refs: Vec::new(),
            attribution: Default::default(),
        }
    }

    #[test]
    fn linear_history_uses_one_lane() {
        let rows = GraphLayout::layout(&[c("c", &["b"]), c("b", &["a"]), c("a", &[])]);
        assert!(rows.iter().all(|r| r.lane == 0 && r.lane_count == 1));
    }

    #[test]
    fn merge_opens_second_lane_and_joins() {
        // m merges b (feature) into a-line: m -> [a2, b1], a2 -> a1, b1 -> a1
        let rows = GraphLayout::layout(&[c("m", &["a2", "b1"]), c("b1", &["a1"]), c("a2", &["a1"]), c("a1", &[])]);
        assert_eq!(rows[0].outgoing, [0, 1]);
        assert_eq!(rows[1].lane, 1);
        assert_eq!(rows[1].passing, [0]);
        assert_eq!(rows[2].outgoing, [1]); // a2 joins the existing lane holding a1
        assert_eq!(rows[3].incoming, [1]);
    }
}

//! Port of `Trail.swift`.

use serde::{Deserialize, Serialize};

/// The path you took to where you are: a page, something opened from it, something opened from that. Going back to an earlier step keeps
/// the steps after it, dimmed, until you open something new from there, which replaces them. It is a depth-first walk with a memory of
/// one branch.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Trail<Step> {
    steps: Vec<Step>,
    index: usize,
}

impl<Step> Default for Trail<Step> {
    /// An empty path.
    fn default() -> Self {
        Self { steps: Vec::new(), index: 0 }
    }
}

impl<Step: Clone + PartialEq> Trail<Step> {
    pub fn new(start: Step) -> Self {
        Self { steps: vec![start], index: 0 }
    }

    pub fn steps(&self) -> &[Step] {
        &self.steps
    }
    pub fn index(&self) -> usize {
        self.index
    }
    pub fn current(&self) -> Option<&Step> {
        self.steps.get(self.index)
    }
    pub fn can_go_back(&self) -> bool {
        self.index > 0
    }
    pub fn can_go_forward(&self) -> bool {
        self.index + 1 < self.steps.len()
    }

    /// Records arriving at `step`. A step already on the path moves you there; a new one is added after where you are, dropping what was
    /// ahead.
    pub fn visit(&mut self, step: Step) {
        if self.current() == Some(&step) {
            return;
        }
        if let Some(i) = self.steps.iter().position(|s| *s == step) {
            self.index = i;
            return;
        }
        self.steps.truncate(self.index + 1);
        self.steps.push(step);
        self.index = self.steps.len() - 1;
    }

    /// Starts a new path at `step`, unless that is already where this one starts, in which case you are simply back at the start.
    pub fn restart(&mut self, step: Step) {
        if self.steps.first() != Some(&step) {
            self.steps = vec![step];
        }
        self.index = 0;
    }

    /// The step before or after, without moving.
    pub fn neighbour(&self, offset: isize) -> Option<&Step> {
        self.steps.get(self.index.checked_add_signed(offset)?)
    }

    /// Takes a step off the path (its page was closed). Returns where to go if it was the current one: the step before it, or failing
    /// that the one after.
    pub fn remove(&mut self, step: &Step) -> Option<Step> {
        let i = self.steps.iter().position(|s| s == step)?;
        let was_current = i == self.index;
        self.steps.remove(i);
        if i < self.index || (was_current && i > 0) {
            self.index -= 1;
        }
        self.index = self.index.min(self.steps.len().saturating_sub(1));
        if was_current {
            self.current().cloned()
        } else {
            None
        }
    }

    /// Which steps to show when there are too many: the first, then the ones around where you are. A `None` is a gap.
    /// The Swift default for `limit` is 6.
    pub fn shown(&self, limit: usize) -> Vec<Option<usize>> {
        let count = self.steps.len();
        if count <= limit || limit < 3 {
            return (0..count).map(Some).collect();
        }
        let tail = limit - 1;
        let mut lo = self.index.saturating_sub(tail / 2).min(count - tail).max(1);
        let mut hi = lo + tail - 1;
        if hi >= count {
            hi = count - 1;
            lo = hi - tail + 1;
        }
        let mut out = vec![Some(0)];
        if lo > 1 {
            out.push(None);
        }
        out.extend((lo..=hi).map(Some));
        if hi < count - 1 {
            out.push(None);
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn walk(steps: &[&'static str]) -> Trail<&'static str> {
        let mut t = Trail::new(steps[0]);
        for s in &steps[1..] {
            t.visit(s);
        }
        t
    }

    #[test]
    fn opening_one_thing_from_another_grows_the_path() {
        let t = walk(&["pipeline", "pr1", "run1", "run1"]);
        assert_eq!(t.steps(), ["pipeline", "pr1", "run1"]);
        assert_eq!(t.current(), Some(&"run1"));
        assert!(t.can_go_back());
        assert!(!t.can_go_forward());
    }

    #[test]
    fn going_back_keeps_what_was_ahead_until_you_branch() {
        let mut t = walk(&["pipeline", "pr1", "run1", "pr1"]);
        assert_eq!(t.steps(), ["pipeline", "pr1", "run1"]);
        assert_eq!(t.index(), 1);
        assert_eq!(t.neighbour(1), Some(&"run1"));
        t.visit("pr2");
        assert_eq!(t.steps(), ["pipeline", "pr1", "pr2"]);
        assert_eq!(t.current(), Some(&"pr2"));
    }

    #[test]
    fn a_sidebar_page_starts_over_unless_it_is_the_start() {
        let mut t = walk(&["pipeline", "pr1"]);
        t.restart("pipeline");
        assert_eq!(t.steps(), ["pipeline", "pr1"]);
        assert_eq!(t.index(), 0);
        t.restart("runs");
        assert_eq!(t.steps(), ["runs"]);
        let mut empty = Trail::default();
        empty.visit("a");
        assert_eq!(empty.steps(), ["a"]);
    }

    #[test]
    fn closing_a_page_steps_back_along_the_path() {
        let mut t = walk(&["pipeline", "pr1", "run1"]);
        assert_eq!(t.remove(&"run1"), Some("pr1"));
        assert_eq!(t.steps(), ["pipeline", "pr1"]);
        t.visit("run2");
        t.visit("pr1");
        assert_eq!(t.remove(&"run2"), None);
        assert_eq!(t.current(), Some(&"pr1"));
        assert_eq!(t.remove(&"nothing"), None);
        assert_eq!(t.remove(&"pr1"), Some("pipeline"));
    }

    #[test]
    fn a_long_path_shows_its_start_and_where_you_are() {
        let mut t = Trail::new(0);
        for i in 1..=9 {
            t.visit(i);
        }
        let some = |v: &[i32]| v.iter().map(|&i| (i >= 0).then_some(i as usize)).collect::<Vec<_>>();
        assert_eq!(t.shown(6), some(&[0, -1, 5, 6, 7, 8, 9]));
        t.visit(4);
        assert_eq!(t.shown(6), some(&[0, -1, 2, 3, 4, 5, 6, -1]));
        t.visit(0);
        assert_eq!(t.shown(6), some(&[0, 1, 2, 3, 4, 5, -1]));
        assert_eq!(Trail::new(1).shown(6), some(&[0]));
    }
}

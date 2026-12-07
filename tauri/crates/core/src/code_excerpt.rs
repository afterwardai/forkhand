//! Port of `CodeExcerpt.swift`: a few lines of a file's diff, taken from the diff itself so the code in a report is always the real code.

use serde::{Deserialize, Serialize};

use crate::diff_parser::{DiffLine, DiffLineKind, FileDiff};

/// `CodeExcerpt.Line.Kind`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ExcerptKind {
    Add,
    Delete,
    Context,
}

/// `CodeExcerpt.Line`.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ExcerptLine {
    pub kind: ExcerptKind,
    /// The line number in the new file; for a deleted line, in the old file.
    pub number: Option<usize>,
    pub text: String,
}

pub struct CodeExcerpt;

impl CodeExcerpt {
    /// The diff lines whose new-file numbers fall in `start..=end`, with any deleted lines between them or just before the first.
    /// `None` when none do. The Swift default for `max_lines` is 14.
    pub fn lines(file: Option<&FileDiff>, start: usize, end: usize, max_lines: usize) -> Option<Vec<ExcerptLine>> {
        let all: Vec<DiffLine> = file?.hunks().into_iter().flat_map(|h| h.lines).filter(|l| l.kind != DiffLineKind::NoNewline).collect();
        let in_range = |l: &DiffLine| l.kind != DiffLineKind::Delete && l.new_number.is_some_and(|n| n >= start && n <= end);
        let mut first = all.iter().position(in_range)?;
        let last = all.iter().rposition(in_range)?;
        // A replaced line shows what it replaced.
        while first > 0 && all[first - 1].kind == DiffLineKind::Delete {
            first -= 1;
        }
        Some(
            all[first..=last]
                .iter()
                .take(max_lines)
                .map(|l| {
                    let (kind, number) = match l.kind {
                        DiffLineKind::Add => (ExcerptKind::Add, l.new_number),
                        DiffLineKind::Delete => (ExcerptKind::Delete, l.old_number),
                        _ => (ExcerptKind::Context, l.new_number),
                    };
                    ExcerptLine { kind, number, text: l.text.clone() }
                })
                .collect(),
        )
    }

    /// The line a note about `line` should sit under: that line if it is shown, else the nearest shown new-file line within three.
    pub fn anchor(line: usize, shown: &[ExcerptLine]) -> Option<usize> {
        shown
            .iter()
            .filter(|l| l.kind != ExcerptKind::Delete)
            .filter_map(|l| l.number)
            .min_by_key(|n| n.abs_diff(line))
            .filter(|n| n.abs_diff(line) <= 3)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::diff_parser::DiffParser;

    const PATCH: &str = "diff --git a/src/pay.rs b/src/pay.rs\n--- a/src/pay.rs\n+++ b/src/pay.rs\n\
@@ -10,7 +10,9 @@ impl Pay {\n fn charge(&self, amount: Money) -> Result<Receipt> {\n-    let fee = amount * 0.03;\n\
+    let fee = amount.max(MIN_FEE) * RATE;\n+    if fee > amount { return Err(Error::FeeTooHigh); }\n     let total = amount + fee;\n\
     self.gateway.send(total)\n }";

    #[test]
    fn excerpt_takes_real_lines_including_replaced_ones() {
        let diffs = DiffParser::parse(PATCH);
        let lines = CodeExcerpt::lines(diffs.first(), 11, 12, 14).unwrap();
        // the deleted line it replaced is shown first
        assert_eq!(lines.iter().map(|l| l.kind).collect::<Vec<_>>(), [ExcerptKind::Delete, ExcerptKind::Add, ExcerptKind::Add]);
        assert_eq!(lines.iter().map(|l| l.number).collect::<Vec<_>>(), [Some(11), Some(11), Some(12)]);
        assert!(lines[1].text.contains("MIN_FEE"));
        assert_eq!(CodeExcerpt::lines(diffs.first(), 500, 510, 14), None);
        assert_eq!(CodeExcerpt::anchor(13, &lines), Some(12));
        assert_eq!(CodeExcerpt::anchor(40, &lines), None);
    }
}

//! Port of `FileTree.swift`.

use std::collections::{BTreeMap, HashSet};

use serde::{Deserialize, Serialize};

use crate::risk::RiskFile;
use crate::text::localized_standard_compare;

/// One line of a file tree: a folder (possibly several folders joined into one line) or a file.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FileTreeRow {
    /// The folder's path, or the file's.
    pub path: String,
    /// What to show: "src", or "rs/sdk-internal/matching" when a chain of lone folders is joined.
    pub name: String,
    pub depth: usize,
    pub is_folder: bool,
    pub additions: i64,
    pub deletions: i64,
    /// Files at or below this row.
    pub file_count: usize,
    /// The riskiest file at or below this row.
    pub score: i64,
}

impl FileTreeRow {
    pub fn id(&self) -> String {
        format!("{}{}", if self.is_folder { "d:" } else { "f:" }, self.path)
    }
}

#[derive(Default)]
struct Node<'a> {
    path: String,
    children: BTreeMap<&'a str, Node<'a>>,
    file: Option<&'a RiskFile>,
}

impl Node<'_> {
    fn is_folder(&self) -> bool {
        self.file.is_none()
    }

    /// (additions, deletions, files, score)
    fn totals(&self) -> (i64, i64, usize, i64) {
        if let Some(f) = self.file {
            return (f.additions, f.deletions, 1, f.score);
        }
        self.children.values().map(Node::totals).fold((0, 0, 0, 0), |a, t| (a.0 + t.0, a.1 + t.1, a.2 + t.2, a.3.max(t.3)))
    }
}

fn walk(node: &Node<'_>, depth: usize, collapsed: &HashSet<String>, out: &mut Vec<FileTreeRow>) {
    let mut kids: Vec<(&&str, &Node<'_>)> = node.children.iter().collect();
    kids.sort_by(|a, b| b.1.is_folder().cmp(&a.1.is_folder()).then_with(|| localized_standard_compare(a.0, b.0)));
    for (name, kid) in kids {
        if let Some(f) = kid.file {
            out.push(FileTreeRow {
                path: f.path.clone(),
                name: name.to_string(),
                depth,
                is_folder: false,
                additions: f.additions,
                deletions: f.deletions,
                file_count: 1,
                score: f.score,
            });
            continue;
        }
        // Join a chain of folders that each hold exactly one folder.
        let (mut folder, mut name) = (kid, name.to_string());
        while folder.children.len() == 1 {
            match folder.children.iter().next() {
                Some((only_name, only)) if only.is_folder() => {
                    name = format!("{name}/{only_name}");
                    folder = only;
                }
                _ => break,
            }
        }
        let (additions, deletions, file_count, score) = folder.totals();
        out.push(FileTreeRow { path: folder.path.clone(), name, depth, is_folder: true, additions, deletions, file_count, score });
        if !collapsed.contains(&folder.path) {
            walk(folder, depth + 1, collapsed, out);
        }
    }
}

pub struct FileTree;

impl FileTree {
    /// The tree of changed files as rows in display order: folders first, then files, each alphabetical. A folder that holds only one
    /// folder is joined with it ("rs/sdk-internal/matching/src" is one row), so a deep path doesn't take a row per level. Rows under a
    /// collapsed folder are left out.
    pub fn rows(files: &[RiskFile], collapsed: &HashSet<String>) -> Vec<FileTreeRow> {
        let mut root = Node::default();
        for f in files {
            let parts: Vec<&str> = f.path.split('/').filter(|p| !p.is_empty()).collect();
            let mut current = &mut root;
            for (i, part) in parts.iter().enumerate() {
                let path = parts[..=i].join("/");
                if i == parts.len() - 1 {
                    current.children.insert(part, Node { path, children: BTreeMap::new(), file: Some(f) });
                    break;
                }
                current = current.children.entry(part).or_insert_with(|| Node { path, ..Node::default() });
            }
        }
        let mut out = Vec::new();
        walk(&root, 0, collapsed, &mut out);
        out
    }

    /// Every folder row's path, for "collapse all".
    pub fn folder_paths(files: &[RiskFile]) -> HashSet<String> {
        Self::rows(files, &HashSet::new()).into_iter().filter(|r| r.is_folder).map(|r| r.path).collect()
    }

    /// The folders above a file, so a chosen file can be made visible by expanding them.
    pub fn ancestors(path: &str, files: &[RiskFile]) -> HashSet<String> {
        Self::folder_paths(files).into_iter().filter(|folder| path.starts_with(&format!("{folder}/"))).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::risk::RiskCategory;

    fn f(path: &str, additions: i64, deletions: i64, score: i64) -> RiskFile {
        RiskFile { path: path.into(), additions, deletions, category: RiskCategory::Core, score, reasons: Vec::new() }
    }

    fn names(rows: &[FileTreeRow]) -> Vec<&str> {
        rows.iter().map(|r| r.name.as_str()).collect()
    }

    fn set(items: &[&str]) -> HashSet<String> {
        items.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn joins_chains_and_orders_folders_first() {
        let rows = FileTree::rows(
            &[
                f("rs/sdk-internal/matching/src/registry.rs", 129, 65, 70),
                f("rs/sdk-internal/matching/src/lib.rs", 1, 1, 5),
                f("rs/router-gateway/src/state/offers.rs", 99, 9, 60),
                f("rs/router-gateway/src/state/takeover.rs", 3, 8, 20),
                f("README.md", 0, 28, 1),
            ],
            &HashSet::new(),
        );
        assert_eq!(
            names(&rows),
            ["rs", "router-gateway/src/state", "offers.rs", "takeover.rs", "sdk-internal/matching/src", "lib.rs", "registry.rs", "README.md"]
        );
        assert_eq!((rows[0].depth, rows[1].depth, rows[2].depth), (0, 1, 2));
        assert_eq!((rows[0].file_count, rows[0].additions, rows[0].deletions, rows[0].score), (4, 232, 83, 70));
        assert!(!rows.last().unwrap().is_folder);
    }

    #[test]
    fn collapsed_folder_hides_its_rows() {
        let files = [f("a/b/x.rs", 1, 0, 10), f("a/c/y.rs", 1, 0, 10), f("z.rs", 1, 0, 10)];
        assert_eq!(FileTree::rows(&files, &HashSet::new()).len(), 6);
        assert_eq!(FileTree::rows(&files, &set(&["a/b"])).len(), 5);
        assert_eq!(FileTree::rows(&files, &set(&["a"])).len(), 2);
        assert_eq!(FileTree::folder_paths(&files), set(&["a", "a/b", "a/c"]));
        assert_eq!(FileTree::ancestors("a/b/x.rs", &files), set(&["a", "a/b"]));
    }

    #[test]
    fn single_folder_of_files_is_one_row() {
        let rows = FileTree::rows(&[f("only/dir/one.rs", 2, 1, 10), f("only/dir/two.rs", 3, 0, 10)], &HashSet::new());
        assert_eq!(names(&rows), ["only/dir", "one.rs", "two.rs"]);
        assert_eq!(rows[0].additions, 5);
    }
}

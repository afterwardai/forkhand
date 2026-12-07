//! HTML written by a model (job reports, the wiki) on a page of its own: `report://localhost/<id>`. It gets its own content policy,
//! so it may load Mermaid and Tailwind from their CDNs while the app's own pages may not, and it is drawn in a sandboxed frame with
//! no access to the app.

use std::{
    collections::VecDeque,
    sync::{
        atomic::{AtomicU64, Ordering},
        Mutex,
    },
};

use tauri::http::{Response, StatusCode};

const KEEP: usize = 20;

const CSP: &str = "default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval' https://cdn.jsdelivr.net https://cdn.tailwindcss.com https://unpkg.com; style-src 'unsafe-inline' https:; img-src data: https:; font-src data: https:; connect-src https://cdn.jsdelivr.net";

/// A link cannot leave a sandboxed frame by itself, so a click is passed to the app, which opens it in the browser.
const LINKS: &str = "<script>addEventListener('click', e => { const a = e.target.closest && e.target.closest('a[href]'); if (a && /^(https?|mailto):/.test(a.href)) { e.preventDefault(); parent.postMessage({ type: 'forkhand-open-url', url: a.href }, '*'); } });</script>";

#[derive(Default)]
pub struct Reports {
    next: AtomicU64,
    pages: Mutex<VecDeque<(u64, String)>>,
}

impl Reports {
    /// Keeps the page and says what to ask for. The oldest pages are let go.
    pub fn put(&self, html: String) -> String {
        let id = self.next.fetch_add(1, Ordering::Relaxed) + 1;
        let mut pages = self.pages.lock().unwrap_or_else(|p| p.into_inner());
        pages.push_back((id, html));
        while pages.len() > KEEP {
            pages.pop_front();
        }
        id.to_string()
    }

    pub fn serve(&self, path: &str) -> Response<Vec<u8>> {
        let id: Option<u64> = path.trim_start_matches('/').parse().ok();
        let page = id.and_then(|id| {
            let pages = self.pages.lock().unwrap_or_else(|p| p.into_inner());
            pages.iter().find(|(i, _)| *i == id).map(|(_, html)| format!("{html}\n{LINKS}"))
        });
        let (status, body) = match page {
            Some(p) => (StatusCode::OK, p.into_bytes()),
            None => (StatusCode::NOT_FOUND, Vec::new()),
        };
        Response::builder()
            .status(status)
            .header("Content-Type", "text/html; charset=utf-8")
            .header("Content-Security-Policy", CSP)
            .body(body)
            .unwrap_or_default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pages_are_served_by_id_and_old_ones_let_go() {
        let reports = Reports::default();
        let first = reports.put("<p>one</p>".into());
        assert!(String::from_utf8_lossy(reports.serve(&format!("/{first}")).body()).starts_with("<p>one</p>"));
        for i in 0..KEEP {
            reports.put(i.to_string());
        }
        assert_eq!(reports.serve(&format!("/{first}")).status(), StatusCode::NOT_FOUND);
        assert_eq!(reports.serve("/../etc").status(), StatusCode::NOT_FOUND);
    }
}

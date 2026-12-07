//! Port of `ReviewReport.swift`. The "Review PR" job: three reviewers read the same pull request in parallel, each from its own
//! angle (QA, clean code, correctness), and each answers with structured findings. The app then merges them: duplicates become
//! one finding that says who raised it, findings are ranked, and a merge recommendation is derived from the worst one. The result
//! is a self-contained HTML report and the same content as text to copy.

use std::collections::HashSet;
use std::sync::LazyLock;

use serde::{Deserialize, Deserializer, Serialize, Serializer};
use serde_json::Value;

use crate::jobs::{JobContext, JobOutput, JobPrompts, Prompt};
use crate::pr_report::PRReportFacts;
use crate::report_kit::ReportKit;
use crate::text::{fill, json_str, medium_date, Object};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum ReviewSeverity {
    Nit,
    Low,
    Medium,
    High,
    Critical,
}

impl ReviewSeverity {
    pub const ALL: [ReviewSeverity; 5] = [Self::Nit, Self::Low, Self::Medium, Self::High, Self::Critical];

    pub fn title(self) -> &'static str {
        match self {
            Self::Critical => "Critical",
            Self::High => "High",
            Self::Medium => "Medium",
            Self::Low => "Low",
            Self::Nit => "Nit",
        }
    }

    pub fn parse(s: Option<&str>) -> Self {
        match s.unwrap_or("").to_lowercase().trim() {
            "critical" | "blocker" | "blocking" | "severe" => Self::Critical,
            "high" | "major" | "error" => Self::High,
            "medium" | "moderate" | "warning" | "warn" => Self::Medium,
            "nit" | "nitpick" | "style" | "info" | "trivial" => Self::Nit,
            _ => Self::Low,
        }
    }
}

/// Saved as a number, as the Swift raw value is.
impl Serialize for ReviewSeverity {
    fn serialize<S: Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        s.serialize_u8(*self as u8)
    }
}

impl<'de> Deserialize<'de> for ReviewSeverity {
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        let n = u8::deserialize(d)?;
        Self::ALL.get(usize::from(n)).copied().ok_or_else(|| serde::de::Error::custom("unknown severity"))
    }
}

/// What a finding is about. Risk findings are graded and decide whether to merge; test gaps and hygiene suggestions have their own
/// badges and never block.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ReviewCategory {
    #[default]
    Risk,
    Tests,
    Hygiene,
}

impl ReviewCategory {
    pub fn title(self) -> &'static str {
        match self {
            Self::Risk => "Risk",
            Self::Tests => "Tests",
            Self::Hygiene => "Hygiene",
        }
    }

    pub fn parse(s: Option<&str>) -> Option<Self> {
        match s.unwrap_or("").to_lowercase().trim() {
            "risk" | "bug" | "correctness" | "behaviour" | "behavior" | "api" | "deployment" | "security" => Some(Self::Risk),
            "tests" | "test" | "testing" | "coverage" | "qa" => Some(Self::Tests),
            "hygiene" | "cleanup" | "simplify" | "simplification" | "architecture" | "style" | "clean code" | "readability" => {
                Some(Self::Hygiene)
            }
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReviewFinding {
    pub severity: ReviewSeverity,
    pub title: String,
    pub detail: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub file: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub line: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fix: Option<String>,
    /// The reviewers that raised it. More than one means independent agreement.
    pub raised_by: Vec<String>,
    #[serde(default)]
    pub category: ReviewCategory,
    /// What kind of risk, or which simplification.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub kind: Option<String>,
}

impl ReviewFinding {
    pub fn location(&self) -> Option<String> {
        self.file.as_ref().map(|f| match self.line {
            Some(l) => format!("{f}:{l}"),
            None => f.clone(),
        })
    }

    /// Only a risk finding of high or critical grade holds up a merge.
    pub fn blocks(&self) -> bool {
        self.category == ReviewCategory::Risk && self.severity >= ReviewSeverity::High
    }

    /// The badge a finding wears: its grade for risks, "Tests" for test gaps, and how strong the case is for hygiene.
    pub fn badge(&self) -> &'static str {
        match self.category {
            ReviewCategory::Risk => self.severity.title(),
            ReviewCategory::Tests => "Tests",
            ReviewCategory::Hygiene => {
                if self.severity >= ReviewSeverity::Medium {
                    "Hygiene · strong"
                } else if self.severity == ReviewSeverity::Low {
                    "Hygiene"
                } else {
                    "Hygiene · maybe"
                }
            }
        }
    }

    /// The small tag after the badge: what kind of risk, or which simplification.
    pub fn tag(&self) -> Option<String> {
        let mut chars = self.kind.as_deref()?.chars();
        let first = chars.next()?;
        Some(first.to_uppercase().chain(chars).collect())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Brief {
    pub name: String,
    pub verdict: String,
    pub failed: bool,
    pub summary: String,
    /// Risk findings by grade: critical, high, medium, low, nit.
    pub counts: Vec<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tests: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub hygiene: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReviewRecord {
    pub recommendation: String,
    pub reason: String,
    pub findings: Vec<ReviewFinding>,
    pub reviewers: Vec<Brief>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReviewerResult {
    pub name: String,
    /// pass, concerns or block
    pub verdict: String,
    pub summary: String,
    pub findings: Vec<ReviewFinding>,
    pub checked: Vec<String>,
    pub not_checked: Vec<String>,
    /// Set when the reviewer failed or didn't answer in the expected form.
    pub failure: Option<String>,
    /// The reviewer's own words, when they couldn't be read as findings.
    pub notes: Option<String>,
    #[serde(rename = "costUSD")]
    pub cost_usd: Option<f64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ReviewLane {
    /// Shown in the report and used as the conversation lane.
    pub name: &'static str,
    pub icon: &'static str,
    /// What its findings count as when they don't say.
    pub category: ReviewCategory,
    pub focus: String,
}

static LANES: LazyLock<[ReviewLane; 3]> = LazyLock::new(|| {
    // What "High" means. Every reviewer is told the same, so the grades mean the same thing across the report.
    let grades = include_str!("../assets/review-grades.txt");
    [
        ReviewLane {
            name: "Correctness",
            icon: "ladybug",
            category: ReviewCategory::Risk,
            focus: fill(include_str!("../assets/review-correctness.txt"), &[grades]),
        },
        ReviewLane {
            name: "QA",
            icon: "checkmark.seal",
            category: ReviewCategory::Tests,
            focus: include_str!("../assets/review-qa.txt").into(),
        },
        ReviewLane {
            name: "Hygiene",
            icon: "wand.and.rays",
            category: ReviewCategory::Hygiene,
            focus: include_str!("../assets/review-hygiene.txt").into(),
        },
    ]
});

impl ReviewLane {
    /// Correctness, QA and hygiene, in that order.
    pub fn all() -> &'static [ReviewLane] {
        LANES.as_slice()
    }

    /// What a finding is when it doesn't say, from the reviewer that wrote it (older reviews called the hygiene reviewer
    /// "Clean code").
    pub fn category_named(name: &str) -> ReviewCategory {
        match Self::all().iter().find(|l| l.name == name) {
            Some(lane) => lane.category,
            None if name == "Clean code" => ReviewCategory::Hygiene,
            None => ReviewCategory::Risk,
        }
    }

    pub fn prompt(&self, c: &JobContext) -> Prompt {
        let spec = if c.linked_issues.is_empty() {
            "No linked issue was found.".to_string()
        } else {
            format!("The originating issue(s):\n{}", c.linked_issues.join("\n\n"))
        };
        let category = match self.category {
            ReviewCategory::Risk => "risk",
            ReviewCategory::Tests => "tests",
            ReviewCategory::Hygiene => "hygiene",
        };
        let instructions = fill(
            include_str!("../assets/review-prompt.txt"),
            &[self.name, JobPrompts::UNTRUSTED, &self.focus, &spec, category],
        );
        Prompt::new(instructions, JobPrompts::stdin(c))
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ReviewRecommendation {
    Merge,
    MergeAfterFixes,
    DoNotMerge,
    Incomplete,
}

impl ReviewRecommendation {
    pub fn title(self) -> &'static str {
        match self {
            Self::Merge => "Safe to merge",
            Self::MergeAfterFixes => "Merge after fixes",
            Self::DoNotMerge => "Don't merge yet",
            Self::Incomplete => "Review incomplete",
        }
    }

    pub fn tone(self) -> &'static str {
        match self {
            Self::Merge => "good",
            Self::MergeAfterFixes | Self::Incomplete => "warn",
            Self::DoNotMerge => "bad",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ReviewSynthesis {
    pub recommendation: ReviewRecommendation,
    pub reason: String,
    pub findings: Vec<ReviewFinding>,
    pub reviewers: Vec<ReviewerResult>,
}

fn risks_of(findings: &[ReviewFinding], severity: ReviewSeverity) -> usize {
    findings.iter().filter(|f| f.category == ReviewCategory::Risk && f.severity == severity).count()
}

fn of_category(findings: &[ReviewFinding], category: ReviewCategory) -> usize {
    findings.iter().filter(|f| f.category == category).count()
}

impl ReviewSynthesis {
    pub fn record(&self) -> ReviewRecord {
        let reviewers = self
            .reviewers
            .iter()
            .map(|r| Brief {
                name: r.name.clone(),
                verdict: r.verdict.clone(),
                failed: r.failure.is_some(),
                summary: r.failure.clone().unwrap_or_else(|| r.summary.clone()),
                counts: ReviewSeverity::ALL.iter().rev().map(|s| risks_of(&r.findings, *s) as i64).collect(),
                tests: Some(of_category(&r.findings, ReviewCategory::Tests) as i64),
                hygiene: Some(of_category(&r.findings, ReviewCategory::Hygiene) as i64),
            })
            .collect();
        ReviewRecord {
            recommendation: self.recommendation.title().into(),
            reason: self.reason.clone(),
            findings: self.findings.clone(),
            reviewers,
        }
    }

    /// Risk findings of one grade.
    pub fn count(&self, severity: ReviewSeverity) -> usize {
        risks_of(&self.findings, severity)
    }

    pub fn count_category(&self, category: ReviewCategory) -> usize {
        of_category(&self.findings, category)
    }
}

fn words(s: &str) -> HashSet<String> {
    s.to_lowercase().split(|c: char| !c.is_alphanumeric()).filter(|w| w.chars().count() > 3).map(String::from).collect()
}

/// The same problem, said twice: the titles share their key words, and either they point at the same place or they share most
/// of them. The same line alone isn't enough: two reviewers can cite one line for different problems.
fn similar(a: &ReviewFinding, b: &ReviewFinding) -> bool {
    if a.category != b.category {
        return false;
    }
    let (wa, wb) = (words(&a.title), words(&b.title));
    if wa.is_empty() || wb.is_empty() {
        return false;
    }
    let overlap = wa.intersection(&wb).count() as f64 / wa.len().min(wb.len()) as f64;
    let same_place = a.file.is_some() && a.file == b.file && a.line.is_some() && a.line == b.line;
    if same_place {
        return overlap >= 0.34;
    }
    overlap >= 0.7 && (a.file == b.file || a.file.is_none() || b.file.is_none())
}

const GRADE_NOTE: &str = "High means it changes behaviour or breaks something: existing callers or users, the API surface, or a deployment, or it is a high-risk bug.";

fn parse_finding(d: &Object, lane: &str) -> Option<ReviewFinding> {
    let title = json_str(d, "title").trim();
    if title.is_empty() {
        return None;
    }
    let line = d.get("line").and_then(|v| match v {
        Value::String(s) => s.parse::<i64>().ok(),
        _ => v.as_i64().or_else(|| v.as_f64().map(|f| f as i64)),
    });
    let opt = |k: &str| Some(json_str(d, k)).filter(|s| !s.is_empty()).map(String::from);
    let kind = opt("kind").map(|k| k.to_lowercase());
    let mut category = ReviewCategory::parse(d.get("category").and_then(Value::as_str))
        .unwrap_or_else(|| ReviewLane::category_named(lane));
    let mut severity = ReviewSeverity::parse(d.get("severity").and_then(Value::as_str));
    // A reviewer's own lane decides when it is not a risk: tests and hygiene are never graded as high, whatever the model says.
    if category == ReviewCategory::Risk && matches!(kind.as_deref(), Some("missing" | "weak" | "flaky" | "manual")) {
        category = ReviewCategory::Tests;
    }
    if category != ReviewCategory::Risk {
        severity = severity.min(ReviewSeverity::Medium);
    }
    Some(ReviewFinding {
        severity,
        title: title.into(),
        detail: opt("detail").unwrap_or_default(),
        file: opt("file"),
        line: line.filter(|l| *l > 0),
        fix: opt("fix"),
        raised_by: vec![lane.into()],
        category,
        kind,
    })
}

fn joined_names<'a>(reviewers: impl Iterator<Item = &'a ReviewerResult>) -> String {
    reviewers.map(|r| r.name.as_str()).collect::<Vec<_>>().join(" and ")
}

fn counted(n: usize, what: &str) -> String {
    format!("{n} {what}{}", crate::text::plural(n))
}

fn class_of(x: &ReviewFinding) -> String {
    match x.category {
        ReviewCategory::Risk => x.severity.title().to_lowercase(),
        ReviewCategory::Tests => "tests".into(),
        ReviewCategory::Hygiene => "hygiene".into(),
    }
}

fn card(x: &ReviewFinding) -> String {
    let e = ReportKit::esc;
    let tag = x.tag().map(|t| format!("<span class=\"kindtag\">{}</span>", e(&t))).unwrap_or_default();
    let badge = format!("<span class=\"sev {}\">{}</span>{tag}", class_of(x), e(x.badge()));
    let location = x.location().map(|l| format!("<div class=\"path\">{}</div>", e(&l))).unwrap_or_default();
    let detail = if x.detail.is_empty() { String::new() } else { format!("<p>{}</p>", e(&x.detail)) };
    let label = if x.category == ReviewCategory::Hygiene { "Simpler" } else { "Fix" };
    let fix = x.fix.as_ref().map(|f| format!("<p class=\"fix\"><b>{label}</b> {}</p>", e(f))).unwrap_or_default();
    let by: String = x.raised_by.iter().map(|r| format!("<span>{}</span>", e(r))).collect();
    let agreement = if x.raised_by.len() > 1 { " <em>independent agreement</em>" } else { "" };
    [
        format!("<article class=\"finding {}\"><div class=\"top\">{badge}<h3>{}</h3></div>", class_of(x), e(&x.title)),
        location,
        detail,
        fix,
        format!("<div class=\"by\">Raised by {by}{agreement}</div></article>"),
    ]
    .join("\n")
}

fn section(title: &str, lede: &str, items: &[&ReviewFinding], empty: &str) -> String {
    let inside = if items.is_empty() {
        format!("<div class=\"none\">{empty}</div>")
    } else {
        format!("<div class=\"findings\">{}</div>", items.iter().map(|x| card(x)).collect::<String>())
    };
    format!("<section><h2>{title}</h2><p class=\"lede\">{lede}</p>{inside}</section>")
}

pub struct ReviewReport;

impl ReviewReport {
    /// Reads one reviewer's answer. A reviewer that answered in prose still gets a result, with its words kept as notes.
    pub fn parse(lane: &str, text: &str, cost: Option<f64>) -> ReviewerResult {
        let mut t = text.trim().to_string();
        if t.starts_with("```") {
            t = JobOutput::markdown(&t);
        }
        let object = t
            .find('{')
            .zip(t.rfind('}'))
            .filter(|(a, b)| a < b)
            .and_then(|(a, b)| serde_json::from_str::<Object>(&t[a..=b]).ok());
        let Some(obj) = object else {
            return ReviewerResult {
                name: lane.into(),
                verdict: "concerns".into(),
                summary: "This reviewer answered in prose, so its words are shown as written.".into(),
                findings: Vec::new(),
                checked: Vec::new(),
                not_checked: Vec::new(),
                failure: None,
                notes: Some(t.chars().take(3000).collect()),
                cost_usd: cost,
            };
        };
        let strings = |k: &str| -> Vec<String> {
            let list = obj.get(k).and_then(Value::as_array);
            list.map(|a| a.iter().filter_map(Value::as_str).filter(|s| !s.is_empty()).map(String::from).collect())
                .unwrap_or_default()
        };
        let findings: Vec<ReviewFinding> =
            crate::text::json_objects(&obj, "findings").into_iter().filter_map(|d| parse_finding(d, lane)).collect();
        let said = json_str(&obj, "verdict").to_lowercase();
        let verdict = if ["pass", "concerns", "block"].contains(&said.as_str()) {
            said
        } else if findings.iter().any(ReviewFinding::blocks) {
            "concerns".into()
        } else {
            "pass".into()
        };
        ReviewerResult {
            name: lane.into(),
            verdict,
            summary: json_str(&obj, "summary").into(),
            findings,
            checked: strings("checked"),
            not_checked: strings("notChecked"),
            failure: None,
            notes: None,
            cost_usd: cost,
        }
    }

    /// Merges the reviewers' findings (the same problem raised twice becomes one), ranks them, and decides what to recommend.
    pub fn synthesize(reviewers: Vec<ReviewerResult>) -> ReviewSynthesis {
        let mut merged: Vec<ReviewFinding> = Vec::new();
        for r in &reviewers {
            for f in &r.findings {
                let Some(i) = merged.iter().position(|m| similar(m, f)) else {
                    merged.push(f.clone());
                    continue;
                };
                let mut m = merged[i].clone();
                // Keep the wording of whichever says it most strongly (or most fully), all from that one source, so title and
                // detail agree.
                if f.severity > m.severity || (f.severity == m.severity && f.detail.chars().count() > m.detail.chars().count()) {
                    let by = m.raised_by;
                    m = f.clone();
                    m.raised_by = by;
                }
                m.file = m.file.or_else(|| f.file.clone());
                m.line = m.line.or(f.line);
                m.fix = m.fix.or_else(|| f.fix.clone());
                if !m.raised_by.contains(&r.name) {
                    m.raised_by.push(r.name.clone());
                }
                merged[i] = m;
            }
        }
        let order = |c: ReviewCategory| match c {
            ReviewCategory::Risk => 0,
            ReviewCategory::Tests => 1,
            ReviewCategory::Hygiene => 2,
        };
        merged.sort_by(|a, b| {
            order(a.category)
                .cmp(&order(b.category))
                .then(b.severity.cmp(&a.severity))
                .then(b.raised_by.len().cmp(&a.raised_by.len()))
                .then_with(|| a.file.as_deref().unwrap_or("~").cmp(b.file.as_deref().unwrap_or("~")))
        });
        let failed = reviewers.iter().filter(|r| r.failure.is_some()).count();
        let blockers = merged.iter().filter(|f| f.blocks()).count();
        let blocking = reviewers.iter().any(|r| r.verdict == "block");
        let medium: Vec<&ReviewFinding> = merged
            .iter()
            .filter(|f| f.category != ReviewCategory::Hygiene && f.severity == ReviewSeverity::Medium)
            .collect();
        let (recommendation, reason) = if blockers > 0 || blocking {
            let critical = merged.iter().filter(|f| f.severity == ReviewSeverity::Critical).count();
            let reason = if blockers == 0 {
                format!("{} asked for it to be blocked.", joined_names(reviewers.iter().filter(|r| r.verdict == "block")))
            } else {
                let of_them = if critical > 0 { format!(", {critical} of them critical.") } else { ".".into() };
                format!("{} should be fixed first{of_them}", counted(blockers, "finding"))
            };
            (ReviewRecommendation::DoNotMerge, reason)
        } else if failed > 0 && failed == reviewers.len() {
            (ReviewRecommendation::Incomplete, "No reviewer finished, so nothing here says whether it is safe.".into())
        } else if !medium.is_empty() {
            let risks = medium.iter().filter(|f| f.category == ReviewCategory::Risk).count();
            let gaps = medium.len() - risks;
            let mut parts = Vec::new();
            if risks > 0 {
                parts.push(counted(risks, "medium risk"));
            }
            if gaps > 0 {
                parts.push(format!("{} on risky code", counted(gaps, "test gap")));
            }
            let reason = format!("{} worth fixing before merge; nothing is blocking.", parts.join(" and "));
            (ReviewRecommendation::MergeAfterFixes, reason)
        } else if failed > 0 {
            let names = joined_names(reviewers.iter().filter(|r| r.failure.is_some()));
            let reason = format!("{names} didn't finish. What the others found is below, but the review is partial.");
            (ReviewRecommendation::Incomplete, reason)
        } else if merged.is_empty() {
            (ReviewRecommendation::Merge, "All three reviewers found nothing to fix.".into())
        } else {
            (ReviewRecommendation::Merge, "Nothing risky was found; what is listed is small test gaps and tidying.".into())
        };
        ReviewSynthesis { recommendation, reason, findings: merged, reviewers }
    }

    pub fn markdown(s: &ReviewSynthesis, f: &PRReportFacts, cost: Option<f64>) -> String {
        let mut out = vec![
            format!("# Review of #{}: {}", f.number, f.title),
            String::new(),
            format!("**{}.** {}", s.recommendation.title(), s.reason),
            String::new(),
        ];
        out.push("| Reviewer | Verdict | Critical | High | Medium | Low | Tests | Hygiene |".into());
        out.push("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |".into());
        for r in &s.reviewers {
            let n = |sev| risks_of(&r.findings, sev);
            out.push(format!(
                "| {} | {} | {} | {} | {} | {} | {} | {} |",
                r.name,
                if r.failure.is_some() { "failed" } else { &r.verdict },
                n(ReviewSeverity::Critical),
                n(ReviewSeverity::High),
                n(ReviewSeverity::Medium),
                n(ReviewSeverity::Low) + n(ReviewSeverity::Nit),
                of_category(&r.findings, ReviewCategory::Tests),
                of_category(&r.findings, ReviewCategory::Hygiene)
            ));
        }
        out.extend([String::new(), format!("_{GRADE_NOTE}_")]);
        let mut list = |title: &str, items: Vec<&ReviewFinding>, empty: &str| {
            out.extend([String::new(), format!("## {title}"), String::new()]);
            if items.is_empty() {
                out.push(empty.into());
            }
            for (i, x) in items.iter().enumerate() {
                let tag = x.tag().map(|t| format!(" · {t}")).unwrap_or_default();
                let location = x.location().map(|l| format!(" (`{l}`)")).unwrap_or_default();
                out.push(format!(
                    "{}. **{}{tag}: {}**{location} — raised by {}",
                    i + 1,
                    x.badge(),
                    x.title,
                    x.raised_by.join(", ")
                ));
                if !x.detail.is_empty() {
                    out.push(format!("   {}", x.detail));
                }
                if let Some(fix) = &x.fix {
                    let label = if x.category == ReviewCategory::Hygiene { "Simpler" } else { "Fix" };
                    out.push(format!("   {label}: {fix}"));
                }
            }
        };
        let of = |c: ReviewCategory| s.findings.iter().filter(|x| x.category == c).collect::<Vec<_>>();
        let risks = of(ReviewCategory::Risk);
        let (blocking, other): (Vec<&ReviewFinding>, Vec<&ReviewFinding>) = risks.into_iter().partition(|x| x.blocks());
        list("Risks to fix first", blocking, "Nothing that changes behaviour or breaks the API surface or a deployment.");
        if !other.is_empty() {
            list("Other risks", other, "");
        }
        list("Tests", of(ReviewCategory::Tests), "No test gaps found.");
        list("Hygiene", of(ReviewCategory::Hygiene), "Nothing to simplify. None of these change behaviour.");
        out.extend([String::new(), "## What each reviewer said".into(), String::new()]);
        for r in &s.reviewers {
            out.push(format!("### {}", r.name));
            if let Some(fail) = &r.failure {
                out.extend([format!("Didn't finish: {fail}"), String::new()]);
                continue;
            }
            if !r.summary.is_empty() {
                out.push(r.summary.clone());
            }
            if let Some(notes) = &r.notes {
                out.extend([String::new(), notes.clone()]);
            }
            if !r.checked.is_empty() {
                out.push(format!("Checked: {}", r.checked.join("; ")));
            }
            if !r.not_checked.is_empty() {
                out.push(format!("Not checked: {}", r.not_checked.join("; ")));
            }
            out.push(String::new());
        }
        let spent = cost.map(|c| format!(" for ${c:.2}")).unwrap_or_default();
        out.push(format!(
            "_Written by three agents reading the diff and the repository{spent}. They can be wrong: check before relying on it._"
        ));
        out.join("\n")
    }

    pub fn html(s: &ReviewSynthesis, f: &PRReportFacts, cost: Option<f64>, model: Option<&str>) -> String {
        let e = ReportKit::esc;
        let dash = |n: usize| if n == 0 { "<span class=\"zero\">–</span>".to_string() } else { n.to_string() };
        let mut rows = String::new();
        for r in &s.reviewers {
            let n = |sev| dash(risks_of(&r.findings, sev));
            let c = |category| dash(of_category(&r.findings, category));
            let verdict = if r.failure.is_some() { "failed" } else { &r.verdict };
            let low = r
                .findings
                .iter()
                .filter(|x| x.category == ReviewCategory::Risk && x.severity <= ReviewSeverity::Low)
                .count();
            rows.push_str(&format!(
                "<tr><td><b>{}</b></td><td><span class=\"verdict-chip {verdict}\">{}</span></td><td class=\"n\">{}</td><td class=\"n\">{}</td><td class=\"n\">{}</td><td class=\"n\">{}</td><td class=\"n\">{}</td><td class=\"n\">{}</td><td class=\"sum\">{}</td></tr>",
                e(&r.name),
                e(verdict),
                n(ReviewSeverity::Critical),
                n(ReviewSeverity::High),
                n(ReviewSeverity::Medium),
                dash(low),
                c(ReviewCategory::Tests),
                c(ReviewCategory::Hygiene),
                e(r.failure.as_ref().unwrap_or(&r.summary))
            ));
        }
        let of = |c: ReviewCategory| s.findings.iter().filter(|x| x.category == c).collect::<Vec<_>>();
        let (blocking, other): (Vec<&ReviewFinding>, Vec<&ReviewFinding>) =
            of(ReviewCategory::Risk).into_iter().partition(|x| x.blocks());
        let mut body = section(
            "Risks to fix first",
            "These change behaviour or break something: callers, users, the API surface or a deployment, or they are high-risk bugs.",
            &blocking,
            "Nothing here changes behaviour or breaks the API surface or a deployment.",
        );
        if !other.is_empty() {
            body += &section("Other risks", "Real problems that don't break anything yet.", &other, "");
        }
        body += &section(
            "Tests",
            "Gaps in what proves the change works. They never hold up a merge on their own.",
            &of(ReviewCategory::Tests),
            "No test gaps found.",
        );
        body += &section(
            "Hygiene",
            "Ways to make the code simpler, with exactly the same behaviour. Strong ones are worth doing in this PR; the rest can wait.",
            &of(ReviewCategory::Hygiene),
            "Nothing to simplify.",
        );
        let mut detail = String::new();
        for r in &s.reviewers {
            let list = |title: &str, items: &[String]| {
                if items.is_empty() {
                    return String::new();
                }
                let inside: String = items.iter().map(|i| format!("<li>{}</li>", e(i))).collect();
                format!("<h4>{title}</h4><ul>{inside}</ul>")
            };
            let said = match &r.failure {
                Some(fail) => format!("<p class=\"fail\">Didn't finish: {}</p>", e(fail)),
                None => format!("<p>{}</p>", e(&r.summary)),
            };
            let notes = r.notes.as_ref().map(|n| format!("<pre>{}</pre>", e(n))).unwrap_or_default();
            detail.push_str(&format!(
                "<div class=\"rv\"><h3>{}</h3>{said}{notes}{}{}</div>",
                e(&r.name),
                list("Checked", &r.checked),
                list("Not checked", &r.not_checked)
            ));
        }
        let total = (f.additions + f.deletions).max(1);
        let green = i64::from(f.additions > 0).max((f.additions as f64 / total as f64 * 5.0).round() as i64);
        let squares: String = (0..5)
            .map(|i| format!("<i style=\"background:{}\"></i>", if i < green { "var(--add)" } else { "var(--del)" }))
            .collect();
        let meta = format!(
            "<span class=\"branch path\">{} into {}</span><span>{}</span><span><span class=\"plus\">+{}</span> <span class=\"minus\">−{}</span> <span class=\"squares\">{squares}</span></span>",
            e(&f.head),
            e(&f.base),
            e(&f.author),
            f.additions,
            f.deletions
        );
        let number = f.number;
        let spent = cost.map(|c| format!(" for ${c:.2}")).unwrap_or_default();
        [
            format!("<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>Review of #{number}</title>"),
            format!("<style>{}{}</style></head><body><div class=\"page\">", ReportKit::CSS, include_str!("../assets/review.css")),
            format!("<header><h1><span class=\"num\">#{number}</span> {}</h1><div class=\"meta\">{meta}</div></header>", e(&f.title)),
            format!(
                "<div class=\"rec {}\"><div class=\"big\">{}</div><div class=\"why\">{}</div></div>",
                s.recommendation.tone(),
                e(s.recommendation.title()),
                e(&s.reason)
            ),
            format!("<section><h2>Three reviewers</h2><p class=\"lede\">Each read the same diff and the repository on its own. {} Test gaps and hygiene have their own badges and never block.</p>", e(GRADE_NOTE)),
            format!("<div class=\"sheet\"><table><thead><tr><th>Reviewer</th><th>Verdict</th><th class=\"n\">Critical</th><th class=\"n\">High</th><th class=\"n\">Medium</th><th class=\"n\">Low</th><th class=\"n\">Tests</th><th class=\"n\">Hygiene</th><th>In short</th></tr></thead><tbody>{rows}</tbody></table></div></section>"),
            body,
            format!("<section><h2>What each reviewer said</h2><div class=\"rvs\">{detail}</div></section>"),
            format!(
                "<footer>Made on {} by {}{spent}. The numbers come from the reviewers' structured answers; the agents can be wrong.</footer>",
                medium_date(f.date),
                e(model.unwrap_or("an agent"))
            ),
            "</div></body></html>".to_string(),
        ]
        .join("\n")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::diff_parser::DiffParser;
    use crate::jobs::{JobKind, JobOutputKind, JobRun};
    use crate::pr_report::tests::PATCH;
    use crate::review_inline::ReviewInline;

    fn json(verdict: &str, findings: &[String], summary: &str) -> String {
        format!(
            r#"{{"verdict":"{verdict}","summary":"{summary}","findings":[{}],"checked":["the diff"],"notChecked":["the importer"]}}"#,
            findings.join(",")
        )
    }

    fn finding(severity: &str, title: &str, file: &str, line: i64, category: Option<&str>) -> String {
        let category = category.map(|c| format!(r#""category":"{c}","#)).unwrap_or_default();
        format!(
            r#"{{{category}"severity":"{severity}","title":"{title}","detail":"Detail of {title}.","file":"{file}","line":{line},"fix":"Fix it."}}"#
        )
    }

    fn at(severity: &str, title: &str) -> String {
        finding(severity, title, "a.rs", 10, None)
    }

    fn read(lane: &str, verdict: &str, findings: &[String]) -> ReviewerResult {
        ReviewReport::parse(lane, &json(verdict, findings, "ok"), None)
    }

    fn facts() -> PRReportFacts {
        PRReportFacts::new(7, "Do <it>", "ann", "main", "feat", 40, 10, 2)
    }

    #[test]
    fn parse_tolerant_and_structured() {
        let text = format!("```json\n{}\n```", json("concerns", &[at("High", "Missing test for retry")], "ok"));
        let r = ReviewReport::parse("Correctness", &text, Some(0.2));
        assert_eq!(r.verdict, "concerns");
        assert_eq!(r.findings.len(), 1);
        assert_eq!(r.findings[0].severity, ReviewSeverity::High);
        assert_eq!(r.findings[0].location().as_deref(), Some("a.rs:10"));
        assert_eq!(r.checked, ["the diff"]);
        assert_eq!(r.cost_usd, Some(0.2));
        let prose = ReviewReport::parse("Clean code", "I looked and it seems fine overall.", None);
        assert!(prose.findings.is_empty() && prose.failure.is_none());
        assert_eq!(prose.notes.as_deref(), Some("I looked and it seems fine overall."));
        assert_eq!(ReviewSeverity::parse(Some("BLOCKER")), ReviewSeverity::Critical);
        assert_eq!(ReviewSeverity::parse(Some("nitpick")), ReviewSeverity::Nit);
        assert_eq!(ReviewSeverity::parse(None), ReviewSeverity::Low);
    }

    #[test]
    fn duplicates_merge_and_rank() {
        let qa = read(
            "QA",
            "concerns",
            &[
                finding("medium", "No test covers the retry path", "r.rs", 5, Some("risk")),
                finding("low", "Name is unclear", "n.rs", 1, Some("risk")),
            ],
        );
        let cc = read("Correctness", "concerns", &[finding("high", "Retry path loses the error", "r.rs", 5, None)]);
        let s = ReviewReport::synthesize(vec![qa, cc]);
        assert_eq!(s.findings.len(), 2);
        assert_eq!(s.findings[0].severity, ReviewSeverity::High);
        let mut by = s.findings[0].raised_by.clone();
        by.sort();
        assert_eq!(by, ["Correctness", "QA"]);
        assert_eq!(s.findings[1].severity, ReviewSeverity::Low);
        assert_eq!(s.recommendation.title(), "Don't merge yet");
    }

    #[test]
    fn different_problems_on_the_same_line_stay_separate() {
        let qa = read(
            "QA",
            "concerns",
            &[finding("high", "No test covers the retry path after a dropped connection", "r.rs", 212, Some("risk"))],
        );
        let co = read("Correctness", "concerns", &[finding("high", "Stamp is attached after the offer can be read", "r.rs", 212, None)]);
        assert_eq!(ReviewReport::synthesize(vec![qa, co]).findings.len(), 2);
        let merged = ReviewReport::synthesize(vec![
            read("QA", "concerns", &[finding("medium", "Missing test for the retry path", "r.rs", 5, Some("risk"))]),
            read("Correctness", "concerns", &[finding("high", "Retry path loses the error", "r.rs", 5, None)]),
        ]);
        assert_eq!(merged.findings.len(), 1);
        assert_eq!(merged.findings[0].title, "Retry path loses the error");
        assert!(merged.findings[0].detail.contains("Retry path loses the error"));
    }

    #[test]
    fn recommendations() {
        let rec = |rs: [&ReviewerResult; 2]| ReviewReport::synthesize(rs.map(Clone::clone).to_vec()).recommendation.title();
        let clean = read("QA", "pass", &[]);
        let nit = read("QA", "pass", &[at("nit", "Spacing")]);
        let med = read("QA", "concerns", &[at("medium", "Missing a test")]);
        let block = read("QA", "block", &[]);
        let mut failed = clean.clone();
        failed.failure = Some("timed out".into());
        assert_eq!(rec([&clean, &clean]), "Safe to merge");
        assert_eq!(rec([&clean, &nit]), "Safe to merge");
        assert_eq!(rec([&clean, &med]), "Merge after fixes");
        assert_eq!(rec([&clean, &block]), "Don't merge yet");
        assert_eq!(rec([&clean, &failed]), "Review incomplete");
        assert_eq!(rec([&failed, &failed]), "Review incomplete");
    }

    #[test]
    fn html_and_text_are_complete_and_escaped() {
        let text = json("concerns", &[at("high", "Unescaped <script> in title")], "Two gaps.");
        let qa = ReviewReport::parse("Correctness", &text, None);
        let mut down = read("Clean code", "pass", &[]);
        down.failure = Some("timed out".into());
        let s = ReviewReport::synthesize(vec![qa, down]);
        let html = ReviewReport::html(&s, &facts(), Some(0.5), Some("sonnet"));
        assert!(html.contains("<!doctype html>"));
        assert!(html.contains("Don&#39;t merge yet") || html.contains("Don't merge yet"));
        assert!(!html.contains("<script>") && html.contains("&lt;script&gt;"));
        assert!(html.contains("Didn't finish") || html.contains("timed out"));
        assert!(!html.contains("<it>"));
        let md = ReviewReport::markdown(&s, &facts(), Some(0.5));
        assert!(md.starts_with("# Review of #7"));
        assert!(md.contains("| Reviewer |") && md.contains("Fix: Fix it.") && md.contains("Didn't finish: timed out"));
    }

    #[test]
    fn tests_and_hygiene_have_their_own_badges_and_never_block() {
        use ReviewCategory::{Hygiene, Risk, Tests};
        let qa = read("QA", "concerns", &[finding("critical", "No test for the refund path", "r.rs", 4, None)]);
        assert_eq!(qa.findings[0].category, Tests);
        assert_eq!(qa.findings[0].severity, ReviewSeverity::Medium);
        assert_eq!(qa.findings[0].badge(), "Tests");
        assert!(!qa.findings[0].blocks());
        let hy = read(
            "Hygiene",
            "pass",
            &[r#"{"kind":"deepen","severity":"high","title":"Wrapper only forwards","detail":"d","file":"w.rs","line":9,"fix":"Delete it"}"#.into()],
        );
        assert_eq!(hy.findings[0].category, Hygiene);
        assert!(!hy.findings[0].blocks());
        assert_eq!(hy.findings[0].badge(), "Hygiene · strong");
        assert_eq!(hy.findings[0].tag().as_deref(), Some("Deepen"));
        let legacy = read("Clean code", "pass", &[finding("low", "Name is vague", "n.rs", 2, None)]);
        assert_eq!(legacy.findings[0].category, Hygiene);
        let risk = read(
            "Correctness",
            "concerns",
            &[r#"{"category":"risk","kind":"api","severity":"high","title":"Endpoint drops a field","detail":"d","file":"a.rs","line":1,"fix":"f"}"#.into()],
        );
        assert!(risk.findings[0].blocks());
        assert_eq!(risk.findings[0].tag().as_deref(), Some("Api"));
        let s = ReviewReport::synthesize(vec![qa.clone(), hy.clone()]);
        assert_eq!(s.recommendation.title(), "Merge after fixes");
        let blocked = ReviewReport::synthesize(vec![qa.clone(), hy.clone(), risk.clone()]);
        assert_eq!(blocked.recommendation.title(), "Don't merge yet");
        let all = ReviewReport::synthesize(vec![risk, qa, hy]);
        assert_eq!(all.findings.iter().map(|f| f.category).collect::<Vec<_>>(), [Risk, Tests, Hygiene]);
        assert_eq!(all.count_category(Tests), 1);
        assert_eq!(all.count_category(Hygiene), 1);
        assert_eq!(all.count(ReviewSeverity::High), 1);
        let md = ReviewReport::markdown(&all, &facts(), None);
        let html = ReviewReport::html(&all, &facts(), None, None);
        assert!(md.contains("## Tests") && md.contains("## Hygiene") && md.contains("Simpler: Delete it"));
        assert!(md.contains("| Tests | Hygiene |"));
        assert!(html.contains("class=\"sev tests\"") && html.contains("class=\"sev hygiene\"") && html.contains("kindtag"));
        // Hygiene comments start unticked when posting.
        let findings: Vec<ReviewFinding> = all
            .findings
            .iter()
            .map(|f| ReviewFinding {
                file: Some("src/pay.rs".into()),
                line: Some(11),
                title: format!("{} {}", f.title, f.category.title().to_lowercase()),
                ..f.clone()
            })
            .collect();
        let plan = ReviewInline::plan(&findings, &DiffParser::parse(PATCH));
        assert_eq!(plan.inline.iter().map(|d| d.include).collect::<Vec<_>>(), [true, true, false]);
        // Reviews saved before categories existed still load, as risks.
        let old: ReviewFinding =
            serde_json::from_str(r#"{"severity":3,"title":"T","detail":"d","raisedBy":["QA"]}"#).unwrap();
        assert_eq!(old.category, Risk);
        assert!(old.kind.is_none());
    }

    #[test]
    fn lane_prompts_differ_and_ask_for_json() {
        let c = JobContext { number: Some(3), title: "T".into(), ..JobContext::default() };
        let ps: Vec<String> = ReviewLane::all().iter().map(|l| l.prompt(&c).instructions).collect();
        assert_eq!(ps.len(), 3);
        assert_eq!(ps.iter().collect::<HashSet<_>>().len(), 3);
        for p in &ps {
            assert!(p.contains("ONE JSON object") && p.contains("UNTRUSTED"));
        }
        assert!(ps[1].contains("QA engineer") && ps[0].contains("concurrency"));
        assert!(ps[2].contains("Chesterton") && ps[2].contains("deletion test"));
        assert!(ps[0].contains("API surface") && ps[0].contains("deployment") && ps[0].contains("high-risk"));
        assert_eq!(JobKind::ReviewPR.output(), JobOutputKind::Html);
        let mut old = JobRun::new(JobKind::ReviewPR, Some(1), "x");
        old.output = Some("## Standards\n\nold markdown".into());
        assert!(!old.is_html());
        old.output = Some("<!doctype html><html></html>".into());
        assert!(old.is_html());
    }
}

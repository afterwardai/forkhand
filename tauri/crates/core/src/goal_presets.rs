//! `GoalPresets.swift`: goals worth starting from, whose prompt names the stages so the planner assigns each to the right agent.

use serde::Serialize;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize)]
pub struct GoalPreset {
    pub id: &'static str,
    pub title: &'static str,
    pub help: &'static str,
    pub prompt: &'static str,
}

pub struct GoalPresets;

impl GoalPresets {
    pub const ALL: [GoalPreset; 2] = [
        GoalPreset {
            id: "security-sweep",
            title: "Security sweep",
            help: "Hire the Security team first, so each stage has its agent.",
            prompt: "Run a security review of this repository in stages, using the Security Scanner, Security Investigator, Security Revalidator and Security Fixer. 1. Scan for the places worth a closer look and list them. 2. Investigate each place in turn and write findings with severity and the path from attacker input to harm. 3. Re-check every finding and drop the false ones, and name an owner for each that remains. 4. Fix the critical and high findings one at a time, each with a test that failed first. Leave medium and low findings as a report. Stay within the cost limit.",
        },
        GoalPreset {
            id: "marketing-audit",
            title: "Marketing audit",
            help: "Hire the Marketing team first, and add its skills.",
            prompt: "Audit how this product is marketed, using the Product Marketer, Conversion Copywriter, SEO and AI Search, and Lifecycle and Growth agents. 1. Write or update the product marketing context in .agents/product-marketing.md from what the code, docs and site say, and list what a person must confirm. 2. Review the homepage and pricing page for conversion and propose the three changes that matter most, with a test for each. 3. Audit the site for search and AI-answer visibility. 4. Draft the welcome email sequence in docs/marketing/. Nothing is published or sent.",
        },
    ];
}

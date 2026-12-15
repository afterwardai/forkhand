//! The journal of events and the state rebuilt from it.
//!
//! `apply` is the only way state changes, so the rules live here: an item advances only
//! on a passing measurement or a person's approval, gates hold it, and money is reserved
//! before it is spent.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::pack::{Action, Check, Pack};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "event", rename_all = "snake_case")]
pub enum Event {
    Created {
        item: String,
        title: String,
        fields: BTreeMap<String, String>,
        day: u32,
    },
    /// Money set aside before a step starts.
    Reserved {
        item: String,
        cents: u64,
        day: u32,
    },
    /// What a step really cost. `day` is the day of its reservation.
    Settled {
        item: String,
        reserved: u64,
        actual: u64,
        day: u32,
    },
    /// Files the current stage changed.
    Changed {
        item: String,
        paths: Vec<String>,
    },
    /// The work needs something only a person may allow.
    Wants {
        item: String,
        action: Action,
    },
    /// What the engine measured for the current stage's check.
    Measured {
        item: String,
        reading: Reading,
    },
    Approved {
        item: String,
        why: Why,
    },
    Stopped {
        item: String,
        reason: String,
    },
}

/// A measurement the engine took itself.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Reading {
    ExitCode(i32),
    Count(u64),
}

/// Why an item waits for a person.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Why {
    Gate(String),
    Action(Action),
    OutOfTries,
    /// The stage's check is a person's approval.
    Stage(String),
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct Item {
    pub title: String,
    pub fields: BTreeMap<String, String>,
    pub created: u32,
    /// Index into the pack's stages; equal to their number when done.
    pub stage: usize,
    pub failures: u8,
    pub waiting: Vec<Why>,
    pub spent_cents: u64,
    pub reserved_cents: u64,
    pub stopped: Option<String>,
}

#[derive(Debug, PartialEq, Eq)]
pub enum Next<'a> {
    Run { stage: &'a str },
    Ask(Why),
    OutOfBudget,
    Expired,
    Stopped,
    Done,
}

#[derive(Debug, PartialEq, Eq, thiserror::Error)]
pub enum Refused {
    #[error("no such item")]
    Unknown,
    #[error("that item already exists")]
    Exists,
    #[error("\"{0}\" is required")]
    Missing(String),
    #[error("the item is stopped or done")]
    Closed,
    #[error("the item is waiting for approval")]
    Waiting,
    #[error("over the {0} budget")]
    Budget(&'static str),
    #[error("the item has expired")]
    Expired,
    #[error("that reading does not answer this stage's check")]
    WrongReading,
    #[error("nothing was waiting for that")]
    NotAsked,
    #[error("more settled than was reserved")]
    NotReserved,
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct State {
    pub items: BTreeMap<String, Item>,
    /// Spent plus still reserved, per day.
    pub days: BTreeMap<u32, u64>,
}

impl State {
    /// Rebuilds state from a journal.
    pub fn replay(pack: &Pack, journal: &[Event]) -> Result<State, Refused> {
        let mut state = State::default();
        for event in journal {
            state.apply(pack, event)?;
        }
        Ok(state)
    }

    /// Applies one event, or refuses it and changes nothing.
    pub fn apply(&mut self, pack: &Pack, event: &Event) -> Result<(), Refused> {
        match event {
            Event::Created {
                item,
                title,
                fields,
                day,
            } => {
                if self.items.contains_key(item) {
                    return Err(Refused::Exists);
                }
                if let Some(missing) = pack
                    .requires
                    .iter()
                    .find(|r| fields.get(*r).is_none_or(|v| v.trim().is_empty()))
                {
                    return Err(Refused::Missing(missing.clone()));
                }
                let mut new = Item {
                    title: title.clone(),
                    fields: fields.clone(),
                    created: *day,
                    ..Item::default()
                };
                enter(&mut new, pack);
                self.items.insert(item.clone(), new);
            }
            Event::Reserved { item, cents, day } => {
                let today = self.days.get(day).copied().unwrap_or(0);
                let it = self.open(pack, item)?;
                if !it.waiting.is_empty() {
                    return Err(Refused::Waiting);
                }
                if expired(pack, it, *day) {
                    return Err(Refused::Expired);
                }
                let b = pack.budget;
                if *cents > b.per_step_cents {
                    return Err(Refused::Budget("step"));
                }
                if it
                    .spent_cents
                    .saturating_add(it.reserved_cents)
                    .saturating_add(*cents)
                    > b.per_item_cents
                {
                    return Err(Refused::Budget("item"));
                }
                if today.saturating_add(*cents) > b.per_day_cents {
                    return Err(Refused::Budget("day"));
                }
                it.reserved_cents += cents;
                self.days.insert(*day, today + cents);
            }
            // Allowed on closed items: the money is already gone and must be counted.
            Event::Settled {
                item,
                reserved,
                actual,
                day,
            } => {
                let it = self.items.get_mut(item).ok_or(Refused::Unknown)?;
                let today = self.days.get(day).copied().unwrap_or(0);
                if *reserved > it.reserved_cents || *reserved > today {
                    return Err(Refused::NotReserved);
                }
                it.reserved_cents -= reserved;
                it.spent_cents = it.spent_cents.saturating_add(*actual);
                self.days
                    .insert(*day, (today - reserved).saturating_add(*actual));
            }
            Event::Changed { item, paths } => {
                let it = self.open(pack, item)?;
                for reason in pack.gate_for(paths) {
                    ask(it, Why::Gate(reason.to_string()));
                }
            }
            Event::Wants { item, action } => ask(self.open(pack, item)?, Why::Action(*action)),
            Event::Measured { item, reading } => {
                let it = self.open(pack, item)?;
                if !it.waiting.is_empty() {
                    return Err(Refused::Waiting);
                }
                let stage = &pack.stages[it.stage];
                let passed = match (&stage.check, reading) {
                    (Check::ExitZero { .. }, Reading::ExitCode(code)) => *code == 0,
                    (Check::Count { at_least, .. }, Reading::Count(n)) => n >= at_least,
                    _ => return Err(Refused::WrongReading),
                };
                if passed {
                    advance(it, pack);
                } else {
                    // A count that is still climbing is not a failed try.
                    if matches!(reading, Reading::ExitCode(_)) {
                        it.failures = it.failures.saturating_add(1);
                        if it.failures >= stage.tries {
                            ask(it, Why::OutOfTries);
                        }
                    }
                }
            }
            Event::Approved { item, why } => {
                let it = self.open(pack, item)?;
                let stage = &pack.stages[it.stage];
                if let Why::Stage(name) = why {
                    if !matches!(stage.check, Check::Approval) || *name != stage.name {
                        return Err(Refused::NotAsked);
                    }
                    if !it.waiting.is_empty() {
                        return Err(Refused::Waiting);
                    }
                    advance(it, pack);
                } else {
                    let at = it
                        .waiting
                        .iter()
                        .position(|w| w == why)
                        .ok_or(Refused::NotAsked)?;
                    it.waiting.remove(at);
                    if *why == Why::OutOfTries {
                        it.failures = 0;
                    }
                }
            }
            Event::Stopped { item, reason } => {
                self.open(pack, item)?.stopped = Some(reason.clone())
            }
        }
        Ok(())
    }

    /// What the daemon should do with an item now.
    pub fn next<'a>(&self, pack: &'a Pack, item: &str, day: u32) -> Result<Next<'a>, Refused> {
        let it = self.items.get(item).ok_or(Refused::Unknown)?;
        if it.stopped.is_some() {
            return Ok(Next::Stopped);
        }
        let Some(stage) = pack.stages.get(it.stage) else {
            return Ok(Next::Done);
        };
        if expired(pack, it, day) {
            return Ok(Next::Expired);
        }
        if let Some(why) = it.waiting.first() {
            return Ok(Next::Ask(why.clone()));
        }
        if matches!(stage.check, Check::Approval) {
            return Ok(Next::Ask(Why::Stage(stage.name.clone())));
        }
        let b = pack.budget;
        let today = self.days.get(&day).copied().unwrap_or(0);
        if it.spent_cents.saturating_add(it.reserved_cents) >= b.per_item_cents
            || today >= b.per_day_cents
        {
            return Ok(Next::OutOfBudget);
        }
        Ok(Next::Run { stage: &stage.name })
    }

    fn open(&mut self, pack: &Pack, item: &str) -> Result<&mut Item, Refused> {
        let it = self.items.get_mut(item).ok_or(Refused::Unknown)?;
        if it.stopped.is_some() || it.stage >= pack.stages.len() {
            return Err(Refused::Closed);
        }
        Ok(it)
    }
}

fn expired(pack: &Pack, item: &Item, day: u32) -> bool {
    pack.expires_after_days
        .is_some_and(|days| day.saturating_sub(item.created) > days)
}

fn ask(item: &mut Item, why: Why) {
    if !item.waiting.contains(&why) {
        item.waiting.push(why);
    }
}

fn advance(item: &mut Item, pack: &Pack) {
    item.stage += 1;
    item.failures = 0;
    enter(item, pack);
}

fn enter(item: &mut Item, pack: &Pack) {
    if let Some(action) = pack.stages.get(item.stage).and_then(|s| s.wants) {
        ask(item, Why::Action(action));
    }
}

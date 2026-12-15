//! The generic engine: packs describe the work, the journal records what happened,
//! and `State` enforces the rules no pack can switch off.
//!
//! Pure logic only. Running agents, commands and measurements belongs to the daemon.
//! Money is in US cents and days are day numbers supplied by the caller.

mod pack;
mod state;

pub use pack::{Action, Budget, Check, Gate, Pack, PackError, Run, Stage};
pub use state::{Event, Item, Next, Reading, Refused, State, Why};

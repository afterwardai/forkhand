//! Port of `SaveCoalescer.swift`.

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

/// Work handed to a scheduler.
pub type Work = Box<dyn FnOnce() + Send>;
/// Runs the work after the delay. Replaceable so tests can drive time by hand.
pub type Scheduler = Box<dyn Fn(Duration, Work) + Send + Sync>;

/// Turns a burst of "please save" requests into at most one save per `interval`.
///
/// The first request starts a timer; requests that arrive while it runs are folded into it, so a stream of changes saves once a second
/// (never later than that, however long the stream lasts) and a single change still saves soon. `flush()` saves at once when a save is
/// waiting, for the moments the app is about to stop (quit, background).
///
/// The Swift default scheduler is the main queue; here it is a timer thread, so `perform` must be safe to call from any thread.
pub struct SaveCoalescer {
    interval: Duration,
    schedule: Scheduler,
    inner: Arc<Inner>,
}

struct Inner {
    perform: Box<dyn Fn() + Send + Sync>,
    state: Mutex<State>,
    saves: AtomicU64,
}

#[derive(Default)]
struct State {
    waiting: bool,
    epoch: u64,
}

impl Inner {
    fn state(&self) -> MutexGuard<'_, State> {
        // The state is two plain fields, valid whatever a panicking thread was doing.
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn save(&self) {
        self.saves.fetch_add(1, Ordering::SeqCst);
        (self.perform)();
    }

    fn fire(&self, mine: u64) {
        {
            let mut s = self.state();
            if !s.waiting || s.epoch != mine {
                return; // flushed in the meantime
            }
            s.waiting = false;
        }
        self.save();
    }
}

impl SaveCoalescer {
    /// The Swift default interval is one second.
    pub fn new(interval: Duration, perform: impl Fn() + Send + Sync + 'static) -> Self {
        let timer: Scheduler = Box::new(|delay, work| {
            std::thread::spawn(move || {
                std::thread::sleep(delay);
                work();
            });
        });
        Self::with_scheduler(interval, timer, perform)
    }

    pub fn with_scheduler(interval: Duration, schedule: Scheduler, perform: impl Fn() + Send + Sync + 'static) -> Self {
        let inner = Arc::new(Inner { perform: Box::new(perform), state: Mutex::default(), saves: AtomicU64::new(0) });
        Self { interval, schedule, inner }
    }

    pub fn interval(&self) -> Duration {
        self.interval
    }

    /// How many times `perform` has run.
    pub fn saves(&self) -> u64 {
        self.inner.saves.load(Ordering::SeqCst)
    }

    /// True while a save has been asked for and not yet done.
    pub fn has_pending(&self) -> bool {
        self.inner.state().waiting
    }

    /// Asks for a save. Cheap to call as often as you like.
    pub fn request(&self) {
        let mine = {
            let mut s = self.inner.state();
            if s.waiting {
                return;
            }
            s.waiting = true;
            s.epoch += 1;
            s.epoch
        };
        let inner = Arc::downgrade(&self.inner);
        (self.schedule)(
            self.interval,
            Box::new(move || {
                if let Some(inner) = inner.upgrade() {
                    inner.fire(mine);
                }
            }),
        );
    }

    /// Saves now if one is waiting. The timer that was running does nothing when it comes up.
    pub fn flush(&self) {
        {
            let mut s = self.inner.state();
            if !s.waiting {
                return;
            }
            s.waiting = false;
            s.epoch += 1;
        }
        self.inner.save();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A clock that only moves when the test says so.
    #[derive(Default)]
    struct Clock {
        now: Duration,
        timers: Vec<(Duration, Work)>,
    }

    fn advance(clock: &Mutex<Clock>, to: Duration) {
        loop {
            let work = {
                let mut c = clock.lock().unwrap();
                let due = (0..c.timers.len()).filter(|&i| c.timers[i].0 <= to).min_by_key(|&i| c.timers[i].0);
                let Some(i) = due else {
                    c.now = to;
                    return;
                };
                let (at, work) = c.timers.remove(i);
                c.now = at;
                work
            };
            work();
        }
    }

    fn make() -> (Arc<Mutex<Clock>>, Arc<AtomicU64>, SaveCoalescer) {
        let clock = Arc::new(Mutex::new(Clock::default()));
        let done = Arc::new(AtomicU64::new(0));
        let (timers, count) = (clock.clone(), done.clone());
        let schedule: Scheduler = Box::new(move |delay, work| {
            let mut c = timers.lock().unwrap();
            let at = c.now + delay;
            c.timers.push((at, work));
        });
        let c = SaveCoalescer::with_scheduler(Duration::from_secs(1), schedule, move || {
            count.fetch_add(1, Ordering::SeqCst);
        });
        (clock, done, c)
    }

    const fn secs(s: u64) -> Duration {
        Duration::from_secs(s)
    }

    #[test]
    fn a_stream_of_requests_saves_once_per_interval() {
        let (clock, done, c) = make();
        // 500 changes over ten seconds
        for i in 0..500 {
            advance(&clock, Duration::from_millis(i * 20));
            c.request();
        }
        advance(&clock, secs(12));
        assert_eq!(done.load(Ordering::SeqCst), 10);
        assert_eq!(c.saves(), 10);
        assert!(!c.has_pending());
    }

    #[test]
    fn one_request_saves_after_the_interval() {
        let (clock, done, c) = make();
        c.request();
        advance(&clock, Duration::from_millis(500));
        assert_eq!(done.load(Ordering::SeqCst), 0);
        assert!(c.has_pending());
        advance(&clock, secs(1));
        assert_eq!(done.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn flush_saves_at_once_and_the_timer_then_does_nothing() {
        let (clock, done, c) = make();
        c.request();
        c.flush();
        assert_eq!(done.load(Ordering::SeqCst), 1);
        advance(&clock, secs(5));
        assert_eq!(done.load(Ordering::SeqCst), 1);
        c.flush(); // nothing waiting
        assert_eq!(done.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn a_request_after_a_flush_starts_a_fresh_timer() {
        let (clock, done, c) = make();
        c.request();
        c.flush();
        c.request();
        advance(&clock, secs(1));
        assert_eq!(done.load(Ordering::SeqCst), 2);
    }
}

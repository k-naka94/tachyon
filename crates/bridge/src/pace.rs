//! How fast a transfer is going, when it will end, and how its sound should build towards that.

use std::time::{Duration, Instant};

/// Nothing arriving for this long means something is wrong.
pub const STALL: Duration = Duration::from_secs(4);
/// The last stretch, in seconds, in which the sound rises to its end.
const FINALE: f64 = 6.0;
/// Transfers shorter than this are over before a build-up would make sense.
const QUICK: f64 = 2.5;

#[derive(Debug, Default, Clone, Copy, PartialEq, serde::Serialize)]
pub struct Beat {
    /// Bytes per second, or 0 while it isn't known yet.
    pub speed: u64,
    /// How loud the build-up is, from 0 to 1.
    pub pull: f32,
    /// How far it has risen, from 0 to 1.
    pub rise: f32,
}

#[derive(Debug, Default)]
pub struct Pace {
    /// When it began, and the point the speed was last measured from.
    start: Option<Instant>,
    from: Option<(Instant, u64)>,
    /// The most that has arrived, when that last grew, and the whole size.
    moved: Option<(Instant, u64)>,
    total: u64,
    rate: f64,
}

impl Pace {
    /// Notes that bytes moved. Cheap enough to call for every piece.
    pub fn moved(&mut self, now: Instant, done: u64, total: u64) {
        self.total = total;
        if self.moved.is_none_or(|(_, most)| done > most) {
            self.moved = Some((now, done));
        }
    }

    pub fn beat(&mut self, now: Instant) -> Beat {
        let Some((_, done)) = self.moved else {
            return Beat::default();
        };
        let start = *self.start.get_or_insert(now);
        let (at, before) = *self.from.get_or_insert((now, done));
        let span = (now - at).as_secs_f64();
        if span >= 0.25 {
            let fresh = (done - before) as f64 / span;
            let share = if self.rate > 0.0 {
                1.0 - (-span / 1.5).exp()
            } else {
                1.0
            };
            self.rate += (fresh - self.rate) * share;
            self.from = Some((now, done));
        }
        if self.rate < 1.0 {
            return Beat::default();
        }
        let left = self.total.saturating_sub(done) as f64 / self.rate;
        let whole = (now - start).as_secs_f64() + left;
        let part = done as f64 / self.total.max(1) as f64;
        // Eases in, so a transfer just over the limit gets only a hint of it.
        let room = ((whole - QUICK) / 3.0).clamp(0.0, 1.0);
        let near = (1.0 - left / FINALE).clamp(0.0, 1.0);
        let rise = near * near * (3.0 - 2.0 * near);
        Beat {
            speed: self.rate as u64,
            pull: (room * (0.2 + 0.12 * part + 0.68 * rise)) as f32,
            rise: rise as f32,
        }
    }

    /// True once if nothing has moved for a while. It measures afresh from there.
    pub fn stalled(&mut self, now: Instant) -> bool {
        let quiet = self
            .moved
            .is_some_and(|(at, done)| done < self.total && now - at >= STALL);
        if quiet {
            self.reset();
        }
        quiet
    }

    pub fn reset(&mut self) {
        *self = Self::default();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Plays a steady transfer and returns every beat with its time.
    fn play(seconds: f64, total: u64) -> Vec<(f64, Beat)> {
        let (zero, mut pace) = (Instant::now(), Pace::default());
        let steps = (seconds / 0.06).ceil() as u32;
        (0..=steps)
            .map(|i| {
                let t = seconds * f64::from(i) / f64::from(steps);
                let now = zero + Duration::from_secs_f64(t);
                pace.moved(now, (total as f64 * t / seconds) as u64, total);
                (t, pace.beat(now))
            })
            .collect()
    }

    #[test]
    fn a_quick_send_has_no_build_up() {
        for seconds in [0.2, 1.0, 2.4] {
            assert!(play(seconds, 80_000_000).iter().all(|(_, b)| b.pull == 0.0));
        }
    }

    #[test]
    fn a_longer_send_builds_and_peaks_at_the_end() {
        for seconds in [8.0, 60.0, 900.0] {
            let beats = play(seconds, 5_000_000_000);
            let end = beats.last().unwrap().1;
            assert!(end.pull > 0.95 && end.rise > 0.95, "{seconds}: {end:?}");
            let steady = &beats[10..];
            for pair in steady.windows(2) {
                let step = pair[1].1.pull - pair[0].1.pull;
                assert!((-0.01..0.12).contains(&step), "{seconds}: jumped by {step}");
            }
        }
        // A long one stays low until the last few seconds.
        let calm = |(t, b): &(f64, Beat)| *t > 890.0 || b.pull < 0.35 && b.rise == 0.0;
        assert!(play(900.0, 5_000_000_000).iter().all(calm));
    }

    #[test]
    fn a_stall_is_told_once_and_never_when_complete() {
        let (zero, mut pace) = (Instant::now(), Pace::default());
        let at = |s| zero + Duration::from_secs(s);
        assert!(!pace.stalled(at(9)));
        pace.moved(at(10), 5, 10);
        assert!(!pace.stalled(at(13)));
        assert!(pace.stalled(at(14)));
        assert!(!pace.stalled(at(20)));
        pace.moved(at(21), 10, 10);
        assert!(!pace.stalled(at(99)));
    }
}

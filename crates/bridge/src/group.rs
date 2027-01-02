//! Sending the same things to one device or to several at once, seen as one transfer.

use std::sync::Mutex;

use serde::Serialize;
use tachyon_core::DeviceId;

use crate::Event;

/// One device, as the window shows it.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Part {
    pub id: DeviceId,
    pub name: String,
    /// One of: reaching, waiting, sending, lost, sent, or why it wasn't sent.
    pub state: &'static str,
    pub percent: u8,
}

#[derive(Debug)]
struct Line {
    id: DeviceId,
    name: String,
    state: &'static str,
    done: u64,
    total: u64,
    /// How it ended, and what to say if it wasn't sent.
    end: Option<Result<(), (&'static str, String)>>,
}

/// Bytes across all devices. `moving` leaves out those nobody has accepted yet, because
/// waiting for a person isn't a stalled connection.
pub struct Sum {
    pub moved: u64,
    pub moving: u64,
    pub whole: u64,
}

#[derive(Debug)]
struct Inner {
    lines: Vec<Line>,
    asked: bool,
    shown: Vec<Part>,
}

#[derive(Debug)]
pub struct Group(Mutex<Inner>);

impl Group {
    pub fn new(devices: impl Iterator<Item = (DeviceId, String)>) -> Self {
        let line = |(id, name)| Line {
            id,
            name,
            state: "reaching",
            done: 0,
            total: 0,
            end: None,
        };
        Self(Mutex::new(Inner {
            lines: devices.map(line).collect(),
            asked: false,
            shown: Vec::new(),
        }))
    }

    /// True for the first one that asks, while nothing is being sent yet.
    pub fn waiting(&self, n: usize) -> bool {
        let mut me = self.0.lock().unwrap();
        me.lines[n].state = "waiting";
        !std::mem::replace(&mut me.asked, true)
    }

    pub fn moved(&self, n: usize, done: u64, total: u64) -> Sum {
        let mut me = self.0.lock().unwrap();
        me.asked = true;
        let line = &mut me.lines[n];
        (line.state, line.done, line.total) = ("sending", done, total);
        let (mut sum, mut waiting) = ((0, 0), 0);
        for line in &me.lines {
            match (&line.end, line.total) {
                // What a device got before it dropped out still counts as moved.
                (Some(Err(_)), _) => sum = (sum.0 + line.done, sum.1 + line.done),
                (None, 0) if line.state != "sending" => waiting += 1,
                _ => sum = (sum.0 + line.done, sum.1 + line.total),
            }
        }
        Sum {
            moved: sum.0,
            moving: sum.1,
            whole: sum.1 + waiting * total,
        }
    }

    /// True if there is nobody else, so the whole transfer has lost its connection.
    pub fn lost(&self, n: usize) -> bool {
        let mut me = self.0.lock().unwrap();
        me.lines[n].state = "lost";
        me.lines.len() == 1
    }

    pub fn ended(&self, n: usize, end: Result<(), (&'static str, String)>) {
        let mut me = self.0.lock().unwrap();
        let line = &mut me.lines[n];
        line.state = match &end {
            Ok(()) => "sent",
            Err((why, _)) => why,
        };
        line.end = Some(end);
    }

    /// What to show about each device. Nothing if there is only one, or nothing changed.
    pub fn parts(&self) -> Option<Vec<Part>> {
        let mut me = self.0.lock().unwrap();
        let part = |line: &Line| Part {
            id: line.id,
            name: line.name.clone(),
            state: line.state,
            percent: match line.state {
                "sent" => 100,
                _ if line.total == 0 => 0,
                _ => (line.done.min(line.total) as f64 / line.total as f64 * 100.0) as u8,
            },
        };
        let parts: Vec<_> = me.lines.iter().map(part).collect();
        if parts.len() < 2 || parts == me.shown {
            return None;
        }
        me.shown = parts.clone();
        Some(parts)
    }

    /// The person took it back.
    pub fn stopped(&self) -> Event {
        let me = self.0.lock().unwrap();
        let (got, missing) = me.split();
        let text = if got.is_empty() {
            "Cancelled. Everything is back.".into()
        } else {
            format!(
                "Cancelled. {} already got it. Everything is back.",
                names(&got)
            )
        };
        Event::NotSent {
            why: "cancelled",
            text,
            missing: missing.iter().map(|l| l.id).collect(),
        }
    }

    pub fn outcome(&self) -> Event {
        let me = self.0.lock().unwrap();
        let (got, missing) = me.split();
        if missing.is_empty() {
            return Event::Sent;
        }
        let ids = missing.iter().map(|l| l.id).collect();
        let why = |l: &Line| match &l.end {
            Some(Err((why, text))) => (*why, text.clone()),
            _ => ("failed", "Something went wrong.".into()),
        };
        if let [only] = &me.lines[..] {
            let (why, text) = why(only);
            return Event::NotSent {
                why,
                text,
                missing: ids,
            };
        }
        let mut text = if got.is_empty() {
            String::new()
        } else {
            format!("{} got it. ", names(&got))
        };
        // People who gave the same answer share a sentence.
        let mut said: Vec<&str> = Vec::new();
        for line in &missing {
            let (reason, _) = why(line);
            if said.contains(&reason) {
                continue;
            }
            said.push(reason);
            let same: Vec<_> = missing
                .iter()
                .copied()
                .filter(|l| why(l).0 == reason)
                .collect();
            let who = names(&same);
            text += &match reason {
                "declined" => format!("{who} declined. "),
                "no_answer" => format!("{who} didn't answer. "),
                "no_space" => format!("Not enough free space on {who}. "),
                "changed" => format!("The files changed while going to {who}. "),
                "lost" => format!("Lost the connection to {who}. "),
                _ => format!("Couldn't send to {who}. "),
            };
        }
        text += if got.is_empty() {
            "Everything is back."
        } else {
            "Send again to try only them."
        };
        Event::NotSent {
            why: if got.is_empty() { said[0] } else { "some" },
            text,
            missing: ids,
        }
    }
}

impl Inner {
    fn split(&self) -> (Vec<&Line>, Vec<&Line>) {
        self.lines
            .iter()
            .partition(|l| matches!(l.end, Some(Ok(()))))
    }
}

fn names(lines: &[&Line]) -> String {
    let all: Vec<_> = lines.iter().map(|l| l.name.as_str()).collect();
    match &all[..] {
        [] => String::new(),
        [one] => (*one).into(),
        [a, b, rest @ ..] if rest.len() > 1 => format!("{a}, {b} and {} others", rest.len()),
        [most @ .., last] => format!("{} and {last}", most.join(", ")),
    }
}

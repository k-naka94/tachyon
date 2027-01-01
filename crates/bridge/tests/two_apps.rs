//! Two copies of the app on one machine: find, pair, send, accept, decline, time out, cancel.

use std::{
    fs,
    path::Path,
    sync::mpsc::{channel, Receiver},
    time::{Duration, Instant},
};

use lan_drop_bridge::{App, Command, Config, Event};

fn open(dir: &Path, name: &str, port: u16) -> (App, Receiver<Event>) {
    let (tx, rx) = channel();
    let config = Config {
        settings: dir.join(name).join("settings"),
        folder: dir.join(name).join("in"),
        name: Some(name.into()),
        port: Some(port),
        wait: Some(2),
    };
    let app = App::start(config, move |e| drop(tx.send(e))).unwrap();
    (app, rx)
}

fn until<T>(rx: &Receiver<Event>, mut pick: impl FnMut(&Event) -> Option<T>) -> T {
    let end = Instant::now() + Duration::from_secs(15);
    let mut seen = Vec::new();
    loop {
        match rx.recv_timeout(end.saturating_duration_since(Instant::now())) {
            Ok(event) => match pick(&event) {
                Some(found) => return found,
                None => seen.push(event),
            },
            Err(_) => panic!("never happened. Saw {seen:#?}"),
        }
    }
}

#[test]
fn find_pair_and_send() {
    let tmp = tempfile::tempdir().unwrap();
    let (a, on_a) = open(tmp.path(), "Desk", 47931);
    let (b, on_b) = open(tmp.path(), "Lap", 47932);

    b.run(Command::ShowCode);
    let code = until(&on_b, |e| match e {
        Event::Code { code, .. } => Some(code.clone()),
        _ => None,
    });
    let at = until(&on_a, |e| match e {
        Event::Devices { others, .. } => others
            .iter()
            .find(|o| o.name == "Lap" && o.pairing)
            .map(|o| o.at.clone()),
        _ => None,
    });
    a.run(Command::Pair {
        at: at.clone(),
        code: "aaaa-aaaa-aaaa".into(),
    });
    until(&on_a, |e| {
        matches!(e, Event::NotPaired { .. }).then_some(())
    });
    a.run(Command::Pair { at, code });
    let lap = until(&on_a, |e| match e {
        Event::Paired { id, name } if name == "Lap" => Some(*id),
        _ => None,
    });
    until(&on_b, |e| matches!(e, Event::Paired { .. }).then_some(()));
    until(&on_a, |e| match e {
        Event::Devices { paired, .. } => paired.iter().any(|d| d.near).then_some(()),
        _ => None,
    });

    let file = tmp.path().join("hello.txt");
    fs::write(&file, "hi").unwrap();
    let send = || {
        a.run(Command::Send {
            to: lap,
            paths: vec![file.clone()],
        })
    };
    let asked = || {
        until(&on_b, |e| match e {
            Event::Offer { offer, .. } => Some(*offer),
            _ => None,
        })
    };
    let why = || {
        until(&on_a, |e| match e {
            Event::NotSent { why, .. } => Some(*why),
            Event::Sent => Some("sent"),
            _ => None,
        })
    };
    let arrived = tmp.path().join("Lap/in/hello.txt");

    send();
    b.run(Command::Answer {
        offer: asked(),
        accept: false,
    });
    assert_eq!(why(), "declined");

    send();
    let offer = asked();
    assert_eq!(why(), "no_answer");
    until(&on_b, |e| {
        matches!(e, Event::Withdrawn { offer: o } if *o == offer).then_some(())
    });
    // Saying yes too late must not save anything.
    b.run(Command::Answer {
        offer,
        accept: true,
    });

    send();
    asked();
    a.run(Command::Cancel);
    assert_eq!(why(), "cancelled");
    assert!(!arrived.exists());

    send();
    b.run(Command::Answer {
        offer: asked(),
        accept: true,
    });
    assert_eq!(why(), "sent");
    let places = until(&on_b, |e| match e {
        Event::Received { places, .. } => Some(places.clone()),
        _ => None,
    });
    assert_eq!(places.len(), 1);
    assert_eq!(fs::read_to_string(arrived).unwrap(), "hi");

    b.stop();
    until(&on_a, |e| match e {
        Event::Devices { paired, .. } => paired.iter().all(|d| !d.near).then_some(()),
        _ => None,
    });
    a.stop();
}

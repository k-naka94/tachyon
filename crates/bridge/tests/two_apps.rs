//! Two copies of the app on one machine: find, pair, send, accept, decline, time out, cancel.

use std::{
    fs,
    path::Path,
    sync::mpsc::{channel, Receiver},
    time::{Duration, Instant},
};

use tachyon_bridge::{App, Command, Config, Event};

fn open(dir: &Path, name: &str, port: u16) -> (App, Receiver<Event>) {
    let (tx, rx) = channel();
    let config = Config {
        settings: dir.join(name).join("settings"),
        folder: dir.join(name).join("in"),
        name: Some(name.into()),
        port: Some(port),
        wait: Some(2),
        own_discovery: false,
        phones: false,
        site: None,
        away: None,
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
            to: vec![lap],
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

/// An app that uses the system's discovery, as on an iPhone: it is told what to announce, and
/// reports what it sees.
#[test]
fn own_discovery() {
    let tmp = tempfile::tempdir().unwrap();
    let start = |name: &str, port| {
        let (tx, rx) = channel();
        let config = Config {
            settings: tmp.path().join(name).join("settings"),
            folder: tmp.path().join(name).join("in"),
            name: Some(name.into()),
            port: Some(port),
            wait: Some(2),
            own_discovery: true,
            phones: false,
            site: None,
            away: None,
        };
        let app = App::start(config, move |e| drop(tx.send(e))).unwrap();
        (app, rx)
    };
    let (a, on_a) = start("Phone", 47935);
    let (b, on_b) = start("Pad", 47936);
    let announced = |rx: &Receiver<Event>, pairing: &str| {
        until(rx, |e| match e {
            Event::Announce { port, text, .. } if text["pair"] == pairing => Some((
                format!("127.0.0.1:{port}").parse().unwrap(),
                text.iter()
                    .map(|(k, v)| (k.to_string(), v.clone()))
                    .collect::<std::collections::HashMap<_, _>>(),
            )),
            _ => None,
        })
    };
    let (_, text) = announced(&on_b, "0");
    assert_eq!(text["name"], "", "the name stays private until pairing");
    b.run(Command::ShowCode);
    let (at, text) = announced(&on_b, "1");
    assert_eq!(text["name"], "Pad");
    let code = until(&on_b, |e| match e {
        Event::Code { code, .. } => Some(code.clone()),
        _ => None,
    });
    let key = "pad".to_string();
    a.run(Command::Seen {
        key: key.clone(),
        at,
        text,
    });
    let at = until(&on_a, |e| match e {
        Event::Devices { others, .. } => others.first().map(|o| o.at.clone()),
        _ => None,
    });
    a.run(Command::Pair { at, code });
    until(&on_a, |e| match e {
        Event::Devices { paired, .. } => paired.iter().any(|d| d.near).then_some(()),
        _ => None,
    });
    a.run(Command::Gone { key });
    until(&on_a, |e| match e {
        Event::Devices { paired, .. } => paired.iter().any(|d| !d.near).then_some(()),
        _ => None,
    });
    a.stop();
    b.stop();
}

/// Apple's version of the app stops and starts the core within one run.
#[test]
fn stopping_frees_the_port_with_phones_on() {
    let tmp = tempfile::tempdir().unwrap();
    for _ in 0..3 {
        let (tx, rx) = channel();
        let config = Config {
            settings: tmp.path().join("settings"),
            folder: tmp.path().join("in"),
            name: Some("Mac".into()),
            port: Some(47937),
            wait: Some(2),
            own_discovery: true,
            phones: true,
            site: None,
            away: None,
        };
        let app = App::start(config, move |e| drop(tx.send(e))).unwrap();
        app.run(Command::InvitePhone);
        until(&rx, |e| match e {
            Event::Invite { link, .. } => Some(link.clone()),
            Event::Trouble { text } => panic!("{text}"),
            _ => None,
        });
        std::thread::sleep(Duration::from_millis(300));
        app.stop();
        std::net::TcpListener::bind("0.0.0.0:47937").expect("TCP is free again");
        std::net::UdpSocket::bind("0.0.0.0:47937").expect("UDP is free again");
    }
}

/// Shows a code on `host`, and returns its name for everyone who joins with it.
fn pair(host: (&App, &Receiver<Event>), port: u16, joining: &[(&App, &Receiver<Event>)]) {
    host.0.run(Command::ShowCode);
    let code = until(host.1, |e| match e {
        Event::Code { code, .. } => Some(code.clone()),
        _ => None,
    });
    for (app, _) in joining {
        app.run(Command::Pair {
            at: format!("127.0.0.1:{port}"),
            code: code.clone(),
        });
    }
    for (_, on) in joining {
        until(on, |e| matches!(e, Event::Paired { .. }).then_some(()));
    }
}

#[test]
fn one_code_pairs_everyone_and_one_send_reaches_them_all() {
    let tmp = tempfile::tempdir().unwrap();
    let (a, on_a) = open(tmp.path(), "Desk", 47951);
    let others: Vec<_> = ["Ann", "Ben", "Cat", "Dan"]
        .iter()
        .enumerate()
        .map(|(n, name)| open(tmp.path(), name, 47952 + n as u16))
        .collect();
    let joining: Vec<_> = others.iter().map(|(app, on)| (app, on)).collect();
    pair((&a, &on_a), 47951, &joining);
    let all = until(&on_a, |e| match e {
        Event::Devices { paired, .. } => {
            (paired.iter().filter(|d| d.near).count() == 4).then(|| paired.clone())
        }
        _ => None,
    });
    let id = |name: &str| all.iter().find(|d| d.name == name).unwrap().id;

    let file = tmp.path().join("photo.jpg");
    fs::write(&file, vec![7u8; 3_000_000]).unwrap();
    let answer = |n: usize, accept| {
        let (app, on) = &others[n];
        let offer = until(on, |e| match e {
            Event::Offer { offer, .. } => Some(*offer),
            _ => None,
        });
        app.run(Command::Answer { offer, accept });
    };
    let end = || {
        let mut last = Vec::new();
        until(&on_a, |e| match e {
            Event::Parts { parts } => {
                last = parts.iter().map(|p| (p.name.clone(), p.state)).collect();
                None
            }
            Event::Sent => Some(("sent", String::new(), Vec::new(), last.clone())),
            Event::NotSent { why, text, missing } => {
                Some((*why, text.clone(), missing.clone(), last.clone()))
            }
            _ => None,
        })
    };
    let to = ["Ann", "Ben", "Cat", "Dan"].map(id).to_vec();
    let paths = vec![file.clone()];

    // Two accept, one declines and one never answers.
    a.run(Command::Send {
        to: to.clone(),
        paths: paths.clone(),
    });
    answer(0, true);
    answer(1, false);
    answer(2, true);
    let (why, text, missing, parts) = end();
    assert_eq!(why, "some");
    assert_eq!(
        text,
        "Ann and Cat got it. Ben declined. Dan didn't answer. Send again to try only them."
    );
    assert_eq!(missing, [id("Ben"), id("Dan")]);
    let states: Vec<_> = parts.iter().map(|(_, s)| *s).collect();
    assert_eq!(states, ["sent", "declined", "sent", "no_answer"]);

    // Trying again reaches only those who missed it.
    a.run(Command::Send { to: missing, paths });
    answer(1, true);
    until(&others[3].1, |e| {
        matches!(e, Event::Withdrawn { .. }).then_some(())
    });
    answer(3, true);
    assert_eq!(end().0, "sent");
    for name in ["Ann", "Ben", "Cat", "Dan"] {
        let got = fs::read(tmp.path().join(name).join("in/photo.jpg")).unwrap();
        assert_eq!(got.len(), 3_000_000);
        assert!(!tmp.path().join(name).join("in/photo (2).jpg").exists());
    }

    // Taking it back ends it everywhere.
    let paths = vec![file];
    a.run(Command::Send { to, paths });
    for (_, on) in &others {
        until(on, |e| matches!(e, Event::Offer { .. }).then_some(()));
    }
    a.run(Command::Cancel);
    assert_eq!(end().0, "cancelled");
    for (_, on) in &others {
        until(on, |e| matches!(e, Event::Withdrawn { .. }).then_some(()));
    }
}

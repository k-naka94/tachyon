//! Two copies of the app with a slow link between them that freezes and breaks.

use std::{
    fs,
    io::{Read, Write},
    net::{Shutdown, SocketAddr, TcpListener, TcpStream},
    path::Path,
    sync::{
        atomic::{AtomicU8, Ordering},
        mpsc::{channel, Receiver},
        Arc,
    },
    thread,
    time::{Duration, Instant},
};

use tachyon_bridge::{App, Command, Config, Event};

const PASS: u8 = 0;
const FREEZE: u8 = 1;
const CUT: u8 = 2;

fn copy(mut from: TcpStream, mut to: TcpStream, state: Arc<AtomicU8>) {
    let mut buf = vec![0; 64 * 1024];
    from.set_read_timeout(Some(Duration::from_millis(50)))
        .unwrap();
    loop {
        match state.load(Ordering::Relaxed) {
            CUT => break,
            FREEZE => {
                thread::sleep(Duration::from_millis(20));
                continue;
            }
            _ => {}
        }
        match from.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => {
                if to.write_all(&buf[..n]).is_err() {
                    break;
                }
                thread::sleep(Duration::from_millis(20));
            }
            Err(e)
                if matches!(
                    e.kind(),
                    std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                ) => {}
            Err(_) => break,
        }
    }
    let _ = from.shutdown(Shutdown::Both);
    let _ = to.shutdown(Shutdown::Both);
}

fn link(to: u16) -> (SocketAddr, Arc<AtomicU8>) {
    let state = Arc::new(AtomicU8::new(PASS));
    let door = TcpListener::bind("127.0.0.1:0").unwrap();
    let at = door.local_addr().unwrap();
    let all = state.clone();
    thread::spawn(move || {
        for near in door.incoming().flatten() {
            if all.load(Ordering::Relaxed) == CUT {
                continue;
            }
            let far = TcpStream::connect(("127.0.0.1", to)).unwrap();
            let (near2, far2) = (near.try_clone().unwrap(), far.try_clone().unwrap());
            let (s1, s2) = (all.clone(), all.clone());
            thread::spawn(move || copy(near, far, s1));
            thread::spawn(move || copy(far2, near2, s2));
        }
    });
    (at, state)
}

fn open(dir: &Path, name: &str, port: u16) -> (App, Receiver<Event>) {
    let (tx, rx) = channel();
    let config = Config {
        settings: dir.join(name).join("settings"),
        folder: dir.join(name).join("in"),
        name: Some(name.into()),
        port: Some(port),
        wait: Some(10),
        own_discovery: true,
        phones: false,
        site: None,
        away: None,
    };
    let app = App::start(config, move |e| drop(tx.send(e))).unwrap();
    (app, rx)
}

/// Waits for an event and returns it with everything that came before it.
fn until<T>(
    rx: &Receiver<Event>,
    what: &str,
    mut pick: impl FnMut(&Event) -> Option<T>,
) -> (T, Vec<Event>) {
    let end = Instant::now() + Duration::from_secs(40);
    let mut seen = Vec::new();
    loop {
        match rx.recv_timeout(end.saturating_duration_since(Instant::now())) {
            Ok(event) => match pick(&event) {
                Some(found) => return (found, seen),
                None => seen.push(event),
            },
            Err(_) => panic!(
                "{what} never happened. Saw {:#?}",
                &seen[seen.len().saturating_sub(5)..]
            ),
        }
    }
}

#[test]
fn says_when_the_link_stalls_or_breaks_and_carries_on() {
    let tmp = tempfile::tempdir().unwrap();
    let (a, on_a) = open(tmp.path(), "Desk", 47951);
    let (b, on_b) = open(tmp.path(), "Lap", 47952);
    b.run(Command::ShowCode);
    let code = until(&on_b, "code", |e| match e {
        Event::Code { code, .. } => Some(code.clone()),
        _ => None,
    })
    .0;
    a.run(Command::Pair {
        at: "127.0.0.1:47952".into(),
        code,
    });
    let lap = until(&on_a, "pairing", |e| match e {
        Event::Paired { id, .. } => Some(*id),
        _ => None,
    })
    .0;
    // The app hears that Lap is at the far end of the bad link.
    let (at, state) = link(47952);
    b.run(Command::HideCode);
    let text = until(&on_b, "card", |e| match e {
        Event::Announce { text, .. } => Some(text.clone()),
        _ => None,
    })
    .0;
    let text = text.into_iter().map(|(k, v)| (k.to_owned(), v)).collect();
    a.run(Command::Seen {
        key: "lap".into(),
        at,
        text,
    });

    let file = tmp.path().join("film.bin");
    let body: Vec<u8> = (0..48_000_000u32)
        .map(|i| (i.wrapping_mul(2_654_435_761) >> 24) as u8)
        .collect();
    fs::write(&file, &body).unwrap();
    a.run(Command::Send {
        to: vec![lap],
        paths: vec![file],
    });
    let offer = until(&on_b, "offer", |e| match e {
        Event::Offer { offer, .. } => Some(*offer),
        _ => None,
    })
    .0;
    b.run(Command::Answer {
        offer,
        accept: true,
    });

    let past = |share: u64| {
        move |e: &Event| match e {
            Event::Sending { done, total, .. } | Event::Receiving { done, total, .. } => {
                (done * 100 > total * share).then_some(*done)
            }
            _ => None,
        }
    };
    until(&on_b, "a fifth", past(20));

    // Silence, as when Wi-Fi fades. Both sides say so within seconds, once.
    state.store(FREEZE, Ordering::Relaxed);
    let froze = Instant::now();
    until(&on_a, "sender stall", |e| {
        matches!(e, Event::Stalled { from: None }).then_some(())
    });
    until(&on_b, "receiver stall", |e| {
        matches!(e, Event::Stalled { from: Some(name) } if name == "Desk").then_some(())
    });
    assert!(
        froze.elapsed() < Duration::from_secs(8),
        "took {:?}",
        froze.elapsed()
    );
    state.store(PASS, Ordering::Relaxed);
    let (_, before) = until(&on_b, "half", past(50));
    assert!(
        !before.iter().any(|e| matches!(e, Event::Stalled { .. })),
        "told twice"
    );

    // A real break.
    state.store(CUT, Ordering::Relaxed);
    until(&on_a, "reconnecting", |e| {
        matches!(e, Event::Reconnecting).then_some(())
    });
    until(&on_b, "interrupted", |e| {
        matches!(e, Event::Interrupted { .. }).then_some(())
    });
    thread::sleep(Duration::from_secs(1));
    state.store(PASS, Ordering::Relaxed);
    let (_, rest) = until(&on_a, "sent", |e| matches!(e, Event::Sent).then_some(()));
    let first = rest.iter().find_map(|e| match e {
        Event::Sending { done, .. } => Some(*done),
        _ => None,
    });
    assert!(first.unwrap() > 20_000_000, "started over: {first:?}");
    let (places, _) = until(&on_b, "received", |e| match e {
        Event::Received { places, .. } => Some(places.clone()),
        Event::Offer { .. } => panic!("asked again"),
        _ => None,
    });
    assert!(fs::read(&places[0]).unwrap() == body);
    a.stop();
    b.stop();
}

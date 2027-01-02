//! Two devices talking over real sockets on this machine.

use std::{
    fs,
    net::SocketAddr,
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicUsize, Ordering},
        Arc, Mutex,
    },
    time::Duration,
};

use tachyon_core::{
    join_pairing, new_code, send, Decision, Offer, Peer, Receiver, ReceiverEvents, SendError,
    SendOptions, Store,
};
use tempfile::TempDir;
use tokio::{
    io::{copy, AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    sync::oneshot,
    task::JoinHandle,
};

struct Person {
    decision: Decision,
    offers: Mutex<Vec<Offer>>,
    received: AtomicUsize,
    wrong_codes: AtomicUsize,
}

impl ReceiverEvents for Person {
    fn offer(&self, offer: Offer, answer: oneshot::Sender<Decision>) {
        self.offers.lock().unwrap().push(offer);
        let _ = answer.send(self.decision);
    }
    fn received(&self, _from: &Peer, _places: &[PathBuf]) {
        self.received.fetch_add(1, Ordering::SeqCst);
    }
    fn wrong_code(&self) {
        self.wrong_codes.fetch_add(1, Ordering::SeqCst);
    }
}

struct Pair {
    dir: TempDir,
    sender: Store,
    receiver_store: Arc<Store>,
    receiver: Arc<Receiver>,
    running: JoinHandle<()>,
    person: Arc<Person>,
    addr: SocketAddr,
}

async fn listen(store: &Arc<Store>, dest: PathBuf, person: &Arc<Person>) -> Arc<Receiver> {
    let any = SocketAddr::from(([127, 0, 0, 1], 0));
    Receiver::bind(store.clone(), dest, "receiver".into(), any, person.clone())
        .await
        .unwrap()
}

impl Pair {
    async fn unpaired(decision: Decision) -> Self {
        let dir = TempDir::new().unwrap();
        let sender = Store::open(&dir.path().join("a")).unwrap();
        let receiver_store = Arc::new(Store::open(&dir.path().join("b")).unwrap());
        let person = Arc::new(Person {
            decision,
            offers: Mutex::default(),
            received: AtomicUsize::new(0),
            wrong_codes: AtomicUsize::new(0),
        });
        let receiver = listen(&receiver_store, dir.path().join("in"), &person).await;
        let addr = receiver.local_addr().unwrap();
        let running = tokio::spawn(receiver.clone().run());
        fs::create_dir(dir.path().join("out")).unwrap();
        Self {
            dir,
            sender,
            receiver_store,
            receiver,
            running,
            person,
            addr,
        }
    }

    async fn new(decision: Decision) -> Self {
        let pair = Self::unpaired(decision).await;
        let code = new_code().unwrap();
        pair.receiver
            .open_pairing(&code, Duration::from_secs(60))
            .unwrap();
        join_pairing(&pair.sender, pair.addr, &code, "sender")
            .await
            .unwrap();
        pair
    }

    fn peer(&self) -> Peer {
        self.sender.peers().unwrap().remove(0)
    }

    fn out(&self, name: &str) -> PathBuf {
        self.dir.path().join("out").join(name)
    }

    fn inbox(&self, name: &str) -> PathBuf {
        self.dir.path().join("in").join(name)
    }

    fn make(&self, name: &str, size: usize) -> PathBuf {
        let path = self.out(name);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, noise(size)).unwrap();
        path
    }

    async fn send(&self, paths: &[PathBuf]) -> Result<(), SendError> {
        self.send_to(self.addr, paths).await
    }

    async fn send_to(&self, addr: SocketAddr, paths: &[PathBuf]) -> Result<(), SendError> {
        let options = SendOptions {
            addr: Some(addr),
            retry_for: Duration::from_secs(20),
            ..SendOptions::default()
        };
        send(&self.sender, &self.peer(), paths, options, |_| {}).await
    }

    fn inbox_names(&self) -> Vec<String> {
        let mut names: Vec<_> = fs::read_dir(self.dir.path().join("in"))
            .unwrap()
            .map(|e| e.unwrap().file_name().into_string().unwrap())
            .collect();
        names.sort();
        names
    }
}

fn noise(size: usize) -> Vec<u8> {
    let mut out = vec![0; size];
    let mut hash = blake3::Hasher::new();
    hash.update(&size.to_le_bytes());
    hash.finalize_xof().fill(&mut out);
    out
}

fn same(a: &Path, b: &Path) -> bool {
    fs::read(a).unwrap() == fs::read(b).unwrap()
}

type Test = Result<(), Box<dyn std::error::Error>>;

#[tokio::test(flavor = "multi_thread")]
async fn sends_files_folders_and_empty_ones() -> Test {
    let p = Pair::new(Decision::Accept).await;
    let photo = p.make("photo.jpg", 3_500_000);
    p.make("trip/day 1/a.txt", 10);
    p.make("trip/empty.txt", 0);
    p.make("trip/exact.bin", 2 * 1024 * 1024);
    fs::create_dir(p.out("trip/nothing here"))?;
    #[cfg(unix)]
    std::os::unix::fs::symlink("/etc/passwd", p.out("trip/link"))?;

    p.send(&[photo.clone(), p.out("trip")]).await?;

    assert_eq!(p.inbox_names(), ["photo.jpg", "trip"]);
    for name in [
        "photo.jpg",
        "trip/day 1/a.txt",
        "trip/empty.txt",
        "trip/exact.bin",
    ] {
        assert!(same(&p.out(name), &p.inbox(name)), "{name}");
    }
    assert!(p.inbox("trip/nothing here").is_dir());
    assert!(!p.inbox("trip/link").exists());
    let secs = |p: &Path| {
        let t = fs::metadata(p).unwrap().modified().unwrap();
        t.duration_since(std::time::UNIX_EPOCH).unwrap().as_secs()
    };
    assert_eq!(secs(&photo), secs(&p.inbox("photo.jpg")));
    Ok(())
}

#[tokio::test(flavor = "multi_thread")]
async fn never_replaces_a_file() -> Test {
    let p = Pair::new(Decision::Accept).await;
    fs::write(p.inbox("a.txt"), "mine")?;
    let a = p.make("a.txt", 100);
    p.send(std::slice::from_ref(&a)).await?;
    p.send(std::slice::from_ref(&a)).await?;
    assert_eq!(fs::read(p.inbox("a.txt"))?, b"mine");
    assert!(same(&a, &p.inbox("a (2).txt")));
    assert!(same(&a, &p.inbox("a (3).txt")));
    Ok(())
}

#[tokio::test(flavor = "multi_thread")]
async fn declining_saves_nothing() -> Test {
    let p = Pair::new(Decision::Decline).await;
    let a = p.make("a.txt", 100);
    assert!(matches!(p.send(&[a]).await, Err(SendError::Declined)));
    assert!(p.inbox_names().is_empty());
    Ok(())
}

#[tokio::test(flavor = "multi_thread")]
async fn unknown_and_forgotten_devices_are_refused() -> Test {
    let p = Pair::new(Decision::Accept).await;
    let a = p.make("a.txt", 100);

    // A stranger who knows the receiver's key, but was never paired.
    let stranger = Store::open(&p.dir.path().join("stranger"))?;
    let options = SendOptions {
        addr: Some(p.addr),
        ..SendOptions::default()
    };
    let paths = [a.clone()];
    let got = send(&stranger, &p.peer(), &paths, options, |_| {}).await;
    assert!(matches!(got, Err(SendError::Other(_))));

    let id = p.receiver_store.peers()?.remove(0).id;
    p.receiver_store.forget(&id)?;
    assert!(matches!(p.send(&[a]).await, Err(SendError::Other(_))));
    assert!(p.person.offers.lock().unwrap().is_empty());
    assert!(p.inbox_names().is_empty());
    Ok(())
}

#[tokio::test(flavor = "multi_thread")]
async fn a_different_device_at_the_address_gets_nothing() -> Test {
    let p = Pair::new(Decision::Accept).await;
    let other = Pair::unpaired(Decision::Accept).await;
    let a = p.make("a.txt", 100);
    let got = p.send_to(other.addr, &[a]).await;
    assert!(matches!(got, Err(SendError::Other(_))));
    assert!(other.person.offers.lock().unwrap().is_empty());
    Ok(())
}

#[tokio::test(flavor = "multi_thread")]
async fn pairing_needs_the_right_code_and_an_open_window() -> Test {
    let p = Pair::unpaired(Decision::Accept).await;
    let code = new_code()?;
    let join = |code: String| {
        let (store, addr) = (&p.sender, p.addr);
        async move { join_pairing(store, addr, &code, "sender").await }
    };
    assert!(join(code.clone()).await.is_err(), "nobody opened pairing");

    p.receiver.open_pairing(&code, Duration::from_secs(60))?;
    assert!(join(new_code()?).await.is_err());
    assert_eq!(p.person.wrong_codes.load(Ordering::SeqCst), 1);
    assert!(p.sender.peers()?.is_empty() && p.receiver_store.peers()?.is_empty());

    // Capital letters and missing dashes don't matter.
    join(code.replace('-', "").to_uppercase()).await?;
    assert_eq!(p.receiver_store.peers()?.len(), 1);

    // Others can use the same code until its window closes, even all at once.
    let others: Vec<_> = (0..12).map(|_| tempfile::tempdir().unwrap()).collect();
    let stores: Vec<_> = others
        .iter()
        .map(|d| Store::open(d.path()).unwrap())
        .collect();
    let joins = stores
        .iter()
        .map(|s| join_pairing(s, p.addr, &code, "sender"));
    let mut left = joins.map(Box::pin).collect::<Vec<_>>();
    let (first, rest) = left.split_at_mut(6);
    for six in [first, rest] {
        let [a, b, c, d, e, f] = six else {
            unreachable!()
        };
        let all = tokio::join!(a, b, c, d, e, f);
        assert!(all.0.is_ok() && all.1.is_ok() && all.2.is_ok());
        assert!(all.3.is_ok() && all.4.is_ok() && all.5.is_ok());
    }
    let peers = p.receiver_store.peers()?;
    let names: std::collections::HashSet<_> = peers.iter().map(|d| &d.name).collect();
    assert_eq!((peers.len(), names.len()), (13, 13));
    p.receiver.close_pairing();
    assert!(join(code.clone()).await.is_err(), "the window is closed");

    // Guessing closes the window.
    p.receiver.open_pairing(&code, Duration::from_secs(60))?;
    for _ in 0..10 {
        assert!(join(new_code()?).await.is_err());
    }
    assert!(join(code.clone()).await.is_err(), "too many wrong codes");
    Ok(())
}

/// Passes connections along, but cuts each one after a number of bytes.
async fn flaky(to: SocketAddr, budgets: Vec<u64>) -> SocketAddr {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        let mut budgets = budgets.into_iter();
        while let Ok((near, _)) = listener.accept().await {
            let budget = budgets.next().unwrap_or(u64::MAX);
            tokio::spawn(async move {
                let far = TcpStream::connect(to).await.unwrap();
                let (near_r, mut near_w) = near.into_split();
                let (mut far_r, mut far_w) = far.into_split();
                tokio::select! {
                    _ = async { copy(&mut near_r.take(budget), &mut far_w).await } => {}
                    _ = copy(&mut far_r, &mut near_w) => {}
                }
            });
        }
    });
    addr
}

#[tokio::test(flavor = "multi_thread")]
async fn dropped_connections_resume_without_asking_again() -> Test {
    let p = Pair::new(Decision::Accept).await;
    // Large enough to use all four connections.
    let big = p.make("big.bin", 150_000_000);
    let mb = 1_000_000;
    let bad = flaky(
        p.addr,
        vec![9 * mb, 5 * mb, 30 * mb, 12 * mb, 20 * mb, 2 * mb, mb],
    )
    .await;
    p.send_to(bad, std::slice::from_ref(&big)).await?;
    assert!(same(&big, &p.inbox("big.bin")));
    assert_eq!(p.inbox_names(), ["big.bin"]);
    assert_eq!(p.person.offers.lock().unwrap().len(), 1);
    assert_eq!(p.person.received.load(Ordering::SeqCst), 1);
    Ok(())
}

#[tokio::test(flavor = "multi_thread")]
async fn damaged_leftovers_are_sent_again() -> Test {
    let mut p = Pair::new(Decision::Accept).await;
    let big = p.make("big.bin", 40_000_000);
    let bad = flaky(p.addr, vec![20_000_000]).await;
    let options = SendOptions {
        addr: Some(bad),
        retry_for: Duration::ZERO,
        ..SendOptions::default()
    };
    let paths = [big.clone()];
    let got = send(&p.sender, &p.peer(), &paths, options, |_| {}).await;
    assert!(got.is_err());

    // The receiving app is closed, and the disk loses part of what it had.
    p.running.abort();
    let incoming = p.inbox(".tachyon-incoming");
    let staged = fs::read_dir(&incoming)?.next().unwrap()?.path();
    let file = staged.join("tree/big.bin");
    let mut data = fs::read(&file)?;
    assert!(data.len() > 10_000_000);
    data[1_500_000..1_600_000].fill(0);
    data.truncate(10_000_000);
    fs::write(&file, data)?;
    let mut journal = fs::read(staged.join("journal"))?;
    journal.extend([7; 13]);
    fs::write(staged.join("journal"), journal)?;

    p.receiver = listen(&p.receiver_store, p.dir.path().join("in"), &p.person).await;
    p.addr = p.receiver.local_addr()?;
    tokio::spawn(p.receiver.clone().run());
    p.send(std::slice::from_ref(&big)).await?;
    assert!(same(&big, &p.inbox("big.bin")));
    assert_eq!(p.inbox_names(), ["big.bin"]);
    assert_eq!(p.person.offers.lock().unwrap().len(), 1);
    Ok(())
}

#[tokio::test(flavor = "multi_thread")]
async fn garbage_from_strangers_is_harmless() -> Test {
    let p = Pair::new(Decision::Accept).await;
    // More open connections than the allowance for strangers, all silent.
    let mut idle = Vec::new();
    for _ in 0..40 {
        idle.push(TcpStream::connect(p.addr).await?);
    }
    for i in 0..200usize {
        let mut tcp = TcpStream::connect(p.addr).await?;
        let _ = tcp.write_all(&noise(i * 7)).await;
    }
    drop(idle);
    tokio::time::sleep(Duration::from_millis(200)).await;
    let a = p.make("a.txt", 100);
    p.send(&[a]).await?;
    assert_eq!(p.inbox_names(), ["a.txt"]);
    Ok(())
}

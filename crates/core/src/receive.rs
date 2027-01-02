//! The listening side: accepts paired devices, asks about offers and saves what is accepted.

use std::{
    collections::HashMap,
    net::SocketAddr,
    path::PathBuf,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use anyhow::{bail, ensure, Context, Result};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    sync::{oneshot, watch, Notify, OwnedRwLockReadGuard, RwLock, Semaphore},
    task::block_in_place,
};
use tokio_rustls::{server::TlsStream, LazyConfigAcceptor};

use crate::{
    names::{printable, safe_paths},
    pairing::{self, CodeKey},
    proto::*,
    staging::{self, Opened, Staging, Writer},
    tls::{self, Trust, ALPN_PAIR, ALPN_TRANSFER},
    DeviceId, Peer, Store,
};

/// Why a connection ends when its sender has already opened a new one.
pub const REPLACED: &str = "the sender reconnected";
const HANDSHAKE: Duration = Duration::from_secs(10);
const MAX_HANDSHAKES: usize = 32;
const MAX_CONNECTIONS: usize = 128;
const PAIRING_TRIES: u32 = 10;
/// How many extra connections one transfer may use.
const MAX_EXTRA: usize = 8;

/// What the person is asked about.
#[derive(Debug, Clone)]
pub struct Offer {
    pub from: Peer,
    /// Top-level names, safe to display. At most 100 of them.
    pub names: Vec<String>,
    pub top_level: usize,
    pub files: usize,
    pub bytes: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Decision {
    Accept,
    Decline,
}

/// How the app hears about things. Dropping `answer` declines the offer.
pub trait ReceiverEvents: Send + Sync + 'static {
    fn offer(&self, offer: Offer, answer: oneshot::Sender<Decision>);
    /// The sender went away before the question was answered.
    fn offer_withdrawn(&self, _from: &Peer) {}
    fn progress(&self, _from: &Peer, _done: u64, _total: u64) {}
    fn received(&self, from: &Peer, places: &[PathBuf]);
    fn interrupted(&self, _from: &Peer, _why: &str) {}
    fn paired(&self, _peer: &Peer) {}
    fn wrong_code(&self) {}
}

struct Pairing {
    key: Arc<CodeKey>,
    until: Instant,
    tries_left: u32,
}

/// Identifies one transfer from one device.
type Key = (DeviceId, TransferId);

struct Active {
    staging: Staging,
    arrived: Notify,
    stop: watch::Receiver<bool>,
    extra: Arc<Semaphore>,
}

/// Lets a sender that reconnects replace its own stale connection.
#[derive(Clone)]
struct Slot {
    /// Held for reading by everything that uses the transfer's files.
    gate: Arc<RwLock<()>>,
    stop: Arc<watch::Sender<bool>>,
}

pub struct Receiver {
    store: Arc<Store>,
    dest: PathBuf,
    name: String,
    listener: TcpListener,
    pub(crate) events: Arc<dyn ReceiverEvents>,
    pairing: Mutex<Option<Pairing>>,
    slots: Mutex<HashMap<Key, Slot>>,
    active: Mutex<HashMap<Key, Arc<Active>>>,
    finished: Mutex<HashMap<(DeviceId, [u8; 16]), Instant>>,
    handshakes: Arc<Semaphore>,
    connections: Arc<Semaphore>,
}

impl Receiver {
    pub async fn bind(
        store: Arc<Store>,
        dest: PathBuf,
        name: String,
        addr: SocketAddr,
        events: Arc<dyn ReceiverEvents>,
    ) -> Result<Arc<Self>> {
        std::fs::create_dir_all(&dest)?;
        let dest = dest.canonicalize()?;
        staging::remove_old(&dest);
        let listener = TcpListener::bind(addr)
            .await
            .with_context(|| format!("could not listen on {addr}"))?;
        Ok(Arc::new(Self {
            store,
            dest,
            name,
            listener,
            events,
            pairing: Mutex::default(),
            slots: Mutex::default(),
            active: Mutex::default(),
            finished: Mutex::default(),
            handshakes: Arc::new(Semaphore::new(MAX_HANDSHAKES)),
            connections: Arc::new(Semaphore::new(MAX_CONNECTIONS)),
        }))
    }

    pub fn local_addr(&self) -> Result<SocketAddr> {
        Ok(self.listener.local_addr()?)
    }

    /// Allows new devices to pair with this code for a limited time.
    pub fn open_pairing(&self, code: &str, time: Duration) -> Result<()> {
        *self.pairing.lock().unwrap() = Some(Pairing {
            key: Arc::new(CodeKey::new(code)?),
            until: Instant::now() + time,
            tries_left: PAIRING_TRIES,
        });
        Ok(())
    }

    pub fn close_pairing(&self) {
        *self.pairing.lock().unwrap() = None;
    }

    fn pairing_key(&self) -> Option<Arc<CodeKey>> {
        let mut pairing = self.pairing.lock().unwrap();
        if pairing.as_ref().is_some_and(|p| p.until < Instant::now()) {
            *pairing = None;
        }
        pairing.as_ref().map(|p| p.key.clone())
    }

    /// Runs until the task is dropped.
    pub async fn run(self: Arc<Self>) {
        loop {
            let (tcp, addr) = match self.listener.accept().await {
                Ok(conn) => conn,
                Err(_) => {
                    // Usually out of file handles. Give it a moment.
                    tokio::time::sleep(Duration::from_millis(200)).await;
                    continue;
                }
            };
            // Strangers share a small allowance, so they can't use up everything.
            let Ok(permit) = self.handshakes.clone().try_acquire_owned() else {
                continue;
            };
            let me = self.clone();
            tokio::spawn(async move {
                let handshake = tokio::time::timeout(HANDSHAKE, me.handshake(tcp));
                let Ok(Ok((stream, paired))) = handshake.await else {
                    return;
                };
                if !paired {
                    // The handshake allowance also covers the whole pairing exchange.
                    let _ = me.pair(stream, addr).await;
                    return;
                }
                drop(permit);
                let Ok(_permit) = me.connections.clone().try_acquire_owned() else {
                    return;
                };
                let _ = me.serve(stream, addr).await;
            });
        }
    }

    /// Returns the connection, and whether it came from a paired device.
    async fn handshake(&self, tcp: TcpStream) -> Result<(TlsStream<TcpStream>, bool)> {
        crate::send::tune(&tcp)?;
        let start = LazyConfigAcceptor::new(Default::default(), tcp).await?;
        let wants = |alpn: &[u8]| {
            start
                .client_hello()
                .alpn()
                .is_some_and(|mut names| names.any(|n| n == alpn))
        };
        let me = self.store.identity();
        if wants(ALPN_TRANSFER) {
            let config = tls::server(me, Trust::Paired(self.store.clone()), ALPN_TRANSFER)?;
            Ok((start.into_stream(config).await?, true))
        } else if wants(ALPN_PAIR) && self.pairing_key().is_some() {
            let config = tls::server(me, Trust::AnyoneForPairing, ALPN_PAIR)?;
            Ok((start.into_stream(config).await?, false))
        } else {
            bail!("not a device we talk to");
        }
    }

    async fn pair(&self, mut stream: TlsStream<TcpStream>, addr: SocketAddr) -> Result<()> {
        // Use up a try first, so parallel connections can't get extra guesses.
        let key = {
            let mut pairing = self.pairing.lock().unwrap();
            let open = pairing.as_mut().context("pairing is closed")?;
            if open.tries_left == 0 {
                *pairing = None;
                bail!("too many wrong codes");
            }
            open.tries_left -= 1;
            open.key.clone()
        };
        let addr = SocketAddr::new(addr.ip(), crate::DEFAULT_PORT);
        match pairing::host(&mut stream, &key, &self.store, &self.name, addr).await? {
            Some(peer) => {
                // The right code costs no try, so several devices can use it.
                if let Some(open) = self.pairing.lock().unwrap().as_mut() {
                    if Arc::ptr_eq(&open.key, &key) {
                        open.tries_left += 1;
                    }
                }
                self.events.paired(&peer);
            }
            None => self.events.wrong_code(),
        }
        let _ = stream.shutdown().await;
        Ok(())
    }

    async fn serve(&self, mut stream: TlsStream<TcpStream>, addr: SocketAddr) -> Result<()> {
        let id = tls::peer_id(stream.get_ref().1.peer_certificates())?;
        let peer = self.store.peer(&id).context("no longer paired")?;
        self.store
            .seen_at(&id, SocketAddr::new(addr.ip(), crate::DEFAULT_PORT))?;

        match read_frame(&mut stream, IDLE).await? {
            Hello::Offer { attempt, entries } => {
                let result = self.offer(&mut stream, &peer, attempt, entries, true).await;
                if let Err(e) = &result {
                    self.events
                        .interrupted(&peer, &printable(&format!("{e:#}")));
                }
                result
            }
            Hello::Extra { transfer } => {
                let active = self.active.lock().unwrap().get(&(id, transfer)).cloned();
                let active = active.context("no such transfer")?;
                let _slot = active.extra.clone().try_acquire_owned()?;
                let gate = self.slot((id, transfer)).gate;
                let _using = gate.try_read_owned()?;
                self.chunks(&mut stream, &active, &peer, true).await?;
                write_frame(&mut stream, &Saved).await?;
                let _ = stream.shutdown().await;
                Ok(())
            }
            Hello::Code | Hello::Party { .. } => bail!("only phones use these"),
        }
    }

    fn slot(&self, key: Key) -> Slot {
        let mut slots = self.slots.lock().unwrap();
        slots
            .entry(key)
            .or_insert_with(|| Slot {
                gate: Arc::default(),
                stop: Arc::new(watch::channel(false).0),
            })
            .clone()
    }

    /// Stops any older connection for the same transfer and waits until it lets go.
    async fn take_over(
        &self,
        key: Key,
    ) -> Result<(OwnedRwLockReadGuard<()>, watch::Receiver<bool>)> {
        let slot = self.slot(key);
        slot.stop.send_replace(true);
        let write = tokio::time::timeout(IDLE, slot.gate.write_owned())
            .await
            .context("an earlier copy of this transfer is still busy")?;
        slot.stop.send_replace(false);
        Ok((write.downgrade(), slot.stop.subscribe()))
    }

    /// `hashed` is false for phones, whose browsers can't make these checksums. Their
    /// connection already refuses anything altered on the way.
    pub(crate) async fn offer(
        &self,
        stream: &mut impl Wire,
        peer: &Peer,
        attempt: [u8; 16],
        count: u32,
        hashed: bool,
    ) -> Result<()> {
        let entries = read_list(stream, count as usize).await?;
        let layout = Layout::new(&entries)?;
        let paths = safe_paths(&entries)?;
        let id = transfer_id(&entries);
        let key = (peer.id, id);
        let (_using, stop) = self.take_over(key).await?;
        let _cleanup = Cleanup {
            receiver: self,
            key,
        };

        // The files arrived, but the sender didn't hear about it.
        if self
            .finished
            .lock()
            .unwrap()
            .contains_key(&(peer.id, attempt))
        {
            write_frame(stream, &Reply::AlreadyDone).await?;
            return Ok(());
        }

        // Someone already said yes to exactly this, so an interruption doesn't ask again.
        let resuming = staging::started(&self.dest, &peer.id, &id);
        if !resuming {
            let free = block_in_place(|| fs4::available_space(&self.dest))?;
            if layout.bytes > free {
                write_frame(stream, &Reply::NoSpace(free)).await?;
                return Ok(());
            }
            let tops: Vec<_> = paths.iter().filter(|p| p.len() == 1).collect();
            let offer = Offer {
                from: peer.clone(),
                names: tops.iter().take(100).map(|p| printable(&p[0])).collect(),
                top_level: tops.len(),
                files: entries.iter().filter(|e| e.file.is_some()).count(),
                bytes: layout.bytes,
            };
            if self.ask(stream, offer).await? == Decision::Decline {
                write_frame(stream, &Reply::Declined).await?;
                return Ok(());
            }
        }

        let opened = block_in_place(|| Staging::open(&self.dest, &peer.id, &id, entries, layout))?;
        let staging = match opened {
            Opened::Ready(staging) => staging,
            Opened::Placed(places) => {
                self.done(peer, attempt, &places);
                write_frame(stream, &Reply::AlreadyDone).await?;
                return Ok(());
            }
        };

        // Space may have run out since the first try.
        let left = staging.layout.bytes - staging.held_bytes();
        let free = block_in_place(|| fs4::available_space(&self.dest))?;
        if left > free {
            write_frame(stream, &Reply::NoSpace(free)).await?;
            return Ok(());
        }

        let runs = staging.held_runs();
        let active = Arc::new(Active {
            staging,
            arrived: Notify::new(),
            stop,
            extra: Arc::new(Semaphore::new(MAX_EXTRA)),
        });
        // Extra connections may come as soon as the sender reads the reply.
        self.active.lock().unwrap().insert(key, active.clone());
        let lists: Vec<_> = runs.chunks(40_000).collect();
        let held_lists = lists.len() as u32;
        write_frame(stream, &Reply::Accepted { held_lists }).await?;
        for list in lists {
            write_frame(stream, &list).await?;
        }

        self.chunks(stream, &active, peer, hashed).await?;
        match read_frame(stream, IDLE).await? {
            Finish::Changed => {
                // Nothing may be using the files when they are removed.
                drop(_cleanup);
                staging::remove(&self.dest, &peer.id, &id);
                bail!("the files changed while they were being sent");
            }
            Finish::Complete => {}
        }
        // The last chunks can still be on their way over an extra connection.
        while active.staging.missing() > 0 {
            let arrived = active.arrived.notified();
            if active.staging.missing() == 0 {
                break;
            }
            tokio::time::timeout(IDLE, arrived)
                .await
                .context("some data never arrived")?;
        }
        let places = block_in_place(|| active.staging.finish())?;
        self.done(peer, attempt, &places);
        write_frame(stream, &Saved).await?;
        let _ = stream.shutdown().await;
        Ok(())
    }

    fn done(&self, peer: &Peer, attempt: [u8; 16], places: &[PathBuf]) {
        let mut finished = self.finished.lock().unwrap();
        finished.retain(|_, at| at.elapsed() < Duration::from_secs(3600));
        finished.insert((peer.id, attempt), Instant::now());
        drop(finished);
        self.events.received(peer, places);
    }

    /// Waits for the person, or for the sender to give up.
    async fn ask(&self, stream: &mut impl Wire, offer: Offer) -> Result<Decision> {
        let from = offer.from.clone();
        let (answer, wait) = oneshot::channel();
        self.events.offer(offer, answer);
        tokio::select! {
            decision = tokio::time::timeout(DECIDE, wait) => {
                Ok(decision.ok().and_then(|d| d.ok()).unwrap_or(Decision::Decline))
            }
            // The sender says nothing while it waits, so anything here means it is gone.
            _ = stream.read_u8() => {
                self.events.offer_withdrawn(&from);
                bail!("the sender stopped before you answered");
            }
        }
    }

    /// Saves chunks from one connection until it says it has no more.
    async fn chunks(
        &self,
        stream: &mut impl Wire,
        active: &Active,
        peer: &Peer,
        hashed: bool,
    ) -> Result<()> {
        let mut stop = active.stop.clone();
        let staging = &active.staging;
        let mut writer = Writer::default();
        let hash_len = if hashed { 32 } else { 0 };
        let mut buf = vec![0; CHUNK as usize + hash_len];
        loop {
            let next = async {
                let chunk = timed(IDLE, stream.read_u64_le()).await?;
                if chunk == END {
                    return Ok(None);
                }
                // The length comes from the accepted list, never from the sender.
                let spot = staging.layout.spot(chunk).context("no such chunk")?;
                timed(IDLE, stream.read_exact(&mut buf[..spot.len + hash_len])).await?;
                anyhow::Ok(Some((chunk, spot.len)))
            };
            let next = tokio::select! {
                next = next => next?,
                _ = stop.wait_for(|stop| *stop) => bail!(REPLACED),
            };
            let Some((chunk, len)) = next else {
                return Ok(());
            };
            let (data, hash) = buf[..len + hash_len].split_at(len);
            block_in_place(|| {
                let got = blake3::hash(data);
                ensure!(
                    !hashed || got.as_bytes() == hash,
                    "a piece of a file arrived damaged"
                );
                staging.write(&mut writer, chunk, data, &got)
            })?;
            active.arrived.notify_one();
            self.events
                .progress(peer, staging.held_bytes(), staging.layout.bytes);
        }
    }
}

/// Ends a transfer's extra connections when its main one ends, for whatever reason.
struct Cleanup<'a> {
    receiver: &'a Receiver,
    key: Key,
}

impl Drop for Cleanup<'_> {
    fn drop(&mut self) {
        self.receiver.active.lock().unwrap().remove(&self.key);
        let mut slots = self.receiver.slots.lock().unwrap();
        if let Some(slot) = slots.get(&self.key) {
            slot.stop.send_replace(true);
            // Forget the slot unless another connection is using it.
            if Arc::strong_count(&slot.gate) <= 2 {
                slots.remove(&self.key);
            }
        }
    }
}

async fn read_list(stream: &mut impl Wire, count: usize) -> Result<Vec<Entry>> {
    ensure!((1..=MAX_ENTRIES).contains(&count), "too many files at once");
    let mut entries: Vec<Entry> = Vec::new();
    let mut bytes = 0;
    while entries.len() < count {
        let (batch, size): (Vec<Entry>, usize) = read_frame_sized(stream, IDLE).await?;
        bytes += size;
        ensure!(!batch.is_empty(), "the list of files doesn't add up");
        ensure!(bytes <= MAX_LIST_BYTES, "the list of files is too long");
        entries.extend(batch);
    }
    ensure!(entries.len() == count, "the list of files doesn't add up");
    Ok(entries)
}

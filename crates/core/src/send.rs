//! The sending side.

use std::{
    collections::HashSet,
    fmt, fs, io,
    net::SocketAddr,
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc, Mutex,
    },
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

use anyhow::{bail, ensure, Context, Result};
use tokio::{
    io::{AsyncWriteExt, BufWriter},
    net::TcpStream,
    task::{block_in_place, JoinSet},
};
use tokio_rustls::TlsConnector;

use crate::{
    names::{key, numbered},
    phone::Phones,
    proto::*,
    staging::read_at,
    tls::{self, Trust, ALPN_TRANSFER},
    DeviceId, Peer, Store,
};

/// Below this, extra connections take longer to set up than they save.
const WORTH_EXTRA: u64 = 64 * CHUNK;
/// What a transfer that was under way fails with when the other device never comes back.
pub const LOST: &str = "lost the connection";
const CONNECT: Duration = Duration::from_secs(8);

#[derive(Debug, Clone)]
pub struct SendOptions {
    /// Where to connect, if not the address the device was last seen at.
    pub addr: Option<SocketAddr>,
    pub connections: usize,
    /// How long to keep trying after losing the connection.
    pub retry_for: Duration,
}

impl Default for SendOptions {
    fn default() -> Self {
        Self {
            addr: None,
            connections: 4,
            retry_for: Duration::from_secs(120),
        }
    }
}

#[derive(Debug, Clone)]
pub enum Progress {
    /// Links, sockets and the like are left out.
    Skipped(PathBuf),
    /// The other person is being asked.
    Waiting,
    Sending {
        done: u64,
        total: u64,
    },
    Reconnecting,
}

#[derive(Debug)]
pub enum SendError {
    Declined,
    NoSpace {
        free: u64,
        needed: u64,
    },
    /// The files were edited while they were being sent. Nothing was kept.
    Changed,
    Other(anyhow::Error),
}

impl fmt::Display for SendError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Declined => f.write_str("the other device declined"),
            Self::NoSpace { .. } => f.write_str("the other device doesn't have enough free space"),
            Self::Changed => {
                f.write_str("the files changed while they were being sent, so nothing was kept")
            }
            Self::Other(e) => write!(f, "{e:#}"),
        }
    }
}

impl std::error::Error for SendError {}

impl From<anyhow::Error> for SendError {
    fn from(e: anyhow::Error) -> Self {
        Self::Other(e)
    }
}

type Report = Arc<dyn Fn(Progress) + Send + Sync>;

struct Source {
    path: PathBuf,
    size: u64,
    modified: SystemTime,
}

/// What is being sent. The files are read again on every attempt.
struct Parcel {
    entries: Vec<Entry>,
    /// `None` for folders.
    sources: Vec<Option<Source>>,
    layout: Layout,
    id: TransferId,
    attempt: [u8; 16],
}

/// Sends files and folders, reconnecting and carrying on if the connection drops.
/// Returns once the other device has everything safely on disk.
pub async fn send(
    store: &Store,
    peer: &Peer,
    paths: &[PathBuf],
    options: SendOptions,
    report: impl Fn(Progress) + Send + Sync + 'static,
) -> Result<(), SendError> {
    let report: Report = Arc::new(report);
    let parcel = Arc::new(block_in_place(|| scan(paths, &report))?);
    let addr = options
        .addr
        .or(peer.addr)
        .with_context(|| format!("no address is known for {}", peer.name))?;
    let config = tls::client(store.identity(), Trust::Only(peer.id), ALPN_TRANSFER)?;
    let link = Link::Direct {
        addr,
        connector: TlsConnector::from(config),
    };
    carry(link, parcel, options, report).await
}

/// Sends to a phone that has the web app open.
pub async fn send_to_phone(
    phones: &Arc<Phones>,
    id: DeviceId,
    paths: &[PathBuf],
    options: SendOptions,
    report: impl Fn(Progress) + Send + Sync + 'static,
) -> Result<(), SendError> {
    let report: Report = Arc::new(report);
    let parcel = Arc::new(block_in_place(|| scan(paths, &report))?);
    carry(Link::Phone(phones.clone(), id), parcel, options, report).await
}

async fn carry(
    link: Link,
    parcel: Arc<Parcel>,
    options: SendOptions,
    report: Report,
) -> Result<(), SendError> {
    let mut accepted = false;
    let mut best = 0;
    let mut last_progress = Instant::now();
    let mut pause = Duration::from_millis(500);
    loop {
        let sent = Arc::new(AtomicU64::new(0));
        let error = match attempt(&link, &parcel, &options, &report, &sent, &mut accepted).await {
            Err(SendError::Other(e)) => e,
            finished => return finished,
        };
        // Before anyone said yes, a failure is more useful than waiting.
        if !accepted {
            return Err(error.into());
        }
        let done = sent.load(Ordering::Relaxed);
        if done > best {
            best = done;
            last_progress = Instant::now();
            pause = Duration::from_millis(500);
        }
        if last_progress.elapsed() >= options.retry_for {
            return Err(error.context(LOST).into());
        }
        report(Progress::Reconnecting);
        tokio::time::sleep(pause).await;
        pause = (pause * 2).min(Duration::from_secs(5));
    }
}

#[derive(Clone)]
enum Link {
    Direct {
        addr: SocketAddr,
        connector: TlsConnector,
    },
    Phone(Arc<Phones>, DeviceId),
}

impl Link {
    async fn open(&self) -> Result<Box<dyn Wire>> {
        let (addr, connector) = match self {
            Self::Direct { addr, connector } => (*addr, connector),
            Self::Phone(phones, id) => {
                let stream = tokio::time::timeout(CONNECT, phones.open(id)).await;
                return Ok(Box::new(
                    stream.context("Tachyon isn't open on the phone")??,
                ));
            }
        };
        let tcp = timed(CONNECT, TcpStream::connect(addr))
            .await
            .with_context(|| format!("could not reach {addr}"))?;
        tune(&tcp)?;
        let stream = timed(CONNECT, connector.connect(tls::server_name(), tcp))
            .await
            .context("the device at that address isn't the one you paired")?;
        Ok(Box::new(stream))
    }
}

/// How long data may go unconfirmed before the connection counts as lost.
#[cfg(any(target_os = "linux", target_os = "android"))]
const SILENCE: Duration = Duration::from_secs(20);

/// Notices a device that vanished without saying so, such as a laptop going to sleep.
pub(crate) fn tune(tcp: &TcpStream) -> Result<()> {
    tcp.set_nodelay(true)?;
    let socket = socket2::SockRef::from(tcp);
    // While nothing is being sent, such as when the other device saves the last of it.
    let alive = socket2::TcpKeepalive::new()
        .with_time(Duration::from_secs(10))
        .with_interval(Duration::from_secs(4))
        .with_retries(3);
    socket.set_tcp_keepalive(&alive)?;
    // While data is on its way. The system would otherwise keep trying for many minutes.
    #[cfg(any(target_os = "linux", target_os = "android"))]
    socket.set_tcp_user_timeout(Some(SILENCE))?;
    Ok(())
}

async fn attempt(
    link: &Link,
    parcel: &Arc<Parcel>,
    options: &SendOptions,
    report: &Report,
    sent: &Arc<AtomicU64>,
    accepted: &mut bool,
) -> Result<(), SendError> {
    let mut stream = link.open().await?;
    let hello = Hello::Offer {
        attempt: parcel.attempt,
        entries: parcel.entries.len() as u32,
    };
    write_frame(&mut stream, &hello).await?;
    for batch in batches(&parcel.entries) {
        write_frame(&mut stream, &batch).await?;
    }
    if !*accepted {
        report(Progress::Waiting);
    }
    // Covers the person deciding, or the other device checking what it already has.
    let held_lists = match read_frame(&mut stream, DECIDE + FLUSH)
        .await
        .context("the other device closed the connection. Is it still paired with this one?")?
    {
        Reply::Accepted { held_lists } => held_lists,
        Reply::AlreadyDone => return Ok(()),
        Reply::Declined => return Err(SendError::Declined),
        Reply::NoSpace(free) => {
            return Err(SendError::NoSpace {
                free,
                needed: parcel.layout.bytes,
            })
        }
    };
    *accepted = true;

    let mut held: Vec<Run> = Vec::new();
    for _ in 0..held_lists {
        let list: Vec<Run> = read_frame(&mut stream, IDLE).await?;
        held.extend(list);
    }
    let missing = gaps(&held, parcel.layout.chunks())?;
    let left: u64 = missing.iter().map(|r| r.1).sum();
    sent.store(
        parcel.layout.bytes.saturating_sub(left * CHUNK),
        Ordering::Relaxed,
    );
    let work = Arc::new(Work {
        parcel: parcel.clone(),
        queue: Mutex::new(missing),
        sent: sent.clone(),
        report: report.clone(),
    });

    // Dropping this stops the extra connections if the main one fails.
    let mut extra = JoinSet::new();
    if matches!(link, Link::Direct { .. }) && left * CHUNK >= WORTH_EXTRA {
        for _ in 1..options.connections {
            let (link, work) = (link.clone(), work.clone());
            extra.spawn(async move {
                // One that can't connect is no loss. The others do its share.
                let Ok(mut stream) = link.open().await else {
                    return Ok(());
                };
                let transfer = work.parcel.id;
                write_frame(&mut stream, &Hello::Extra { transfer }).await?;
                work.run(&mut stream).await?;
                let Saved = read_frame(&mut stream, IDLE).await?;
                anyhow::Ok(())
            });
        }
    }
    work.run(&mut stream).await?;
    while let Some(result) = extra.join_next().await {
        result.context("a connection stopped unexpectedly")??;
    }

    if block_in_place(|| parcel.changed()) {
        write_frame(&mut stream, &Finish::Changed).await?;
        let _ = stream.shutdown().await;
        return Err(SendError::Changed);
    }
    write_frame(&mut stream, &Finish::Complete).await?;
    let Saved = read_frame(&mut stream, FLUSH).await?;
    let _ = stream.shutdown().await;
    Ok(())
}

/// Chunks still to send, shared by all connections.
struct Work {
    parcel: Arc<Parcel>,
    /// Runs in reverse order, so the next one is at the end.
    queue: Mutex<Vec<Run>>,
    sent: Arc<AtomicU64>,
    report: Report,
}

impl Work {
    fn next(&self) -> Option<u64> {
        let mut queue = self.queue.lock().unwrap();
        let run = queue.last_mut()?;
        let chunk = run.0;
        *run = (run.0 + 1, run.1 - 1);
        if run.1 == 0 {
            queue.pop();
        }
        Some(chunk)
    }

    async fn run(&self, stream: &mut impl Wire) -> Result<()> {
        // Groups small files into fewer packets.
        let mut out = BufWriter::with_capacity(256 * 1024, stream);
        let mut buf = Vec::new();
        let mut open: Option<(usize, fs::File)> = None;
        while let Some(chunk) = self.next() {
            let spot = self.parcel.layout.spot(chunk).context("no such chunk")?;
            block_in_place(|| {
                if open.as_ref().map(|o| o.0) != Some(spot.entry) {
                    let source = self.parcel.sources[spot.entry].as_ref();
                    let path = &source.context("a folder has no data")?.path;
                    open = fs::File::open(path).ok().map(|f| (spot.entry, f));
                }
                buf.clear();
                buf.extend_from_slice(&chunk.to_le_bytes());
                buf.resize(8 + spot.len, 0);
                let read = match &open {
                    Some((_, file)) => read_at(file, &mut buf[8..], spot.offset),
                    None => Err(io::ErrorKind::NotFound.into()),
                };
                if read.is_err() {
                    // The file shrank or went away. Fill the gap so the connection stays
                    // in step. The check at the end then calls the transfer off.
                    buf[8..].fill(0);
                }
                let hash = blake3::hash(&buf[8..]);
                buf.extend_from_slice(hash.as_bytes());
                anyhow::Ok(())
            })?;
            timed(IDLE, out.write_all(&buf)).await?;
            let done = self.sent.fetch_add(spot.len as u64, Ordering::Relaxed) + spot.len as u64;
            let total = self.parcel.layout.bytes;
            (self.report)(Progress::Sending {
                done: done.min(total),
                total,
            });
        }
        timed(IDLE, out.write_u64_le(END)).await?;
        timed(IDLE, out.flush()).await
    }
}

/// The chunks not covered by `held`, in reverse order.
fn gaps(held: &[Run], chunks: u64) -> Result<Vec<Run>> {
    let mut out = Vec::new();
    let mut next = 0;
    for &(start, len) in held {
        let end = start.checked_add(len).context("garbled message")?;
        ensure!(start >= next && len > 0 && end <= chunks, "garbled message");
        if start > next {
            out.push((next, start - next));
        }
        next = end;
    }
    if next < chunks {
        out.push((next, chunks - next));
    }
    out.reverse();
    Ok(out)
}

impl Parcel {
    fn changed(&self) -> bool {
        self.sources.iter().flatten().any(|source| {
            // Opening it as well catches a file that stopped being readable.
            let meta = fs::File::open(&source.path).and_then(|f| f.metadata());
            !meta
                .is_ok_and(|m| m.len() == source.size && m.modified().ok() == Some(source.modified))
        })
    }
}

fn scan(paths: &[PathBuf], report: &Report) -> Result<Parcel> {
    let mut found = Scan {
        entries: Vec::new(),
        sources: Vec::new(),
        report,
    };
    let mut used = HashSet::new();
    for path in paths {
        // Follows a link the person named themselves, unlike links inside folders.
        let real = path
            .canonicalize()
            .with_context(|| format!("could not find {}", path.display()))?;
        let name = path
            .file_name()
            .or(real.file_name())
            .context("can't send a whole disk")?
            .to_string_lossy()
            .into_owned();
        let mut unique = name.clone();
        let mut n = 2;
        while !used.insert(key(&unique)) {
            unique = numbered(&name, n);
            n += 1;
        }
        found.add(&real, vec![unique])?;
    }
    ensure!(!found.entries.is_empty(), "there is nothing to send");
    let mut attempt = [0; 16];
    getrandom::fill(&mut attempt).map_err(|e| anyhow::anyhow!("no randomness: {e}"))?;
    Ok(Parcel {
        layout: Layout::new(&found.entries)?,
        id: transfer_id(&found.entries),
        entries: found.entries,
        sources: found.sources,
        attempt,
    })
}

struct Scan<'a> {
    entries: Vec<Entry>,
    sources: Vec<Option<Source>>,
    report: &'a Report,
}

impl Scan<'_> {
    fn add(&mut self, path: &Path, name: Vec<String>) -> Result<()> {
        let problem = || format!("could not read {}", path.display());
        if self.entries.len() >= MAX_ENTRIES {
            bail!("more than {MAX_ENTRIES} files at once");
        }
        let meta = fs::symlink_metadata(path).with_context(problem)?;
        if meta.is_dir() {
            self.entries.push(Entry {
                path: name.clone(),
                file: None,
            });
            self.sources.push(None);
            let mut items = fs::read_dir(path)
                .and_then(|items| items.collect::<io::Result<Vec<_>>>())
                .with_context(problem)?;
            // The same folder must always give the same list, or resuming won't match.
            items.sort_by_key(|i| i.file_name());
            for item in items {
                let mut inner = name.clone();
                inner.push(item.file_name().to_string_lossy().into_owned());
                self.add(&item.path(), inner)?;
            }
        } else if meta.is_file() {
            // Finding out now beats failing halfway through.
            fs::File::open(path).with_context(problem)?;
            let modified = meta.modified().with_context(problem)?;
            let seconds = match modified.duration_since(UNIX_EPOCH) {
                Ok(after) => after.as_secs() as i64,
                Err(before) => -(before.duration().as_secs() as i64),
            };
            self.entries.push(Entry {
                path: name,
                file: Some(FileInfo {
                    size: meta.len(),
                    modified: seconds,
                }),
            });
            self.sources.push(Some(Source {
                path: path.to_owned(),
                size: meta.len(),
                modified,
            }));
        } else {
            (self.report)(Progress::Skipped(path.to_owned()));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gaps_are_what_is_not_held() {
        assert_eq!(gaps(&[], 5).unwrap(), [(0, 5)]);
        assert_eq!(gaps(&[(0, 2), (3, 1)], 6).unwrap(), [(4, 2), (2, 1)]);
        assert_eq!(gaps(&[(0, 5)], 5).unwrap(), []);
        assert!(gaps(&[(3, 9)], 5).is_err());
        assert!(gaps(&[(u64::MAX, 2)], 5).is_err());
        assert!(gaps(&[(2, 2), (1, 1)], 5).is_err());
    }
}

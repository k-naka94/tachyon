//! What goes over the wire, and strict limits on reading it.

use std::time::Duration;

use anyhow::{bail, ensure, Context, Result};
use serde::{de::DeserializeOwned, Deserialize, Serialize};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};

pub const CHUNK: u64 = 1024 * 1024;
/// The largest single message. Longer lists are split up.
pub const MAX_FRAME: usize = 1024 * 1024;
pub const MAX_ENTRIES: usize = 2_000_000;
/// All names in one transfer together.
pub const MAX_LIST_BYTES: usize = 256 * 1024 * 1024;
/// How long to wait for the other side to say anything while data should be moving.
pub const IDLE: Duration = Duration::from_secs(30);
/// How long someone has to answer an offer.
pub const DECIDE: Duration = Duration::from_secs(300);
/// How long the receiver may take to flush everything to disk at the end.
pub const FLUSH: Duration = Duration::from_secs(600);
/// Sent instead of a chunk number when a connection has nothing left to send.
pub const END: u64 = u64::MAX;

pub type TransferId = [u8; 32];

/// Anything a transfer can travel over.
pub trait Wire: AsyncRead + AsyncWrite + Unpin + Send + Sync {}
impl<T: AsyncRead + AsyncWrite + Unpin + Send + Sync> Wire for T {}

#[derive(Debug, Serialize, Deserialize)]
pub enum Hello {
    /// Offers a transfer. `attempt` stays the same when the sender reconnects.
    Offer { attempt: [u8; 16], entries: u32 },
    /// Carries extra data for a transfer that was already accepted.
    Extra { transfer: TransferId },
    /// A phone asks for a code to show to a friend, while there is a party.
    Code,
    /// Tells a phone whether there is a party, and whether it may show a code.
    Party { on: bool, codes: bool },
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Entry {
    /// Folder names from the top down, then the file's own name.
    pub path: Vec<String>,
    /// `None` for a folder.
    pub file: Option<FileInfo>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileInfo {
    pub size: u64,
    /// Seconds since 1970.
    pub modified: i64,
}

#[derive(Debug, Serialize, Deserialize)]
pub enum Reply {
    Declined,
    /// There isn't room. Holds the bytes available.
    NoSpace(u64),
    /// Go ahead. The list that follows holds the chunks that already arrived.
    Accepted {
        held_lists: u32,
    },
    /// Everything arrived earlier, but the sender missed the confirmation.
    AlreadyDone,
}

/// A run of chunks: first number, then how many.
pub type Run = (u64, u64);

#[derive(Debug, Serialize, Deserialize)]
pub enum Finish {
    Complete,
    /// The sender's files changed while they were being sent.
    Changed,
}

/// Sent once the files are safely on disk, and to confirm each extra connection.
#[derive(Debug, Serialize, Deserialize)]
pub struct Saved;

pub async fn write_frame<T: Serialize>(w: &mut (impl AsyncWrite + Unpin), msg: &T) -> Result<()> {
    let body = postcard::to_stdvec(msg)?;
    ensure!(body.len() <= MAX_FRAME, "message too long");
    let mut frame = Vec::with_capacity(4 + body.len());
    frame.extend_from_slice(&(body.len() as u32).to_le_bytes());
    frame.extend_from_slice(&body);
    timed(IDLE, w.write_all(&frame)).await?;
    timed(IDLE, w.flush()).await
}

pub async fn read_frame<T: DeserializeOwned>(
    r: &mut (impl AsyncRead + Unpin),
    wait: Duration,
) -> Result<T> {
    let (msg, _) = read_frame_sized(r, wait).await?;
    Ok(msg)
}

pub async fn read_frame_sized<T: DeserializeOwned>(
    r: &mut (impl AsyncRead + Unpin),
    wait: Duration,
) -> Result<(T, usize)> {
    let len = timed(wait, r.read_u32_le()).await? as usize;
    ensure!(len <= MAX_FRAME, "message too long");
    let mut body = vec![0; len];
    timed(IDLE, r.read_exact(&mut body)).await?;
    Ok((decode(&body)?, len))
}

pub fn decode<T: DeserializeOwned>(body: &[u8]) -> Result<T> {
    let (msg, rest) = postcard::take_from_bytes(body).context("garbled message")?;
    ensure!(rest.is_empty(), "garbled message");
    Ok(msg)
}

pub async fn timed<T>(
    wait: Duration,
    work: impl std::future::Future<Output = std::io::Result<T>>,
) -> Result<T> {
    match tokio::time::timeout(wait, work).await {
        Ok(result) => Ok(result?),
        Err(_) => bail!("the other device stopped responding"),
    }
}

/// Splits a list into frames that each stay under the limit.
pub fn batches(entries: &[Entry]) -> Vec<&[Entry]> {
    let mut out = Vec::new();
    let (mut start, mut size) = (0, 0);
    for (i, entry) in entries.iter().enumerate() {
        let len = 40 + entry.path.iter().map(|p| p.len() + 5).sum::<usize>();
        if size + len > MAX_FRAME / 2 && i > start {
            out.push(&entries[start..i]);
            (start, size) = (i, 0);
        }
        size += len;
    }
    if start < entries.len() {
        out.push(&entries[start..]);
    }
    out
}

/// Identifies a transfer by its contents list, so an interrupted one is recognised later.
pub fn transfer_id(entries: &[Entry]) -> TransferId {
    let mut hash = blake3::Hasher::new_derive_key("tachyon v1 transfer");
    for entry in entries {
        let bytes = postcard::to_stdvec(entry).expect("entries always encode");
        hash.update(&(bytes.len() as u64).to_le_bytes());
        hash.update(&bytes);
    }
    *hash.finalize().as_bytes()
}

/// Numbers every chunk of every file in one sequence. Both sides work this out from the
/// list, so a chunk number alone says which file, position and length it is.
#[derive(Debug)]
pub struct Layout {
    /// First chunk number of each entry, plus the total at the end.
    first: Vec<u64>,
    sizes: Vec<u64>,
    pub bytes: u64,
}

pub struct Spot {
    pub entry: usize,
    pub offset: u64,
    pub len: usize,
}

impl Layout {
    pub fn new(entries: &[Entry]) -> Result<Self> {
        let mut first = Vec::with_capacity(entries.len() + 1);
        let mut sizes = Vec::with_capacity(entries.len());
        let (mut next, mut bytes) = (0u64, 0u64);
        for entry in entries {
            first.push(next);
            let size = entry.file.as_ref().map_or(0, |f| f.size);
            // Files can't be larger than what a signed position can address.
            ensure!(size <= i64::MAX as u64, "file size out of range");
            bytes = bytes.checked_add(size).context("total size out of range")?;
            next += size.div_ceil(CHUNK);
            sizes.push(size);
        }
        ensure!(bytes <= i64::MAX as u64, "total size out of range");
        first.push(next);
        Ok(Self {
            first,
            sizes,
            bytes,
        })
    }

    pub fn chunks(&self) -> u64 {
        *self.first.last().expect("never empty")
    }

    pub fn spot(&self, chunk: u64) -> Option<Spot> {
        if chunk >= self.chunks() {
            return None;
        }
        // The last entry that starts at or before this chunk is the one that holds it.
        let entry = self.first.partition_point(|&f| f <= chunk) - 1;
        let offset = (chunk - self.first[entry]) * CHUNK;
        let len = (self.sizes[entry] - offset).min(CHUNK) as usize;
        Some(Spot { entry, offset, len })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    fn file(size: u64) -> Entry {
        Entry {
            path: vec!["x".into()],
            file: Some(FileInfo { size, modified: 0 }),
        }
    }

    #[test]
    fn huge_sizes_are_refused_not_wrapped() {
        assert!(Layout::new(&[file(u64::MAX)]).is_err());
        assert!(Layout::new(&[file(i64::MAX as u64), file(i64::MAX as u64)]).is_err());
    }

    proptest! {
        #[test]
        fn chunks_cover_every_byte_once(sizes in prop::collection::vec(0u64..5 * CHUNK, 0..20)) {
            let entries: Vec<_> = sizes.iter().map(|&s| file(s)).collect();
            let layout = Layout::new(&entries).unwrap();
            let mut covered = vec![0u64; sizes.len()];
            for chunk in 0..layout.chunks() {
                let spot = layout.spot(chunk).unwrap();
                prop_assert_eq!(spot.offset, covered[spot.entry]);
                prop_assert!(spot.len > 0);
                covered[spot.entry] += spot.len as u64;
            }
            prop_assert_eq!(covered, sizes);
            prop_assert!(layout.spot(layout.chunks()).is_none());
            prop_assert!(layout.spot(END).is_none());
        }

        #[test]
        fn garbage_never_panics(bytes in prop::collection::vec(any::<u8>(), 0..400)) {
            let _ = decode::<Hello>(&bytes);
            let _ = decode::<Vec<Entry>>(&bytes);
            let _ = decode::<Reply>(&bytes);
            let _ = decode::<Vec<Run>>(&bytes);
            let _ = decode::<Finish>(&bytes);
        }
    }
}

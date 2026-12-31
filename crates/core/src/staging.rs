//! Where a transfer lives until it is complete.
//!
//! Everything is built inside a private folder within the destination:
//!
//! ```text
//! Downloads/.lan-drop-incoming/<transfer>/journal   which chunks have arrived
//! Downloads/.lan-drop-incoming/<transfer>/tree/...  the files, under safe names
//! Downloads/.lan-drop-incoming/<transfer>/complete  present once every byte is on disk
//! ```
//!
//! Only when it is complete does each top-level item move into the destination, under a name
//! that isn't taken.

use std::{
    fs::{self, File, OpenOptions},
    io::{self, Read, Write},
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicU64, Ordering},
        Mutex, MutexGuard,
    },
    time::{Duration, UNIX_EPOCH},
};

use anyhow::{ensure, Context, Result};

use crate::{
    names::{numbered, safe_paths},
    proto::{Entry, Layout, Run, Spot, TransferId},
    store::private,
    DeviceId,
};

const FOLDER: &str = ".lan-drop-incoming";
const RECORD: usize = 8 + 32;
/// Unfinished transfers are removed after this long.
const KEEP: Duration = Duration::from_secs(7 * 24 * 3600);

/// Two transfers finishing together must not pick the same name.
static PLACING: Mutex<()> = Mutex::new(());

pub struct Staging {
    dir: PathBuf,
    dest: PathBuf,
    entries: Vec<Entry>,
    paths: Vec<PathBuf>,
    pub layout: Layout,
    /// One bit per chunk, set when a chunk is claimed for writing.
    claimed: Mutex<Vec<u64>>,
    journal: Mutex<File>,
    missing: AtomicU64,
    held_bytes: AtomicU64,
}

pub enum Opened {
    Ready(Staging),
    /// It was already complete. These are the places the last items went to.
    Placed(Vec<PathBuf>),
}

/// Remembers the file it wrote last, because chunks mostly arrive in order.
#[derive(Default)]
pub struct Writer {
    open: Option<(usize, File)>,
}

fn dir_for(dest: &Path, from: &DeviceId, id: &TransferId) -> PathBuf {
    let hex = |b: &[u8]| b.iter().map(|b| format!("{b:02x}")).collect::<String>();
    dest.join(FOLDER)
        .join(format!("{}-{}", hex(&from.0[..8]), hex(&id[..16])))
}

/// True if this exact transfer from this device was accepted before and not finished.
pub fn started(dest: &Path, from: &DeviceId, id: &TransferId) -> bool {
    dir_for(dest, from, id).join("journal").is_file()
}

pub fn remove(dest: &Path, from: &DeviceId, id: &TransferId) {
    let _ = fs::remove_dir_all(dir_for(dest, from, id));
    let _ = fs::remove_dir(dest.join(FOLDER));
}

/// Clears out transfers nobody came back to. Complete ones are left for their sender.
pub fn remove_old(dest: &Path) {
    let Ok(items) = fs::read_dir(dest.join(FOLDER)) else {
        return;
    };
    for dir in items.flatten().map(|i| i.path()) {
        let age = fs::metadata(dir.join("journal"))
            .and_then(|m| m.modified())
            .ok()
            .and_then(|m| m.elapsed().ok());
        if age.is_some_and(|a| a > KEEP) && !dir.join("complete").exists() {
            let _ = fs::remove_dir_all(dir);
        }
    }
    let _ = fs::remove_dir(dest.join(FOLDER));
}

impl Staging {
    pub fn open(
        dest: &Path,
        from: &DeviceId,
        id: &TransferId,
        entries: Vec<Entry>,
        layout: Layout,
    ) -> Result<Opened> {
        let dir = dir_for(dest, from, id);
        let tree = dir.join("tree");
        let paths: Vec<PathBuf> = safe_paths(&entries)?
            .iter()
            .map(|parts| tree.join(parts.iter().collect::<PathBuf>()))
            .collect();

        if dir.join("complete").exists() {
            return Ok(Opened::Placed(place(&dir, dest)?));
        }

        fs::create_dir_all(&tree).context("could not create the folder for incoming files")?;
        private(&dest.join(FOLDER), 0o700)?;
        for (entry, path) in entries.iter().zip(&paths) {
            match &entry.file {
                None => fs::create_dir_all(path)?,
                // Empty files have no chunks, so nothing else would create them.
                Some(info) if info.size == 0 => drop(open_for_writing(path)?),
                Some(_) => {}
            }
        }

        let journal_path = dir.join("journal");
        let mut old = Vec::new();
        if let Ok(mut file) = File::open(&journal_path) {
            file.read_to_end(&mut old)?;
        }
        let journal = OpenOptions::new()
            .create(true)
            .append(true)
            .open(&journal_path)?;
        // A crash can cut the last record short.
        journal.set_len((old.len() / RECORD * RECORD) as u64)?;

        let missing = layout.chunks();
        let mut staging = Self {
            dir,
            dest: dest.to_owned(),
            claimed: Mutex::new(vec![0; missing.div_ceil(64) as usize]),
            entries,
            paths,
            layout,
            journal: Mutex::new(journal),
            missing: AtomicU64::new(missing),
            held_bytes: AtomicU64::new(0),
        };
        staging.check_held(&old)?;
        Ok(Opened::Ready(staging))
    }

    /// Reads back every chunk the journal lists. After a power cut the journal can be ahead
    /// of the data, so only what is really there counts.
    fn check_held(&mut self, journal: &[u8]) -> Result<()> {
        let mut buf = Vec::new();
        let mut open: Option<(usize, File)> = None;
        for record in journal.as_chunks::<RECORD>().0 {
            let (number, hash) = record.split_at(8);
            let chunk = u64::from_le_bytes(number.try_into()?);
            let Some(spot) = self.layout.spot(chunk) else {
                continue;
            };
            if open.as_ref().map(|o| o.0) != Some(spot.entry) {
                open = File::open(&self.paths[spot.entry])
                    .ok()
                    .map(|f| (spot.entry, f));
            }
            let Some((_, file)) = &open else { continue };
            buf.resize(spot.len, 0);
            let good = read_at(file, &mut buf, spot.offset).is_ok()
                && blake3::hash(&buf).as_bytes() == hash;
            if good && self.claim(chunk) {
                self.count(&spot);
            }
        }
        Ok(())
    }

    fn claimed(&self) -> MutexGuard<'_, Vec<u64>> {
        self.claimed.lock().unwrap()
    }

    fn claim(&self, chunk: u64) -> bool {
        let mut bits = self.claimed();
        let word = &mut bits[(chunk / 64) as usize];
        let bit = 1 << (chunk % 64);
        let new = *word & bit == 0;
        *word |= bit;
        new
    }

    fn count(&self, spot: &Spot) {
        self.held_bytes.fetch_add(spot.len as u64, Ordering::AcqRel);
        self.missing.fetch_sub(1, Ordering::AcqRel);
    }

    /// Saves one chunk. `data` must be exactly the length the list calls for.
    pub fn write(
        &self,
        writer: &mut Writer,
        chunk: u64,
        data: &[u8],
        hash: &blake3::Hash,
    ) -> Result<()> {
        let spot = self.layout.spot(chunk).context("no such chunk")?;
        ensure!(spot.len == data.len(), "chunk has the wrong length");
        if !self.claim(chunk) {
            return Ok(());
        }
        if writer.open.as_ref().map(|o| o.0) != Some(spot.entry) {
            writer.open = Some((spot.entry, open_for_writing(&self.paths[spot.entry])?));
        }
        let (_, file) = writer.open.as_ref().expect("opened above");
        write_at(file, data, spot.offset).context("could not save a file")?;

        let mut record = [0; RECORD];
        record[..8].copy_from_slice(&chunk.to_le_bytes());
        record[8..].copy_from_slice(hash.as_bytes());
        self.journal.lock().unwrap().write_all(&record)?;
        self.count(&spot);
        Ok(())
    }

    pub fn missing(&self) -> u64 {
        self.missing.load(Ordering::Acquire)
    }

    pub fn held_bytes(&self) -> u64 {
        self.held_bytes.load(Ordering::Acquire)
    }

    pub fn held_runs(&self) -> Vec<Run> {
        let bits = self.claimed();
        let mut runs: Vec<Run> = Vec::new();
        for chunk in 0..self.layout.chunks() {
            if bits[(chunk / 64) as usize] & (1 << (chunk % 64)) != 0 {
                match runs.last_mut() {
                    Some((start, len)) if *start + *len == chunk => *len += 1,
                    _ => runs.push((chunk, 1)),
                }
            }
        }
        runs
    }

    /// Puts the finished files in the destination. The sender may delete its copy after
    /// this, so it only returns once everything is on disk.
    pub fn finish(&self) -> Result<Vec<PathBuf>> {
        ensure!(self.missing() == 0, "some data is missing");
        for (entry, path) in self.entries.iter().zip(&self.paths) {
            if let Some(info) = &entry.file {
                let meta = fs::symlink_metadata(path)?;
                ensure!(
                    meta.is_file() && meta.len() == info.size,
                    "a file has the wrong size"
                );
                let time = match u64::try_from(info.modified) {
                    Ok(after) => UNIX_EPOCH.checked_add(Duration::from_secs(after)),
                    Err(_) => {
                        UNIX_EPOCH.checked_sub(Duration::from_secs(info.modified.unsigned_abs()))
                    }
                };
                // Losing a date isn't worth failing over.
                if let Some(time) = time {
                    let _ = OpenOptions::new()
                        .write(true)
                        .open(path)
                        .and_then(|f| f.set_modified(time));
                }
                mark_as_downloaded(path);
            }
        }
        flush(&self.dir)?;
        File::create(self.dir.join("complete"))?.sync_all()?;
        place(&self.dir, &self.dest)
    }
}

/// Moves each top-level item out of the finished tree. Safe to repeat after a crash.
fn place(dir: &Path, dest: &Path) -> Result<Vec<PathBuf>> {
    let _one_at_a_time = PLACING.lock().unwrap();
    let mut items: Vec<_> = match fs::read_dir(dir.join("tree")) {
        Ok(items) => items.collect::<io::Result<_>>()?,
        Err(e) if e.kind() == io::ErrorKind::NotFound => Vec::new(),
        Err(e) => return Err(e.into()),
    };
    items.sort_by_key(|i| i.file_name());
    let mut placed = Vec::new();
    for item in items {
        let name = item.file_name().to_string_lossy().into_owned();
        let mut target = dest.join(&name);
        let mut n = 2;
        while !rename_new(&item.path(), &target)? {
            target = dest.join(numbered(&name, n));
            n += 1;
        }
        placed.push(target);
    }
    flush(dest)?;
    fs::remove_dir_all(dir)?;
    let _ = fs::remove_dir(dest.join(FOLDER));
    Ok(placed)
}

/// Renames only if nothing has the new name. Returns false if something does.
fn rename_new(from: &Path, to: &Path) -> Result<bool> {
    #[cfg(any(target_os = "linux", target_os = "android", target_vendor = "apple"))]
    {
        use rustix::{
            fs::{renameat_with, RenameFlags, CWD},
            io::Errno,
        };
        match renameat_with(CWD, from, CWD, to, RenameFlags::NOREPLACE) {
            Ok(()) => return Ok(true),
            Err(Errno::EXIST) => return Ok(false),
            // Some file systems, such as network drives, can't do this in one step.
            Err(Errno::INVAL | Errno::NOSYS | Errno::NOTSUP) => {}
            Err(e) => return Err(e).context("could not move a finished file into place"),
        }
    }
    if fs::symlink_metadata(to).is_ok() {
        return Ok(false);
    }
    fs::rename(from, to).context("could not move a finished file into place")?;
    Ok(true)
}

/// Waits until written data is on disk.
fn flush(path: &Path) -> Result<()> {
    #[cfg(any(target_os = "linux", target_os = "android"))]
    rustix::fs::syncfs(File::open(path)?).context("could not finish writing to disk")?;
    #[cfg(all(unix, not(any(target_os = "linux", target_os = "android"))))]
    {
        let _ = path;
        rustix::fs::sync();
    }
    #[cfg(not(unix))]
    let _ = path; // Before the Windows version ships, flush each file here.
    Ok(())
}

/// Lets macOS run its usual checks on files from elsewhere.
fn mark_as_downloaded(path: &Path) {
    #[cfg(target_os = "macos")]
    {
        let now = std::time::SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.as_secs());
        let value = format!("0081;{now:08x};LAN Drop;");
        let _ = xattr::set(path, "com.apple.quarantine", value.as_bytes());
    }
    #[cfg(not(target_os = "macos"))]
    let _ = path;
}

fn open_for_writing(path: &Path) -> Result<File> {
    OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(path)
        .context("could not create a file")
}

#[cfg(unix)]
pub fn read_at(file: &File, buf: &mut [u8], offset: u64) -> io::Result<()> {
    std::os::unix::fs::FileExt::read_exact_at(file, buf, offset)
}

#[cfg(unix)]
fn write_at(file: &File, buf: &[u8], offset: u64) -> io::Result<()> {
    std::os::unix::fs::FileExt::write_all_at(file, buf, offset)
}

#[cfg(windows)]
pub fn read_at(file: &File, mut buf: &mut [u8], mut offset: u64) -> io::Result<()> {
    while !buf.is_empty() {
        match std::os::windows::fs::FileExt::seek_read(file, buf, offset)? {
            0 => return Err(io::ErrorKind::UnexpectedEof.into()),
            n => {
                buf = &mut buf[n..];
                offset += n as u64;
            }
        }
    }
    Ok(())
}

#[cfg(windows)]
fn write_at(file: &File, mut buf: &[u8], mut offset: u64) -> io::Result<()> {
    while !buf.is_empty() {
        let n = std::os::windows::fs::FileExt::seek_write(file, buf, offset)?;
        buf = &buf[n..];
        offset += n as u64;
    }
    Ok(())
}

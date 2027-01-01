//! This device's key and the list of paired devices, kept in one private folder.

use std::{
    fs,
    io::Write,
    net::SocketAddr,
    path::{Path, PathBuf},
    sync::Mutex,
};

use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};

use crate::{names::printable, DeviceId, Identity};

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Peer {
    pub id: DeviceId,
    pub name: String,
    /// Where the device was last seen. Only a hint: the key is what is trusted.
    pub addr: Option<SocketAddr>,
}

pub struct Store {
    dir: PathBuf,
    identity: Identity,
    lock: Mutex<()>,
}

/// The app was called lan-drop before it had a name. Moves that folder over, once.
fn keep_old_pairings(dir: &Path) {
    let old = dir.with_file_name("lan-drop");
    if dir.ends_with("tachyon") && !dir.exists() && old.join("device.key").is_file() {
        // If this fails, the app starts fresh and the devices pair again.
        let _ = fs::rename(&old, dir);
    }
}

impl Store {
    /// Opens the folder, creating it and a new key the first time.
    pub fn open(dir: &Path) -> Result<Self> {
        keep_old_pairings(dir);
        fs::create_dir_all(dir).with_context(|| format!("could not create {}", dir.display()))?;
        private(dir, 0o700)?;
        let path = dir.join("device.key");
        let identity = match fs::read(&path) {
            Ok(der) => Identity::from_key(der)?,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                let new = Identity::generate()?;
                write_private(&path, new.key.secret_pkcs8_der())?;
                new
            }
            Err(e) => return Err(e).context("could not read this device's key"),
        };
        Ok(Self {
            dir: dir.to_owned(),
            identity,
            lock: Mutex::new(()),
        })
    }

    pub fn identity(&self) -> &Identity {
        &self.identity
    }

    /// Read from disk each time, so forgetting a device takes effect at once everywhere.
    pub fn peers(&self) -> Result<Vec<Peer>> {
        match fs::read(self.dir.join("devices.json")) {
            Ok(json) => serde_json::from_slice(&json).context("the device list is damaged"),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Vec::new()),
            Err(e) => Err(e).context("could not read the device list"),
        }
    }

    pub fn peer(&self, id: &DeviceId) -> Option<Peer> {
        self.peers().ok()?.into_iter().find(|p| p.id == *id)
    }

    pub fn find(&self, name: &str) -> Result<Peer> {
        let mut found = self.peers()?;
        found.retain(|p| p.name.eq_ignore_ascii_case(name));
        match found.len() {
            1 => Ok(found.remove(0)),
            0 => bail!("no paired device is called '{name}'"),
            _ => bail!("more than one paired device is called '{name}'"),
        }
    }

    pub(crate) fn add(&self, id: DeviceId, name: &str, addr: Option<SocketAddr>) -> Result<Peer> {
        let _lock = self.lock.lock().unwrap();
        let mut peers = self.peers()?;
        peers.retain(|p| p.id != id);
        let base: String = printable(name).trim().chars().take(40).collect();
        let base = if base.is_empty() {
            "Device".into()
        } else {
            base
        };
        // A new device can't take the name of one that is already trusted.
        let mut name = base.clone();
        let mut n = 2;
        while peers.iter().any(|p| p.name.eq_ignore_ascii_case(&name)) {
            name = format!("{base} {n}");
            n += 1;
        }
        let peer = Peer { id, name, addr };
        peers.push(peer.clone());
        self.save(&peers)?;
        Ok(peer)
    }

    pub(crate) fn seen_at(&self, id: &DeviceId, addr: SocketAddr) -> Result<()> {
        let _lock = self.lock.lock().unwrap();
        let mut peers = self.peers()?;
        if let Some(peer) = peers.iter_mut().find(|p| p.id == *id) {
            if peer.addr != Some(addr) {
                peer.addr = Some(addr);
                self.save(&peers)?;
            }
        }
        Ok(())
    }

    pub fn forget(&self, id: &DeviceId) -> Result<()> {
        let _lock = self.lock.lock().unwrap();
        let mut peers = self.peers()?;
        peers.retain(|p| p.id != *id);
        self.save(&peers)
    }

    /// Something this device keeps beside its key. `None` if it isn't there or can't be used.
    pub(crate) fn keep<T: serde::de::DeserializeOwned>(&self, name: &str) -> Option<T> {
        serde_json::from_slice(&fs::read(self.dir.join(name)).ok()?).ok()
    }

    pub(crate) fn set_keep(&self, name: &str, value: &impl Serialize) -> Result<()> {
        write_private(&self.dir.join(name), &serde_json::to_vec_pretty(value)?)
    }

    fn save(&self, peers: &[Peer]) -> Result<()> {
        write_private(
            &self.dir.join("devices.json"),
            &serde_json::to_vec_pretty(peers)?,
        )
    }
}

/// Writes a new file next to the old one and swaps it in, so a crash can't leave half a file.
fn write_private(path: &Path, data: &[u8]) -> Result<()> {
    let tmp = path.with_extension(format!("tmp{}", std::process::id()));
    let _ = fs::remove_file(&tmp);
    let mut options = fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options.open(&tmp)?;
    file.write_all(data)?;
    file.sync_all()?;
    fs::rename(&tmp, path)?;
    Ok(())
}

pub(crate) fn private(path: &Path, mode: u32) -> Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(path, fs::Permissions::from_mode(mode))?;
    }
    #[cfg(not(unix))]
    let _ = (path, mode);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_pairings_from_before_the_name() {
        let root = tempfile::tempdir().unwrap();
        let id = Store::open(&root.path().join("lan-drop"))
            .unwrap()
            .identity()
            .id();
        let new = root.path().join("tachyon");
        assert!(Store::open(&new).unwrap().identity().id() == id);
        assert!(!root.path().join("lan-drop").exists());
        // A later lan-drop folder never replaces the current one.
        Store::open(&root.path().join("lan-drop")).unwrap();
        assert!(Store::open(&new).unwrap().identity().id() == id);
    }
}

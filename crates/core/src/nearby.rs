//! Finds devices on the local network, and lets them find this one.
//!
//! What is announced is only a hint about where to connect. Trust still comes from pairing:
//! a device that lies here fails the TLS handshake. The announcement carries a random
//! number and a tag that only devices already holding this device's key can recognise, so a
//! stranger can't tell who it is. The name is added only while a pairing code is showing.

use std::{
    net::{IpAddr, SocketAddr},
    sync::Mutex,
};

use anyhow::{anyhow, Result};
use mdns_sd::{ServiceDaemon, ServiceEvent, ServiceInfo};

use crate::{printable, DeviceId};

const SERVICE: &str = "_tachyon._tcp.local.";

#[derive(Debug, Clone)]
pub struct Found {
    /// Names this sighting, so `Gone` can refer to it.
    pub key: String,
    /// What the device calls itself, known only while it is pairing. Not proof of anything.
    pub name: String,
    pub addr: SocketAddr,
    /// It is showing a pairing code right now.
    pub pairing: bool,
    nonce: String,
    tag: String,
}

/// What this device announces. Apps that use the system's own discovery publish it themselves.
#[derive(Debug, Clone)]
pub struct Card {
    pub service: &'static str,
    /// The name of this one announcement. Random, and new each time the app starts.
    pub instance: String,
    pub port: u16,
    pub text: Vec<(&'static str, String)>,
}

impl Found {
    /// A device seen by the system's own discovery, from the text it announced. `None` if it
    /// isn't one of ours.
    pub fn read(
        key: String,
        addr: SocketAddr,
        text: impl Fn(&str) -> Option<String>,
    ) -> Option<Self> {
        let get = |k: &str| text(k).unwrap_or_default();
        let nonce = get("n");
        if nonce.is_empty() {
            return None;
        }
        let name: String = printable(&get("name")).chars().take(40).collect();
        Some(Self {
            key,
            name: if name.trim().is_empty() {
                "Device".into()
            } else {
                name
            },
            addr,
            pairing: get("pair") == "1",
            nonce,
            tag: get("t"),
        })
    }

    /// Whether this claims to be a device we know. Connecting is what proves it.
    pub fn is(&self, id: &DeviceId) -> bool {
        self.tag == tag(id, &self.nonce)
    }
}

#[derive(Debug, Clone)]
pub enum Sighting {
    Found(Found),
    Gone(String),
}

fn tag(id: &DeviceId, nonce: &str) -> String {
    let mut mac = blake3::Hasher::new_derive_key("tachyon v1 nearby tag");
    mac.update(&id.0);
    mac.update(nonce.as_bytes());
    mac.finalize().to_hex()[..32].to_owned()
}

pub struct Nearby {
    daemon: Option<ServiceDaemon>,
    name: String,
    nonce: String,
    id: DeviceId,
    port: u16,
    pairing: Mutex<bool>,
}

impl Nearby {
    /// Starts announcing this device, and reports the others. `None` for `port` only looks.
    pub fn start(
        id: DeviceId,
        name: &str,
        port: Option<u16>,
        on: impl Fn(Sighting) + Send + 'static,
    ) -> Result<Self> {
        let daemon = ServiceDaemon::new()?;
        let events = daemon.browse(SERVICE)?;
        let mut me = Self::quiet(id, name, port.unwrap_or(0))?;
        me.daemon = Some(daemon);
        if port.is_some() {
            me.announce()?;
        }
        let mine = me.nonce.clone();
        std::thread::Builder::new()
            .name("nearby".into())
            .spawn(move || {
                while let Ok(event) = events.recv() {
                    match event {
                        ServiceEvent::ServiceResolved(info) => {
                            if info.get_property_val_str("n") == Some(mine.as_str()) {
                                continue;
                            }
                            let Some(ip) = best(info.get_addresses_v4().into_iter().collect())
                            else {
                                continue;
                            };
                            let addr = SocketAddr::new(ip, info.get_port());
                            let text = |k: &str| info.get_property_val_str(k).map(str::to_owned);
                            if let Some(found) =
                                Found::read(info.get_fullname().to_owned(), addr, text)
                            {
                                on(Sighting::Found(found));
                            }
                        }
                        ServiceEvent::ServiceRemoved(_, key) => on(Sighting::Gone(key)),
                        _ => {}
                    }
                }
            })?;
        Ok(me)
    }

    /// Prepares the announcement and leaves publishing it, and looking for others, to the app.
    /// An iPhone only lets its own discovery service do that.
    pub fn quiet(id: DeviceId, name: &str, port: u16) -> Result<Self> {
        let mut random = [0u8; 8];
        getrandom::fill(&mut random).map_err(|e| anyhow!("no randomness: {e}"))?;
        Ok(Self {
            daemon: None,
            name: printable(name).chars().take(40).collect(),
            nonce: random.iter().map(|b| format!("{b:02x}")).collect(),
            id,
            port,
            pairing: Mutex::new(false),
        })
    }

    pub fn card(&self) -> Card {
        let pairing = *self.pairing.lock().unwrap();
        let name = if pairing { self.name.as_str() } else { "" };
        Card {
            service: SERVICE.trim_end_matches("local."),
            instance: self.nonce.clone(),
            port: self.port,
            text: vec![
                ("name", name.to_owned()),
                ("n", self.nonce.clone()),
                ("t", tag(&self.id, &self.nonce)),
                ("pair", if pairing { "1" } else { "0" }.to_owned()),
            ],
        }
    }

    fn announce(&self) -> Result<()> {
        let Some(daemon) = &self.daemon else {
            return Ok(());
        };
        let text = self.card().text;
        let host = format!("tachyon-{}.local.", self.nonce);
        let info = ServiceInfo::new(SERVICE, &self.nonce, &host, "", self.port, &text[..])?
            .enable_addr_auto();
        Ok(daemon.register(info)?)
    }

    /// Tells other devices that this one is showing a code.
    pub fn set_pairing(&self, open: bool) -> Result<()> {
        *self.pairing.lock().unwrap() = open;
        self.announce()
    }

    /// Says goodbye, so this device disappears from the others at once.
    pub fn stop(&self) {
        if let Some(Ok(done)) = self.daemon.as_ref().map(ServiceDaemon::shutdown) {
            let _ = done.recv_timeout(std::time::Duration::from_millis(400));
        }
    }
}

/// Prefers an ordinary home-network address over loopback, containers and the like.
fn best(mut all: Vec<std::net::Ipv4Addr>) -> Option<IpAddr> {
    all.sort_by_key(|ip| {
        let [a, b, ..] = ip.octets();
        let rank = match (a, b) {
            (192, 168) => 0,
            (10, _) => 1,
            (172, 16..=31) => 2,
            (169, 254) => 4,
            (127, _) => 5,
            _ => 3,
        };
        (rank, ip.octets())
    });
    all.first().map(|ip| IpAddr::V4(*ip))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Identity;

    #[test]
    fn only_the_right_key_matches_a_tag() {
        let (a, b) = (Identity::generate().unwrap(), Identity::generate().unwrap());
        let found = Found {
            key: String::new(),
            name: String::new(),
            addr: "192.168.1.2:1".parse().unwrap(),
            pairing: false,
            nonce: "abc".into(),
            tag: tag(&a.id(), "abc"),
        };
        assert!(found.is(&a.id()));
        assert!(!found.is(&b.id()));
    }

    #[test]
    fn prefers_the_home_network() {
        let all = ["127.0.0.1", "172.17.0.1", "192.168.1.9", "169.254.1.1"];
        let all = all.iter().map(|a| a.parse().unwrap()).collect();
        assert_eq!(best(all), Some("192.168.1.9".parse().unwrap()));
    }
}

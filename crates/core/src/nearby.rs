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

const SERVICE: &str = "_lan-drop._tcp.local.";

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

impl Found {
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
    let mut mac = blake3::Hasher::new_derive_key("lan-drop v1 nearby tag");
    mac.update(&id.0);
    mac.update(nonce.as_bytes());
    mac.finalize().to_hex()[..32].to_owned()
}

pub struct Nearby {
    daemon: ServiceDaemon,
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
        let mut random = [0u8; 8];
        getrandom::fill(&mut random).map_err(|e| anyhow!("no randomness: {e}"))?;
        let me = Self {
            daemon: ServiceDaemon::new()?,
            name: printable(name).chars().take(40).collect(),
            nonce: random.iter().map(|b| format!("{b:02x}")).collect(),
            id,
            port: port.unwrap_or(0),
            pairing: Mutex::new(false),
        };
        if port.is_some() {
            me.announce()?;
        }
        let events = me.daemon.browse(SERVICE)?;
        let mine = me.nonce.clone();
        std::thread::Builder::new()
            .name("nearby".into())
            .spawn(move || {
                while let Ok(event) = events.recv() {
                    match event {
                        ServiceEvent::ServiceResolved(info) => {
                            let text = |k| info.get_property_val_str(k).unwrap_or_default();
                            if text("n") == mine || text("n").is_empty() {
                                continue;
                            }
                            let Some(ip) = best(info.get_addresses_v4().into_iter().collect())
                            else {
                                continue;
                            };
                            let name: String = printable(text("name")).chars().take(40).collect();
                            on(Sighting::Found(Found {
                                key: info.get_fullname().to_owned(),
                                name: if name.trim().is_empty() {
                                    "Device".into()
                                } else {
                                    name
                                },
                                addr: SocketAddr::new(ip, info.get_port()),
                                pairing: text("pair") == "1",
                                nonce: text("n").to_owned(),
                                tag: text("t").to_owned(),
                            }));
                        }
                        ServiceEvent::ServiceRemoved(_, key) => on(Sighting::Gone(key)),
                        _ => {}
                    }
                }
            })?;
        Ok(me)
    }

    fn announce(&self) -> Result<()> {
        let pairing = *self.pairing.lock().unwrap();
        let tag = tag(&self.id, &self.nonce);
        let text = [
            ("name", if pairing { self.name.as_str() } else { "" }),
            ("n", &self.nonce),
            ("t", &tag),
            ("pair", if pairing { "1" } else { "0" }),
        ];
        let host = format!("lan-drop-{}.local.", self.nonce);
        let info = ServiceInfo::new(SERVICE, &self.nonce, &host, "", self.port, &text[..])?
            .enable_addr_auto();
        Ok(self.daemon.register(info)?)
    }

    /// Tells other devices that this one is showing a code.
    pub fn set_pairing(&self, open: bool) -> Result<()> {
        *self.pairing.lock().unwrap() = open;
        self.announce()
    }

    /// Says goodbye, so this device disappears from the others at once.
    pub fn stop(&self) {
        if let Ok(done) = self.daemon.shutdown() {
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

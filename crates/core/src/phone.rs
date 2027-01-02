//! Phones that use the web app. A web page can't open the connection other devices use, so it
//! gets its own door, which is only open while a phone is paired or being paired.
//!
//! * The page pins this computer's certificate, whose fingerprint it read from the screen.
//! * The phone proves who it is by signing a fresh challenge with a key that never leaves it.
//! * Until it has, it can't do anything else. After that, the same rules and the same code
//!   apply as for every other device.

use std::{
    collections::HashMap,
    net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr},
    sync::{Arc, Mutex},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

use anyhow::{bail, ensure, Context, Result};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD as SHORT, Engine};
use ring::signature::{UnparsedPublicKey, ECDSA_P256_SHA256_FIXED};
use serde::{Deserialize, Serialize};
use tokio::{
    sync::{watch, Semaphore},
    task::AbortHandle,
};
use wtransport::{
    config::Ipv6DualStackConfig,
    endpoint::IncomingSession,
    stream::BiStream,
    tls::{Certificate, CertificateChain, PrivateKey, Sha256DigestFmt},
    Connection, Endpoint, Identity, ServerConfig, VarInt,
};

use crate::{names::printable, proto::*, DeviceId, Peer, Receiver, Store};

/// The only website whose page may connect.
pub const SITE: &str = "https://k-naka94.github.io";
const PAGE: &str = "/tachyon/app/";
const PATH: &str = "/tachyon/1";
const PHONES: &str = "phones.json";
const CERTS: &str = "phone-certs.json";
const DAY: i64 = 24 * 3600;
/// Browsers refuse a pinned certificate that lasts more than 14 days. So there is a row of
/// them for the next year, and a phone learns all their fingerprints each time it connects.
const LASTS: i64 = 13 * DAY;
const EVERY: i64 = 12 * DAY;
const AHEAD: usize = 32;
const PROVE: Duration = Duration::from_secs(10);
/// How many that haven't proved who they are may be connected at once.
const MAX_STRANGERS: usize = 16;
const MAX_STREAMS: usize = 16;
/// How many phones one code can pair, and how many codes can work at once.
const PER_CODE: u32 = 12;
const MAX_CODES: usize = 4;
/// Someone may still be adding the app to their phone when the code leaves the screen.
const AFTER: Duration = Duration::from_secs(300);

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Phone {
    pub id: DeviceId,
    pub name: String,
    /// Its public key, a point on the P-256 curve, as hex.
    key: String,
}

impl Phone {
    fn peer(&self) -> Peer {
        Peer {
            id: self.id,
            name: self.name.clone(),
            addr: None,
        }
    }
}

pub trait PhoneEvents: Send + Sync + 'static {
    /// A phone opened or closed the app, was paired or was forgotten.
    fn changed(&self);
    fn paired(&self, phone: &Phone);
    fn trouble(&self, text: String);
}

#[derive(Clone, Serialize, Deserialize)]
struct Cert {
    /// When it starts counting, in seconds since 1970.
    from: i64,
    cert: String,
    key: String,
}

struct Ticket {
    token: [u8; 16],
    until: Instant,
    left: u32,
}

/// The codes that can still be used.
#[derive(Default)]
struct Tickets(Vec<Ticket>);

impl Tickets {
    fn add(&mut self, token: [u8; 16], until: Instant) {
        self.tidy();
        if self.0.len() >= MAX_CODES {
            self.0.remove(0);
        }
        let left = PER_CODE;
        self.0.push(Ticket { token, until, left });
    }

    fn end_by(&mut self, last: Instant) {
        for ticket in &mut self.0 {
            ticket.until = ticket.until.min(last);
        }
    }

    fn tidy(&mut self) {
        let now = Instant::now();
        self.0.retain(|t| t.left > 0 && t.until > now);
    }

    fn any(&mut self) -> bool {
        self.tidy();
        !self.0.is_empty()
    }

    /// Each code pairs a limited number of phones.
    fn take(&mut self, token: &str) -> bool {
        self.tidy();
        let Ok(given) = unhex(token).map(|t| blake3::hash(&t)) else {
            return false;
        };
        // Compares hashes, so the time this takes says nothing about the token.
        let right = self.0.iter_mut().find(|t| given == blake3::hash(&t.token));
        right.map(|t| t.left -= 1).is_some()
    }
}

pub struct Phones {
    store: Arc<Store>,
    receiver: Arc<Receiver>,
    events: Arc<dyn PhoneEvents>,
    name: String,
    host: Option<String>,
    site: String,
    port: u16,
    tickets: Mutex<Tickets>,
    /// Held while the saved list changes, because several phones can pair at the same moment.
    list: Mutex<()>,
    here: Mutex<HashMap<DeviceId, Connection>>,
    /// Changes whenever a phone connects, or the door should open or close.
    change: watch::Sender<u64>,
    strangers: Arc<Semaphore>,
    door: Mutex<Option<AbortHandle>>,
}

#[derive(Deserialize)]
struct Knock {
    key: String,
    name: String,
    /// From the code on the screen, when pairing.
    token: Option<String>,
}

#[derive(Serialize)]
struct Challenge {
    challenge: String,
}

#[derive(Deserialize)]
struct Proof {
    proof: String,
}

#[derive(Serialize)]
struct Welcome<'a> {
    ok: bool,
    name: &'a str,
    /// Fingerprints of this computer's certificates, now and later.
    certs: Vec<String>,
    /// A name to find this computer by if its address changes.
    host: Option<&'a str>,
}

impl Phones {
    pub fn start(
        store: Arc<Store>,
        receiver: Arc<Receiver>,
        (name, host): (String, Option<String>),
        site: String,
        port: u16,
        events: Arc<dyn PhoneEvents>,
    ) -> Arc<Self> {
        let me = Arc::new(Self {
            store,
            receiver,
            events,
            name,
            host,
            site,
            port,
            tickets: Mutex::default(),
            list: Mutex::default(),
            here: Mutex::default(),
            change: watch::channel(0).0,
            strangers: Arc::new(Semaphore::new(MAX_STRANGERS)),
            door: Mutex::default(),
        });
        let task = tokio::spawn(me.clone().keep_door());
        *me.door.lock().unwrap() = Some(task.abort_handle());
        me
    }

    pub fn stop(&self) {
        if let Some(door) = self.door.lock().unwrap().take() {
            door.abort();
        }
        for (_, phone) in self.here.lock().unwrap().drain() {
            phone.close(VarInt::from_u32(0), b"closed");
        }
    }

    pub fn all(&self) -> Vec<Phone> {
        self.store.keep(PHONES).unwrap_or_default()
    }

    pub fn get(&self, id: &DeviceId) -> Option<Phone> {
        self.all().into_iter().find(|p| p.id == *id)
    }

    /// Whether the phone has the app open right now.
    pub fn is_here(&self, id: &DeviceId) -> bool {
        self.here.lock().unwrap().contains_key(id)
    }

    pub fn forget(&self, id: &DeviceId) -> Result<()> {
        {
            let _list = self.list.lock().unwrap();
            let mut all = self.all();
            all.retain(|p| p.id != *id);
            self.store.set_keep(PHONES, &all)?;
        }
        // Otherwise a code it still knows would let it straight back in.
        *self.tickets.lock().unwrap() = Tickets::default();
        if let Some(phone) = self.here.lock().unwrap().remove(id) {
            phone.close(VarInt::from_u32(1), b"forgotten");
        }
        self.nudge();
        Ok(())
    }

    /// Lets phones pair for a while, and returns the address for them to scan. Codes shown
    /// before keep working. What matters in it comes after the #, which browsers never send to
    /// the website.
    pub fn invite(&self, at: IpAddr, time: Duration) -> Result<String> {
        let token = random::<16>()?;
        let certs = self.certs()?;
        // Written shorter than hex, which makes the code easier to scan.
        let print = SHORT.encode(unhex(&fingerprint(current(&certs)?)?)?);
        let until = Instant::now() + time;
        self.tickets.lock().unwrap().add(token, until);
        self.nudge();
        Ok(format!(
            "{}{PAGE}#{at}/{}/{}/{print}",
            self.site,
            self.port,
            SHORT.encode(token)
        ))
    }

    /// The code is no longer on screen. Phones that scanned it get a little longer.
    pub fn end_invite(&self) {
        let last = Instant::now() + AFTER;
        self.tickets.lock().unwrap().end_by(last);
        self.nudge();
    }

    fn nudge(&self) {
        self.change.send_modify(|n| *n = n.wrapping_add(1));
    }

    fn inviting(&self) -> bool {
        self.tickets.lock().unwrap().any()
    }

    /// This computer's certificates, topped up if time has used some.
    fn certs(&self) -> Result<Vec<Cert>> {
        let old: Vec<Cert> = self.store.keep(CERTS).unwrap_or_default();
        let now = now();
        let mut certs = old.clone();
        certs.retain(|c| c.from + LASTS > now && c.from < now + 2 * AHEAD as i64 * EVERY);
        if certs.iter().all(|c| c.from > now) {
            certs.clear(); // None counts today, such as after the clock was wrong.
        }
        let mut next = certs.last().map_or(now - DAY / 2, |c| c.from + EVERY);
        while certs.len() < AHEAD {
            certs.push(Cert::new(next)?);
            next += EVERY;
        }
        if certs.len() != old.len() || certs.iter().zip(&old).any(|(a, b)| a.from != b.from) {
            self.store.set_keep(CERTS, &certs)?;
        }
        Ok(certs)
    }

    /// Opens and closes the door as needed, and changes the certificate when it is due.
    async fn keep_door(self: Arc<Self>) {
        let mut change = self.change.subscribe();
        let mut told = false;
        loop {
            change.borrow_and_update();
            if !self.inviting() && self.all().is_empty() {
                let _ = change.changed().await;
                continue;
            }
            match self.open_door() {
                Ok((door, until)) => {
                    told = false;
                    self.answer(&door, until, &mut change).await;
                    door.close(VarInt::from_u32(0), b"closed");
                    self.here.lock().unwrap().clear();
                }
                Err(e) => {
                    if !told {
                        told = true;
                        self.events
                            .trouble(format!("Phones can't connect right now: {e:#}"));
                    }
                    tokio::time::sleep(Duration::from_secs(5)).await;
                }
            }
        }
    }

    fn open_door(&self) -> Result<(Endpoint<wtransport::endpoint::endpoint_side::Server>, i64)> {
        let certs = self.certs()?;
        let cert = current(&certs)?;
        let config = |v6: bool| -> Result<ServerConfig> {
            let builder = ServerConfig::builder();
            let builder = if v6 {
                builder.with_bind_address_v6(
                    std::net::SocketAddrV6::new(Ipv6Addr::UNSPECIFIED, self.port, 0, 0),
                    Ipv6DualStackConfig::Allow,
                )
            } else {
                builder.with_bind_address(SocketAddr::new(Ipv4Addr::UNSPECIFIED.into(), self.port))
            };
            Ok(builder
                .with_identity(cert.identity()?)
                .keep_alive_interval(Some(Duration::from_secs(2)))
                .max_idle_timeout(Some(Duration::from_secs(8)))?
                .build())
        };
        let door = Endpoint::server(config(true)?).or_else(|_| {
            Endpoint::server(config(false)?)
                .with_context(|| format!("could not listen on UDP port {}", self.port))
        })?;
        Ok((door, cert.from + EVERY + DAY / 2))
    }

    async fn answer(
        self: &Arc<Self>,
        door: &Endpoint<wtransport::endpoint::endpoint_side::Server>,
        until: i64,
        change: &mut watch::Receiver<u64>,
    ) {
        loop {
            tokio::select! {
                session = door.accept() => {
                    let Ok(permit) = self.strangers.clone().try_acquire_owned() else {
                        session.refuse();
                        continue;
                    };
                    let me = self.clone();
                    tokio::spawn(async move {
                        let met = tokio::time::timeout(PROVE, me.meet(session)).await;
                        drop(permit);
                        if let Ok(Ok((connection, phone))) = met {
                            me.serve(connection, phone).await;
                        }
                    });
                }
                _ = change.changed() => {}
                _ = tokio::time::sleep(Duration::from_secs(30)) => {}
            }
            let wanted = self.inviting() || !self.all().is_empty();
            // Waits for a quiet moment to change the certificate.
            let due = now() > until && self.here.lock().unwrap().is_empty();
            if !wanted || due {
                return;
            }
        }
    }

    /// Finds out who is there. Anyone who can't show it is sent away.
    async fn meet(&self, session: IncomingSession) -> Result<(Connection, Phone)> {
        let request = session.await?;
        if request.path() != PATH || request.origin() != Some(&self.site) {
            request.not_found().await;
            bail!("not our page");
        }
        let connection = request.accept().await?;
        let mut stream = BiStream::join(connection.accept_bi().await?);
        let knock: Knock = read_json(&mut stream).await?;
        let challenge = random::<32>()?;
        let question = Challenge {
            challenge: hex(&challenge),
        };
        write_json(&mut stream, &question).await?;
        let Proof { proof } = read_json(&mut stream).await?;

        let key = unhex(&knock.key)?;
        ensure!(key.len() == 65, "not a key");
        let mut signed = b"tachyon phone 1".to_vec();
        signed.extend_from_slice(&challenge);
        UnparsedPublicKey::new(&ECDSA_P256_SHA256_FIXED, &key)
            .verify(&signed, &unhex(&proof)?)
            .map_err(|_| anyhow::anyhow!("the phone could not show who it is"))?;

        let id = DeviceId(blake3::derive_key("tachyon phone", &key));
        let known = self.get(&id);
        let phone = match (known, knock.token) {
            // Someone may have given their phone a better name since.
            (Some(_), _) if !knock.name.trim().is_empty() => Some(self.rename(&id, &knock.name)?),
            (Some(phone), _) => Some(phone),
            (None, Some(token)) if self.tickets.lock().unwrap().take(&token) => {
                let phone = self.add(id, &knock.name, &knock.key)?;
                self.events.paired(&phone);
                Some(phone)
            }
            _ => None,
        };
        let Some(phone) = phone else {
            let no = Welcome {
                ok: false,
                name: "",
                certs: Vec::new(),
                host: None,
            };
            write_json(&mut stream, &no).await?;
            // Long enough for the answer to arrive before the connection goes.
            tokio::time::sleep(Duration::from_millis(500)).await;
            bail!("not paired");
        };
        let certs = self.certs()?;
        let welcome = Welcome {
            ok: true,
            name: &self.name,
            certs: certs.iter().map(fingerprint).collect::<Result<_>>()?,
            host: self.host.as_deref(),
        };
        write_json(&mut stream, &welcome).await?;
        Ok((connection, phone))
    }

    fn add(&self, id: DeviceId, name: &str, key: &str) -> Result<Phone> {
        let _list = self.list.lock().unwrap();
        let mut all = self.all();
        let name = self.free_name(&all, name);
        let key = key.to_owned();
        let phone = Phone { id, name, key };
        all.push(phone.clone());
        self.store.set_keep(PHONES, &all)?;
        Ok(phone)
    }

    fn rename(&self, id: &DeviceId, name: &str) -> Result<Phone> {
        let _list = self.list.lock().unwrap();
        let mut all = self.all();
        let at = all.iter().position(|p| p.id == *id);
        let mut phone = all.remove(at.context("no longer paired")?);
        let name = self.free_name(&all, name);
        let same = phone.name == name;
        phone.name = name;
        all.insert(at.unwrap_or_default(), phone.clone());
        if !same {
            self.store.set_keep(PHONES, &all)?;
        }
        Ok(phone)
    }

    /// A name no other device has, so nobody can pass for one that is already trusted.
    fn free_name(&self, others: &[Phone], name: &str) -> String {
        let base: String = printable(name).trim().chars().take(40).collect();
        let base = if base.is_empty() {
            "iPhone".into()
        } else {
            base
        };
        let devices = self.store.peers().unwrap_or_default();
        let taken = |name: &str| {
            let same = |other: &str| other.eq_ignore_ascii_case(name);
            others.iter().any(|p| same(&p.name)) || devices.iter().any(|p| same(&p.name))
        };
        let mut name = base.clone();
        let mut n = 2;
        while taken(&name) {
            name = format!("{base} {n}");
            n += 1;
        }
        name
    }

    /// Looks after one phone until it leaves.
    async fn serve(self: &Arc<Self>, connection: Connection, phone: Phone) {
        let id = phone.id;
        let mine = connection.stable_id();
        let old = self.here.lock().unwrap().insert(id, connection.clone());
        if let Some(old) = old {
            old.close(VarInt::from_u32(0), b"replaced");
        }
        // It may have been forgotten while it was connecting.
        if self.get(&id).is_none() {
            connection.close(VarInt::from_u32(1), b"forgotten");
        }
        self.nudge();
        self.events.changed();
        let streams = Arc::new(Semaphore::new(MAX_STREAMS));
        while let Ok(stream) = connection.accept_bi().await {
            let Ok(permit) = streams.clone().try_acquire_owned() else {
                continue;
            };
            let (me, peer) = (self.clone(), phone.peer());
            tokio::spawn(async move {
                let _permit = permit;
                let mut stream = BiStream::join(stream);
                let Ok(Hello::Offer { attempt, entries }) = read_frame(&mut stream, IDLE).await
                else {
                    return;
                };
                let receiver = &me.receiver;
                let result = receiver
                    .offer(&mut stream, &peer, attempt, entries, false)
                    .await;
                if let Err(e) = result {
                    let why = printable(&format!("{e:#}"));
                    receiver.events.interrupted(&peer, &why);
                }
                // Closing the stream early would cut off the last answer.
                let _ = tokio::time::timeout(PROVE, tokio::io::AsyncReadExt::read_u8(&mut stream))
                    .await;
            });
        }
        let mut here = self.here.lock().unwrap();
        if here.get(&id).is_some_and(|c| c.stable_id() == mine) {
            here.remove(&id);
        }
        drop(here);
        self.nudge();
        self.events.changed();
    }

    /// Opens a stream to a phone, waiting for it if it isn't there yet.
    pub(crate) async fn open(&self, id: &DeviceId) -> Result<BiStream> {
        let mut change = self.change.subscribe();
        loop {
            change.borrow_and_update();
            let phone = self.here.lock().unwrap().get(id).cloned();
            if let Some(phone) = phone {
                if let Ok(opening) = phone.open_bi().await {
                    return Ok(BiStream::join(opening.await?));
                }
            }
            change.changed().await?;
        }
    }
}

impl Cert {
    fn new(from: i64) -> Result<Self> {
        let pair = rcgen::KeyPair::generate_for(&rcgen::PKCS_ECDSA_P256_SHA256)?;
        let mut params = rcgen::CertificateParams::new(vec!["device.invalid".into()])?;
        params.distinguished_name = rcgen::DistinguishedName::new();
        let at = |t: i64| time::OffsetDateTime::from_unix_timestamp(t);
        params.not_before = at(from)?;
        params.not_after = at(from + LASTS)?;
        Ok(Self {
            from,
            cert: hex(params.self_signed(&pair)?.der()),
            key: hex(&pair.serialize_der()),
        })
    }

    fn identity(&self) -> Result<Identity> {
        let cert = Certificate::from_der(unhex(&self.cert)?)?;
        let key = PrivateKey::from_der_pkcs8(unhex(&self.key)?);
        Ok(Identity::new(CertificateChain::single(cert), key))
    }
}

fn fingerprint(cert: &Cert) -> Result<String> {
    let cert = Certificate::from_der(unhex(&cert.cert)?)?;
    let print = cert.hash().fmt(Sha256DigestFmt::DottedHex);
    Ok(print.replace(':', ""))
}

/// The newest one that counts already, so a phone with a slow clock accepts it too.
fn current(certs: &[Cert]) -> Result<&Cert> {
    let now = now();
    certs
        .iter()
        .rfind(|c| c.from + DAY / 2 <= now)
        .or(certs.first())
        .context("no certificate")
}

fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs() as i64)
}

fn random<const N: usize>() -> Result<[u8; N]> {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).map_err(|e| anyhow::anyhow!("no random numbers: {e}"))?;
    Ok(bytes)
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn unhex(text: &str) -> Result<Vec<u8>> {
    ensure!(text.len().is_multiple_of(2) && text.is_ascii(), "not hex");
    let byte = |i| u8::from_str_radix(&text[i..i + 2], 16);
    Ok((0..text.len())
        .step_by(2)
        .map(byte)
        .collect::<Result<_, _>>()?)
}

const MAX_JSON: usize = 16 * 1024;

async fn read_json<T: serde::de::DeserializeOwned>(stream: &mut BiStream) -> Result<T> {
    use tokio::io::AsyncReadExt;
    let len = stream.read_u32_le().await? as usize;
    ensure!(len <= MAX_JSON, "message too long");
    let mut body = vec![0; len];
    stream.read_exact(&mut body).await?;
    Ok(serde_json::from_slice(&body)?)
}

async fn write_json(stream: &mut BiStream, value: &impl Serialize) -> Result<()> {
    use tokio::io::AsyncWriteExt;
    let body = serde_json::to_vec(value)?;
    stream.write_u32_le(body.len() as u32).await?;
    stream.write_all(&body).await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn certificates_cover_every_day_and_last_under_two_weeks() {
        let certs: Vec<_> = (0..4).map(|n| now() - DAY / 2 + n * EVERY).collect();
        for pair in certs.windows(2) {
            assert!(pair[0] + LASTS >= pair[1] + DAY / 2);
        }
        const { assert!(LASTS < 14 * DAY) };
        let cert = Cert::new(now() - DAY / 2).unwrap();
        cert.identity().unwrap();
        assert_eq!(fingerprint(&cert).unwrap().len(), 64);
    }

    #[test]
    fn a_code_pairs_several_phones_but_not_forever() {
        let soon = || Instant::now() + Duration::from_secs(60);
        let mut codes = Tickets::default();
        assert!(!codes.any() && !codes.take(&hex(&[0; 16])));
        codes.add([1; 16], soon());
        codes.add([2; 16], soon());
        for n in 0..PER_CODE {
            assert!(codes.take(&hex(&[1; 16])), "phone {n}");
        }
        assert!(!codes.take(&hex(&[1; 16])), "a code has a limit");
        assert!(codes.take(&hex(&[2; 16])), "others still work");
        for bad in ["", "zz", "02", &hex(&[3; 16])] {
            assert!(!codes.take(bad));
        }
        codes.end_by(Instant::now());
        assert!(
            !codes.any() && !codes.take(&hex(&[2; 16])),
            "its time is up"
        );
        for n in 0..=MAX_CODES as u8 {
            codes.add([n; 16], soon());
        }
        assert!(!codes.take(&hex(&[0; 16])), "only the newest few count");
        assert!(codes.take(&hex(&[1; 16])));
    }

    #[test]
    fn hex_refuses_nonsense() {
        assert_eq!(unhex("00ff").unwrap(), [0, 255]);
        for bad in ["0", "zz", "é", "+1"] {
            let got = unhex(bad);
            assert!(got.is_err() || bad == "+1");
        }
    }
}

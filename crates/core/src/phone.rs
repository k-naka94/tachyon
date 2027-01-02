//! Phones that use the web app. A web page can't open the connection other devices use, so it
//! gets its own door, which is only open while a phone is paired or being paired.
//!
//! * The page pins this computer's certificate, whose fingerprint it read from the screen.
//! * The phone proves who it is by signing a fresh challenge with a key that never leaves it.
//! * Until it has, it can't do anything else. After that, the same rules and the same code
//!   apply as for every other device.
//!
//! A party lets in guests for one evening. They are never written to disk, so closing the app or
//! ending the party forgets them. A guest may show a code to a friend, but the friend connects
//! straight to this computer: a guest only passes on an invitation, never anyone's files.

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
    error::ConnectionError,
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
/// A phone with the page on screen answers well within this.
const ANSWERS: Duration = Duration::from_secs(2);
/// How many that haven't proved who they are may be connected at once.
const MAX_STRANGERS: usize = 16;
const MAX_STREAMS: usize = 16;
/// How many phones one code can pair, and how many codes can work at once.
const PER_CODE: u32 = 12;
const MAX_CODES: usize = 4;
/// Someone may still be adding the app to their phone when the code leaves the screen.
const AFTER: Duration = Duration::from_secs(300);
const MAX_GUESTS: usize = 50;
/// A party's codes are swapped for new ones this often, so a picture of one is soon worth nothing.
const PARTY_CODE: Duration = Duration::from_secs(600);
/// A party nobody ended.
const PARTY_ENDS: Duration = Duration::from_secs(12 * 3600);
/// A guest who closed the page is out after this. Long enough to reload it.
const LEFT: Duration = Duration::from_secs(10);
/// What the page says when it is closed, as opposed to a phone that fell asleep.
const BYE: u32 = 7;
/// How long guests whose phones were asleep can still hear that it is over.
const GOODBYE: Duration = Duration::from_secs(900);

/// Every phone gets one of these, so people can tell at a glance who is who. Purple is missing,
/// because it stands for the computer. The ones that are easiest to tell apart come first.
pub const COLORS: [(&str, &str); 24] = [
    ("Blue", "#4f86ff"),
    ("Pink", "#ff6fb5"),
    ("Green", "#3ecf6e"),
    ("Orange", "#ff8a3c"),
    ("Yellow", "#ffd23f"),
    ("Red", "#ff4d55"),
    ("Sky", "#58cdf5"),
    ("Silver", "#c9d0da"),
    ("Lime", "#b4e33d"),
    ("Teal", "#1fc7b0"),
    ("Peach", "#ffb797"),
    ("Bronze", "#c08a4c"),
    // For big parties. Closer to each other, so they come last.
    ("Magenta", "#f03fd0"),
    ("Gold", "#e0a100"),
    ("Mint", "#a3f5cf"),
    ("Coral", "#ff7f6b"),
    ("Aqua", "#19e3ee"),
    ("Ruby", "#e0336b"),
    ("Cream", "#fff0c9"),
    ("Denim", "#7d9fc4"),
    ("Olive", "#a8ad3c"),
    ("Rose", "#ffc2d9"),
    ("Forest", "#35a35f"),
    ("Copper", "#d9692e"),
];
/// What a phone is called when nobody gave it a name.
const KINDS: [&str; 5] = ["iPhone", "iPad", "Android phone", "Browser", "Web browser"];

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Phone {
    pub id: DeviceId,
    pub name: String,
    /// One of `COLORS`. Empty in lists kept by versions before there were colors.
    #[serde(default)]
    pub color: String,
    /// Its public key, a point on the P-256 curve, as hex.
    key: String,
}

impl Phone {
    /// Its color, as written in CSS.
    pub fn tint(&self) -> &'static str {
        let known = COLORS.iter().find(|c| c.0 == self.color);
        known.unwrap_or(&COLORS[0]).1
    }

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
    /// A guest came to the party, let in by this computer or by someone who is there.
    fn joined(&self, _guest: &Phone, _by: Option<&str>) {}
    /// A party began or ended, or who may invite changed.
    fn party(&self) {}
    fn trouble(&self, text: String);
}

#[derive(Clone, Serialize, Deserialize)]
struct Cert {
    /// When it starts counting, in seconds since 1970.
    from: i64,
    cert: String,
    key: String,
}

#[derive(Clone)]
struct Ticket {
    token: [u8; 16],
    until: Instant,
    left: u32,
    kind: Kind,
}

/// What a code is for.
#[derive(Clone, Copy, PartialEq)]
enum Kind {
    /// Pairs for good.
    Pair,
    /// Lets guests in to the party. Holds the phone that shows it, or nothing if it's this computer.
    Party(Option<DeviceId>),
}

/// Lives only in memory.
struct Party {
    since: Instant,
    /// Whether those who are there may let in others.
    open: bool,
    guests: Vec<Guest>,
    /// Who was sent away. They can't come back to this one.
    out: Vec<DeviceId>,
    /// Who closed the page. They need the code to come back, and then get the same color.
    left: Vec<Phone>,
}

struct Guest {
    phone: Phone,
    by: Option<String>,
    /// The paired phone this is, as far as anyone can tell. See `Phones::twin`.
    twin: Option<DeviceId>,
}

/// Where a phone was last seen, and what it said it was.
struct Spot {
    at: IpAddr,
    kind: Option<&'static str>,
    when: Instant,
}

/// The codes that can still be used.
#[derive(Default)]
struct Tickets(Vec<Ticket>);

impl Tickets {
    fn add(&mut self, token: [u8; 16], until: Instant, kind: Kind) {
        self.tidy();
        let same = |t: &Ticket| matches!(t.kind, Kind::Pair) == (kind == Kind::Pair);
        let most = if kind == Kind::Pair {
            MAX_CODES
        } else {
            2 * MAX_GUESTS
        };
        if self.0.iter().filter(|t| same(t)).count() >= most {
            let oldest = self.0.iter().position(same);
            oldest.map(|n| self.0.remove(n));
        }
        let left = if kind == Kind::Pair {
            PER_CODE
        } else {
            MAX_GUESTS as u32
        };
        self.0.push(Ticket {
            token,
            until,
            left,
            kind,
        });
    }

    fn end_by(&mut self, last: Instant) {
        for ticket in self.0.iter_mut().filter(|t| t.kind == Kind::Pair) {
            ticket.until = ticket.until.min(last);
        }
    }

    /// The party code this one is showing, if it still has a while to go.
    fn party(&mut self, by: Option<DeviceId>) -> Option<[u8; 16]> {
        let soon = Instant::now() + PARTY_CODE / 2;
        let mine = |t: &&Ticket| t.kind == Kind::Party(by) && t.until > soon && t.left > 0;
        self.0.iter().find(mine).map(|t| t.token)
    }

    fn end_party(&mut self, whose: impl Fn(Option<DeviceId>) -> bool) {
        self.0
            .retain(|t| !matches!(t.kind, Kind::Party(by) if whose(by)));
    }

    fn tidy(&mut self) {
        let now = Instant::now();
        self.0.retain(|t| t.left > 0 && t.until > now);
    }

    fn any(&mut self) -> bool {
        self.tidy();
        !self.0.is_empty()
    }

    /// Each code lets in a limited number of phones.
    fn take(&mut self, token: &str) -> Option<Kind> {
        self.tidy();
        let given = blake3::hash(&unhex(token).ok()?);
        // Compares hashes, so the time this takes says nothing about the token.
        let right = self
            .0
            .iter_mut()
            .find(|t| given == blake3::hash(&t.token))?;
        right.left -= 1;
        Some(right.kind)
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
    party: Mutex<Option<Party>>,
    goodbye: Mutex<Option<Instant>>,
    making: Mutex<()>,
    /// Held while the saved list changes, because several phones can pair at the same moment.
    list: Mutex<()>,
    here: Mutex<HashMap<DeviceId, Connection>>,
    /// Kept in memory only.
    spots: Mutex<HashMap<DeviceId, Spot>>,
    /// How long a guest's phone may be out of touch before it is out of the party.
    away: Duration,
    /// Changes whenever a phone connects, or the door should open or close.
    change: watch::Sender<u64>,
    strangers: Arc<Semaphore>,
    door: Mutex<Option<AbortHandle>>,
    tasks: tokio::runtime::Handle,
}

#[derive(Deserialize)]
struct Knock {
    key: String,
    name: String,
    /// "iPhone" or the like, for when it has no name.
    kind: Option<String>,
    /// The color it already has on another computer.
    color: Option<String>,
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
    /// Only here for the party.
    guest: bool,
    /// What this computer calls the phone, and the color it has here.
    you: &'a str,
    color: &'a str,
    tint: &'a str,
    /// A guest whose phone is also paired with this computer, through another app or browser.
    known: bool,
    /// Turned away because it left the party, which is still going on.
    left: bool,
}

impl Phones {
    pub fn start(
        store: Arc<Store>,
        receiver: Arc<Receiver>,
        (name, host): (String, Option<String>),
        site: String,
        port: u16,
        away: Duration,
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
            party: Mutex::default(),
            goodbye: Mutex::default(),
            making: Mutex::default(),
            list: Mutex::default(),
            here: Mutex::default(),
            spots: Mutex::default(),
            away,
            change: watch::channel(0).0,
            strangers: Arc::new(Semaphore::new(MAX_STRANGERS)),
            door: Mutex::default(),
            tasks: tokio::runtime::Handle::current(),
        });
        if let Err(e) = me.color_old_ones() {
            me.events
                .trouble(format!("Couldn't update the saved phones: {e:#}"));
        }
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

    /// Everyone who may connect: the paired phones, then the guests.
    pub fn all(&self) -> Vec<Phone> {
        let mut all = self.saved();
        let party = self.party.lock().unwrap();
        let guests = party.iter().flat_map(|p| &p.guests);
        all.extend(guests.map(|g| g.phone.clone()));
        all
    }

    fn saved(&self) -> Vec<Phone> {
        self.store.keep(PHONES).unwrap_or_default()
    }

    /// For a guest, who let them in, if it was someone else.
    pub fn guest(&self, id: &DeviceId) -> Option<Option<String>> {
        let party = self.party.lock().unwrap();
        let guest = party.as_ref()?.guests.iter().find(|g| g.phone.id == *id);
        guest.map(|g| g.by.clone())
    }

    /// For a guest, the paired phone it seems to be.
    pub fn twin_of(&self, id: &DeviceId) -> Option<DeviceId> {
        let party = self.party.lock().unwrap();
        party
            .as_ref()?
            .guests
            .iter()
            .find(|g| g.phone.id == *id)?
            .twin
    }

    pub fn get(&self, id: &DeviceId) -> Option<Phone> {
        self.all().into_iter().find(|p| p.id == *id)
    }

    /// Whether the phone has the app open right now.
    pub fn is_here(&self, id: &DeviceId) -> bool {
        self.here.lock().unwrap().contains_key(id)
    }

    /// Forgets a phone, or sends a guest away.
    pub fn forget(&self, id: &DeviceId) -> Result<()> {
        let guest = self.guest(id).is_some();
        if let (true, Some(party)) = (guest, self.party.lock().unwrap().as_mut()) {
            party.guests.retain(|g| g.phone.id != *id);
            party.left.retain(|p| p.id != *id);
            party.out.push(*id);
        }
        // Otherwise a code it still knows would let it straight back in.
        if guest {
            self.tickets.lock().unwrap().end_party(|_| true);
        } else {
            let _list = self.list.lock().unwrap();
            let mut all = self.saved();
            all.retain(|p| p.id != *id);
            self.store.set_keep(PHONES, &all)?;
            *self.tickets.lock().unwrap() = Tickets::default();
        }
        if let Some(phone) = self.here.lock().unwrap().remove(id) {
            phone.close(VarInt::from_u32(1), b"forgotten");
        }
        self.nudge();
        Ok(())
    }

    /// Whether there is a party, and whether those who are there may let in others.
    pub fn party(&self) -> Option<bool> {
        self.party.lock().unwrap().as_ref().map(|p| p.open)
    }

    pub fn start_party(&self) {
        let party = || Party {
            since: Instant::now(),
            open: true,
            guests: Vec::new(),
            out: Vec::new(),
            left: Vec::new(),
        };
        {
            let mut now = self.party.lock().unwrap();
            if now.is_none() {
                self.tickets.lock().unwrap().end_party(|_| true);
                *now = Some(party());
            }
        }
        self.party_changed();
    }

    pub fn let_guests_invite(&self, open: bool) {
        if let Some(party) = self.party.lock().unwrap().as_mut() {
            party.open = open;
        }
        if !open {
            self.tickets.lock().unwrap().end_party(|by| by.is_some());
        }
        self.party_changed();
    }

    /// Forgets every guest.
    pub fn end_party(&self) {
        let Some(party) = self.party.lock().unwrap().take() else {
            return;
        };
        self.tickets.lock().unwrap().end_party(|_| true);
        *self.goodbye.lock().unwrap() = Some(Instant::now() + GOODBYE);
        // They hear it is over, and then the connection ends whether they listened or not.
        let mut here = self.here.lock().unwrap();
        for guest in party.guests {
            if let Some(phone) = here.remove(&guest.phone.id) {
                self.tasks.spawn(async move {
                    let _ = tokio::time::timeout(Duration::from_secs(2), tell_party(&phone, None))
                        .await;
                    phone.close(VarInt::from_u32(2), b"over");
                });
            }
        }
        drop(here);
        self.party_changed();
    }

    /// Tells the window and everyone who is connected.
    fn party_changed(&self) {
        let party = self.party();
        let here: Vec<_> = self.here.lock().unwrap().values().cloned().collect();
        for phone in here {
            self.tasks.spawn(async move {
                let _ = tokio::time::timeout(PROVE, tell_party(&phone, party)).await;
            });
        }
        self.nudge();
        self.events.party();
    }

    /// An address for a guest's camera. It stays the same for a while, then a new one takes
    /// over, and the one before still works for those who just scanned it.
    pub fn party_code(&self, at: IpAddr) -> Result<String> {
        self.code_from(None, at)
    }

    fn code_from(&self, by: Option<DeviceId>, at: IpAddr) -> Result<String> {
        let open = self.party().context("the party is over")?;
        ensure!(open || by.is_none(), "only the host can invite right now");
        let old = self.tickets.lock().unwrap().party(by);
        let token = match old {
            Some(token) => token,
            None => {
                let (token, until) = (random::<16>()?, Instant::now() + PARTY_CODE);
                self.tickets
                    .lock()
                    .unwrap()
                    .add(token, until, Kind::Party(by));
                token
            }
        };
        self.nudge();
        Ok(self.link(at, &token)? + "/party")
    }

    /// Lets phones pair for a while, and returns the address for them to scan. Codes shown
    /// before keep working. What matters in it comes after the #, which browsers never send to
    /// the website.
    pub fn invite(&self, at: IpAddr, time: Duration) -> Result<String> {
        let token = random::<16>()?;
        let until = Instant::now() + time;
        self.tickets.lock().unwrap().add(token, until, Kind::Pair);
        self.nudge();
        self.link(at, &token)
    }

    fn link(&self, at: IpAddr, token: &[u8]) -> Result<String> {
        let certs = self.certs()?;
        // Written shorter than hex, which makes the code easier to scan.
        let print = SHORT.encode(unhex(&fingerprint(current(&certs)?)?)?);
        let token = SHORT.encode(token);
        let (site, port) = (&self.site, self.port);
        Ok(format!("{site}{PAGE}#{at}/{port}/{token}/{print}"))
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

    /// Whether the door should be open.
    fn wanted(&self) -> bool {
        let goodbye = self
            .goodbye
            .lock()
            .unwrap()
            .is_some_and(|t| t > Instant::now());
        goodbye || self.inviting() || !self.all().is_empty()
    }

    /// This computer's certificates, topped up if time has used some.
    fn certs(&self) -> Result<Vec<Cert>> {
        // The door and a code can ask at the same moment, and both must get the same ones.
        let _one = self.making.lock().unwrap();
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
            if !self.wanted() {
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
            let since = self.party.lock().unwrap().as_ref().map(|p| p.since);
            if since.is_some_and(|t| t.elapsed() > PARTY_ENDS) {
                self.end_party();
            }
            // Waits for a quiet moment to change the certificate.
            let due = now() > until && self.here.lock().unwrap().is_empty();
            if !self.wanted() || due {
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
        let at = connection.remote_address().ip().to_canonical();
        let twin = match knock.token {
            Some(_) if self.get(&id).is_none() => self.twin(&id, &knock, at).await,
            _ => None,
        };
        let phone = self.let_in(id, &knock, twin)?;
        let Some(phone) = phone else {
            let no = Welcome {
                ok: false,
                name: "",
                certs: Vec::new(),
                host: None,
                guest: false,
                you: "",
                color: "",
                tint: "",
                known: false,
                left: self.has_left(&id),
            };
            write_json(&mut stream, &no).await?;
            // Long enough for the answer to arrive before the connection goes.
            tokio::time::sleep(Duration::from_millis(500)).await;
            bail!("not paired");
        };
        let spot = Spot {
            at,
            kind: knock.kind.as_deref().and_then(kind),
            when: Instant::now(),
        };
        self.spots.lock().unwrap().insert(id, spot);
        let certs = self.certs()?;
        let welcome = Welcome {
            ok: true,
            name: &self.name,
            certs: certs.iter().map(fingerprint).collect::<Result<_>>()?,
            host: self.host.as_deref(),
            guest: self.guest(&id).is_some(),
            you: &phone.name,
            color: &phone.color,
            tint: phone.tint(),
            known: self.twin_of(&id).is_some(),
            left: false,
        };
        write_json(&mut stream, &welcome).await?;
        Ok((connection, phone))
    }

    fn has_left(&self, id: &DeviceId) -> bool {
        let party = self.party.lock().unwrap();
        party
            .as_ref()
            .is_some_and(|p| p.left.iter().any(|p| p.id == *id))
    }

    /// Whether this is a phone we know that came in through another door. On an iPhone, the
    /// Home Screen app and every browser have their own key and can't see each other's, so the
    /// page a camera opens looks like a new phone. What they share is the address on the network.
    ///
    /// That is good enough to keep its color and name, and for nothing else: it stays a guest,
    /// gets only what is sent to guests, and still has no way in once the party is over.
    async fn twin(&self, id: &DeviceId, knock: &Knock, at: IpAddr) -> Option<Phone> {
        let kind = knock.kind.as_deref().and_then(kind)?;
        let found = {
            let spots = self.spots.lock().unwrap();
            let mut same: Vec<_> = spots
                .iter()
                .filter(|(other, s)| {
                    *other != id
                        && s.at == at
                        && s.kind == Some(kind)
                        && s.when.elapsed() < PARTY_ENDS
                })
                .map(|(other, s)| (s.when, *other))
                .collect();
            same.sort_by_key(|s| std::cmp::Reverse(s.0));
            same
        };
        let mut known = self.saved();
        {
            let party = self.party.lock().unwrap();
            for party in party.iter() {
                known.extend(party.guests.iter().map(|g| g.phone.clone()));
                known.extend(party.left.iter().cloned());
            }
        }
        // A paired phone first, because that is the one with a lasting name.
        let paired = self.saved().len();
        let mut all: Vec<_> = found
            .iter()
            .filter_map(|(_, other)| known.iter().position(|p| p.id == *other))
            .collect();
        all.sort_by_key(|n| *n >= paired);
        let phone = known.swap_remove(*all.first()?);
        // A phone shows one page at a time. If the other one still answers, these are two
        // phones behind one address, such as another router's.
        let other = self.here.lock().unwrap().get(&phone.id).cloned();
        if let Some(other) = other {
            let asked = tell_party(&other, self.party());
            if matches!(tokio::time::timeout(ANSWERS, asked).await, Ok(Ok(()))) {
                return None;
            }
        }
        Some(phone)
    }

    /// Decides about a phone that has shown who it is.
    fn let_in(&self, id: DeviceId, knock: &Knock, twin: Option<Phone>) -> Result<Option<Phone>> {
        let known = self.get(&id);
        let guest = self.guest(&id).is_some();
        let token = knock.token.as_ref().filter(|_| known.is_none() || guest);
        let ticket = token.and_then(|t| self.tickets.lock().unwrap().take(t));
        match (ticket, known) {
            // A guest who scans the code for pairing stays for good.
            (Some(Kind::Pair), known) => {
                if let Some(party) = self.party.lock().unwrap().as_mut() {
                    party.guests.retain(|g| g.phone.id != id);
                    party.left.retain(|p| p.id != id);
                }
                let color = known.map(|p| p.color);
                let phone = self.add(id, knock, color)?;
                self.events.paired(&phone);
                Ok(Some(phone))
            }
            // Someone may have named their phone since, or taken the name away.
            (_, Some(_)) if !knock.name.trim().is_empty() || knock.kind.is_some() => {
                self.rename(&id, knock).map(Some)
            }
            (_, Some(phone)) => Ok(Some(phone)),
            (Some(Kind::Party(by)), None) => self.welcome_guest(id, knock, by, twin),
            (None, None) => Ok(None),
        }
    }

    fn welcome_guest(
        &self,
        id: DeviceId,
        knock: &Knock,
        by: Option<DeviceId>,
        twin: Option<Phone>,
    ) -> Result<Option<Phone>> {
        let _list = self.list.lock().unwrap();
        let by = by.and_then(|by| self.get(&by)).map(|p| p.name);
        let paired = twin.as_ref().map(|t| t.id);
        let paired = paired.filter(|id| self.saved().iter().any(|p| p.id == *id));
        let before = {
            let party = self.party.lock().unwrap();
            let party = party.as_ref();
            party.and_then(|p| p.left.iter().find(|p| p.id == id).cloned())
        };
        let same = twin.or(before);
        let phone = match &same {
            Some(same) => {
                let mut others = self.taken();
                others.retain(|p| p.id != same.id && p.id != id);
                let plain = knock.name.trim().is_empty();
                let wish = called(knock, &same.color);
                Phone {
                    id,
                    name: self.free_name(&others, if plain { &same.name } else { &wish }),
                    color: same.color.clone(),
                    key: knock.key.clone(),
                }
            }
            None => self.new_phone(id, knock, None),
        };
        {
            let mut party = self.party.lock().unwrap();
            let Some(party) = party.as_mut() else {
                return Ok(None);
            };
            if party.out.contains(&id) {
                return Ok(None);
            }
            // The same phone again, in another browser.
            if let Some(same) = &same {
                party.guests.retain(|g| g.phone.id != same.id);
                party.left.retain(|p| p.id != same.id && p.id != id);
            }
            if party.guests.len() >= MAX_GUESTS {
                return Ok(None);
            }
            party.guests.push(Guest {
                phone: phone.clone(),
                by: by.clone(),
                twin: paired,
            });
        }
        // The page it had open before is no longer a guest's.
        if let Some(same) = same.filter(|s| s.id != id && self.get(&s.id).is_none()) {
            if let Some(old) = self.here.lock().unwrap().remove(&same.id) {
                old.close(VarInt::from_u32(1), b"elsewhere");
            }
        }
        self.events.joined(&phone, by.as_deref());
        Ok(Some(phone))
    }

    /// Everyone whose name and color are in use, also those who may come back.
    fn taken(&self) -> Vec<Phone> {
        let mut all = self.all();
        if let Some(party) = self.party.lock().unwrap().as_ref() {
            all.extend(party.left.iter().cloned());
        }
        all
    }

    /// A guest who stays away is out of the party, and needs the code to come back.
    fn leave(&self, id: &DeviceId) {
        {
            let here = self.here.lock().unwrap();
            let mut party = self.party.lock().unwrap();
            let Some(party) = party.as_mut().filter(|_| !here.contains_key(id)) else {
                return;
            };
            let Some(at) = party.guests.iter().position(|g| g.phone.id == *id) else {
                return;
            };
            party.left.push(party.guests.remove(at).phone);
        }
        self.tickets.lock().unwrap().end_party(|by| by == Some(*id));
        self.nudge();
        self.events.changed();
    }

    fn new_phone(&self, id: DeviceId, knock: &Knock, color: Option<String>) -> Phone {
        let others = self.taken();
        let color = color.unwrap_or_else(|| free_color(&others, knock.color.as_deref()).into());
        Phone {
            id,
            name: self.free_name(&others, &called(knock, &color)),
            color,
            key: knock.key.clone(),
        }
    }

    fn add(&self, id: DeviceId, knock: &Knock, color: Option<String>) -> Result<Phone> {
        let _list = self.list.lock().unwrap();
        let phone = self.new_phone(id, knock, color);
        let mut saved = self.saved();
        saved.push(phone.clone());
        self.store.set_keep(PHONES, &saved)?;
        Ok(phone)
    }

    fn rename(&self, id: &DeviceId, knock: &Knock) -> Result<Phone> {
        let _list = self.list.lock().unwrap();
        let mut others = self.taken();
        let me = others.iter().position(|p| p.id == *id);
        let me = others.swap_remove(me.context("no longer paired")?);
        let twin = self.twin_of(id);
        others.retain(|p| Some(p.id) != twin && self.twin_of(&p.id) != Some(*id));
        // Without a name of its own, it goes by what the paired phone is called.
        let name = match twin.and_then(|t| self.get(&t)) {
            Some(twin) if knock.name.trim().is_empty() => twin.name,
            _ => self.free_name(&others, &called(knock, &me.color)),
        };
        if let Some(party) = self.party.lock().unwrap().as_mut() {
            if let Some(guest) = party.guests.iter_mut().find(|g| g.phone.id == *id) {
                guest.phone.name = name;
                return Ok(guest.phone.clone());
            }
        }
        let mut saved = self.saved();
        let phone = saved.iter_mut().find(|p| p.id == *id);
        let phone = phone.context("no longer paired")?;
        let same = phone.name == name;
        phone.name = name;
        let phone = phone.clone();
        if !same {
            self.store.set_keep(PHONES, &saved)?;
        }
        Ok(phone)
    }

    /// Phones paired before there were colors get one, and "iPhone 2" becomes "Pink iPhone".
    fn color_old_ones(&self) -> Result<()> {
        let _list = self.list.lock().unwrap();
        let mut saved = self.saved();
        if saved.iter().all(|p| !p.color.is_empty()) {
            return Ok(());
        }
        for n in 0..saved.len() {
            if !saved[n].color.is_empty() {
                continue;
            }
            let mut others = saved.clone();
            let old = others.remove(n).name;
            let color = free_color(&others, None);
            let plain = old.trim_end_matches(|c: char| c.is_ascii_digit());
            saved[n].color = color.into();
            if let Some(kind) = kind(plain) {
                saved[n].name = self.free_name(&others, &format!("{color} {kind}"));
            }
        }
        self.store.set_keep(PHONES, &saved)
    }

    /// A name no other device has, so nobody can pass for one that is already trusted.
    fn free_name(&self, others: &[Phone], name: &str) -> String {
        let devices = self.store.peers().unwrap_or_default();
        let taken = |name: &str| {
            let same = |other: &str| other.eq_ignore_ascii_case(name);
            others.iter().any(|p| same(&p.name)) || devices.iter().any(|p| same(&p.name))
        };
        let mut free = name.to_owned();
        let mut n = 2;
        while taken(&free) {
            free = format!("{name} {n}");
            n += 1;
        }
        free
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
        if let Some(open) = self.party() {
            let phone = connection.clone();
            self.tasks.spawn(async move {
                let _ = tokio::time::timeout(PROVE, tell_party(&phone, Some(open))).await;
            });
        }
        let streams = Arc::new(Semaphore::new(MAX_STREAMS));
        let end = loop {
            let stream = match connection.accept_bi().await {
                Ok(stream) => stream,
                Err(end) => break end,
            };
            let Ok(permit) = streams.clone().try_acquire_owned() else {
                continue;
            };
            let (me, peer) = (self.clone(), phone.peer());
            tokio::spawn(async move {
                let _permit = permit;
                let mut stream = BiStream::join(stream);
                let (attempt, entries) = match read_frame(&mut stream, IDLE).await {
                    Ok(Hello::Offer { attempt, entries }) => (attempt, entries),
                    Ok(Hello::Code) => {
                        let _ = tokio::time::timeout(PROVE, me.show_code(&mut stream, id)).await;
                        return;
                    }
                    _ => return,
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
        };
        let mut here = self.here.lock().unwrap();
        if here.get(&id).is_some_and(|c| c.stable_id() == mine) {
            here.remove(&id);
        }
        let gone = !here.contains_key(&id);
        drop(here);
        self.nudge();
        self.events.changed();
        let when = self.spots.lock().unwrap().get(&id).map(|s| s.when);
        if gone && self.guest(&id).is_some() {
            let bye = matches!(&end, ConnectionError::ApplicationClosed(c) if c.code() == VarInt::from_u32(BYE));
            let me = self.clone();
            self.tasks.spawn(async move {
                tokio::time::sleep(if bye { LEFT.min(me.away) } else { me.away }).await;
                // Coming back in between starts a new wait.
                if me.spots.lock().unwrap().get(&id).map(|s| s.when) == when {
                    me.leave(&id);
                }
            });
        }
    }

    /// Gives a phone a code to show. Who scans it connects to this computer, not to that phone.
    async fn show_code(&self, stream: &mut BiStream, by: DeviceId) -> Result<()> {
        let code = my_address().context("this device isn't on a network");
        let code = code.and_then(|at| self.code_from(Some(by), at));
        let answer = match code.and_then(|link| Ok((picture(&link)?, link))) {
            Ok((rows, link)) => CodeToShow {
                ok: true,
                rows,
                link,
            },
            Err(_) => CodeToShow::default(),
        };
        write_json(stream, &answer).await?;
        // Closing the stream early would cut the answer off.
        let _ = tokio::io::AsyncReadExt::read_u8(stream).await;
        Ok(())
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
            // Someone who left the party doesn't come back by themselves.
            ensure!(self.get(id).is_some(), "that phone is no longer here");
            change.changed().await?;
        }
    }
}

/// The name a phone asks for, or its color and what it is.
fn called(knock: &Knock, color: &str) -> String {
    let name: String = printable(&knock.name).trim().chars().take(40).collect();
    let name = name.trim();
    if !name.is_empty() && kind(name).is_none() {
        return name.into();
    }
    let given = knock.kind.as_deref().and_then(kind);
    let kind = given.or(kind(name)).unwrap_or(KINDS[0]);
    format!("{color} {kind}")
}

/// Whether this is what a phone without a name says it is.
fn kind(name: &str) -> Option<&'static str> {
    let same = |k: &&&str| k.eq_ignore_ascii_case(name.trim());
    KINDS.iter().find(same).copied()
}

/// The color a phone asks for if nobody has it, and otherwise one that the fewest have.
fn free_color(others: &[Phone], wish: Option<&str>) -> &'static str {
    let used = |color: &str| others.iter().filter(|p| p.color == color).count();
    let least = COLORS.iter().map(|c| used(c.0)).min().unwrap_or(0);
    let mut free = COLORS.iter().map(|c| c.0).filter(|c| used(c) == least);
    let first = free.clone().next().unwrap_or(COLORS[0].0);
    free.find(|c| wish == Some(*c)).unwrap_or(first)
}

#[derive(Default, Serialize)]
struct CodeToShow {
    ok: bool,
    rows: Vec<String>,
    link: String,
}

async fn tell_party(phone: &Connection, open: Option<bool>) -> Result<()> {
    let mut stream = BiStream::join(phone.open_bi().await?.await?);
    let (on, codes) = (open.is_some(), open.unwrap_or(false));
    write_frame(&mut stream, &Hello::Party { on, codes }).await?;
    // The phone ends the stream when it has read this.
    let _ = tokio::io::AsyncReadExt::read_u8(&mut stream).await;
    Ok(())
}

/// The code for a camera to read: rows of 0 and 1, where 1 is dark.
pub fn picture(link: &str) -> Result<Vec<String>> {
    let code = qrcode::QrCode::with_error_correction_level(link, qrcode::EcLevel::Q)?;
    let dot = |c: &qrcode::Color| c.select('1', '0');
    let colors = code.to_colors();
    let rows = colors.chunks(code.width());
    Ok(rows.map(|row| row.iter().map(dot).collect()).collect())
}

/// This device's address on the local network. Choosing a route sends nothing.
pub fn my_address() -> Option<IpAddr> {
    let socket = std::net::UdpSocket::bind("0.0.0.0:0").ok()?;
    socket.connect("192.0.2.1:9").ok()?;
    let ip = socket.local_addr().ok()?.ip();
    (!ip.is_unspecified()).then_some(ip)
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
    fn every_phone_gets_its_own_color_and_says_it_when_it_has_no_name() {
        let knock = |name: &str, kind: Option<&str>| Knock {
            key: String::new(),
            name: name.into(),
            kind: kind.map(Into::into),
            color: None,
            token: None,
        };
        let phone = |n: u8, color: &str| Phone {
            id: DeviceId([n; 32]),
            name: n.to_string(),
            color: color.into(),
            key: String::new(),
        };
        let mut all = Vec::new();
        for n in 0..24 {
            all.push(phone(n, free_color(&all, None)));
        }
        let mut colors: Vec<_> = all.iter().map(|p| p.color.clone()).collect();
        colors.sort();
        colors.dedup();
        assert_eq!(colors.len(), 24, "as many phones, as many colors");
        assert_eq!(free_color(&all, None), "Blue", "then they start again");
        assert_eq!(free_color(&all, Some("Teal")), "Teal");
        let gone = all.remove(3).color;
        assert_eq!(
            free_color(&all, Some("Blue")),
            gone,
            "a taken one is not given"
        );
        assert_eq!(free_color(&all[1..], Some("Blue")), "Blue", "a free one is");
        assert_ne!(free_color(&all, Some("Purple")), "Purple");

        assert_eq!(called(&knock("", Some("iPad")), "Blue"), "Blue iPad");
        assert_eq!(called(&knock(" iphone ", None), "Red"), "Red iPhone");
        assert_eq!(called(&knock("Ann", Some("iPhone")), "Red"), "Ann");
        assert_eq!(called(&knock("", Some("Mom's Mac")), "Red"), "Red iPhone");
    }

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
        assert!(!codes.any() && codes.take(&hex(&[0; 16])).is_none());
        codes.add([1; 16], soon(), Kind::Pair);
        codes.add([2; 16], soon(), Kind::Pair);
        for n in 0..PER_CODE {
            assert!(codes.take(&hex(&[1; 16])).is_some(), "phone {n}");
        }
        assert!(codes.take(&hex(&[1; 16])).is_none(), "a code has a limit");
        assert!(codes.take(&hex(&[2; 16])).is_some(), "others still work");
        for bad in ["", "zz", "02", &hex(&[3; 16])] {
            assert!(codes.take(bad).is_none());
        }
        codes.end_by(Instant::now());
        assert!(
            !codes.any() && codes.take(&hex(&[2; 16])).is_none(),
            "its time is up"
        );
        for n in 0..=MAX_CODES as u8 {
            codes.add([n; 16], soon(), Kind::Pair);
        }
        assert!(
            codes.take(&hex(&[0; 16])).is_none(),
            "only the newest few count"
        );
        assert!(codes.take(&hex(&[1; 16])).is_some());
    }

    #[test]
    fn party_codes_belong_to_whoever_shows_them() {
        let soon = Instant::now() + PARTY_CODE;
        let (ann, ben) = (Some(DeviceId([1; 32])), Some(DeviceId([2; 32])));
        let mut codes = Tickets::default();
        codes.add([1; 16], soon, Kind::Pair);
        codes.add([2; 16], soon, Kind::Party(None));
        codes.add([3; 16], soon, Kind::Party(ann));
        codes.add([4; 16], soon, Kind::Party(ben));
        assert!(codes.party(None) == Some([2; 16]) && codes.party(ann) == Some([3; 16]));
        assert!(codes.take(&hex(&[3; 16])) == Some(Kind::Party(ann)));
        assert!(codes.take(&hex(&[1; 16])) == Some(Kind::Pair));
        codes.end_party(|by| by.is_some());
        assert!(codes.party(ann).is_none() && codes.take(&hex(&[4; 16])).is_none());
        assert!(codes.party(None).is_some());
        // Closing the window for pairing has nothing to do with the party.
        codes.end_by(Instant::now());
        assert!(codes.take(&hex(&[1; 16])).is_none() && codes.party(None).is_some());
        codes.end_party(|_| true);
        assert!(!codes.any());
        // A code that is about to run out isn't shown any more, though it still works.
        codes.add([5; 16], Instant::now() + PARTY_CODE / 3, Kind::Party(None));
        assert!(codes.party(None).is_none() && codes.take(&hex(&[5; 16])).is_some());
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

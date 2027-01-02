//! Connects an app's window to the core. Commands go in and events come out, both as JSON,
//! so the same two functions serve every platform's window.

mod ffi;
mod group;
mod pace;

use std::{
    collections::HashMap,
    net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr},
    path::PathBuf,
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc, Mutex,
    },
    time::{Duration, Instant},
};

use anyhow::{Context, Result};
use group::{Group, Part};
use pace::{Beat, Pace};
use serde::{Deserialize, Deserializer, Serialize};
use tachyon_core::{
    join_pairing, my_address, new_code, picture, printable, send, send_to_phone, Decision,
    DeviceId, Found, Nearby, Offer, Peer, Phone, PhoneEvents, Phones, Progress, Receiver,
    ReceiverEvents, SendError, SendOptions, Sighting, Store, DEFAULT_PORT, LOST, REPLACED, SITE,
};
use tokio::{
    runtime::Runtime,
    sync::oneshot,
    task::{AbortHandle, JoinSet},
};

const PAIRING_TIME: Duration = Duration::from_secs(300);
/// Longer, because the web app is put on the home screen in between.
/// A guest whose phone is locked can come back within this. After that, they scan again.
const AWAY: u64 = 120;
const PHONE_TIME: Duration = Duration::from_secs(900);
/// Progress is shown this often at most.
const TICK: Duration = Duration::from_millis(60);

#[derive(Debug, Deserialize)]
pub struct Config {
    /// Where the key and the list of paired devices live.
    pub settings: PathBuf,
    /// Where received files go.
    pub folder: PathBuf,
    pub name: Option<String>,
    pub port: Option<u16>,
    /// Seconds to wait for the other person before taking everything back.
    pub wait: Option<u64>,
    /// True if the app finds devices with the system's own service and reports them with `seen`
    /// and `gone`. The app publishes what each `announce` event holds.
    #[serde(default)]
    pub own_discovery: bool,
    /// True if phones may use the web app with this device.
    #[serde(default)]
    pub phones: bool,
    /// Where the web app's page comes from. Only tests change it.
    pub site: Option<String>,
    /// Seconds a guest's phone may be out of touch before it is out of the party. Only tests
    /// change it.
    pub away: Option<u64>,
}

#[derive(Debug, Deserialize)]
#[serde(tag = "do", rename_all = "snake_case")]
pub enum Command {
    /// `to` is one device, or a list of them.
    Send {
        #[serde(deserialize_with = "one_or_more")]
        to: Vec<DeviceId>,
        paths: Vec<PathBuf>,
    },
    Cancel,
    Answer {
        offer: u64,
        accept: bool,
    },
    ShowCode,
    HideCode,
    /// Shows a code for a phone's camera.
    InvitePhone,
    EndInvite,
    /// Lets guests in until it ends. Nothing about them is saved.
    StartParty,
    EndParty,
    /// Whether guests may let in others.
    PartyInvites {
        on: bool,
    },
    /// Asks for the code to show. Ask again every few minutes while it is on screen.
    PartyCode,
    Pair {
        at: String,
        code: String,
    },
    Forget {
        id: DeviceId,
    },
    Seen {
        key: String,
        at: SocketAddr,
        text: HashMap<String, String>,
    },
    Gone {
        key: String,
    },
}

fn one_or_more<'de, D: Deserializer<'de>>(from: D) -> Result<Vec<DeviceId>, D::Error> {
    #[derive(Deserialize)]
    #[serde(untagged)]
    enum To {
        One(DeviceId),
        More(Vec<DeviceId>),
    }
    Ok(match To::deserialize(from)? {
        To::One(id) => vec![id],
        To::More(ids) => ids,
    })
}

#[derive(Debug, Clone, Serialize)]
pub struct Device {
    pub id: DeviceId,
    pub name: String,
    pub near: bool,
    /// Uses the web app, so it can only be reached while that is open.
    pub phone: bool,
    /// Only here for the party.
    pub guest: bool,
    /// Which guest let this one in, if it wasn't this computer.
    pub by: Option<String>,
    /// A phone's color: its name, and how CSS writes it.
    pub color: Option<String>,
    pub tint: Option<&'static str>,
    /// For a guest: the same phone is also paired, through another app or browser.
    pub known: bool,
    /// For a paired phone: it is at the party as a guest right now, so it is listed there.
    pub elsewhere: bool,
}

#[derive(Debug, Clone, Serialize)]
pub struct Stranger {
    pub name: String,
    pub at: String,
    pub pairing: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "is", rename_all = "snake_case")]
pub enum Event {
    Ready {
        name: String,
        folder: PathBuf,
        address: Option<String>,
    },
    /// Something at startup failed. Sending can still work.
    Trouble {
        text: String,
    },
    Devices {
        paired: Vec<Device>,
        others: Vec<Stranger>,
    },
    Waiting {
        seconds: u64,
    },
    /// `speed` is in bytes per second. `pull` and `rise` shape the sound that builds up
    /// towards the end, both from 0 to 1.
    Sending {
        done: u64,
        total: u64,
        #[serde(flatten)]
        beat: Beat,
    },
    /// How each device is doing, when sending to several.
    Parts {
        parts: Vec<Part>,
    },
    /// The connection dropped, and it is trying to get it back.
    Reconnecting,
    /// Nothing has moved for a few seconds, though the connection hasn't ended. Progress
    /// events start again if it recovers. `from` is set when receiving.
    Stalled {
        from: Option<String>,
    },
    Skipped {
        name: String,
    },
    Sent,
    /// `why` is one of: declined, no_answer, cancelled, no_space, changed, lost, failed, or
    /// some, when only some of the devices got it. `missing` is who didn't.
    NotSent {
        why: &'static str,
        text: String,
        missing: Vec<DeviceId>,
    },
    Offer {
        offer: u64,
        from: String,
        who: DeviceId,
        names: Vec<String>,
        top_level: usize,
        files: usize,
        bytes: u64,
    },
    Withdrawn {
        offer: u64,
    },
    Receiving {
        from: String,
        done: u64,
        total: u64,
        #[serde(flatten)]
        beat: Beat,
    },
    Received {
        from: String,
        who: DeviceId,
        places: Vec<PathBuf>,
        count: usize,
    },
    Interrupted {
        from: String,
        text: String,
    },
    Code {
        code: String,
        seconds: u64,
        address: Option<String>,
    },
    CodeClosed,
    /// An address for the phone's camera, and the picture to show: rows of 0 and 1, where 1 is dark.
    Invite {
        link: String,
        rows: Vec<String>,
        seconds: u64,
    },
    /// Whether there is a party, and whether guests may let in others.
    Party {
        on: bool,
        invites: bool,
    },
    PartyCode {
        link: String,
        rows: Vec<String>,
    },
    Joined {
        id: DeviceId,
        name: String,
        by: Option<String>,
    },
    /// What to publish with the system's own discovery. Replaces the one before.
    Announce {
        service: &'static str,
        instance: String,
        port: u16,
        text: HashMap<&'static str, String>,
    },
    Paired {
        id: DeviceId,
        name: String,
    },
    NotPaired {
        text: String,
    },
}

type Tell = Arc<dyn Fn(Event) + Send + Sync>;

struct Shared {
    tell: Tell,
    store: Arc<Store>,
    found: Mutex<HashMap<String, Found>>,
    /// Emptied when the app stops, because the phones and the window hold on to each other.
    phones: Mutex<Option<Arc<Phones>>>,
    offers: Mutex<HashMap<u64, (DeviceId, oneshot::Sender<Decision>)>>,
    next_offer: AtomicU64,
    shown: Mutex<Option<Instant>>,
    /// One for what is being sent, and one for what is arriving with the sender's name.
    going: Mutex<Pace>,
    coming: Mutex<(Pace, String)>,
}

impl Shared {
    fn phones(&self) -> Option<Arc<Phones>> {
        self.phones.lock().unwrap().clone()
    }

    fn devices(&self) {
        let found = self.found.lock().unwrap();
        let peers = self.store.peers().unwrap_or_default();
        let mut paired: Vec<_> = peers
            .iter()
            .map(|p| Device {
                id: p.id,
                name: p.name.clone(),
                near: found.values().any(|f| f.is(&p.id)),
                phone: false,
                guest: false,
                by: None,
                color: None,
                tint: None,
                known: false,
                elsewhere: false,
            })
            .collect();
        if let Some(phones) = self.phones() {
            let all = phones.all();
            let twins: Vec<_> = all
                .iter()
                .filter(|p| phones.is_here(&p.id))
                .filter_map(|p| phones.twin_of(&p.id))
                .collect();
            paired.extend(all.into_iter().filter_map(|p| {
                let guest = phones.guest(&p.id);
                let twin = phones.twin_of(&p.id);
                // Back in the other app, so the page it joined the party with is closed.
                if !phones.is_here(&p.id) && twin.is_some_and(|t| phones.is_here(&t)) {
                    return None;
                }
                Some(Device {
                    near: phones.is_here(&p.id),
                    tint: Some(p.tint()),
                    id: p.id,
                    name: p.name,
                    phone: true,
                    guest: guest.is_some(),
                    by: guest.flatten(),
                    color: Some(p.color),
                    known: twin.is_some(),
                    elsewhere: !phones.is_here(&p.id) && twins.contains(&p.id),
                })
            }));
        }
        let mut others: Vec<_> = found
            .values()
            .filter(|f| f.pairing && !peers.iter().any(|p| f.is(&p.id)))
            .map(|f| Stranger {
                name: f.name.clone(),
                at: f.addr.to_string(),
                pairing: f.pairing,
            })
            .collect();
        others.sort_by(|a, b| a.name.cmp(&b.name));
        drop(found);
        (self.tell)(Event::Devices { paired, others });
    }

    fn name_of(&self, id: &DeviceId) -> Option<String> {
        let phone = self.phones().and_then(|p| p.get(id)).map(|p| p.name);
        phone.or_else(|| self.store.peer(id).map(|p| p.name))
    }

    fn parts(&self, group: &Group) {
        if let Some(parts) = group.parts() {
            (self.tell)(Event::Parts { parts });
        }
    }

    fn where_is(&self, id: &DeviceId) -> Option<SocketAddr> {
        let found = self.found.lock().unwrap();
        found.values().find(|f| f.is(id)).map(|f| f.addr)
    }

    /// Whether enough time has passed to show progress again.
    fn tick(&self, done: bool) -> bool {
        let mut shown = self.shown.lock().unwrap();
        let due = done || shown.is_none_or(|t| t.elapsed() >= TICK);
        if due {
            *shown = Some(Instant::now());
        }
        due
    }
}

struct Window(Arc<Shared>);

impl PhoneEvents for Window {
    fn changed(&self) {
        self.0.devices();
    }

    fn paired(&self, phone: &Phone) {
        let (id, name) = (phone.id, phone.name.clone());
        (self.0.tell)(Event::Paired { id, name });
        self.0.devices();
    }

    fn joined(&self, guest: &Phone, by: Option<&str>) {
        (self.0.tell)(Event::Joined {
            id: guest.id,
            name: guest.name.clone(),
            by: by.map(Into::into),
        });
        self.0.devices();
    }

    fn party(&self) {
        let party = self.0.phones().and_then(|p| p.party());
        (self.0.tell)(Event::Party {
            on: party.is_some(),
            invites: party.unwrap_or(true),
        });
        self.0.devices();
    }

    fn trouble(&self, text: String) {
        (self.0.tell)(Event::Trouble { text });
    }
}

impl ReceiverEvents for Window {
    fn offer(&self, offer: Offer, answer: oneshot::Sender<Decision>) {
        let id = self.0.next_offer.fetch_add(1, Ordering::Relaxed) + 1;
        let mut offers = self.0.offers.lock().unwrap();
        let who = offer.from.id;
        offers.insert(id, (who, answer));
        drop(offers);
        (self.0.tell)(Event::Offer {
            offer: id,
            from: offer.from.name,
            who,
            names: offer.names,
            top_level: offer.top_level,
            files: offer.files,
            bytes: offer.bytes,
        });
    }

    fn offer_withdrawn(&self, from: &Peer) {
        let mut gone = Vec::new();
        self.0.offers.lock().unwrap().retain(|id, (who, answer)| {
            let over = *who == from.id && answer.is_closed();
            if over {
                gone.push(*id);
            }
            !over
        });
        for offer in gone {
            (self.0.tell)(Event::Withdrawn { offer });
        }
    }

    fn progress(&self, from: &Peer, done: u64, total: u64) {
        let now = Instant::now();
        let mut coming = self.0.coming.lock().unwrap();
        coming.0.moved(now, done, total);
        if coming.1 != from.name {
            coming.1.clone_from(&from.name);
        }
        if self.0.tick(done >= total) {
            let beat = coming.0.beat(now);
            drop(coming);
            let from = from.name.clone();
            (self.0.tell)(Event::Receiving {
                from,
                done,
                total,
                beat,
            });
        }
    }

    fn received(&self, from: &Peer, places: &[PathBuf]) {
        self.0.coming.lock().unwrap().0.reset();
        (self.0.tell)(Event::Received {
            from: from.name.clone(),
            who: from.id,
            // More than anyone would pass on by hand, and short enough for one message.
            places: places.iter().take(10_000).cloned().collect(),
            count: places.len(),
        });
    }

    fn interrupted(&self, from: &Peer, why: &str) {
        // The old connection ending because the sender already has a new one is no news.
        if why.contains(REPLACED) {
            return;
        }
        self.0.coming.lock().unwrap().0.reset();
        (self.0.tell)(Event::Interrupted {
            from: from.name.clone(),
            text: why.to_owned(),
        });
    }

    fn paired(&self, peer: &Peer) {
        let (id, name) = (peer.id, peer.name.clone());
        (self.0.tell)(Event::Paired { id, name });
        self.0.devices();
    }

    fn wrong_code(&self) {
        (self.0.tell)(Event::NotPaired {
            text: "Someone typed a wrong code.".into(),
        });
    }
}

/// The send that is under way.
type Going = (AbortHandle, Arc<Group>);

pub struct App {
    runtime: Runtime,
    shared: Arc<Shared>,
    receiver: Option<Arc<Receiver>>,
    nearby: Option<Arc<Nearby>>,
    own_discovery: bool,
    name: String,
    wait: Duration,
    sending: Arc<Mutex<Option<Going>>>,
}

impl App {
    pub fn start(config: Config, tell: impl Fn(Event) + Send + Sync + 'static) -> Result<Self> {
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()?;
        let store = Arc::new(Store::open(&config.settings)?);
        let name = config.name.unwrap_or_else(my_name);
        let shared = Arc::new(Shared {
            tell: Arc::new(tell),
            store: store.clone(),
            found: Mutex::default(),
            phones: Mutex::default(),
            offers: Mutex::default(),
            next_offer: AtomicU64::new(0),
            shown: Mutex::default(),
            going: Mutex::default(),
            coming: Mutex::default(),
        });
        let port = config.port.unwrap_or(DEFAULT_PORT);
        let bind = |ip: IpAddr| {
            runtime.block_on(Receiver::bind(
                store.clone(),
                config.folder.clone(),
                name.clone(),
                SocketAddr::new(ip, port),
                Arc::new(Window(shared.clone())),
            ))
        };
        let receiver =
            bind(Ipv6Addr::UNSPECIFIED.into()).or_else(|_| bind(Ipv4Addr::UNSPECIFIED.into()));
        let receiver = match receiver {
            Ok(receiver) => {
                runtime.spawn(receiver.clone().run());
                Some(receiver)
            }
            Err(e) => {
                let text = format!("This device can't receive right now: {e:#}");
                (shared.tell)(Event::Trouble { text });
                None
            }
        };
        if let (true, Some(receiver)) = (config.phones, &receiver) {
            let _in = runtime.enter();
            let site = config.site.unwrap_or_else(|| SITE.into());
            let window = Arc::new(Window(shared.clone()));
            let (store, receiver) = (store.clone(), receiver.clone());
            let names = (name.clone(), host());
            let away = Duration::from_secs(config.away.unwrap_or(AWAY));
            let phones = Phones::start(store, receiver, names, site, port, away, window);
            *shared.phones.lock().unwrap() = Some(phones);
        }
        let seen = shared.clone();
        let listening = receiver.is_some().then_some(port);
        let on_sighting = move |sighting| {
            match sighting {
                Sighting::Found(f) => seen.found.lock().unwrap().insert(f.key.clone(), f),
                Sighting::Gone(key) => seen.found.lock().unwrap().remove(&key),
            };
            seen.devices();
        };
        let id = store.identity().id();
        let nearby = if config.own_discovery {
            Nearby::quiet(id, &name, port)
        } else {
            Nearby::start(id, &name, listening, on_sighting)
        };
        let nearby = match nearby {
            Ok(nearby) => Some(Arc::new(nearby)),
            Err(e) => {
                let text = format!("Can't look for nearby devices: {e:#}");
                (shared.tell)(Event::Trouble { text });
                None
            }
        };
        (shared.tell)(Event::Ready {
            name: name.clone(),
            folder: config.folder,
            address: my_address().map(|a| a.to_string()),
        });
        shared.devices();
        let app = Self {
            runtime,
            shared,
            receiver,
            nearby,
            own_discovery: config.own_discovery,
            name,
            wait: Duration::from_secs(config.wait.unwrap_or(60)),
            sending: Arc::default(),
        };
        app.publish();
        app.watch();
        Ok(app)
    }

    /// Notices when bytes stop moving, long before the connection itself gives up.
    fn watch(&self) {
        let shared = self.shared.clone();
        self.runtime.spawn(async move {
            loop {
                tokio::time::sleep(Duration::from_millis(500)).await;
                let now = Instant::now();
                if shared.going.lock().unwrap().stalled(now) {
                    (shared.tell)(Event::Stalled { from: None });
                }
                let mut coming = shared.coming.lock().unwrap();
                let from = coming.0.stalled(now).then(|| coming.1.clone());
                drop(coming);
                if from.is_some() {
                    (shared.tell)(Event::Stalled { from });
                }
            }
        });
    }

    /// Hands the app what to announce, if it does that itself and this device can be reached.
    fn publish(&self) {
        if let (true, Some(nearby), Some(_)) = (self.own_discovery, &self.nearby, &self.receiver) {
            let card = nearby.card();
            (self.shared.tell)(Event::Announce {
                service: card.service,
                instance: card.instance,
                port: card.port,
                text: card.text.into_iter().collect(),
            });
        }
    }

    pub fn run(&self, command: Command) {
        let tell = &self.shared.tell;
        match command {
            Command::Send { to, paths } => self.send(to, paths),
            Command::Cancel => {
                if let Some(task) = self.sending.lock().unwrap().take() {
                    task.0.abort();
                    self.shared.going.lock().unwrap().reset();
                    tell(task.1.stopped());
                }
            }
            Command::Answer { offer, accept } => {
                let asked = self.shared.offers.lock().unwrap().remove(&offer);
                let decision = if accept {
                    Decision::Accept
                } else {
                    Decision::Decline
                };
                if asked.is_none_or(|(_, answer)| answer.send(decision).is_err()) {
                    tell(Event::Withdrawn { offer });
                }
            }
            Command::ShowCode => {
                if let Err(e) = self.show_code() {
                    tell(Event::NotPaired {
                        text: format!("{e:#}"),
                    });
                }
            }
            Command::HideCode => {
                if let Some(receiver) = &self.receiver {
                    receiver.close_pairing();
                }
                self.announce_pairing(false);
                tell(Event::CodeClosed);
            }
            Command::InvitePhone => {
                if let Err(e) = self.invite_phone() {
                    tell(Event::NotPaired {
                        text: sentence(&format!("{e:#}")),
                    });
                }
            }
            Command::EndInvite => {
                if let Some(phones) = self.shared.phones() {
                    phones.end_invite();
                }
            }
            Command::StartParty | Command::PartyCode => {
                let begin = matches!(command, Command::StartParty);
                if let Err(e) = self.party_code(begin) {
                    tell(Event::NotPaired {
                        text: sentence(&format!("{e:#}")),
                    });
                }
            }
            Command::PartyInvites { on } => {
                if let Some(phones) = self.shared.phones() {
                    phones.let_guests_invite(on);
                }
            }
            Command::EndParty => {
                if let Some(phones) = self.shared.phones() {
                    phones.end_party();
                }
            }
            Command::Pair { at, code } => self.pair(at, code),
            Command::Seen { key, at, text } => {
                let found = Found::read(key.clone(), at, |k| text.get(k).cloned());
                let mut all = self.shared.found.lock().unwrap();
                match found {
                    Some(found) => all.insert(key, found),
                    None => all.remove(&key),
                };
                drop(all);
                self.shared.devices();
            }
            Command::Gone { key } => {
                self.shared.found.lock().unwrap().remove(&key);
                self.shared.devices();
            }
            Command::Forget { id } => {
                let phone = self.shared.phones().filter(|p| p.get(&id).is_some());
                let forgotten = match phone {
                    Some(phones) => phones.forget(&id),
                    None => self.shared.store.forget(&id),
                };
                if let Err(e) = forgotten {
                    tell(Event::Trouble {
                        text: format!("{e:#}"),
                    });
                }
                self.shared.devices();
            }
        }
    }

    fn announce_pairing(&self, open: bool) {
        if let Some(nearby) = &self.nearby {
            let _ = nearby.set_pairing(open);
            self.publish();
        }
    }

    fn invite_phone(&self) -> Result<()> {
        let phones = self.shared.phones();
        let phones = phones.context("this device isn't listening")?;
        let at = my_address().context("this device isn't on a network")?;
        let link = phones.invite(at, PHONE_TIME)?;
        (self.shared.tell)(Event::Invite {
            rows: picture(&link)?,
            link,
            seconds: PHONE_TIME.as_secs(),
        });
        Ok(())
    }

    fn party_code(&self, begin: bool) -> Result<()> {
        let phones = self.shared.phones();
        let phones = phones.context("this device isn't listening")?;
        let at = my_address().context("this device isn't on a network")?;
        if begin {
            phones.start_party();
        }
        let link = phones.party_code(at)?;
        let rows = picture(&link)?;
        (self.shared.tell)(Event::PartyCode { link, rows });
        Ok(())
    }

    fn show_code(&self) -> Result<()> {
        let receiver = self
            .receiver
            .as_ref()
            .context("this device isn't listening")?;
        let code = new_code()?;
        receiver.open_pairing(&code, PAIRING_TIME)?;
        self.announce_pairing(true);
        (self.shared.tell)(Event::Code {
            code,
            seconds: PAIRING_TIME.as_secs(),
            address: my_address().map(|a| a.to_string()),
        });
        Ok(())
    }

    fn pair(&self, at: String, code: String) {
        let (shared, name) = (self.shared.clone(), self.name.clone());
        self.runtime.spawn(async move {
            let result = async {
                let at = address(&at)?;
                join_pairing(&shared.store, at, &code, &name).await
            };
            match result.await {
                Ok(peer) => {
                    let (id, name) = (peer.id, peer.name);
                    (shared.tell)(Event::Paired { id, name });
                    shared.devices();
                }
                Err(e) => (shared.tell)(Event::NotPaired {
                    text: sentence(&format!("{e:#}")),
                }),
            }
        });
    }

    fn send(&self, mut to: Vec<DeviceId>, paths: Vec<PathBuf>) {
        let mut seen = std::collections::HashSet::new();
        to.retain(|id| seen.insert(*id));
        let mut sending = self.sending.lock().unwrap();
        if sending.is_some() || to.is_empty() {
            return;
        }
        let (shared, wait) = (self.shared.clone(), self.wait);
        let slot = self.sending.clone();
        shared.going.lock().unwrap().reset();
        let group = Arc::new(Group::new(to.iter().map(|id| {
            let name = shared.name_of(id);
            (*id, name.unwrap_or_else(|| "That device".into()))
        })));
        let all = group.clone();
        let task = self.runtime.spawn(async move {
            // Ending this task ends all of them.
            let mut each = JoinSet::new();
            for (n, id) in to.into_iter().enumerate() {
                let (shared, group, paths) = (shared.clone(), all.clone(), paths.clone());
                each.spawn(async move {
                    let end = deliver(&shared, &group, n, id, &paths, wait).await;
                    group.ended(n, end);
                    shared.parts(&group);
                });
            }
            while each.join_next().await.is_some() {}
            // Whoever empties the slot tells the window, so it hears about the end once.
            if slot.lock().unwrap().take().is_some() {
                shared.going.lock().unwrap().reset();
                (shared.tell)(all.outcome());
            }
        });
        *sending = Some((task.abort_handle(), group));
    }

    pub fn stop(self) {
        if let Some(phones) = self.shared.phones.lock().unwrap().take() {
            phones.stop();
        }
        if let Some(nearby) = &self.nearby {
            nearby.stop();
        }
        self.runtime.shutdown_timeout(Duration::from_millis(500));
    }
}

/// Sends to one device of a group, `n` being its place in it.
async fn deliver(
    shared: &Arc<Shared>,
    group: &Arc<Group>,
    n: usize,
    to: DeviceId,
    paths: &[PathBuf],
    wait: Duration,
) -> Result<(), (&'static str, String)> {
    let phone = shared.phones().filter(|p| p.get(&to).is_some());
    let name = shared.name_of(&to);
    let name = name.ok_or(("failed", "That device isn't paired any more.".to_owned()))?;
    let options = SendOptions {
        addr: shared.where_is(&to),
        ..SendOptions::default()
    };
    let (asked, mut asking) = tokio::sync::mpsc::unbounded_channel();
    let (out, all) = (shared.clone(), group.clone());
    let report = move |progress| match progress {
        // Every device gets the same files, so this is said once.
        Progress::Skipped(_) if n > 0 => {}
        Progress::Skipped(path) => (out.tell)(Event::Skipped {
            name: printable(&path.file_name().unwrap_or_default().to_string_lossy()),
        }),
        Progress::Waiting => {
            let _ = asked.send(true);
            if all.waiting(n) {
                let seconds = wait.as_secs();
                (out.tell)(Event::Waiting { seconds });
            }
            out.parts(&all);
        }
        Progress::Sending { done, total } => {
            let _ = asked.send(false);
            let now = Instant::now();
            let mut going = out.going.lock().unwrap();
            let sum = all.moved(n, done, total);
            going.moved(now, sum.moved, sum.moving);
            if !out.tick(done >= total) {
                return;
            }
            let beat = going.beat(now);
            (out.tell)(Event::Sending {
                done: sum.moved,
                total: sum.whole,
                beat,
            });
            drop(going);
            out.parts(&all);
        }
        Progress::Reconnecting => {
            out.going.lock().unwrap().reset();
            if all.lost(n) {
                (out.tell)(Event::Reconnecting);
            }
            out.parts(&all);
        }
    };
    // Runs out only while the other person is being asked.
    let patience = async {
        let mut until = None;
        loop {
            let next = async {
                match until {
                    Some(at) => tokio::time::sleep_until(at).await,
                    None => std::future::pending().await,
                }
            };
            tokio::select! {
                change = asking.recv() => match change {
                    Some(true) => until = Some(tokio::time::Instant::now() + wait),
                    Some(false) => until = None,
                    None => std::future::pending().await,
                },
                _ = next => return,
            }
        }
    };
    let result = tokio::select! {
        result = async {
            match (phone, shared.store.peer(&to)) {
                (Some(phones), _) => send_to_phone(&phones, to, paths, options, report).await,
                (None, Some(peer)) => send(&shared.store, &peer, paths, options, report).await,
                (None, None) => Err(anyhow::anyhow!("that device isn't paired any more").into()),
            }
        } => result,
        _ = patience => {
            let text = format!("{} didn't answer. Everything is back.", name);
            return Err(("no_answer", text));
        }
    };
    result.map_err(|e| match e {
        SendError::Declined => (
            "declined",
            format!("{} declined. Everything is back.", name),
        ),
        SendError::NoSpace { .. } => (
            "no_space",
            format!("{} doesn't have enough free space.", name),
        ),
        SendError::Changed => (
            "changed",
            "Something changed while it was being sent, so nothing was kept. Try again.".into(),
        ),
        SendError::Other(e) if e.to_string() == LOST => (
            "lost",
            format!(
                "Couldn't get back to {}. Everything is back. Send it again to carry on from there.",
                name
            ),
        ),
        SendError::Other(e) => ("failed", sentence(&format!("{e:#}"))),
    })
}

fn sentence(text: &str) -> String {
    let mut letters = text.chars();
    let first = letters.next().map(|c| c.to_uppercase().to_string());
    let text = first.unwrap_or_default() + letters.as_str();
    text.trim_end_matches('.').to_owned() + "."
}

fn address(text: &str) -> Result<SocketAddr> {
    let text = text.trim();
    if let Ok(addr) = text.parse::<SocketAddr>() {
        return Ok(addr);
    }
    let ip: IpAddr = text
        .parse()
        .with_context(|| format!("{text} isn't an address like 192.168.1.20"))?;
    Ok(SocketAddr::new(ip, DEFAULT_PORT))
}

/// The name other devices can look this one up by.
fn host() -> Option<String> {
    let name = my_name();
    let plain = |c: char| c.is_ascii_alphanumeric() || c == '-';
    name.chars().all(plain).then(|| format!("{name}.local"))
}

fn my_name() -> String {
    #[cfg(unix)]
    let name = rustix::system::uname()
        .nodename()
        .to_string_lossy()
        .into_owned();
    #[cfg(not(unix))]
    let name = String::new();
    match name.split('.').next().unwrap_or_default() {
        "" | "localhost" => "My computer".into(),
        short => short.into(),
    }
}

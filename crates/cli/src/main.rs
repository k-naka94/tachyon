//! The command-line version, for trying out the core before the apps exist.

use std::{
    env,
    io::{BufRead, IsTerminal, Write},
    net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, UdpSocket},
    path::{Path, PathBuf},
    process::ExitCode,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use anyhow::{bail, ensure, Context, Result};
use lan_drop_core::{
    join_pairing, new_code, printable, send, Decision, Nearby, Offer, Peer, Progress, Receiver,
    ReceiverEvents, SendError, SendOptions, Sighting, Store, DEFAULT_PORT,
};
use tokio::sync::{mpsc, oneshot};

const HELP: &str = "\
Sends files and folders straight to your other devices.

  receive                       wait for files, asking before each transfer
      --into FOLDER             save there instead of in Downloads
      --pair                    show a code so another device can pair
      --yes                     accept everything from paired devices
  pair ADDRESS CODE             pair with a device that is showing a code
  send DEVICE FILES...          send files or folders to a paired device
      --at ADDRESS              use this address, if the device has moved
  devices                       list paired devices
  forget DEVICE                 unpair a device
";

const PAIRING_TIME: Duration = Duration::from_secs(600);

#[tokio::main]
async fn main() -> ExitCode {
    match run().await {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("\nSomething went wrong: {e:#}");
            ExitCode::FAILURE
        }
    }
}

async fn run() -> Result<()> {
    let mut args = env::args_os().skip(1).collect::<Vec<_>>();
    if args.is_empty() {
        print!("{HELP}");
        return Ok(());
    }
    let command = args.remove(0);
    let store = Arc::new(Store::open(&settings_folder()?)?);
    let text = |i: usize| args.get(i).and_then(|a| a.to_str());

    match command.to_str() {
        Some("receive") => {
            let (mut into, mut pair, mut yes) = (None, false, false);
            let mut rest = args.into_iter();
            while let Some(arg) = rest.next() {
                match arg.to_str() {
                    Some("--into") => {
                        into = Some(PathBuf::from(rest.next().context("--into needs a folder")?))
                    }
                    Some("--pair") => pair = true,
                    Some("--yes") => yes = true,
                    _ => bail!("receive doesn't understand {}", arg.display()),
                }
            }
            let into = match into {
                Some(folder) => folder,
                None => home()?.join("Downloads"),
            };
            receive(store, into, pair, yes).await
        }
        Some("pair") => {
            let (Some(addr), Some(code), 2) = (text(0), text(1), args.len()) else {
                bail!("use: pair ADDRESS CODE\nTo show a code on this device, use: receive --pair");
            };
            let peer = join_pairing(&store, address(addr)?, code, &my_name()).await?;
            println!(
                "Paired with {}. You can send in both directions now.",
                peer.name
            );
            Ok(())
        }
        Some("send") => {
            let mut at = None;
            if let Some(i) = args.iter().position(|a| a == "--at") {
                ensure!(i + 1 < args.len(), "--at needs an address");
                let addr = args.remove(i + 1);
                args.remove(i);
                at = Some(address(addr.to_str().context("that isn't an address")?)?);
            }
            ensure!(args.len() >= 2, "use: send DEVICE FILES...");
            let name = args.remove(0);
            let peer = store.find(&name.to_string_lossy())?;
            let paths: Vec<PathBuf> = args.into_iter().map(PathBuf::from).collect();
            send_files(&store, &peer, &paths, at).await
        }
        Some("devices") => {
            let peers = store.peers()?;
            if peers.is_empty() {
                println!("No paired devices yet. Start with: receive --pair");
            }
            for peer in peers {
                match peer.addr {
                    Some(addr) => println!("{}  (last seen at {})", peer.name, addr.ip()),
                    None => println!("{}", peer.name),
                }
            }
            Ok(())
        }
        Some("forget") => {
            ensure!(args.len() == 1, "use: forget DEVICE");
            let peer = store.find(text(0).context("no such device")?)?;
            store.forget(&peer.id)?;
            println!("{} can no longer connect to this device.", peer.name);
            Ok(())
        }
        Some("help" | "--help" | "-h") => {
            print!("{HELP}");
            Ok(())
        }
        _ => bail!("unknown command\n\n{HELP}"),
    }
}

async fn send_files(
    store: &Store,
    peer: &Peer,
    paths: &[PathBuf],
    addr: Option<SocketAddr>,
) -> Result<()> {
    let addr = match addr {
        Some(addr) => Some(addr),
        None => look_for(store, peer).await,
    };
    let options = SendOptions {
        addr,
        ..SendOptions::default()
    };
    let line = Arc::new(Line::default());
    let name = peer.name.clone();
    let show = line.clone();
    let report = move |progress| match progress {
        Progress::Skipped(path) => show.say(&format!(
            "Leaving out {}, which is a link or a special file.",
            printable(&path.display().to_string())
        )),
        Progress::Waiting => show.say(&format!("Waiting for {name} to accept...")),
        Progress::Sending { done, total } => show.progress(done, total),
        Progress::Reconnecting => show.say("Lost the connection. Trying again..."),
    };
    let result = tokio::select! {
        result = send(store, peer, paths, options, report) => result,
        _ = tokio::signal::ctrl_c() => bail!("stopped. Send the same files again to carry on"),
    };
    match result {
        Ok(()) => {
            line.say(&format!("Done. {} has everything.", peer.name));
            Ok(())
        }
        Err(SendError::NoSpace { free, needed }) => bail!(
            "{} has {} free, and this needs {}",
            peer.name,
            size(free),
            size(needed)
        ),
        Err(e) => Err(e.into()),
    }
}

/// Where the device is right now, if it is announcing itself.
async fn look_for(store: &Store, peer: &Peer) -> Option<SocketAddr> {
    let (tell, mut told) = mpsc::unbounded_channel();
    let id = peer.id;
    let nearby = Nearby::start(store.identity().id(), "", None, move |seen| {
        if let Sighting::Found(found) = seen {
            if found.is(&id) {
                let _ = tell.send(found.addr);
            }
        }
    })
    .ok()?;
    let addr = tokio::time::timeout(Duration::from_millis(1500), told.recv()).await;
    nearby.stop();
    addr.ok().flatten()
}

struct Question {
    offer: Offer,
    answer: oneshot::Sender<Decision>,
}

struct Console {
    questions: mpsc::UnboundedSender<Question>,
    line: Line,
}

impl ReceiverEvents for Console {
    fn offer(&self, offer: Offer, answer: oneshot::Sender<Decision>) {
        let _ = self.questions.send(Question { offer, answer });
    }

    fn progress(&self, _from: &Peer, done: u64, total: u64) {
        self.line.progress(done, total);
    }

    fn received(&self, from: &Peer, places: &[PathBuf]) {
        self.line.say(&format!("Received from {}:", from.name));
        for place in places.iter().take(10) {
            self.line.say(&format!("  {}", place.display()));
        }
        if places.len() > 10 {
            self.line.say(&format!("  and {} more", places.len() - 10));
        }
    }

    fn interrupted(&self, from: &Peer, why: &str) {
        self.line
            .say(&format!("Transfer from {} stopped: {why}", from.name));
    }

    fn paired(&self, peer: &Peer) {
        self.line.say(&format!("Paired with {}.", peer.name));
    }

    fn wrong_code(&self) {
        self.line.say("Someone tried to pair with a wrong code.");
    }
}

async fn receive(store: Arc<Store>, into: PathBuf, pair: bool, yes: bool) -> Result<()> {
    let (questions, mut asked) = mpsc::unbounded_channel();
    let console = Arc::new(Console {
        questions,
        line: Line::default(),
    });
    let everywhere = SocketAddr::from((Ipv6Addr::UNSPECIFIED, DEFAULT_PORT));
    let ipv4_only = SocketAddr::from((Ipv4Addr::UNSPECIFIED, DEFAULT_PORT));
    let bind = |addr| {
        Receiver::bind(
            store.clone(),
            into.clone(),
            my_name(),
            addr,
            console.clone(),
        )
    };
    let receiver = match bind(everywhere).await {
        Ok(receiver) => receiver,
        Err(_) => bind(ipv4_only)
            .await
            .context("is it already running in another window?")?,
    };

    // Without this, other devices can still connect by address.
    let nearby = Nearby::start(
        store.identity().id(),
        &my_name(),
        Some(DEFAULT_PORT),
        |_| {},
    )
    .ok();
    println!("Ready. Files will go to {}", into.display());
    if pair || store.peers()?.is_empty() {
        if let Some(nearby) = &nearby {
            let _ = nearby.set_pairing(true);
        }
        let code = new_code()?;
        receiver.open_pairing(&code, PAIRING_TIME)?;
        let me = my_address().map_or("THIS-DEVICE'S-ADDRESS".into(), |a| a.to_string());
        println!("\nTo pair, run this on the other device within 10 minutes:");
        println!("\n    sh lan-drop.sh pair {me} {code}\n");
    }
    println!("Press Ctrl+C to stop.");

    // Reading the keyboard blocks, so it gets its own thread.
    let (typed, mut lines) = mpsc::unbounded_channel();
    std::thread::spawn(move || {
        for line in std::io::stdin().lock().lines().map_while(Result::ok) {
            if typed.send(line).is_err() {
                break;
            }
        }
    });

    let ask = async {
        while let Some(Question { offer, mut answer }) = asked.recv().await {
            console.line.say(&describe(&offer));
            if yes {
                let _ = answer.send(Decision::Accept);
                continue;
            }
            // Anything typed before the question was shown isn't an answer to it.
            while lines.try_recv().is_ok() {}
            let accepted = loop {
                print!("Accept? (y/n) ");
                let _ = std::io::stdout().flush();
                let line = tokio::select! {
                    line = lines.recv() => line,
                    _ = answer.closed() => {
                        println!();
                        break None;
                    }
                };
                match line.as_deref().map(|l| l.trim().to_lowercase()).as_deref() {
                    Some("y" | "yes") => break Some(Decision::Accept),
                    Some("n" | "no") | None => break Some(Decision::Decline),
                    _ => {}
                }
            };
            if let Some(decision) = accepted {
                let _ = answer.send(decision);
            }
        }
    };
    tokio::select! {
        _ = receiver.run() => {}
        _ = ask => {}
        _ = tokio::signal::ctrl_c() => println!(),
    }
    if let Some(nearby) = &nearby {
        nearby.stop();
    }
    // The keyboard thread would otherwise keep the program open.
    std::process::exit(0);
}

fn describe(offer: &Offer) -> String {
    let mut text = format!(
        "\n{} wants to send {} ({}):",
        offer.from.name,
        if offer.files == 1 {
            "1 file".into()
        } else {
            format!("{} files", offer.files)
        },
        size(offer.bytes)
    );
    for name in offer.names.iter().take(5) {
        text += &format!("\n  {name}");
    }
    if offer.top_level > 5 {
        text += &format!("\n  and {} more", offer.top_level - 5);
    }
    text
}

/// One line of progress that updates in place.
#[derive(Default)]
struct Line(Mutex<LineState>);

#[derive(Default)]
struct LineState {
    started: Option<(Instant, u64)>,
    shown: Option<Instant>,
}

impl Line {
    fn say(&self, text: &str) {
        let mut state = self.0.lock().unwrap();
        if state.shown.is_some() && std::io::stdout().is_terminal() {
            println!();
        }
        *state = LineState::default();
        println!("{text}");
    }

    fn progress(&self, done: u64, total: u64) {
        if !std::io::stdout().is_terminal() {
            return;
        }
        let mut state = self.0.lock().unwrap();
        let now = Instant::now();
        let (start, from) = *state.started.get_or_insert((now, done));
        let recent = state
            .shown
            .is_some_and(|t| now - t < Duration::from_millis(200));
        if recent && done < total {
            return;
        }
        state.shown = Some(now);
        let speed = done.saturating_sub(from) as f64 / (now - start).as_secs_f64().max(0.1);
        let percent = (done as f64 / total.max(1) as f64 * 100.0).floor();
        print!(
            "\r  {percent:>3}%  {} of {}  {}/s        ",
            size(done),
            size(total),
            size(speed as u64)
        );
        let _ = std::io::stdout().flush();
    }
}

fn size(bytes: u64) -> String {
    let mut value = bytes as f64;
    for unit in ["bytes", "KB", "MB", "GB"] {
        if value < 1000.0 {
            return if unit == "bytes" {
                format!("{bytes} bytes")
            } else {
                format!("{value:.1} {unit}")
            };
        }
        value /= 1000.0;
    }
    format!("{value:.1} TB")
}

fn address(text: &str) -> Result<SocketAddr> {
    if let Ok(addr) = text.parse::<SocketAddr>() {
        return Ok(addr);
    }
    let ip: IpAddr = text
        .parse()
        .with_context(|| format!("{text} isn't an address like 192.168.1.20"))?;
    Ok(SocketAddr::new(ip, DEFAULT_PORT))
}

/// This device's address on the local network. Choosing a route sends nothing.
fn my_address() -> Option<IpAddr> {
    let socket = UdpSocket::bind("0.0.0.0:0").ok()?;
    socket.connect("192.0.2.1:9").ok()?;
    let ip = socket.local_addr().ok()?.ip();
    (!ip.is_unspecified()).then_some(ip)
}

fn my_name() -> String {
    #[cfg(unix)]
    let name = rustix::system::uname()
        .nodename()
        .to_string_lossy()
        .into_owned();
    #[cfg(not(unix))]
    let name = env::var("COMPUTERNAME").unwrap_or_default();
    let short = name.split('.').next().unwrap_or_default();
    if short.is_empty() || short == "localhost" {
        "My computer".into()
    } else {
        short.into()
    }
}

fn home() -> Result<PathBuf> {
    env::var_os("HOME")
        .or_else(|| env::var_os("USERPROFILE"))
        .map(PathBuf::from)
        .context("could not find your home folder")
}

fn settings_folder() -> Result<PathBuf> {
    if let Some(folder) = env::var_os("LAN_DROP_SETTINGS") {
        return Ok(folder.into());
    }
    if cfg!(target_os = "macos") {
        return Ok(home()?.join("Library/Application Support/lan-drop"));
    }
    match env::var_os("XDG_CONFIG_HOME") {
        Some(folder) if Path::new(&folder).is_absolute() => {
            Ok(PathBuf::from(folder).join("lan-drop"))
        }
        _ => Ok(home()?.join(".config/lan-drop")),
    }
}

//! Pairing: both people's devices prove they know the same one-time code.
//!
//! The proof covers this exact TLS session and both keys, so someone sitting between the
//! two devices can't pass it along. The code has 60 bits of randomness and expires, which
//! leaves nothing useful to guess from a recorded attempt.

use std::{net::SocketAddr, time::Duration};

use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use tokio::{
    io::{AsyncRead, AsyncWrite},
    net::TcpStream,
};
use tokio_rustls::TlsConnector;

use crate::{
    proto::{read_frame, timed, write_frame, IDLE},
    tls::{self, Trust, ALPN_PAIR},
    DeviceId, Peer, Store,
};

/// Letters and digits that are hard to mistake for each other.
const LETTERS: &[u8; 32] = b"abcdefghijkmnpqrstuvwxyz23456789";
const CODE_LEN: usize = 12;

#[derive(Serialize, Deserialize)]
struct Proof([u8; 32]);

#[derive(Serialize, Deserialize)]
struct Name(String);

#[derive(Serialize, Deserialize)]
enum Answer {
    WrongCode,
    Proof { proof: [u8; 32], name: String },
}

#[derive(Serialize, Deserialize)]
struct Done;

/// Makes a one-time code such as `k7mp-q2xa-9frt`.
pub fn new_code() -> Result<String> {
    let mut random = [0u8; CODE_LEN];
    getrandom::fill(&mut random).map_err(|e| anyhow::anyhow!("no randomness: {e}"))?;
    let letters: Vec<char> = random
        .iter()
        .map(|b| LETTERS[usize::from(b % 32)] as char)
        .collect();
    Ok(letters
        .chunks(4)
        .map(|c| c.iter().collect::<String>())
        .collect::<Vec<_>>()
        .join("-"))
}

/// What a code turns into. The code itself isn't kept.
pub(crate) struct CodeKey([u8; 32]);

impl CodeKey {
    pub(crate) fn new(code: &str) -> Result<Self> {
        let plain: String = code
            .chars()
            .filter(|c| c.is_ascii_alphanumeric())
            .map(|c| c.to_ascii_lowercase())
            .collect();
        if plain.len() != CODE_LEN {
            bail!("a pairing code has {CODE_LEN} letters and digits");
        }
        Ok(Self(blake3::derive_key(
            "lan-drop v1 pairing code",
            plain.as_bytes(),
        )))
    }

    fn proof(
        &self,
        role: &[u8; 4],
        session: &[u8; 32],
        joiner: &DeviceId,
        host: &DeviceId,
    ) -> blake3::Hash {
        let mut mac = blake3::Hasher::new_keyed(&self.0);
        mac.update(role);
        mac.update(session);
        mac.update(&joiner.0);
        mac.update(&host.0);
        mac.finalize()
    }
}

const EXPORTER: &[u8] = b"EXPORTER-lan-drop-pairing";

/// The side showing the code. Returns the new device, or `None` if the code was wrong.
pub(crate) async fn host<S: AsyncRead + AsyncWrite + Unpin>(
    stream: &mut tokio_rustls::server::TlsStream<S>,
    key: &CodeKey,
    store: &Store,
    my_name: &str,
    addr: SocketAddr,
) -> Result<Option<Peer>> {
    let conn = stream.get_ref().1;
    let session = conn.export_keying_material([0u8; 32], EXPORTER, None)?;
    let joiner = tls::peer_id(conn.peer_certificates())?;
    let me = store.identity().id();

    let Proof(got) = read_frame(stream, IDLE).await?;
    // Comparing `Hash` values takes the same time wherever they differ.
    if blake3::Hash::from(got) != key.proof(b"join", &session, &joiner, &me) {
        write_frame(stream, &Answer::WrongCode).await?;
        return Ok(None);
    }
    let answer = Answer::Proof {
        proof: *key.proof(b"host", &session, &joiner, &me).as_bytes(),
        name: my_name.to_owned(),
    };
    write_frame(stream, &answer).await?;
    let Name(name) = read_frame(stream, IDLE).await?;
    let peer = store.add(joiner, &name, Some(addr))?;
    write_frame(stream, &Done).await?;
    Ok(Some(peer))
}

/// The side where the code is typed in.
pub async fn join_pairing(
    store: &Store,
    addr: SocketAddr,
    code: &str,
    my_name: &str,
) -> Result<Peer> {
    let key = CodeKey::new(code)?;
    let wait = Duration::from_secs(8);
    let tcp = timed(wait, TcpStream::connect(addr))
        .await
        .with_context(|| format!("could not reach {addr}"))?;
    let config = tls::client(store.identity(), Trust::AnyoneForPairing, ALPN_PAIR)?;
    let connector = TlsConnector::from(config);
    let mut stream = timed(wait, connector.connect(tls::server_name(), tcp))
        .await
        .context("the other device isn't waiting to pair")?;

    let conn = stream.get_ref().1;
    let session = conn.export_keying_material([0u8; 32], EXPORTER, None)?;
    let host = tls::peer_id(conn.peer_certificates())?;
    let me = store.identity().id();

    let proof = Proof(*key.proof(b"join", &session, &me, &host).as_bytes());
    write_frame(&mut stream, &proof).await?;
    let (proof, name) = match read_frame(&mut stream, IDLE).await? {
        Answer::Proof { proof, name } => (proof, name),
        Answer::WrongCode => bail!("that code isn't right"),
    };
    if blake3::Hash::from(proof) != key.proof(b"host", &session, &me, &host) {
        bail!("the other device doesn't know the code, so nothing was paired");
    }
    write_frame(&mut stream, &Name(my_name.to_owned())).await?;
    let Done = read_frame(&mut stream, IDLE).await?;
    store.add(host, &name, Some(addr))
}

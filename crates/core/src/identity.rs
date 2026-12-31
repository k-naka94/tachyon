use std::fmt;

use anyhow::{anyhow, Context, Result};
use rustls::{
    pki_types::{CertificateDer, PrivatePkcs8KeyDer, SubjectPublicKeyInfoDer},
    server::ParsedCertificate,
};
use serde::{Deserialize, Serialize};

/// The start of every Ed25519 public key in certificate form. The key itself follows.
const ED25519_SPKI: [u8; 12] = [
    0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00,
];

/// A device's Ed25519 public key. This is what pairing remembers.
#[derive(Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct DeviceId(pub(crate) [u8; 32]);

impl DeviceId {
    pub(crate) fn from_cert(cert: &CertificateDer<'_>) -> Result<Self, rustls::Error> {
        let spki: SubjectPublicKeyInfoDer<'_> =
            ParsedCertificate::try_from(cert)?.subject_public_key_info();
        spki.as_ref()
            .strip_prefix(&ED25519_SPKI)
            .and_then(|key| key.try_into().ok())
            .map(DeviceId)
            .ok_or_else(|| rustls::Error::General("unexpected key type".into()))
    }

    pub(crate) fn hex(&self) -> String {
        self.0.iter().map(|b| format!("{b:02x}")).collect()
    }
}

impl From<DeviceId> for String {
    fn from(id: DeviceId) -> String {
        id.hex()
    }
}

impl TryFrom<String> for DeviceId {
    type Error = anyhow::Error;

    fn try_from(s: String) -> Result<Self> {
        let bad = || anyhow!("not a device key");
        if s.len() != 64 || !s.is_ascii() {
            return Err(bad());
        }
        let mut key = [0; 32];
        for (i, byte) in key.iter_mut().enumerate() {
            *byte = u8::from_str_radix(&s[2 * i..2 * i + 2], 16).map_err(|_| bad())?;
        }
        Ok(DeviceId(key))
    }
}

impl fmt::Debug for DeviceId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "DeviceId({}…)", &self.hex()[..8])
    }
}

/// This device's private key and the certificate made from it.
pub struct Identity {
    pub(crate) cert: CertificateDer<'static>,
    pub(crate) key: PrivatePkcs8KeyDer<'static>,
    id: DeviceId,
}

impl Identity {
    pub fn generate() -> Result<Self> {
        let pair = rcgen::KeyPair::generate_for(&rcgen::PKCS_ED25519)?;
        Self::from_key(pair.serialize_der())
    }

    pub(crate) fn from_key(der: Vec<u8>) -> Result<Self> {
        let key = PrivatePkcs8KeyDer::from(der);
        let pair = rcgen::KeyPair::try_from(&key).context("this device's key is damaged")?;
        // The certificate says nothing about the device. Only its key matters.
        let mut params = rcgen::CertificateParams::new(vec!["device.invalid".into()])?;
        params.distinguished_name = rcgen::DistinguishedName::new();
        let cert = params.self_signed(&pair)?.der().clone();
        let id = DeviceId::from_cert(&cert)?;
        Ok(Self { cert, key, id })
    }

    pub fn id(&self) -> DeviceId {
        self.id
    }
}

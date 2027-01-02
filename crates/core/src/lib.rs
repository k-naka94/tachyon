//! Everything that touches the network or saves a file.
//!
//! The rules this crate keeps, whatever the app on top of it does:
//!
//! * A device that has not been paired is refused during the TLS handshake. A phone's web app,
//!   which can't show a key there, is refused before it can ask for anything.
//! * No file data is accepted before the person receiving says yes.
//! * Files are only created inside one folder, and never replace anything.
//! * A sender never supplies a byte position or length that is used to write.

mod identity;
mod names;
mod nearby;
mod pairing;
mod phone;
mod proto;
mod receive;
mod send;
mod staging;
mod store;
mod tls;

pub use identity::{DeviceId, Identity};
pub use names::printable;
pub use nearby::{Card, Found, Nearby, Sighting};
pub use pairing::{join_pairing, new_code};
pub use phone::{my_address, picture, Phone, PhoneEvents, Phones, COLORS, SITE};
pub use receive::{Decision, Offer, Receiver, ReceiverEvents, REPLACED};
pub use send::{send, send_to_phone, Progress, SendError, SendOptions, LOST};
pub use store::{Peer, Store};

/// The port devices listen on.
pub const DEFAULT_PORT: u16 = 47810;

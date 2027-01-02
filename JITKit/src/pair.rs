//! On-device pairing (iOS and iPadOS 27 and later), over idevice's `PairableHost` (MIT).
//!
//! We announce `_remotepairing-pairable-host._tcp` over Bonjour, as a computer would. The user
//! taps "Pair with <name>" in Settings > Privacy & Security > Developer Mode, the device
//! connects to us and runs pair-setup, and what is left is a RemotePairing file for this device.
//!
//! Only connections from this device are accepted: anyone else on the network who saw the
//! announcement could otherwise hand us a pairing for their own device.

use std::ffi::{c_char, c_void, CStr, CString};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, UdpSocket};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::Arc;
use std::thread::JoinHandle;
use std::time::Duration;

use idevice::remote_pairing::{
    PairableHost, PairableHostInfo, PeerDevice, RpPairingFile, RpPairingSocket,
};
use serde::{Deserialize, Serialize};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{mpsc, Notify};
use tokio::task::JoinSet;

use crate::advertise::Advertisement;

const SERVICE_TYPE: &str = "_remotepairing-pairable-host._tcp";
/// One connection's time limit: the user types a passcode in between.
const ATTEMPT_TIMEOUT: Duration = Duration::from_secs(180);
/// Rejected codes before giving up.
const MAX_WRONG_CODES: u32 = 5;
/// Connections served at once (Settings may open more than one).
const MAX_ATTEMPTS_AT_ONCE: usize = 4;

/// Pairing events: see `BitJitPairCallback` in include/bit_jit.h.
pub type BitJitPairCallback =
    extern "C" fn(context: *mut c_void, event: *const c_char, pairing: *const u8, pairing_len: usize);

#[derive(Deserialize)]
#[serde(default)]
struct PairConfig {
    name: String,
    model: String,
    pinless: bool,
    timeout_secs: u64,
    advertise: bool,
}

impl Default for PairConfig {
    fn default() -> Self {
        Self { name: "JITKit".into(), model: "Mac17,7".into(), pinless: true, timeout_secs: 600, advertise: true }
    }
}

#[derive(Serialize)]
#[serde(tag = "state", rename_all = "lowercase")]
enum Event<'a> {
    Waiting {
        name: &'a str,
        service_type: &'a str,
        instance: &'a str,
        port: u16,
        #[serde(skip_serializing_if = "Option::is_none")]
        txt: Option<std::collections::BTreeMap<String, String>>,
    },
    Connected,
    Pin { pin: &'a str, pinless: bool },
    Retry { message: &'a str },
    Paired { peer_name: &'a str, peer_model: &'a str },
    Failed { message: &'a str },
    Cancelled,
}

#[derive(Clone, Copy)]
struct Emitter {
    callback: BitJitPairCallback,
    context: usize,
}

impl Emitter {
    fn send(&self, event: Event<'_>, pairing: Option<&[u8]>) {
        let Ok(json) = serde_json::to_string(&event) else { return };
        let Ok(json) = CString::new(json) else { return };
        let (bytes, len) = pairing.map_or((std::ptr::null(), 0), |p| (p.as_ptr(), p.len()));
        (self.callback)(self.context as *mut c_void, json.as_ptr(), bytes, len);
    }
}

/// A running pairing.
pub struct BitJitPairing {
    cancel: Arc<Notify>,
    thread: Option<JoinHandle<()>>,
}

struct Paired {
    file: Vec<u8>,
    peer: PeerDevice,
}

enum AttemptError {
    WrongCode,
    Other(String),
}

/// A host identity the device hasn't seen: it doesn't list one it already paired with.
fn fresh_identity(name: &str) -> RpPairingFile {
    let mut identity = RpPairingFile::generate(name);
    // `generate` derives the identifier from its argument, so derive one from random key bytes
    let random: String = RpPairingFile::generate(name).public_key_bytes().iter().map(|b| format!("{b:02x}")).collect();
    identity.identifier = RpPairingFile::generate(&random).identifier;
    identity
}

/// Whether `peer` is this device: only a local address can be bound.
fn is_this_device(peer: SocketAddr, local: SocketAddr) -> bool {
    let ip = peer.ip().to_canonical();
    if ip.is_loopback() || ip == local.ip().to_canonical() {
        return true;
    }
    let own = match (ip, peer) {
        // a link-local address needs its interface
        (IpAddr::V6(_), SocketAddr::V6(mut v6)) => {
            v6.set_port(0);
            SocketAddr::V6(v6)
        }
        _ => SocketAddr::new(ip, 0),
    };
    UdpSocket::bind(own).is_ok()
}

async fn listen() -> std::io::Result<TcpListener> {
    // dual-stack on Apple systems
    match TcpListener::bind((Ipv6Addr::UNSPECIFIED, 0)).await {
        Ok(listener) => Ok(listener),
        Err(_) => TcpListener::bind((Ipv4Addr::UNSPECIFIED, 0)).await,
    }
}

async fn attempt(
    stream: TcpStream,
    info: PairableHostInfo,
    mut file: RpPairingFile,
    pins: mpsc::UnboundedSender<String>,
) -> Result<Paired, AttemptError> {
    let mut host = PairableHost::new(RpPairingSocket::new_device(stream), info);
    let accepted = tokio::time::timeout(
        ATTEMPT_TIMEOUT,
        host.accept(&mut file, move |pin| {
            let _ = pins.send(pin);
            std::future::ready(())
        }),
    )
    .await;
    match accepted {
        Ok(Ok(peer)) => Ok(Paired { file: file.to_bytes(), peer }),
        Ok(Err(e)) => {
            let text = e.to_string();
            // RemotePairingError::SrpAuthFailed
            let debug = format!("{e:?}");
            if debug.contains("SrpAuthFailed") {
                Err(AttemptError::WrongCode)
            } else {
                Err(AttemptError::Other(text))
            }
        }
        Err(_) => Err(AttemptError::Other("timed out".into())),
    }
}

async fn host(config: &PairConfig, emit: Emitter) -> Result<Paired, String> {
    let identity = fresh_identity(&config.name);
    let mut info = PairableHostInfo::generate(config.name.clone(), config.model.clone());
    info.allows_pinless_pairing = config.pinless;

    let listener = listen().await.map_err(|e| format!("Couldn't listen: {e}"))?;
    let port = listener.local_addr().map_err(|e| format!("Couldn't listen: {e}"))?.port();
    let txt = info.mdns_txt_records(&identity.identifier);

    let mut advertisement = if config.advertise {
        Some(Advertisement::start(&identity.identifier, SERVICE_TYPE, port, &txt)?)
    } else {
        None
    };
    emit.send(
        Event::Waiting {
            name: &config.name,
            service_type: SERVICE_TYPE,
            instance: &identity.identifier,
            port,
            txt: (!config.advertise).then(|| txt.iter().cloned().collect()),
        },
        None,
    );

    let (pin_sender, mut pins) = mpsc::unbounded_channel::<String>();
    let mut attempts: JoinSet<Result<Paired, AttemptError>> = JoinSet::new();
    let mut wrong_codes = 0;
    loop {
        tokio::select! {
            accepted = listener.accept() => {
                let (stream, peer) = match accepted {
                    Ok(v) => v,
                    Err(e) => return Err(format!("Couldn't accept a connection: {e}")),
                };
                let local = stream.local_addr().map_err(|e| format!("Couldn't accept a connection: {e}"))?;
                if !is_this_device(peer, local) {
                    emit.send(Event::Retry { message: "Another device tried to pair. Only this one is accepted." }, None);
                } else if attempts.len() < MAX_ATTEMPTS_AT_ONCE {
                    emit.send(Event::Connected, None);
                    attempts.spawn(attempt(stream, info.clone(), identity.clone(), pin_sender.clone()));
                }
            }
            Some(pin) = pins.recv() => {
                emit.send(Event::Pin { pin: &pin, pinless: config.pinless }, None);
            }
            Some(finished) = attempts.join_next() => {
                match finished {
                    Ok(Ok(paired)) => return Ok(paired),
                    Ok(Err(AttemptError::WrongCode)) => {
                        wrong_codes += 1;
                        if wrong_codes >= MAX_WRONG_CODES {
                            return Err("The code was wrong too many times. Start again.".into());
                        }
                        emit.send(Event::Retry { message: "That code didn't match. Tap Pair again." }, None);
                    }
                    Ok(Err(AttemptError::Other(why))) => {
                        let message = format!("The connection ended before pairing finished ({why}). Tap Pair again.");
                        emit.send(Event::Retry { message: &message }, None);
                    }
                    Err(_) => return Err("Pairing stopped unexpectedly.".into()),
                }
            }
            problem = Advertisement::problem(advertisement.as_mut()) => {
                match problem {
                    // also what iOS answers while its Local Network question is still up
                    Ok(message) => {
                        emit.send(Event::Retry { message: &message }, None);
                        drop(advertisement.take());
                        tokio::time::sleep(Duration::from_secs(2)).await;
                        advertisement = Some(Advertisement::start(&identity.identifier, SERVICE_TYPE, port, &txt)?);
                    }
                    Err(message) => return Err(message),
                }
            }
        }
    }
}

fn run(config: PairConfig, cancel: Arc<Notify>, emit: Emitter) {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(|e| e.to_string())?;
        runtime.block_on(async {
            tokio::select! {
                biased;
                _ = cancel.notified() => Ok(None),
                paired = tokio::time::timeout(Duration::from_secs(config.timeout_secs.max(1)), host(&config, emit)) => {
                    match paired {
                        Ok(paired) => paired.map(Some),
                        Err(_) => Err("Nothing paired in time. Start again, then tap Pair in Settings.".to_string()),
                    }
                }
            }
        })
    }));
    // the listener, the announcement and the runtime are gone before the final event
    match result {
        Ok(Ok(Some(paired))) => emit.send(
            Event::Paired { peer_name: &paired.peer.name, peer_model: &paired.peer.model },
            Some(&paired.file),
        ),
        Ok(Ok(None)) => emit.send(Event::Cancelled, None),
        Ok(Err(message)) => emit.send(Event::Failed { message: &message }, None),
        Err(_) => emit.send(Event::Failed { message: "Pairing crashed." }, None),
    }
}

/// Starts waiting to be paired; see include/bit_jit.h.
///
/// # Safety
/// `config` is NULL or a valid NUL-terminated string; `context` stays usable by `callback` until
/// [`bit_jit_pair_free`] returns.
#[no_mangle]
pub unsafe extern "C" fn bit_jit_pair_start(
    config: *const c_char,
    callback: Option<BitJitPairCallback>,
    context: *mut c_void,
) -> *mut BitJitPairing {
    let Some(callback) = callback else { return std::ptr::null_mut() };
    let config: PairConfig = if config.is_null() {
        PairConfig::default()
    } else {
        // SAFETY: the caller passes a NUL-terminated string.
        match serde_json::from_slice(unsafe { CStr::from_ptr(config) }.to_bytes()) {
            Ok(config) => config,
            Err(_) => return std::ptr::null_mut(),
        }
    };
    let cancel = Arc::new(Notify::new());
    let emit = Emitter { callback, context: context as usize };
    let stop = cancel.clone();
    let thread = std::thread::Builder::new().name("jit-pairing".into()).spawn(move || run(config, stop, emit));
    match thread {
        Ok(thread) => Box::into_raw(Box::new(BitJitPairing { cancel, thread: Some(thread) })),
        Err(_) => std::ptr::null_mut(),
    }
}

/// Asks a pairing to stop.
///
/// # Safety
/// `pairing` is NULL or from [`bit_jit_pair_start`] and not yet freed.
#[no_mangle]
pub unsafe extern "C" fn bit_jit_pair_cancel(pairing: *mut BitJitPairing) {
    // SAFETY: the caller's handle is live.
    if let Some(pairing) = unsafe { pairing.as_ref() } {
        pairing.cancel.notify_one();
    }
}

/// Cancels, waits for the pairing thread, and releases the handle.
///
/// # Safety
/// `pairing` is NULL or from [`bit_jit_pair_start`], freed once.
#[no_mangle]
pub unsafe extern "C" fn bit_jit_pair_free(pairing: *mut BitJitPairing) {
    if pairing.is_null() {
        return;
    }
    // SAFETY: made by Box::into_raw above.
    let mut pairing = unsafe { Box::from_raw(pairing) };
    pairing.cancel.notify_one();
    if let Some(thread) = pairing.thread.take() {
        // freeing from inside the callback must not wait for itself
        if thread.thread().id() != std::thread::current().id() {
            let _ = thread.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::{engine::general_purpose::STANDARD as B64, Engine as _};
    use chacha20poly1305::{aead::Aead, ChaCha20Poly1305, Key, KeyInit, Nonce};
    use hkdf::Hkdf;
    use idevice::remote_pairing::RpPairingSocketProvider;
    use idevice_srp::{client::SrpClient, groups::G_3072};
    use sha2::Sha512;
    use std::collections::HashMap;
    use std::sync::mpsc::{channel, Receiver, Sender};

    type Events = (serde_json::Value, Option<Vec<u8>>);

    extern "C" fn collect(context: *mut c_void, event: *const c_char, pairing: *const u8, len: usize) {
        // SAFETY: `context` is the Sender boxed by `start`, which outlives the pairing.
        let sender = unsafe { &*(context as *const Sender<Events>) };
        let json = serde_json::from_slice(unsafe { CStr::from_ptr(event) }.to_bytes()).unwrap();
        let bytes = (!pairing.is_null()).then(|| unsafe { std::slice::from_raw_parts(pairing, len) }.to_vec());
        let _ = sender.send((json, bytes));
    }

    struct Session {
        handle: *mut BitJitPairing,
        events: Receiver<Events>,
        _sender: Box<Sender<Events>>,
    }

    impl Session {
        fn start(config: &str) -> Self {
            let (sender, events) = channel();
            let sender = Box::new(sender);
            let config = CString::new(config).unwrap();
            let handle = unsafe {
                bit_jit_pair_start(config.as_ptr(), Some(collect), &*sender as *const Sender<Events> as *mut c_void)
            };
            assert!(!handle.is_null());
            Self { handle, events, _sender: sender }
        }

        fn next(&self) -> Events {
            self.events.recv_timeout(Duration::from_secs(20)).expect("an event")
        }

        fn state(&self, state: &str) -> Events {
            let event = self.next();
            assert_eq!(event.0["state"], state, "{}", event.0);
            event
        }
    }

    impl Drop for Session {
        fn drop(&mut self) {
            unsafe { bit_jit_pair_free(self.handle) }
        }
    }

    // The device's side of pairing, written out: idevice's own initiator leaves out
    // `remotepairing_udid`, which a real device sends and the host requires.

    const METHOD: u8 = 0x00;
    const IDENTIFIER: u8 = 0x01;
    const SALT: u8 = 0x02;
    const PUBLIC_KEY: u8 = 0x03;
    const PROOF: u8 = 0x04;
    const ENCRYPTED: u8 = 0x05;
    const STATE: u8 = 0x06;
    const ERROR: u8 = 0x07;
    const INFO: u8 = 0x11;

    fn tlv(entries: &[(u8, &[u8])]) -> Vec<u8> {
        let mut out = Vec::new();
        for (kind, data) in entries {
            for chunk in data.chunks(255) {
                out.push(*kind);
                out.push(chunk.len() as u8);
                out.extend_from_slice(chunk);
            }
        }
        out
    }

    /// The values by type, fragments joined.
    fn untlv(mut data: &[u8]) -> HashMap<u8, Vec<u8>> {
        let mut out: HashMap<u8, Vec<u8>> = HashMap::new();
        while data.len() >= 2 {
            let (kind, len) = (data[0], data[1] as usize);
            out.entry(kind).or_default().extend_from_slice(&data[2..2 + len]);
            data = &data[2 + len..];
        }
        out
    }

    /// OPACK for a small dictionary of strings and data.
    fn opack(entries: &[(&str, Result<&str, &[u8]>)]) -> Vec<u8> {
        fn bytes(out: &mut Vec<u8>, short: u8, long: u8, data: &[u8]) {
            if data.len() <= 0x20 {
                out.push(short + data.len() as u8);
            } else {
                out.push(long);
                out.push(data.len() as u8);
            }
            out.extend_from_slice(data);
        }
        let mut out = vec![0xE0 + entries.len() as u8];
        for (key, value) in entries {
            bytes(&mut out, 0x40, 0x61, key.as_bytes());
            match value {
                Ok(text) => bytes(&mut out, 0x40, 0x61, text.as_bytes()),
                Err(data) => bytes(&mut out, 0x70, 0x91, data),
            }
        }
        out
    }

    async fn send(socket: &mut RpPairingSocket<TcpStream>, seq: usize, data: Vec<u8>) {
        let message = serde_json::json!({"event": {"_0": {"pairingData": {"_0": {
            "data": B64.encode(data), "kind": "setupManualPairing", "startNewSession": false }}}}});
        socket.send_plain(message, seq).await.unwrap();
    }

    async fn receive(socket: &mut RpPairingSocket<TcpStream>) -> HashMap<u8, Vec<u8>> {
        let value = socket.recv_plain().await.unwrap();
        let data = ["event", "_0", "pairingData", "_0", "data"]
            .iter()
            .fold(Some(&value), |v, key| v?.as_dictionary()?.get(key))
            .and_then(|v| v.as_string())
            .expect("pairing data");
        untlv(&B64.decode(data).unwrap())
    }

    fn derive(secret: &[u8], salt: &str, info: &str) -> [u8; 32] {
        let mut key = [0u8; 32];
        Hkdf::<Sha512>::new(Some(salt.as_bytes()), secret).expand(info.as_bytes(), &mut key).unwrap();
        key
    }

    /// Connects as the device and pairs with `pin`. Returns the host's identifier.
    fn device(port: u16, pin: impl FnOnce() -> String + Send + 'static) -> std::thread::JoinHandle<Result<String, String>> {
        std::thread::spawn(move || {
            let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
            runtime.block_on(async {
                let stream = TcpStream::connect((Ipv4Addr::LOCALHOST, port)).await.unwrap();
                let mut socket = RpPairingSocket::new(stream);
                let hello = serde_json::json!({"request": {"_0": {"handshake": {"_0": {
                    "hostOptions": {"attemptPairVerify": false}, "wireProtocolVersion": 26 }}}}});
                socket.send_plain(hello, 0).await.unwrap();
                socket.recv_plain().await.unwrap();

                send(&mut socket, 1, tlv(&[(METHOD, &[0]), (STATE, &[1])])).await;
                let m2 = receive(&mut socket).await;
                let pin = pin();
                let private = [7u8; 32];
                let client = SrpClient::<Sha512>::new(&G_3072);
                let public = client.compute_public_ephemeral(&private);
                let verifier = client
                    .process_reply(&private, b"Pair-Setup", pin.as_bytes(), &m2[&SALT], &m2[&PUBLIC_KEY], false)
                    .map_err(|e| format!("{e:?}"))?;
                send(&mut socket, 2, tlv(&[(STATE, &[3]), (PUBLIC_KEY, &public), (PROOF, verifier.proof())])).await;
                let m4 = receive(&mut socket).await;
                if m4.contains_key(&ERROR) {
                    return Err("the host refused the code".into());
                }
                verifier.verify_server(&m4[&PROOF]).map_err(|e| format!("{e:?}"))?;

                let key = derive(verifier.key(), "Pair-Setup-Encrypt-Salt", "Pair-Setup-Encrypt-Info");
                let cipher = ChaCha20Poly1305::new(Key::from_slice(&key));
                let info = opack(&[
                    ("accountID", Ok("device-account")),
                    ("altIRK", Err(&[9u8; 16])),
                    ("model", Ok("iPhone99,1")),
                    ("name", Ok("Test iPhone")),
                    ("remotepairing_udid", Ok("00008999-000000000000001E")),
                ]);
                let sealed = cipher
                    .encrypt(Nonce::from_slice(b"\0\0\0\0PS-Msg05"), tlv(&[(INFO, &info)]).as_slice())
                    .unwrap();
                send(&mut socket, 3, tlv(&[(ENCRYPTED, &sealed), (STATE, &[5])])).await;
                let m6 = receive(&mut socket).await;
                let open = cipher
                    .decrypt(Nonce::from_slice(b"\0\0\0\0PS-Msg06"), m6[&ENCRYPTED].as_slice())
                    .map_err(|e| e.to_string())?;
                Ok(String::from_utf8(untlv(&open)[&IDENTIFIER].clone()).unwrap())
            })
        })
    }

    fn port_of(event: &Events) -> u16 {
        event.0["port"].as_u64().unwrap() as u16
    }

    #[test]
    fn pairs_and_returns_a_pairing_file() {
        let session = Session::start(r#"{"name":"Test Host","advertise":false}"#);
        let waiting = session.state("waiting");
        assert_eq!(waiting.0["service_type"], SERVICE_TYPE);
        assert_eq!(waiting.0["txt"]["name"], "Test Host");
        assert_eq!(waiting.0["txt"]["identifier"], waiting.0["instance"]);
        let device = device(port_of(&waiting), || "000000".into());
        session.state("connected");
        let pin = session.state("pin");
        assert_eq!((pin.0["pin"].as_str(), pin.0["pinless"].as_bool()), (Some("000000"), Some(true)));
        let (paired, bytes) = session.state("paired");
        assert_eq!(device.join().unwrap().as_deref().ok(), waiting.0["instance"].as_str());
        assert_eq!((paired["peer_name"].as_str(), paired["peer_model"].as_str()), (Some("Test iPhone"), Some("iPhone99,1")));
        let file = RpPairingFile::from_bytes(&bytes.expect("the pairing file")).unwrap();
        assert_eq!(Some(file.identifier()), waiting.0["instance"].as_str());
        // the device's key, so that its own announcements can be recognised
        assert_eq!(file.alt_irk(), Some(&[9u8; 16][..]));
    }

    #[test]
    fn a_wrong_code_can_be_tried_again() {
        let session = Session::start(r#"{"advertise":false,"pinless":false}"#);
        let port = port_of(&session.state("waiting"));

        let (sender, code) = channel::<String>();
        let first = device(port, move || {
            let right: String = code.recv().unwrap();
            if right == "000000" { "000001".into() } else { "000000".into() }
        });
        session.state("connected");
        let pin = session.state("pin").0["pin"].as_str().unwrap().to_string();
        sender.send(pin).unwrap();
        assert_eq!(session.state("retry").0["message"], "That code didn't match. Tap Pair again.");
        assert!(first.join().unwrap().is_err());

        let (sender, code) = channel::<String>();
        let second = device(port, move || code.recv().unwrap());
        session.state("connected");
        sender.send(session.state("pin").0["pin"].as_str().unwrap().to_string()).unwrap();
        session.state("paired");
        assert!(second.join().unwrap().is_ok());
    }

    #[test]
    fn cancel_and_timeout_end_once() {
        let session = Session::start(r#"{"advertise":false}"#);
        session.state("waiting");
        unsafe {
            bit_jit_pair_cancel(session.handle);
            bit_jit_pair_cancel(session.handle);
        }
        session.state("cancelled");
        assert!(session.events.recv_timeout(Duration::from_millis(300)).is_err());

        let session = Session::start(r#"{"advertise":false,"timeout_secs":1}"#);
        session.state("waiting");
        session.state("failed");
    }

    #[test]
    fn identities_are_new_each_time() {
        assert_ne!(fresh_identity("a").identifier, fresh_identity("a").identifier);
    }

    #[test]
    fn only_this_device_is_accepted() {
        let local: SocketAddr = "192.0.2.10:1".parse().unwrap();
        assert!(is_this_device("127.0.0.1:5".parse().unwrap(), local));
        assert!(is_this_device("192.0.2.10:5".parse().unwrap(), local));
        assert!(is_this_device("[::ffff:192.0.2.10]:5".parse().unwrap(), local));
        // TEST-NET addresses belong to no interface here
        assert!(!is_this_device("198.51.100.7:5".parse().unwrap(), local));
    }

    /// Announces for real, on the local network; run by hand with `cargo test -- --ignored`.
    #[test]
    #[ignore]
    fn announces_over_bonjour() {
        let session = Session::start(r#"{"name":"JITKit test","timeout_secs":8}"#);
        let waiting = session.state("waiting");
        println!("announced {} on port {}", waiting.0["instance"], waiting.0["port"]);
        session.state("failed");
    }
}

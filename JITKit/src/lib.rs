//! Blockintouch's built-in JIT enabler, over jkcoxson/idevice (MIT).
//!
//! The iPad talks to itself through a loopback VPN (LocalDevVPN, 10.7.0.1): this opens a tunnel
//! to its own RemoteXPC (RPPairing file, iOS 17.4+, or a lockdown pairing file through
//! CoreDeviceProxy), mounts the Developer Disk Image when the debug service is missing, then asks
//! debugserver to attach to Blockintouch and detach. The attach marks the process CS_DEBUGGED,
//! which lets it map writable and executable memory on chips without TXM. On chips with TXM a
//! debugger has to stay attached and answer the target (serve.rs, "stay_attached"), which only
//! another process can do. pair.rs makes the pairing file on the device (iOS 27 and later).
//! include/bit_jit.h documents the C API.
//!
//! Attaching stops every thread of this process, including the one talking to debugserver, so the
//! detach is sent in the same write as the attach: debugserver reads both, attaches, then
//! detaches, and the process runs again. `QSetDetachOnError` makes debugserver detach if the
//! connection drops instead.
//!
//! No tracing subscriber is installed: idevice's debug logs can print the pairing file.

mod advertise;
mod pair;
mod serve;

use std::ffi::{c_char, c_void, CStr, CString};
use std::net::{IpAddr, SocketAddr};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::time::Duration;

use idevice::core_device_proxy::CoreDeviceProxy;
use idevice::cryptexd::Cryptex1Assets;
use idevice::debug_proxy::DebugProxyClient;
use idevice::heartbeat::HeartbeatClient;
use idevice::lockdown::LockdownClient;
use idevice::mobile_image_mounter::ImageMounter;
use idevice::pairing_file::PairingFile;
use idevice::provider::TcpProvider;
use idevice::remote_pairing::{RemotePairingClient, RpPairingFile, RpPairingSocket};
use idevice::rsd::RsdHandshake;
use idevice::tcp::handle::AdapterHandle;
use idevice::{IdeviceService, ReadWrite, RsdService};
use serde::{Deserialize, Serialize};

const DEBUG_PROXY: &str = "com.apple.internal.dt.remote.debugproxy";

/// Log callback: level 0 debug, 1 info, 2 error, 3 attached (a "stay_attached" run is serving).
/// Called on a JITKit thread.
pub type BitJitLog = extern "C" fn(context: *mut c_void, level: i32, message: *const c_char);

#[derive(Deserialize)]
struct Config {
    /// The device as seen through the loopback VPN.
    host: String,
    /// RemotePairing port (RPPairing files). Lockdown files use 62078.
    #[serde(default = "default_rp_port")]
    rp_port: u16,
    /// Process to attach to; 0 only checks the connection and the debug service.
    #[serde(default)]
    pid: u32,
    /// Unpacked Developer Disk Image, used when the debug service is missing.
    #[serde(default)]
    ddi_dir: Option<String>,
    /// iOS 26.4+ installs the DDI as a cryptex; earlier versions mount the personalized image.
    #[serde(default)]
    ddi_cryptex: bool,
    #[serde(default = "default_timeout")]
    timeout_secs: u64,
    #[serde(default = "default_label")]
    label: String,
    /// Keep the debugger attached and answer the target's BRK requests (TXM devices).
    #[serde(default)]
    stay_attached: bool,
}

fn default_rp_port() -> u16 {
    49152
}
fn default_timeout() -> u64 {
    12
}
fn default_label() -> String {
    "JITKit".into()
}

#[derive(Serialize, Default)]
struct Outcome {
    ok: bool,
    /// pairing, connect, pair, tunnel, ddi, needs_ddi, debug, attach, serve, done
    stage: String,
    message: String,
    /// "rppairing" or "lockdown"
    mode: String,
    debug_service: bool,
    mounted_ddi: bool,
    attach_reply: Option<String>,
    /// "detached", "exited" or "lost" after a "stay_attached" run
    ended: Option<String>,
    breakpoints: u64,
}

struct Fail {
    stage: &'static str,
    message: String,
}

fn fail(stage: &'static str, message: impl std::fmt::Display) -> Fail {
    Fail { stage, message: message.to_string() }
}

struct Logger {
    callback: Option<BitJitLog>,
    context: usize,
}

impl Logger {
    fn log(&self, level: i32, message: &str) {
        if let (Some(callback), Ok(text)) = (self.callback, CString::new(message)) {
            callback(self.context as *mut c_void, level, text.as_ptr());
        }
    }
    fn info(&self, message: &str) {
        self.log(1, message)
    }
}

enum Pairing {
    Remote(RpPairingFile),
    Lockdown(PairingFile),
}

fn parse_pairing(bytes: &[u8]) -> Result<Pairing, Fail> {
    let dict: plist::Dictionary =
        plist::from_bytes(bytes).map_err(|_| fail("pairing", "The pairing file isn't a property list."))?;
    if dict.contains_key("public_key") && dict.contains_key("private_key") && dict.contains_key("identifier") {
        return RpPairingFile::from_bytes(bytes)
            .map(Pairing::Remote)
            .map_err(|_| fail("pairing", "The remote pairing file is damaged."));
    }
    if dict.contains_key("HostID") || dict.contains_key("DeviceCertificate") {
        return PairingFile::from_bytes(bytes)
            .map(Pairing::Lockdown)
            .map_err(|_| fail("pairing", "The pairing file is damaged."));
    }
    Err(fail("pairing", "This isn't a pairing file."))
}

async fn within<T, E: std::fmt::Display>(
    secs: u64,
    stage: &'static str,
    what: &str,
    future: impl std::future::Future<Output = Result<T, E>>,
) -> Result<T, Fail> {
    match tokio::time::timeout(Duration::from_secs(secs), future).await {
        Ok(Ok(value)) => Ok(value),
        Ok(Err(e)) => Err(fail(stage, format!("{what}: {e}"))),
        Err(_) => Err(fail(stage, format!("{what}: timed out"))),
    }
}

/// A software TCP stack over the device's tunnel, and the device's RSD port inside it.
async fn open_tunnel(cfg: &Config, addr: IpAddr, pairing: &mut Pairing, log: &Logger) -> Result<(AdapterHandle, u16), Fail> {
    let t = cfg.timeout_secs;
    match pairing {
        Pairing::Remote(file) => {
            let target = SocketAddr::new(addr, cfg.rp_port);
            log.info(&format!("Connecting to RemotePairing at {target}"));
            let stream = within(t, "connect", "Connect", tokio::net::TcpStream::connect(target)).await?;
            let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), &cfg.label);
            // An existing pairing only verifies; a PIN is never asked for here.
            within(t, "pair", "Pair verify", client.connect(file, || async { String::from("000000") })).await?;
            let port = within(t, "tunnel", "Tunnel listener", client.create_tcp_listener()).await?;
            let tunnel_addr = SocketAddr::new(addr, port);
            let tunnel_stream = within(t, "tunnel", "Tunnel connect", tokio::net::TcpStream::connect(tunnel_addr)).await?;
            let tunnel = within(
                t,
                "tunnel",
                "Tunnel TLS",
                idevice::remote_pairing::connect_tls_psk_tunnel_native(tunnel_stream, client.encryption_key()),
            )
            .await?;
            let client_ip: IpAddr = tunnel.info.client_address.parse().map_err(|e| fail("tunnel", format!("{e}")))?;
            let server_ip: IpAddr = tunnel.info.server_address.parse().map_err(|e| fail("tunnel", format!("{e}")))?;
            let mtu = tunnel.info.mtu as usize;
            let rsd_port = tunnel.info.server_rsd_port;
            let raw = tunnel.into_inner();
            let mut adapter = idevice::tcp::adapter::Adapter::new(Box::new(raw), client_ip, server_ip);
            adapter.set_mss(mtu.min(8192) - 60);
            Ok((adapter.to_async_handle(), rsd_port))
        }
        Pairing::Lockdown(file) => {
            log.info(&format!("Connecting to lockdown at {addr}:62078"));
            let provider = TcpProvider {
                addr,
                scope_id: None,
                pairing_file: file.clone(),
                label: cfg.label.clone(),
            };
            let proxy = match tokio::time::timeout(Duration::from_secs(t), CoreDeviceProxy::connect(&provider)).await {
                Ok(Ok(proxy)) => proxy,
                Ok(Err(e)) => {
                    let text = e.to_string();
                    let stage = if text.contains("onnection refused") || text.contains("unreachable") || text.contains("os error") {
                        "connect"
                    } else {
                        "pair"
                    };
                    return Err(fail(stage, format!("CoreDeviceProxy: {text}")));
                }
                Err(_) => return Err(fail("connect", "CoreDeviceProxy: timed out")),
            };
            let rsd_port = proxy.tunnel_info().server_rsd_port;
            let adapter = proxy.create_software_tunnel().map_err(|e| fail("tunnel", e))?;
            Ok((adapter.to_async_handle(), rsd_port))
        }
    }
}

async fn handshake(adapter: &mut AdapterHandle, rsd_port: u16, secs: u64) -> Result<RsdHandshake, Fail> {
    let stream = within(secs, "tunnel", "RSD connect", adapter.connect(rsd_port)).await?;
    within(secs, "tunnel", "RSD handshake", RsdHandshake::new(stream)).await
}

async fn mount_ddi(cfg: &Config, dir: &str, adapter: &mut AdapterHandle, hs: &mut RsdHandshake, log: &Logger) -> Result<(), Fail> {
    let long = cfg.timeout_secs.max(10) * 10;
    if cfg.ddi_cryptex {
        log.info("Installing the Developer Disk Image (cryptex)");
        let assets = Cryptex1Assets::load(dir).await.map_err(|e| fail("ddi", format!("DDI files: {e}")))?;
        within(long, "ddi", "Cryptex install", idevice::cryptexd::install_ddi(adapter, hs, &assets)).await?;
    } else {
        log.info("Mounting the personalized Developer Disk Image");
        let read = |name: &str| std::fs::read(std::path::Path::new(dir).join(name)).map_err(|e| fail("ddi", format!("{name}: {e}")));
        let image = read("Image.dmg")?;
        let trust_cache = read("Image.dmg.trustcache")?;
        let manifest = read("BuildManifest.plist")?;
        let mut lockdown = within(cfg.timeout_secs, "ddi", "Lockdown", LockdownClient::connect_rsd(adapter, hs)).await?;
        let chip = within(cfg.timeout_secs, "ddi", "UniqueChipID", lockdown.get_value(Some("UniqueChipID"), None))
            .await?
            .as_unsigned_integer()
            .ok_or_else(|| fail("ddi", "UniqueChipID missing"))?;
        let mut mounter = within(cfg.timeout_secs, "ddi", "Image mounter", ImageMounter::connect_rsd(adapter, hs)).await?;
        within(
            long,
            "ddi",
            "Mount",
            mounter.mount_personalized_rsd(adapter, hs, image, trust_cache, &manifest, None, chip),
        )
        .await?;
    }
    Ok(())
}

fn packet(body: &str) -> String {
    let sum = body.bytes().fold(0u8, |a, b| a.wrapping_add(b));
    format!("${body}#{sum:02x}")
}

async fn prepare_session(cfg: &Config, dp: &mut DebugProxyClient<Box<dyn ReadWrite>>) -> Result<(), Fail> {
    let t = cfg.timeout_secs;
    // Unsupported replies are fine for both.
    let _ = within(t, "debug", "QSetDetachOnError", dp.send_command("QSetDetachOnError:1".into())).await;
    let noack = within(t, "debug", "QStartNoAckMode", dp.send_command("QStartNoAckMode".into())).await?;
    if noack.as_deref() == Some("OK") {
        dp.set_ack_mode(false);
    }
    Ok(())
}

async fn attach_and_detach(cfg: &Config, dp: &mut DebugProxyClient<Box<dyn ReadWrite>>, log: &Logger) -> Result<String, Fail> {
    let t = cfg.timeout_secs;
    prepare_session(cfg, dp).await?;
    log.info(&format!("Attaching to process {}, then detaching", cfg.pid));
    let both = packet(&format!("vAttach;{:x}", cfg.pid)) + &packet("D");
    within(t, "attach", "Send", dp.send_raw(both.as_bytes())).await?;

    // Stop reply (T/S), an error (E), or console output (O) first.
    let mut attach = String::new();
    for _ in 0..8 {
        let reply = within(t + 20, "attach", "Attach reply", dp.read_response()).await?.unwrap_or_default();
        if reply.starts_with('O') && reply.len() > 1 && !reply.starts_with("OK") {
            continue;
        }
        attach = reply;
        break;
    }
    if attach.starts_with('E') || attach.is_empty() {
        return Err(fail("attach", format!("debugserver refused the attach ({})", if attach.is_empty() { "no reply" } else { &attach })));
    }
    let detach = within(t, "attach", "Detach reply", dp.read_response()).await?.unwrap_or_default();
    log.info(&format!("Attach reply {}, detach reply {}", attach.chars().take(3).collect::<String>(), detach));
    Ok(attach.chars().take(3).collect())
}

/// iOS closes a device's connections when nothing answers its heartbeat; a long debug session
/// keeps one going, as StikDebug does. Failing to start it is not fatal.
async fn heartbeat(cfg: &Config, adapter: &mut AdapterHandle, hs: &mut RsdHandshake, log: &Logger) -> Option<tokio::task::JoinHandle<()>> {
    let connect = within(cfg.timeout_secs, "debug", "Heartbeat", HeartbeatClient::connect_rsd(adapter, hs)).await;
    let mut client = match connect {
        Ok(client) => client,
        Err(f) => {
            log.log(0, &f.message);
            return None;
        }
    };
    Some(tokio::spawn(async move {
        let mut interval = 15;
        while let Ok(next) = client.get_marco(interval).await {
            interval = next + 5;
            if client.send_polo().await.is_err() {
                break;
            }
        }
    }))
}

/// Attaches and stays, answering the target until it detaches or exits.
async fn attach_and_serve(
    cfg: &Config,
    dp: &mut DebugProxyClient<Box<dyn ReadWrite>>,
    log: &Logger,
) -> Result<(String, serve::Served), Fail> {
    let t = cfg.timeout_secs;
    prepare_session(cfg, dp).await?;
    log.info(&format!("Attaching to process {} and staying attached", cfg.pid));
    let attach = within(t + 20, "attach", "Attach", dp.send_command(format!("vAttach;{:x}", cfg.pid).into()))
        .await?
        .unwrap_or_default();
    if !(attach.starts_with('T') || attach.starts_with('S')) {
        return Err(fail("attach", format!("debugserver refused the attach ({})", if attach.is_empty() { "no reply" } else { &attach })));
    }
    let mut attached = || log.log(3, "attached");
    let served = serve::serve(dp, t, log, &mut attached).await?;
    log.info(&format!("The target {} after {} requests", served.ended, served.breakpoints));
    Ok((attach.chars().take(3).collect(), served))
}

async fn run(cfg: Config, pairing_bytes: &[u8], log: &Logger) -> Result<Outcome, (Outcome, Fail)> {
    let mut outcome = Outcome::default();
    let addr: IpAddr = match cfg.host.parse() {
        Ok(a) => a,
        Err(_) => return Err((outcome, fail("connect", "Bad device address"))),
    };
    let mut pairing = match parse_pairing(pairing_bytes) {
        Ok(p) => p,
        Err(f) => return Err((outcome, f)),
    };
    outcome.mode = match pairing {
        Pairing::Remote(_) => "rppairing",
        Pairing::Lockdown(_) => "lockdown",
    }
    .into();

    let (mut adapter, rsd_port) = match open_tunnel(&cfg, addr, &mut pairing, log).await {
        Ok(v) => v,
        Err(f) => return Err((outcome, f)),
    };
    let mut hs = match handshake(&mut adapter, rsd_port, cfg.timeout_secs).await {
        Ok(h) => h,
        Err(f) => return Err((outcome, f)),
    };
    outcome.debug_service = hs.services.contains_key(DEBUG_PROXY);
    log.info(&format!("Tunnel up ({}), {} services, debug service: {}", outcome.mode, hs.services.len(), outcome.debug_service));

    if !outcome.debug_service {
        let Some(dir) = cfg.ddi_dir.clone() else {
            return Err((outcome, fail("needs_ddi", "The Developer Disk Image isn't mounted.")));
        };
        if let Err(f) = mount_ddi(&cfg, &dir, &mut adapter, &mut hs, log).await {
            return Err((outcome, f));
        }
        outcome.mounted_ddi = true;
        // The service list is read again, through a new tunnel if this one doesn't show it.
        tokio::time::sleep(Duration::from_millis(800)).await;
        hs = match handshake(&mut adapter, rsd_port, cfg.timeout_secs).await {
            Ok(h) => h,
            Err(f) => return Err((outcome, f)),
        };
        if !hs.services.contains_key(DEBUG_PROXY) {
            drop(hs);
            drop(adapter);
            tokio::time::sleep(Duration::from_secs(1)).await;
            let fresh = match open_tunnel(&cfg, addr, &mut pairing, log).await {
                Ok(v) => v,
                Err(f) => return Err((outcome, f)),
            };
            adapter = fresh.0;
            hs = match handshake(&mut adapter, fresh.1, cfg.timeout_secs).await {
                Ok(h) => h,
                Err(f) => return Err((outcome, f)),
            };
        }
        outcome.debug_service = hs.services.contains_key(DEBUG_PROXY);
        if !outcome.debug_service {
            return Err((outcome, fail("ddi", "The disk image was mounted but the debug service didn't appear.")));
        }
    }

    if cfg.stay_attached && cfg.pid == std::process::id() {
        return Err((outcome, fail("serve", "A process can't stay attached to itself.")));
    }
    if cfg.pid == 0 {
        outcome.ok = true;
        outcome.stage = "done".into();
        outcome.message = "Connected. The debug service is ready.".into();
        return Ok(outcome);
    }

    let beat = if cfg.stay_attached { heartbeat(&cfg, &mut adapter, &mut hs, log).await } else { None };
    let mut dp: DebugProxyClient<Box<dyn ReadWrite>> =
        match within(cfg.timeout_secs, "debug", "Debug service", DebugProxyClient::connect_rsd(&mut adapter, &mut hs)).await {
            Ok(d) => d,
            Err(f) => return Err((outcome, f)),
        };
    if cfg.stay_attached {
        let served = attach_and_serve(&cfg, &mut dp, log).await;
        if let Some(beat) = beat {
            beat.abort();
        }
        return match served {
            Ok((reply, served)) => {
                outcome.ok = true;
                outcome.stage = "done".into();
                outcome.message = format!("The target {}.", served.ended);
                outcome.attach_reply = Some(reply);
                outcome.ended = Some(served.ended.into());
                outcome.breakpoints = served.breakpoints;
                Ok(outcome)
            }
            Err(f) => {
                if f.stage == "serve" {
                    outcome.ended = Some("lost".into());
                }
                Err((outcome, f))
            }
        };
    }
    match attach_and_detach(&cfg, &mut dp, log).await {
        Ok(reply) => {
            outcome.ok = true;
            outcome.stage = "done".into();
            outcome.message = "Attached and detached.".into();
            outcome.attach_reply = Some(reply);
            Ok(outcome)
        }
        Err(f) => Err((outcome, f)),
    }
}

fn to_c(outcome: &Outcome) -> *mut c_char {
    let text = serde_json::to_string(outcome).unwrap_or_else(|_| "{\"ok\":false,\"stage\":\"internal\",\"message\":\"\"}".into());
    CString::new(text).map(CString::into_raw).unwrap_or(std::ptr::null_mut())
}

/// The C API's version.
#[no_mangle]
pub extern "C" fn bit_jit_version() -> u32 {
    2
}

/// Runs the whole flow on the calling thread (it blocks; never call it on the main thread).
/// `config` is JSON (see `Config`); `pairing` is the pairing file's bytes, read and never logged.
/// Returns a JSON `Outcome` to free with [`bit_jit_free`].
///
/// # Safety
/// `config` is a valid NUL-terminated string; `pairing` points to `pairing_len` bytes.
#[no_mangle]
pub unsafe extern "C" fn bit_jit_run(
    config: *const c_char,
    pairing: *const u8,
    pairing_len: usize,
    log: Option<BitJitLog>,
    context: *mut c_void,
) -> *mut c_char {
    let logger = Logger { callback: log, context: context as usize };
    let failed = |stage: &str, message: String| {
        to_c(&Outcome { stage: stage.into(), message, ..Default::default() })
    };
    if config.is_null() || pairing.is_null() || pairing_len == 0 {
        return failed("pairing", "No pairing file.".into());
    }
    // SAFETY: checked above; the caller keeps both alive for the call.
    let config = unsafe { CStr::from_ptr(config) }.to_string_lossy().into_owned();
    let bytes = unsafe { std::slice::from_raw_parts(pairing, pairing_len) }.to_vec();
    let cfg: Config = match serde_json::from_str(&config) {
        Ok(c) => c,
        Err(e) => return failed("internal", format!("Bad settings: {e}")),
    };
    let result = catch_unwind(AssertUnwindSafe(|| {
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .map_err(|e| e.to_string())?;
        let out = runtime.block_on(run(cfg, &bytes, &logger));
        runtime.shutdown_timeout(Duration::from_secs(2));
        Ok::<_, String>(out)
    }));
    match result {
        Ok(Ok(Ok(outcome))) => to_c(&outcome),
        Ok(Ok(Err((mut outcome, f)))) => {
            logger.log(2, &format!("{}: {}", f.stage, f.message));
            outcome.ok = false;
            outcome.stage = f.stage.into();
            outcome.message = f.message;
            to_c(&outcome)
        }
        Ok(Err(e)) => failed("internal", e),
        Err(_) => failed("internal", "The JIT enabler crashed.".into()),
    }
}

/// Frees a string from [`bit_jit_run`].
///
/// # Safety
/// `text` came from this library and is freed once.
#[no_mangle]
pub unsafe extern "C" fn bit_jit_free(text: *mut c_char) {
    if !text.is_null() {
        // SAFETY: made by CString::into_raw above.
        drop(unsafe { CString::from_raw(text) });
    }
}

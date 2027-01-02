//! Staying attached, for devices with TXM: the target asks its debugger for executable memory
//! with `brk #0xf00d`, and the debugger has to answer while it runs. This speaks the protocol of
//! StikDebug's universal.js (AGPL-3.0, github.com/StikDebug/StikDebug), without its script
//! loading.
//!
//! The caller must be a different process from the target: every stop freezes all of the
//! target's threads, including one that would answer it.

use idevice::debug_proxy::DebugProxyClient;
use idevice::ReadWrite;

use crate::{fail, packet, within, Fail, Logger};

/// iOS page size.
const PAGE: u64 = 16_384;
/// Page writes sent before their replies are read.
const BATCH: u64 = 128;
/// Largest region prepared for one request.
const MAX_REGION: u64 = 1 << 31;
/// Addresses and arguments are read as 40-bit values, as universal.js does.
const VALUE_MASK: u64 = (1 << 40) - 1;
/// The same signal at the same place this many times in a row: let go, so the target can crash.
const MAX_REPEATS: u32 = 16;

const BRK_UNIVERSAL: u32 = 0xf00d;
const BRK_LEGACY: u32 = 0x69;
const BRK_NEW_SCRIPT: u32 = 0x68;

pub struct Served {
    /// "detached" or "exited"
    pub ended: &'static str,
    pub breakpoints: u64,
}

#[derive(Debug, Default, PartialEq)]
struct Stop {
    signal: String,
    thread: Option<String>,
    x0: Option<u64>,
    x1: Option<u64>,
    x16: Option<u64>,
    pc: Option<u64>,
}

fn le_value(hex: &str) -> Option<u64> {
    if hex.len() != 16 || !hex.is_ascii() {
        return None;
    }
    let mut bytes = [0u8; 8];
    for (i, byte) in bytes.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&hex[i * 2..i * 2 + 2], 16).ok()?;
    }
    Some(u64::from_le_bytes(bytes) & VALUE_MASK)
}

fn le_hex(value: u64) -> String {
    value.to_le_bytes().iter().map(|b| format!("{b:02x}")).collect()
}

/// A `T05thread:1a2b;00:…;20:…;` stop reply.
fn parse_stop(reply: &str) -> Option<Stop> {
    let body = reply.strip_prefix('T')?;
    let mut stop = Stop { signal: body.get(..2)?.to_string(), ..Default::default() };
    for field in body.get(2..)?.split(';') {
        let Some((key, value)) = field.split_once(':') else { continue };
        match key {
            "thread" => stop.thread = Some(value.to_string()),
            "00" => stop.x0 = le_value(value),
            "01" => stop.x1 = le_value(value),
            "10" => stop.x16 = le_value(value),
            "20" => stop.pc = le_value(value),
            _ => {}
        }
    }
    Some(stop)
}

/// The immediate of the `brk` instruction in a 4-byte memory read, or None if it isn't one.
fn brk_immediate(hex: &str) -> Option<u32> {
    if hex.len() != 8 || !hex.is_ascii() {
        return None;
    }
    let instruction = u32::from_str_radix(hex, 16).ok()?.swap_bytes();
    (instruction & 0xFFE0_001F == 0xD420_0000).then_some((instruction >> 5) & 0xFFFF)
}

async fn command<R: ReadWrite>(dp: &mut DebugProxyClient<R>, secs: u64, text: &str) -> Result<String, Fail> {
    Ok(within(secs, "serve", "Debugger command", dp.send_command(text.into())).await?.unwrap_or_default())
}

/// Resumes the target and waits, without a time limit, for its next stop.
async fn resume<R: ReadWrite>(
    dp: &mut DebugProxyClient<R>,
    secs: u64,
    text: &str,
    on_running: &mut Option<&mut (dyn FnMut() + Send)>,
) -> Result<String, Fail> {
    within(secs, "serve", "Send", dp.send_raw(packet(text).as_bytes())).await?;
    if let Some(running) = on_running.take() {
        running();
    }
    loop {
        let reply = dp
            .read_response()
            .await
            .map_err(|e| fail("serve", format!("Connection lost: {e}")))?
            .ok_or_else(|| fail("serve", "Connection lost"))?;
        // console output from the target
        if reply.starts_with('O') && reply != "OK" {
            continue;
        }
        return Ok(reply);
    }
}

/// Makes a region executable for the target: debugserver writes one byte into every page.
/// Returns the region's address, allocating one when `address` is 0.
async fn prepare<R: ReadWrite>(dp: &mut DebugProxyClient<R>, secs: u64, address: u64, size: u64) -> Result<u64, Fail> {
    if size == 0 || size > MAX_REGION {
        return Err(fail("serve", format!("Refused a region of {size} bytes")));
    }
    let address = if address != 0 {
        address
    } else {
        let reply = command(dp, secs, &format!("_M{size:x},rx")).await?;
        // "Exx" is an error; any other reply is the address in hex
        if reply.starts_with('E') {
            return Err(fail("serve", format!("Allocation failed ({reply})")));
        }
        u64::from_str_radix(&reply, 16).map_err(|_| fail("serve", "Allocation failed"))?
    };
    let pages = size.div_ceil(PAGE);
    let mut next = 0;
    while next < pages {
        let count = BATCH.min(pages - next);
        let writes: String = (next..next + count).map(|i| packet(&format!("M{:x},1:69", address + i * PAGE))).collect();
        within(secs, "serve", "Send", dp.send_raw(writes.as_bytes())).await?;
        let mut refused = None;
        // every reply is read, so that the next command gets its own
        for _ in 0..count {
            let reply = within(secs, "serve", "Write reply", dp.read_response()).await?.unwrap_or_default();
            if reply != "OK" {
                refused = Some(reply);
            }
        }
        if let Some(reply) = refused {
            return Err(fail("serve", format!("A page couldn't be written ({reply})")));
        }
        next += count;
    }
    Ok(address)
}

async fn set_register<R: ReadWrite>(dp: &mut DebugProxyClient<R>, secs: u64, register: &str, value: u64, thread: &str) -> Result<(), Fail> {
    let reply = command(dp, secs, &format!("P{register}={};thread:{thread};", le_hex(value))).await?;
    if reply != "OK" {
        return Err(fail("serve", format!("A register couldn't be set ({reply})")));
    }
    Ok(())
}

async fn detach<R: ReadWrite>(dp: &mut DebugProxyClient<R>, secs: u64) -> Result<(), Fail> {
    let reply = command(dp, secs, "D").await?;
    if reply != "OK" {
        return Err(fail("serve", format!("Detach failed ({reply})")));
    }
    Ok(())
}

/// Serves an attached, stopped target until it detaches or exits. `running` is called once, when
/// the target runs again.
pub async fn serve<R: ReadWrite>(
    dp: &mut DebugProxyClient<R>,
    secs: u64,
    log: &Logger,
    running: &mut (dyn FnMut() + Send),
) -> Result<Served, Fail> {
    let mut running = Some(running);
    let mut breakpoints = 0u64;
    let mut next = String::from("c");
    let mut last_signal = (String::new(), 0u64);
    let mut repeats = 0u32;
    loop {
        let reply = resume(dp, secs, &next, &mut running).await?;
        next = "c".into();
        if reply.starts_with('W') || reply.starts_with('X') {
            return Ok(Served { ended: "exited", breakpoints });
        }
        let Some(stop) = parse_stop(&reply) else {
            return Err(fail("serve", format!("Unexpected reply from debugserver ({})", reply.chars().take(8).collect::<String>())));
        };
        let (Some(thread), Some(pc)) = (stop.thread.clone(), stop.pc) else {
            log.log(2, "A stop without a thread or program counter was skipped");
            continue;
        };
        let immediate = brk_immediate(&command(dp, secs, &format!("m{pc:x},4")).await?);
        let handled = matches!(immediate, Some(BRK_UNIVERSAL | BRK_LEGACY | BRK_NEW_SCRIPT));
        if !handled {
            // not ours: the target gets its signal. SIGSTOP (0x11) would only stop it again.
            if stop.signal != "00" && stop.signal != "11" {
                let here = (stop.signal.clone(), pc);
                repeats = if here == last_signal { repeats + 1 } else { 0 };
                last_signal = here;
                if repeats >= MAX_REPEATS {
                    log.log(2, "The target keeps stopping on the same signal; detaching");
                    detach(dp, secs).await?;
                    return Ok(Served { ended: "detached", breakpoints });
                }
                next = format!("vCont;S{}:{thread};c", stop.signal);
            }
            continue;
        }
        breakpoints += 1;
        set_register(dp, secs, "20", pc + 4, &thread).await?;
        let (x0, x1, x16) = (stop.x0.unwrap_or(0), stop.x1.unwrap_or(0), stop.x16.unwrap_or(0));
        match (immediate, x16) {
            (Some(BRK_UNIVERSAL), 0) => {
                detach(dp, secs).await?;
                return Ok(Served { ended: "detached", breakpoints });
            }
            (Some(BRK_UNIVERSAL), 1) => {
                if x1 == 0 {
                    continue;
                }
                let address = match prepare(dp, secs, x0, x1).await {
                    Ok(address) => {
                        log.info(&format!("Prepared {} KB of code memory", x1 / 1024));
                        address
                    }
                    Err(f) => {
                        log.log(2, &f.message);
                        0
                    }
                };
                set_register(dp, secs, "0", address, &thread).await?;
            }
            (Some(BRK_LEGACY), _) => {
                log.log(2, "The app uses the legacy brk #0x69 requests, which need StikDebug");
                set_register(dp, secs, "0", 0xE000_0069, &thread).await?;
            }
            _ => log.log(2, "The app asked for a debugger script, which needs StikDebug"),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt, DuplexStream};

    async fn receive(stream: &mut DuplexStream) -> String {
        let mut byte = [0u8; 1];
        stream.read_exact(&mut byte).await.unwrap();
        assert_eq!(byte[0], b'$');
        let mut body = Vec::new();
        loop {
            stream.read_exact(&mut byte).await.unwrap();
            if byte[0] == b'#' {
                break;
            }
            body.push(byte[0]);
        }
        let mut sum = [0u8; 2];
        stream.read_exact(&mut sum).await.unwrap();
        let body = String::from_utf8(body).unwrap();
        assert_eq!(packet(&body).as_bytes()[body.len() + 2..], sum, "checksum of {body}");
        body
    }

    async fn expect(stream: &mut DuplexStream, command: &str, reply: &str) {
        assert_eq!(receive(stream).await, command);
        stream.write_all(packet(reply).as_bytes()).await.unwrap();
    }

    fn stop(signal: &str, x0: u64, x1: u64, x16: u64, pc: u64) -> String {
        format!(
            "T{signal}thread:2f;00:{};01:{};10:{};20:{};metype:6;",
            le_hex(x0),
            le_hex(x1),
            le_hex(x16),
            le_hex(pc)
        )
    }

    /// `brk #imm` as debugserver returns it: little-endian bytes in hex.
    fn brk(immediate: u32) -> String {
        (0xD420_0000u32 | immediate << 5).to_le_bytes().iter().map(|b| format!("{b:02x}")).collect()
    }

    fn quiet() -> Logger {
        Logger { callback: None, context: 0 }
    }

    async fn run_against<F, Fut>(script: F) -> (Result<Served, Fail>, u32)
    where
        F: FnOnce(DuplexStream) -> Fut + Send + 'static,
        Fut: std::future::Future<Output = ()> + Send + 'static,
    {
        let (ours, theirs) = tokio::io::duplex(1 << 16);
        let server = tokio::spawn(script(theirs));
        let mut dp = DebugProxyClient::new(ours);
        dp.set_ack_mode(false);
        let mut ran = 0;
        let served = serve(&mut dp, 5, &quiet(), &mut || ran += 1).await;
        server.await.unwrap();
        (served, ran)
    }

    #[test]
    fn reads_stop_replies_and_brk() {
        let parsed = parse_stop(&stop("05", 0x1_2345_6000, 0x8000, 1, 0x1_0000_4000)).unwrap();
        assert_eq!(parsed.signal, "05");
        assert_eq!(parsed.thread.as_deref(), Some("2f"));
        assert_eq!((parsed.x0, parsed.x1, parsed.x16, parsed.pc), (Some(0x1_2345_6000), Some(0x8000), Some(1), Some(0x1_0000_4000)));
        assert_eq!(brk_immediate(&brk(0xf00d)), Some(0xf00d));
        assert_eq!(brk_immediate("1f2003d5"), None); // nop
        assert!(parse_stop("OK").is_none());
    }

    #[tokio::test]
    async fn allocates_prepares_and_detaches() {
        let (served, ran) = run_against(|mut s| async move {
            expect(&mut s, "c", &stop("05", 0, 3 * PAGE, 1, 0x1000)).await;
            expect(&mut s, "m1000,4", &brk(0xf00d)).await;
            expect(&mut s, &format!("P20={};thread:2f;", le_hex(0x1004)), "OK").await;
            expect(&mut s, &format!("_M{:x},rx", 3 * PAGE), "140000000").await;
            for page in 0..3 {
                expect(&mut s, &format!("M{:x},1:69", 0x1_4000_0000u64 + page * PAGE), "OK").await;
            }
            expect(&mut s, &format!("P0={};thread:2f;", le_hex(0x1_4000_0000)), "OK").await;
            expect(&mut s, "c", &stop("05", 0, 0, 0, 0x2000)).await;
            expect(&mut s, "m2000,4", &brk(0xf00d)).await;
            expect(&mut s, &format!("P20={};thread:2f;", le_hex(0x2004)), "OK").await;
            expect(&mut s, "D", "OK").await;
        })
        .await;
        let served = served.map_err(|f| f.message).unwrap();
        assert_eq!((served.ended, served.breakpoints, ran), ("detached", 2, 1));
    }

    #[tokio::test]
    async fn passes_other_signals_on_and_sees_the_exit() {
        let (served, _) = run_against(|mut s| async move {
            expect(&mut s, "c", &stop("0b", 0, 0, 0, 0x3000)).await;
            expect(&mut s, "m3000,4", "1f2003d5").await;
            // console output, then the exit
            assert_eq!(receive(&mut s).await, "vCont;S0b:2f;c");
            s.write_all(packet("O6869").as_bytes()).await.unwrap();
            s.write_all(packet("X0b").as_bytes()).await.unwrap();
        })
        .await;
        let served = served.map_err(|f| f.message).unwrap();
        assert_eq!((served.ended, served.breakpoints), ("exited", 0));
    }

    #[tokio::test]
    async fn lets_go_of_a_target_that_keeps_faulting() {
        let (served, _) = run_against(|mut s| async move {
            expect(&mut s, "c", &stop("0b", 0, 0, 0, 0x3000)).await;
            expect(&mut s, "m3000,4", "1f2003d5").await;
            for _ in 0..MAX_REPEATS {
                expect(&mut s, "vCont;S0b:2f;c", &stop("0b", 0, 0, 0, 0x3000)).await;
                expect(&mut s, "m3000,4", "1f2003d5").await;
            }
            expect(&mut s, "D", "OK").await;
        })
        .await;
        assert_eq!(served.map_err(|f| f.message).unwrap().ended, "detached");
    }

    #[tokio::test]
    async fn a_refused_write_gives_the_app_a_null_address() {
        let (served, _) = run_against(|mut s| async move {
            expect(&mut s, "c", &stop("05", 0x8000, PAGE, 1, 0x1000)).await;
            expect(&mut s, "m1000,4", &brk(0xf00d)).await;
            expect(&mut s, &format!("P20={};thread:2f;", le_hex(0x1004)), "OK").await;
            expect(&mut s, "M8000,1:69", "E08").await;
            expect(&mut s, &format!("P0={};thread:2f;", le_hex(0)), "OK").await;
            expect(&mut s, "c", "W00").await;
        })
        .await;
        assert_eq!(served.map_err(|f| f.message).unwrap().ended, "exited");
    }

    #[tokio::test]
    async fn a_dropped_connection_is_an_error() {
        let (served, _) = run_against(|mut s| async move {
            assert_eq!(receive(&mut s).await, "c");
        })
        .await;
        assert_eq!(served.err().map(|f| f.stage), Some("serve"));
    }
}

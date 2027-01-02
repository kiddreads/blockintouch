/*
 * JITKit: a built-in JIT enabler and on-device pairing for sideloaded iOS and iPadOS apps,
 * over jkcoxson/idevice (MIT). AGPL-3.0-or-later.
 *
 * Built as a dynamic library, libblockintouch_jit.dylib (C ABI below; load it with dlopen).
 *
 * What it can and cannot do
 * -------------------------
 * Pairing on the device (bit_jit_pair_*)
 *   - iOS / iPadOS 27 or later only. Earlier versions have no "Pair with <name>" entry in
 *     Settings, so there a pairing file made on a computer has to be imported.
 *   - Needs Wi-Fi, the app's Local Network permission, Developer Mode, and in the host app's
 *     Info.plist: NSLocalNetworkUsageDescription and NSBonjourServices containing
 *     "_remotepairing-pairable-host._tcp". It does not need a VPN.
 *   - The user leaves the app for Settings while it waits, so the host app has to keep itself
 *     running in the background (for example a silent audio session). JITKit does not.
 *   - Announcing alone may not bring up iOS's Local Network question: have the host app also
 *     browse for "_remotepairing-pairable-host._tcp" (NWBrowser) when pairing starts.
 *
 * Turning JIT on (bit_jit_run)
 *   - Needs a pairing file and a loopback VPN (LocalDevVPN, device address 10.7.0.1). Wi-Fi or
 *     airplane mode; not mobile data alone.
 *   - The target needs the get-task-allow entitlement (development signing).
 *   - Devices without TXM (every chip before iOS 26; A12Z and A14 and earlier on iOS 26):
 *     attach and detach is enough, and an app can do it to its own process.
 *   - Devices with TXM (A15 / M2 and later on iOS 26; on iOS 27 every device except
 *     iPad8,11 and iPad8,12): attach and detach gives no usable JIT. A debugger has to stay
 *     attached and answer the app's BRK requests ("stay_attached"). It must run in a process
 *     other than the target: a process cannot answer its own breakpoints, because each one
 *     stops all of its threads.
 *
 * The pairing file is a secret: JITKit never logs it. Do not log it in the host app either.
 */
#ifndef BIT_JIT_H
#define BIT_JIT_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The C API's version. 2 added on-device pairing and "stay_attached". */
uint32_t bit_jit_version(void);

/* ------------------------------------------------------------------------------------------
 * Turning JIT on
 * ------------------------------------------------------------------------------------------ */

/*
 * Log callback. level: 0 debug, 1 info, 2 error, and 3 "attached": reported once by a
 * "stay_attached" run, when the target is running again under the debugger and its BRK
 * requests are being answered. Called on a JITKit thread; message is valid during the call.
 */
typedef void (*BitJitLog)(void *context, int32_t level, const char *message);

/*
 * Runs the whole flow on the calling thread: connect, mount the Developer Disk Image if needed,
 * attach the device's debugserver to "pid", and detach (or stay, see "stay_attached").
 * It blocks; never call it on the main thread. Calls may overlap.
 *
 * config_json, all fields optional except "host":
 *   "host"          string  the device seen through the loopback VPN, e.g. "10.7.0.1"
 *   "rp_port"       number  RemotePairing port (_remotepairing._tcp), default 49152; not used
 *                           with lockdown pairing files
 *   "pid"           number  process to attach to; 0 (default) only checks the connection and
 *                           the debug service
 *   "ddi_dir"       string  folder with an unpacked Developer Disk Image (BuildManifest.plist,
 *                           Image.dmg, Image.dmg.trustcache; for the cryptex also
 *                           Image.dmg.cryptex_info and Image.dmg.root_hash)
 *   "ddi_cryptex"   bool    true on iOS 26.4 and later
 *   "timeout_secs"  number  per step, default 12
 *   "label"         string  client name shown in device logs, default "JITKit"
 *   "stay_attached" bool    default false. True keeps the debugger attached and answers
 *                           "brk #0xf00d" (x16 = 0 detach, x16 = 1 prepare an executable
 *                           region of x1 bytes at x0, or allocate one when x0 is 0; the
 *                           address comes back in x0), the protocol of StikDebug's
 *                           universal.js. Its script loading (x16 = 2, "brk #0x68") and legacy
 *                           "brk #0x69" are not supported. The call returns when the target
 *                           detaches or exits, or the connection is lost. Only for a pid other
 *                           than the caller's own.
 *
 * pairing: the bytes of a RemotePairing file (public_key, private_key, identifier) or of a
 * lockdown pairing file (HostID, DeviceCertificate, ...). Lockdown files may not work through
 * the VPN on iOS 26.4 and later; prefer RemotePairing.
 *
 * Returns JSON to release with bit_jit_free:
 *   { "ok": bool, "stage": string, "message": string, "mode": "rppairing"|"lockdown",
 *     "debug_service": bool, "mounted_ddi": bool, "attach_reply": string|null,
 *     "ended": "detached"|"exited"|"lost"|null, "breakpoints": number }
 * "stage" is "done" on success, else where it failed: "pairing" (the file), "connect" (no
 * route: VPN off), "pair" (file not accepted), "tunnel", "ddi", "needs_ddi" (pass "ddi_dir"
 * and call again), "debug", "attach", "serve", "internal".
 * "ended" and "breakpoints" are only meaningful with "stay_attached".
 */
char *bit_jit_run(const char *config_json, const uint8_t *pairing, size_t pairing_len,
                  BitJitLog log, void *context);

/* Releases a string returned by bit_jit_run. NULL is ignored. */
void bit_jit_free(char *text);

/* ------------------------------------------------------------------------------------------
 * Pairing on the device (iOS / iPadOS 27 and later)
 *
 * JITKit announces itself as a pairable computer over Bonjour and waits. The user opens
 * Settings > Privacy & Security > Developer Mode, scrolls to the bottom, taps
 * "Pair with <name>" and enters the device passcode. The device then connects to JITKit, which
 * produces a RemotePairing file for this device. Only connections from this same device are
 * accepted.
 * ------------------------------------------------------------------------------------------ */

typedef struct BitJitPairing BitJitPairing;

/*
 * Pairing events. event_json is one of:
 *   {"state":"waiting","name":str,"service_type":str,"instance":str,"port":num}
 *       listening and announced; tell the user to go to Settings
 *   {"state":"connected"}
 *       the device connected
 *   {"state":"pin","pin":"123456","pinless":bool}
 *       the code for this attempt. JITKit only ever SHOWS a code; it never asks for one.
 *       With "pinless" true (the default) Settings normally asks for no code; show it as
 *       "if asked for a code, enter 000000"
 *   {"state":"retry","message":str}
 *       an attempt failed; still waiting (a new "pin" comes with the next attempt)
 *   {"state":"paired","peer_name":str,"peer_model":str}          final
 *       pairing_file / pairing_file_len hold the RemotePairing file (XML plist): store it with
 *       owner-only protection, excluded from backup
 *   {"state":"failed","message":str}                             final
 *   {"state":"cancelled"}                                        final
 * Every started pairing reports exactly one final event. pairing_file is NULL and its length 0
 * for all events but "paired". Pointers are valid only during the call; copy what you keep.
 * Called on a JITKit thread, one call at a time. Do not call bit_jit_pair_free from inside it.
 */
typedef void (*BitJitPairCallback)(void *context, const char *event_json,
                                   const uint8_t *pairing_file, size_t pairing_file_len);

/*
 * Starts waiting to be paired and returns at once.
 *
 * config_json (may be NULL), all fields optional:
 *   "name"          string  shown in Settings as "Pair with <name>", default "JITKit"
 *   "model"         string  Mac model the device is told, default "Mac17,7"
 *   "pinless"       bool    default true: pair without a typed code
 *   "timeout_secs"  number  gives up after this long, default 600
 *   "advertise"     bool    default true. False: JITKit only listens, and the host app
 *                           publishes the Bonjour service (TXT records are then in the
 *                           "waiting" event as "txt": {key: value})
 *
 * Returns NULL only for a config that is not valid JSON or a NULL callback. Release the handle
 * with bit_jit_pair_free, also after a final event.
 */
BitJitPairing *bit_jit_pair_start(const char *config_json, BitJitPairCallback callback,
                                  void *context);

/* Asks a running pairing to stop ("cancelled" follows). Does not block; safe to repeat. */
void bit_jit_pair_cancel(BitJitPairing *pairing);

/*
 * Cancels if still running, waits for JITKit's thread to end, and releases the handle. After it
 * returns the callback is not called again. If the callback needs the main thread, have it hand
 * off asynchronously (never dispatch_sync), or this call could deadlock. NULL is ignored.
 */
void bit_jit_pair_free(BitJitPairing *pairing);

#ifdef __cplusplus
}
#endif

#endif /* BIT_JIT_H */

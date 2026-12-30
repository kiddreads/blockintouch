// Blockintouch's page bridge for Java (Web). Runs before the player's own build, which is left as it is.
// Wrapped by WebScripts.swift as: (function (CFG) { web-bridge.js ; web-controls.js })(config)
// Nothing here sends a message per frame: the app only hears about changes (pointer lock, a tap's
// haptic, batched log lines).
"use strict";
const host = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.bt;
function post(message) { try { host.postMessage(message); } catch (e) { /* no app */ } }
const nativeSetTimeout = window.setTimeout.bind(window);
const nativeRAF = window.requestAnimationFrame.bind(window);

// ---------- launch options: the build's own, plus what the player chose in Blockintouch ----------

function applyOptions(o) {
    if (!o || typeof o !== "object") return o;
    if (CFG.namespace && !o.localStorageNamespace) o.localStorageNamespace = CFG.namespace;
    const merge = (own, theirs) => own.concat((Array.isArray(theirs) ? theirs : [])
        .filter(t => !own.some(m => t && m.addr === t.addr)));
    if (CFG.servers.length) o.servers = merge(CFG.servers, o.servers);
    if (CFG.relays.length) {
        const theirs = (Array.isArray(o.relays) ? o.relays : []).map(r => Object.assign({}, r, { primary: false }));
        o.relays = merge(CFG.relays, theirs);
    }
    if (CFG.joinServer) o.joinServer = CFG.joinServer;
    return o;
}
let launchOptions;
Object.defineProperty(window, "eaglercraftXOpts", {
    configurable: true, enumerable: true,
    get() { return applyOptions(launchOptions); },
    set(value) { launchOptions = value; }
});

// ---------- pointer lock: iPadOS has none, and the game needs it to turn the camera ----------

let lockElement = null;
const lockListeners = [];
function setLock(element) {
    if (lockElement === element) return;
    lockElement = element;
    post({ t: "lock", on: !!element });
    lockListeners.forEach(f => f(!!element));
    nativeSetTimeout(() => {
        const event = new Event("pointerlockchange");
        document.dispatchEvent(event);
        if (!("onpointerlockchange" in Document.prototype) && typeof document.onpointerlockchange === "function") {
            document.onpointerlockchange(event);
        }
    }, 0);
}
for (const name of ["pointerLockElement", "mozPointerLockElement"]) {
    Object.defineProperty(Document.prototype, name, { configurable: true, get() { return lockElement; } });
}
Element.prototype.requestPointerLock = function () { setLock(this); return Promise.resolve(); };
Document.prototype.exitPointerLock = function () { setLock(null); };

// ---------- logs ----------

let logLines = [], logTimer = 0, logDropped = 0;
function logText(value) {
    if (typeof value === "string") return value;
    if (value instanceof Error) return (value.stack || "") + " " + value.message;
    try { return JSON.stringify(value) || String(value); } catch (e) { return String(value); }
}
function log(level, args) {
    if (logLines.length >= 60) { logDropped++; return; }
    logLines.push({ level, text: Array.from(args, logText).join(" ").slice(0, 2000) });
    if (!logTimer) logTimer = nativeSetTimeout(() => {
        if (logDropped) logLines.push({ level: "info", text: logDropped + " more lines left out" });
        post({ t: "log", lines: logLines });
        logLines = []; logTimer = 0; logDropped = 0;
    }, 500);
}
for (const level of CFG.debug ? ["log", "info", "debug", "warn", "error"] : ["warn", "error"]) {
    const original = console[level] ? console[level].bind(console) : () => {};
    console[level] = function (...args) { log(level, args); original(...args); };
}
window.addEventListener("error", e => log("error", [e.message || "error", (e.filename || "").slice(-60) + ":" + e.lineno]));
window.addEventListener("unhandledrejection", e => log("error", ["unhandled rejection", e.reason]));

// ---------- audio: start it, and bring it back after calls, Siri and the background ----------

const audioContexts = new Set();
function resumeAudio() {
    audioContexts.forEach(context => {
        if (context.state === "closed") audioContexts.delete(context);
        else if (context.state !== "running") context.resume().catch(() => {});
    });
}
for (const name of ["AudioContext", "webkitAudioContext"]) {
    const Original = window[name];
    if (!Original) continue;
    window[name] = class extends Original {
        constructor(...args) {
            super(...args);
            audioContexts.add(this);
            this.addEventListener("statechange", () => { if (this.state === "interrupted") nativeSetTimeout(resumeAudio, 800); });
        }
    };
}
try { if (navigator.audioSession) navigator.audioSession.type = "playback"; } catch (e) { /* older iPadOS */ }
for (const type of ["touchend", "keydown", "mousedown"]) window.addEventListener(type, resumeAudio, true);
document.addEventListener("visibilitychange", () => { if (!document.hidden) nativeSetTimeout(resumeAudio, 200); });

// ---------- which server the game is on, so a reload can go back to it ----------

const OriginalSocket = window.WebSocket;
if (OriginalSocket) {
    window.WebSocket = class extends OriginalSocket {
        constructor(url, ...rest) {
            super(url, ...rest);
            const address = String(url);
            if (CFG.servers.some(s => s.addr === address)) {
                let played = false;
                // a server list ping closes within seconds; a game stays
                const timer = nativeSetTimeout(() => { if (this.readyState === 1) { played = true; post({ t: "server", addr: address }); } }, 8000);
                this.addEventListener("close", () => { clearTimeout(timer); if (played) post({ t: "server", addr: "" }); });
            }
        }
    };
}

// A lost WebGL context usually means iPadOS reclaimed the graphics process.
window.addEventListener("webglcontextlost", () => {
    const timer = nativeSetTimeout(() => post({ t: "contextLost" }), 4000);
    window.addEventListener("webglcontextrestored", () => clearTimeout(timer), { capture: true, once: true });
}, true);

// ---------- kiosk: the page is the whole app ----------

function isField(node) { return node && node.nodeType === 1 && /^(INPUT|TEXTAREA)$/.test(node.tagName) && node.type !== "file"; }
for (const type of ["contextmenu", "selectstart", "dragstart", "gesturestart", "gesturechange"]) {
    window.addEventListener(type, e => { if (type === "contextmenu" || !isField(e.target)) e.preventDefault(); }, true);
}
if (CFG.blockFiles) {
    const refuse = () => post({ t: "filesBlocked" });
    window.addEventListener("click", e => {
        if (e.target && e.target.tagName === "INPUT" && e.target.type === "file") {
            e.preventDefault(); e.stopImmediatePropagation(); refuse();
        }
    }, true);
    for (const method of ["click", "showPicker"]) {
        const original = HTMLInputElement.prototype[method];
        if (!original) continue;
        HTMLInputElement.prototype[method] = function () { if (this.type === "file") refuse(); else return original.call(this); };
    }
}
function dress() {
    if (!document.documentElement) return;
    const style = document.createElement("style");
    style.textContent = "*{-webkit-user-select:none!important;-webkit-touch-callout:none!important;-webkit-tap-highlight-color:transparent!important}"
        + "input,textarea{-webkit-user-select:text!important}html,body{overscroll-behavior:none;touch-action:none}";
    (document.head || document.documentElement).appendChild(style);
    let viewport = document.querySelector("meta[name=viewport]");
    if (!viewport) {
        viewport = document.createElement("meta");
        viewport.name = "viewport";
        (document.head || document.documentElement).appendChild(viewport);
    }
    viewport.content = "width=device-width,initial-scale=1,minimum-scale=1,maximum-scale=1,user-scalable=no,viewport-fit=cover";
}
if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", dress, { once: true });
else dress();

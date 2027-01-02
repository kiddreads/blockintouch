// Java (Web) input: Blockintouch's touch layouts, controllers and the keyboard, turned into the
// keyboard and mouse events the game already understands. Shares web-bridge.js's scope.
// Everything here runs inside the page: a drag or a button press never crosses into the app.

// ---------- keys, as the game's own options name them ----------

// name: [keyCode, key]
const KEYS = { Space: [32, " "], Escape: [27, "Escape"], Enter: [13, "Enter"], Backspace: [8, "Backspace"], Tab: [9, "Tab"],
    ShiftLeft: [16, "Shift"], ControlLeft: [17, "Control"], ShiftRight: [16, "Shift"], ControlRight: [17, "Control"],
    AltLeft: [18, "Alt"], Slash: [191, "/"], Period: [190, "."], Comma: [188, ","], Minus: [189, "-"], Equal: [187, "="],
    Semicolon: [186, ";"], Quote: [222, "'"], BracketLeft: [219, "["], BracketRight: [221, "]"], Backslash: [220, "\\"],
    Backquote: [192, "`"], ArrowUp: [38, "ArrowUp"], ArrowDown: [40, "ArrowDown"], ArrowLeft: [37, "ArrowLeft"],
    ArrowRight: [39, "ArrowRight"] };
for (const letter of "ABCDEFGHIJKLMNOPQRSTUVWXYZ") KEYS["Key" + letter] = [letter.charCodeAt(0), letter.toLowerCase()];
for (let d = 0; d <= 9; d++) KEYS["Digit" + d] = [48 + d, String(d)];
for (let f = 1; f <= 12; f++) KEYS["F" + f] = [111 + f, "F" + f];

// 1.8 and 1.12 options.txt store LWJGL 2 numbers.
const LWJGL = { 1: "Escape", 12: "Minus", 13: "Equal", 14: "Backspace", 15: "Tab", 28: "Enter", 29: "ControlLeft",
    39: "Semicolon", 40: "Quote", 41: "Backquote", 42: "ShiftLeft", 43: "Backslash", 51: "Comma", 52: "Period",
    53: "Slash", 54: "ShiftRight", 56: "AltLeft", 57: "Space", 157: "ControlRight", 200: "ArrowUp",
    203: "ArrowLeft", 205: "ArrowRight", 208: "ArrowDown" };
"QWERTYUIOP".split("").forEach((l, i) => { LWJGL[16 + i] = "Key" + l; });
"ASDFGHJKL".split("").forEach((l, i) => { LWJGL[30 + i] = "Key" + l; });
"ZXCVBNM".split("").forEach((l, i) => { LWJGL[44 + i] = "Key" + l; });
"1234567890".split("").forEach((d, i) => { LWJGL[2 + i] = "Digit" + d; });
[59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 87, 88].forEach((n, i) => { LWJGL[n] = "F" + (i + 1); });

// Newer options.txt: key.keyboard.left.shift, key.mouse.right
const NAMED = { space: "Space", escape: "Escape", enter: "Enter", tab: "Tab", backspace: "Backspace", slash: "Slash",
    period: "Period", comma: "Comma", "left.shift": "ShiftLeft", "right.shift": "ShiftRight",
    "left.control": "ControlLeft", "right.control": "ControlRight", "left.alt": "AltLeft" };

// Eaglercraft moves sprint off Control (Control+W closes a browser tab).
const DEFAULTS = { forward: "KeyW", left: "KeyA", back: "KeyS", right: "KeyD", jump: "Space", sneak: "ShiftLeft",
    sprint: "KeyR", attack: "Mouse0", use: "Mouse2", pickItem: "Mouse1", inventory: "KeyE", drop: "KeyQ",
    chat: "KeyT", command: "Slash", togglePerspective: "F5", playerlist: "Tab", screenshot: "F2" };
// Only newer games have these: assumed from the version until options.txt lists the build's keys.
const LATER = { swapOffhand: ["KeyF", 9], advancements: ["KeyL", 12] };
const MINOR = Number((/^1\.(\d+)/.exec(CFG.version || "") || [])[1]) || 8;
// Keys the game hard-wires, with no line of their own in options.txt.
const FIXED = { hideHUD: "F1", debugScreen: "F3" };

function parseBinding(value) {
    if (value === undefined || value === null || value === "") return null;
    const text = String(value);
    if (/^-?\d+$/.test(text)) {
        const n = Number(text);
        if (n < 0) return n === -100 ? "Mouse0" : n === -99 ? "Mouse2" : n === -98 ? "Mouse1" : null;
        return LWJGL[n] || null;
    }
    if (text.startsWith("key.mouse.")) return { left: "Mouse0", middle: "Mouse1", right: "Mouse2" }[text.slice(10)] || null;
    if (!text.startsWith("key.keyboard.")) return null;
    const name = text.slice(13);
    if (NAMED[name]) return NAMED[name];
    if (/^[a-z]$/.test(name)) return "Key" + name.toUpperCase();
    if (/^\d$/.test(name)) return "Digit" + name;
    if (/^f\d+$/.test(name)) return name.toUpperCase();
    return null;
}
let bindings = Object.assign({}, DEFAULTS);
let guiScale = 0;
function setBindings(found) {
    const keys = Object.entries((found && found.keys) || {});
    bindings = Object.assign({}, DEFAULTS);
    // a saved list names every key the build has, so it settles which of the later ones exist
    if (!keys.length) for (const [name, [code, since]] of Object.entries(LATER)) if (MINOR >= since) bindings[name] = code;
    for (const [name, value] of keys) {
        const code = parseBinding(value);
        if (code) bindings[name] = code;
        else if (["0", "key.keyboard.unknown"].includes(String(value))) delete bindings[name]; // unbound in the game
    }
    guiScale = Number(found && found.guiScale) || 0;
}
setBindings(CFG.options);

// ---------- synthetic keyboard and mouse ----------

let gameCanvas = null;
function target() {
    if (!gameCanvas || !gameCanvas.isConnected) {
        gameCanvas = Array.from(document.querySelectorAll("canvas"))
            .sort((a, b) => b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight)[0] || null;
    }
    return gameCanvas || document.body || document;
}
function define(event, values) {
    for (const [name, value] of Object.entries(values)) Object.defineProperty(event, name, { get: () => value });
    return event;
}
const held = new Map();
function keyEvent(type, code, key, keyCode) {
    const event = new KeyboardEvent(type, {
        key, code, bubbles: true, cancelable: true,
        location: code.endsWith("Left") ? 1 : code.endsWith("Right") ? 2 : 0,
        shiftKey: held.has("ShiftLeft"), ctrlKey: held.has("ControlLeft")
    });
    return target().dispatchEvent(define(event, { keyCode, which: keyCode, charCode: type === "keypress" ? key.charCodeAt(0) : 0 }));
}
function sendKey(down, code, typed) {
    const info = KEYS[code] || [0, ""];
    const key = typed !== undefined ? typed : info[1];
    // as a browser does: keypress only when the page didn't take the keydown
    if (keyEvent(down ? "keydown" : "keyup", code, key, info[0]) && down && key.length === 1) {
        keyEvent("keypress", code, key, key.charCodeAt(0));
    }
}
function typeText(text) {
    for (const char of text) {
        const upper = char.toUpperCase();
        const code = /^[A-Z]$/.test(upper) ? "Key" + upper : /^\d$/.test(char) ? "Digit" + char : char === " " ? "Space" : "";
        const keyCode = code && KEYS[code] ? KEYS[code][0] : 0;
        if (keyEvent("keydown", code, char, keyCode)) keyEvent("keypress", code, char, char.charCodeAt(0));
        keyEvent("keyup", code, char, keyCode);
    }
}

const pointer = { x: 0, y: 0, buttons: 0 };
const BUTTON_BITS = [1, 4, 2];
function mouseEvent(type, button, dx, dy) {
    const event = new MouseEvent(type, {
        bubbles: true, cancelable: true, view: window, button, buttons: pointer.buttons,
        clientX: pointer.x, clientY: pointer.y, screenX: pointer.x, screenY: pointer.y
    });
    target().dispatchEvent(define(event, { movementX: dx || 0, movementY: dy || 0 }));
}
function moveTo(x, y) {
    const dx = Math.round(x - pointer.x), dy = Math.round(y - pointer.y);
    pointer.x = x; pointer.y = y;
    mouseEvent("mousemove", 0, dx, dy);
}
let rest = { x: 0, y: 0 };
/** Camera turn, while the game holds the pointer. */
function look(dx, dy) {
    if (!lockElement) return;
    rest.x += dx; rest.y += dy;
    const x = Math.trunc(rest.x), y = Math.trunc(rest.y);
    if (!x && !y) return;
    rest.x -= x; rest.y -= y;
    pointer.x = window.innerWidth / 2; pointer.y = window.innerHeight / 2;
    mouseEvent("mousemove", 0, x, y);
}
function mouseButton(button, down) {
    const bit = BUTTON_BITS[button];
    if (down === !!(pointer.buttons & bit)) return;
    pointer.buttons = down ? pointer.buttons | bit : pointer.buttons & ~bit;
    mouseEvent(down ? "mousedown" : "mouseup", button);
}
function click(button) { mouseButton(button, true); mouseButton(button, false); }
function wheel(deltaY) {
    target().dispatchEvent(new WheelEvent("wheel", {
        deltaY, deltaMode: 0, clientX: pointer.x, clientY: pointer.y, bubbles: true, cancelable: true
    }));
}

/** Holds a bound key or mouse button; counted, so two fingers on the same thing work. */
function press(code) {
    if (!code) return; // not bound in this game
    const count = held.get(code) || 0;
    held.set(code, count + 1);
    if (count) return;
    if (code.startsWith("Mouse")) mouseButton(Number(code[5]), true);
    else sendKey(true, code);
}
function release(code) {
    const count = held.get(code);
    if (!count) return;
    if (count > 1) { held.set(code, count - 1); return; }
    held.delete(code);
    if (code.startsWith("Mouse")) mouseButton(Number(code[5]), false);
    else sendKey(false, code);
}
function tap(code) { press(code); release(code); }

function pauseGame() {
    if (!lockElement) return false;
    tap("Escape");
    // a build that only pauses when the lock is lost
    nativeSetTimeout(() => { if (lockElement) document.exitPointerLock(); }, 250);
    return true;
}

// ---------- the keyboard, for chat and text fields only ----------

// The bar's field keeps what is typed, so the player can read it; the game gets whatever makes its own
// field match. `low`: the game's field is at the bottom of the screen, as chat is.
let typingBar = null, typingField = null, sent = "", chatOpen = false, low = false;

/** The app moves the screen up for a low field. It moves the page rather than resizing it: a resize
 *  makes the game rebuild its screen and drop what was typed. */
function tellTyping() { post({ t: "typing", on: !!typingBar, low }); }
/** `top`: how much of the page is now above the screen, as a share of its height. */
function moveTypingBar(top) { if (typingBar) typingBar.style.top = "calc(" + top * 100 + "% + 8px)"; }

/** As the game's fields take it: iOS's curly quotes and long dashes undone (commands need the plain
 *  ones), and no emoji, which the game drops and which would throw the Backspace count off. */
function gameText(value) {
    return value.replace(/[\u2018\u2019]/g, "'").replace(/[\u201c\u201d]/g, '"').replace(/\u2014/g, "--")
        .replace(/\u2013/g, "-").replace(/\u2026/g, "...").replace(/\u00a0/g, " ")
        .replace(/[\u0000-\u001f\u007f\u00a7\u200d\ufe0f\ud800-\udfff]/g, "");
}
/** Goes by the field's value, not by keystrokes, so autocorrect, the predictive bar, dictation, paste
 *  and composed text all come out right: Backspace to where they differ, then type the rest. */
function syncTyping() {
    if (!typingField) return;
    const text = gameText(typingField.value);
    let same = 0;
    while (same < sent.length && sent[same] === text[same]) same++;
    for (let i = sent.length; i > same; i--) tap("Backspace");
    typeText(text.slice(same));
    sent = text;
}
/** Empties the bar without telling the game. */
function forgetTyped() { if (typingField) typingField.value = sent = ""; }

function closeKeyboard() {
    if (!typingBar) return;
    typingField.blur();
    typingBar.remove();
    typingBar = typingField = null;
    tellTyping();
}
function openKeyboard() {
    if (typingBar || !document.body) return;
    typingBar = document.createElement("div");
    typingBar.id = "bt-typing";
    typingField = document.createElement("input");
    for (const [name, value] of Object.entries({ type: "text", autocomplete: "off", autocorrect: "off",
        autocapitalize: "off", spellcheck: "false", writingsuggestions: "false", placeholder: "Type here",
        enterkeyhint: "send" })) {
        typingField.setAttribute(name, value);
    }
    // for a low field the app didn't know about (chat opened by a key or controller, a build's own screen)
    const move = document.createElement("button");
    move.textContent = "\u21c5";
    move.setAttribute("aria-label", "Move the screen");
    move.addEventListener("mousedown", e => e.preventDefault()); // the field keeps the keyboard
    move.addEventListener("click", () => { low = !low; tellTyping(); });
    const done = document.createElement("button");
    done.textContent = "Done";
    done.addEventListener("click", closeKeyboard);
    typingBar.append(typingField, move, done);
    document.body.appendChild(typingBar);
    typingField.addEventListener("input", syncTyping);
    sent = "";
    low = chatOpen;
    tellTyping();
    typingField.focus();
}
/** A key pressed in the bar's field. What it types arrives as `input`; the rest is passed on. */
function fieldKey(e) {
    if (e.isComposing || e.keyCode === 229) return; // Return and arrows are picking a candidate
    if (e.key === "Enter" || e.key === "Escape") {
        e.preventDefault();
        tap(e.key);
        chatOpen = false;
        closeKeyboard();
    } else if (e.key === "Backspace") {
        // nothing left here to delete, but the game's field may hold text from before
        if (!typingField.value) tap("Backspace");
    } else if (e.key === "Tab" || e.key.startsWith("Arrow")) {
        // history, completion and cursor keys change the game's text: the bar starts over
        e.preventDefault();
        forgetTyped();
        tap(e.key);
    }
}
// keys the field took: their release is kept from the game too, even when the bar has just closed
const fieldHeld = new Set();
for (const type of ["keydown", "keypress", "keyup"]) {
    window.addEventListener(type, e => {
        if (!e.isTrusted) return;
        const key = e.code || e.key;
        if (typingField && e.target === typingField) {
            e.stopImmediatePropagation();
            if (type === "keydown") { fieldHeld.add(key); fieldKey(e); }
            else if (type === "keyup") fieldHeld.delete(key);
        } else if (type === "keyup" && fieldHeld.delete(key)) {
            e.stopImmediatePropagation();
        } else {
            fieldHeld.delete(key);
            if (CFG.touch.hideWithHardware) setHardware(true);
        }
    }, true);
}

// ---------- what's on screen ----------

const T = CFG.touch;
const ui = !CFG.ownControls;
let root = null, items = [], hardware = false, trayOpen = false;
const toggled = new Set();

function setHardware(on) {
    if (hardware === on) return;
    hardware = on;
    if (on) dropBlock();
    redraw();
}

const CSS = `
#bt-touch{position:fixed;inset:0;pointer-events:none;z-index:2147483000;font:800 15px -apple-system,system-ui;color:#fff}
#bt-touch div{position:absolute;box-sizing:border-box}
#bt-touch .b{display:flex;align-items:center;justify-content:center;text-align:center;overflow:hidden}
#bt-touch img{width:52%;height:52%;object-fit:contain}
#bt-touch .menu{opacity:.9}
.bt-chunky .b,.bt-chunky .k{background:rgba(40,40,42,.82);border:1.5px solid rgba(0,0,0,.55);border-radius:6px;
  box-shadow:inset 0 3px 0 rgba(255,255,255,.22),inset 0 -5px 0 rgba(0,0,0,.35)}
.bt-glass .b,.bt-glass .k{background:rgba(255,255,255,.17);border:1px solid rgba(255,255,255,.4);border-radius:50%}
.bt-outline .b,.bt-outline .k{border:2px solid rgba(255,255,255,.8);border-radius:50%}
.bt-pixel .b,.bt-pixel .k{background:rgba(70,70,70,.8);border:4px solid;border-color:#c6c6c6 #373737 #373737 #c6c6c6}
.bt-contrast .b,.bt-contrast .k{background:#000;border:3px solid #ffd800;border-radius:8px;color:#ffd800}
#bt-touch .base{border-radius:50%;background:rgba(0,0,0,.28);border:2px solid rgba(255,255,255,.35)}
#bt-touch[class*=bt-px-] img{width:60%;height:60%;image-rendering:pixelated}
#bt-touch.bt-px-dark .b:not(.menu){background:rgba(114,114,114,.55);border:3px solid rgba(16,16,16,.8);border-radius:5px;
  box-shadow:inset 0 2px 0 rgba(154,154,154,.6),inset 0 -6px 0 rgba(56,56,56,.7)}
#bt-touch.bt-px-classic .b:not(.menu){background:rgba(168,168,168,.55);border:3px solid rgba(16,16,16,.65);border-radius:5px;
  box-shadow:inset 3px 3px 0 rgba(224,224,224,.65),inset -3px -3px 0 rgba(88,88,88,.65)}
#bt-touch.bt-px-clean img{filter:drop-shadow(2px 2px 0 rgba(255,255,255,.35))}
#bt-touch.bt-px-clear .b:not(.menu){color:transparent}
#bt-touch.bt-px-clear .b:not(.menu) img,#bt-touch.bt-px-clear .base{visibility:hidden}
#bt-touch[class*=bt-px-] .base{border-radius:5px;background:rgba(208,208,208,.14);border:3px solid rgba(48,48,48,.45)}
#bt-touch[class*=bt-px-] .k{background:rgba(128,128,128,.4);border:3px solid rgba(32,32,32,.6);border-radius:5px}
#bt-touch .menu img{image-rendering:auto}
#bt-touch .b.on{background:var(--bt-accent)!important}
#bt-touch .art,#bt-touch .art.on{background:none!important;border:0!important;box-shadow:none!important;border-radius:0!important}
#bt-touch .art>img{position:absolute;inset:0;width:100%;height:100%;object-fit:contain;image-rendering:pixelated;visibility:visible;filter:none}
#bt-touch .art>.held,#bt-touch .art.on.two>img:not(.held){visibility:hidden}
#bt-touch .art.on.two>.held{visibility:visible}
#bt-touch .art.on:not(.two)>img{filter:brightness(1.35)}
#bt-touch .base.on{border-color:var(--bt-accent)}
#bt-touch .base.on .k:not(.art){background:var(--bt-accent)!important}
#bt-touch .slot{border:1px solid rgba(255,255,255,.45);background:rgba(0,0,0,.35);display:flex;align-items:center;justify-content:center}
#bt-fps{position:fixed;right:max(8px,env(safe-area-inset-right));top:6px;z-index:2147483001;pointer-events:none;
  font:700 12px ui-monospace,Menlo,monospace;color:#8f8;background:rgba(0,0,0,.6);padding:3px 7px;border-radius:5px;white-space:pre}
#bt-typing{position:fixed;left:8%;right:8%;top:8px;z-index:2147483002;display:flex;gap:8px}
#bt-typing input{flex:1;min-width:0;font:600 18px -apple-system,system-ui;padding:12px;border:2px solid #fff;border-radius:6px;background:#111;color:#fff}
#bt-typing button{font:800 16px -apple-system,system-ui;padding:0 20px;border:0;border-radius:6px;background:var(--bt-accent);color:#fff}
`;

/** Vanilla's hotbar: 182×22 GUI pixels at the bottom centre (TouchGeometry.gameHotbar). */
function gameHotbar(width, height) {
    const ratio = window.devicePixelRatio || 1;
    const w = Math.floor(width * ratio), h = Math.floor(height * ratio);
    let scale = 1;
    while (scale !== guiScale && scale < w && scale < h && w / (scale + 1) >= 320 && h / (scale + 1) >= 240) scale++;
    const unit = scale / ratio;
    return { x: (width - 182 * unit) / 2, y: height - 22 * unit, w: 182 * unit, h: 22 * unit };
}
/** Where a control lands: the same rules as TouchGeometry.frame. */
function frameOf(control) {
    const width = window.innerWidth, height = window.innerHeight;
    if (control.kind === "hotbar" && control.followsGame) return gameHotbar(width, height);
    const short = Math.min(width, height);
    const side = Math.max(control.size * T.buttonScale * short, control.kind === "hotbar" ? 30 : 40);
    const w = control.kind === "hotbar" ? Math.min(side * 9, width) : side;
    let x = (T.leftHanded && control.kind !== "hotbar" ? 1 - control.x : control.x) * width;
    let y = control.y * height;
    x = Math.min(Math.max(x, w / 2), width - w / 2);
    y = Math.min(Math.max(y, side / 2), height - side / 2);
    return { x: x - w / 2, y: y - side / 2, w, h: side };
}
function place(node, f) {
    Object.assign(node.style, { left: f.x + "px", top: f.y + "px", width: f.w + "px", height: f.h + "px" });
    return node;
}
function box(className, f, parent) {
    const node = document.createElement("div");
    node.className = className;
    place(node, f);
    (parent || root).appendChild(node);
    return node;
}
// The player's own Bedrock touch pack (TouchPackLibrary.skin): each picture is solid rectangles,
// sixteen hex digits each: x, y, w, h, then the colour as ARGB.
const artMade = new Map();
function art(key) {
    const picture = CFG.pack && CFG.pack[key];
    if (!picture) return null;
    if (artMade.has(picture)) return artMade.get(picture);
    const canvas = document.createElement("canvas");
    canvas.width = picture.w;
    canvas.height = picture.h;
    const pen = canvas.getContext("2d");
    for (let i = 0; i + 16 <= picture.rects.length; i += 16) {
        const n = (from, to) => parseInt(picture.rects.slice(i + from, i + to), 16);
        pen.fillStyle = `rgba(${n(10, 12)},${n(12, 14)},${n(14, 16)},${n(8, 10) / 255})`;
        pen.fillRect(n(0, 2), n(2, 4), n(4, 6), n(6, 8));
    }
    const url = canvas.toDataURL();
    artMade.set(picture, url);
    return url;
}
/** Draws the pack's picture for `key` on a control; false when the pack has none. */
function paint(node, key) {
    const url = key && art(key);
    if (!url) return false;
    node.classList.add("art");
    const held = art(key + ":pressed");
    if (held) node.classList.add("two");
    for (const [source, name] of [[url, ""], [held, "held"]]) {
        if (!source) continue;
        const image = document.createElement("img");
        image.src = source;
        image.className = name;
        node.appendChild(image);
    }
    return true;
}
function label(node, name) {
    if (!node.classList.contains("menu") && paint(node, (CFG.packKeys && CFG.packKeys[name]) || name)) return;
    if (CFG.icons[name]) {
        const image = document.createElement("img");
        image.src = CFG.icons[name];
        node.appendChild(image);
    } else {
        node.textContent = (CFG.titles && CFG.titles[name]) || name;
    }
}
const menuControls = [
    { action: "back", x: 0.945, y: 0.075 },
    { action: "keyboard", x: 0.875, y: 0.075 }
];

function redraw() {
    if (!ui || !root) return;
    root.textContent = "";
    items = [];
    const playing = !!lockElement;
    if (!playing) {
        const side = Math.max(Math.min(window.innerWidth, window.innerHeight) * 0.085, 44);
        for (const m of menuControls) {
            const f = { x: m.x * window.innerWidth - side / 2, y: m.y * window.innerHeight - side / 2, w: side, h: side };
            const node = box("b menu", f);
            label(node, m.action);
            items.push({ kind: "button", action: m.action, f, node });
        }
        return;
    }
    if (hardware) return;
    let hasPause = false;
    const shown = CFG.layout.controls.filter(c => !c.hidden && (c.kind !== "button" || available(c.action)));
    // the tray needs its More button, and More needs something in the tray
    const hasMore = shown.some(c => c.action === "more" && !c.tray);
    const tucked = hasMore && shown.some(c => c.tray && c.action !== "more");
    for (const control of shown) {
        if (control.action === "more" ? !tucked || control.tray : control.tray && !tucked) continue;
        const f = frameOf(control);
        const opacity = T.opacity * (control.opacity === undefined ? 1 : control.opacity);
        const item = { kind: control.kind, action: control.action, tray: !!control.tray, f };
        if (control.kind === "joystick") {
            item.node = box("base", f);
            paint(item.node, "stick.frame");
            // the knob keeps its size against the ring, as in the pack
            const ring = CFG.pack && CFG.pack["stick.frame"], ball = CFG.pack && CFG.pack["stick.knob"];
            const part = ring && ball ? Math.min(Math.max(ball.w / ring.w, 0.2), 0.7) : 0.42;
            item.knob = box("k", { x: f.w * (1 - part) / 2, y: f.h * (1 - part) / 2, w: f.w * part, h: f.h * part }, item.node);
            paint(item.knob, "stick.knob");
        } else if (control.kind === "dpad") {
            item.node = box("", f);
            const c = f.w / 3;
            for (const [name, col, row] of [["up", 1, 0], ["left", 0, 1], ["sneak", 1, 1], ["right", 2, 1], ["down", 1, 2]]) {
                const cell = box("b", { x: col * c, y: row * c, w: c, h: c }, item.node);
                label(cell, name);
                if (name === "sneak") item.center = cell;
            }
        } else if (control.kind === "hotbar") {
            item.node = box("", f);
            if (!control.followsGame) for (let i = 0; i < 9; i++) {
                box("slot", { x: i * f.w / 9, y: 0, w: f.w / 9, h: f.h }, item.node).textContent = i + 1;
            }
        } else {
            if (control.action === "pause") hasPause = true;
            item.node = box("b", f);
            label(item.node, control.action);
        }
        item.node.style.opacity = opacity;
        if (item.tray) item.node.style.zIndex = 1; // over the other controls
        items.push(item);
    }
    // there must always be a way into the menu
    if (!hasPause) {
        const f = frameOf({ kind: "button", x: 0.5, y: 0.055, size: 0.075 });
        const node = box("b", f);
        label(node, "pause");
        items.push({ kind: "button", action: "pause", f, node });
    }
    // Swords block up to 1.8.9. The page can't see what is held, so the button stays while playing.
    if (CFG.blockButton && MINOR <= 8 && available("block")) {
        const attack = items.find(i => i.action === "attack" && !i.tray);
        const f = blockFrame(attack && attack.f);
        const node = box("b", f);
        label(node, "block");
        node.style.opacity = attack ? attack.node.style.opacity : T.opacity;
        items.push({ kind: "button", action: "block", f, node });
    }
    setTray(trayOpen);
}
/** Beside Attack if there is room, else the nearest spot that covers nothing. Without an Attack button,
 *  on the right (left-handed: the left). */
function blockFrame(attack) {
    const width = window.innerWidth, height = window.innerHeight, gap = 8;
    const side = attack ? attack.w : frameOf({ kind: "button", x: 0.5, y: 0.5, size: 0.12 }).w;
    const near = attack || { x: T.leftHanded ? gap : width - side - gap, y: height * 0.45, w: side, h: side };
    const taken = items.filter(i => !i.tray).map(i => i.f).concat(gameHotbar(width, height));
    const at = (x, y) => ({ x, y, w: side, h: side });
    const free = f => f.x >= 0 && f.y >= 0 && f.x + side <= width && f.y + side <= height
        && !taken.some(t => f.x < t.x + t.w && t.x < f.x + side && f.y < t.y + t.h && t.y < f.y + side);
    const beside = [at(near.x - side - gap, near.y), at(near.x, near.y - side - gap),
        at(near.x + near.w + gap, near.y), at(near.x, near.y + near.h + gap)];
    if (!attack) beside.unshift(at(near.x, near.y));
    let best = beside.find(free), nearest = Infinity;
    if (best) return best;
    for (let y = 0; y + side <= height; y += 8) {
        for (let x = 0; x + side <= width; x += 8) {
            const distance = Math.hypot(x - near.x, y - near.y);
            if (distance < nearest && free(at(x, y))) { best = at(x, y); nearest = distance; }
        }
    }
    return best || at(near.x, near.y);
}

function mount() {
    if (!ui || root || !document.body) return;
    const style = document.createElement("style");
    style.textContent = CSS;
    (document.head || document.documentElement).appendChild(style);
    root = document.createElement("div");
    root.id = "bt-touch";
    root.className = "bt-" + (CFG.pixelStyle ? "px-" + CFG.pixelStyle : T.style);
    document.documentElement.appendChild(root);
    redraw();
}

// ---------- touch ----------

const fingers = new Map();
// action: the game's name for its key (TouchAction.mapping without "key.")
const ACTION_KEYS = { jump: "jump", sneak: "sneak", flyDown: "sneak", sprint: "sprint", attack: "attack", use: "use",
    block: "use",
    inventory: "inventory", drop: "drop", swapOffhand: "swapOffhand", pickBlock: "pickItem", chat: "chat",
    command: "command", perspective: "togglePerspective", playerList: "playerlist", screenshot: "screenshot",
    advancements: "advancements", social: "otherPlayers", friends: "friends", quickActions: "quickActions",
    cinematic: "smoothCamera", highlightPlayers: "spectatorOutlines", spectatorEffects: "toggleSpectatorShaderEffects" };
// radialMenu and the like have no key at all
const KEYLESS = ["pause", "more", "hotbarPrevious", "hotbarNext"];
const HOLDS = ["jump", "flyDown", "attack", "use", "block", "playerList", "highlightPlayers"];
const TOGGLES = ["sneak", "sprint"];
const DOUBLE_TAP = 350;
let sneakTapped = -Infinity, pushedForward = -Infinity;

function codeFor(action) { return FIXED[action] || bindings[ACTION_KEYS[action]]; }
/** A button that would do nothing in this build isn't drawn. */
function available(action) { return KEYLESS.includes(action) || !!codeFor(action); }

function haptic() { if (T.haptics) post({ t: "haptic" }); }

function toggle(name) {
    if (toggled.has(name)) { toggled.delete(name); release(bindings[name]); }
    else { toggled.add(name); press(bindings[name]); }
    showLatched();
}
/** Latched keys stay lit; More lights up too while one is tucked away in its tray. */
function showLatched() {
    const tucked = items.some(i => i.tray && toggled.has(i.action));
    for (const item of items) {
        if (item.center) item.center.classList.toggle("on", toggled.has("sneak"));
        else if (item.action === "more") item.node.classList.toggle("on", trayOpen || tucked);
        else if (TOGGLES.includes(item.action)) item.node.classList.toggle("on", toggled.has(item.action));
    }
}
function setTray(open) {
    trayOpen = open;
    // shown and hidden in place: a redraw would pull the nodes out from under held fingers
    for (const item of items) if (item.tray) item.node.style.display = open ? "" : "none";
    showLatched();
}
/** One tap toggles, if the player chose that. Otherwise held while pressed; a double tap latches it
 *  on, and another lets go. */
function sneakDown(finger) {
    if (T.sneakToggles) { toggle("sneak"); return; }
    press(finger.code = bindings.sneak);
    const now = performance.now();
    if (now - sneakTapped < DOUBLE_TAP) { sneakTapped = -Infinity; toggle("sneak"); }
    else sneakTapped = now;
}

function buttonDown(finger, item) {
    const action = item.action;
    haptic();
    finger.action = action;
    finger.node = item.node;
    if (action === "sprint") { toggle(action); return; }
    if (action === "sneak") sneakDown(finger);
    item.node.classList.add("on");
    if (HOLDS.includes(action)) press(finger.code = codeFor(action));
}
/** Most actions fire as the finger lifts, so the keyboard may open (iPadOS wants a finished tap). */
function buttonUp(finger, cancelled) {
    const action = finger.action;
    if (finger.node) finger.node.classList.remove("on");
    if (finger.code) release(finger.code);
    showLatched();
    if (finger.code || HOLDS.includes(action) || TOGGLES.includes(action) || !action || cancelled) return;
    if (action === "back") tap("Escape");
    else if (action === "keyboard") openKeyboard();
    else if (action === "pause") pauseGame();
    else if (action === "hotbarPrevious") { dropBlock(); wheel(-100); }
    else if (action === "hotbarNext") { dropBlock(); wheel(100); }
    else if (action === "more") setTray(!trayOpen);
    else if (action === "chat" || action === "command") { tap(codeFor(action)); chatOpen = true; openKeyboard(); }
    else tap(codeFor(action));
}

/** Lets go of Block under a finger still on it: another slot was picked, or the button went away. */
function dropBlock() {
    for (const finger of fingers.values()) {
        if (finger.action !== "block" || !finger.code) continue;
        release(finger.code);
        finger.code = null;
        finger.node.classList.remove("on");
    }
}

/** Holds exactly `wanted` out of what this finger held before. */
function steer(finger, wanted) {
    const codes = wanted.map(name => bindings[name]).filter(Boolean);
    for (const code of finger.codes) if (!codes.includes(code)) release(code);
    for (const code of codes) if (!finger.codes.includes(code)) press(code);
    finger.codes = codes;
}
function stick(finger, x, y) {
    const item = finger.item, f = item.f, radius = f.w / 2;
    let dx = (x - f.x - radius) / radius, dy = (y - f.y - radius) / radius;
    const length = Math.hypot(dx, dy);
    if (length > 1) { dx /= length; dy /= length; }
    const wanted = [];
    if (length > 0.25) {
        const ux = dx / Math.hypot(dx, dy), uy = dy / Math.hypot(dx, dy);
        if (uy < -0.38) wanted.push("forward");
        if (uy > 0.38) wanted.push("back");
        if (ux < -0.38) wanted.push("left");
        if (ux > 0.38) wanted.push("right");
    }
    if (T.sprintLock) sprintLock(finger, length, wanted);
    steer(finger, wanted);
    item.knob.style.transform = `translate(${dx * radius * 0.6}px,${dy * radius * 0.6}px)`;
}
/** Pushing forward past the ring, or twice in quick succession, sprints until the thumb lifts. */
function sprintLock(finger, length, wanted) {
    let lock = false;
    if (length <= 0.25) finger.centred = true;
    else if (wanted.includes("forward")) {
        if (finger.centred) {
            finger.centred = false;
            const now = performance.now();
            lock = now - pushedForward < DOUBLE_TAP;
            pushedForward = now;
        }
        // far enough, or a little past the ring, so a full push alone only walks
        if (length > (T.sprintFar ? 0.85 : 1.15)) lock = true;
    }
    if (lock && !finger.sprinting) {
        finger.sprinting = true;
        finger.item.node.classList.add("on");
        haptic();
    }
    if (finger.sprinting) wanted.push("sprint");
}
function dpad(finger, x, y) {
    const f = finger.item.f;
    const col = Math.floor((x - f.x) / (f.w / 3)), row = Math.floor((y - f.y) / (f.h / 3));
    if (col === 1 && row === 1) { steer(finger, []); return; }
    const wanted = [];
    if (row <= 0) wanted.push("forward");
    if (row >= 2) wanted.push("back");
    if (col <= 0) wanted.push("left");
    if (col >= 2) wanted.push("right");
    steer(finger, wanted);
}

function hit(x, y) {
    // the open tray lies over the other controls, so it is asked first
    for (const inTray of trayOpen ? [true, false] : [false]) {
        for (let i = items.length - 1; i >= 0; i--) {
            if (!!items[i].tray !== inTray) continue;
            const f = items[i].f, pad = items[i].kind === "button" ? 6 : items[i].kind === "joystick" ? f.w * 0.15 : 0;
            if (x >= f.x - pad && x <= f.x + f.w + pad && y >= f.y - pad && y <= f.y + f.h + pad) return items[i];
        }
    }
    return null;
}

// ---------- hotbar ----------

function slotAt(f, x) { return Math.min(9, Math.max(1, Math.floor((x - f.x) / (f.w / 9)) + 1)); }

function began(touch) {
    const x = touch.clientX, y = touch.clientY;
    const finger = { startX: x, startY: y, x, y, time: performance.now(), codes: [], moved: false, centred: true };
    fingers.set(touch.identifier, finger);
    const item = hit(x, y);
    if (item) {
        finger.item = item;
        finger.kind = item.kind;
        if (item.kind === "button") buttonDown(finger, item);
        else if (item.kind === "joystick") { haptic(); stick(finger, x, y); }
        else if (item.kind === "dpad") {
            const col = Math.floor((x - item.f.x) / (item.f.w / 3)), row = Math.floor((y - item.f.y) / (item.f.h / 3));
            haptic();
            if (col === 1 && row === 1) {
                finger.kind = "middle";
                sneakDown(finger);
                if (finger.code) item.center.classList.add("on");
            } else dpad(finger, x, y);
        } else if (item.kind === "hotbar") {
            finger.slot = slotAt(item.f, x);
            haptic();
            dropBlock();
            tap("Digit" + finger.slot);
            // held still on its slot: drop, and keep the key down so the game can repeat
            finger.timer = nativeSetTimeout(() => {
                if (!bindings.drop) return;
                haptic();
                press(finger.code = bindings.drop);
            }, 500);
        }
    } else if (lockElement) {
        finger.kind = "look";
        const first = ![...fingers.values()].some(f => f !== finger && f.kind === "look");
        if (first && CFG.layout.worldGestures) finger.timer = nativeSetTimeout(() => {
            if (finger.moved) return;
            finger.holding = T.tapUses ? bindings.attack : bindings.use;
            haptic();
            press(finger.holding);
        }, 350);
    } else {
        const other = [...fingers.values()].find(f => f !== finger && f.kind === "cursor");
        if (other) {
            // a second finger in a menu: scroll with both
            clearTimeout(other.timer);
            if (other.dragging) mouseButton(0, false);
            other.dragging = false;
            other.kind = "scroll";
            finger.kind = "none";
        } else {
            finger.kind = "cursor";
            moveTo(x, y);
            finger.timer = nativeSetTimeout(() => { if (!finger.moved) { finger.consumed = true; haptic(); click(2); } }, 450);
        }
    }
}
function moved(touch) {
    const finger = fingers.get(touch.identifier);
    if (!finger) return;
    const x = touch.clientX, y = touch.clientY;
    const dx = x - finger.x, dy = y - finger.y;
    finger.x = x; finger.y = y;
    if (Math.hypot(x - finger.startX, y - finger.startY) > 10) finger.moved = true;
    if (finger.kind === "joystick") stick(finger, x, y);
    else if (finger.kind === "dpad") dpad(finger, x, y);
    else if (finger.kind === "hotbar") {
        const slot = slotAt(finger.item.f, x);
        if (slot === finger.slot) return;
        // sliding picks a slot, and never drops from it
        clearTimeout(finger.timer);
        release(finger.code);
        finger.code = null;
        finger.slot = slot;
        haptic();
        dropBlock();
        tap("Digit" + slot);
    } else if (finger.kind === "look" || (finger.kind === "button" && ["attack", "use", "block"].includes(finger.action))) {
        look(dx * 2.2 * T.sensitivity, dy * 2.2 * T.sensitivity * (T.invertY ? -1 : 1));
    } else if (finger.kind === "cursor" && finger.moved && !finger.consumed) {
        if (!finger.dragging) {
            finger.dragging = true;
            clearTimeout(finger.timer);
            moveTo(finger.startX, finger.startY);
            mouseButton(0, true);
        }
        moveTo(x, y);
    } else if (finger.kind === "scroll") {
        finger.scrolled = (finger.scrolled || 0) + dy;
        while (Math.abs(finger.scrolled) >= 30) {
            const step = Math.sign(finger.scrolled);
            wheel(-100 * step);
            finger.scrolled -= 30 * step;
        }
    }
}
function ended(touch, cancelled) {
    const finger = fingers.get(touch.identifier);
    if (!finger) return;
    fingers.delete(touch.identifier);
    clearTimeout(finger.timer);
    if (finger.kind === "button") {
        buttonUp(finger, cancelled);
        if (finger.item.tray) setTray(false);
    } else if (finger.kind === "joystick" || finger.kind === "dpad") {
        steer(finger, []);
        if (finger.item.knob) {
            finger.item.knob.style.transform = "";
            finger.item.node.classList.remove("on");
        }
    } else if (finger.kind === "middle") {
        release(finger.code);
        showLatched();
    } else if (finger.kind === "hotbar") {
        release(finger.code);
    } else if (finger.kind === "look") {
        if (finger.holding) release(finger.holding);
        else if (!cancelled && !finger.moved && CFG.layout.worldGestures && performance.now() - finger.time < 300) {
            tap(T.tapUses ? bindings.use : bindings.attack);
        }
    } else if (finger.kind === "cursor") {
        if (finger.dragging) mouseButton(0, false);
        else if (!cancelled && !finger.consumed) {
            forgetTyped(); // the tap may have moved to another of the game's fields
            click(0);
        }
    }
}

/** Lets go of everything: the screen changed under the player's fingers. */
function letGo() {
    for (const finger of fingers.values()) clearTimeout(finger.timer);
    fingers.clear();
    for (const code of [...held.keys()]) { held.set(code, 1); release(code); }
    if (pointer.buttons) for (const button of [0, 1, 2]) mouseButton(button, false);
    toggled.clear();
    trayOpen = false;
}

function pageControl(node) {
    return node && node.closest && node.closest("button,input,textarea,select,a,label,[role=button]");
}
if (ui) {
    // first in line, so the game never sees a touch and keeps its own touch screen mode off
    const handlers = { touchstart: began, touchmove: moved, touchend: t => ended(t, false), touchcancel: t => ended(t, true) };
    for (const [type, handle] of Object.entries(handlers)) {
        window.addEventListener(type, e => {
            e.stopImmediatePropagation();
            if (pageControl(e.target)) return; // the page's own buttons and fields still work
            e.preventDefault();
            if (hardware && type === "touchstart") setHardware(false);
            for (const touch of e.changedTouches) handle(touch);
        }, { capture: true, passive: false });
    }
    for (const type of ["pointerdown", "pointermove", "pointerup", "pointercancel"]) {
        window.addEventListener(type, e => { if (e.pointerType === "touch") e.stopImmediatePropagation(); }, true);
    }
    Object.defineProperty(Navigator.prototype, "maxTouchPoints", { configurable: true, get: () => 0 });
    window.addEventListener("resize", redraw);
    document.addEventListener("visibilitychange", () => { if (document.hidden) dropBlock(); });
    if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", mount, { once: true });
    else mount();
}
lockListeners.push(on => {
    letGo();
    if (on) { chatOpen = false; closeKeyboard(); }
    pointer.x = window.innerWidth / 2; pointer.y = window.innerHeight / 2;
    mount();
    redraw();
    if (on) refreshBindings();
});

/** The player may have changed their keys in the menu just closed. */
async function refreshBindings() {
    try {
        const found = await readOptions(CFG.namespace);
        if (found) { setBindings(found); redraw(); }
    } catch (e) { /* keep what we had */ }
}
async function readOptions(namespace) {
    const stored = localStorage.getItem(namespace + ".g");
    if (!stored) return null;
    const bytes = Uint8Array.from(atob(stored), c => c.charCodeAt(0));
    const text = await new Response(new Blob([bytes]).stream().pipeThrough(new DecompressionStream("gzip"))).text();
    const found = { keys: {}, guiScale: 0 };
    for (const line of text.split("\n")) {
        const at = line.indexOf(":");
        if (at < 0) continue;
        const name = line.slice(0, at), value = line.slice(at + 1).trim();
        if (name.startsWith("key_key.")) found.keys[name.slice(8)] = value;
        else if (name === "guiScale") found.guiScale = Number(value) || 0;
    }
    return found;
}

// ---------- hardware mouse (the app locks the iPad pointer and forwards what it does) ----------

let nativeMouse = false;
for (const type of ["mousedown", "mouseup", "mousemove", "wheel", "click"]) {
    window.addEventListener(type, e => {
        if (e.isTrusted && nativeMouse && lockElement) { e.stopImmediatePropagation(); e.preventDefault(); }
    }, { capture: true, passive: false });
}

// ---------- controllers ----------

// Eaglercraft has no controller support of its own, so Blockintouch maps one to keys and mouse.
// Switched off in the installation's settings, the page sees the controller itself instead.
if (CFG.gamepad && navigator.getGamepads) {
    const readPads = navigator.getGamepads.bind(navigator);
    navigator.getGamepads = () => [];
    let running = false, before = [];
    const pad = { code: [], cursor: null, last: 0 };
    const stickCodes = { item: null, codes: [] };
    const wheelButtons = { 4: -100, 5: 100 };
    const playing = { 0: "jump", 6: "use", 7: "attack" };
    const taps = { 3: "inventory", 8: "togglePerspective", 2: "swapOffhand", 13: "drop", 14: "pickItem", 15: "chat", 12: "togglePerspective" };
    const curve = v => Math.abs(v) < 0.15 ? 0 : v * Math.abs(v);
    function button(index, down) {
        const inGame = !!lockElement;
        if (index === 9) { if (down) inGame ? pauseGame() : tap("Escape"); return; }
        if (!down) {
            if (pad.code[index]) { release(pad.code[index]); pad.code[index] = null; }
            return;
        }
        if (inGame) {
            if (playing[index]) press(pad.code[index] = bindings[playing[index]]);
            else if (index === 1 || index === 11) toggle("sneak");
            else if (index === 10) toggle("sprint");
            else if (wheelButtons[index]) wheel(wheelButtons[index]);
            else if (taps[index]) tap(bindings[taps[index]]);
        } else {
            if (index === 0) press(pad.code[index] = "Mouse0");
            else if (index === 2) press(pad.code[index] = "Mouse2");
            else if (index === 1) tap("Escape");
            else if (index === 3) tap(bindings.inventory);
            else if (wheelButtons[index]) wheel(wheelButtons[index]);
        }
    }
    function poll(now) {
        const device = Array.from(readPads()).find(p => p && p.connected);
        if (!device) { running = false; steer(stickCodes, []); return; }
        const elapsed = Math.min((now - pad.last) / 1000, 0.05);
        pad.last = now;
        let used = false;
        device.buttons.forEach((b, i) => {
            const down = b.pressed || b.value > 0.5;
            used = used || down;
            if (down !== !!before[i]) button(i, down);
            before[i] = down;
        });
        const [lx = 0, ly = 0, rx = 0, ry = 0] = device.axes;
        used = used || Math.hypot(lx, ly) > 0.3 || Math.hypot(rx, ry) > 0.3;
        if (used && T.hideWithHardware) setHardware(true);
        const wanted = [];
        if (lockElement) {
            if (ly < -0.4) wanted.push("forward");
            if (ly > 0.4) wanted.push("back");
            if (lx < -0.4) wanted.push("left");
            if (lx > 0.4) wanted.push("right");
            look(curve(rx) * 1500 * T.sensitivity * elapsed, curve(ry) * 1100 * T.sensitivity * elapsed * (T.invertY ? -1 : 1));
        } else {
            const dx = curve(lx) + curve(rx), dy = curve(ly) + curve(ry);
            if (dx || dy) {
                moveTo(Math.min(Math.max(pointer.x + dx * 700 * elapsed, 0), window.innerWidth - 1),
                       Math.min(Math.max(pointer.y + dy * 700 * elapsed, 0), window.innerHeight - 1));
                showCursor();
            }
        }
        steer(stickCodes, wanted);
        nativeRAF(poll);
    }
    function showCursor() {
        if (!pad.cursor) {
            pad.cursor = document.createElement("div");
            pad.cursor.style.cssText = "position:fixed;width:14px;height:14px;margin:-7px;border:3px solid #fff;border-radius:50%;"
                + "box-shadow:0 0 3px #000;pointer-events:none;z-index:2147483001";
            document.documentElement.appendChild(pad.cursor);
        }
        pad.cursor.style.display = "block";
        pad.cursor.style.left = pointer.x + "px";
        pad.cursor.style.top = pointer.y + "px";
    }
    lockListeners.push(on => { if (on && pad.cursor) pad.cursor.style.display = "none"; });
    const start = () => { if (!running) { running = true; pad.last = performance.now(); nativeRAF(poll); } };
    for (const type of ["gamepadconnected", "gamepaddisconnected"]) {
        window.addEventListener(type, e => { e.stopImmediatePropagation(); start(); }, true);
    }
    start();
}

// ---------- frame rate and memory, when asked for ----------

let memoryText = "";
if (CFG.fps) {
    let gameFrames = 0, screenFrames = 0, lastStamp = -1, since = performance.now();
    window.requestAnimationFrame = callback => nativeRAF(stamp => {
        if (stamp !== lastStamp) { lastStamp = stamp; gameFrames++; }
        callback(stamp);
    });
    const meter = document.createElement("div");
    meter.id = "bt-fps";
    const tick = now => {
        screenFrames++;
        if (now - since >= 1000) {
            const per = count => Math.round(count * 1000 / (now - since));
            meter.textContent = (gameFrames ? per(gameFrames) + " fps · " : "") + per(screenFrames) + " Hz"
                + (memoryText ? "\n" + memoryText : "");
            if (!meter.isConnected && document.body) {
                if (!ui) { const style = document.createElement("style"); style.textContent = CSS; document.head.appendChild(style); }
                document.documentElement.appendChild(meter);
            }
            gameFrames = screenFrames = 0;
            since = now;
        }
        nativeRAF(tick);
    };
    nativeRAF(tick);
}

// ---------- what the app may ask of the page ----------

Object.defineProperty(window, "__btNative", {
    value: Object.freeze({
        look: (dx, dy) => look(dx * T.sensitivity, dy * T.sensitivity * (T.invertY ? -1 : 1)),
        button: (button, down) => mouseButton(button, down),
        wheel: delta => wheel(delta),
        mouse: active => { nativeMouse = active; if (active && T.hideWithHardware) setHardware(true); },
        pause: () => pauseGame(),
        resumeAudio: () => resumeAudio(),
        memory: text => { memoryText = text; },
        keyboard: top => moveTypingBar(top)
    })
});
document.documentElement && document.documentElement.style.setProperty("--bt-accent", CFG.touch.accent);
if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", () => document.documentElement.style.setProperty("--bt-accent", CFG.touch.accent), { once: true });
}

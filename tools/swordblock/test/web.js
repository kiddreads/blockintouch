// The web player's Block button, run against a stand-in page.   node tools/swordblock/test/web.js
"use strict";
const fs = require("fs");
const path = require("path");
const vm = require("vm");
const assert = require("assert");

const resources = path.join(__dirname, "../../../Resources");
const source = ["web-bridge.js", "web-controls.js"].map(f => fs.readFileSync(path.join(resources, f), "utf8")).join("\n");

function page(config) {
    const events = [], handlers = {}, documentHandlers = {};
    class Node {
        constructor(tag) {
            this.tag = tag; this.children = []; this.style = { setProperty() {} }; this.names = new Set(); this.isConnected = true;
            this.classList = {
                add: n => this.names.add(n), remove: n => this.names.delete(n), contains: n => this.names.has(n),
                toggle: (n, on) => on ? this.names.add(n) : this.names.delete(n)
            };
        }
        set textContent(text) { this.text = text; if (!text) this.children = []; }
        get textContent() { return this.text; }
        set className(name) { this.names = new Set(String(name).split(" ")); }
        appendChild(child) { this.children.push(child); return child; }
        append(...nodes) { nodes.forEach(n => this.appendChild(n)); }
        setAttribute() {}
        addEventListener() {}
        remove() {}
        dispatchEvent(event) { events.push(event); return true; }
        getContext() { return { fillRect() {} }; }
    }
    class Element {}
    class Document {}
    class Event { constructor(type, options) { Object.assign(this, options); this.type = type; } }
    const html = new Node("html"), body = new Node("body");
    const document = Object.assign(new Document(), {
        readyState: "complete", hidden: false, documentElement: html, head: new Node("head"), body,
        createElement: tag => new Node(tag), querySelector: () => new Node("meta"), querySelectorAll: () => [],
        addEventListener: (type, f) => (documentHandlers[type] = documentHandlers[type] || []).push(f),
        dispatchEvent: () => true, exitPointerLock: null
    });
    const context = {
        document, Element, Document, Event, KeyboardEvent: Event, MouseEvent: Event, WheelEvent: Event,
        Navigator: class {}, navigator: {}, HTMLInputElement: class {}, console: { warn() {}, error() {}, log() {} },
        innerWidth: 1180, innerHeight: 820, devicePixelRatio: 2, performance: { now: () => 0 },
        setTimeout: () => 1, clearTimeout: () => {}, requestAnimationFrame: () => 1,
        addEventListener: (type, f) => (handlers[type] = handlers[type] || []).push(f)
    };
    context.window = context;
    vm.createContext(context);
    vm.runInContext(`(function (CFG) {\n${source}\n})(${JSON.stringify(config)})`, context);
    document.exitPointerLock = Document.prototype.exitPointerLock;

    const touch = (type, id, x, y) => (handlers[type] || []).forEach(f => f({
        changedTouches: [{ identifier: id, clientX: x, clientY: y }], target: null,
        preventDefault() {}, stopImmediatePropagation() {}
    }));
    const root = () => html.children.find(n => n.id === "bt-touch");
    const find = icon => root().children.find(n => n.children.some(c => c.src === "data:" + icon));
    const rect = n => ({ x: parseFloat(n.style.left), y: parseFloat(n.style.top), w: parseFloat(n.style.width), h: parseFloat(n.style.height) });
    const middle = icon => { const r = rect(find(icon)); return [r.x + r.w / 2, r.y + r.h / 2]; };
    return {
        context, find, rect, middle, touch,
        play: () => Element.prototype.requestPointerLock.call(body),
        menu: () => document.exitPointerLock(),
        background: () => { document.hidden = true; (documentHandlers.visibilitychange || []).forEach(f => f()); },
        /** The mouse and key events since the last call. */
        take() {
            return events.splice(0).filter(e => e.type !== "mousemove")
                .map(e => e.type.startsWith("key") ? e.type + " " + e.code : e.type + " " + e.button);
        },
        moves: () => events.filter(e => e.type === "mousemove" && (e.movementX || e.movementY)).length
    };
}

const button = (action, x, y) => ({ kind: "button", action, x, y, size: 0.14 });
function config(over) {
    const icons = {};
    for (const name of ["attack", "use", "jump", "block", "pause", "hotbarNext"]) icons[name] = "data:" + name;
    return Object.assign({
        version: "1.8.8", blockButton: true, namespace: "t", debug: false, servers: [], relays: [], icons, titles: {},
        pixelStyle: "", ownControls: false, gamepad: false, fps: false,
        touch: { style: "chunky", accent: "#3c8527", opacity: 0.8, buttonScale: 1, leftHanded: false, sensitivity: 1,
            invertY: false, haptics: false, hideWithHardware: true, tapUses: false, sprintLock: false, sneakToggles: false },
        layout: { worldGestures: false, controls: [
            button("attack", 0.775, 0.69), button("use", 0.917, 0.81), button("jump", 0.917, 0.34),
            button("hotbarNext", 0.1, 0.3), { kind: "hotbar", action: "hotbar", x: 0.5, y: 0.95, size: 0.08, followsGame: true }
        ] }
    }, over);
}

const near = (a, b) => assert(Math.abs(a - b) < 0.01, a + " is not " + b);
let passed = 0;
function check(name, body) { body(); passed++; console.log("ok", name); }
function playing(over) { const p = page(config(over)); p.play(); p.take(); return p; }

check("sits beside Attack, covering nothing", () => {
    const p = playing();
    const block = p.rect(p.find("block")), attack = p.rect(p.find("attack"));
    near(block.y, attack.y);
    near(block.x + block.w + 8, attack.x);
    near(block.w, attack.w);
    for (const other of ["attack", "use", "jump", "hotbarNext"].map(n => p.rect(p.find(n)))) {
        assert(block.x >= other.x + other.w || other.x >= block.x + block.w
            || block.y >= other.y + other.h || other.y >= block.y + block.h, "overlap");
    }
});

check("goes elsewhere when that spot is taken", () => {
    const over = config();
    over.layout.controls.push(button("jump", 0.66, 0.69));
    const p = page(over);
    p.play();
    const block = p.rect(p.find("block")), attack = p.rect(p.find("attack"));
    near(block.x, attack.x);
    near(block.y + block.h + 8, attack.y);
});

check("press holds right mouse, release lets go, no extra click", () => {
    const p = playing();
    p.touch("touchstart", 1, ...p.middle("block"));
    assert.deepStrictEqual(p.take(), ["mousedown 2"]);
    p.touch("touchend", 1, ...p.middle("block"));
    assert.deepStrictEqual(p.take(), ["mouseup 2"]);
});

check("a cancelled finger lets go", () => {
    const p = playing();
    p.touch("touchstart", 1, ...p.middle("block"));
    p.touch("touchcancel", 1, ...p.middle("block"));
    assert.deepStrictEqual(p.take(), ["mousedown 2", "mouseup 2"]);
});

check("with Attack at the same time (block-hitting), either released first", () => {
    const p = playing();
    p.touch("touchstart", 1, ...p.middle("block"));
    p.touch("touchstart", 2, ...p.middle("attack"));
    p.touch("touchend", 2, ...p.middle("attack"));
    p.touch("touchstart", 3, ...p.middle("attack"));
    p.touch("touchend", 1, ...p.middle("block"));
    p.touch("touchend", 3, ...p.middle("attack"));
    assert.deepStrictEqual(p.take(), ["mousedown 2", "mousedown 0", "mouseup 0", "mousedown 0", "mouseup 2", "mouseup 0"]);
});

check("the same finger looks around", () => {
    const p = playing();
    const [x, y] = p.middle("block");
    p.touch("touchstart", 1, x, y);
    p.touch("touchmove", 1, x - 40, y - 10);
    assert(p.moves() > 0);
    p.touch("touchend", 1, x - 40, y - 10);
    assert.deepStrictEqual(p.take(), ["mousedown 2", "mouseup 2"]);
});

check("shared with Use: held until both are up", () => {
    const p = playing();
    p.touch("touchstart", 1, ...p.middle("block"));
    p.touch("touchstart", 2, ...p.middle("use"));
    p.touch("touchend", 1, ...p.middle("block"));
    assert.deepStrictEqual(p.take(), ["mousedown 2"]);
    p.touch("touchend", 2, ...p.middle("use"));
    assert.deepStrictEqual(p.take(), ["mouseup 2"]);
});

check("picking another slot lets go, and the lift adds nothing", () => {
    const p = playing();
    p.touch("touchstart", 1, ...p.middle("block"));
    p.touch("touchstart", 2, ...p.middle("hotbarNext"));
    p.touch("touchend", 2, ...p.middle("hotbarNext"));
    assert.deepStrictEqual(p.take(), ["mousedown 2", "mouseup 2", "wheel undefined"]);
    p.touch("touchstart", 3, 590, 815); // the game's hotbar
    p.touch("touchend", 3, 590, 815);
    p.take();
    p.touch("touchend", 1, ...p.middle("block"));
    assert.deepStrictEqual(p.take(), []);
});

for (const [name, what] of [["a menu opening", p => p.menu()], ["the app going to the background", p => p.background()],
    ["the buttons hiding for a mouse", p => p.context.__btNative.mouse(true)]]) {
    check(name + " lets go", () => {
        const p = playing();
        p.touch("touchstart", 1, ...p.middle("block"));
        p.take();
        what(p);
        assert.deepStrictEqual(p.take().filter(e => e.startsWith("mouse")), ["mouseup 2"]);
        p.touch("touchend", 1, 10, 10);
        assert.deepStrictEqual(p.take(), []);
    });
}

check("follows a rebound Use key", () => {
    const p = playing({ options: { keys: { use: "47" } } }); // LWJGL 47 is V
    p.touch("touchstart", 1, ...p.middle("block"));
    p.touch("touchend", 1, ...p.middle("block"));
    assert.deepStrictEqual(p.take().filter(e => !e.startsWith("keypress")), ["keydown KeyV", "keyup KeyV"]);
});

check("off when switched off, and for builds newer than 1.8", () => {
    assert(!playing({ blockButton: false }).find("block"));
    assert(!playing({ version: "1.12.2" }).find("block"));
    assert(playing({ version: "1.5.2" }).find("block"));
});

check("not in menus", () => {
    const p = playing();
    p.menu();
    assert(!p.find("block"));
});

console.log(passed + " checks passed");

// Java (Web) saves. Runs on an empty page of the game's origin, never beside a running game's own
// code: it writes the player's name and settings before a start, and reads and writes the
// browser storage (IndexedDB and localStorage) for export, import and backups.
"use strict";
(function () {
    // ---------- base64 and gzip ----------

    function toBase64(bytes) {
        let text = "";
        for (let i = 0; i < bytes.length; i += 0x8000) text += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
        return btoa(text);
    }
    const fromBase64 = text => Uint8Array.from(atob(text), c => c.charCodeAt(0));
    async function pipe(bytes, stream) {
        return new Uint8Array(await new Response(new Blob([bytes]).stream().pipeThrough(stream)).arrayBuffer());
    }
    const gzip = bytes => pipe(bytes, new CompressionStream("gzip"));
    const gunzip = bytes => pipe(bytes, new DecompressionStream("gzip"));

    // ---------- NBT, as far as the game's profile needs it ----------
    // A tag is {t, v}; a compound's v is a Map; a list is {t:9, of, v: [values]}.

    function readNBT(bytes) {
        const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
        let at = 0;
        const u8 = () => view.getUint8(at++);
        const i32 = () => { const v = view.getInt32(at); at += 4; return v; };
        const text = () => {
            const length = view.getUint16(at);
            at += 2;
            const v = new TextDecoder().decode(bytes.subarray(at, at + length));
            at += length;
            return v;
        };
        const take = n => { if (n < 0 || at + n > bytes.length) throw new Error("bad data"); const v = bytes.slice(at, at + n); at += n; return v; };
        function value(type, depth) {
            if (depth > 32) throw new Error("bad data");
            switch (type) {
                case 1: return take(1);
                case 2: return take(2);
                case 3: return i32();
                case 4: return take(8);
                case 5: return take(4);
                case 6: return take(8);
                case 7: return take(i32());
                case 8: return text();
                case 9: {
                    const of = u8(), count = i32(), list = [];
                    for (let i = 0; i < count; i++) list.push(value(of, depth + 1));
                    return { of, list };
                }
                case 10: {
                    const map = new Map();
                    for (let t = u8(); t !== 0; t = u8()) {
                        const name = text();
                        map.set(name, { t, v: value(t, depth + 1) });
                    }
                    return map;
                }
                case 11: return take(i32() * 4);
                case 12: return take(i32() * 8);
                default: throw new Error("bad data");
            }
        }
        if (u8() !== 10) throw new Error("bad data");
        text();
        return value(10, 0);
    }

    function writeNBT(root) {
        const out = [];
        const u8 = v => out.push(v & 255);
        const u16 = v => { u8(v >> 8); u8(v); };
        const i32 = v => { u16(v >>> 16); u16(v & 65535); };
        const raw = bytes => { for (const b of bytes) out.push(b); };
        const text = v => { const bytes = new TextEncoder().encode(v); u16(bytes.length); raw(bytes); };
        function value(type, v) {
            switch (type) {
                case 3: i32(v); break;
                case 7: i32(v.length); raw(v); break;
                case 8: text(v); break;
                case 9: u8(v.of); i32(v.list.length); v.list.forEach(x => value(v.of, x)); break;
                case 10: for (const [name, tag] of v) { u8(tag.t); text(name); value(tag.t, tag.v); } u8(0); break;
                case 11: i32(v.length / 4); raw(v); break;
                case 12: i32(v.length / 8); raw(v); break;
                default: raw(v); // byte, short, long, float, double: kept as their bytes
            }
        }
        u8(10);
        text("");
        value(10, root);
        return Uint8Array.from(out);
    }

    // ---------- before a start ----------

    const stored = async key => {
        const value = localStorage.getItem(key);
        return value ? gunzip(fromBase64(value)) : null;
    };
    const store = async (key, bytes) => localStorage.setItem(key, toBase64(await gzip(bytes)));

    /** The player's name and, when it changed, their skin, in the profile the game reads. */
    async function seedProfile(ns, name, skin, model) {
        const key = ns + ".p";
        let profile = null;
        try {
            const bytes = await stored(key);
            if (bytes) profile = readNBT(bytes);
        } catch (e) { return; } // not a format we know: leave it alone
        const fresh = !profile;
        if (fresh) {
            profile = new Map([
                ["presetSkin", { t: 3, v: 0 }], ["customSkin", { t: 3, v: -1 }],
                ["presetCape", { t: 3, v: 0 }], ["customCape", { t: 3, v: -1 }],
                ["username", { t: 8, v: name }],
                ["skins", { t: 9, v: { of: 10, list: [] } }], ["capes", { t: 9, v: { of: 10, list: [] } }]
            ]);
        }
        if (name) profile.set("username", { t: 8, v: name });
        // only when the account's skin is new here, so a skin picked in the game stays picked
        const stamp = skin ? model + ":" + skin.slice(0, 64) + ":" + await digest(skin) : "";
        if (skin && localStorage.getItem("bt.skin." + ns) !== stamp) {
            let skins = profile.get("skins");
            if (!skins || skins.t !== 9 || (skins.v.of !== 10 && skins.v.list.length)) skins = { t: 9, v: { of: 10, list: [] } };
            skins.v.of = 10;
            const entry = new Map([["name", { t: 8, v: "Blockintouch" }], ["data", { t: 7, v: fromBase64(skin) }], ["model", { t: 1, v: [model] }]]);
            let index = skins.v.list.findIndex(s => s.get("name") && s.get("name").v === "Blockintouch");
            if (index < 0) index = skins.v.list.push(entry) - 1;
            else skins.v.list[index] = entry;
            profile.set("skins", skins);
            profile.set("customSkin", { t: 3, v: index });
            localStorage.setItem("bt.skin." + ns, stamp);
        }
        await store(key, writeNBT(profile));
    }
    async function digest(text) {
        const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)));
        return toBase64(hash);
    }

    /** Render distance and frame limit, written only when the player changed them here. */
    async function seedOptions(ns, renderDistance, maxFps) {
        const stamp = renderDistance + "," + maxFps;
        if ((localStorage.getItem("bt.options." + ns) || "0,0") === stamp) return;
        const wanted = {};
        if (renderDistance > 0) wanted.renderDistance = renderDistance;
        if (maxFps > 0) wanted.maxFps = maxFps;
        let lines = [];
        try {
            const bytes = await stored(ns + ".g");
            if (bytes) lines = new TextDecoder().decode(bytes).split("\n").filter(l => l.length);
        } catch (e) { return; }
        for (const [name, value] of Object.entries(wanted)) {
            lines = lines.filter(l => !l.startsWith(name + ":"));
            lines.push(name + ":" + value);
        }
        if (lines.length) await store(ns + ".g", new TextEncoder().encode(lines.join("\n") + "\n"));
        localStorage.setItem("bt.options." + ns, stamp);
    }

    /** Returns the key bindings, so the touch controls start out right. */
    async function prepare(a) {
        const ns = a.namespace;
        if (navigator.storage && navigator.storage.persist) navigator.storage.persist().catch(() => {});
        if (a.username || a.skin) await seedProfile(ns, a.username || "", a.skin || "", a.model || 0);
        await seedOptions(ns, a.renderDistance || 0, a.maxFps || 0);
        // the game keeps its own copy of the relay list, which would win over the player's new one
        const relays = a.relays || "";
        if ((localStorage.getItem("bt.relays." + ns) || "") !== relays) {
            localStorage.removeItem(ns + ".r");
            localStorage.setItem("bt.relays." + ns, relays);
        }
        const found = { keys: {}, guiScale: 0 };
        try {
            const bytes = await stored(ns + ".g");
            for (const line of bytes ? new TextDecoder().decode(bytes).split("\n") : []) {
                const at = line.indexOf(":");
                if (line.startsWith("key_key.")) found.keys[line.slice(8, at)] = line.slice(at + 1).trim();
                else if (line.startsWith("guiScale:")) found.guiScale = Number(line.slice(at + 1)) || 0;
            }
        } catch (e) { /* defaults */ }
        return found;
    }

    // ---------- values <-> JSON ----------

    async function encode(value) {
        if (value === null || typeof value === "string" || typeof value === "boolean") return value;
        if (typeof value === "number") return Number.isFinite(value) ? value : { $n: String(value) };
        if (value === undefined) return { $u: 1 };
        if (typeof value === "bigint") return { $big: String(value) };
        if (value instanceof ArrayBuffer) return { $ab: toBase64(new Uint8Array(value)) };
        if (ArrayBuffer.isView(value)) {
            return { $ta: value.constructor.name, $d: toBase64(new Uint8Array(value.buffer, value.byteOffset, value.byteLength)) };
        }
        if (value instanceof Blob) return { $blob: value.type, $d: toBase64(new Uint8Array(await value.arrayBuffer())) };
        if (value instanceof Date) return { $date: value.getTime() };
        if (Array.isArray(value)) { const out = []; for (const item of value) out.push(await encode(item)); return out; }
        if (value instanceof Map) return { $map: await encode(Array.from(value.entries())) };
        if (value instanceof Set) return { $set: await encode(Array.from(value)) };
        const out = {};
        let tagged = false;
        for (const [key, item] of Object.entries(value)) { out[key] = await encode(item); tagged = tagged || key.startsWith("$"); }
        return tagged ? { $obj: out } : out;
    }
    const VIEWS = { Int8Array, Uint8Array, Uint8ClampedArray, Int16Array, Uint16Array, Int32Array, Uint32Array,
        Float32Array, Float64Array, BigInt64Array, BigUint64Array, DataView };
    function plain(value) {
        const out = {};
        for (const [key, item] of Object.entries(value)) out[key] = decode(item);
        return out;
    }
    function decode(value) {
        if (value === null || typeof value !== "object") return value;
        if (Array.isArray(value)) return value.map(decode);
        if ("$n" in value) return Number(value.$n);
        if ("$u" in value) return undefined;
        if ("$big" in value) return BigInt(value.$big);
        if ("$ab" in value) return fromBase64(value.$ab).buffer;
        if ("$ta" in value) return new (VIEWS[value.$ta] || Uint8Array)(fromBase64(value.$d).buffer);
        if ("$blob" in value) return new Blob([fromBase64(value.$d)], { type: value.$blob });
        if ("$date" in value) return new Date(value.$date);
        if ("$map" in value) return new Map(decode(value.$map));
        if ("$set" in value) return new Set(decode(value.$set));
        if ("$obj" in value) return plain(value.$obj);
        return plain(value);
    }

    // ---------- IndexedDB ----------

    const done = request => new Promise((ok, fail) => { request.onsuccess = () => ok(request.result); request.onerror = () => fail(request.error); });
    const finished = tx => new Promise((ok, fail) => { tx.oncomplete = () => ok(); tx.onerror = tx.onabort = () => fail(tx.error); });
    const open = name => done(indexedDB.open(name));

    async function databases() {
        return (await indexedDB.databases()).map(d => d.name).filter(Boolean).sort();
    }
    function schema(db) {
        const stores = Array.from(db.objectStoreNames);
        if (!stores.length) return [];
        const tx = db.transaction(stores, "readonly");
        return stores.map(name => {
            const store = tx.objectStore(name);
            return {
                name, keyPath: store.keyPath, autoIncrement: store.autoIncrement,
                indexes: Array.from(store.indexNames, n => {
                    const index = store.index(n);
                    return { name: n, keyPath: index.keyPath, unique: index.unique, multiEntry: index.multiEntry };
                })
            };
        });
    }
    /** Calls `each` with [key, value] batches, one short transaction per batch. */
    async function walk(db, name, each) {
        let after;
        for (;;) {
            const tx = db.transaction(name, "readonly");
            const store = tx.objectStore(name);
            const range = after === undefined ? undefined : IDBKeyRange.lowerBound(after, true);
            const [keys, values] = await Promise.all([done(store.getAllKeys(range, 100)), done(store.getAll(range, 100))]);
            if (!keys.length) return;
            await each(keys.map((key, i) => [key, values[i]]));
            after = keys[keys.length - 1];
        }
    }
    const pathOf = (key, value) => value && typeof value.path === "string" ? value.path : typeof key === "string" ? key : null;

    /** Sends one message to the app and waits, so a large world never piles up in memory. */
    async function emit(message) {
        await window.webkit.messageHandlers.btSave.postMessage(JSON.stringify(message));
    }
    async function emitRecords(db, store, records) {
        let chunk = [], size = 0;
        for (const [key, value] of records) {
            const encoded = [await encode(key), await encode(value)];
            chunk.push(encoded);
            size += JSON.stringify(encoded).length;
            if (size > 4000000) { await emit({ type: "records", db, store, records: chunk }); chunk = []; size = 0; }
        }
        if (chunk.length) await emit({ type: "records", db, store, records: chunk });
    }

    /** Everything, or only the records of one world. */
    async function dump(world) {
        if (!world) {
            const items = {};
            for (let i = 0; i < localStorage.length; i++) { const k = localStorage.key(i); items[k] = localStorage.getItem(k); }
            await emit({ type: "local", items });
        }
        for (const name of world ? [world.db] : await databases()) {
            const db = await open(name);
            try {
                const stores = schema(db).filter(s => !world || s.name === world.store);
                await emit({ type: "db", name, version: db.version, stores });
                for (const s of stores) {
                    await walk(db, s.name, async records => {
                        if (world) records = records.filter(([k, v]) => (pathOf(k, v) || "").startsWith(world.prefix));
                        await emitRecords(name, s.name, records);
                    });
                }
            } finally { db.close(); }
        }
        if (world) await emit({ type: "world", db: world.db, store: world.store, prefix: world.prefix, name: world.name });
        return true;
    }

    /** The folders holding a level.dat. */
    async function worlds() {
        const found = [];
        for (const name of await databases()) {
            const db = await open(name);
            try {
                for (const store of Array.from(db.objectStoreNames)) {
                    let after;
                    for (;;) {
                        const tx = db.transaction(store, "readonly");
                        const range = after === undefined ? undefined : IDBKeyRange.lowerBound(after, true);
                        const keys = await done(tx.objectStore(store).getAllKeys(range, 500));
                        if (!keys.length) break;
                        for (const key of keys) {
                            const path = typeof key === "string" ? key : Array.isArray(key) && typeof key[0] === "string" ? key[0] : "";
                            const match = /^(.*?([^\/]+))\/level\.dat$/.exec(path);
                            if (match) found.push({ db: name, store, prefix: match[1] + "/", name: match[2] });
                        }
                        after = keys[keys.length - 1];
                    }
                }
            } finally { db.close(); }
        }
        return found;
    }

    // ---------- restoring ----------

    async function wipe() {
        for (const name of await databases()) await done(indexedDB.deleteDatabase(name));
        localStorage.clear();
    }
    function createStore(db, s) {
        const options = { autoIncrement: s.autoIncrement };
        if (s.keyPath !== null) options.keyPath = s.keyPath;
        const store = db.createObjectStore(s.name, options);
        for (const i of s.indexes) store.createIndex(i.name, i.keyPath, { unique: i.unique, multiEntry: i.multiEntry });
    }
    /** Opens `name`, adding whichever of the stores it lacks. */
    async function ensure(name, version, stores) {
        const existing = (await databases()).includes(name);
        let db = existing ? await open(name) : null;
        const missing = stores.filter(s => !db || !db.objectStoreNames.contains(s.name));
        if (db && !missing.length) { db.close(); return; }
        const next = db ? db.version + 1 : version || 1;
        if (db) db.close();
        const request = indexedDB.open(name, next);
        request.onupgradeneeded = () => missing.forEach(s => createStore(request.result, s));
        (await done(request)).close();
    }

    let importing = null; // the world being brought in, renamed if its folder is taken

    /** Before a world import: picks a free folder name. */
    async function chooseFolder(target) {
        const taken = new Set((await worlds()).map(w => w.prefix));
        const parent = target.prefix.slice(0, -(target.name.length + 1));
        let name = target.name, n = 2;
        while (taken.has(parent + name + "/")) name = target.name + " (" + n++ + ")";
        importing = { from: target.prefix, to: parent + name + "/", name };
        return name;
    }

    async function apply(text) {
        const message = JSON.parse(text);
        if (message.type === "local") {
            for (const [key, value] of Object.entries(message.items)) localStorage.setItem(key, value);
        } else if (message.type === "db") {
            await ensure(message.name, message.version, message.stores);
        } else if (message.type === "records") {
            const db = await open(message.db);
            try {
                const tx = db.transaction(message.store, "readwrite");
                const store = tx.objectStore(message.store);
                for (const [rawKey, rawValue] of message.records) {
                    let key = decode(rawKey);
                    const value = decode(rawValue);
                    if (importing) {
                        const rename = p => p.startsWith(importing.from) ? importing.to + p.slice(importing.from.length) : p;
                        if (value && typeof value.path === "string") value.path = rename(value.path);
                        if (typeof key === "string") key = rename(key);
                        else if (Array.isArray(key)) key = key.map(k => typeof k === "string" ? rename(k) : k);
                    }
                    if (store.keyPath !== null) store.put(value);
                    else store.put(value, key);
                }
                await finished(tx);
            } finally { db.close(); }
        } else if (message.type === "world") {
            const name = importing ? importing.name : message.name;
            if (!await listWorld(name)) await startList(message.db, message.store, name);
            importing = null;
        }
        return true;
    }

    /** The game lists its worlds in worlds_list.txt: add the new one there. False when there is none. */
    async function listWorld(world) {
        let listed = false;
        for (const name of await databases()) {
            const db = await open(name);
            try {
                for (const storeName of Array.from(db.objectStoreNames)) {
                    let found = null;
                    await walk(db, storeName, async records => {
                        found = found || records.find(([k, v]) => pathOf(k, v) === "worlds_list.txt") || null;
                    });
                    if (!found) continue;
                    const [key, value] = found;
                    const data = value && value.data !== undefined ? value.data : value;
                    if (!(data instanceof ArrayBuffer) && !ArrayBuffer.isView(data)) continue;
                    const lines = new TextDecoder().decode(data).split("\n").filter(l => l.length);
                    listed = true;
                    if (lines.includes(world)) continue;
                    lines.push(world);
                    const bytes = new TextEncoder().encode(lines.join("\n") + "\n");
                    const next = data instanceof ArrayBuffer ? bytes.buffer : bytes;
                    const record = value && value.data !== undefined ? Object.assign({}, value, { data: next }) : next;
                    const tx = db.transaction(storeName, "readwrite");
                    const store = tx.objectStore(storeName);
                    if (store.keyPath !== null) store.put(record);
                    else store.put(record, key);
                    await finished(tx);
                }
            } finally { db.close(); }
        }
        return listed;
    }

    /** A first list, shaped like the world's own records, for an installation that has none yet. */
    async function startList(name, storeName, world) {
        const db = await open(name);
        try {
            const keyPath = db.transaction(storeName, "readonly").objectStore(storeName).keyPath;
            const bytes = new TextEncoder().encode(world + "\n").buffer;
            const write = db.transaction(storeName, "readwrite");
            const store = write.objectStore(storeName);
            if (keyPath === null) store.put(bytes, "worlds_list.txt");
            else store.put({ path: "worlds_list.txt", data: bytes });
            await finished(write);
        } finally { db.close(); }
    }

    window.__btSaves = { prepare, dump, worlds, wipe, chooseFolder, apply, readNBT, writeNBT, toBase64, fromBase64, gzip, gunzip };
})();

#!/usr/bin/env python3
"""Downloads one Minecraft Java version from Mojang into an official-launcher layout, for CI's
JVM preparation (the facts archive):

  <dir>/versions/<id>/<id>.json, <id>.jar   <dir>/libraries/...   <dir>/assets/indexes, objects
  <server>                                    (the server jar)

Every file is checked against the SHA-1 Mojang publishes. Usage:
  mojang_fetch.py VERSION DIR SERVER_JAR [--os linux|osx|windows] [--version-sha1 SHA1]
"""
import concurrent.futures, hashlib, json, os, sys, urllib.request

MANIFEST = "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"
RESOURCES = "https://resources.download.minecraft.net"


def fetch(url, path, sha1=None, tries=4):
    if sha1 and os.path.isfile(path) and digest(path) == sha1:
        return path
    os.makedirs(os.path.dirname(path), exist_ok=True)
    for attempt in range(tries):
        try:
            with urllib.request.urlopen(url, timeout=120) as response, open(path + ".part", "wb") as out:
                while chunk := response.read(1 << 20):
                    out.write(chunk)
            if sha1 and digest(path + ".part") != sha1:
                raise ValueError(f"sha1 mismatch for {url}")
            os.replace(path + ".part", path)
            return path
        except Exception as error:  # noqa: BLE001
            if attempt == tries - 1:
                raise
            print(f"retry {url}: {error}", file=sys.stderr)


def digest(path):
    h = hashlib.sha1()
    with open(path, "rb") as f:
        while chunk := f.read(1 << 20):
            h.update(chunk)
    return h.hexdigest()


def allowed(rules, os_name):
    if not rules:
        return True
    verdict = False
    for rule in rules:
        if "features" in rule:
            continue
        if "os" in rule and rule["os"].get("name") not in (None, os_name):
            continue
        verdict = rule.get("action") == "allow"
    return verdict


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    def option(name, default=None):
        if name not in sys.argv:
            return default
        value = sys.argv[sys.argv.index(name) + 1]
        args.remove(value)
        return value
    os_name = option("--os", "linux")
    pinned = option("--version-sha1")
    version, root, server_jar = args
    manifest = json.load(urllib.request.urlopen(MANIFEST, timeout=60))
    entry = next(v for v in manifest["versions"] if v["id"] == version)
    if pinned and pinned != entry["sha1"]:
        # Mojang republished the version JSON; the pinned one stays at its package URL.
        print(f"using the pinned version JSON {pinned} (manifest lists {entry['sha1']})")
        entry = {"url": f"https://piston-meta.mojang.com/v1/packages/{pinned}/{version}.json", "sha1": pinned}
    vdir = os.path.join(root, "versions", version)
    vjson = fetch(entry["url"], os.path.join(vdir, f"{version}.json"), entry["sha1"])
    meta = json.load(open(vjson))
    jobs = [(meta["downloads"]["client"]["url"], os.path.join(vdir, f"{version}.jar"), meta["downloads"]["client"]["sha1"]),
            (meta["downloads"]["server"]["url"], server_jar, meta["downloads"]["server"]["sha1"])]
    for lib in meta.get("libraries", []):
        artifact = lib.get("downloads", {}).get("artifact")
        if artifact and allowed(lib.get("rules"), os_name):
            jobs.append((artifact["url"], os.path.join(root, "libraries", artifact["path"]), artifact["sha1"]))
    index_info = meta["assetIndex"]
    index = fetch(index_info["url"], os.path.join(root, "assets", "indexes", f"{index_info['id']}.json"), index_info["sha1"])
    seen = set()
    for obj in json.load(open(index))["objects"].values():
        h = obj["hash"]
        if h not in seen:
            seen.add(h)
            jobs.append((f"{RESOURCES}/{h[:2]}/{h}", os.path.join(root, "assets", "objects", h[:2], h), h))
    print(f"{version}: {len(jobs)} files", flush=True)
    with concurrent.futures.ThreadPoolExecutor(16) as pool:
        for done, _ in enumerate(pool.map(lambda job: fetch(*job), jobs), 1):
            if done % 500 == 0:
                print(f"{done}/{len(jobs)}", flush=True)
    print("done", flush=True)


if __name__ == "__main__":
    main()

# Geode: Crystall inside Blockintouch

Geode is Blockintouch's name for an embedded, modified version of
[Crystall](https://github.com/Nichtpio1/crystall-ios) (GPL-3.0 with additional terms). It is not the
original Crystall and not endorsed by its author. Crystall's FORKS.md doesn't allow its name or icon
in a fork's app name, bundle id or release titles, so neither is used for the engine.

Crystall's own code starts the game: downloads, choice of Java, LWJGL/SDL, renderers, memory, game
screen, installers. Blockintouch adds only:

| File | What it does |
| --- | --- |
| `BlockintouchGeodeBridge.m` | C functions (`bit_cry_*`) for start, account, installation, settings, download, play, and Crystall's own pages |
| `BlockintouchGeode.h` | sends `NSBundle.mainBundle` and `imageNamed:` to `Blockintouch.app/Geode` |
| `patches/0001` | builds Crystall as `Crystall.dylib`, with `main()` renamed |
| `patches/0002` | uses the Java runtimes in `Blockintouch.app/java_runtimes`, shared with Classic Java |
| `patches/0003` | nothing is sent by default: crash and problem reports, Cosmetica's DNS, PC link |
| `patches/0004` | Geode's icon, no Home Screen shortcuts of its own |
| `patches/0005` | download errors and a failed start go to Blockintouch; a download can't finish early |
| `patches/0006` | Minecraft 26.4 and later always get Crystall Metal on Automatic (OpenGL on iOS can't draw their chunks, even with Sodium or Iris there), and Blockintouch learns which mods wait for it |
| `patches/0007` | the touch controls chosen in Blockintouch play in the game (`../touch-native`, shared with Classic Java) |
| `build.sh`, `package.sh` | build the payload, put it into the app |

Crystall's account check (a Microsoft account that owns Minecraft) is unchanged, and the bridge
refuses anything else.

Left out on purpose: the Legends/Dungeons engine, Steam streaming, built-in JIT pairing (Blockintouch
has its own), More RAM, Shortcuts actions, widgets and FFmpeg backgrounds.

## Taking a new Crystall version

1. In `.github/workflows/build.yml` and `codemagic.yaml`, set `CRYSTALL_COMMIT` to the new commit and
   `CRYSTALL_VERSION` to its version.
2. Check that the patches still fit:

   ```sh
   git clone --depth 1 https://github.com/Nichtpio1/crystall-ios /tmp/crystall && cd /tmp/crystall
   for p in <repo>/tools/crystall/patches/*.patch; do git apply --check "$p" && echo ok; done
   ```

   If one doesn't, make its small change by hand in the checkout and write it again with
   `git diff -- <files> > patches/000N-….patch`.
3. Compare `int main` in `Natives/main.m` with `bit_cry_start`: a new step there belongs here too,
   unless it goes online.
4. Look for new hosts (`git diff <old>..<new> | grep https://`) and read Crystall's FORKS.md again.
5. If the `zero-jvm` release changed, update `CRYSTALL_ZERO_SHA256`.
6. Build. The job stops if a patch, a bridge function, a library or the SDL classes are missing.

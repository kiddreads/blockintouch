#!/bin/bash
# Builds Crystall (github.com/Nichtpio1/crystall-ios) as Blockintouch's Geode engine: its native
# code as one dylib, its Java side, renderers and files, in one folder of Blockintouch.app.
# Everything except tools/crystall/patches, the bridge and tools/touch-native is Crystall's own code and
# build steps.
#
#   CRYSTALL_COMMIT=<sha> CRYSTALL_VERSION=1.0b147 CRYSTALL_ZERO_SHA256=<sha256> tools/crystall/build.sh
#
# Needs Xcode, GNU make (gmake), cmake, python3, a Java 8 JDK (JAVA_HOME) and, for one mod library, a
# Java 17 JDK (JAVA_HOME_17_arm64).
#
# Writes:
#   out/crystall/Geode/   goes into Blockintouch.app. No Java in it: Geode uses the runtimes of
#                         tools/amethyst/build.sh (Blockintouch.app/java_runtimes).
#   out/crystall/zero/    Java 21's interpreter for playing without JIT; tools/crystall/package.sh
#                         adds it to those runtimes.
# To take a new Crystall version, see README.md next to this file.
set -euo pipefail

: "${CRYSTALL_REPO:=Nichtpio1/crystall-ios}"
: "${CRYSTALL_COMMIT:?set CRYSTALL_COMMIT}"
: "${CRYSTALL_VERSION:?set CRYSTALL_VERSION}"
: "${CRYSTALL_ZERO_SHA256:?set CRYSTALL_ZERO_SHA256}"
: "${CRYSTALL_ZERO_URL:=https://github.com/$CRYSTALL_REPO/releases/download/zero-jvm/libjvm-zero.zip}"

ROOT="$(pwd)"
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$ROOT/crystall-src"
OUT="$ROOT/out/crystall"
APP="$OUT/Geode"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
JOBS="$(sysctl -n hw.logicalcpu)"
BOOTJDK="${BOOTJDK:-$JAVA_HOME/bin}"
MAKE="$(command -v gmake || command -v make)"
export CMAKE_POLICY_VERSION_MINIMUM=3.5 # MobileGlues and AFNetworking ask for an older CMake

echo "== Crystall ${CRYSTALL_COMMIT::7} ($CRYSTALL_VERSION)"
rm -rf "$SRC" "$OUT"
git init -q "$SRC"
cd "$SRC"
git remote add origin "https://github.com/${CRYSTALL_REPO}.git"
git fetch -q --depth 1 origin "$CRYSTALL_COMMIT"
git checkout -q FETCH_HEAD
git submodule update --init --recursive --depth 1 || git submodule update --init --recursive

echo "== Blockintouch's patches and bridge"
for patch in "$HERE"/patches/*.patch; do git apply --verbose "$patch"; done
cp "$HERE/BlockintouchGeode.h" "$HERE/BlockintouchGeodeBridge.m" Natives/
# the sword-block button for 1.8.9 and older, shared with Classic Java (tools/swordblock)
cp "$HERE/../swordblock/BlockintouchSwordBlock.m" Natives/
echo 'target_sources(Crystall PRIVATE BlockintouchSwordBlock.m)' >> Natives/CMakeLists.txt
cp "$HERE/../touch-native/BITTouch.h" "$HERE/../touch-native/BITTouch.m" Natives/ # Blockintouch's touch controls

# Crystall's Makefile stops without ldid, which only its packaging steps use (Xcode's codesign signs here)
BUILD="$SRC/Natives/build"
mkdir -p "$BUILD/path"
printf '#!/bin/sh\nexit 0\n' > "$BUILD/path/ldid"
chmod +x "$BUILD/path/ldid"

echo "== MobileGlues and Java (Crystall's Makefile)"
# One after the other: with -j the two would share the output
PATH="$BUILD/path:$PATH" "$MAKE" RELEASE=1 SDKPATH="$SDK" BOOTJDK="$BOOTJDK" JOBS="$JOBS" dep_mg
PATH="$BUILD/path:$PATH" "$MAKE" RELEASE=1 SDKPATH="$SDK" BOOTJDK="$BOOTJDK" JOBS="$JOBS" java

echo "== Natives"
(cd "$BUILD" && cmake -DCMAKE_BUILD_TYPE=Release -DCMAKE_CROSSCOMPILING=true -DCMAKE_SYSTEM_NAME=Darwin \
    -DCMAKE_SYSTEM_PROCESSOR=aarch64 -DCMAKE_OSX_SYSROOT="$SDK" -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DCMAKE_C_FLAGS="-arch arm64" \
    -DCONFIG_BRANCH=main -DCONFIG_COMMIT="${CRYSTALL_COMMIT::7}" -DCONFIG_RELEASE=1 ..)
cmake --build "$BUILD" --config Release -j"$JOBS"
rm -f "$BUILD/libawt_headless.dylib"
for name in start java_main launch download set_account select_profile run_installer; do
  nm -gU "$BUILD/Crystall.dylib" | grep " _bit_cry_$name\$" >/dev/null || { echo "bridge symbol bit_cry_$name missing"; exit 1; }
done

nm -gU "$BUILD/Crystall.dylib" | grep ' _Java_com_blockintouch_sword_SwordAgent_held$' >/dev/null || { echo "sword block symbols missing"; exit 1; }

echo "== Crystall Metal"
bash scripts/metal_engine.sh "$BUILD" "$SDK"
test -f "$BUILD/libcrystallmetal.dylib"

echo "== imgui-java (used by a few mods; left out if it can't be built, as in Crystall's own build)"
mkdir -p depends/imgui-ios
bash scripts/build_imgui_ios.sh depends/imgui-ios/libimgui-java64.dylib \
  || { echo "warning: no libimgui-java64.dylib, mods that draw with imgui-java won't work"; rm -f depends/imgui-ios/*.dylib; }

echo "== Images (Geode's own icon in place of Crystall's)"
ART="$BUILD/Assets.xcassets"
cp -R Natives/Assets.xcassets "$ART"
rm -rf "$ART"/*.appiconset
for set in AppLogo AppLogo-Vector GeodeIcon; do
  rm -rf "$ART/$set.imageset" && mkdir -p "$ART/$set.imageset"
  cp "$HERE/GeodeIcon.png" "$ART/$set.imageset/"
  echo '{"images":[{"filename":"GeodeIcon.png","idiom":"universal"}],"info":{"author":"xcode","version":1}}' > "$ART/$set.imageset/Contents.json"
done

echo "== Geode folder (as in the Makefile's payload step)"
mkdir -p "$APP"/{Frameworks,libs,libs_caciocavallo,libs_caciocavallo17,servers} "$OUT/zero"
cp -R Natives/resources/. "$APP/"
rm -f "$APP/Assets.car" "$APP"/AppIcon*.png "$APP"/crystall-logo*.png "$APP/Info.plist"
rm -rf "$APP"/*.lproj/LaunchScreen.storyboardc
xcrun actool "$ART" --compile "$APP" --platform iphoneos --minimum-deployment-target 14.0 \
  --output-partial-info-plist /dev/null
test -f "$APP/Assets.car"
mv "$BUILD/Crystall.dylib" "$APP/"
cp "$BUILD"/*.dylib "$APP/Frameworks/"
if [ -f depends/imgui-ios/libimgui-java64.dylib ]; then cp depends/imgui-ios/libimgui-java64.dylib "$APP/Frameworks/"; fi
cp -R JavaApp/libs/others/. "$APP/libs/"
cp JavaApp/build/*.jar JavaApp/build/lwjgl-cleanroom.zip "$APP/libs/"
cp JavaApp/build/mods/crystall-servers.jar "$APP/servers/"
"$HERE/../swordblock/build-agent.sh" "$BOOTJDK" "$APP/libs/blockintouch-sword.jar"
cp -R JavaApp/libs/caciocavallo/. "$APP/libs_caciocavallo/"
cp -R JavaApp/libs/caciocavallo17/. "$APP/libs_caciocavallo17/"
# Minecraft 26.x asks for these at start; Blockintouch's classic engine doesn't have them
unzip -l "$APP/libs/lwjgl.jar" | grep 'org/lwjgl/sdl/SDL.class' >/dev/null || { echo "lwjgl.jar has no SDL classes"; exit 1; }

cp "$HERE/Info.plist" "$APP/Info.plist"
plutil -replace CFBundleShortVersionString -string "$CRYSTALL_VERSION" "$APP/Info.plist"

echo "== Geode shader (the shader pack of the same source, with its licence)"
PACK="$BUILD/geode-shader"
rm -rf "$PACK" && mkdir -p "$PACK"
python3 mods/crystall-shader/make.py zip "$APP/Geode shader.zip"
cp LICENSE "$PACK/LICENSE.txt"
{
  echo "Geode shader. Based on the Crystall shader (mods/crystall-shader of"
  echo "https://github.com/${CRYSTALL_REPO}, commit ${CRYSTALL_COMMIT}), by Nichtpio1."
  echo "GPL-3.0 (LICENSE.txt). The shader files are unchanged; Blockintouch renamed the pack."
} > "$PACK/NOTICE.txt"
zip -q -j "$APP/Geode shader.zip" "$PACK/NOTICE.txt" "$PACK/LICENSE.txt"
unzip -l "$APP/Geode shader.zip" | grep 'shaders/shaders.properties' >/dev/null || { echo "Geode shader.zip is incomplete"; exit 1; }

echo "== Library paths"
# In Crystall.app the executable's own search path finds these for every library. Here the
# executable is Blockintouch, so each library that needs another one looks next to itself.
for lib in "$APP"/Frameworks/*.dylib; do
  otool -L "$lib" | sed 1,2d | grep '@rpath/' >/dev/null || continue
  otool -l "$lib" | grep -E 'path @loader_path/?( |$)' >/dev/null || install_name_tool -add_rpath @loader_path "$lib"
  for needed in $(otool -L "$lib" | sed 1,2d | grep -o '@rpath/[^ ]*'); do
    test -e "$APP/Frameworks/${needed#@rpath/}" || echo "warning: $(basename "$lib") wants $needed"
  done
done
for needed in $(otool -L "$APP/Crystall.dylib" | grep -o '@rpath/[^ ]*'); do
  test -e "$APP/Frameworks/${needed#@rpath/}" || { echo "Crystall.dylib wants $needed"; exit 1; }
done

echo "== Java 21 without JIT"
curl -fsSL --retry 3 --connect-timeout 30 -o "$BUILD/libjvm-zero.zip" "$CRYSTALL_ZERO_URL"
echo "$CRYSTALL_ZERO_SHA256  $BUILD/libjvm-zero.zip" | shasum -a 256 -c -
unzip -oq "$BUILD/libjvm-zero.zip" -d "$OUT/zero"
rm -f "$OUT/zero/zero/VERSION"
test -f "$OUT/zero/zero/libjvm.dylib"

echo "== Notices"
cp LICENSE "$APP/Crystall-LICENSE.txt"
cp FORKS.md "$APP/Crystall-FORKS.txt"
{
  echo "Geode is a modified version of Crystall (https://github.com/${CRYSTALL_REPO}, commit ${CRYSTALL_COMMIT})."
  echo "It is not the original Crystall and is not endorsed by Crystall's author."
  echo "Crystall is GPL-3.0 with additional terms (Crystall-LICENSE.txt, Crystall-FORKS.txt), combined with"
  echo "Blockintouch (AGPL-3.0) under section 13 of both licences. Blockintouch's changes are in"
  echo "tools/crystall of Blockintouch's source."
  echo "Geode shader.zip is based on the Crystall shader, part of the same source (GPL-3.0)."
  echo
  sed -n '/^## Credits and license/,$p' README.md
} > "$APP/Geode-NOTICE.txt"

chmod -R u+rwX,go+rX "$OUT"
echo "== Sizes"
du -sh "$OUT" "$APP"/* | sort -h | tail -20

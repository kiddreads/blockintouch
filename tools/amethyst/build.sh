#!/bin/bash
# Builds Amethyst (github.com/AngelAuraMC/Amethyst-iOS) as an embeddable payload for
# Blockintouch.app: its native code as one dylib (AngelAuraAmethyst, with
# tools/amethyst/BlockintouchBridge.m and tools/touch-native added and main() renamed), the renderer and
# LWJGL libraries it ships, its Java jars, and the iOS arm64 Java runtimes it uses.
#
#   AMETHYST_COMMIT=<sha> [AMETHYST_JRES="8 17 21 25"] tools/amethyst/build.sh
#
# Writes out/amethyst/, laid out like the inside of the .app (CI copies it in after xcodebuild):
#   AngelAuraAmethyst            the dylib (Amethyst's Java side System.load()s it from BUNDLE_PATH)
#   Frameworks/                  MoltenVK, ANGLE, gl4es, MobileGlues, OSMesa, LWJGL, OpenAL...
#   libs/ libs_caciocavallo*/    launcher.jar, lwjgl.jar, patchjna_agent.jar, Caciocavallo
#   java_runtimes/java-N-openjdk OpenJDK runtimes (no bin/include/man, notices kept)
#   en.lproj/Localizable.strings UniversalJIT26*.js glfw_keycodes.plist log4j-rce-patch-*.xml
#   Amethyst-LICENSE.txt Amethyst-NOTICE.txt
# and out/amethyst-assets/ (Amethyst's image sets, merged into Blockintouch's asset catalog).
set -euo pipefail

: "${AMETHYST_REPO:=AngelAuraMC/Amethyst-iOS}"
: "${AMETHYST_COMMIT:?set AMETHYST_COMMIT}"
: "${AMETHYST_JRES:=8 17 21 25}"
: "${AMETHYST_JRE_BASE:=https://assets.angelauramc.dev/openjdk/ios-arm64}"

ROOT="$(pwd)"
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$ROOT/amethyst-src"
OUT="$ROOT/out/amethyst"
ASSETS="$ROOT/out/amethyst-assets"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
JOBS="$(sysctl -n hw.logicalcpu)"
BOOTJDK="${BOOTJDK:-$JAVA_HOME/bin}"

echo "== Amethyst ${AMETHYST_COMMIT::7}, runtimes: $AMETHYST_JRES"
rm -rf "$SRC" "$OUT" "$ASSETS"
git init -q "$SRC"
cd "$SRC"
git remote add origin "https://github.com/${AMETHYST_REPO}.git"
git fetch -q --depth 1 origin "$AMETHYST_COMMIT"
git checkout -q FETCH_HEAD
git submodule update --init --recursive --depth 1 || git submodule update --init --recursive

echo "== Patch: Amethyst's downloader (finished too early; its error goes to Blockintouch)"
git apply --verbose <<'BITPATCH'
diff --git a/Natives/MinecraftResourceDownloadTask.m b/Natives/MinecraftResourceDownloadTask.m
index ee1f40f..4cfe65a 100644
--- a/Natives/MinecraftResourceDownloadTask.m
+++ b/Natives/MinecraftResourceDownloadTask.m
@@ -57,7 +57,8 @@ - (NSURLSessionDownloadTask *)createDownloadTask:(NSString *)url size:(NSUIntege
         if (self.progress.cancelled) {
             // Ignore any further errors
         } else if (error != nil) {
-            [self finishDownloadWithError:error file:name];
+            long status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
+            [self finishDownloadWithError:error file:[NSString stringWithFormat:@"%@ (HTTP %ld, %@)", name, status, url]];
         } else if (![self checkSHA:sha forFile:path altName:altName]) {
             [self finishDownloadWithErrorString:[NSString stringWithFormat:@"Failed to verify file %@: SHA1 mismatch", path.lastPathComponent]];
         } else {
@@ -86,8 +87,9 @@ - (void)addDownloadTaskToProgress:(NSURLSessionDownloadTask *)task size:(NSInteg
         progress.totalUnitCount = fileSize;
     }
     [self.progressList addObject:progress];
-    [self.progress addChild:progress withPendingUnitCount:fileSize];
+    // total first: a file that has already arrived would otherwise finish the whole download here
     self.progress.totalUnitCount += fileSize;
+    [self.progress addChild:progress withPendingUnitCount:fileSize];
     self.textProgress.totalUnitCount = self.progress.totalUnitCount;
 }
 
@@ -302,7 +304,12 @@ - (void)prepareForDownload {
 - (void)finishDownloadWithErrorString:(NSString *)error {
     [self.progress cancel];
     [self.manager invalidateSessionCancelingTasks:YES resetSession:YES];
-    showDialog(localize(@"Error", nil), error);
+    NSLog(@"[MCDL] Download failed: %@", error);
+    [NSUserDefaults.standardUserDefaults setObject:error forKey:@"BITDownloadError"];
+    // Blockintouch shows the message itself; Amethyst's own launcher still gets its alert
+    if (![NSUserDefaults.standardUserDefaults boolForKey:@"BITHostedDownload"]) {
+        showDialog(localize(@"Error", nil), error);
+    }
     self.handleError();
 }
 
BITPATCH

echo "== Patch: Java 8 uses its quick compiler only where code memory is mirrored (iOS 26 and later)"
git apply --verbose <<'BITPATCH'
diff --git a/Natives/JavaLauncher.m b/Natives/JavaLauncher.m
index abc38cb..892bbd9 100644
--- a/Natives/JavaLauncher.m
+++ b/Natives/JavaLauncher.m
@@ -280,6 +280,12 @@ int launchJVM(NSString *username, id launchTarget, int width, int height, int mi
     NSString *libjlipath8 = [NSString stringWithFormat:@"%@/lib/jli/libjli.dylib", javaHome]; // java 8
     NSString *libjlipath11 = [NSString stringWithFormat:@"%@/lib/libjli.dylib", javaHome]; // java 11+
     BOOL isJava8 = [fm fileExistsAtPath:libjlipath8];
+    // Blockintouch: with the mirrored code cache, Java 8's optimizing compiler (C2) mixes up its two addresses: it asks for
+    // 128 MB at once (the distance between them) and Java ends in the first second. The quick compiler (C1) is fine.
+    // The profile's own flags come later and win.
+    if (@available(iOS 26.0, *)) {
+        if (isJava8) margv[++margc] = "-XX:TieredStopAtLevel=1";
+    }
     setenv("INTERNAL_JLI_PATH", (isJava8 ? libjlipath8 : libjlipath11).UTF8String, 1);
     void* libjli = dlopen(getenv("INTERNAL_JLI_PATH"), RTLD_GLOBAL);
 
BITPATCH

echo "== Patch: loader installers (less memory, back to Blockintouch if one can't start), no Cosmetica DNS"
git apply --verbose <<'BITPATCH'
diff --git a/Natives/JavaGUIViewController.m b/Natives/JavaGUIViewController.m
index f4e1195..f4302a1 100644
--- a/Natives/JavaGUIViewController.m
+++ b/Natives/JavaGUIViewController.m
@@ -98,6 +98,8 @@ - (void)refreshBuffer {
     int *tmpArray = (*surfaceJNIEnv)->GetIntArrayElements(surfaceJNIEnv, jreRgbArray, 0);
     memcpy(rgbArray, tmpArray, windowWidth * windowHeight * 4);
     (*surfaceJNIEnv)->ReleaseIntArrayElements(surfaceJNIEnv, jreRgbArray, tmpArray, JNI_ABORT);
+    // this thread never returns to Java, so nothing else frees the reference
+    (*surfaceJNIEnv)->DeleteLocalRef(surfaceJNIEnv, jreRgbArray);
     dispatch_async(dispatch_get_main_queue(), ^{
         [surfaceView displayLayer];
     });
diff --git a/Natives/JavaLauncher.m b/Natives/JavaLauncher.m
index abc38cb..687e6b7 100644
--- a/Natives/JavaLauncher.m
+++ b/Natives/JavaLauncher.m
@@ -215,6 +215,8 @@ int launchJVM(NSString *username, id launchTarget, int width, int height, int mi
         allocmem = getPrefInt(@"java.allocated_memory");
     }
     NSLog(@"[JavaLauncher] Max RAM allocation is set to %d MB", allocmem);
+    // Forge's installer with the game's whole heap runs out of address space (Crystall caps it too)
+    if (launchJar && allocmem > 2048) allocmem = 2048;
     if (!validateVirtualMemorySpace(allocmem)) {
         UIKit_returnToSplitView();
         if (getEntitlementValue(@"com.apple.developer.kernel.increased-memory-limit")) {
diff --git a/Natives/PLPreferences.m b/Natives/PLPreferences.m
index 872a280..12b3b44 100644
--- a/Natives/PLPreferences.m
+++ b/Natives/PLPreferences.m
@@ -14,7 +14,7 @@ + (id)defaultPrefForGlobal:(BOOL)global {
     NSMutableDictionary<NSString *, NSMutableDictionary *> *defaults = @{
         @"general": @{
             @"check_sha": @YES,
-            @"cosmetica": @YES,
+            @"cosmetica": @NO,
             @"debug_logging": @(!CONFIG_RELEASE),
         }.mutableCopy,
         @"video": @{ // Video & Audio
diff --git a/Natives/ios_uikit_bridge.m b/Natives/ios_uikit_bridge.m
index 61d2d91..4dbff77 100644
--- a/Natives/ios_uikit_bridge.m
+++ b/Natives/ios_uikit_bridge.m
@@ -130,6 +130,16 @@ void UIKit_returnToSplitView() {
     dispatch_async(dispatch_get_main_queue(), ^{
         UIWindow *window = UIWindow.mainWindow;
 
+        // An installer that couldn't start, over Blockintouch's own screen
+        if (![window.rootViewController isKindOfClass:LauncherSplitViewController.class]) {
+            UIViewController *shown = window.rootViewController.presentedViewController;
+            while (shown && ![shown isKindOfClass:NSClassFromString(@"JavaGUIViewController")]) shown = shown.presentedViewController;
+            if (shown) {
+                [shown.presentingViewController dismissViewControllerAnimated:YES completion:nil];
+                return;
+            }
+        }
+
         // Return from JavaGUIViewController
         if ([window.rootViewController isKindOfClass:LauncherSplitViewController.class]) {
             [currentVC() dismissViewControllerAnimated:YES completion:nil];
BITPATCH

echo "== Patch: Amethyst's executable becomes a dylib with Blockintouch's entry points"
cp "$HERE/BlockintouchBridge.m" Natives/BlockintouchBridge.m
cp "$HERE/../swordblock/BlockintouchSwordBlock.m" Natives/
CM=Natives/CMakeLists.txt
grep -q '^add_executable(AngelAuraAmethyst' "$CM"
sed -i '' 's/^add_executable(AngelAuraAmethyst/add_library(AngelAuraAmethyst SHARED/' "$CM"
perl -0pi -e 's/set_target_properties\(AngelAuraAmethyst PROPERTIES.*?\)\n//s' "$CM"
cat >> "$CM" <<'EOF'

# Blockintouch: embedded as a dylib at the root of Blockintouch.app (BUNDLE_PATH/AngelAuraAmethyst)
target_sources(AngelAuraAmethyst PRIVATE BlockintouchBridge.m BlockintouchSwordBlock.m)
set_source_files_properties(main.m PROPERTIES COMPILE_DEFINITIONS "main=amethyst_app_main")
set_target_properties(AngelAuraAmethyst PROPERTIES PREFIX "" SUFFIX "" OUTPUT_NAME AngelAuraAmethyst
  INSTALL_NAME_DIR "@executable_path" BUILD_WITH_INSTALL_NAME_DIR ON)
EOF
tail -8 "$CM"

echo "== Patch: Blockintouch's touch controls (tools/touch-native, shared with Geode)"
cp "$HERE/../touch-native/BITTouch.h" "$HERE/../touch-native/BITTouch.m" Natives/
echo 'target_sources(AngelAuraAmethyst PRIVATE BITTouch.m)' >> "$CM"
git apply --verbose <<'BITPATCH'
diff --git a/Natives/SurfaceViewController.m b/Natives/SurfaceViewController.m
index d8dc313..6024f27 100644
--- a/Natives/SurfaceViewController.m
+++ b/Natives/SurfaceViewController.m
@@ -17,6 +17,7 @@
 #import "MinecraftResourceUtils.h"
 #import "PLProfiles.h"
 #import "SurfaceViewController.h"
+#import "BITTouch.h"
 #import "TrackedTextField.h"
 #import "UIKit+hook.h"
 #import "ios_uikit_bridge.h"
@@ -441,6 +442,7 @@ - (void)launchMinecraft {
 }
 
 - (void)loadCustomControls {
+    if (BITTouchTakesOver(self)) return; // Blockintouch's touch controls (BITTouch.m)
     self.edgeGesture.enabled = YES;
     [self.swipeableButtons removeAllObjects];
     NSString *controlFile = [PLProfiles resolveKeyForCurrentProfile:@"defaultTouchCtrl"];
diff --git a/Natives/input_bridge_v3.m b/Natives/input_bridge_v3.m
index a79ffa8..4394548 100644
--- a/Natives/input_bridge_v3.m
+++ b/Natives/input_bridge_v3.m
@@ -557,6 +557,11 @@ void CallbackBridge_nativeSendMouseButton(int button, int action, int mods) {
             if (mods == 0) {
                 mods = getKeyModifiers(0, action);
             }
+            // Blockintouch's controls sprint with Left Ctrl held, and Minecraft turns Ctrl + left click
+            // into a right click (for one-button mice): a left click carries no Ctrl.
+            if (button == GLFW_MOUSE_BUTTON_LEFT && getenv("BLOCKINTOUCH_TOUCH") != NULL) {
+                mods &= ~GLFW_MOD_CONTROL;
+            }
 
             if (isUseStackQueueCall) {
                 sendData(EVENT_TYPE_MOUSE_BUTTON, button, action, mods, 0);
BITPATCH

COMMON=(-DCMAKE_CROSSCOMPILING=true -DCMAKE_SYSTEM_NAME=Darwin -DCMAKE_SYSTEM_PROCESSOR=aarch64
        -DCMAKE_OSX_SYSROOT="$SDK" -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
        -DCMAKE_C_FLAGS="-arch arm64" -DCMAKE_POLICY_VERSION_MINIMUM=3.5)
BUILD="$SRC/Natives/build"
mkdir -p "$BUILD/mobileglues"

echo "== MobileGlues"
(cd "$BUILD/mobileglues" && cmake -DMACOS=1 "${COMMON[@]}" "$SRC/Natives/external/MobileGlues/src/main/cpp/")
cmake --build "$BUILD/mobileglues" --config RelWithDebInfo -j"$JOBS" --target mobileglues
cp "$BUILD/mobileglues/libmobileglues.dylib" "$BUILD/"
cp "$SRC/Natives/external/MobileGlues/src/main/cpp/libraries/ios/libspirv-cross-c-shared.0.dylib" "$BUILD/"

echo "== Natives"
(cd "$BUILD" && cmake -DCMAKE_BUILD_TYPE=Release "${COMMON[@]}" \
    -DCONFIG_BRANCH=main -DCONFIG_COMMIT="${AMETHYST_COMMIT::7}" -DCONFIG_RELEASE=1 ..)
cmake --build "$BUILD" --config Release -j"$JOBS"
rm -f "$BUILD/libawt_headless.dylib"
test -f "$BUILD/AngelAuraAmethyst"
file "$BUILD/AngelAuraAmethyst"
nm -gU "$BUILD/AngelAuraAmethyst" | grep -E ' _bit_ame_' || { echo "bridge symbols missing"; exit 1; }
nm -gU "$BUILD/AngelAuraAmethyst" | grep ' _bit_ame_run_installer$' >/dev/null || { echo "installer entry missing"; exit 1; }
nm -gU "$BUILD/AngelAuraAmethyst" | grep ' _bit_ame_java_main$' >/dev/null || { echo "Java's main() entry missing"; exit 1; }
nm -gU "$BUILD/AngelAuraAmethyst" | grep ' _Java_com_blockintouch_sword_SwordAgent_held$' >/dev/null || { echo "sword block symbols missing"; exit 1; }

echo "== Java (launcher.jar, lwjgl.jar, patchjna_agent.jar)"
make -C JavaApp -j"$JOBS" BOOTJDK="$BOOTJDK"

echo "== Payload"
mkdir -p "$OUT/Frameworks" "$OUT/libs" "$OUT/libs_caciocavallo" "$OUT/libs_caciocavallo17" "$OUT/en.lproj" "$OUT/java_runtimes"
cp "$BUILD/AngelAuraAmethyst" "$OUT/"
cp -R Natives/resources/Frameworks/. "$OUT/Frameworks/"
cp "$BUILD"/*.dylib "$OUT/Frameworks/"
cp -R JavaApp/libs/others/. "$OUT/libs/"
cp JavaApp/build/*.jar "$OUT/libs/"
"$HERE/../swordblock/build-agent.sh" "$BOOTJDK" "$OUT/libs/blockintouch-sword.jar"
cp -R JavaApp/libs/caciocavallo/. "$OUT/libs_caciocavallo/"
cp -R JavaApp/libs/caciocavallo17/. "$OUT/libs_caciocavallo17/"
cp Natives/resources/en.lproj/Localizable.strings "$OUT/en.lproj/"
cp Natives/resources/UniversalJIT26.js Natives/resources/UniversalJIT26Extension.js \
   Natives/resources/glfw_keycodes.plist Natives/resources/log4j-rce-patch-*.xml "$OUT/"
cp LICENSE "$OUT/Amethyst-LICENSE.txt"
{
  echo "Blockintouch embeds Angel Aura Amethyst (https://github.com/${AMETHYST_REPO}, commit ${AMETHYST_COMMIT}),"
  echo "GPL-3.0, combined with Blockintouch (AGPL-3.0) under section 13 of the AGPL-3.0. Its full licence is"
  echo "Amethyst-LICENSE.txt. Amethyst's third-party components and their licences, from its README:"
  echo
  sed -n '/## Third party components/,$p' README.md
  echo
  echo "MobileGlues (https://github.com/MobileGL-Dev/MobileGlues): LGPL-2.1."
  echo "The Java runtimes in java_runtimes/ are OpenJDK builds (GPL-2.0 with the Classpath Exception);"
  echo "each keeps its LICENSE and legal/ notices."
} > "$OUT/Amethyst-NOTICE.txt"

mkdir -p "$ASSETS"
for set in Natives/Assets.xcassets/*.imageset; do cp -R "$set" "$ASSETS/"; done

echo "== Java runtimes"
JRE_TMP="$ROOT/out/jre-download"
mkdir -p "$JRE_TMP"
for v in $AMETHYST_JRES; do
  dest="$OUT/java_runtimes/java-$v-openjdk"
  rm -rf "$JRE_TMP"/* && mkdir -p "$dest"
  curl -fsSL --retry 8 --retry-delay 5 --retry-all-errors -o "$JRE_TMP/jre$v.zip" "$AMETHYST_JRE_BASE/jre$v-ios-aarch64.zip"
  (cd "$JRE_TMP" && unzip -q "jre$v.zip")
  tar xf "$JRE_TMP"/jre"$v"-*.tar.xz -C "$dest"
  rm -rf "$dest"/{bin,include,jre,man,lib/{ct.sym,jspawnhelper,libjsig.dylib,src.zip,tools.jar}}
  cp "$BUILD/libawt_xawt.dylib" "$dest/lib/"
  test -f "$dest/release" && grep JAVA_VERSION "$dest/release" || true
done
rm -rf "$JRE_TMP"

chmod -R u+rwX,go+rX "$OUT"
echo "== Sizes"
du -sh "$OUT" "$OUT"/* | sort -h | tail -20

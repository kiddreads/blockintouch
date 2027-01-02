// Blockintouch's entry point. AGPL-3.0.
//
// main() runs twice when Classic Java or Geode starts. Java's launcher (libjli, JLI_Launch) looks main() up
// with dlsym and calls it again on a new thread, with Java's arguments, and expects it to call
// JLI_Launch once more (OpenJDK's MacOSXStartup). Amethyst's main() does exactly that; here it is
// amethyst_app_main, reached through bit_ame_java_main (tools/amethyst/BlockintouchBridge.m), and
// Geode's is crystall_app_main, through bit_cry_java_main (tools/crystall/BlockintouchGeodeBridge.m).
// Only one of the two engines is ever loaded.
// Starting the launcher a second time on that thread ends the app before Java says anything.
//
// Otherwise, as in LiveContainer (main.c → LiveContainerMain in LCBootstrap.m): when Play selected
// Minecraft and relaunched Blockintouch, LiveContainerMain runs the game in this process and never
// returns. Else it starts Blockintouch's launcher through BlockintouchLauncherMain.

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdlib.h>

/// LiveContainer's boot (Vendor/LiveContainer/LiveContainer/LCBootstrap.m).
int LiveContainerMain(int argc, char *argv[]);

// Exported so libjli's dlsym finds it: Xcode's Release build hides C symbols by default, and
// Java then stops with "error locating main entrypoint". (The Swift main() this replaced was exported.)
__attribute__((used, visibility("default")))
int main(int argc, char *argv[]) {
    if (!pthread_main_np()) {
        // only Java's launcher calls main() again, always from another thread
        int (*javaMain)(int, char **) = (int (*)(int, char **))dlsym(RTLD_DEFAULT, "bit_ame_java_main");
        if (!javaMain) javaMain = (int (*)(int, char **))dlsym(RTLD_DEFAULT, "bit_cry_java_main");
        if (javaMain) return javaMain(argc, argv);
        NSLog(@"[Blockintouch] main() called again off the main thread, and Java's entry point is missing");
        return 1;
    }
    exit(LiveContainerMain(argc, argv));
}

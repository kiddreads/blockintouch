// Blockintouch Bedrock tweaks: what each dylib runs when it loads. AGPL-3.0.
// The Makefile builds this once per dylib with -DBT_<FEATURE> (or -DBT_ALL for Minecraft Essentials).
#import "BTCommon.h"

__attribute__((constructor)) static void BTTStart(void) {
    @autoreleasepool {
        if (!BTTIsMinecraft() || !BTTBool(@"enabled", YES)) return;
        BTTStartLog();
#if defined(BT_ALL) || defined(BT_HZ120)
        BTTInstallHz120();
#endif
#if defined(BT_ALL) || defined(BT_NODIM)
        BTTInstallNoDimming();
#endif
#if defined(BT_ALL) || defined(BT_FULLSCREEN)
        BTTInstallFullScreen();
#endif
#if defined(BT_ALL) || defined(BT_INPUT)
        BTTInstallInput();
#endif
#if defined(BT_ALL) || defined(BT_AUDIO)
        BTTInstallAudio();
#endif
#if defined(BT_ALL) || defined(BT_THERMAL)
        BTTInstallThermal();
#endif
#if defined(BT_PERFORMANCE)
        BTTInstallPerformance(85); // its own dylib: installing it asks for a lower render scale
#elif defined(BT_ALL)
        BTTInstallPerformance(100);
#endif
#if defined(BT_ALL) || defined(BT_SHAREWORLDS)
        BTTInstallShareWorlds();
#endif
#if defined(BT_HUD)
        BTTInstallHUD(YES); // installing the HUD's own dylib is asking for it
#elif defined(BT_ALL)
        BTTInstallHUD(NO);
#endif
    }
}

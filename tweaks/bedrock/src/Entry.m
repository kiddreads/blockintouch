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
#if defined(BT_BATTERYSAVER)
        BTTInstallBatterySaver(@"on"); // its own dylib: installing it is asking for it
#elif defined(BT_ALL)
        BTTInstallBatterySaver(@"auto"); // after Performance, whose lower render scale wins
#endif
#if defined(BT_ALL) || defined(BT_SHAREWORLDS)
        BTTInstallShareWorlds();
#endif
#if defined(BT_HUD)
        BTTInstallHUD(YES); // installing a feature's own dylib is asking for it
#elif defined(BT_ALL)
        BTTInstallHUD(NO);
#endif
#if defined(BT_PVP)
        BTTInstallPvP(YES);
#elif defined(BT_ALL)
        BTTInstallPvP(NO);
#endif
#if defined(BT_ALL) || defined(BT_TOUCHPLUS)
        BTTInstallTouchTuning();
#endif
#if defined(BT_TOUCHPLUS)
        BTTInstallControls(YES, NO, NO);
#elif defined(BT_AUTOTAP)
        BTTInstallControls(NO, YES, NO);
#elif defined(BT_ALL)
        BTTInstallControls(NO, NO, YES);
#endif
    }
}

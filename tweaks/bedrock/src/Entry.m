// Blockintouch Bedrock tweaks: what each dylib runs when it loads. AGPL-3.0.
// The Makefile builds this once per dylib with -DBT_<FEATURE> (or -DBT_ALL for Minecraft Essentials).
#import "BTCommon.h"

// What can't wait: plain method swaps the game needs before it makes its view and display link.
static void installEarly(void) {
#if defined(BT_ALL) || defined(BT_HZ120)
    BTTStep(@"120 Hz", ^{ BTTInstallHz120(); });
#endif
#if defined(BT_PERFORMANCE)
    BTTStep(@"Render scale", ^{ BTTInstallPerformance(85); }); // its own dylib: installing it asks for a lower scale
#elif defined(BT_ALL)
    BTTStep(@"Render scale", ^{ BTTInstallPerformance(100); });
#endif
    // the battery saver's frame pacing and render scale swaps; the rest of it starts at launch
#if defined(BT_BATTERYSAVER)
    BTTStep(@"Battery saver", ^{ BTTInstallBatterySaver(@"on"); }); // its own dylib: installing it is asking for it
#elif defined(BT_ALL)
    BTTStep(@"Battery saver", ^{ BTTInstallBatterySaver(@"auto"); });
#endif
}

// Everything that touches UIKit or the audio session.
static void installAtLaunch(void) {
#if defined(BT_ALL) || defined(BT_NODIM)
    BTTStep(@"No dimming", ^{ BTTInstallNoDimming(); });
#endif
#if defined(BT_ALL) || defined(BT_FULLSCREEN)
    BTTStep(@"Full screen", ^{ BTTInstallFullScreen(); });
#endif
#if defined(BT_ALL) || defined(BT_INPUT)
    BTTStep(@"Input", ^{ BTTInstallInput(); });
#endif
#if defined(BT_ALL) || defined(BT_AUDIO)
    BTTStep(@"Audio", ^{ BTTInstallAudio(); });
#endif
#if defined(BT_ALL) || defined(BT_THERMAL)
    BTTStep(@"Thermal", ^{ BTTInstallThermal(); });
#endif
#if defined(BT_ALL) || defined(BT_BATTERYSAVER)
    BTTStep(@"Battery saver input", ^{ BTTStartBatterySaver(); });
#endif
#if defined(BT_ALL) || defined(BT_SHAREWORLDS)
    BTTStep(@"Share worlds", ^{ BTTInstallShareWorlds(); });
#endif
#if defined(BT_HUD)
    BTTStep(@"HUD", ^{ BTTInstallHUD(YES); }); // installing a feature's own dylib is asking for it
#elif defined(BT_ALL)
    BTTStep(@"HUD", ^{ BTTInstallHUD(NO); });
#endif
#if defined(BT_PVP)
    BTTStep(@"PvP widgets", ^{ BTTInstallPvP(YES); });
#elif defined(BT_ALL)
    BTTStep(@"PvP widgets", ^{ BTTInstallPvP(NO); });
#endif
#if defined(BT_ALL) || defined(BT_TOUCHPLUS)
    BTTStep(@"Touch tuning", ^{ BTTInstallTouchTuning(); });
#endif
#if defined(BT_ALL) || defined(BT_LOWLATENCY)
    BTTStep(@"Low-latency touch", ^{ BTTInstallLowLatency(); });
#endif
#if defined(BT_TOUCHPLUS)
    BTTStep(@"Touch controls", ^{ BTTInstallControls(YES, NO, NO); });
#elif defined(BT_AUTOTAP)
    BTTStep(@"Auto tap", ^{ BTTInstallControls(NO, YES, NO); });
#elif defined(BT_ALL)
    BTTStep(@"Touch controls", ^{ BTTInstallControls(NO, NO, YES); });
#endif
}

#define BT_STRING_(x) #x
#define BT_STRING(x) BT_STRING_(x)

__attribute__((constructor)) static void BTTStart(void) {
    @autoreleasepool {
        if (!BTTIsMinecraft() || !BTTBool(@"enabled", YES)) return;
        BTTGuardBegin();
        BTTLog(@"%s.dylib loaded (%s)", BT_STRING(BT_SUFFIX), BT_VERSION);
        if (BTTWanted("safe")) return;
        installEarly();
        BTTAtLaunch(^{ installAtLaunch(); });
    }
}

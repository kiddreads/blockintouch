// Blockintouch's entry point. AGPL-3.0.
//
// As in LiveContainer (main.c → LiveContainerMain in LCBootstrap.m): when Play selected Minecraft
// and relaunched Blockintouch, LiveContainerMain runs the game in this process and never returns.
// Otherwise it starts Blockintouch's launcher through BlockintouchLauncherMain.

import SwiftUI

/// Called by LiveContainerMain where LiveContainer starts its own UI (LiveContainerSwiftUI's main).
@_cdecl("BlockintouchLauncherMain")
func blockintouchLauncherMain() -> Int32 {
    MainActor.assumeIsolated {
        BlockintouchApp.main()
    }
    return 0
}

exit(LiveContainerMain(CommandLine.argc, CommandLine.unsafeArgv))

// Starts Blockintouch's launcher. AGPL-3.0.

import SwiftUI

/// Called by LiveContainerMain where LiveContainer starts its own UI (LiveContainerSwiftUI's main).
@_cdecl("BlockintouchLauncherMain")
func blockintouchLauncherMain() -> Int32 {
    MainActor.assumeIsolated {
        BlockintouchApp.main()
    }
    return 0
}

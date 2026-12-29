// Blockintouch's entry point. AGPL-3.0.
//
// When Play relaunched Blockintouch to run your own Minecraft for iOS inside it, the guest boot
// (Engines/Bedrock/InApp/GuestBoot) takes the process over here and never returns. Otherwise the
// launcher starts as usual.

import SwiftUI

BTGuestRunPendingIfNeeded(CommandLine.argc, CommandLine.unsafeArgv)
MainActor.assumeIsolated {
    BlockintouchApp.main()
}

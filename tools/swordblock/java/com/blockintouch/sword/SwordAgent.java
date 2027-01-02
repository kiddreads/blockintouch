// Blockintouch's sword-block agent, added to the game's JVM (-javaagent) for Minecraft 1.8.9 and
// older. It only reads: it tells the app whether the held item blocks, so the app can show a Block
// button that presses the same mouse button the player would.
package com.blockintouch.sword;

import java.lang.instrument.Instrumentation;

public final class SwordAgent extends Thread {
    private static final int TICK = 100;
    private static final int MAX_LOOKS = 20;
    private static final int MAX_UNLINKED = 600;

    private final Instrumentation instrumentation;

    private SwordAgent(Instrumentation instrumentation) {
        super("Blockintouch sword");
        this.instrumentation = instrumentation;
        setDaemon(true);
        setPriority(MIN_PRIORITY);
    }

    public static void premain(String args, Instrumentation instrumentation) {
        // anything thrown out of premain stops the JVM
        try {
            new SwordAgent(instrumentation).start();
        } catch (Throwable ignored) {
        }
    }

    /** The game holds the pointer: a world, with no menu open. */
    private static native boolean grabbing();

    /** The hotbar slot (0 to 8) of a held item that blocks, or -1. */
    private static native void held(int slot);

    @Override
    public void run() {
        GameFinder finder = new GameFinder();
        HeldItem item = null;
        int reported = -1, looks = 0, unlinked = 0;
        long nextLook = 0;
        while (true) {
            try {
                Thread.sleep(TICK);
                boolean playing;
                try {
                    playing = grabbing();
                } catch (UnsatisfiedLinkError e) {
                    // the app's library isn't loaded yet
                    if (++unlinked > MAX_UNLINKED) return;
                    Thread.sleep(1000);
                    continue;
                }
                int slot = -1;
                // only in a world: by then the game's classes are loaded, so looking loads next to nothing
                if (playing) {
                    if (item == null && System.currentTimeMillis() >= nextLook) {
                        item = finder.find(instrumentation.getAllLoadedClasses());
                        if (item != null) {
                            finder = null;
                            System.out.println("[Blockintouch] sword block: watching the held item");
                        } else if (++looks >= MAX_LOOKS) {
                            System.out.println("[Blockintouch] sword block: this game's held item can't be read");
                            return;
                        } else {
                            nextLook = System.currentTimeMillis() + Math.min(30000, 2000L * looks);
                        }
                    }
                    if (item != null) slot = item.blockingSlot();
                }
                if (slot != reported) {
                    held(slot);
                    reported = slot;
                }
            } catch (InterruptedException e) {
                return;
            } catch (Throwable ignored) {
                // never into the game
            }
        }
    }
}

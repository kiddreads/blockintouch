// The game's classes, with names that say nothing, shaped as Minecraft 1.8.9's are; and what the
// player does. The agent must report the changes in this order: 0 -1 2 -1 0 -1 0 -1.

public final class Script implements Runnable {
    private static void pause() {
        try {
            Thread.sleep(700);
        } catch (InterruptedException e) {
            throw new RuntimeException(e);
        }
    }

    @Override
    public void run() {
        ave game = ave.S = new ave();
        game.h = new bew();
        wm bag = game.h.bi;
        zx sword = new zx(aba.block), bow = new zx(aba.bow);
        bag.a[0] = sword;
        bag.a[2] = new zx(aba.block);
        bag.a[3] = bow;
        pause(); // in a menu, sword in hand: nothing to say
        FakeApp.grab(true);
        pause();
        bag.c = 1;
        pause();
        bag.c = 2;
        pause();
        bag.c = 3;
        pause();
        bag.c = 0;
        pause();
        FakeApp.grab(false);
        pause();
        FakeApp.grab(true);
        pause();
        bag.a[0] = bow;
        pause();
        game.h = null; // left the world
        pause();
    }
}

/** The use action; and a second enum a stack returns, as the rarity is. */
enum aba { none, eat, drink, block, bow }

enum aaj { common, uncommon, rare, epic }

final class zx {
    private final aba use;

    zx(aba use) {
        this.use = use;
    }

    public aaj u() {
        return aaj.common;
    }

    public aba m() {
        return use;
    }
}

/** The inventory: main, armour, held slot, the player. */
class wm {
    public zx[] a = new zx[36];
    public zx[] b = new zx[4];
    public int c;
    public wn d;
    private zx f;
    public boolean e;

    wm(wn player) {
        d = player;
    }
}

/** A chest in the player, with one array: not the inventory. */
class yn {
    zx[] a = new zx[27];
}

class pk {
    int a;
}

class wn extends pk {
    public yn a = new yn();
    public wm bi = new wm(this);
}

class bew extends wn {
}

/** Another singleton with a player, but no inventory behind it. */
class lt {
    static lt a = new lt();
    pk b;
}

/** Two arrays of one type and an int, but nothing pointing back. */
class bfk {
    static bfk a = new bfk();
    zx[] b = new zx[36];
    zx[] c = new zx[4];
    int d;
}

/** A mob: two stack arrays, a number and another mob, which is not an inventory. */
class xl extends pk {
    zx[] b = new zx[5];
    zx[] c = new zx[5];
    int d;
    xl e;
}

/** A renderer that follows a mob, bigger than the client. */
class bjd {
    static bjd a = new bjd();
    xl g = new xl();
    int h, i, j, k, l, m, n, o, p, q;
}

class ave {
    static ave S;
    public bew h;
    pk ad;
    bfk o;
    int p, q, r;
}

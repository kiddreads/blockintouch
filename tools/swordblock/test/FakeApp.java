import java.io.File;
import java.net.URL;
import java.net.URLClassLoader;

/** Stands where the launcher does: loads the native library, then the game in another class loader. */
public final class FakeApp {
    public static native void grab(boolean grab);

    public static void main(String[] args) throws Exception {
        Thread.sleep(Long.parseLong(args[2]));
        System.load(args[0]);
        URLClassLoader loader = new URLClassLoader(new URL[] {new File(args[1]).toURI().toURL()});
        ((Runnable) loader.loadClass("Script").getDeclaredConstructor().newInstance()).run();
    }
}

import java.io.File;
import java.net.URL;
import java.net.URLClassLoader;

/** The launcher replaces the system class loader with its own (PojavClassLoader); so does this. */
public final class SystemLoader extends URLClassLoader {
    public SystemLoader(ClassLoader parent) {
        super(new URL[0], parent);
    }

    protected void appendToClassPathForInstrumentation(String path) throws Exception {
        addURL(new File(path).toURI().toURL());
    }
}

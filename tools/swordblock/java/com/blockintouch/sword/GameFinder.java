// Finds Minecraft by its shape. Up to 1.8.9 its names are obfuscated, and differ again under Forge,
// OptiFine and Legacy Fabric, so nothing here goes by a class, field or method name:
//   the client:    a class with a static field of its own type (the instance) and a player field
//   the inventory: a field of the player's class with two item stack arrays (36 and 4), one int (the
//                  held slot) and a field pointing back at the player
//   the stack:     a method with no arguments returning the use action, an enum with "block" and "bow"
package com.blockintouch.sword;

import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

final class GameFinder {
    private final Set<Class<?>> seen = new HashSet<Class<?>>();

    /** Looks at the classes not ruled out before; null if the running game isn't among them. */
    HeldItem find(Class<?>[] loaded) {
        final List<HeldItem> shaped = new ArrayList<HeldItem>();
        for (Class<?> type : loaded) {
            if (!ofTheGame(type) || seen.contains(type)) continue;
            try {
                HeldItem found = client(type);
                if (found == null) seen.add(type);
                else shaped.add(found);
            } catch (Throwable e) {
                seen.add(type); // a class that refers to something missing
            }
        }
        // Minecraft is by far the biggest class of this shape. Reading a static field can initialise its
        // class, so the biggest is tried first and the rest are left alone.
        while (!shaped.isEmpty()) {
            HeldItem best = shaped.get(0);
            for (HeldItem other : shaped) {
                if (other.size > best.size) best = other;
            }
            try {
                if (best.client.get(null) != null) return best;
            } catch (Throwable e) {
                // not this one
            }
            shaped.remove(best);
        }
        return null;
    }

    /** Vanilla's obfuscated classes have no package; loaders and later versions use net.minecraft. */
    private static boolean ofTheGame(Class<?> type) {
        if (type == null || type.isPrimitive() || type.isArray() || type.isInterface() || type.isEnum()
                || type.getClassLoader() == null) {
            return false;
        }
        String name = type.getName();
        return name.indexOf('.') < 0 || name.startsWith("net.minecraft.");
    }

    private static boolean isStatic(Field field) {
        return Modifier.isStatic(field.getModifiers());
    }

    private static HeldItem client(Class<?> type) {
        Field[] fields = type.getDeclaredFields();
        Field self = null;
        for (Field field : fields) {
            if (isStatic(field) && field.getType() == type) self = field;
        }
        if (self == null) return null;
        for (Field player : fields) {
            if (isStatic(player) || !ofTheGame(player.getType())) continue;
            for (Class<?> owner = player.getType(); ofTheGame(owner); owner = owner.getSuperclass()) {
                for (Field inventory : owner.getDeclaredFields()) {
                    if (isStatic(inventory) || !ofTheGame(inventory.getType())) continue;
                    HeldItem found = inventory(owner, inventory.getType());
                    if (found != null) return found.in(self, player, inventory, fields.length);
                }
            }
        }
        return null;
    }

    private static HeldItem inventory(Class<?> owner, Class<?> type) {
        // a mob has two stack arrays, a number and another mob in it too; an inventory is not a kind of player
        if (type.isAssignableFrom(owner) || owner.isAssignableFrom(type)) return null;
        Field slot = null;
        boolean pointsBack = false;
        List<Field> arrays = new ArrayList<Field>();
        for (Field field : type.getDeclaredFields()) {
            if (isStatic(field)) continue;
            Class<?> kind = field.getType();
            if (kind == int.class) {
                if (slot == null) slot = field;
            } else if (kind == owner) {
                pointsBack = true;
            } else if (kind.isArray() && ofTheGame(kind.getComponentType())) {
                arrays.add(field);
            }
        }
        if (slot == null || !pointsBack) return null;
        for (Field array : arrays) {
            List<Field> same = new ArrayList<Field>();
            for (Field other : arrays) {
                if (other.getType() == array.getType()) same.add(other);
            }
            if (same.size() < 2) continue;
            Method action = useAction(array.getType().getComponentType());
            if (action != null) return new HeldItem(slot, same.toArray(new Field[0]), action);
        }
        return null;
    }

    private static Method useAction(Class<?> stack) {
        for (Method method : stack.getDeclaredMethods()) {
            Class<?> result = method.getReturnType();
            if (Modifier.isStatic(method.getModifiers()) || method.getParameterTypes().length != 0 || !result.isEnum()) {
                continue;
            }
            boolean block = false, bow = false;
            for (Object constant : result.getEnumConstants()) {
                String name = ((Enum<?>) constant).name();
                block |= name.equalsIgnoreCase("block");
                bow |= name.equalsIgnoreCase("bow");
            }
            if (block && bow) return method;
        }
        return null;
    }
}

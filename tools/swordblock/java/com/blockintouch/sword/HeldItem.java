package com.blockintouch.sword;

import java.lang.reflect.Field;
import java.lang.reflect.Method;

/** The way from the running client to the item in the player's hand. */
final class HeldItem {
    Field client;
    /** How many fields the client class has. */
    int size;
    private Field player, inventory;
    private final Field slot;
    private final Field[] stacks;
    private final Method action;

    HeldItem(Field slot, Field[] stacks, Method action) {
        this.slot = slot;
        this.stacks = stacks;
        this.action = action;
        slot.setAccessible(true);
        for (Field field : stacks) field.setAccessible(true);
        action.setAccessible(true);
    }

    HeldItem in(Field client, Field player, Field inventory, int size) {
        this.size = size;
        this.client = client;
        this.player = player;
        this.inventory = inventory;
        client.setAccessible(true);
        player.setAccessible(true);
        inventory.setAccessible(true);
        return this;
    }

    /** The held hotbar slot if its item blocks (a sword), otherwise -1. */
    int blockingSlot() {
        try {
            Object game = client.get(null);
            Object who = game == null ? null : player.get(game);
            Object bag = who == null ? null : inventory.get(who);
            if (bag == null) return -1;
            int held = slot.getInt(bag);
            if (held < 0 || held > 8) return -1;
            Object[] main = null;
            boolean armour = false;
            for (Field field : stacks) {
                Object[] items = (Object[]) field.get(bag);
                if (items == null) continue;
                if (items.length == 4) armour = true;
                else if (items.length >= 36) main = items;
            }
            if (main == null || !armour || main[held] == null) return -1;
            Object use = action.invoke(main[held]);
            return use != null && ((Enum<?>) use).name().equalsIgnoreCase("block") ? held : -1;
        } catch (Throwable e) {
            return -1;
        }
    }
}

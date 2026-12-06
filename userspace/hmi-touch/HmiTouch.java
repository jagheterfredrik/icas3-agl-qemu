package qemu.hmitouch;

import de.vw.mib.asl.input.InputServices;
import de.vw.mib.input.InputManager;
import de.vw.mib.input.control.InputDeviceProvider;
import de.vw.mib.input.data.InputPointList;
import de.vw.mib.input.devices.TouchHoverInputDeviceListener;
import java.io.BufferedReader;
import java.io.DataInputStream;
import java.io.FileInputStream;
import java.io.FileReader;
import java.io.IOException;
import java.lang.instrument.Instrumentation;

/**
 * QEMU only: touch for the HMI from QEMU's USB tablet.
 *
 * On the car, touch-app gets the touch panel from the MCU (over lge-kipc) and
 * serves it as the RSI resource input/touchPanelStates; the HMI's
 * RsiTouchHoverInputDeviceImpl turns each state into an InputPointList for the
 * InputManager's touch handler. Here nothing feeds touch-app, and its
 * resource is read-only, so this Java agent (-javaagent, added by
 * hmi-prework.sh) reads the tablet's evdev events and makes the same call.
 *
 * Absolute tablet coordinates are scaled to the display; the left button is a
 * single finger: down = start, motion while down = move, up = end.
 */
public final class HmiTouch implements Runnable {
    private static final String DEVICE = "QEMU QEMU USB Tablet";
    private static final int WIDTH = Integer.getInteger("qemu.touch.width", 1560);
    private static final int HEIGHT = Integer.getInteger("qemu.touch.height", 700);
    private static final int ABS_MAX = 32767;
    // linux/input-event-codes.h
    private static final int EV_SYN = 0, EV_KEY = 1, EV_ABS = 3;
    private static final int ABS_X = 0, ABS_Y = 1, BTN_LEFT = 0x110, BTN_TOUCH = 0x14a;
    // touchActions as RsiTouchHoverInputDeviceImpl maps them
    private static final int START = 1, MOVE = 2, END = 3;

    private int x, y;
    private boolean down, wasDown, moved;
    private long lastMillis;

    public static void premain(String args, Instrumentation inst) {
        Thread t = new Thread(new HmiTouch(), "QEMU-HmiTouch");
        t.setDaemon(true);
        t.start();
    }

    public void run() {
        try {
            // The JVM can be up before USB has enumerated the tablet.
            String dev;
            while ((dev = findDevice()) == null) Thread.sleep(1000);
            TouchHoverInputDeviceListener handler = waitForHandler();
            log("reading " + dev);
            DataInputStream in = new DataInputStream(new FileInputStream(dev));
            byte[] ev = new byte[24]; // struct input_event on aarch64: timeval (16), type, code, value
            while (true) {
                in.readFully(ev);
                int type = u16(ev, 16), code = u16(ev, 18), value = s32(ev, 20);
                if (type == EV_ABS && code == ABS_X) {
                    x = value * (WIDTH - 1) / ABS_MAX;
                    moved = true;
                } else if (type == EV_ABS && code == ABS_Y) {
                    y = value * (HEIGHT - 1) / ABS_MAX;
                    moved = true;
                } else if (type == EV_KEY && (code == BTN_LEFT || code == BTN_TOUCH)) {
                    down = value != 0;
                } else if (type == EV_SYN) {
                    sync(handler);
                }
            }
        } catch (Throwable t) {
            log("stopped: " + t);
        }
    }

    private void sync(TouchHoverInputDeviceListener handler) {
        int action;
        if (down && !wasDown) action = START;
        else if (down && moved) action = MOVE;
        else if (!down && wasDown) action = END;
        else action = 0;
        wasDown = down;
        moved = false;
        if (action == 0) return;

        long now = System.currentTimeMillis();
        int delta = lastMillis == 0 ? 0 : (int) Math.min(now - lastMillis, Integer.MAX_VALUE);
        lastMillis = now;
        InputManager im = InputServices.INSTANCE.getInputManager();
        InputPointList points = im.getInputPointListFactory().createInputPointList();
        points.add(im.getInputPointFactory().createInputPoint(0, action, x, y, 0));
        if (action != MOVE) log((action == START ? "down " : "up ") + x + "," + y);
        try {
            handler.updateTouchInput(points, action == END ? 0 : 1, points.size(), delta);
        } catch (RuntimeException e) {
            log("touch " + action + " at " + x + "," + y + " failed: " + e);
        }
    }

    /** The InputManager's touch handler, once the HMI's input bundle is up. */
    private static TouchHoverInputDeviceListener waitForHandler() throws InterruptedException {
        while (true) {
            try {
                InputManager im = InputServices.INSTANCE.getInputManager();
                if (im instanceof InputDeviceProvider) {
                    TouchHoverInputDeviceListener h = ((InputDeviceProvider) im).getTouchHoverInputDeviceHandler();
                    if (h != null) return h;
                }
            } catch (LinkageError e) {
                // the class isn't loadable yet
            }
            Thread.sleep(1000);
        }
    }

    private static String findDevice() throws IOException {
        BufferedReader r = new BufferedReader(new FileReader("/proc/bus/input/devices"));
        try {
            boolean match = false;
            for (String line; (line = r.readLine()) != null; ) {
                if (line.startsWith("N: Name=")) match = line.contains(DEVICE);
                if (match && line.startsWith("H: Handlers=")) {
                    for (String h : line.substring(12).trim().split("\\s+")) {
                        if (h.startsWith("event")) return "/dev/input/" + h;
                    }
                }
            }
            return null;
        } finally {
            r.close();
        }
    }

    private static int u16(byte[] b, int o) {
        return (b[o] & 0xff) | (b[o + 1] & 0xff) << 8;
    }

    private static int s32(byte[] b, int o) {
        return (b[o] & 0xff) | (b[o + 1] & 0xff) << 8 | (b[o + 2] & 0xff) << 16 | b[o + 3] << 24;
    }

    private static void log(String msg) {
        System.out.println("[qemu-touch] " + msg);
    }
}

#!/usr/bin/python3
"""Touch long-press = right-click, for every desktop (X11 and Wayland).

Touchscreens only produce left clicks. This service takes each touchscreen (and the pen of a
pen-enabled screen) exclusively, passes its touches on through a virtual copy of the device, and
watches for a finger or pen that is held down without moving: then the touch is dropped and a
right-click is sent at that spot instead.

To be able to tell a hold from a tap or a drag, the very start of a touch is held back until
one of these happens: the finger lifts (a tap: passed on at once), moves more than a few
millimetres (a drag or scroll: passed on), a second finger lands (a gesture: passed on), or the
hold time is up (a long press: the right-click). Everything is passed through unchanged if
this service stops, because the touchscreen is only grabbed while it runs.

Settings: /etc/aouateos/longpress.conf   ENABLED=yes  HOLD_MS=600  MOVE_PERCENT=1.5
"""
import os
import select
import sys
import threading
import time

EV_SYN, EV_KEY, EV_ABS = 0, 1, 3
SYN_REPORT = 0
BTN_TOUCH = 0x14A
BTN_LEFT, BTN_RIGHT = 0x110, 0x111
BTN_TOOL_PEN = 0x140
ABS_X, ABS_Y = 0x00, 0x01
ABS_MT_SLOT = 0x2F
ABS_MT_POSITION_X, ABS_MT_POSITION_Y = 0x35, 0x36
ABS_MT_TRACKING_ID = 0x39

IDLE, PENDING, PASS, HELD = "idle", "pending", "pass", "held"


class Filter:
    """The hold detector. Feed it one input frame (the events before a SYN_REPORT) at a time;
    it returns the frames to pass on. tick() reports a long press when the time is up."""

    def __init__(self, hold_s=0.6, move_units=40.0, multitouch=True):
        self.hold_s = hold_s
        self.move_units = move_units
        self.mt = multitouch
        self.mode = IDLE
        self.cur_slot = 0
        self.slots = {}          # slot -> [active, x, y]   (single touch uses slot 0)
        self.buffer = []
        self.t0 = 0.0
        self.start = None        # (x, y) where the finger came down
        self.slot_at_start = 0
        self.pen = 0             # last pen-in-range state seen / passed on (pens only)
        self.pen_sent = 0

    # -- tracking the physical device --------------------------------------------------
    def _track(self, frame):
        for typ, code, val in frame:
            if self.mt:
                if typ == EV_ABS and code == ABS_MT_SLOT:
                    self.cur_slot = val
                elif typ == EV_ABS and code == ABS_MT_TRACKING_ID:
                    s = self.slots.setdefault(self.cur_slot, [False, None, None])
                    s[0] = val != -1
                elif typ == EV_ABS and code == ABS_MT_POSITION_X:
                    self.slots.setdefault(self.cur_slot, [False, None, None])[1] = val
                elif typ == EV_ABS and code == ABS_MT_POSITION_Y:
                    self.slots.setdefault(self.cur_slot, [False, None, None])[2] = val
            else:
                s = self.slots.setdefault(0, [False, None, None])
                if typ == EV_KEY and code == BTN_TOUCH:
                    s[0] = bool(val)
                elif typ == EV_ABS and code == ABS_X:
                    s[1] = val
                elif typ == EV_ABS and code == ABS_Y:
                    s[2] = val

    def _active(self):
        return [s for s in self.slots.values() if s[0]]

    def _first_pos(self):
        act = self._active()
        if len(act) == 1 and act[0][1] is not None and act[0][2] is not None:
            return act[0][1], act[0][2]
        return None

    # -- one input frame -----------------------------------------------------------------
    def frame(self, events, now):
        for typ, code, val in events:
            if typ == EV_KEY and code == BTN_TOOL_PEN:
                self.pen = val
        was_held = self.mode == HELD
        out = self._frame(events, now)
        if was_held and self.mode == IDLE and self.pen != self.pen_sent:
            # The pen left (or came into) range while its touch was being swallowed: tell the copy.
            out = out + [[(EV_KEY, BTN_TOOL_PEN, self.pen)]]
        for fr in out:
            for typ, code, val in fr:
                if typ == EV_KEY and code == BTN_TOOL_PEN:
                    self.pen_sent = val
        return out

    def _frame(self, events, now):
        slot_before = self.cur_slot
        self._track(events)
        count = len(self._active())
        if self.mode == HELD:
            if count == 0:
                self.mode = IDLE
            return []
        if self.mode == PASS:
            if count == 0:
                self.mode = IDLE
            return [list(events)]
        if self.mode == IDLE:
            if count == 0:
                return [list(events)]
            if count > 1:
                self.mode = PASS
                return [self._resync(events, slot_before)]
            self.mode = PENDING
            self.t0 = now
            self.slot_at_start = slot_before
            self.start = self._first_pos()
            self.buffer = [list(events)]
            return []
        # PENDING
        if self.start is None:
            self.start = self._first_pos()
        if count == 0:
            out = self._flush(list(events))
            self.mode = IDLE
            return out
        if count > 1:
            self.mode = PASS
            return self._flush(list(events))
        pos = self._first_pos()
        if pos is not None and self.start is not None:
            dx, dy = pos[0] - self.start[0], pos[1] - self.start[1]
            if (dx * dx + dy * dy) ** 0.5 > self.move_units:
                self.mode = PASS
                return self._flush(list(events))
        self.buffer.append(list(events))
        return []

    def _resync(self, events, slot_before):
        # The virtual screen may be in a different slot than the real one after a dropped
        # touch: say which slot the first frame of a gesture is about.
        ev = list(events)
        if self.mt:
            ev.insert(0, (EV_ABS, ABS_MT_SLOT, slot_before))
        return ev

    def _flush(self, last):
        frames = self.buffer + [last]
        self.buffer = []
        if frames and self.mt:
            frames[0] = self._resync(frames[0], self.slot_at_start)
        return frames

    # -- time ----------------------------------------------------------------------------
    def deadline(self):
        return self.t0 + self.hold_s if self.mode == PENDING else None

    def tick(self, now):
        """Returns (x, y) of a long press when the hold time is up, else None."""
        if self.mode == PENDING and now - self.t0 >= self.hold_s:
            pos = self.start or self._first_pos()
            self.mode = HELD
            self.buffer = []
            return pos if pos is not None else (None, None)
        return None


def read_conf(path="/etc/aouateos/longpress.conf"):
    conf = {"ENABLED": "yes", "HOLD_MS": "600", "MOVE_PERCENT": "1.5"}
    try:
        for line in open(path):
            line = line.split("#", 1)[0].strip()
            if "=" in line:
                k, v = line.split("=", 1)
                conf[k.strip().upper()] = v.strip().strip("\"'")
    except OSError:
        pass
    return conf


# ---- the part that talks to the kernel (needs python3-evdev and root) ----------------------
def is_touchscreen(dev, sysfs="/sys/class/input"):
    from evdev import ecodes as e
    caps = dev.capabilities()
    keys = caps.get(e.EV_KEY, [])
    absc = [a[0] if isinstance(a, tuple) else a for a in caps.get(e.EV_ABS, [])]
    if e.BTN_TOUCH not in keys:
        return False
    if not ((e.ABS_MT_POSITION_X in absc) or (e.ABS_X in absc)):
        return False
    name = os.path.basename(dev.path)
    try:
        if "/virtual/" in os.path.realpath(os.path.join(sysfs, name)):
            return False                      # our own relay, or another virtual device
        props = int(open(os.path.join(sysfs, name, "device", "properties")).read().strip() or "0", 16)
    except (OSError, ValueError):
        return False
    return bool(props & 2)                    # INPUT_PROP_DIRECT: a screen, not a touchpad


def run_device(path, hold_s, move_pct, stop):
    from evdev import AbsInfo, InputDevice, UInput
    from evdev import ecodes as e
    dev = InputDevice(path)
    caps = dev.capabilities()
    absmap = {a[0]: a[1] for a in caps.get(e.EV_ABS, [])}
    mt = e.ABS_MT_SLOT in absmap
    ax, ay = (e.ABS_MT_POSITION_X, e.ABS_MT_POSITION_Y) if mt else (e.ABS_X, e.ABS_Y)
    info_x, info_y = absmap[ax], absmap[ay]
    span = max(info_x.max - info_x.min, info_y.max - info_y.min, 1)
    filt = Filter(hold_s, span * move_pct / 100.0, mt)
    relay = UInput.from_device(dev, name=dev.name)
    pointer = UInput(
        {e.EV_KEY: [e.BTN_LEFT, e.BTN_RIGHT],
         e.EV_ABS: [(e.ABS_X, AbsInfo(0, info_x.min, info_x.max, 0, 0, info_x.resolution)),
                    (e.ABS_Y, AbsInfo(0, info_y.min, info_y.max, 0, 0, info_y.resolution))]},
        name="AouateOS touch long-press pointer")
    dev.grab()
    print(f"long-press: {dev.name} ({path}), hold {hold_s:.2f}s", flush=True)
    pending = []

    def emit(frames):
        for fr in frames:
            for typ, code, val in fr:
                relay.write(typ, code, val)
            relay.syn()

    try:
        while not stop.is_set():
            dl = filt.deadline()
            timeout = 0.5 if dl is None else max(0.0, dl - time.monotonic())
            r, _, _ = select.select([dev.fd], [], [], timeout)
            if r:
                for ev in dev.read():
                    if ev.type == EV_SYN and ev.code == SYN_REPORT:
                        emit(filt.frame(pending, time.monotonic()))
                        pending = []
                    elif ev.type == EV_SYN:
                        continue          # SYN_DROPPED etc: the next full frame resyncs
                    else:
                        pending.append((ev.type, ev.code, ev.value))
            hit = filt.tick(time.monotonic())
            if hit is not None:
                x, y = hit
                if x is not None:
                    pointer.write(e.EV_ABS, e.ABS_X, x)
                    pointer.write(e.EV_ABS, e.ABS_Y, y)
                    pointer.syn()
                    pointer.write(e.EV_KEY, e.BTN_RIGHT, 1)
                    pointer.syn()
                    time.sleep(0.05)
                    pointer.write(e.EV_KEY, e.BTN_RIGHT, 0)
                    pointer.syn()
    finally:
        try:
            dev.ungrab()
        except OSError:
            pass
        relay.close()
        pointer.close()


def main():
    conf = read_conf()
    if conf["ENABLED"].lower() not in ("yes", "true", "on", "1"):
        print("long-press: disabled in /etc/aouateos/longpress.conf")
        return 0
    try:
        hold_s = max(0.3, min(3.0, int(conf["HOLD_MS"]) / 1000.0))
        move_pct = max(0.3, min(10.0, float(conf["MOVE_PERCENT"])))
    except ValueError:
        hold_s, move_pct = 0.6, 1.5
    from evdev import InputDevice, list_devices
    stop = threading.Event()
    running = {}
    while True:
        for path in list_devices():
            t = running.get(path)
            if t is not None and t.is_alive():
                continue
            try:
                dev = InputDevice(path)
                ok = is_touchscreen(dev)
                dev.close()
            except OSError:
                continue
            if not ok:
                continue
            t = threading.Thread(target=_safe, args=(path, hold_s, move_pct, stop), daemon=True)
            running[path] = t
            t.start()
        time.sleep(5)


def _safe(path, hold_s, move_pct, stop):
    try:
        run_device(path, hold_s, move_pct, stop)
    except Exception as exc:                  # unplugged, busy, ...: tried again by the scan
        print(f"long-press: {path}: {exc}", file=sys.stderr, flush=True)


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/python3
"""Power button tune: play a MIDI file on the PC speaker when the power button is pressed.

  powertune.py watch            run as a service: wait for the power button (aouateos-hw powerkey tune)
  powertune.py play [FILE]      play a file now (default /rick/roll.mid, else a short built-in jingle)
  powertune.py --selftest

The PC speaker plays one note at a time, so the file is flattened to its melody: at each moment the
highest sounding note wins, the drum channel is skipped. Needs the pcspkr kernel module and root.
"""
import glob
import os
import select
import struct
import subprocess
import sys
import time

TUNE_DIR = os.environ.get("AOUATEOS_TUNE_DIR", "/rick")
TUNE_FILE = os.path.join(TUNE_DIR, "roll.mid")
HW_CONF = os.environ.get("AOUATEOS_HW_CONF", "/etc/aouateos/hw.conf")
SYSFS = os.environ.get("AOUATEOS_SYSFS_INPUT", "/sys/class/input")
DEVDIR = os.environ.get("AOUATEOS_DEV_INPUT", "/dev/input")
MAX_BYTES = 1 << 20          # never parse more than 1 MiB
MAX_MS = 5 * 60 * 1000       # never play longer than five minutes
MAX_SEGMENTS = 20000
EV_KEY, EV_SND, KEY_POWER, SND_TONE = 0x01, 0x12, 116, 0x02
EVENT = struct.Struct("llHHi")   # struct input_event on 64-bit Linux
JINGLE = [(523, 120), (0, 30), (659, 120), (0, 30), (784, 120), (0, 30), (1047, 260)]  # a short original jingle


# ---- MIDI -> a list of (frequency Hz, milliseconds); 0 Hz is a rest -----------------------------
def _vlq(d, i):
    v = 0
    for _ in range(4):
        if i >= len(d):
            raise ValueError("truncated")
        b = d[i]
        i += 1
        v = (v << 7) | (b & 0x7F)
        if not b & 0x80:
            return v, i
    raise ValueError("bad length")


def midi_to_tones(data):
    """Parse a Standard MIDI File (format 0 or 1) into the melody as (Hz, ms) pairs. Raises ValueError."""
    if len(data) > MAX_BYTES:
        raise ValueError("file is too big")
    if data[:4] != b"MThd" or len(data) < 14:
        raise ValueError("not a MIDI file")
    hlen = struct.unpack(">I", data[4:8])[0]
    fmt, ntrk, div = struct.unpack(">HHH", data[8:14])
    if fmt > 1:
        raise ValueError("only format 0 and 1 files are supported")
    if div & 0x8000 or div == 0:
        raise ValueError("this time base is not supported")
    i = 8 + hlen
    notes, tempos = [], [(0, 500000)]
    for _ in range(ntrk):
        if i + 8 > len(data):
            break
        if data[i:i + 4] != b"MTrk":
            raise ValueError("bad track")
        tlen = struct.unpack(">I", data[i + 4:i + 8])[0]
        j, end = i + 8, min(len(data), i + 8 + tlen)
        i = i + 8 + tlen
        tick, running = 0, 0
        while j < end:
            dt, j = _vlq(data, j)
            tick += dt
            if j >= end:
                break
            st = data[j]
            if st == 0xFF:                              # meta
                if j + 1 >= end:
                    break
                mtype = data[j + 1]
                ln, j = _vlq(data, j + 2)
                if mtype == 0x51 and ln == 3 and j + 3 <= end:
                    tempos.append((tick, int.from_bytes(data[j:j + 3], "big")))
                j += ln
                if mtype == 0x2F:
                    break
                continue
            if st in (0xF0, 0xF7):                       # sysex
                ln, j = _vlq(data, j + 1)
                j += ln
                continue
            if st & 0x80:
                running = st
                j += 1
            elif not running:
                raise ValueError("bad event")
            kind, ch = running & 0xF0, running & 0x0F
            need = 1 if kind in (0xC0, 0xD0) else 2
            if j + need > end:
                break
            a = data[j]
            b = data[j + 1] if need == 2 else 0
            j += need
            if ch == 9:                                   # drums
                continue
            if kind == 0x90 and b > 0:
                notes.append((tick, 1, a, ch))
            elif kind == 0x80 or (kind == 0x90 and b == 0):
                notes.append((tick, 0, a, ch))
    if not notes:
        raise ValueError("no notes found")
    tempos.sort(key=lambda x: x[0])                      # stable: a tempo set at tick 0 replaces the default
    notes.sort(key=lambda n: (n[0], n[1]))               # note-offs before note-ons at the same tick

    def seconds(t):
        s, last_t, us = 0.0, 0, 500000
        for tt, tu in tempos:
            if tt >= t:
                break
            s += (tt - last_t) * us / div / 1e6
            last_t, us = tt, tu
        return s + (t - last_t) * us / div / 1e6

    active = {}
    segs, cur, cur_start = [], None, 0
    idx = 0
    while idx < len(notes):
        t = notes[idx][0]
        while idx < len(notes) and notes[idx][0] == t:
            _t, on, note, ch = notes[idx]
            if on:
                active[(note, ch)] = True
            else:
                active.pop((note, ch), None)
            idx += 1
        top = max((n for n, _c in active), default=None)
        if top != cur:
            if t > cur_start or cur is not None:
                segs.append((cur_start, t, cur))
            cur, cur_start = top, t
        if len(segs) > MAX_SEGMENTS:
            raise ValueError("too many notes")
    out, total = [], 0
    for a, b, note in segs:
        ms = int(round((seconds(b) - seconds(a)) * 1000))
        if ms < 1:
            continue
        hz = 0 if note is None else int(round(440.0 * 2 ** ((note - 69) / 12.0)))
        if out and out[-1][0] == hz:
            out[-1] = (hz, out[-1][1] + ms)
        else:
            out.append((hz, ms))
        total += ms
        if total > MAX_MS:
            break
    while out and out[0][0] == 0:
        out.pop(0)
    if not out:
        raise ValueError("no notes found")
    return out


# ---- the speaker and the power button ----------------------------------------------------------
def find_event_device(name, sysfs=SYSFS, devdir=DEVDIR):
    """Path of the first input device with this exact name, or None."""
    for p in sorted(glob.glob(os.path.join(sysfs, "event*"))):
        try:
            with open(os.path.join(p, "device", "name")) as f:
                if f.read().strip() == name:
                    return os.path.join(devdir, os.path.basename(p))
        except OSError:
            continue
    return None


def tone_event(freq):
    return EVENT.pack(0, 0, EV_SND, SND_TONE, int(freq))


def play(tones, dev_path=None, sleep=time.sleep, stop=lambda: False):
    """Play (Hz, ms) pairs on the speaker. Returns True if it played to the end."""
    dev_path = dev_path or find_event_device("PC Speaker")
    if not dev_path:
        print("powertune: no PC speaker found (is the pcspkr module loaded, and does this machine have one?)", file=sys.stderr)
        return False
    fd = os.open(dev_path, os.O_WRONLY)
    try:
        for hz, ms in tones:
            if stop():
                return False
            os.write(fd, tone_event(hz))
            sleep(ms / 1000.0)
        return True
    finally:
        try:
            os.write(fd, tone_event(0))
        finally:
            os.close(fd)


def load_tones(path=TUNE_FILE):
    """The file's melody, or the built-in jingle when it is missing or unreadable (says why on stderr)."""
    try:
        with open(path, "rb") as f:
            return midi_to_tones(f.read(MAX_BYTES + 1))
    except FileNotFoundError:
        print(f"powertune: {path} not found; playing the built-in jingle", file=sys.stderr)
    except (OSError, ValueError) as exc:
        print(f"powertune: can't use {path} ({exc}); playing the built-in jingle", file=sys.stderr)
    return list(JINGLE)


def power_presses(buf):
    """Count power-button presses in a chunk of raw input events."""
    n = 0
    for off in range(0, len(buf) - EVENT.size + 1, EVENT.size):
        _s, _u, typ, code, val = EVENT.unpack_from(buf, off)
        if typ == EV_KEY and code == KEY_POWER and val == 1:
            n += 1
    return n


def mode(conf_path=HW_CONF):
    try:
        with open(conf_path) as f:
            for line in f:
                if line.startswith("powerkey="):
                    return line.split("=", 1)[1].strip()
    except OSError:
        pass
    return ""


def power_buttons(sysfs=SYSFS, devdir=DEVDIR):
    """Every input device called "Power Button" (there can be two: the ACPI fixed button and PNP0C0C)."""
    out = []
    for p in sorted(glob.glob(os.path.join(sysfs, "event*"))):
        try:
            with open(os.path.join(p, "device", "name")) as f:
                if f.read().strip() == "Power Button":
                    out.append(os.path.join(devdir, os.path.basename(p)))
        except OSError:
            pass
    return out


def watch():
    subprocess.run(["modprobe", "pcspkr"], check=False, stderr=subprocess.DEVNULL)
    paths = power_buttons()
    if not paths:
        print("powertune: no power button device found", file=sys.stderr)
        return 1
    fds = [os.open(p, os.O_RDONLY | os.O_NONBLOCK) for p in paths]
    print("powertune: watching " + ", ".join(paths), flush=True)
    playing = False
    while True:
        r, _, _ = select.select(fds, [], [], 5)
        presses = 0
        for fd in r:
            try:
                presses += power_presses(os.read(fd, EVENT.size * 32))
            except OSError:
                pass
        if not presses:
            continue
        m = mode()
        if m not in ("tune", "tune-poweroff"):
            continue                       # logind handles the button in every other mode
        if m == "tune-poweroff" and playing:
            subprocess.run(["systemctl", "poweroff"], check=False)
            continue
        playing = True
        stop_flag = {"stop": False}

        def should_stop():
            # a second press while playing stops the tune
            rr, _, _ = select.select(fds, [], [], 0)
            for fd2 in rr:
                try:
                    if power_presses(os.read(fd2, EVENT.size * 32)):
                        stop_flag["stop"] = True
                except OSError:
                    pass
            return stop_flag["stop"]

        finished = play(load_tones(), stop=should_stop)
        playing = False
        if m == "tune-poweroff" and (finished or stop_flag["stop"]):
            subprocess.run(["systemctl", "poweroff"], check=False)


def selftest():
    import tempfile
    bad = 0

    def chk(ok, what):
        nonlocal bad
        print(("PASS: " if ok else "FAIL: ") + what)
        bad += 0 if ok else 1

    def vlq(n):
        out = [n & 0x7F]
        n >>= 7
        while n:
            out.append((n & 0x7F) | 0x80)
            n >>= 7
        return bytes(reversed(out))

    def midi(events, div=480, tempo=500000):
        trk = b"\x00\xff\x51\x03" + tempo.to_bytes(3, "big")
        last = 0
        for t, data in events:
            trk += vlq(t - last) + data
            last = t
        trk += b"\x00\xff\x2f\x00"
        return b"MThd" + struct.pack(">IHHH", 6, 0, 1, div) + b"MTrk" + struct.pack(">I", len(trk)) + trk

    # A4 (440 Hz) for one beat, then C5 for one beat at 120 bpm = 500 ms each.
    f = midi([(0, bytes([0x90, 69, 90])), (480, bytes([0x80, 69, 0])), (480, bytes([0x90, 72, 90])), (960, bytes([0x80, 72, 0]))])
    chk(midi_to_tones(f) == [(440, 500), (523, 500)], "two notes")
    f = midi([(0, bytes([0x90, 60, 90])), (0, bytes([0x90, 72, 90])), (480, bytes([0x80, 72, 0])), (960, bytes([0x80, 60, 0]))])
    tones = midi_to_tones(f)
    chk(tones == [(523, 500), (262, 500)], "the highest note wins, then the lower one carries on")
    f = midi([(0, bytes([0x90, 69, 90])), (480, bytes([0x80, 69, 0])), (960, bytes([0x90, 69, 90])), (1440, bytes([0x80, 69, 0]))])
    chk(midi_to_tones(f) == [(440, 500), (0, 500), (440, 500)], "a rest between notes")
    f = midi([(0, bytes([0x99, 36, 100])), (480, bytes([0x89, 36, 0])), (480, bytes([0x90, 69, 90])), (960, bytes([0x80, 69, 0]))])
    chk(midi_to_tones(f) == [(440, 500)], "drum channel skipped, leading rest dropped")
    f = midi([(0, bytes([0x90, 69, 90])), (480, bytes([0x90, 69, 0]))], tempo=250000)
    chk(midi_to_tones(f) == [(440, 250)], "tempo is honoured, note-on with velocity 0 ends a note")
    for junk, what in ((b"hello", "not MIDI"), (b"MThd" + b"\x00" * 3, "truncated"), (midi([]), "no notes"), (b"x" * (MAX_BYTES + 1), "too big")):
        try:
            midi_to_tones(junk)
            chk(False, "refused: " + what)
        except ValueError:
            chk(True, "refused: " + what)
    bad_fuzz = 0
    import random
    rnd = random.Random(1)
    base = midi([(0, bytes([0x90, 69, 90])), (480, bytes([0x80, 69, 0]))])
    for _ in range(300):
        b = bytearray(base)
        for _k in range(rnd.randint(1, 6)):
            b[rnd.randrange(len(b))] = rnd.randrange(256)
        try:
            midi_to_tones(bytes(b))
        except ValueError:
            pass
        except Exception:  # noqa: BLE001
            bad_fuzz += 1
    chk(bad_fuzz == 0, "damaged files only ever raise ValueError")

    with tempfile.TemporaryDirectory() as t:
        dev = os.path.join(t, "spk")
        open(dev, "wb").close()
        waited = []
        ok = play([(440, 10), (0, 5)], dev_path=dev, sleep=waited.append)
        ev = open(dev, "rb").read()
        freqs = [EVENT.unpack_from(ev, o)[4] for o in range(0, len(ev), EVENT.size)]
        chk(ok and freqs == [440, 0, 0] and waited == [0.01, 0.005], "speaker gets each tone and is silenced at the end")
        open(dev, "wb").close()
        ok = play([(440, 10)] * 5, dev_path=dev, sleep=lambda s: None, stop=lambda: True)
        ev = open(dev, "rb").read()
        chk(not ok and [EVENT.unpack_from(ev, o)[4] for o in range(0, len(ev), EVENT.size)] == [0], "stopping silences the speaker")
        chk(load_tones(os.path.join(t, "missing.mid")) == JINGLE, "missing file: built-in jingle")
        p = os.path.join(t, "bad.mid")
        open(p, "wb").write(b"nope")
        chk(load_tones(p) == JINGLE, "unusable file: built-in jingle")
        good = os.path.join(t, "roll.mid")
        open(good, "wb").write(midi([(0, bytes([0x90, 69, 90])), (480, bytes([0x80, 69, 0]))]))
        chk(load_tones(good) == [(440, 500)], "file is used when it is fine")
        sysfs = os.path.join(t, "sys")
        for n, name in (("event3", "Power Button"), ("event4", "PC Speaker"), ("event5", "Power Button")):
            os.makedirs(os.path.join(sysfs, n, "device"))
            open(os.path.join(sysfs, n, "device", "name"), "w").write(name + "\n")
        chk(find_event_device("PC Speaker", sysfs, "/dev/input") == "/dev/input/event4", "speaker found by name")
        chk(power_buttons(sysfs, "/dev/input") == ["/dev/input/event3", "/dev/input/event5"], "both power buttons found")
        cfg = os.path.join(t, "hw.conf")
        open(cfg, "w").write("sleep=off\npowerkey=tune-poweroff\n")
        chk(mode(cfg) == "tune-poweroff" and mode(os.path.join(t, "none")) == "", "mode read from the hardware settings")
    press = EVENT.pack(0, 0, EV_KEY, KEY_POWER, 1) + EVENT.pack(0, 0, EV_KEY, KEY_POWER, 0) + EVENT.pack(0, 0, EV_KEY, 30, 1)
    chk(power_presses(press) == 1, "only a power-key press counts")
    return bad


def main(argv):
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__)
        return 0
    if argv[0] in ("--selftest", "selftest"):
        return 1 if selftest() else 0
    if argv[0] == "watch":
        return watch()
    if argv[0] == "play":
        tones = load_tones(argv[1]) if len(argv) > 1 else load_tones()
        return 0 if play(tones) else 1
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

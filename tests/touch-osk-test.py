#!/usr/bin/env python3
"""Touch long-press = right-click (the hold detector), the keyboard toggle and the panel button."""
import os, subprocess, sys, tempfile, stat
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PKG = os.path.join(ROOT, "packaging/aouateos-desktop")
sys.path.insert(0, os.path.join(PKG, "usr/lib/aouateos"))
import longpress as lp  # noqa: E402

fail = 0
def check(cond, what):
    global fail
    print(("PASS: " if cond else "FAIL: ") + what)
    if not cond:
        fail = 1

A, K, S = lp.EV_ABS, lp.EV_KEY, lp.EV_SYN
def down(slot, x, y, tid=1): return [(A, lp.ABS_MT_SLOT, slot), (A, lp.ABS_MT_TRACKING_ID, tid), (A, lp.ABS_MT_POSITION_X, x), (A, lp.ABS_MT_POSITION_Y, y), (K, lp.BTN_TOUCH, 1)]
def move(slot, x, y): return [(A, lp.ABS_MT_SLOT, slot), (A, lp.ABS_MT_POSITION_X, x), (A, lp.ABS_MT_POSITION_Y, y)]
def up(slot): return [(A, lp.ABS_MT_SLOT, slot), (A, lp.ABS_MT_TRACKING_ID, -1), (K, lp.BTN_TOUCH, 0)]
def flat(frames): return [e for f in frames for e in f]

def new(): return lp.Filter(hold_s=0.6, move_units=40, multitouch=True)

# a tap: nothing is passed on until the finger lifts, then the whole tap at once
f = new()
check(f.frame(down(0, 100, 100), 0.0) == [], "tap: touch-down is held back")
out = f.frame(up(0), 0.1)
check(len(out) == 2 and (A, lp.ABS_MT_TRACKING_ID, 1) in flat(out) and (A, lp.ABS_MT_TRACKING_ID, -1) in flat(out), "tap: passed on when the finger lifts")
check(f.tick(5.0) is None, "tap: no long press afterwards")

# a drag: passed on as soon as it moves past the threshold
f = new()
f.frame(down(0, 100, 100), 0.0)
check(f.frame(move(0, 110, 105), 0.1) == [], "small jitter stays held back")
out = f.frame(move(0, 300, 100), 0.2)
check(len(out) == 3, "drag: everything so far is passed on once it moves")
check(f.frame(move(0, 400, 100), 0.3) == [[(A, lp.ABS_MT_SLOT, 0), (A, lp.ABS_MT_POSITION_X, 400), (A, lp.ABS_MT_POSITION_Y, 100)]], "drag: later moves pass straight through")
check(f.tick(9.0) is None, "drag: never a long press")

# a long press
f = new()
f.frame(down(0, 1234, 567), 0.0)
check(f.deadline() == 0.6, "long press: deadline is the hold time")
check(f.tick(0.3) is None, "long press: not yet")
check(f.tick(0.65) == (1234, 567), "long press: reported at the spot, after the hold time")
check(f.frame(move(0, 1234, 568), 0.7) == [] and f.frame(up(0), 0.9) == [], "long press: the rest of the touch is swallowed")
out = f.frame(down(0, 50, 60), 1.5)
check(out == [] and f.deadline() == 1.5 + 0.6, "after a long press the next touch starts a new hold")

# two fingers: a gesture, passed on at once
f = new()
f.frame(down(0, 100, 100), 0.0)
out = f.frame(down(1, 300, 300, 2), 0.1)
check(len(out) == 2 and f.tick(5.0) is None, "second finger: passed on, no long press")

# after a swallowed touch the virtual screen is told which slot the next touch is about
f = new()
f.frame(down(1, 10, 10), 0.0)
f.tick(1.0)
f.frame(up(1), 1.1)
out = f.frame([(A, lp.ABS_MT_TRACKING_ID, 3), (A, lp.ABS_MT_POSITION_X, 20), (A, lp.ABS_MT_POSITION_Y, 20), (K, lp.BTN_TOUCH, 1)], 2.0)
f.frame([(A, lp.ABS_MT_TRACKING_ID, -1), (K, lp.BTN_TOUCH, 0)], 2.1)
check(out == [], "new touch after a long press is held back again")

# single-touch screens (no slots)
g = lp.Filter(0.6, 40, multitouch=False)
d = [(A, lp.ABS_X, 500), (A, lp.ABS_Y, 700), (K, lp.BTN_TOUCH, 1)]
check(g.frame(d, 0.0) == [] and g.tick(0.7) == (500, 700), "single-touch screen: long press works")
g.frame([(K, lp.BTN_TOUCH, 0)], 0.8)
out = g.frame(d, 1.0)
out = g.frame([(K, lp.BTN_TOUCH, 0)], 1.1)
check(len(out) == 2, "single-touch screen: tap passes on")

# a pen: in range, touches down, is held, leaves range while the touch is swallowed
pn = lp.Filter(0.6, 40, multitouch=False)
out = pn.frame([(K, lp.BTN_TOOL_PEN, 1), (A, lp.ABS_X, 10), (A, lp.ABS_Y, 20)], 0.0)
check(out == [[(K, lp.BTN_TOOL_PEN, 1), (A, lp.ABS_X, 10), (A, lp.ABS_Y, 20)]], "pen: hovering passes straight through")
check(pn.frame([(A, lp.ABS_X, 300), (A, lp.ABS_Y, 400), (K, lp.BTN_TOUCH, 1)], 1.0) == [] and pn.tick(1.7) == (300, 400), "pen: held on the screen = long press")
check(pn.frame([(K, lp.BTN_TOOL_PEN, 0)], 1.8) == [] , "pen: rest of the swallowed touch is dropped")
out = pn.frame([(K, lp.BTN_TOUCH, 0)], 1.9)
check(out == [[(K, lp.BTN_TOOL_PEN, 0)]], "pen: the copy is told the pen left range")
pn = lp.Filter(0.6, 40, multitouch=False)
pn.frame([(K, lp.BTN_TOOL_PEN, 1)], 0.0)
pn.frame([(A, lp.ABS_X, 5), (A, lp.ABS_Y, 5), (K, lp.BTN_TOUCH, 1)], 0.1)
out = pn.frame([(K, lp.BTN_TOUCH, 0)], 0.2)
check(len(out) == 2 and pn.tick(5.0) is None, "pen: a tap passes on")

# settings file
with tempfile.TemporaryDirectory() as t:
    p = os.path.join(t, "c")
    open(p, "w").write("HOLD_MS=800  # slow\nENABLED=no\n")
    c = lp.read_conf(p)
    check(c["HOLD_MS"] == "800" and c["ENABLED"] == "no" and c["MOVE_PERCENT"] == "1.5", "settings file read, defaults kept")

# ---- aouateos-osk with stub tools ----
with tempfile.TemporaryDirectory() as t:
    bindir = os.path.join(t, "bin"); os.makedirs(bindir)
    log = os.path.join(t, "log"); state = os.path.join(t, "running")
    def stub(name, body):
        p = os.path.join(bindir, name)
        open(p, "w").write("#!/bin/sh\n" + body)
        os.chmod(p, 0o755)
    stub("onboard", f': > "{state}"\necho onboard-started >> "{log}"\n')
    stub("pgrep", f'[ -e "{state}" ]\n')
    stub("dbus-send", f'echo "$*" >> "{log}"\nexit 0\n')
    env = dict(os.environ, PATH=bindir + ":" + os.environ["PATH"], AOUATEOS_OSK_TRIES="3")
    osk = os.path.join(PKG, "usr/bin/aouateos-osk")
    subprocess.run(["sh", osk, "toggle"], env=env, check=True)
    txt = open(log).read()
    check("onboard-started" in txt and "Keyboard.Show" in txt and "ToggleVisible" not in txt, "toggle with no keyboard running: starts it and shows it")
    open(log, "w").close()
    subprocess.run(["sh", osk, "toggle"], env=env, check=True)
    txt = open(log).read()
    check("onboard-started" not in txt and "Keyboard.ToggleVisible" in txt, "toggle with the keyboard running: toggles it")
    open(log, "w").close()
    subprocess.run(["sh", osk, "hide"], env=env, check=True)
    check("Keyboard.Hide" in open(log).read(), "hide")
    os.remove(state)
    open(log, "w").close()
    subprocess.run(["sh", osk, "start"], env=env, check=True)
    txt = open(log).read()
    check("onboard-started" in txt and "Keyboard.Show" not in txt, "start: running but not shown")
    check(subprocess.run(["sh", osk, "bogus"], env=env, capture_output=True).returncode == 2, "unknown command refused")

# ---- the panel button (stub xfconf-query keeps a tiny fake panel) ----
with tempfile.TemporaryDirectory() as t:
    bindir = os.path.join(t, "bin"); os.makedirs(bindir)
    calls = os.path.join(t, "calls")
    open(os.path.join(bindir, "xfconf-query"), "w").write(f'''#!/bin/bash
echo "$*" >> "{calls}"
case "$*" in
  *"-p /panels/panel-1/plugin-ids"*"-a"*) exit 0 ;;
  *"-p /panels/panel-1/plugin-ids"*) printf 'Value is an array with 3 items:\\n\\n1\\n2\\n3\\n' ;;
  *"-p /plugins/plugin-3") echo clock ;;
  *"-p /plugins/plugin-"*) echo whatever ;;
  *"-l") printf '/plugins/plugin-1\\n/plugins/plugin-2\\n/plugins/plugin-3\\n' ;;
esac
exit 0
''')
    os.chmod(os.path.join(bindir, "xfconf-query"), 0o755)
    open(os.path.join(bindir, "xfce4-panel"), "w").write("#!/bin/sh\nexit 0\n"); os.chmod(os.path.join(bindir, "xfce4-panel"), 0o755)
    home = os.path.join(t, "home"); os.makedirs(home)
    kit = os.path.join(t, "touch-kit")
    desk = os.path.join(PKG, "usr/share/aouateos/touch/aouateos-keyboard.desktop")
    script = os.path.join(PKG, "usr/lib/aouateos/osk-button.sh")
    src = open(script).read().replace("/etc/aouateos/touch-kit", kit)
    p = os.path.join(t, "button.sh"); open(p, "w").write(src)
    env = dict(os.environ, PATH=bindir + ":" + os.environ["PATH"], HOME=home, XDG_CONFIG_HOME=os.path.join(home, ".config"), AOUATEOS_OSK_DESKTOP=desk)
    subprocess.run(["bash", p], env=env, check=True)
    check(not os.path.exists(calls), "panel button: nothing happens on a non-touch install")
    open(kit, "w").close()
    subprocess.run(["bash", p], env=env, check=True)
    c = open(calls).read()
    check("plugin-4 -n -t string -s launcher" in c and "plugin-4/items -n -a -t string -s aouateos-keyboard.desktop" in c, "panel button: a launcher plugin is created")
    check("-t int -s 1 -t int -s 2 -t int -s 4 -t int -s 3" in c, "panel button: placed just before the clock")
    check(os.path.exists(os.path.join(home, ".config/xfce4/panel/launcher-4/aouateos-keyboard.desktop")), "panel button: launcher file in place")
    check(os.path.exists(os.path.join(home, ".config/aouateos/osk-button.done")), "panel button: done marker")
    n = len(open(calls).read().splitlines())
    subprocess.run(["bash", p], env=env, check=True)
    check(len(open(calls).read().splitlines()) == n, "panel button: only once per user")

# ---- the sound applet on the panel ----
with tempfile.TemporaryDirectory() as t:
    bindir = os.path.join(t, "bin"); os.makedirs(bindir)
    calls = os.path.join(t, "calls")
    stub = f'''#!/bin/bash
echo "$*" >> "{calls}"
case "$*" in
  *"-p /panels/panel-1/plugin-ids"*"-a"*) exit 0 ;;
  *"-p /panels/panel-1/plugin-ids"*) printf 'Value is an array with 3 items:\\n\\n1\\n2\\n3\\n' ;;
  *"-p /plugins/plugin-3") echo clock ;;
  *"-p /plugins/plugin-"*) echo whatever ;;
  *"-l") printf '/plugins/plugin-1\\n/plugins/plugin-2\\n/plugins/plugin-3\\n' ;;
esac
exit 0
'''
    open(os.path.join(bindir, "xfconf-query"), "w").write(stub); os.chmod(os.path.join(bindir, "xfconf-query"), 0o755)
    open(os.path.join(bindir, "xfce4-panel"), "w").write("#!/bin/sh\nexit 0\n"); os.chmod(os.path.join(bindir, "xfce4-panel"), 0o755)
    home = os.path.join(t, "home"); os.makedirs(home)
    fake = os.path.join(t, "libpulseaudio-plugin.so")
    script = os.path.join(PKG, "usr/lib/aouateos/panel-sound.sh")
    env = dict(os.environ, PATH=bindir + ":" + os.environ["PATH"], HOME=home, XDG_CONFIG_HOME=os.path.join(home, ".config"), AOUATEOS_PULSE_PLUGIN=fake)
    subprocess.run(["bash", script], env=env, check=True)
    check(not os.path.exists(calls), "sound applet: nothing happens when the plugin isn't installed")
    open(fake, "w").close()
    subprocess.run(["bash", script], env=env, check=True)
    c = open(calls).read()
    check("plugin-4 -n -t string -s pulseaudio" in c, "sound applet: plugin is created")
    check("-t int -s 1 -t int -s 2 -t int -s 4 -t int -s 3" in c, "sound applet: placed just before the clock")
    check(os.path.exists(os.path.join(home, ".config/aouateos/sound-applet.done")), "sound applet: done marker")
    n = len(open(calls).read().splitlines())
    subprocess.run(["bash", script], env=env, check=True)
    check(len(open(calls).read().splitlines()) == n, "sound applet: only once per user")

# ---- the power options button (only on machines with a battery) ----
with tempfile.TemporaryDirectory() as t:
    bindir = os.path.join(t, "bin"); os.makedirs(bindir)
    calls = os.path.join(t, "calls")
    stub = open(os.path.join(bindir, "xfconf-query"), "w")
    stub.write(f'''#!/bin/bash
echo "$*" >> "{calls}"
case "$*" in
  *"-p /panels/panel-1/plugin-ids"*"-a"*) exit 0 ;;
  *"-p /panels/panel-1/plugin-ids"*) printf 'Value is an array with 3 items:\\n\\n1\\n2\\n3\\n' ;;
  *"-p /plugins/plugin-3") echo clock ;;
  *"-p /plugins/plugin-"*) echo whatever ;;
  *"-l") printf '/plugins/plugin-1\\n/plugins/plugin-2\\n/plugins/plugin-3\\n' ;;
esac
exit 0
'''); stub.close(); os.chmod(os.path.join(bindir, "xfconf-query"), 0o755)
    open(os.path.join(bindir, "xfce4-panel"), "w").write("#!/bin/sh\nexit 0\n"); os.chmod(os.path.join(bindir, "xfce4-panel"), 0o755)
    home = os.path.join(t, "home"); os.makedirs(home)
    ps = os.path.join(t, "ps"); os.makedirs(ps)
    script = os.path.join(PKG, "usr/lib/aouateos/panel-power.sh")
    desk = os.path.join(PKG, "usr/share/aouateos/power/aouateos-power.desktop")
    env = dict(os.environ, PATH=bindir + ":" + os.environ["PATH"], HOME=home, XDG_CONFIG_HOME=os.path.join(home, ".config"), AOUATEOS_POWER_SUPPLY=ps, AOUATEOS_POWER_DESKTOP=desk)
    subprocess.run(["bash", script], env=env, check=True)
    check(not os.path.exists(calls), "power button: nothing happens without a battery")
    os.makedirs(os.path.join(ps, "BAT0"))
    subprocess.run(["bash", script], env=env, check=True)
    c = open(calls).read()
    check("plugin-4/items -n -a -t string -s aouateos-power.desktop" in c and "-t int -s 1 -t int -s 2 -t int -s 4 -t int -s 3" in c, "power button: launcher placed before the clock")
    check(os.path.exists(os.path.join(home, ".config/xfce4/panel/launcher-4/aouateos-power.desktop")), "power button: launcher file in place")
    n = len(open(calls).read().splitlines())
    subprocess.run(["bash", script], env=env, check=True)
    check(len(open(calls).read().splitlines()) == n, "power button: only once per user")
    # a launcher from the first version (battery icon) is updated in place
    lf = os.path.join(home, ".config/xfce4/panel/launcher-4/aouateos-power.desktop")
    check("Icon=/usr/share/aouateos/power/aouateos-power.svg" in open(lf).read(), "power button: new launcher uses the dial icon")
    txt = open(lf).read().replace("Icon=/usr/share/aouateos/power/aouateos-power.svg", "Icon=battery")
    open(lf, "w").write(txt)
    subprocess.run(["bash", script], env=env, check=True)
    check("Icon=battery" not in open(lf).read() and "aouateos-power.svg" in open(lf).read(), "power button: old battery icon is replaced")

sys.exit(fail)

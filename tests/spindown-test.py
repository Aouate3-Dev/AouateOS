#!/usr/bin/env python3
"""aouateos-spindown against pretend drives: a SATA drive (its own timer), a SAS drive (idle watcher),
an SSD and a USB stick (never touched) and a hard drive that holds the system (refused)."""
import importlib.machinery
import importlib.util
import json
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOOL = os.path.join(ROOT, "packaging/aouateos-nas/usr/sbin/aouateos-spindown")
fails = 0


def ok(m):
    print("  PASS  " + m)


def no(m):
    global fails
    fails += 1
    print("  FAIL  " + m)


def check(cond, m):
    ok(m) if cond else no(m)


t = tempfile.mkdtemp()
for d in ("bin", "byid", "sys", "etc"):
    os.makedirs(os.path.join(t, d))
calls = os.path.join(t, "calls")
open(calls, "w").close()


def stub(name, body):
    p = os.path.join(t, "bin", name)
    with open(p, "w") as f:
        f.write("#!/bin/bash\n" + body + "\n")
    os.chmod(p, 0o755)


devs = {"blockdevices": [
    {"path": "/dev/sda", "type": "disk", "rota": True, "tran": "sata", "model": "WDC WD240", "serial": "SATA1", "size": 24000000000000},
    {"path": "/dev/sdb", "type": "disk", "rota": True, "tran": "sas", "model": "ST24000NM", "serial": "SAS1", "size": 24000000000000},
    {"path": "/dev/sdc", "type": "disk", "rota": False, "tran": "sata", "model": "SSD", "serial": "SSD1", "size": 500000000000},
    {"path": "/dev/sdd", "type": "disk", "rota": True, "tran": "usb", "model": "Stick", "serial": "USB1", "size": 1000000000},
    {"path": "/dev/sde", "type": "disk", "rota": True, "tran": "sata", "model": "Old", "serial": "SYS1", "size": 1000000000000},
]}
with open(os.path.join(t, "devs.json"), "w") as f:
    json.dump(devs, f)
stub("lsblk", f'''case "$*" in
 *-rno*MOUNTPOINTS*/dev/sde) echo /; echo /boot ;;
 *-rno*MOUNTPOINTS*) ;;
 *) cat "{t}/devs.json" ;;
esac''')
stub("hdparm", f'''echo "hdparm $*" >> "{calls}"
if [ "$1" = -C ]; then [ -e "{t}/asleep.$(basename "$2")" ] && echo " drive state is:  standby" || echo " drive state is:  active/idle"; fi
if [ "$1" = -y ]; then touch "{t}/asleep.$(basename "$2")"; fi''')
stub("sdparm", f'''echo "sdparm $*" >> "{calls}"
d=$(basename "${{@: -1}}")
case "$1" in
 --command=ready) if [ -e "{t}/asleep.$d" ]; then echo "    Not ready, initializing command required"; exit 2; fi; exit 0 ;;
 --command=stop) [ -e "{t}/stopfail" ] && exit 5; touch "{t}/asleep.$d" ;;
 --command=start) rm -f "{t}/asleep.$d" ;;
esac''')
stub("systemctl", f'echo "systemctl $*" >> "{calls}"')
stub("dd", f'echo "dd $*" >> "{calls}"; rm -f "{t}/asleep.sda"')
# a by-id link must resolve to a name ending in the device, so point the links at files named like the devices
os.makedirs(os.path.join(t, "devfiles"), exist_ok=True)
for dev in ("sda", "sdb", "sde"):
    os.makedirs(os.path.join(t, "sys", dev), exist_ok=True)
    open(os.path.join(t, "sys", dev, "stat"), "w").write("10 0 80 0 5 0 40 0 0 0 0\n")
for name, dev in (("wwn-0x5000c500aaaa0001", "sda"), ("ata-WDC_WD240_SATA1", "sda"), ("wwn-0x5000c500bbbb0002", "sdb"),
                  ("scsi-SSEAGATE_SAS1", "sdb"), ("wwn-0x5000c500bbbb0002-part1", "sdb"), ("ata-Old_SYS1", "sde")):
    open(os.path.join(t, "devfiles", dev), "w").close()
    os.symlink(os.path.join(t, "devfiles", dev), os.path.join(t, "byid", name))

env = dict(os.environ, PATH=os.path.join(t, "bin") + ":" + os.environ["PATH"], AOUATEOS_SPINDOWN_CONF=os.path.join(t, "etc/spindown.conf"),
           AOUATEOS_BYID=os.path.join(t, "byid"), AOUATEOS_SYSBLOCK=os.path.join(t, "sys"), AOUATEOS_SPINDOWN_POLL="1")


def run(*a):
    p = subprocess.run([sys.executable, "-I", TOOL, *a], capture_output=True, text=True, env=env)
    return p.returncode, p.stdout + p.stderr


def log():
    return open(calls).read()


if os.geteuid() != 0:
    print("spindown-test: run as root (sudo); skipping")
    sys.exit(0)

rc, out = run("status", "--json")
st = json.loads(out)
paths = [s["device"] for s in st]
check(paths == ["/dev/sda", "/dev/sdb", "/dev/sde"], "lists only hard drives (no SSD, no USB): %s" % paths)
check(st[0]["id"] == "wwn-0x5000c500aaaa0001" and st[1]["id"] == "wwn-0x5000c500bbbb0002", "uses each drive's WWN as its permanent ID")
check(st[0]["kind"] == "ata" and st[1]["kind"] == "scsi", "tells SATA from SAS")
check(st[2]["system"] is True and st[0]["system"] is False, "recognises the drive holding the system")

rc, out = run("set", "/dev/sda", "30")
check(rc == 0 and "hdparm -S 241 /dev/sda" in log(), "SATA: 30 minutes becomes the drive's own timer (hdparm -S 241)")
run("set", "/dev/sda", "10")
check("hdparm -S 120 /dev/sda" in log(), "SATA: 10 minutes = 120 five-second steps")
run("set", "/dev/sda", "60")
check("hdparm -S 242 /dev/sda" in log(), "SATA: 60 minutes = code 242")
rc, out = run("set", "/dev/sdb", "20")
check(rc == 0, "SAS: set accepted: " + out)
conf = open(env["AOUATEOS_SPINDOWN_CONF"]).read()
check("wwn-0x5000c500aaaa0001 60" in conf and "wwn-0x5000c500bbbb0002 20" in conf, "settings kept by permanent ID")
check("systemctl enable aouateos-spindown.service" in log() and "systemctl restart aouateos-spindown.service" in log(), "service enabled and restarted")
for bad in (["set", "/dev/sda", "4"], ["set", "/dev/sda", "601"], ["set", "/dev/sda", "x"], ["set", "/dev/sda;reboot", "30"], ["set", "/dev/sdc", "30"],
            ["set", "/dev/sdd", "30"], ["set", "/dev/sde", "30"], ["set", "/etc/passwd", "30"], ["now", "/dev/sde"], ["wake", "/dev/sdc"], ["bogus"]):
    rc, out = run(*bad)
    check(rc != 0, "refused: %s" % " ".join(bad))

# boot: SATA timers are set again
open(calls, "w").close()
rc, out = run("apply")
check(rc == 0 and "hdparm -S 242 /dev/sda" in log() and "sdparm" not in log(), "apply re-sets the SATA timer only")

# test buttons
run("now", "/dev/sda")
check("hdparm -y /dev/sda" in log(), "SATA: sleep now = hdparm -y")
rc, out = run("status", "--json")
check({s["device"]: s["state"] for s in json.loads(out)}["/dev/sda"] == "asleep", "status shows a sleeping SATA drive")
run("wake", "/dev/sda")
rc, out = run("status", "--json")
check({s["device"]: s["state"] for s in json.loads(out)}["/dev/sda"] == "spinning", "wake brings it back")
run("now", "/dev/sdb")
rc, out = run("status", "--json")
check("sdparm --command=stop /dev/sdb" in log() and {s["device"]: s["state"] for s in json.loads(out)}["/dev/sdb"] == "asleep", "SAS: sleep now stops the unit; status says asleep")
run("wake", "/dev/sdb")
check("sdparm --command=start /dev/sdb" in log(), "SAS: wake starts the unit")

# the idle watcher
loader = importlib.machinery.SourceFileLoader("spin", TOOL)
spec = importlib.util.spec_from_loader("spin", loader)
spin = importlib.util.module_from_spec(spec)
os.environ.update({k: env[k] for k in ("AOUATEOS_SPINDOWN_CONF", "AOUATEOS_BYID", "AOUATEOS_SYSBLOCK")})
os.environ["PATH"] = env["PATH"]
loader.exec_module(spin)
for f in os.listdir(t):
    if f.startswith("asleep."):
        os.remove(os.path.join(t, f))
open(calls, "w").close()
state = {}
check(spin.daemon_step(state, 1000) == [], "watcher: first look only notes the activity")
check(spin.daemon_step(state, 1000 + 19 * 60) == [], "watcher: 19 idle minutes is not enough for 20")
m = spin.daemon_step(state, 1000 + 20 * 60 + 1)
check(len(m) == 1 and "/dev/sdb" in m[0] and "stopped" in m[0] and "sdparm --command=stop /dev/sdb" in log(), "watcher: stops the SAS drive after 20 idle minutes: %s" % m)
check("/dev/sda" not in log().split("sdparm")[-1] and "hdparm -y" not in log(), "watcher: never touches the SATA drive (its own timer does that)")
before = log()
spin.daemon_step(state, 1000 + 40 * 60)
check(log() == before, "watcher: doesn't stop an already stopped drive again")
open(os.path.join(t, "sys/sdb/stat"), "w").write("11 0 88 0 5 0 40 0 0 0 0\n")  # someone read from it
m = spin.daemon_step(state, 1000 + 41 * 60)
check(len(m) == 1 and "woke up" in m[0], "watcher: notices the drive was used again")
check(spin.daemon_step(state, 1000 + 50 * 60) == [], "watcher: idle clock restarted after the use")
open(os.path.join(t, "stopfail"), "w").close()
state2 = {}
spin.daemon_step(state2, 0)
m = spin.daemon_step(state2, 25 * 60)
check(len(m) == 1 and "couldn't stop" in m[0] and state2[next(iter(state2))]["stopped"] is False, "watcher: reports a failed stop and tries again later")
os.remove(os.path.join(t, "stopfail"))

# clear
rc, out = run("clear", "/dev/sdb")
check(rc == 0 and "wwn-0x5000c500bbbb0002" not in open(env["AOUATEOS_SPINDOWN_CONF"]).read(), "clear removes the setting")
open(calls, "w").close()
run("clear", "/dev/sda")
check("hdparm -S 0 /dev/sda" in log(), "clear turns the SATA drive's own timer off")

print("spindown: all good" if not fails else "spindown: %d FAILED" % fails)
sys.exit(1 if fails else 0)

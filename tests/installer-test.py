#!/usr/bin/env python3
"""Checks the graphical installer (Calamares) files: config syntax, the job module's
logic with a fake libcalamares, and the live-session pieces."""
import os, re
import sys
import tempfile
import types

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PKG = os.path.join(ROOT, "packaging", "aouateos-installer")
CAL = os.path.join(PKG, "usr/share/aouateos/calamares")
fails = []


def check(ok, msg):
    if not ok:
        fails.append(msg)


# ---- the job module, with a fake libcalamares ----
calls, store = [], {}
fake = types.ModuleType("libcalamares")
fake.globalstorage = types.SimpleNamespace(value=lambda k: store.get(k))
fake.utils = types.SimpleNamespace(target_env_call=lambda c: calls.append(c) or 0)
sys.modules["libcalamares"] = fake
sys.dont_write_bytecode = True
import importlib.util
spec = importlib.util.spec_from_file_location("job", os.path.join(PKG, "usr/lib/aouateos/calamares/modules/aouateos/main.py"))
job = importlib.util.module_from_spec(spec)
spec.loader.exec_module(job)

check(job.pick("steam, bogus;rdp", job.EXTRAS) == ["steam", "rdp"], "pick() should keep only known ids")
check(job.pick(["xfce", "xfce"], job.DESKTOPS) == ["xfce"], "pick() should de-duplicate")
check(job.pick(None, job.EXTRAS) == [], "pick(None)")
t = job.choices_text("xfce", ["steam", "rdp"], ["devtools"], True, True)
check("DESKTOP=xfce\n" in t and 'EXTRAS="steam rdp"' in t and "GAMER_AUTOLOGIN=true" in t
      and "NOTIFY=true" in t and 'TOOLKITS="devtools"' in t, "choices text: %r" % t)
check("GAMER_AUTOLOGIN=false" in job.choices_text("none", ["steam"], [], True, True), "no gamer login without a desktop")
check("GAMER_AUTOLOGIN=false" in job.choices_text("xfce", ["rdp"], [], True, True), "no gamer login without Steam")
check("NOTIFY=false" in job.choices_text("xfce", [], [], False, False), "notify off")
check("KERNEL=standard\n" in job.choices_text("xfce", [], [], False, False), "standard kernel by default")
check("KERNEL=xanmod\n" in job.choices_text("xfce", [], [], False, False, "xanmod"), "XanMod kernel choice")
check("KERNEL=standard\n" in job.choices_text("xfce", [], [], False, False, "evil"), "unknown kernel falls back to standard")
for ssid, psk, ok in [("Home", "password1", True), ("Open", "", True), ("x" * 33, "password1", False), ("", "password1", False),
                      ("Home", "short", False), ("Home", "g" * 64, False), ("Home", "a1" * 32, True),
                      ("Ho\nme", "password1", False), ("Home", "pass\nword1", False)]:
    check(job.valid_wifi(ssid, psk) == ok, "valid_wifi(%r,%r) should be %s" % (ssid, psk, ok))
check("allow-hotplug enp1s0\niface enp1s0 inet dhcp" in job.interfaces_text(["enp1s0"]), "interfaces text")

with tempfile.TemporaryDirectory() as d:
    net = os.path.join(d, "net")
    for n, wl, carrier in [("lo", False, "1"), ("enp1s0", False, "1"), ("wlp2s0", True, "0"), ("virbr0", False, "1")]:
        os.makedirs(os.path.join(net, n))
        if n not in ("lo", "virbr0"):
            os.makedirs(os.path.join(net, n, "device"))
        if wl:
            os.makedirs(os.path.join(net, n, "wireless"))
        open(os.path.join(net, n, "carrier"), "w").write(carrier + "\n")
    check(job.wired_nics(net) == ["enp1s0"], "wired_nics: %r" % job.wired_nics(net))
    check(job.wired_up(["enp1s0"], net) and not job.wired_up(["wlp2s0"], net), "wired_up")

    def fake_run(cmd, **kw):
        out = {"show --active": "Wired:802-3-ethernet\nMy Home:802-11-wireless\n"}
        if "--active" in cmd:
            return types.SimpleNamespace(stdout=out["show --active"])
        return types.SimpleNamespace(stdout="My Home\nwpa-psk\nsecret-pass\n")
    check(job.live_wifi(fake_run) == ("My Home", "secret-pass"), "live_wifi should read the connected network")

    def enterprise(cmd, **kw):
        if "--active" in cmd:
            return types.SimpleNamespace(stdout="Corp:802-11-wireless\n")
        return types.SimpleNamespace(stdout="Corp\nwpa-eap\n\n")
    check(job.live_wifi(enterprise) is None, "enterprise Wi-Fi isn't carried over")
    check(job.live_wifi(lambda *a, **k: types.SimpleNamespace(stdout="")) is None, "no Wi-Fi connection")

    # Full run into a fake target with no wired link: Wi-Fi is saved, choices written.
    store.update({"rootMountPoint": d + "/t", "packagechooser_desktop": "kde", "packagechooser_extras": "steam,nvidia",
                  "packagechooser_toolkits": "", "packagechooser_options": "notify"})
    os.makedirs(d + "/t")
    job.wired_nics = lambda *a: ["enp1s0"]
    job.wired_up = lambda *a: False
    job.live_wifi = lambda *a: ("My Home", "secret-pass")
    check(job.run() is None, "run() should succeed")
    c = open(d + "/t/etc/aouateos/install-choices.conf").read()
    check("DESKTOP=kde" in c and 'EXTRAS="steam nvidia"' in c and "NOTIFY=true" in c and "GAMER_AUTOLOGIN=false" in c, "choices file: %r" % c)
    check(open(d + "/t/etc/aouateos/wifi-setup").read() == "My Home\nsecret-pass\n", "wifi-setup content")
    check(oct(os.stat(d + "/t/etc/aouateos/wifi-setup").st_mode & 0o777) == "0o600", "wifi-setup must be private")
    check("inet dhcp" in open(d + "/t/etc/network/interfaces").read(), "interfaces written")
    flat = [" ".join(x) for x in calls]
    for want in ["aouateos-snapshot setup-layout", "ssh-keygen -A", "set-default multi-user.target", "purge calamares", "purge live-config"]:
        check(any(want in f for f in flat), "target command missing: " + want)
    # With a cable, no Wi-Fi file.
    os.remove(d + "/t/etc/aouateos/wifi-setup")
    job.wired_up = lambda *a: True
    job.run()
    check(not os.path.exists(d + "/t/etc/aouateos/wifi-setup"), "no Wi-Fi file when wired")

# ---- config files ----
try:
    import yaml
except ImportError:
    yaml = None
    print("note: PyYAML missing, skipping config syntax checks")
if yaml:
    confs = [os.path.join(dp, f) for dp, _, fs in os.walk(CAL) for f in fs if f.endswith((".conf", ".desc"))]
    confs.append(os.path.join(PKG, "usr/lib/aouateos/calamares/modules/aouateos/module.desc"))
    docs = {}
    for f in confs:
        try:
            docs[f] = yaml.safe_load(open(f))
        except Exception as e:  # noqa: BLE001
            check(False, "%s: %s" % (f, e))
    st = docs.get(os.path.join(CAL, "settings.conf"), {})
    shown = [m for blk in st.get("sequence", []) for m in blk.get("show", [])]
    execd = [m for blk in st.get("sequence", []) for m in blk.get("exec", [])]
    inst = {i["id"] for i in st.get("instances", [])}
    mods = os.path.join(CAL, "modules")
    for m in shown + execd:
        base = m.split("@")[0]
        if base in ("aouateos",):
            continue
        if "@" in m:
            check(m.split("@")[1] in inst, "instance not declared: " + m)
        else:
            builtin = {"welcome", "locale", "keyboard", "partition", "users", "summary", "mount", "unpackfs", "machineid",
                       "fstab", "localecfg", "hwclock", "initramfs", "grubcfg", "bootloader", "umount", "finished", "removeuser"}
            check(base in builtin, "unknown module in sequence: " + m)
    for i in st.get("instances", []):
        check(os.path.exists(os.path.join(mods, i["config"])), "missing config " + i["config"])
    # Every chooser item must be an id the job module understands, and the defaults must exist.
    for name, allowed in [("desktop", job.DESKTOPS), ("extras", job.EXTRAS), ("toolkits", job.TOOLKITS), ("options", ("notify", "gamer-autologin", "xanmod"))]:
        d = docs.get(os.path.join(mods, "packagechooser_%s.conf" % name), {})
        ids = [i["id"] for i in d.get("items", [])]
        check(sorted(ids) == sorted(allowed), "packagechooser_%s items %r != job ids %r" % (name, ids, allowed))
        for dflt in d.get("default", []):
            check(dflt in ids, "%s default %s isn't an item" % (name, dflt))
    check(docs.get(os.path.join(mods, "users.conf"), {}).get("setRootPassword") is False, "root login must stay off")
    check(docs.get(os.path.join(mods, "mount.conf"), {}).get("btrfsSubvolumes", [{}])[0].get("subvolume") == "/@rootfs",
          "root must be a top-level btrfs subvolume (aouateos-snapshot needs it)")
    check(docs.get(os.path.join(mods, "partition.conf"), {}).get("defaultFileSystemType") == "btrfs", "btrfs by default")
    br = docs.get(os.path.join(CAL, "branding/aouateos/branding.desc"), {})
    check(os.path.exists(os.path.join(CAL, "branding/aouateos", br.get("images", {}).get("productLogo", "x"))), "branding logo missing")
    check(os.path.exists(os.path.join(CAL, "branding/aouateos", br.get("slideshow", "x"))), "slideshow missing")

# ---- ISO wiring ----
pl = open(os.path.join(ROOT, "iso/config/package-lists/aouateos.list.chroot")).read().split()
for p in ("aouateos-installer", "ifupdown", "grub-efi-amd64", "shim-signed", "squashfs-tools", "locales"):
    check(p in pl, "ISO package list lacks " + p)
pre = open(os.path.join(ROOT, "iso/config/includes.installer/preseed.cfg")).read()
check("purge $p" in pre and "aouateos-installer" in pre, "text installer must also remove the live-session packages")
svc = open(os.path.join(PKG, "usr/lib/systemd/system/aouateos-live-gui.service")).read()
check("ConditionKernelCommandLine=boot=live" in svc, "GUI must only start in the live session")
check(os.path.islink(os.path.join(PKG, "usr/lib/systemd/system/multi-user.target.wants/aouateos-live-gui.service")), "service must be enabled")

# ---- live session: the installer must be started the way Calamares finds its files ----
ls_ = open(os.path.join(PKG, "usr/lib/aouateos/live-session")).read()
rc_ = open(os.path.join(PKG, "usr/lib/aouateos/run-calamares")).read()
check("run-calamares" in ls_, "live-session must start the installer through run-calamares")
check("/etc/calamares" in rc_ and "cp -a" in rc_, "run-calamares must install its config where Calamares looks (/etc/calamares)")
check("calamares -c" not in rc_.replace("# ", ""), "no -c: its branding lookup is not guaranteed")
check("aouateos-live-failed" in rc_, "a failure must leave a hint for the console")
check('say "calamares is running"' in rc_, "CI looks for this marker")
bd = open(os.path.join(ROOT, "packaging/build-debs.sh")).read()
check("run-calamares" in bd and "live-session" in bd, "run-calamares must get the executable bit in the .deb")
pf = open(os.path.join(ROOT, "packaging/aouateos-base/etc/profile.d/aouateos-setup.sh")).read()
check("boot=live" in pf, "the setup wizard must not run in the live installer session")
settings_ = open(os.path.join(CAL, "settings.conf")).read()
check("branding: aouateos" in settings_ and os.path.isfile(os.path.join(CAL, "branding/aouateos/branding.desc")), "branding present for /etc/calamares")

# ---- branding code ----
import tempfile
check(job.read_brand("/nonexistent") == "", "no brand file = standard look")
with tempfile.TemporaryDirectory() as d:
    for text, want in (("brenduhnet\n", "brenduhnet"), ("aouateos\n", ""), ("../etc\n", ""), ("BAD\n", ""), ("x;rm\n", ""), ("", "")):
        f = os.path.join(d, "b"); open(f, "w").write(text)
        check(job.read_brand(f) == want, "read_brand(%r) -> %r" % (text, job.read_brand(f)))
check("aouateos-brand" in open(os.path.join(PKG, "usr/lib/aouateos/calamares/modules/aouateos/main.py")).read(), "the job applies the brand")
check("zenity" in ls_ and "aouateos-brand check" in ls_, "live-session asks for a branding code")
check("aouateos.nobrand" in ls_ and "AOUATEOS_BRAND_CODE" in ls_ and "AOUATEOS-LIVE:" in ls_ and 'say "brand code prompt"' in ls_, "prompt can be skipped; the code reaches run-calamares")
check("/run/aouateos-brand-id" in rc_ and "branding: $cal" in rc_ and 'branding/$cal/branding.desc' in rc_, "run-calamares re-skins the installer for a brand")
check("zenity" in open(os.path.join(PKG, "DEBIAN/control")).read(), "installer package depends on zenity")
bdesc = open(os.path.join(CAL, "branding/brenduhnet/branding.desc")).read()
check("componentName: brenduhnet" in bdesc and "BrenduhNet" in bdesc and "AouateOS" not in bdesc, "BrenduhNet installer branding")
check(os.path.getsize(os.path.join(CAL, "branding/brenduhnet/logo.png")) > 0 and os.path.isfile(os.path.join(CAL, "branding/brenduhnet/show.qml")), "BrenduhNet installer files")
tpl = open(os.path.join(ROOT, "iso/config/includes.installer/aouateos.templates")).read()
check("Template: aouateos/brandcode\n" in tpl and "Template: aouateos/brandcode-invalid" in tpl, "text installer asks for a branding code")
ch = open(os.path.join(ROOT, "iso/config/includes.installer/aouateos-choices.sh")).read()
check("aouateos-brand check" in ch and "aouateos-brand apply" in ch and "db_set aouateos/brandcode" in ch, "text installer validates and applies the code")
for prof in ("desktop", "headless"):
    cfg = open(os.path.join(ROOT, "tests/preseed/%s.cfg" % prof)).read()
    check("aouateos/brandcode" in cfg, "%s e2e preseed answers the branding question (else the install would wait)" % prof)

hook = open(os.path.join(ROOT, "iso/config/hooks/normal/9020-aouateos-brand.hook.binary")).read()
check("set timeout=" in hook and "[Tt][Ii][Mm][Ee][Oo][Uu][Tt]" in hook, "boot menus must time out and start the graphical installer on their own")

ls_ = open(os.path.join(PKG, "usr/lib/aouateos/live-session")).read()
check("onboard" in ls_ and "docking-edge" in ls_ and "aouateos.osk" in ls_ and "aouateos.noosk" in ls_, "live session shows an on-screen keyboard on touchscreens")
check("onboard" in open(os.path.join(PKG, "DEBIAN/control")).read(), "installer package depends on onboard")
pre = open(os.path.join(ROOT, "iso/config/includes.installer/preseed.cfg")).read()
check(not re.search(r"(?m)^d-i preseed/early_command", pre), "the initrd preseed does not start the unattended reader before the medium is mounted")
check("file=/cdrom/aouateos-auto.preseed" in hook and "preseed/early_command string sh /aouateos-autoconf.sh" in hook, "unattended entries load a preseed from the medium, which runs the reader")
check("aouateos.auto=1" in hook and "aouateos-autoinstalled" in hook and "aouateos-auto.cfg" in hook, "boot menu has the unattended install entry and re-install guard")
check("aouateos-autoinstalled" in ch and "chage -d 0" in ch, "unattended install marks the machine and can force a password change")
check(os.path.isfile(os.path.join(ROOT, "scripts/make-unattended-iso.sh")) and os.path.isfile(os.path.join(ROOT, "iso/aouateos-install.conf.example")), "unattended ISO tool and example settings file")
ex = open(os.path.join(ROOT, "iso/aouateos-install.conf.example")).read()
firstset = [l for l in ex.splitlines() if l.strip() and not l.lstrip().startswith("#")][0]
check(firstset == "AUTOINSTALL=no", "example settings file ships switched off, with the on/off bit first")

check(os.path.isfile(os.path.join(ROOT, "scripts/iso-wizard.sh")) and "wizard:" in open(os.path.join(ROOT, "Makefile")).read(), "make wizard runs the ISO builder wizard")
check("aouateos-offline" in open(os.path.join(ROOT, "iso/config/includes.installer/aouateos-choices.sh")).read(), "installer turns on offline mode when the medium carries packages")

if fails:
    print("\n".join("FAIL: " + f for f in fails))
    sys.exit(1)
print("installer checks ok")

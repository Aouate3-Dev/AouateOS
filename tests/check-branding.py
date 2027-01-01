#!/usr/bin/env python3
"""Branding files exist, are non-empty and say AouateOS."""
import os, re, sys
sys.dont_write_bytecode = True
base = "packaging/aouateos-branding"
rel = open(f"{base}/usr/lib/os-release").read()
kv = dict(l.split("=", 1) for l in rel.splitlines() if "=" in l)
assert kv["ID"] == "aouateos" and kv["ID_LIKE"] == "debian" and kv["VERSION_CODENAME"] == "trixie", kv
files = ["usr/share/plymouth/themes/aouateos/logo.png", "usr/share/plymouth/themes/aouateos/bar-fill.png",
         "usr/share/plymouth/themes/aouateos/bar-track.png", "usr/share/plymouth/themes/aouateos/aouateos.script",
         "usr/share/plymouth/themes/aouateos/circuit.png", "usr/share/plymouth/themes/aouateos/pulse.png",
         "usr/share/backgrounds/aouateos/default.png", "usr/share/backgrounds/aouateos/login.png",
         "boot/grub/themes/aouateos/background.png", "boot/grub/themes/aouateos/select_c.png",
         "boot/grub/themes/aouateos/select_w.png", "boot/grub/themes/aouateos/select_e.png"]
for f in files:
    assert os.path.getsize(f"{base}/{f}") > 0, f
for f in ["iso/config/includes.binary/isolinux/splash.png", "iso/config/includes.binary/boot/grub/aouateos-bg.png"]:
    assert os.path.getsize(f) > 0, f
theme = open(f"{base}/boot/grub/themes/aouateos/theme.txt").read()
assert 'desktop-image: "background.png"' in theme
assert 'GRUB_DISTRIBUTOR="AouateOS"' in open(f"{base}/etc/default/grub.d/90-aouateos.cfg").read()
assert 'GRUB_BACKGROUND="/boot/grub/themes/aouateos/background.png"' in open(f"{base}/etc/default/grub.d/90-aouateos.cfg").read()
assert 'GRUB_TIMEOUT_STYLE=hidden' in open(f"{base}/etc/default/grub.d/90-aouateos.cfg").read()
assert os.path.exists(f"{base}/boot/grub/themes/aouateos/background.png")
assert "aouateos-brand apply" in open(f"{base}/DEBIAN/postinst").read()
assert "AouateOS" in open(f"{base}/usr/lib/aouateos/branding/issue").read()
plym = open(f"{base}/usr/share/plymouth/themes/aouateos/aouateos.plymouth").read()
assert "ModuleName=script" in plym
for f in ["usr/share/sddm/themes/breeze/theme.conf.user", "etc/lightdm/slick-greeter.conf"]:
    assert "/etc/aouateos/brand.d/login.png" in open(f"{base}/{f}").read(), f
assert os.access(f"{base}/usr/lib/aouateos/branding/set-wallpaper", os.X_OK)
ap = open(f"{base}/etc/xdg/autostart/aouateos-wallpaper.desktop").read()
assert "OnlyShowIn=KDE;X-Cinnamon;" in ap and "set-wallpaper" in ap
script = open(f"{base}/usr/share/plymouth/themes/aouateos/aouateos.script").read()
assert "Plymouth.SetRefreshFunction" in script and 'Image("circuit.png")' in script and "NPATH = " in script
assert script.count("{") == script.count("}") and script.count("(") == script.count(")"), "unbalanced script"

# --- brands (branding code) ---
bd = f"{base}/usr/share/aouateos/brands"
for b in ("aouateos", "brenduhnet"):
    conf = dict(l.rstrip("\n").split("=", 1) for l in open(f"{bd}/{b}/brand.conf") if "=" in l and not l.startswith("#"))
    assert conf["ID"] == b and conf["NAME"] and re.fullmatch(r"#[0-9a-f]{6}", conf["ACCENT"]), b
    for k in ("WALLPAPER", "LOGIN", "LOGO_SVG", "LOGO_PNG"):
        assert os.path.getsize(base + conf[k]) > 0, (b, k)
    assert os.path.isdir(f"{base}/usr/share/plymouth/themes/{conf['PLYMOUTH']}"), b
    assert os.path.exists(f"{base}/boot/grub/themes/{conf['GRUB_THEME']}/theme.txt"), b
    assert os.path.exists(f"packaging/aouateos-installer/usr/share/aouateos/calamares/branding/{conf['CALAMARES']}/branding.desc"), b
    assert re.fullmatch(r"[A-Za-z0-9._-]+", conf["GRUB_DISTRIBUTOR"]), b
bn = f"{bd}/brenduhnet"
for f in ["wallpaper.png", "login.png", "logo.svg", "logo-256.png", "icons/icon.svg"] + [f"icons/{px}.png" for px in (16, 22, 24, 32, 48, 64, 128, 256)]:
    assert os.path.getsize(f"{bn}/{f}") > 0, f
ply = f"{base}/usr/share/plymouth/themes/brenduhnet"
for f in ("brenduhnet.plymouth", "brenduhnet.script", "logo.png", "circuit.png", "pulse.png", "bar-fill.png", "bar-track.png"):
    assert os.path.getsize(f"{ply}/{f}") > 0, f
bs = open(f"{ply}/brenduhnet.script").read()
assert bs.count("{") == bs.count("}") and "Plymouth.SetRefreshFunction" in bs and "ImageDir=/usr/share/plymouth/themes/brenduhnet" in open(f"{ply}/brenduhnet.plymouth").read()
# The code list holds hashes only, never the code itself.
codes = open(f"{bd}/codes").read()
import hashlib
assert hashlib.sha256(b"potato").hexdigest() in codes and "potato" not in codes
for l in codes.split("\n"):
    if l.strip():
        h, b = l.split()
        assert re.fullmatch(r"[0-9a-f]{64}", h) and os.path.exists(f"{bd}/{b}/brand.conf"), l
for l in ("wallpaper.png", "login.png", "logo.svg", "logo-256.png"):
    assert os.path.islink(f"{base}/etc/aouateos/brand.d/{l}"), l
assert os.access(f"{base}/usr/sbin/aouateos-brand", os.X_OK)
print("ok")

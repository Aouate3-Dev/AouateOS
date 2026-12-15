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
assert os.path.exists(f"{base}/boot/grub/themes/aouateos/background.png")
assert "plymouth-set-default-theme aouateos" in open(f"{base}/DEBIAN/postinst").read()
assert "AouateOS" in open(f"{base}/usr/lib/aouateos/branding/issue").read()
plym = open(f"{base}/usr/share/plymouth/themes/aouateos/aouateos.plymouth").read()
assert "ModuleName=script" in plym
for f in ["usr/share/sddm/themes/breeze/theme.conf.user", "etc/lightdm/slick-greeter.conf"]:
    assert "aouateos/login.png" in open(f"{base}/{f}").read(), f
assert os.access(f"{base}/usr/lib/aouateos/branding/set-wallpaper", os.X_OK)
ap = open(f"{base}/etc/xdg/autostart/aouateos-wallpaper.desktop").read()
assert "OnlyShowIn=KDE;X-Cinnamon;" in ap and "set-wallpaper" in ap
script = open(f"{base}/usr/share/plymouth/themes/aouateos/aouateos.script").read()
assert "Plymouth.SetRefreshFunction" in script and 'Image("circuit.png")' in script and "NPATH = " in script
assert script.count("{") == script.count("}") and script.count("(") == script.count(")"), "unbalanced script"
print("ok")

#!/usr/bin/env python3
# AouateOS Calamares job: the equivalent of the text installer's late_command
# (preseed.cfg + aouateos-choices.sh). Runs after the system is unpacked and the
# users are created, before the initramfs and boot loader are built.
import os
import re
import subprocess

try:
    import libcalamares
except ImportError:  # unit tests provide a stub
    libcalamares = None

DESKTOPS = ("xfce", "kde", "cinnamon", "none")
EXTRAS = ("steam", "sunshine", "headless", "nvidia", "desktop-apps", "rdp", "touch",
          "homeassistant", "jellyfin", "arr")
TOOLKITS = ("pentest", "wireless", "webtest", "recon", "exploit", "forensics", "netmon",
            "hardening", "devtools", "embedded", "adminutils", "vscode", "android-studio", "emulation", "gaming", "dictation", "trillian", "discord", "claude", "brenduhnet", "windows",
            "makers", "fabrication", "repair", "kicad-3d", "printserver", "automotive", "tablet")

# Packages that only exist for the live installer session.
LIVE_ONLY = ("aouateos-installer", "calamares", "calamares-settings-debian", "live-boot",
             "live-boot-initramfs-tools", "live-config", "live-config-systemd",
             "network-manager-gnome", "network-manager", "tint2", "openbox", "xinit",
             "xserver-xorg", "xserver-xorg-core")


def pick(value, allowed):
    """Selected ids from a packagechooser value (list or comma/semicolon string)."""
    if value is None:
        return []
    if isinstance(value, str):
        value = re.split(r"[,;\s]+", value)
    out = []
    for v in value:
        v = str(v).strip()
        if v in allowed and v not in out:
            out.append(v)
    return out


def choices_text(desktop, extras, toolkits, notify, gamer, kernel="standard"):
    """The text of /etc/aouateos/install-choices.conf."""
    autologin = "true" if gamer and "steam" in extras and desktop != "none" else "false"
    return (
        "# Chosen in the installer. Change with: sudo aouateos-setup\n"
        "DESKTOP=%s\nEXTRAS=\"%s\"\nGAMER_AUTOLOGIN=%s\nNOTIFY=%s\nTOOLKITS=\"%s\"\nKERNEL=%s\n"
        % (desktop, " ".join(extras), autologin, "true" if notify else "false", " ".join(toolkits),
           "xanmod" if kernel == "xanmod" else "standard")
    )


def read_brand(path="/run/aouateos-brand-id"):
    """Brand id the live session accepted a code for ("" = the standard look)."""
    try:
        with open(path) as f:
            b = f.readline().strip()
    except OSError:
        return ""
    return b if re.fullmatch(r"[a-z0-9][a-z0-9-]{0,31}", b) and b != "aouateos" else ""


def valid_wifi(ssid, psk):
    """Same checks as the text installer: 1..32 byte SSID, 8..63 char or 64 hex key."""
    if not ssid or len(ssid.encode()) > 32 or re.search(r"[\x00-\x1f\x7f]", ssid + psk):
        return False
    if psk:
        if len(psk) == 64:
            return re.fullmatch(r"[0-9A-Fa-f]{64}", psk) is not None
        return 8 <= len(psk) <= 63
    return True


def interfaces_text(nics):
    """/etc/network/interfaces for the wired NICs: DHCP, like the text installer's netcfg."""
    out = "# Written by the AouateOS installer. First boot moves this to systemd-networkd.\n"
    out += "source /etc/network/interfaces.d/*\n\nauto lo\niface lo inet loopback\n"
    for n in nics:
        out += "\nallow-hotplug %s\niface %s inet dhcp\n" % (n, n)
    return out


def wired_nics(sysnet="/sys/class/net"):
    """Physical, non-wireless interfaces."""
    nics = []
    for n in sorted(os.listdir(sysnet)):
        d = os.path.join(sysnet, n)
        if n == "lo" or not os.path.exists(os.path.join(d, "device")):
            continue
        if os.path.isdir(os.path.join(d, "wireless")) or os.path.isdir(os.path.join(d, "phy80211")):
            continue
        nics.append(n)
    return nics


def wired_up(nics, sysnet="/sys/class/net"):
    for n in nics:
        try:
            with open(os.path.join(sysnet, n, "carrier")) as f:
                if f.read().strip() == "1":
                    return True
        except OSError:
            pass
    return False


def live_wifi(run=subprocess.run):
    """(ssid, psk) of the Wi-Fi network the live session is connected to, or None."""
    try:
        act = run(["nmcli", "-t", "-f", "NAME,TYPE", "connection", "show", "--active"],
                  capture_output=True, text=True, timeout=15).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    for line in act.splitlines():
        name, _, typ = line.rpartition(":")
        if typ != "802-11-wireless":
            continue
        try:
            out = run(["nmcli", "-s", "-g",
                       "802-11-wireless.ssid,802-11-wireless-security.key-mgmt,802-11-wireless-security.psk",
                       "connection", "show", name],
                      capture_output=True, text=True, timeout=15).stdout.split("\n")
        except (OSError, subprocess.SubprocessError):
            return None
        ssid = out[0] if out else ""
        kmgmt = out[1] if len(out) > 1 else ""
        psk = out[2] if len(out) > 2 else ""
        if kmgmt not in ("", "none", "wpa-psk", "sae"):
            return None  # enterprise login: not supported by first boot
        return (ssid, psk) if valid_wifi(ssid, psk) else None
    return None


def write(root, path, text, mode=0o644):
    full = os.path.join(root, path.lstrip("/"))
    os.makedirs(os.path.dirname(full), exist_ok=True)
    fd = os.open(full, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    with os.fdopen(fd, "w") as f:
        f.write(text)
    os.chmod(full, mode)


def run():
    gs = libcalamares.globalstorage
    root = gs.value("rootMountPoint")

    def target(*cmd):
        return libcalamares.utils.target_env_call(list(cmd))

    desktop = (pick(gs.value("packagechooser_desktop"), DESKTOPS) or ["xfce"])[0]
    extras = pick(gs.value("packagechooser_extras"), EXTRAS)
    toolkits = pick(gs.value("packagechooser_toolkits"), TOOLKITS)
    options = pick(gs.value("packagechooser_options"), ("notify", "gamer-autologin", "xanmod"))
    write(root, "/etc/aouateos/install-choices.conf",
          choices_text(desktop, extras, toolkits, "notify" in options, "gamer-autologin" in options,
                       "xanmod" if "xanmod" in options else "standard"))

    # Branding code: name, boot splash, GRUB menu, login and wallpaper of the new system.
    # (--no-boot: the initramfs and boot loader are built by the modules after this job.)
    brand = read_brand()
    if brand:
        target("/usr/sbin/aouateos-brand", "apply", brand, "--quiet", "--no-boot")

    nics = wired_nics()
    write(root, "/etc/network/interfaces", interfaces_text(nics))
    # Wi-Fi only: carry the live session's network over so first boot is online.
    if not wired_up(nics):
        w = live_wifi()
        if w:
            write(root, "/etc/aouateos/wifi-setup", "%s\n%s\n" % w, 0o600)

    # Identity and services, as the text installer does.
    target("sh", "-c", "rm -f /etc/machine-id /var/lib/dbus/machine-id; systemd-machine-id-setup")
    target("ssh-keygen", "-A")
    target("/usr/sbin/aouateos-snapshot", "setup-layout")
    target("systemctl", "enable", "aouateos-firewall.service", "aouateos-firstboot.service",
           "aouateos-hostkeys.service", "fail2ban.service")
    target("systemctl", "set-default", "multi-user.target")

    # Take the live-session pieces out of the installed system.
    for pkg in LIVE_ONLY:
        target("env", "DEBIAN_FRONTEND=noninteractive", "apt-get", "-y", "purge", pkg)
    target("rm", "-f", "/etc/sudoers.d/live")
    return None

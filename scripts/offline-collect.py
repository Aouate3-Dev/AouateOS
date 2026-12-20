#!/usr/bin/env python3
"""Which Debian packages does an install with these choices need? (for offline installs)

Reads the package names out of the first-boot scripts and aouateos-tools, so the list
follows the scripts instead of a second list that can drift.

  offline-collect.py --desktop xfce --extras "rdp touch" --toolkits "pentest tablet" [--kernel xanmod]
      prints "R pkg" (install with recommends) or "N pkg" (--no-install-recommends), one per line
  offline-collect.py ... --third-party
      prints what the choices install from outside Debian (cannot be bundled)
"""
import argparse, os, re, shlex, sys

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
FB = {  # first-boot step -> where it lives
    "60-desktop": "packaging/aouateos-desktop/usr/lib/aouateos/firstboot.d/60-desktop.sh",
    "61-netmanager": "packaging/aouateos-desktop/usr/lib/aouateos/firstboot.d/61-netmanager.sh",
    "62-rdp": "packaging/aouateos-desktop/usr/lib/aouateos/firstboot.d/62-rdp.sh",
    "64-touch": "packaging/aouateos-desktop/usr/lib/aouateos/firstboot.d/64-touch.sh",
    "65-nvidia": "packaging/aouateos-desktop/usr/lib/aouateos/firstboot.d/65-nvidia.sh",
    "66-gpu": "packaging/aouateos-desktop/usr/lib/aouateos/firstboot.d/66-gpu.sh",
    "70-steam": "packaging/aouateos-desktop/usr/lib/aouateos/firstboot.d/70-steam.sh",
    "71-streaming": "packaging/aouateos-desktop/usr/lib/aouateos/firstboot.d/71-streaming.sh",
}
TOOLS = "packaging/aouateos-base/usr/sbin/aouateos-tools"
DESKTOPS = ("xfce", "kde", "cinnamon", "none")
PKG = re.compile(r"^[a-z0-9][a-z0-9+.-]*(:[a-z0-9]+)?$")
CALL = re.compile(r"(?:\bapt_install_available\b|\bapt_install\b|\bapt-get\s+install\b)(.*)$")
# Things the choices install that are not in Debian: they need the internet.
THIRD_PARTY = {
    "desktop": ("Google Chrome",),
    "extra:desktop-apps": ("Spotify and Bitwarden (Flathub)",),
    "extra:sunshine": ("Sunshine game streaming",),
    "extra:homeassistant": ("Home Assistant (container image)",),
    "extra:jellyfin": ("Jellyfin (container image)",),
    "extra:arr": ("the *arr apps (container images)",),
    "kernel:xanmod": ("the XanMod kernel",),
    "tool:vscode": ("Visual Studio Code",),
    "tool:claude": ("Claude Desktop",),
    "tool:discord": ("Discord",),
    "tool:trillian": ("Trillian",),
    "tool:adminutils": ("Tailscale",),
    "tool:brenduhnet": ("ESP-IDF and its toolchain",),
    "tool:artcraft": ("ArtCraft",),
    "tool:android-studio": ("Android Studio (Flathub)",),
    "tool:emulation": ("emulator downloads",),
}


def logical_lines(text):
    out, cur = [], ""
    for raw in text.splitlines():
        line = re.sub(r"(^|\s)#.*$", "", raw)
        if line.rstrip().endswith("\\"):
            cur += line.rstrip()[:-1] + " "
            continue
        out.append(cur + line)
        cur = ""
    if cur:
        out.append(cur)
    return out


def drop_other_branches(lines, keep):
    """Inside `case "$DESKTOP" in` keep only the chosen desktop's branch."""
    out, skipping = [], False
    for ln in lines:
        m = re.match(r"^    (xfce|kde|cinnamon|none|\*)\)", ln)
        if m:
            skipping = m.group(1) != keep
        if not skipping:
            out.append(ln)
        if skipping and ln.rstrip().endswith(";;"):
            skipping = False
    return out


def arrays(lines):
    text = "\n".join(lines)
    arr = {}
    for m in re.finditer(r"(?m)^\s*(\w+)=\(([^)]*)\)", text):
        arr[m.group(1)] = shlex.split(m.group(2), comments=True)
    return arr


def names_from(rest, arr):
    rest = re.split(r"\|\||&&|;|\||>|<|\)\s*$", rest)[0]
    try:
        toks = shlex.split(rest)
    except ValueError:
        toks = rest.split()
    out, skip = [], False
    for t in toks:
        if skip:
            skip = False
            continue
        if t in ("-t", "-o"):
            skip = True
            continue
        if t.startswith("-"):
            continue
        m = re.fullmatch(r"\$\{(\w+)\[@\]\}", t)
        if m:
            out += arr.get(m.group(1), [])
            continue
        if "$" in t or "/" in t or "*" in t:
            continue
        out.append(t)
    return [p for p in out if PKG.match(p)]


def scan(lines, arr):
    found = []
    for ln in lines:
        m = CALL.search(ln)
        if not m:
            continue
        flag = "N" if "--no-install-recommends" in ln else "R"
        # "apt_install || foo" style fallbacks are separate calls on their own lines.
        found += [(flag, p) for p in names_from(m.group(1), arr)]
    return found


def tool_block(tid, seen=None):
    """The install_one case branch for a toolkit, following `install_one other` calls."""
    seen = seen or set()
    if tid in seen:
        return []
    seen.add(tid)
    lines = logical_lines(open(os.path.join(ROOT, TOOLS)).read())
    out, inside = [], False
    for ln in lines:
        m = re.match(r"^    ([a-z0-9-]+)\)", ln)
        if m:
            inside = m.group(1) == tid
        if inside:
            out.append(ln)
            for sub in re.findall(r"\binstall_one\s+([a-z0-9-]+)", ln):
                out += tool_block(sub, seen)
        if inside and ln.rstrip().endswith(";;"):
            inside = False
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--desktop", default="xfce")
    ap.add_argument("--extras", default="")
    ap.add_argument("--toolkits", default="")
    ap.add_argument("--kernel", default="standard")
    ap.add_argument("--third-party", action="store_true")
    a = ap.parse_args()
    if a.desktop not in DESKTOPS:
        sys.exit("unknown desktop: " + a.desktop)
    extras = a.extras.replace(",", " ").split()
    tools = a.toolkits.replace(",", " ").split()

    if a.third_party:
        keys = []
        if a.desktop != "none":
            keys.append("desktop")
        keys += ["extra:" + e for e in extras] + ["tool:" + t for t in tools]
        if a.kernel == "xanmod":
            keys.append("kernel:xanmod")
        seen = []
        for k in keys:
            for item in THIRD_PARTY.get(k, ()):
                if item not in seen:
                    seen.append(item)
        print("\n".join(seen))
        return

    steps = []
    if a.desktop != "none":
        steps += ["60-desktop", "61-netmanager"]
        if "rdp" in extras: steps.append("62-rdp")
        if "touch" in extras: steps.append("64-touch")
        if "nvidia" in extras: steps.append("65-nvidia")
        if "steam" in extras or "sunshine" in extras: steps.append("66-gpu")
        if "steam" in extras: steps.append("70-steam")
        if {"steam", "sunshine", "headless"} & set(extras): steps.append("71-streaming")
    found = []
    for s in steps:
        lines = logical_lines(open(os.path.join(ROOT, FB[s])).read())
        if s == "60-desktop":
            lines = drop_other_branches(lines, a.desktop)
        found += scan(lines, arrays(lines))
    for t in tools:
        lines = tool_block(t)
        found += scan(lines, arrays(lines))
    best = {}
    for flag, p in found:           # recommends wins over no-recommends for the same package
        if best.get(p) != "R":
            best[p] = flag
    for p in sorted(best):
        print(best[p], p)


if __name__ == "__main__":
    main()

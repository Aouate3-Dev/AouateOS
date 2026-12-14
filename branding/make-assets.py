#!/usr/bin/env python3
"""Generate every AouateOS brand image from one definition.

Run:  python3 branding/make-assets.py     (needs Pillow, rsvg-convert, Inter font)
The PNGs are committed, so building the ISO does not need any of this.
"""
import os, subprocess, tempfile
from PIL import Image, ImageDraw, ImageFont, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BR = os.path.join(ROOT, "packaging/aouateos-branding")
ISO = os.path.join(ROOT, "iso/config/includes.binary")

NAVY_TOP, NAVY_BOT = (9, 14, 30), (18, 30, 62)
BLUE, VIOLET = (59, 130, 246), (99, 102, 241)
WHITE, MUTED = (240, 244, 255), (140, 156, 190)

MARK_PATH = "M16 6l8 20h-4l-1.6-4.2h-4.8L12 26H8z M14.4 18.4h3.2L16 13.6z"
SVG = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32">
<defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1">
<stop offset="0" stop-color="#3b82f6"/><stop offset="1" stop-color="#6366f1"/></linearGradient></defs>
<rect width="32" height="32" rx="7" fill="url(#g)"/>
<path d="{MARK_PATH}" fill="#fff"/></svg>"""

FONT_BOLD = "/usr/share/fonts/opentype/inter/Inter-Bold.otf"
FONT_REG = "/usr/share/fonts/opentype/inter/Inter-Regular.otf"


def font(path, size):
    return ImageFont.truetype(path, size)


def mark(px):
    with tempfile.TemporaryDirectory() as d:
        svg, png = os.path.join(d, "m.svg"), os.path.join(d, "m.png")
        open(svg, "w").write(SVG)
        subprocess.run(["rsvg-convert", "-w", str(px), "-h", str(px), "-o", png, svg], check=True)
        return Image.open(png).convert("RGBA")


def gradient(w, h):
    img = Image.new("RGB", (w, h))
    px = ImageDraw.Draw(img)
    for y in range(h):
        t = y / max(h - 1, 1)
        px.line([(0, y), (w, y)], fill=tuple(int(a + (b - a) * t) for a, b in zip(NAVY_TOP, NAVY_BOT)))
    glow = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    r = int(min(w, h) * 0.55)
    gd.ellipse([w // 2 - r, int(h * 0.30) - r, w // 2 + r, int(h * 0.30) + r], fill=(59, 100, 246, 46))
    glow = glow.filter(ImageFilter.GaussianBlur(r // 2))
    img.paste(glow, (0, 0), glow)
    return img.convert("RGBA")


def lockup(unit, tagline=True):
    """Mark + wordmark (+ tagline), `unit` is the mark size in px."""
    f1 = font(FONT_BOLD, int(unit * 0.62))
    f2 = font(FONT_REG, int(unit * 0.22))
    word = "AouateOS"
    tag = "Server  ·  NAS  ·  Virtualization"
    tw = int(max(f1.getlength(word), f2.getlength(tag) if tagline else 0))
    gap = int(unit * 0.28)
    w, h = unit + gap + tw + 8, unit
    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    img.paste(mark(unit), (0, 0))
    d = ImageDraw.Draw(img)
    ty = int(unit * (0.04 if tagline else 0.12))
    d.text((unit + gap, ty), word, font=f1, fill=WHITE)
    if tagline:
        d.text((unit + gap + 3, int(unit * 0.74)), tag, font=f2, fill=MUTED)
    return img


def scene(w, h, scale, top=0.16):
    img = gradient(w, h)
    lk = lockup(int(h * scale))
    img.alpha_composite(lk, ((w - lk.width) // 2, int(h * top)))
    d = ImageDraw.Draw(img)
    f = font(FONT_REG, max(int(h * 0.018), 9))
    t = "AouateOS 0.1"
    d.text(((w - f.getlength(t)) // 2, int(h * 0.94)), t, font=f, fill=(90, 105, 140))
    return img.convert("RGB")


def save(img, *path):
    p = os.path.join(*path)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    img.save(p)          # no optimize=True: keeps it fast and deterministic
    print("wrote", os.path.relpath(p, ROOT))


def bar(w, h, color):
    img = Image.new("RGBA", (w * 4, h * 4), (0, 0, 0, 0))
    ImageDraw.Draw(img).rounded_rectangle([0, 0, w * 4 - 1, h * 4 - 1], radius=h * 2, fill=color)
    return img.resize((w, h), Image.LANCZOS)


# --- installed system -------------------------------------------------------
th = os.path.join(BR, "usr/share/plymouth/themes/aouateos")
save(lockup(112, tagline=False), th, "logo.png")
save(bar(320, 6, (255, 255, 255, 40)), th, "bar-track.png")
save(bar(320, 6, BLUE + (255,)), th, "bar-fill.png")

bg = os.path.join(BR, "usr/share/backgrounds/aouateos")
save(scene(2560, 1440, 0.075, 0.40), bg, "default.png")
# Logo near the top: the login box sits in the middle and must not cover it.
save(scene(1920, 1080, 0.085, 0.10), bg, "login.png")

grub = os.path.join(BR, "boot/grub/themes/aouateos")
save(scene(1920, 1080, 0.085, 0.10), grub, "background.png")

brand = os.path.join(BR, "usr/share/aouateos/branding")
os.makedirs(brand, exist_ok=True)
open(os.path.join(brand, "logo.svg"), "w").write(SVG + "\n")
save(mark(256).convert("RGBA"), brand, "logo-256.png")
save(mark(64).convert("RGBA"), os.path.join(BR, "usr/share/pixmaps"), "aouateos.png")

# --- installer ISO ------------------------------------------------------------
save(scene(640, 480, 0.11, 0.07), ISO, "isolinux/splash.png")
save(scene(1920, 1080, 0.085, 0.10), ISO, "boot/grub/aouateos-bg.png")

# --- GRUB selection highlight (3-slice) and XFCE wallpaper defaults ------------
def slice_img(w, h, side):
    big = Image.new("RGBA", (w * 4, h * 4), (0, 0, 0, 0))
    ImageDraw.Draw(big).rounded_rectangle([0 if side != "e" else -h * 4, 0, w * 4 - 1 if side != "w" else w * 4 + h * 4, h * 4 - 1],
                                          radius=h * 2, fill=(59, 130, 246, 70))
    if side == "c":
        big = Image.new("RGBA", (w * 4, h * 4), (59, 130, 246, 70))
    return big.resize((w, h), Image.LANCZOS)

for side, w in (("w", 14), ("c", 4), ("e", 14)):
    save(slice_img(w, 34, side), grub, f"select_{side}.png")

monitors = ["0", "Virtual-1", "Virtual-0", "HDMI-1", "HDMI-A-1", "DP-1", "eDP-1", "VGA-1", "DVI-I-1", "Virtual1"]
props = "".join(
    f'''    <property name="monitor{m}" type="empty">
      <property name="workspace0" type="empty">
        <property name="color-style" type="int" value="0"/>
        <property name="image-style" type="int" value="5"/>
        <property name="last-image" type="string" value="/usr/share/backgrounds/aouateos/default.png"/>
      </property>
    </property>
''' for m in monitors)
xml = os.path.join(BR, "etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-desktop.xml")
os.makedirs(os.path.dirname(xml), exist_ok=True)
open(xml, "w").write(f'''<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfce4-desktop" version="1.0">
  <property name="backdrop" type="empty">
    <property name="screen0" type="empty">
{props}    </property>
  </property>
</channel>
''')
print("wrote xfce4-desktop.xml")

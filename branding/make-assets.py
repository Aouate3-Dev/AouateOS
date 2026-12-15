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
    tag = "Develop  ·  Design  ·  Secure  ·  Exploit"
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


def tech_layer(w, h, keep, seed=7):
    """Circuit traces, a dot grid and HUD corner marks on a transparent layer.

    `keep` is the lockup's rectangle; traces start outside it and never cross it,
    so the logo stays clean. Drawn at 2x and scaled down for smooth lines.
    """
    import random
    rng = random.Random(seed)
    k = 2
    W, H = w * k, h * k
    layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    u = h / 1080 * k                      # 1 "design pixel" at 1080p
    kx0, ky0, kx1, ky1 = [v * k for v in keep]
    pad = 70 * u
    kx0, ky0, kx1, ky1 = kx0 - pad, ky0 - pad, kx1 + pad, ky1 + pad

    def inside(x, y):
        return kx0 <= x <= kx1 and ky0 <= y <= ky1

    # Faint dot grid.
    step = int(48 * u)
    for gy in range(step // 2, H, step):
        for gx in range(step // 2, W, step):
            if not inside(gx, gy):
                d.ellipse([gx - u, gy - u, gx + u, gy + u], fill=(120, 150, 230, 26))

    # Traces: orthogonal and 45 degree segments that grow away from the centre.
    cx, cy = W / 2, (ky0 + ky1) / 2
    colors = [BLUE, BLUE, VIOLET, (56, 189, 248)]
    dirs = [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (1, -1), (-1, 1), (-1, -1)]
    for _ in range(70):
        x = rng.uniform(0, W)
        y = rng.uniform(0, H)
        if inside(x, y):
            continue
        # Snap to a coarse lattice so traces line up like a board layout.
        x = round(x / (24 * u)) * 24 * u
        y = round(y / (24 * u)) * 24 * u
        col = rng.choice(colors)
        alpha = rng.randint(40, 95)
        dx, dy = rng.choice(dirs[:4])
        pts = [(x, y)]
        for _seg in range(rng.randint(2, 5)):
            run = rng.randint(2, 7) * 24 * u
            nx, ny = x + dx * run, y + dy * run
            if inside(nx, ny) or not (0 <= nx <= W and 0 <= ny <= H):
                break
            pts.append((nx, ny))
            x, y = nx, ny
            # Turn 45 or 90 degrees.
            if dx == 0 or dy == 0:
                turn = rng.choice([(1, 1), (-1, 1), (1, -1), (-1, -1)]) if rng.random() < 0.5 else (dy, dx) if rng.random() < 0.5 else (-dy, -dx)
                dx, dy = turn
            else:
                dx, dy = rng.choice([(dx, 0), (0, dy)])
        if len(pts) < 2:
            continue
        d.line(pts, fill=col + (alpha,), width=max(int(1.6 * u), 2), joint="curve")
        ex, ey = pts[-1]
        r = rng.choice([3.5, 4.5, 6]) * u
        d.ellipse([ex - r, ey - r, ex + r, ey + r], outline=col + (min(alpha + 60, 220),), width=max(int(1.4 * u), 2))
        d.ellipse([ex - r / 3, ey - r / 3, ex + r / 3, ey + r / 3], fill=col + (min(alpha + 90, 240),))

    # HUD corner marks and tick rows.
    m = int(54 * u)
    L = int(86 * u)
    c = BLUE + (150,)
    wd = max(int(2 * u), 2)
    for (ax, ay, sx, sy) in ((m, m, 1, 1), (W - m, m, -1, 1), (m, H - m, 1, -1), (W - m, H - m, -1, -1)):
        d.line([(ax, ay + sy * L), (ax, ay), (ax + sx * L, ay)], fill=c, width=wd)
    for i in range(0, 41):
        x = W / 2 + (i - 20) * 14 * u
        tl = (14 if i % 5 == 0 else 7) * u
        d.line([(x, m), (x, m + tl)], fill=BLUE + (90 if i % 5 == 0 else 55,), width=max(int(u), 1))
    return layer.resize((w, h), Image.LANCZOS)


def scene(w, h, scale, top=0.16):
    img = gradient(w, h)
    lk = lockup(int(h * scale))
    pos = ((w - lk.width) // 2, int(h * top))
    # No text at the bottom: the desktop panel covers it.
    img.alpha_composite(tech_layer(w, h, (pos[0], pos[1], pos[0] + lk.width, pos[1] + lk.height)))
    # Soft glow behind the logo, then the logo.
    glow = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    ImageDraw.Draw(glow).ellipse([pos[0] - lk.height, pos[1] - lk.height // 2, pos[0] + lk.width + lk.height, pos[1] + lk.height * 3 // 2],
                                 fill=(59, 110, 246, 34))
    img.alpha_composite(glow.filter(ImageFilter.GaussianBlur(max(h // 40, 4))))
    img.alpha_composite(lk, pos)
    # Vignette keeps the edges dark so icons and the panel stay readable.
    vig = Image.new("L", (w, h), 0)
    ImageDraw.Draw(vig).ellipse([-w * 0.25, -h * 0.35, w * 1.25, h * 1.35], fill=255)
    vig = vig.filter(ImageFilter.GaussianBlur(max(w // 10, 8)))
    dark = Image.new("RGBA", (w, h), (4, 7, 18, 255))
    img = Image.composite(img, dark, vig.point(lambda v: 90 + v * 165 // 255))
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


# --- boot splash: circuit board with light pulses running along the traces -------
import math, random

SPLASH_W, SPLASH_H = 1920, 1080


def splash_circuit(seed=11, n_pulse=14, n_bg=60):
    """Return (RGBA trace image, [polylines in 0..1 coordinates]) for the Plymouth theme."""
    rng = random.Random(seed)
    k = 2
    W, H = SPLASH_W * k, SPLASH_H * k
    cell = 40
    keep = (0.30, 0.28, 0.70, 0.66)                       # logo and progress bar live here

    def blocked(x, y):                                      # lattice units
        fx, fy = x * cell / SPLASH_W, y * cell / SPLASH_H
        return keep[0] <= fx <= keep[2] and keep[1] <= fy <= keep[3]

    def inside(x, y):
        return 1 <= x <= SPLASH_W // cell - 1 and 1 <= y <= SPLASH_H // cell - 1

    def walk():
        x, y = rng.randint(1, SPLASH_W // cell - 1), rng.randint(1, SPLASH_H // cell - 1)
        if blocked(x, y):
            return None
        dx, dy = rng.choice([(1, 0), (-1, 0), (0, 1), (0, -1)])
        pts = [(x, y)]
        for _ in range(rng.randint(3, 6)):
            run = rng.randint(2, 7)
            nx, ny = x + dx * run, y + dy * run
            if not inside(nx, ny) or blocked(nx, ny):
                break
            pts.append((nx, ny))
            x, y = nx, ny
            if dx == 0 or dy == 0:                           # turn 45 degrees or 90 degrees
                dx, dy = rng.choice([(1, 1), (-1, 1), (1, -1), (-1, -1)]) if rng.random() < 0.45 else (dy or 1, dx) if dx == 0 else (dy, dx or 1)
            else:
                dx, dy = rng.choice([(dx, 0), (0, dy)])
        return pts if len(pts) >= 3 else None

    def middle_clear(pts):                                    # no segment may cross the logo box
        for (x0, y0), (x1, y1) in zip(pts, pts[1:]):
            for t in range(0, 11):
                if blocked(x0 + (x1 - x0) * t / 10, y0 + (y1 - y0) * t / 10):
                    return False
        return True

    layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    def draw(pts, color, alpha, width):
        px = [(x * cell * k, y * cell * k) for x, y in pts]
        d.line(px, fill=color + (alpha,), width=width * k, joint="curve")
        for (x, y) in (px[0], px[-1]):
            r = 5 * k
            d.ellipse([x - r, y - r, x + r, y + r], outline=color + (min(alpha + 50, 230),), width=2 * k)
            d.ellipse([x - r / 3, y - r / 3, x + r / 3, y + r / 3], fill=color + (min(alpha + 70, 240),))

    # Dot grid.
    for gy in range(cell // 2, SPLASH_H, cell):
        for gx in range(cell // 2, SPLASH_W, cell):
            if not (keep[0] - 0.03 <= gx / SPLASH_W <= keep[2] + 0.03 and keep[1] - 0.03 <= gy / SPLASH_H <= keep[3] + 0.03):
                d.ellipse([gx * k - k, gy * k - k, gx * k + k, gy * k + k], fill=(120, 150, 230, 30))
    colors = [BLUE, BLUE, VIOLET, (56, 189, 248)]
    count = 0
    while count < n_bg:
        pts = walk()
        if pts and middle_clear(pts):
            draw(pts, rng.choice(colors), rng.randint(40, 80), 1)
            count += 1
    paths = []
    while len(paths) < n_pulse:
        pts = walk()
        if pts and middle_clear(pts):
            draw(pts, rng.choice(colors), 120, 2)
            paths.append([(x * cell / SPLASH_W, y * cell / SPLASH_H) for x, y in pts])
    return layer.resize((SPLASH_W, SPLASH_H), Image.LANCZOS), paths


def pulse_dot(px=32):
    """A soft glowing dot for the light pulses."""
    big = Image.new("RGBA", (px * 4, px * 4), (0, 0, 0, 0))
    c = px * 2
    for r, a in ((px * 2, 18), (int(px * 1.4), 40), (px, 90), (int(px * 0.55), 190), (int(px * 0.3), 255)):
        ImageDraw.Draw(big).ellipse([c - r, c - r, c + r, c + r], fill=(140, 190, 255, a))
    return big.resize((px, px), Image.LANCZOS)


SPLASH_SCRIPT = """# AouateOS boot splash: logo, a circuit board with light pulses running along
# its traces, a thin progress bar, and the disk passphrase prompt.
# GENERATED by branding/make-assets.py (the trace data below); edit that file.
Window.SetBackgroundTopColor(0.035, 0.055, 0.118);
Window.SetBackgroundBottomColor(0.071, 0.118, 0.243);

sw = Window.GetWidth();
sh = Window.GetHeight();

# Circuit traces, stretched to the screen.
board.image = Image("circuit.png").Scale(sw, sh);
board.sprite = Sprite(board.image);
board.sprite.SetPosition(0, 0, -10);

logo.image = Image("logo.png");
logo.sprite = Sprite(logo.image);
logo.sprite.SetX(sw / 2 - logo.image.GetWidth() / 2);
logo.sprite.SetY(sh / 2 - logo.image.GetHeight() / 2 - 40);

track.image = Image("bar-track.png");
track.sprite = Sprite(track.image);
track.x = sw / 2 - track.image.GetWidth() / 2;
track.y = sh / 2 + 70;
track.sprite.SetPosition(track.x, track.y, 1);

fill.image = Image("bar-fill.png");
fill.sprite = Sprite();
fill.sprite.SetPosition(track.x, track.y, 2);

fun progress_cb(duration, progress) {
    w = Math.Int(track.image.GetWidth() * progress);
    if (w < 1) w = 1;
    fill.sprite.SetImage(fill.image.Scale(w, fill.image.GetHeight()));
}
Plymouth.SetBootProgressFunction(progress_cb);

# ---- light pulses ----------------------------------------------------------
# Path data: PX/PY are corner points in 0..1 screen units, PS[k] is the index of
# path k's first point and PN[k] how many points it has.
@@PATHDATA@@

pulse.image = Image("pulse.png");
TRAIL = 4;
for (k = 0; k < NPATH; k++) {
    seg.len[k] = 0;
    for (j = 0; j < PN[k] - 1; j++) {
        a = PS[k] + j;
        dx = (PX[a + 1] - PX[a]) * sw;
        dy = (PY[a + 1] - PY[a]) * sh;
        seg.l[a] = Math.Sqrt(dx * dx + dy * dy);
        seg.len[k] = seg.len[k] + seg.l[a];
    }
    for (i = 0; i < TRAIL; i++) {
        pulse.sprite[k * TRAIL + i] = Sprite(pulse.image);
        pulse.sprite[k * TRAIL + i].SetOpacity(0);
        pulse.sprite[k * TRAIL + i].SetZ(-5);
    }
    pulse.offset[k] = (k * 211) % 400;
}
anim.frame = 0;

# Position along path k after `dist` pixels: sets pos.x, pos.y; returns 1 if on the path.
fun point_at(k, dist) {
    if (dist < 0) return 0;
    if (dist > seg.len[k]) return 0;
    for (j = 0; j < PN[k] - 1; j++) {
        a = PS[k] + j;
        if (dist <= seg.l[a] || j == PN[k] - 2) {
            f = dist / seg.l[a];
            if (f > 1) f = 1;
            pos.x = (PX[a] + (PX[a + 1] - PX[a]) * f) * sw;
            pos.y = (PY[a] + (PY[a + 1] - PY[a]) * f) * sh;
            return 1;
        }
        dist = dist - seg.l[a];
    }
    return 0;
}

fun refresh_cb() {
    anim.frame++;
    for (k = 0; k < NPATH; k++) {
        cycle = seg.len[k] + 500;
        head = (anim.frame * 5 + pulse.offset[k] * 7 + k * 331) % cycle;
        for (i = 0; i < TRAIL; i++) {
            s = pulse.sprite[k * TRAIL + i];
            if (point_at(k, head - i * 14)) {
                s.SetPosition(pos.x - 16, pos.y - 16, -5);
                s.SetOpacity(1.0 - i * 0.24);
            } else {
                s.SetOpacity(0);
            }
        }
    }
}
Plymouth.SetRefreshFunction(refresh_cb);

# Messages (fsck, errors).
msg.sprite = Sprite();
fun message_cb(text) {
    msg.image = Image.Text(text, 0.75, 0.80, 0.92, 1);
    msg.sprite.SetImage(msg.image);
    msg.sprite.SetPosition(sw / 2 - msg.image.GetWidth() / 2, track.y + 40, 3);
}
Plymouth.SetMessageFunction(message_cb);

# Passphrase prompt.
prompt.sprite = Sprite();
bullets.sprite = Sprite();
fun password_cb(prompt_text, bullet_count) {
    prompt.image = Image.Text(prompt_text, 1, 1, 1, 1);
    prompt.sprite.SetImage(prompt.image);
    prompt.sprite.SetPosition(sw / 2 - prompt.image.GetWidth() / 2, track.y + 90, 4);
    dots = "";
    for (i = 0; i < bullet_count; i++) dots = dots + "*";
    if (bullet_count > 0) {
        bullets.image = Image.Text(dots, 0.23, 0.51, 0.96, 1);
        bullets.sprite.SetImage(bullets.image);
        bullets.sprite.SetPosition(sw / 2 - bullets.image.GetWidth() / 2, track.y + 120, 4);
    } else {
        bullets.sprite.SetOpacity(0);
    }
}
Plymouth.SetDisplayPasswordFunction(password_cb);

fun normal_cb() {
    prompt.sprite.SetOpacity(0);
    bullets.sprite.SetOpacity(0);
}
Plymouth.SetDisplayNormalFunction(normal_cb);
"""

circuit_img, circuit_paths = splash_circuit()
save(circuit_img, th, "circuit.png")
save(pulse_dot(32), th, "pulse.png")
data = ["NPATH = %d;" % len(circuit_paths)]
idx = 0
for k, pts in enumerate(circuit_paths):
    data.append("PS[%d] = %d; PN[%d] = %d;" % (k, idx, k, len(pts)))
    for (x, y) in pts:
        data.append("PX[%d] = %.4f; PY[%d] = %.4f;" % (idx, x, idx, y))
        idx += 1
open(os.path.join(th, "aouateos.script"), "w").write(SPLASH_SCRIPT.replace("@@PATHDATA@@", "\n".join(data)))
print("wrote aouateos.script (%d paths)" % len(circuit_paths))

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

# Theme icon named "aouateos": the panel's start-menu button uses it.
hi = os.path.join(BR, "usr/share/icons/hicolor")
os.makedirs(os.path.join(hi, "scalable/apps"), exist_ok=True)
open(os.path.join(hi, "scalable/apps/aouateos.svg"), "w").write(SVG + "\n")
for px in (16, 22, 24, 32, 48, 64, 128, 256):
    save(mark(px), hi, f"{px}x{px}/apps/aouateos.png")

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

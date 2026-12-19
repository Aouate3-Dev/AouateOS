#!/usr/bin/env python3
"""Generate the BrenduhNet brand (branding code "potato") from the AouateOS asset generator.

Run:  python3 branding/make-brand-brenduhnet.py   (needs Pillow, rsvg-convert, Inter font)
It runs branding/make-assets.py with the BrenduhNet palette, mark and wordmark into a scratch
folder, then copies the pieces into the packages. The PNGs are committed, so building the ISO
does not need any of this. Palette: amber #F59E0B on near-black #07090C (from the BrenduhNet
site logo); mark: hexagon + lightning bolt; promise: "Own Your Hardware".
"""
import os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SRC = open(os.path.join(HERE, "make-assets.py")).read()
head, _, tail = SRC.partition("# --- installed system")
assert tail, "marker not found in make-assets.py"
tail = tail.split("\n", 1)[1]

AMBER, AMBER2, DEEP = (245, 158, 11), (251, 191, 36), (217, 119, 6)
BG_TOP, BG_BOT = (7, 9, 12), (15, 19, 27)
TEXT, TAGC = (232, 234, 237), (156, 163, 175)

# Recolour the generator: every blue in the AouateOS look becomes amber.
head = head.replace("fill=(59, 100, 246, 46)", "fill=(245, 158, 11, 24)")
head = head.replace("fill=(59, 110, 246, 34)", "fill=(245, 158, 11, 30)").replace("(4, 7, 18, 255)", "(3, 4, 6, 255)")
head = head.replace("fill=(120, 150, 230, 26)", "fill=(251, 191, 36, 22)").replace("(56, 189, 248)", "(217, 119, 6)")
tail = tail.replace("(56, 189, 248)", "(217, 119, 6)").replace("fill=(140, 190, 255, a)", "fill=(255, 214, 120, a)")
tail = tail.replace("fill=(59, 130, 246, 70)", "fill=(245, 158, 11, 60)").replace("(59, 130, 246, 70)", "(245, 158, 11, 60)")

work = tempfile.mkdtemp(prefix="brenduhnet-gen-")
ns = {"__name__": "brandgen", "__file__": os.path.join(HERE, "make-assets.py")}
exec(compile(head, "make-assets(head)", "exec"), ns)

# ---- the BrenduhNet mark, wordmark and palette --------------------------------
HEX = "0,-38 33,-19 33,19 0,38 -33,19 -33,-19"
BOLT = "M3,-18 L-6,2 L2,2 L-4,18 L10,-4 L2,-4 L8,-18 Z"
NODES = [(0, -38, 0, -52, 0, -55), (33, -19, 45, -26, 48, -28), (33, 19, 45, 26, 48, 28),
         (0, 38, 0, 52, 0, 55), (-33, 19, -45, 26, -48, 28), (-33, -19, -45, -26, -48, -28)]
A = "#F59E0B"
nodes_svg = "".join(f'<line x1="{a}" y1="{b}" x2="{c}" y2="{d}" stroke="{A}" stroke-width="1.5" stroke-opacity=".55"/>'
                    f'<circle cx="{e}" cy="{f}" r="3" fill="{A}" fill-opacity=".6"/>' for a, b, c, d, e, f in NODES)
core = (f'<polygon points="{HEX}" fill="none" stroke="{A}" stroke-width="2.5" stroke-linejoin="round"/>'
        f'<polygon points="0,-26 22.5,-13 22.5,13 0,26 -22.5,13 -22.5,-13" fill="{A}" fill-opacity=".12"/>'
        f'<path d="{BOLT}" fill="{A}"/>')
SVG_FULL = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="-62 -62 124 124">{nodes_svg}{core}</svg>'
SVG_ICON = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="-44 -44 88 88">'
            f'<polygon points="{HEX}" fill="#07090C" stroke="{A}" stroke-width="4" stroke-linejoin="round"/>'
            f'<path d="{BOLT}" fill="{A}"/></svg>')


def svg_png(svg, px):
    with tempfile.TemporaryDirectory() as d:
        s, p = os.path.join(d, "m.svg"), os.path.join(d, "m.png")
        open(s, "w").write(svg)
        subprocess.run(["rsvg-convert", "-w", str(px), "-h", str(px), "-o", p, s], check=True)
        return ns["Image"].open(p).convert("RGBA")


def mark(px):
    return svg_png(SVG_FULL if px >= 56 else SVG_ICON, px)


def spaced(draw, xy, text, font, fill, spacing):
    x, y = xy
    for ch in text:
        draw.text((x, y), ch, font=font, fill=fill)
        x += font.getlength(ch) + spacing
    return x


def spaced_len(text, font, spacing):
    return sum(font.getlength(c) + spacing for c in text) - spacing


def lockup(unit, tagline=True):
    Image, ImageDraw, font = ns["Image"], ns["ImageDraw"], ns["font"]
    f1 = font(ns["FONT_BOLD"], int(unit * 0.50))
    f2 = font(ns["FONT_REG"], int(unit * 0.50))
    f3 = font(ns["FONT_REG"], int(unit * 0.17))
    sp1, sp3 = unit * 0.05, unit * 0.075
    tag = "OWN YOUR HARDWARE"
    wl = spaced_len("BRENDUH", f1, sp1) + sp1 + spaced_len("NET", f2, sp1)
    tw = int(max(wl, spaced_len(tag, f3, sp3) if tagline else 0))
    gap = int(unit * 0.22)
    img = Image.new("RGBA", (unit + gap + tw + 8, unit), (0, 0, 0, 0))
    img.paste(mark(unit), (0, 0))
    d = ImageDraw.Draw(img)
    ty = int(unit * (0.14 if tagline else 0.24))
    x = spaced(d, (unit + gap, ty), "BRENDUH", f1, TEXT, sp1)
    spaced(d, (x + sp1, ty), "NET", f2, AMBER, sp1)
    if tagline:
        spaced(d, (unit + gap + 3, int(unit * 0.70)), tag, f3, TAGC, sp3)
    return img


ns.update(NAVY_TOP=BG_TOP, NAVY_BOT=BG_BOT, BLUE=AMBER, VIOLET=AMBER2, WHITE=TEXT, MUTED=TAGC,
          SVG=SVG_FULL, mark=mark, lockup=lockup, BR=work, ISO=os.path.join(work, "iso"))
exec(compile(tail, "make-assets(tail)", "exec"), ns)

# ---- copy the pieces into the packages -----------------------------------------
PK = os.path.join(ROOT, "packaging")
BRP = os.path.join(PK, "aouateos-branding")
BD = os.path.join(BRP, "usr/share/aouateos/brands/brenduhnet")
PLY = os.path.join(BRP, "usr/share/plymouth/themes/brenduhnet")
GRUB = os.path.join(BRP, "boot/grub/themes/brenduhnet")
CAL = os.path.join(PK, "aouateos-installer/usr/share/aouateos/calamares/branding/brenduhnet")
for d in (BD, os.path.join(BD, "icons"), PLY, GRUB, CAL):
    os.makedirs(d, exist_ok=True)


def cp(src, dst):
    shutil.copyfile(os.path.join(work, src), dst)
    print("wrote", os.path.relpath(dst, ROOT))


th = "usr/share/plymouth/themes/aouateos"
for f in ("logo.png", "bar-track.png", "bar-fill.png", "circuit.png", "pulse.png"):
    cp(f"{th}/{f}", os.path.join(PLY, f))
script = open(os.path.join(work, th, "aouateos.script")).read()
script = script.replace("AouateOS boot splash", "BrenduhNet boot splash")
script = script.replace("Window.SetBackgroundTopColor(0.035, 0.055, 0.118);", "Window.SetBackgroundTopColor(0.027, 0.035, 0.047);")
script = script.replace("Window.SetBackgroundBottomColor(0.071, 0.118, 0.243);", "Window.SetBackgroundBottomColor(0.059, 0.075, 0.106);")
script = script.replace("0.75, 0.80, 0.92, 1", "0.91, 0.92, 0.93, 1").replace("0.23, 0.51, 0.96, 1", "0.96, 0.62, 0.04, 1")
script = script.replace("GENERATED by branding/make-assets.py", "GENERATED by branding/make-brand-brenduhnet.py")
open(os.path.join(PLY, "brenduhnet.script"), "w").write(script)
open(os.path.join(PLY, "brenduhnet.plymouth"), "w").write(
    "[Plymouth Theme]\nName=BrenduhNet\nDescription=BrenduhNet boot splash\nModuleName=script\n\n[script]\n"
    "ImageDir=/usr/share/plymouth/themes/brenduhnet\nScriptFile=/usr/share/plymouth/themes/brenduhnet/brenduhnet.script\n")

cp("usr/share/backgrounds/aouateos/default.png", os.path.join(BD, "wallpaper.png"))
cp("usr/share/backgrounds/aouateos/login.png", os.path.join(BD, "login.png"))
for side in "wce":
    cp(f"boot/grub/themes/aouateos/select_{side}.png", os.path.join(GRUB, f"select_{side}.png"))
cp("boot/grub/themes/aouateos/background.png", os.path.join(GRUB, "background.png"))
theme = open(os.path.join(BRP, "boot/grub/themes/aouateos/theme.txt")).read()
for a, b in (("AouateOS GRUB theme", "BrenduhNet GRUB theme"), ("#0b1226", "#07090c"), ("#8c9cbe", "#9ca3af"),
             ("#b7c3e3", "#d1d5db"), ("#6f7fa6", "#6b7280")):
    theme = theme.replace(a, b)
open(os.path.join(GRUB, "theme.txt"), "w").write(theme)

open(os.path.join(BD, "logo.svg"), "w").write(SVG_FULL + "\n")
open(os.path.join(BD, "icons/icon.svg"), "w").write(SVG_ICON + "\n")
ns["save"](mark(256), BD, "logo-256.png")
for px in (16, 22, 24, 32, 48, 64, 128, 256):
    ns["save"](mark(px), BD, f"icons/{px}.png")

# Installer (Calamares) branding: same layout as the AouateOS one, amber.
ns["save"](mark(256), CAL, "logo.png")
desc = open(os.path.join(PK, "aouateos-installer/usr/share/aouateos/calamares/branding/aouateos/branding.desc")).read()
for a, b in (("componentName: aouateos", "componentName: brenduhnet"), ("AouateOS", "BrenduhNet OS"),
             ("https://github.com/Aouate3-Dev/AouateOS/issues", "https://brenduhnet.com"),
             ("https://github.com/Aouate3-Dev/AouateOS", "https://brenduhnet.com"),
             ("#0f172a", "#07090c"), ("#e5e7eb", "#e8eaed"), ("#2563eb", "#d97706")):
    desc = desc.replace(a, b)
open(os.path.join(CAL, "branding.desc"), "w").write(desc)
show = open(os.path.join(PK, "aouateos-installer/usr/share/aouateos/calamares/branding/aouateos/show.qml")).read()
show = show.replace("#0f172a", "#07090c").replace("#e5e7eb", "#e8eaed").replace("AouateOS", "BrenduhNet OS")
open(os.path.join(CAL, "show.qml"), "w").write(show)
shutil.rmtree(work, ignore_errors=True)
print("done")

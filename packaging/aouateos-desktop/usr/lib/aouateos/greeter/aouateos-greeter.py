#!/usr/bin/python3
"""The AouateOS login screen (a LightDM greeter): account tiles, a 10-key PIN pad,
or the password. It also serves as the lock screen (light-locker switches to it).

The PIN and the password go through the same PAM question; the PIN pad only changes how
it is typed. Whether a PIN is accepted is decided by aouateos-pin (see that tool)."""
import os
import subprocess
import sys

PIN_USERS = os.environ.get("AOUATEOS_PIN_USERS", "/etc/aouateos/pin-users")
TEST_FILE = os.environ.get("AOUATEOS_GREETER_TEST_FILE", "/etc/aouateos/greeter-test")
BRAND_DIR = os.environ.get("AOUATEOS_BRAND_DIR", "/etc/aouateos/brand.d")
TEST_RESULT = "/tmp/aouateos-greeter-test.result"
MAXPIN = 8
DEFAULT_BRAND = {"name": "AouateOS", "tagline": "", "accent": "#4da3ff", "accent2": "#8cc4ff", "bg": "#0b1120"}

# $pNN = NN design pixels times the screen's scale factor; $a1 $a2 $bg are the brand colours.
CSS = """
window.aou { background-color: $bg; color: #eef1f7; font-size: $p15; }
window.aou label { color: #eef1f7; text-shadow: none; }
window.aou .brandname { font-size: $p30; font-weight: bold; color: $a2; }
window.aou .tagline { font-size: $p14; color: #aab3c5; }
window.aou .title { font-size: $p18; font-weight: bold; }
window.aou .sub, window.aou .clock { font-size: $p15; color: #c4cbdb; }
window.aou .dots { font-size: $p28; color: $a1; }
window.aou .err { color: #ff8a80; font-size: $p14; }
window.aou .card { background-color: alpha($bg, 0.82); border: 1px solid alpha($a1, 0.35); border-radius: $p18; padding: $p18; }
window.aou button { background-image: none; background-color: alpha(#ffffff, 0.08); color: #eef1f7; border: 1px solid alpha(#ffffff, 0.18);
                    border-radius: $p12; padding: $p8 $p16; box-shadow: none; text-shadow: none; font-size: $p15; }
window.aou button:hover, window.aou button:active { background-color: alpha($a1, 0.25); }
window.aou button.key { font-size: $p26; font-weight: bold; min-width: $p80; min-height: $p56; }
window.aou button.go { background-color: $a1; color: #160f00; border-color: $a1; }
window.aou button.link { background-color: transparent; border-color: transparent; color: #c4cbdb; }
window.aou button.tile { min-width: $p100; padding: $p10; }
window.aou .avatar { background-color: $a1; color: #160f00; border-radius: $p30; min-width: $p60; min-height: $p60; font-size: $p28; font-weight: bold; }
window.aou entry { background-color: alpha(#000000, 0.45); color: #eef1f7; border: 1px solid alpha($a1, 0.5); border-radius: $p10;
                   min-height: $p44; font-size: $p20; padding: 0 $p12; box-shadow: none; }
"""


def read_pin_users(path=None):
    """Names that have a PIN (aouateos-pin publishes this list; it holds no secrets)."""
    try:
        with open(path or PIN_USERS) as fh:
            return {ln.strip() for ln in fh if ln.strip()}
    except OSError:
        return set()


def pin_append(cur, ch):
    return cur + ch if len(ch) == 1 and ch in "0123456789" and len(cur) < MAXPIN else cur


def pin_backspace(cur):
    return cur[:-1]


def dots(n):
    """The PIN so far as eight fixed slots in two rows of four (a PIN is 4 to 8 digits), so the
    field never changes size and nothing beside it moves while typing."""
    cells = ["\u25cf" if i < n else "\u25cb" for i in range(MAXPIN)]
    return "\n".join("  ".join(cells[r:r + 4]) for r in range(0, MAXPIN, 4))


def can_submit(pin):
    return 4 <= len(pin) <= MAXPIN


def key_to_digit(name):
    """'3' or 'KP_3' -> '3' (physical keyboard / number pad)."""
    if name and len(name) == 1 and name.isdigit():
        return name
    if name and name.startswith("KP_") and name[3:].isdigit() and len(name) == 4:
        return name[3:]
    return ""


def read_test(path=None):
    """CI only: a root-made file 'user:secret' makes the greeter sign that user in by itself and
    record the result, so the whole path (greeter, LightDM, PAM, PIN service) can be tested."""
    try:
        line = open(path or TEST_FILE).read().strip()
    except OSError:
        return None
    user, _, secret = line.partition(":")
    return (user, secret) if user and secret else None


def read_brand(directory=None):
    """Name, tagline and colours of the active brand (aouateos-brand writes brand.json)."""
    import json
    import re
    b = dict(DEFAULT_BRAND)
    try:
        with open(os.path.join(directory or BRAND_DIR, "brand.json")) as fh:
            data = json.load(fh)
    except (OSError, ValueError):
        return b
    for k in ("name", "tagline"):
        if isinstance(data.get(k), str) and len(data[k]) < 80 and '"' not in data[k]:
            b[k] = data[k]
    for k in ("accent", "accent2", "bg"):
        if isinstance(data.get(k), str) and re.fullmatch(r"#[0-9a-fA-F]{6}", data[k]):
            b[k] = data[k]
    return b


def compute_scale(width_px, height_px, width_mm):
    """How much bigger than a normal 96 dpi desktop to draw: a small, dense tablet screen needs ~2x.
    Never so large that the PIN card (about 340 design pixels tall, shown in the lower half) stops fitting."""
    dpi = width_px / (width_mm / 25.4) if width_mm and width_mm > 50 else 96.0
    s = max(1.0, dpi / 96.0)
    s = min(s, 2.6, max(1.0, height_px / 700.0))
    return round(s * 4) / 4        # quarter steps keep sizes tidy


def cover_rect(img_w, img_h, win_w, win_h):
    """Scale and offset to draw the login picture so it covers the whole window: as small as
    it can be (so the brand's mark at the top stays readable and small), centred sideways and
    lined up with the top edge, so only the bottom or the sides get cut off.
    It does not depend on the UI scale, so the keypad can stay big while the picture stays put."""
    if min(img_w, img_h, win_w, win_h) <= 0:
        return 1.0, 0.0, 0.0
    k = max(win_w / img_w, win_h / img_h)
    return k, (win_w - img_w * k) / 2.0, 0.0


def make_css(brand, scale, image=None):
    from string import Template
    vals = {"a1": brand["accent"], "a2": brand["accent2"], "bg": brand["bg"]}
    for n in (8, 10, 12, 14, 15, 16, 18, 20, 22, 24, 26, 28, 30, 36, 40, 44, 56, 60, 80, 86, 100, 150):
        vals[f"p{n}"] = f"{round(n * scale)}px"
    return Template(CSS).substitute(vals).encode()


def run():
    import gi
    gi.require_version("Gtk", "3.0")
    gi.require_version("Gdk", "3.0")
    gi.require_version("LightDM", "1")
    from gi.repository import Gdk, GLib, Gtk, LightDM

    class Screen:
        def __init__(self):
            self.user = ""
            self.buf = ""
            self.prompted = False
            self.pending = None
            self.test = read_test()
            self.keyboard = None
            self.greeter = LightDM.Greeter()
            self.greeter.connect("show-prompt", self.on_prompt)
            self.greeter.connect("show-message", self.on_message)
            self.greeter.connect("authentication-complete", self.on_complete)
            self.greeter.connect_to_daemon_sync()

            self.brand = read_brand()
            self.scale = self.screen_scale()
            image = os.path.join(BRAND_DIR, "login.png")
            prov = Gtk.CssProvider()
            prov.connect("parsing-error", lambda _p, sec, err: sys.stderr.write(f"aouateos-greeter: css line {sec.get_start_line() + 1}: {err.message}\n"))
            try:
                prov.load_from_data(make_css(self.brand, self.scale, image if os.path.exists(image) else None))
            except GLib.Error as e:       # a style problem must never stop anyone signing in
                sys.stderr.write(f"aouateos-greeter: css not loaded: {e.message}\n")
            Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), prov, Gtk.STYLE_PROVIDER_PRIORITY_USER)
            self.win = Gtk.Window()
            self.win.get_style_context().add_class("aou")
            self.bgpix = None
            try:
                from gi.repository import GdkPixbuf
                if os.path.exists(image):
                    self.bgpix = GdkPixbuf.Pixbuf.new_from_file(image)
            except Exception as e:      # no picture is fine: the plain brand colour shows
                sys.stderr.write(f"aouateos-greeter: login picture not loaded: {e}\n")
            self.win.set_app_paintable(True)
            self.win.connect("draw", self.paint_background)
            self.win.set_decorated(False)
            self.win.connect("destroy", Gtk.main_quit)
            self.win.connect("key-press-event", self.on_key)
            root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, margin=self.px(20))
            self.win.add(root)

            top = Gtk.Box()
            host = Gtk.Label(label=GLib.get_host_name(), xalign=0)
            host.get_style_context().add_class("sub")
            self.clock = Gtk.Label(xalign=1)
            self.clock.get_style_context().add_class("clock")
            top.pack_start(host, True, True, 0)
            top.pack_end(self.clock, False, False, 0)
            root.pack_start(top, False, False, 0)

            head = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=self.px(4), halign=Gtk.Align.CENTER)
            logo = os.path.join(BRAND_DIR, "logo-256.png")
            try:
                if os.path.exists(image):
                    raise OSError("the login picture already shows the brand's mark")
                from gi.repository import GdkPixbuf
                size = self.px(88)
                head.pack_start(Gtk.Image.new_from_pixbuf(GdkPixbuf.Pixbuf.new_from_file_at_size(logo, size, size)), False, False, 0)
            except Exception:  # noqa: BLE001 - a missing logo is not worth a crash
                pass
            if not os.path.exists(image):
                bn = Gtk.Label(label=self.brand["name"])
                bn.get_style_context().add_class("brandname")
                head.pack_start(bn, False, False, 0)
                if self.brand["tagline"]:
                    tg = Gtk.Label(label=self.brand["tagline"])
                    tg.get_style_context().add_class("tagline")
                    head.pack_start(tg, False, False, 0)
            root.pack_start(head, False, False, self.px(6))

            self.stack = Gtk.Stack()
            root.pack_start(self.stack, True, True, 0)
            self.build_users()
            self.build_pin()
            self.build_password()
            self.build_other()

            bottom = Gtk.Box(spacing=self.px(8))
            for label, can, fn in (("Sleep", LightDM.get_can_suspend, LightDM.suspend),
                                   ("Restart", LightDM.get_can_restart, LightDM.restart),
                                   ("Shut down", LightDM.get_can_shutdown, LightDM.shutdown)):
                try:
                    if can():
                        b = Gtk.Button(label=label)
                        b.connect("clicked", self.power, label, fn)
                        bottom.pack_end(b, False, False, 0)
                except (GLib.Error, AttributeError):
                    pass
            root.pack_start(bottom, False, False, 0)

            self.tick()
            GLib.timeout_add_seconds(5, self.tick)
            self.fit_to_screen()
            try:                      # the tablet was turned: the screen changed shape, so follow it
                for sig in ("size-changed", "monitors-changed"):
                    Gdk.Screen.get_default().connect(sig, lambda *_a: (self.fit_to_screen(), self.win.queue_draw()))
            except Exception:
                pass
            self.win.show_all()
            self.win.fullscreen()
            self.fit_to_screen()
            self.show_page("users")
            hint = ""
            try:
                hint = self.greeter.get_select_user_hint() or ""
            except AttributeError:
                pass
            if hint:
                self.pick(hint)
            if self.test:
                GLib.timeout_add(2500, self.run_test)
            GLib.idle_add(self.ready)

        # ---- sizes ----
        def px(self, n):
            return max(1, round(n * self.scale))

        def fit_to_screen(self):
            """The login session has no window manager, so fullscreen() does nothing: size and place the window ourselves."""
            try:
                scr = Gdk.Screen.get_default()
                w, h = scr.get_width(), scr.get_height()
                self.win.set_default_size(w, h)
                self.win.resize(w, h)
                self.win.move(0, 0)
            except Exception as e:
                sys.stderr.write(f"aouateos-greeter: could not size the window: {e}\n")

        def paint_background(self, widget, cr):
            alloc = widget.get_allocation()
            c = Gdk.RGBA()
            c.parse(self.brand["bg"])
            cr.set_source_rgba(c.red, c.green, c.blue, 1.0)
            cr.paint()
            if self.bgpix is not None:
                k, x, y = cover_rect(self.bgpix.get_width(), self.bgpix.get_height(), alloc.width, alloc.height)
                cr.save()
                cr.translate(x, y)
                cr.scale(k, k)
                Gdk.cairo_set_source_pixbuf(cr, self.bgpix, 0, 0)
                cr.get_source().set_filter(1)     # CAIRO_FILTER_GOOD: smooth when shrunk or grown
                cr.paint()
                cr.restore()
            return False

        def screen_scale(self):
            try:
                disp = Gdk.Display.get_default()
                mon = disp.get_primary_monitor() or disp.get_monitor(0)
                geo = mon.get_geometry()
                return compute_scale(geo.width, geo.height, mon.get_width_mm())
            except Exception:  # noqa: BLE001 - unknown screen: normal size
                return 1.0

        # ---- pages ----
        def title(self, text, cls="title"):
            lb = Gtk.Label(label=text)
            lb.get_style_context().add_class(cls)
            return lb

        def page(self, orientation=Gtk.Orientation.VERTICAL):
            box = Gtk.Box(orientation=orientation, spacing=self.px(12), halign=Gtk.Align.CENTER, valign=Gtk.Align.CENTER,
                          margin_top=self.px(40))
            box.get_style_context().add_class("card")
            return box

        def build_users(self):
            box = self.page()
            box.pack_start(self.title("Who is signing in?"), False, False, 0)
            flow = Gtk.FlowBox(max_children_per_line=5, selection_mode=Gtk.SelectionMode.NONE, homogeneous=True,
                               row_spacing=self.px(12), column_spacing=self.px(12), halign=Gtk.Align.CENTER)
            try:
                users = LightDM.UserList.get_instance().get_users()
            except (GLib.Error, AttributeError):
                users = []
            for u in users:
                tile = Gtk.Button()
                tile.get_style_context().add_class("tile")
                inner = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=self.px(8), halign=Gtk.Align.CENTER)
                shown = u.get_display_name() or u.get_name()
                av = Gtk.Label(label=(shown[:1] or "?").upper(), halign=Gtk.Align.CENTER)
                av.get_style_context().add_class("avatar")
                inner.pack_start(av, False, False, 0)
                inner.pack_start(Gtk.Label(label=shown), False, False, 0)
                tile.add(inner)
                tile.connect("clicked", lambda _b, n=u.get_name(): self.pick(n))
                flow.add(tile)
            box.pack_start(flow, False, False, 0)
            other = Gtk.Button(label="Someone else...")
            other.get_style_context().add_class("link")
            other.connect("clicked", lambda _b: self.show_page("other"))
            box.pack_start(other, False, False, 0)
            self.stack.add_named(box, "users")

        def build_other(self):
            box = self.page()
            box.pack_start(self.title("User name"), False, False, 0)
            self.other_entry = Gtk.Entry()
            self.other_entry.connect("activate", lambda e: e.get_text().strip() and self.pick(e.get_text().strip()))
            box.pack_start(self.other_entry, False, False, 0)
            row = Gtk.Box(spacing=self.px(8))
            back = Gtk.Button(label="Back")
            back.connect("clicked", lambda _b: self.show_page("users"))
            kb = Gtk.Button(label="Keyboard")
            kb.connect("clicked", lambda _b: self.show_keyboard())
            row.pack_start(back, True, True, 0)
            row.pack_start(kb, True, True, 0)
            box.pack_start(row, False, False, 0)
            self.stack.add_named(box, "other")

        def build_pin(self):
            box = self.page(Gtk.Orientation.HORIZONTAL)
            box.set_spacing(self.px(28))
            left = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=self.px(10), valign=Gtk.Align.CENTER, halign=Gtk.Align.CENTER)
            self.pin_name = self.title("")
            left.pack_start(self.pin_name, False, False, 0)
            self.dots_lb = Gtk.Label(label=dots(0), justify=Gtk.Justification.CENTER)
            self.dots_lb.get_style_context().add_class("dots")
            left.pack_start(self.dots_lb, False, False, 0)
            self.pin_err = Gtk.Label(label="", wrap=True, width_chars=22, max_width_chars=22)
            self.pin_err.get_style_context().add_class("err")
            left.pack_start(self.pin_err, False, False, 0)
            pw = Gtk.Button(label="Use password instead")
            pw.get_style_context().add_class("link")
            pw.connect("clicked", lambda _b: self.show_page("password"))
            bk = Gtk.Button(label="Not you?")
            bk.get_style_context().add_class("link")
            bk.connect("clicked", lambda _b: self.back())
            left.pack_start(pw, False, False, 0)
            left.pack_start(bk, False, False, 0)
            box.pack_start(left, False, False, 0)
            grid = Gtk.Grid(column_spacing=self.px(10), row_spacing=self.px(10), halign=Gtk.Align.CENTER)
            keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "<", "0", "OK"]
            for i, k in enumerate(keys):
                b = Gtk.Button(label={"<": "\u232b", "OK": "\u2713"}.get(k, k))
                b.get_style_context().add_class("key")
                if k == "OK":
                    b.get_style_context().add_class("go")
                b.connect("clicked", self.on_pad, k)
                grid.attach(b, i % 3, i // 3, 1, 1)
            box.pack_start(grid, False, False, 0)
            self.stack.add_named(box, "pin")

        def build_password(self):
            box = self.page()
            self.pw_name = self.title("")
            box.pack_start(self.pw_name, False, False, 0)
            self.pw_entry = Gtk.Entry(visibility=False, input_purpose=Gtk.InputPurpose.PASSWORD)
            self.pw_entry.set_size_request(self.px(340), -1)
            self.pw_entry.connect("activate", lambda e: self.submit(e.get_text()))
            box.pack_start(self.pw_entry, False, False, 0)
            self.pw_err = Gtk.Label(label="")
            self.pw_err.get_style_context().add_class("err")
            box.pack_start(self.pw_err, False, False, 0)
            go = Gtk.Button(label="Sign in")
            go.get_style_context().add_class("go")
            go.connect("clicked", lambda _b: self.submit(self.pw_entry.get_text()))
            box.pack_start(go, False, False, 0)
            row = Gtk.Box(spacing=self.px(8), halign=Gtk.Align.CENTER)
            self.use_pin = Gtk.Button(label="Use PIN instead")
            self.use_pin.get_style_context().add_class("link")
            self.use_pin.connect("clicked", lambda _b: self.show_page("pin"))
            kb = Gtk.Button(label="Keyboard")
            kb.get_style_context().add_class("link")
            kb.connect("clicked", lambda _b: self.show_keyboard())
            bk = Gtk.Button(label="Not you?")
            bk.get_style_context().add_class("link")
            bk.connect("clicked", lambda _b: self.back())
            for w in (self.use_pin, kb, bk):
                row.pack_start(w, False, False, 0)
            box.pack_start(row, False, False, 0)
            self.stack.add_named(box, "password")

        # ---- behaviour ----
        def show_page(self, name):
            self.stack.set_visible_child_name(name)
            if name == "password":
                self.pw_entry.grab_focus()
            self.use_pin.set_visible(bool(self.user) and self.user in read_pin_users())

        def tick(self):
            self.clock.set_text(GLib.DateTime.new_now_local().format("%a %b %e   %l:%M %p"))
            return True

        def show_keyboard(self):
            if self.keyboard and self.keyboard.poll() is None:
                return
            try:
                self.keyboard = subprocess.Popen(["onboard"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            except OSError:
                pass

        def power(self, _b, label, fn):
            if label == "Sleep":
                fn()
                return
            d = Gtk.MessageDialog(transient_for=self.win, message_type=Gtk.MessageType.QUESTION, text=f"{label} this computer?")
            d.add_button("Cancel", Gtk.ResponseType.CANCEL)
            d.add_button(label, Gtk.ResponseType.OK)
            if d.run() == Gtk.ResponseType.OK:
                try:
                    fn()
                except GLib.Error:
                    pass
            d.destroy()

        def back(self):
            try:
                if self.greeter.get_in_authentication():
                    self.greeter.cancel_authentication()
            except GLib.Error:
                pass
            self.user = ""
            self.buf = ""
            self.show_page("users")

        def pick(self, name):
            self.user = name
            self.buf = ""
            self.prompted = False
            self.pending = None
            self.refresh()
            self.pin_name.set_text(name)
            self.pw_name.set_text(name)
            self.pw_entry.set_text("")
            self.pin_err.set_text("")
            self.pw_err.set_text("")
            try:
                if self.greeter.get_in_authentication():
                    self.greeter.cancel_authentication()
                self.greeter.authenticate(name)
            except GLib.Error as e:
                self.error(str(e))
            self.show_page("pin" if name in read_pin_users() else "password")

        def refresh(self):
            self.dots_lb.set_text(dots(len(self.buf)))

        def error(self, text):
            self.pin_err.set_text(text)
            self.pw_err.set_text(text)

        def on_pad(self, _b, k):
            if k == "<":
                self.buf = pin_backspace(self.buf)
            elif k == "OK":
                if can_submit(self.buf):
                    self.submit(self.buf)
                else:
                    self.error("A PIN is 4 to 8 digits.")
            else:
                self.buf = pin_append(self.buf, k)
            self.refresh()

        def on_key(self, _w, ev):
            if self.stack.get_visible_child_name() != "pin":
                return False
            name = Gdk.keyval_name(ev.keyval) or ""
            d = key_to_digit(name)
            if d:
                self.buf = pin_append(self.buf, d)
            elif name == "BackSpace":
                self.buf = pin_backspace(self.buf)
            elif name in ("Return", "KP_Enter"):
                self.on_pad(None, "OK")
                return True
            else:
                return False
            self.refresh()
            return True

        def submit(self, value):
            if not value:
                return
            self.error("")
            if self.prompted:
                self.prompted = False
                self.greeter.respond(value)
            else:
                self.pending = value        # sent as soon as PAM asks

        def on_prompt(self, _g, _text, _type):
            self.prompted = True
            if self.pending is not None:
                v, self.pending = self.pending, None
                self.prompted = False
                self.greeter.respond(v)

        def on_message(self, _g, text, _type):
            if text:
                sys.stderr.write(f"aouateos-greeter: PAM says: {text}\n")

        def on_complete(self, _g):
            ok = self.greeter.get_is_authenticated()
            if self.test:
                with open(TEST_RESULT, "w") as fh:
                    fh.write(f"authenticated={'yes' if ok else 'no'} user={self.user}\n")
                return
            if ok:
                self.start()
                return
            self.buf = ""
            self.pending = None
            self.prompted = False
            self.refresh()
            self.pw_entry.set_text("")
            self.error("That PIN or password didn't work. Try again.")
            GLib.timeout_add(400, self.again)

        def again(self):
            try:
                self.greeter.authenticate(self.user)
            except GLib.Error as e:
                self.error(str(e))
            return False

        def start(self):
            session = None
            try:
                for u in LightDM.UserList.get_instance().get_users():
                    if u.get_name() == self.user:
                        session = u.get_session()
            except (GLib.Error, AttributeError):
                pass
            try:
                self.greeter.start_session_sync(session or self.greeter.get_default_session_hint())
            except GLib.Error as e:
                self.error(f"Couldn't start the session: {e}")
                GLib.timeout_add(400, self.again)

        def run_test(self):
            user, secret = self.test
            self.pick(user)
            self.submit(secret)
            return False

        def ready(self):
            path = os.environ.get("AOUATEOS_GREETER_READY")
            if path:
                try:
                    open(path, "w").close()
                except OSError:
                    pass
            sys.stderr.write("aouateos-greeter: ready\n")
            return False

    Screen()
    Gtk.main()
    return 0


if __name__ == "__main__":
    sys.exit(run())

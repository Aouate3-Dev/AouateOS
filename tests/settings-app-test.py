#!/usr/bin/env python3
"""aouateos-settings without a display: GTK is replaced by stand-ins so the
logic and the window-building code run and Python-level mistakes (typos, bad
names) show up. It cannot check how the window looks."""
import importlib.machinery, importlib.util, os, subprocess, sys, tempfile, types
from unittest import mock

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "packaging/aouateos-desktop/usr/bin/aouateos-settings")


class Any:
    """Stands in for any GTK object: every attribute is another stand-in."""
    def __init__(self, *a, **k): pass
    def __getattr__(self, n): return Any()
    def __call__(self, *a, **k): return Any()
    def __iter__(self): return iter(())


class Meta(type):
    def __getattr__(cls, n): return Any()


def widget(name):
    return Meta(name, (Any,), {})


gtk = types.ModuleType("Gtk")
gtk.__getattr__ = lambda n: widget(n)
for n in ("Window", "Dialog", "Box", "Stack", "StackSidebar", "Separator", "Label", "Button", "Grid", "Entry",
          "ListBox", "ListBoxRow", "ScrolledWindow", "FlowBox", "Image", "ComboBoxText", "Switch", "CheckButton",
          "MessageDialog"):
    setattr(gtk, n, widget(n))
for n in ("Orientation", "StackTransitionType", "Align", "SelectionMode", "ReliefStyle", "IconSize",
          "Justification", "MessageType", "ButtonsType", "ResponseType"):
    setattr(gtk, n, Any())
gtk.main = gtk.main_quit = lambda *a: None
glib = types.ModuleType("GLib")
glib.markup_escape_text = lambda s: s
repo = types.ModuleType("gi.repository")
repo.Gtk, repo.GLib, repo.Gdk = gtk, glib, Any()
gi = types.ModuleType("gi")
gi.require_version = lambda *a: None
gi.repository = repo
sys.modules.update({"gi": gi, "gi.repository": repo})

loader = importlib.machinery.SourceFileLoader("aou_settings", SRC)
spec = importlib.util.spec_from_loader("aou_settings", loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)

fails = []
def check(name, cond):
    if not cond: fails.append(name)

tmp = tempfile.mkdtemp()
pw, gr = os.path.join(tmp, "passwd"), os.path.join(tmp, "group")
open(pw, "w").write("root:x:0:0:root:/root:/bin/bash\n"
                    "chris:x:1000:1000:Chris Aouate,,,:/home/chris:/bin/bash\n"
                    "sam:x:1001:1001:Sam:/home/sam:/bin/bash\n"
                    "svc:x:1002:1002::/var/svc:/usr/sbin/nologin\n"
                    "nobody:x:65534:65534::/:/usr/sbin/nologin\n")
open(gr, "w").write("sudo:x:27:chris\nadmins:x:990:chris,sam\nusers:x:100:\n")
users = m.read_users(pw, gr)
check("lists ordinary accounts only", [u[0] for u in users] == ["chris", "sam"])
check("admin flag from sudo/admins", users[0][3] and users[1][3])
check("full name", users[0][2] == "Chris Aouate")
check("missing files are fine", m.read_users("/nonexistent", "/nonexistent") == [])

tiles = m.HARDWARE + m.SERVER
shown = m.available(tiles, which=lambda p: p == "pavucontrol")
check("only installed programs show", [t[0] for t in shown if t[2]] == ["Sound"])
check("web tiles always show", all(t in shown for t in m.SERVER))
check("web urls", m.web_url("") == "https://127.0.0.1/" and m.web_url("updates") == "https://127.0.0.1/#updates")
check("every page has a kind", all(p[2] in ("tiles", "users", "time", "about") for p in m.PAGES))
check("tile pages have tiles", all(p[3] for p in m.PAGES if p[2] == "tiles"))
check("every tile runs something or opens a page", all(t[2] or t[3] is not None for p in m.PAGES if p[3] for t in p[3]))

calls = []
def fake_run(argv, **k):
    calls.append((argv, k.get("input")))
    return subprocess.CompletedProcess(argv, 0, "ok", "")
ok, msg = m.run_helper(["passwd", "sam"], "newpassword\n", runner=fake_run)
check("helper goes through pkexec", ok and calls[0][0][:2] == ["pkexec", "/usr/sbin/aouateos-users"])
check("password goes on stdin, not the command line", "newpassword" not in " ".join(calls[0][0]) and calls[0][1] == "newpassword\n")
cancel = lambda argv, **k: subprocess.CompletedProcess(argv, 126, "", "")
check("cancelled prompt is reported", m.run_helper(["list"], runner=cancel)[0] is False)
check("about has rows", len(m.about_info()) == 8 and m.about_info()[0][0] == "Version")

# Build the window with stand-ins: catches NameError/TypeError in the layout code.
m.SettingsWindow.selected_user = lambda self: None   # nothing selected, as on a fresh window
try:
    w = m.SettingsWindow()
    w.refresh_users()
    w.sync_user_buttons()
except Exception as e:  # noqa: BLE001
    fails.append("window build: %r" % e)

if fails:
    print("FAIL: " + "; ".join(fails)); sys.exit(1)
print("settings app: ok")

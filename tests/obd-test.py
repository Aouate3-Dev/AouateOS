#!/usr/bin/env python3
"""aouateos-obd scanner logic against a stub python-OBD (no car needed)."""
import importlib.util, io, os, sys, types, contextlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
fails = 0
def check(ok, msg):
    global fails
    if not ok:
        fails += 1; print("FAIL:", msg)

class Resp:
    def __init__(self, v): self.value = v
    def is_null(self): return self.value is None
class Cmd:
    def __init__(self, name): self.name = name
class Status:
    MIL = True; DTC_count = 2
    MISFIRE_MONITORING = types.SimpleNamespace(available=True, complete=True)
    CATALYST_MONITORING = types.SimpleNamespace(available=True, complete=False)
class Conn:
    sent = []
    def __init__(self, port, baudrate=None, fast=False, timeout=30): self.port = port
    def is_connected(self): return True
    def status(self): return "Car Connected"
    def protocol_name(self): return "ISO 15765-4 (CAN 11/500)"
    @property
    def supported_commands(self): return [stub.commands.RPM, stub.commands.SPEED]
    def supports(self, c): return c.name in ("RPM", "SPEED")
    def query(self, c):
        Conn.sent.append(c.name)
        return Resp({"GET_DTC": [("P0301", "Cylinder 1 Misfire Detected"), ("P0420", None)],
                     "GET_CURRENT_DTC": [], "STATUS": Status(), "RPM": 850, "SPEED": 0}.get(c.name))
    def close(self): pass

stub = types.ModuleType("obd")
stub.commands = types.SimpleNamespace(**{n: Cmd(n) for n in ("GET_DTC", "GET_CURRENT_DTC", "CLEAR_DTC", "FREEZE_DTC", "STATUS", "RPM", "SPEED")})
stub.OBD = Conn
stub.scan_serial = lambda: ["/dev/ttyUSB0"]
stub.logger = types.SimpleNamespace(setLevel=lambda x: None)
sys.modules["obd"] = stub

spec = importlib.util.spec_from_file_location("scan", os.path.join(ROOT, "packaging/aouateos-desktop/usr/lib/aouateos/obd-scan.py"))
scan = importlib.util.module_from_spec(spec); spec.loader.exec_module(scan)

def run(*a):
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        try: rc = scan.main(list(a))
        except SystemExit as e: rc = e.code
    return rc, buf.getvalue()

rc, out = run("dtc")
check(rc == 0 and "P0301  Cylinder 1 Misfire Detected" in out and "P0420" in out and "no description" in out, "dtc output: %r" % out)
rc, out = run("ready")
check("Check-engine light: ON" in out and "Misfire" in out and "complete" in out and "NOT complete" in out and "Catalyst" in out, "ready output: %r" % out)
rc, out = run("info")
check("ISO 15765-4" in out and "RPM" in out, "info output: %r" % out)
Conn.sent.clear(); rc, out = run("clear")  # no --yes: stdin is not a terminal answer
check("CLEAR_DTC" not in Conn.sent, "clear must not send without confirmation")
Conn.sent.clear(); rc, out = run("clear", "--yes")
check("CLEAR_DTC" in Conn.sent, "clear --yes sends the command")
rc, out = run("live", "rpm", "speed", "bogus", "--seconds", "0.01", "--interval", "0.001")
check("RPM=850" in out and "SPEED=0" in out and "Unknown reading: bogus" in out, "live output: %r" % out)
rc, out = run("ports")
check("/dev/ttyUSB0" in out, "ports output")
print("obd checks ok" if not fails else "obd checks FAILED"); sys.exit(1 if fails else 0)

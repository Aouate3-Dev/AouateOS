#!/usr/bin/env python3
"""AouateOS universal OBD2 scanner (any car with an OBD2 port: 1996+ US, 2001+ EU gasoline).

Works with ELM327 adapters (USB, Bluetooth, Wi-Fi) through python-OBD.
Generic OBD2 only: engine and emissions data. For BMW or Toyota body, chassis and
module coding use the Automotive toolkit's E-Sys, INPA/NCS Expert or Techstream notes.
"""
import argparse
import csv
import sys
import time

try:
    import obd
except ImportError:  # unit tests provide a stub
    obd = None

LIVE_DEFAULT = ["RPM", "SPEED", "COOLANT_TEMP", "ENGINE_LOAD", "THROTTLE_POS", "INTAKE_TEMP", "MAF",
                "FUEL_LEVEL", "SHORT_FUEL_TRIM_1", "LONG_FUEL_TRIM_1", "CONTROL_MODULE_VOLTAGE"]


def say(msg=""):
    print(msg, flush=True)


def connect(port, baud=None):
    if obd is None:
        say("python-OBD isn't installed. Run: sudo aouateos-tools install automotive")
        sys.exit(1)
    try:
        obd.logger.setLevel(50)  # keep python-OBD's own chatter off the screen
    except AttributeError:
        pass
    if port in (None, "", "auto"):
        ports = obd.scan_serial()
        if not ports:
            say("No OBD adapter found. Plug it in (USB), pair it (Bluetooth: bind it with rfcomm and pass --port /dev/rfcomm0),")
            say("or for a Wi-Fi adapter use: --port socket://192.168.0.10:35000")
            sys.exit(1)
        port = ports[0]
        say("Using adapter on %s" % port)
    conn = obd.OBD(port, baudrate=int(baud) if baud else None, fast=False, timeout=30)
    if not conn.is_connected():
        say("Connected to the adapter, but not to the car (%s). Ignition on (engine can be off)? Adapter firmly in the port?" % conn.status())
        sys.exit(1)
    return conn


def val(resp):
    if resp is None or resp.is_null():
        return None
    return resp.value


def cmd_ports(args):
    ports = obd.scan_serial() if obd else []
    for p in ports:
        say(p)
    if not ports:
        say("No serial adapters found.")
    return 0 if ports else 1


def cmd_info(args):
    conn = connect(args.port, args.baud)
    say("Protocol:   %s" % conn.protocol_name())
    say("Adapter:    %s" % conn.status())
    for name in ("ELM_VERSION", "ELM_VOLTAGE"):
        c = getattr(obd.commands, name, None)
        if c:
            say("%-11s %s" % (name.replace("ELM_", "").title() + ":", val(conn.query(c))))
    vin = getattr(obd.commands, "VIN", None)
    if vin is not None and conn.supports(vin):
        say("VIN:        %s" % val(conn.query(vin)))
    sup = sorted(c.name for c in conn.supported_commands)
    say("Supported:  %d readings (%s)" % (len(sup), ", ".join(sup[:12]) + (" ..." if len(sup) > 12 else "")))
    conn.close()
    return 0


def print_dtcs(title, resp):
    say(title)
    v = val(resp)
    if not v:
        say("  none")
        return 0
    for code, desc in v:
        say("  %s  %s" % (code, desc or "(no description in the generic list; look it up for your make)"))
    return len(v)


def cmd_dtc(args):
    conn = connect(args.port, args.baud)
    n = print_dtcs("Stored codes (check-engine light on):", conn.query(obd.commands.GET_DTC))
    cur = getattr(obd.commands, "GET_CURRENT_DTC", None)
    if cur is not None:
        n += print_dtcs("Pending/current-cycle codes:", conn.query(cur))
    conn.close()
    return 0


def cmd_clear(args):
    if not args.yes:
        say("This clears stored codes, freeze-frame data and resets the readiness monitors.")
        say("The fault is NOT fixed by clearing; the light returns if it is still there, and an emissions")
        say("test fails until the monitors have run again (a few drive cycles).")
        try:
            answer = input("Type YES to clear: ").strip()
        except EOFError:
            answer = ""
        if answer != "YES":
            say("Not cleared.")
            return 1
    conn = connect(args.port, args.baud)
    conn.query(obd.commands.CLEAR_DTC)
    say("Clear command sent.")
    conn.close()
    return 0


def cmd_freeze(args):
    conn = connect(args.port, args.baud)
    c = getattr(obd.commands, "FREEZE_DTC", None)
    v = val(conn.query(c)) if c is not None else None
    say("Freeze-frame trigger: %s" % (v if v else "none stored"))
    conn.close()
    return 0


def cmd_ready(args):
    conn = connect(args.port, args.baud)
    st = val(conn.query(obd.commands.STATUS))
    if st is None:
        say("The car did not report monitor status.")
        conn.close()
        return 1
    say("Check-engine light: %s   Codes stored: %s" % ("ON" if getattr(st, "MIL", False) else "off", getattr(st, "DTC_count", "?")))
    for name in ("MISFIRE_MONITORING", "FUEL_SYSTEM_MONITORING", "COMPONENT_MONITORING",
                 "CATALYST_MONITORING", "HEATED_CATALYST_MONITORING", "EVAPORATIVE_SYSTEM_MONITORING",
                 "SECONDARY_AIR_SYSTEM_MONITORING", "OXYGEN_SENSOR_MONITORING", "OXYGEN_SENSOR_HEATER_MONITORING",
                 "EGR_VVT_SYSTEM_MONITORING"):
        t = getattr(st, name, None)
        if t is None or not getattr(t, "available", False):
            continue
        say("  %-34s %s" % (name.replace("_MONITORING", "").replace("_", " ").title(),
                            "complete" if getattr(t, "complete", False) else "NOT complete"))
    conn.close()
    return 0


def live_commands(conn, names):
    cmds = []
    for n in names:
        c = getattr(obd.commands, n.upper(), None)
        if c is None:
            say("Unknown reading: %s" % n)
        elif conn.supports(c):
            cmds.append((n.upper(), c))
        else:
            say("This car doesn't report %s" % n.upper())
    return cmds


def cmd_live(args):
    conn = connect(args.port, args.baud)
    cmds = live_commands(conn, args.pids or LIVE_DEFAULT)
    if not cmds:
        say("Nothing to show.")
        return 1
    out = None
    writer = None
    if args.csv:
        out = open(args.csv, "w", newline="")
        writer = csv.writer(out)
        writer.writerow(["time"] + [n for n, _ in cmds])
    end = time.time() + args.seconds if args.seconds else None
    try:
        while end is None or time.time() < end:
            row = [(n, val(conn.query(c))) for n, c in cmds]
            say("  ".join("%s=%s" % (n, v) for n, v in row))
            if writer:
                writer.writerow([time.strftime("%H:%M:%S")] + [str(v) for _, v in row])
                out.flush()
            time.sleep(args.interval)
    except KeyboardInterrupt:
        pass
    if out:
        out.close()
    conn.close()
    return 0


def main(argv=None):
    p = argparse.ArgumentParser(prog="aouateos-obd", description="Universal OBD2 scanner (ELM327 adapters)")
    p.add_argument("--port", default="auto", help="serial port, rfcomm device or socket://host:port (default: find it)")
    p.add_argument("--baud", help="adapter baud rate if auto-detect fails (often 38400 or 115200)")
    sub = p.add_subparsers(dest="cmd")
    sub.add_parser("ports", help="list adapters").set_defaults(fn=cmd_ports)
    sub.add_parser("info", help="protocol, adapter, VIN, supported readings").set_defaults(fn=cmd_info)
    sub.add_parser("dtc", help="read trouble codes").set_defaults(fn=cmd_dtc)
    c = sub.add_parser("clear", help="clear codes and reset monitors")
    c.add_argument("--yes", action="store_true", help="don't ask")
    c.set_defaults(fn=cmd_clear)
    sub.add_parser("freeze", help="freeze-frame trigger code").set_defaults(fn=cmd_freeze)
    sub.add_parser("ready", help="emissions readiness monitors").set_defaults(fn=cmd_ready)
    lv = sub.add_parser("live", help="live data (Ctrl+C to stop)")
    lv.add_argument("pids", nargs="*", help="readings, e.g. RPM SPEED COOLANT_TEMP (default: a common set)")
    lv.add_argument("--csv", help="also log to this CSV file")
    lv.add_argument("--seconds", type=float, default=0, help="stop after this many seconds")
    lv.add_argument("--interval", type=float, default=0.5)
    lv.set_defaults(fn=cmd_live)
    args = p.parse_args(argv)
    if not args.cmd:
        p.print_help()
        return 2
    return args.fn(args) or 0


if __name__ == "__main__":
    sys.exit(main())

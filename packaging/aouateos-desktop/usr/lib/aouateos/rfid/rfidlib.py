#!/usr/bin/python3
"""RFID / NFC logic for PC/SC readers (the tablet's built-in reader, USB readers).

Everything talks through `tx(apdu: bytes) -> (data: bytes, sw: int)`, so it can be tested with a
pretend card. It reads UIDs, whole MIFARE Classic cards (with the factory-default keys and any
keys you add: it never tries to crack keys), NFC Type 2 tags (NTAG / Ultralight) with their NDEF
content, writes NDEF links and text, and copies card contents onto another card.

Command line (the GUI is `aouateos-rfid gui`):
  rfidlib.py dump [FILE]     read the card on the reader; save it as JSON to FILE (or print it)
  rfidlib.py ndef            print the NDEF content of the tag on the reader"""
import json
import sys

FORMAT = "aouateos-rfid-1"

DEFAULT_KEYS = [
    "FFFFFFFFFFFF", "A0A1A2A3A4A5", "D3F7D3F7D3F7", "000000000000", "B0B1B2B3B4B5",
    "4D3A99C351DD", "1A982C7E459A", "AABBCCDDEEFF", "714C5C886E97", "587EE5F9350F",
    "A0478CC39091", "533CB6C723F6", "8FD0A4F256E9", "484558414354", "010203040506",
]

# PC/SC part 3 "card name" codes found in the ATR of contactless storage cards.
KINDS = {
    0x0001: ("classic1k", "MIFARE Classic 1K", "classic"),
    0x0002: ("classic4k", "MIFARE Classic 4K", "classic"),
    0x0026: ("classicmini", "MIFARE Mini", "classic"),
    0x0003: ("ultralight", "MIFARE Ultralight / NTAG", "t2"),
    0x003A: ("ultralightc", "MIFARE Ultralight C", "t2"),
    0xF004: ("topaz", "Topaz / Jewel", "other"),
    0xF011: ("felica212", "FeliCa 212K", "other"),
    0xF012: ("felica424", "FeliCa 424K", "other"),
}
CLASSIC_BLOCKS = {"classic1k": 64, "classic4k": 256, "classicmini": 20}
URI_PREFIXES = ["", "http://www.", "https://www.", "http://", "https://", "tel:", "mailto:",
                "ftp://anonymous:anonymous@", "ftp://ftp.", "ftps://", "sftp://", "smb://", "nfs://",
                "ftp://", "dav://", "news:", "telnet://", "imap:", "rtsp://", "urn:", "pop:", "sip:",
                "sips:", "tftp:", "btspp://", "btl2cap://", "btgoep://", "tcpobex://", "irdaobex://",
                "file://", "urn:epc:id:", "urn:epc:tag:", "urn:epc:pat:", "urn:epc:raw:", "urn:epc:", "urn:nfc:"]


class RfidError(Exception):
    pass


# ---------------------------------------------------------------- the card and its kind
def kind_from_atr(atr):
    atr = bytes(atr)
    i = atr.find(bytes.fromhex("A000000306"))
    if i >= 0 and len(atr) >= i + 8:
        code = (atr[i + 6] << 8) | atr[i + 7]
        if code in KINDS:
            return KINDS[code]
    return ("unknown", "Unknown card", "other")


def get_uid(tx):
    data, sw = tx(bytes.fromhex("FFCA000000"))
    if sw != 0x9000 or not data:
        raise RfidError("Could not read the card's number.")
    return data.hex().upper()


# ---------------------------------------------------------------- MIFARE Classic layout
def sector_count(nblocks):
    return nblocks // 4 if nblocks <= 128 else 32 + (nblocks - 128) // 16


def sector_blocks(s):
    first = s * 4 if s < 32 else 128 + (s - 32) * 16
    return list(range(first, first + (4 if s < 32 else 16)))


def trailer_block(s):
    return sector_blocks(s)[-1]


def sector_of(block):
    return block // 4 if block < 128 else 32 + (block - 128) // 16


def _ok(data_sw, what):
    data, sw = data_sw
    if sw != 0x9000:
        raise RfidError(f"{what} failed (status {sw:04X}).")
    return data


def classic_auth(tx, block, key_hex, key_type):
    """key_type 'A' or 'B'. Returns True when the card accepts the key for this block's sector."""
    try:
        _, sw = tx(bytes.fromhex("FF82000006") + bytes.fromhex(key_hex))
        if sw != 0x9000:
            return False
        _, sw = tx(bytes([0xFF, 0x86, 0x00, 0x00, 0x05, 0x01, 0x00, block, 0x60 if key_type == "A" else 0x61, 0x00]))
        return sw == 0x9000
    except RfidError:
        return False


def read_block(tx, block):
    return _ok(tx(bytes([0xFF, 0xB0, 0x00, block & 0xFF, 0x10])), f"Reading block {block}")


def write_block(tx, block, data):
    if len(data) != 16:
        raise RfidError("A block is 16 bytes.")
    _ok(tx(bytes([0xFF, 0xD6, 0x00, block & 0xFF, 0x10]) + bytes(data)), f"Writing block {block}")


def read_classic(tx, nblocks, extra_keys=(), progress=None):
    """Read every sector we have a key for. Returns blocks (bytes or None) and the keys that worked."""
    keys_to_try = [k.upper() for k in extra_keys] + DEFAULT_KEYS
    blocks = [None] * nblocks
    found = {}
    last_good = []
    for s in range(sector_count(nblocks)):
        if progress:
            progress(s, sector_count(nblocks))
        tb = trailer_block(s)
        got = {"A": None, "B": None}
        order = last_good + [k for k in keys_to_try if k not in last_good]
        for key in order:
            for t in ("A", "B"):
                if got[t] is None and classic_auth(tx, tb, key, t):
                    got[t] = key
                    if key not in last_good:
                        last_good.insert(0, key)
            if got["A"] and got["B"]:
                break
        found[str(s)] = got
        use = got["A"] and ("A", got["A"]) or got["B"] and ("B", got["B"])
        if not use:
            continue
        classic_auth(tx, tb, use[1], use[0])
        for b in sector_blocks(s):
            try:
                blocks[b] = read_block(tx, b)
            except RfidError:
                classic_auth(tx, tb, use[1], use[0])
        t = blocks[tb]
        if t:                                            # the card hides the keys: put back the ones we know
            t = bytearray(t)
            if got["A"]:
                t[0:6] = bytes.fromhex(got["A"])
            if got["B"]:
                t[10:16] = bytes.fromhex(got["B"])
            blocks[tb] = bytes(t)
    return blocks, found


def trailer_complete(dump, s):
    k = dump["keys"].get(str(s), {})
    return bool(k.get("A") and k.get("B"))


def plan_classic_write(dump, include_trailers=False, include_block0=False):
    """Blocks to write when copying this dump: data blocks only, unless asked otherwise."""
    plan = []
    for b, hx in enumerate(dump["blocks"]):
        if hx is None:
            continue
        s = sector_of(b)
        if b == 0 and not include_block0:
            continue
        if b == trailer_block(s):
            if not include_trailers or not trailer_complete(dump, s):
                continue
        plan.append(b)
    return plan


def write_classic(tx, dump, plan, progress=None):
    """Write the planned blocks to the card now on the reader. Returns [(block, None|error text)]."""
    results = []
    by_sector = {}
    for b in plan:
        by_sector.setdefault(sector_of(b), []).append(b)
    for n, s in enumerate(sorted(by_sector)):
        if progress:
            progress(n, len(by_sector))
        tb = trailer_block(s)
        src = dump["keys"].get(str(s), {})
        candidates = [k for k in DEFAULT_KEYS] + [k for k in (src.get("A"), src.get("B")) if k]
        key = None
        for k in candidates:
            for t in ("A", "B"):
                if classic_auth(tx, tb, k, t):
                    key = (k, t)
                    break
            if key:
                break
        if not key:
            results += [(b, "The new card uses a key we don't know for this sector.") for b in by_sector[s]]
            continue
        ordered = sorted(by_sector[s], key=lambda b: b == tb)     # the sector's keys last
        for b in ordered:
            try:
                classic_auth(tx, tb, key[0], key[1])
                write_block(tx, b, bytes.fromhex(dump["blocks"][b]))
                results.append((b, None))
            except RfidError as e:
                results.append((b, str(e)))
    return results


# ---------------------------------------------------------------- NFC Type 2 tags (NTAG / Ultralight)
def read_pages(tx, first, count):
    out = b""
    p = first
    while p < first + count:
        out += _ok(tx(bytes([0xFF, 0xB0, 0x00, p, 0x10])), f"Reading page {p}")
        p += 4
    return out[: count * 4]


def t2_layout(cc):
    """(user page count, config page count) from the capability container bytes, or None if not NDEF-formatted."""
    if len(cc) < 4 or cc[0] != 0xE1:
        return None
    user = cc[2] * 2
    extra = 5 if cc[2] in (0x12, 0x3E, 0x6D) else 0        # NTAG213/215/216 configuration pages
    return user, extra


def read_t2(tx):
    head = read_pages(tx, 0, 4)
    lay = t2_layout(head[12:16])
    if lay is None:
        pages = [head[i:i + 4] for i in range(0, 16, 4)]
        return [p.hex().upper() for p in pages], None
    total = 4 + lay[0] + lay[1]
    data = head
    try:
        data += read_pages(tx, 4, total - 4)
    except RfidError:
        pass
    pages = [data[i:i + 4].hex().upper() for i in range(0, len(data) - len(data) % 4, 4)]
    return pages, lay


def ndef_tlv_bytes(pages):
    """The bytes after the capability container: user pages 4.."""
    return b"".join(bytes.fromhex(p) for p in pages[4:])


def parse_tlv(data):
    """The NDEF message inside the TLV area (or None)."""
    i = 0
    while i < len(data):
        t = data[i]
        if t == 0x00:
            i += 1
            continue
        if t == 0xFE or i + 1 >= len(data):
            return None
        ln = data[i + 1]
        j = i + 2
        if ln == 0xFF:
            if j + 2 > len(data):
                return None
            ln = (data[j] << 8) | data[j + 1]
            j += 2
        if t == 0x03:
            return data[j:j + ln]
        i = j + ln
    return None


def parse_ndef(msg):
    recs, i = [], 0
    while msg and i < len(msg):
        h = msg[i]
        sr, il, tnf = bool(h & 0x10), bool(h & 0x08), h & 0x07
        tl = msg[i + 1]
        i += 2
        if sr:
            pl = msg[i]
            i += 1
        else:
            pl = int.from_bytes(msg[i:i + 4], "big")
            i += 4
        idl = 0
        if il:
            idl = msg[i]
            i += 1
        typ = msg[i:i + tl]
        i += tl + idl
        payload = msg[i:i + pl]
        i += pl
        recs.append({"tnf": tnf, "type": typ, "payload": payload})
        if h & 0x40:
            break
    return recs


def describe_record(r):
    t, p = r["type"], r["payload"]
    if r["tnf"] == 1 and t == b"U" and p:
        pre = URI_PREFIXES[p[0]] if p[0] < len(URI_PREFIXES) else ""
        return "Link: " + pre + p[1:].decode("utf-8", "replace")
    if r["tnf"] == 1 and t == b"T" and p:
        ll = p[0] & 0x3F
        enc = "utf-16" if p[0] & 0x80 else "utf-8"
        return f"Text ({p[1:1 + ll].decode('ascii', 'replace')}): " + p[1 + ll:].decode(enc, "replace")
    if r["tnf"] == 2:
        return f"{t.decode('ascii', 'replace')}: " + (p.decode("utf-8", "replace") if all(32 <= c < 127 or c in (9, 10, 13) for c in p) else p.hex().upper())
    return f"Record type {t.decode('ascii', 'replace') or r['tnf']}: {p.hex().upper()}"


def ndef_record(typ, payload, first=True, last=True, tnf=1):
    h = tnf | (0x80 if first else 0) | (0x40 if last else 0)
    sr = len(payload) < 256
    if sr:
        h |= 0x10
    out = bytes([h, len(typ)])
    out += bytes([len(payload)]) if sr else len(payload).to_bytes(4, "big")
    return out + typ + payload


def ndef_uri(url, first=True, last=True):
    code = 0
    for n in (2, 4, 1, 3, 5, 6):                      # longest useful prefixes first
        pre = URI_PREFIXES[n]
        if url.startswith(pre):
            code = n
            break
    return ndef_record(b"U", bytes([code]) + url[len(URI_PREFIXES[code]):].encode("utf-8"), first, last)


def ndef_text(text, lang="en", first=True, last=True):
    lang_b = lang.encode("ascii")[:63]
    return ndef_record(b"T", bytes([len(lang_b)]) + lang_b + text.encode("utf-8"), first, last)


def tlv_wrap(msg):
    n = len(msg)
    return (bytes([0x03, n]) if n < 255 else bytes([0x03, 0xFF]) + n.to_bytes(2, "big")) + msg + b"\xFE"


def write_ndef(tx, tlv):
    """Put an NDEF TLV on the NTAG/Ultralight now on the reader."""
    head = read_pages(tx, 0, 4)
    lay = t2_layout(head[12:16])
    if lay is None:
        raise RfidError("This tag isn't formatted for NFC (no NDEF area), so it can't be written as a link or text.")
    cap = lay[0] * 4
    if len(tlv) > cap:
        raise RfidError(f"Too long: this tag holds {cap} bytes, this needs {len(tlv)}.")
    padded = tlv + b"\x00" * (-len(tlv) % 4)
    for i in range(0, len(padded), 4):
        _ok(tx(bytes([0xFF, 0xD6, 0x00, 4 + i // 4, 0x04]) + padded[i:i + 4]), f"Writing page {4 + i // 4}")


def write_t2_pages(tx, dump):
    """Copy user pages of a saved NTAG/Ultralight dump onto the tag on the reader (never the lock or config pages)."""
    pages = dump["pages"]
    lay = t2_layout(bytes.fromhex(pages[3])) if len(pages) > 3 else None
    if lay is None:
        raise RfidError("The saved tag has no NDEF area, so there is nothing safe to copy.")
    n = 0
    for p in range(4, 4 + lay[0]):
        if p >= len(pages):
            break
        _ok(tx(bytes([0xFF, 0xD6, 0x00, p, 0x04]) + bytes.fromhex(pages[p])), f"Writing page {p}")
        n += 1
    return n


# ---------------------------------------------------------------- dumps
def new_dump(kind, uid, atr):
    return {"format": FORMAT, "kind": kind, "uid": uid, "atr": bytes(atr).hex().upper()}


def read_card(tx, atr, extra_keys=(), progress=None):
    kind, label, family = kind_from_atr(atr)
    d = new_dump(kind, get_uid(tx), atr)
    d["label"] = label
    if family == "classic":
        blocks, keys = read_classic(tx, CLASSIC_BLOCKS[kind], extra_keys, progress)
        d["blocks"] = [b.hex().upper() if b else None for b in blocks]
        d["keys"] = keys
    elif family == "t2":
        pages, lay = read_t2(tx)
        d["pages"] = pages
        d["ndef"] = lay is not None
    return d


def export_mfd(dump):
    return b"".join(bytes.fromhex(b) if b else b"\x00" * 16 for b in dump["blocks"])


def summarize(dump):
    """A readable report of a dump."""
    out = [f"{dump.get('label', dump['kind'])}   number {dump['uid']}"]
    if "blocks" in dump:
        blocks, keys = dump["blocks"], dump["keys"]
        unread = [s for s in range(sector_count(len(blocks))) if blocks[trailer_block(s)] is None]
        for s in range(sector_count(len(blocks))):
            k = keys.get(str(s), {})
            out.append(f"-- sector {s}   key A {k.get('A') or '?'}   key B {k.get('B') or '?'}")
            for b in sector_blocks(s):
                out.append(f"{b:3}  " + (" ".join(blocks[b][i:i + 2] for i in range(0, 32, 2)) if blocks[b] else "(locked: no key known)"))
        if unread:
            out.append(f"\n{len(unread)} sector(s) use keys that aren't the common ones. Add the key in the window to read them.")
    elif "pages" in dump:
        for i, p in enumerate(dump["pages"]):
            out.append(f"{i:3}  {p}")
        if dump.get("ndef"):
            msg = parse_tlv(ndef_tlv_bytes(dump["pages"]))
            if msg:
                out.append("\nNFC content:")
                out += ["  " + describe_record(r) for r in parse_ndef(msg)]
            else:
                out.append("\nNFC content: empty")
    return "\n".join(out)


def save_dump(dump, path):
    with open(path, "w") as fh:
        json.dump(dump, fh, indent=1)


def load_dump(path):
    with open(path) as fh:
        d = json.load(fh)
    if d.get("format") != FORMAT or "kind" not in d or "uid" not in d:
        raise RfidError("That isn't a card file saved by this tool.")
    return d


# ---------------------------------------------------------------- the real reader (pyscard)
class PCSC:
    def __init__(self, index=0):
        try:
            from smartcard.System import readers
        except ImportError as e:
            raise RfidError("Card reader tools aren't installed. Run: sudo aouateos-tools install tablet") from e
        rs = readers()
        if not rs:
            raise RfidError("No card reader found.")
        self.reader = rs[min(index, len(rs) - 1)]
        self.conn = None

    def name(self):
        return str(self.reader)

    def connect(self):
        from smartcard.Exceptions import CardConnectionException, NoCardException
        self.conn = self.reader.createConnection()
        try:
            self.conn.connect()
        except (NoCardException, CardConnectionException) as e:
            self.conn = None
            raise RfidError("No card on the reader.") from e
        return bytes(self.conn.getATR())

    def tx(self, apdu):
        from smartcard.Exceptions import CardConnectionException
        try:
            data, sw1, sw2 = self.conn.transmit(list(apdu))
        except CardConnectionException as e:
            raise RfidError("Lost the card. Hold it steady on the reader.") from e
        return bytes(data), (sw1 << 8) | sw2

    def close(self):
        try:
            if self.conn:
                self.conn.disconnect()
        except Exception:
            pass
        self.conn = None


def main(argv):
    cmd = argv[1] if len(argv) > 1 else ""
    if cmd not in ("dump", "ndef"):
        print(__doc__)
        return 2
    try:
        r = PCSC()
        atr = r.connect()
        d = read_card(r.tx, atr)
        r.close()
    except RfidError as e:
        print(str(e), file=sys.stderr)
        return 1
    if cmd == "ndef":
        if "pages" not in d:
            print("This card has no NFC tag content (NDEF).", file=sys.stderr)
            return 1
        msg = parse_tlv(ndef_tlv_bytes(d["pages"]))
        print("\n".join(describe_record(x) for x in parse_ndef(msg)) if msg else "empty")
        return 0
    if len(argv) > 2:
        save_dump(d, argv[2])
        print(f"Saved {argv[2]}")
    else:
        print(summarize(d))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

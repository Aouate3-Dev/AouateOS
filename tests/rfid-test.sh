#!/bin/bash
# RFID logic (rfidlib.py) against pretend MIFARE Classic and NTAG cards.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$ROOT/packaging/aouateos-desktop/usr/lib/aouateos/rfid/rfidlib.py" <<'PYEND'
import importlib.machinery, importlib.util, sys, os, tempfile
l = importlib.machinery.SourceFileLoader("rl", sys.argv[1]); m = importlib.util.module_from_spec(importlib.util.spec_from_loader("rl", l)); l.exec_module(m)
fail = 0
def c(ok, name):
    global fail
    print(("  PASS  " if ok else "  FAIL  ") + name)
    fail |= (not ok)

ATR1K = bytes.fromhex("3B8F8001804F0CA0000003060300010000000068")
ATR_NTAG = bytes.fromhex("3B8F8001804F0CA0000003060300030000000068")

class Classic:
    def __init__(self, keysets, nblocks=64, uid="04A23B1C", magic=False):
        self.uid = bytes.fromhex(uid); self.n = nblocks; self.magic = magic
        self.blocks = [bytes([b % 256] * 16) for b in range(nblocks)]
        self.blocks[0] = (self.uid + b"\x00" * 12)[:16]
        self.keys = {}
        for s in range(m.sector_count(nblocks)):
            a, b = keysets.get(s, ("FFFFFFFFFFFF", "FFFFFFFFFFFF"))
            self.keys[s] = (a, b)
            self.blocks[m.trailer_block(s)] = bytes.fromhex(a) + bytes.fromhex("FF078069") + bytes.fromhex(b)
        self.loaded = None; self.authed = None
    def __call__(self, apdu):
        a = bytes(apdu)
        if a[:2] == b"\xFF\xCA": return self.uid, 0x9000
        if a[:2] == b"\xFF\x82": self.loaded = a[5:11].hex().upper(); return b"", 0x9000
        if a[:2] == b"\xFF\x86":
            blk, kt = a[7], a[8]; s = m.sector_of(blk)
            ok = self.loaded == self.keys[s][0 if kt == 0x60 else 1]
            self.authed = s if ok else None
            return b"", (0x9000 if ok else 0x6300)
        if a[:2] == b"\xFF\xB0":
            blk = a[3]
            if self.authed != m.sector_of(blk): return b"", 0x6300
            d = self.blocks[blk]
            if blk == m.trailer_block(m.sector_of(blk)): d = b"\x00" * 6 + d[6:]
            return d, 0x9000
        if a[:2] == b"\xFF\xD6":
            blk = a[3]
            if self.authed != m.sector_of(blk): return b"", 0x6300
            if blk == 0 and not self.magic: return b"", 0x6300
            self.blocks[blk] = a[5:21]
            if blk == m.trailer_block(m.sector_of(blk)):
                self.keys[m.sector_of(blk)] = (a[5:11].hex().upper(), a[15:21].hex().upper()); self.authed = None
            return b"", 0x9000
        return b"", 0x6D00

class NTAG:
    def __init__(self, ndef=True):
        self.pages = [b"\x04\xA2\x3B\x00", b"\x1C\x80\x00\x00", b"\x00\x00\x00\x00", bytes([0xE1 if ndef else 0, 0x10, 0x12, 0x00])] + [b"\x00\x00\x00\x00"] * 41
        self.pages[2] = b"\x00\x00\xFF\xFF"; self.pages[4] = b"\x03\x00\xFE\x00"
    def __call__(self, apdu):
        a = bytes(apdu)
        if a[:2] == b"\xFF\xCA": return b"\x04\xA2\x3B\x1C\x80\x00\x00", 0x9000
        if a[:2] == b"\xFF\xB0":
            p = a[3]
            if p >= len(self.pages): return b"", 0x6300
            return b"".join(self.pages[(p + i) % len(self.pages)] for i in range(4)), 0x9000
        if a[:2] == b"\xFF\xD6":
            p = a[3]
            if p < 4 or p >= len(self.pages): return b"", 0x6300
            self.pages[p] = a[5:9]; return b"", 0x9000
        return b"", 0x6D00

# kinds
c(m.kind_from_atr(ATR1K)[0] == "classic1k" and m.kind_from_atr(ATR_NTAG)[0] == "ultralight" and m.kind_from_atr(b"\x3b\x00")[0] == "unknown", "card kind from the ATR")
# sector layout
c(m.sector_count(64) == 16 and m.sector_count(256) == 40 and m.trailer_block(0) == 3 and m.trailer_block(32) == 143 and m.sector_of(130) == 32, "sector layout (1K and 4K)")
# read a 1K card with default keys, one sector on a custom key
card = Classic({2: ("A1B2C3D4E5F6", "A1B2C3D4E5F6")})
d = m.read_card(card, ATR1K)
c(d["uid"] == "04A23B1C" and d["kind"] == "classic1k" and d["blocks"][4] is not None and d["blocks"][8] is None, "reads default-key sectors, leaves an unknown-key sector alone")
c(d["blocks"][3][:12] == "FFFFFFFFFFFF" and d["keys"]["0"]["A"] == "FFFFFFFFFFFF", "trailer shows the known keys")
d2 = m.read_card(card, ATR1K, extra_keys=["a1b2c3d4e5f6"])
c(d2["blocks"][8] is not None and d2["keys"]["2"]["A"] == "A1B2C3D4E5F6", "an added key opens that sector")
# nothing is written while reading, and no cracking: unknown key stays unknown
c("locked" in m.summarize(d) and "Add the key" in m.summarize(d), "summary tells you about locked sectors")
# copy to a blank card
src = m.read_card(Classic({}, uid="11223344"), ATR1K)
src["blocks"][1] = "AA" * 16
plan = m.plan_classic_write(src)
c(0 not in plan and 3 not in plan and 1 in plan and 4 in plan, "plan skips block 0 and sector keys by default")
dst = Classic({}, uid="99887766")
res = m.write_classic(dst, src, plan)
c(all(e is None for _, e in res) and dst.blocks[1] == bytes.fromhex("AA" * 16) and dst.blocks[0][:4] == bytes.fromhex("99887766"), "data copied, the new card keeps its own number")
c(0 in m.plan_classic_write(src, include_block0=True) and 3 in m.plan_classic_write(src, include_trailers=True), "block 0 and keys only when asked")
res = m.write_classic(dst, src, m.plan_classic_write(src, include_block0=True))
c(any(b == 0 and e for b, e in res), "block 0 on an ordinary card is refused, and reported")
magic = Classic({}, uid="99887766", magic=True)
m.write_classic(magic, src, m.plan_classic_write(src, include_block0=True))
c(magic.blocks[0][:4] == bytes.fromhex("11223344"), "block 0 copies onto a writable-number card")
locked = Classic({1: ("A1B2C3D4E5F6", "A1B2C3D4E5F6")}, uid="99887766")
res = m.write_classic(locked, src, m.plan_classic_write(src))
c(any(e and "key" in e for b, e in res if m.sector_of(b) == 1) and any(e is None for b, e in res if m.sector_of(b) == 2), "a sector with an unknown key is reported, others still copy")
# dump files
t = tempfile.mkdtemp(); p = os.path.join(t, "c.json"); m.save_dump(src, p)
c(m.load_dump(p)["uid"] == "11223344" and len(m.export_mfd(src)) == 1024, "save and open a card file, export a 1K image")
try:
    open(os.path.join(t, "x.json"), "w").write('{"a":1}'); m.load_dump(os.path.join(t, "x.json")); c(False, "bad file refused")
except m.RfidError:
    c(True, "a file that isn't a card file is refused")
# NFC tags
tag = NTAG()
pages, lay = m.read_t2(tag)
c(lay == (36, 5) and len(pages) == 45, "NTAG213 size from the capability container")
m.write_ndef(tag, m.tlv_wrap(m.ndef_uri("https://www.example.com/a?b=1")))
dd = m.read_card(tag, ATR_NTAG)
rec = m.parse_ndef(m.parse_tlv(m.ndef_tlv_bytes(dd["pages"])))
c(len(rec) == 1 and m.describe_record(rec[0]) == "Link: https://www.example.com/a?b=1", "write a link, read it back")
m.write_ndef(tag, m.tlv_wrap(m.ndef_text("Hello ünï", "en")))
rec = m.parse_ndef(m.parse_tlv(m.ndef_tlv_bytes(m.read_card(tag, ATR_NTAG)["pages"])))
c(m.describe_record(rec[0]) == "Text (en): Hello ünï", "write text with accents, read it back")
try:
    m.write_ndef(tag, m.tlv_wrap(m.ndef_text("x" * 300))); c(False, "too long refused")
except m.RfidError as e:
    c("Too long" in str(e), "too much for the tag is refused")
m.write_ndef(tag, b"\x03\x00\xFE")
c("empty" in m.summarize(m.read_card(tag, ATR_NTAG)), "erase leaves an empty tag")
blank = NTAG(ndef=False)
try:
    m.write_ndef(blank, m.tlv_wrap(m.ndef_text("hi"))); c(False, "unformatted refused")
except m.RfidError:
    c(True, "a tag without an NFC area is refused, not overwritten")
c(blank.pages[3][0] == 0, "the capability bytes were left alone")
# copy tag to tag; the lock/config pages are never written
src = NTAG(); m.write_ndef(src, m.tlv_wrap(m.ndef_uri("tel:+15595550100")))
sd = m.read_card(src, ATR_NTAG)
dst = NTAG(); dst.pages[42] = b"\xAA\xAA\xAA\xAA"
n = m.write_t2_pages(dst, sd)
c(n == 36 and dst.pages[4] == src.pages[4] and dst.pages[42] == b"\xAA\xAA\xAA\xAA" and dst.pages[2] == b"\x00\x00\xFF\xFF", "tag copy writes the user pages only")
# long message record (more than 255 bytes) round trip
long = m.ndef_text("y" * 400)
c(m.describe_record(m.parse_ndef(m.parse_tlv(m.tlv_wrap(long)))[0]).endswith("y" * 400), "long records (over 255 bytes) round trip")
sys.exit(fail)
PYEND

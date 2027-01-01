#!/usr/bin/env python3
"""Turn a full-flash backup into a .dc5 file, so its firmware can be installed again.
Usage: backup-to-dc5.py <backup.bin> <reference.dc5> <out.dc5>
The reference (any WITRN file) supplies only the product ID. Byte coding is read from Cipher.swift."""
import datetime, pathlib, re, struct, sys
backup, ref, out = map(pathlib.Path, sys.argv[1:4])
src = (pathlib.Path(__file__).parent.parent / "Sources/PDC005Core/Cipher.swift").read_text()
dec = bytes(int(x, 16) for x in re.findall(r"0x([0-9A-F]{2})", src.split("decodeTable: [UInt8] = [")[1]))
assert len(dec) == 256 and len(set(dec)) == 256
enc = bytes(dec.index(i) for i in range(256))
flash = backup.read_bytes(); assert len(flash) == 65536
app = bytearray(flash[0x2800:0xE800])
assert app[0xC00:0xC04] == b"\xfe\xff\xff\xff", "the backed-up firmware isn't marked valid"
app[0xC00:0xC04] = b"\xff" * 4          # the updater sets this last
end = len(bytes(app).rstrip(b"\xff")); app = app[: (end + 3) // 4 * 4]
guid = ref.read_bytes()[20:36].translate(dec)
d = datetime.date.today(); x = 0
for b in app: x ^= b
head = struct.pack("<7sHBB9s16sIII", b"gzutapp", d.year, d.month, d.day, bytes(9), guid, len(app), x, sum(app) & 0xFFFFFFFF)
with out.open("xb") as f: f.write((head + bytes(app)).translate(enc))
print(f"{out}: {len(app)} bytes, version {app[0x800] >> 4}.{app[0x800] & 15}")

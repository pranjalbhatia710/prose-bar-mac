"""Put the existing app's PNG icon entries in a Windows ICO, unchanged."""
from pathlib import Path
import struct

here = Path(__file__).resolve().parent
source = (here.parent / "mac/Art/Mark.icns").read_bytes()
if source[:4] != b"icns" or struct.unpack_from(">I",source,4)[0] != len(source):
    raise ValueError("Invalid macOS icon")
icons = {}
offset = 8
while offset < len(source):
    size, = struct.unpack_from(">I",source,offset+4)
    if size < 8 or offset+size > len(source):
        raise ValueError("Incomplete icon entry")
    png = source[offset+8:offset+size]
    if png.startswith(b"\x89PNG\r\n\x1a\n") and png[12:16] == b"IHDR":
        w,h,depth,mode = struct.unpack_from(">IIBB",png,16)
        if w == h and 16 <= w <= 256 and depth == 8 and mode == 6:
            icons[w] = png
    offset += size
if not {16,32,128,256}.issubset(icons):
    raise ValueError("Missing small or large Prose mark")
directory = bytearray(struct.pack("<HHH",0,1,len(icons)))
payload = bytearray()
for w,png in sorted(icons.items()):
    directory += struct.pack("<BBBBHHII",w%256,w%256,0,0,1,32,len(png),6+16*len(icons)+len(payload))
    payload += png
(here/"out/Prose.ico").write_bytes(directory+payload)
print("Embedded icon sizes",sorted(icons))

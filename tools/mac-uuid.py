"""mac-uuid.py FROM TO: gives the executable TO the build id (LC_UUID) of FROM; sign TO afterwards.

macOS keeps the app's right to reach the local network by this id and may not notice a new one: a
build made here (23.12) could not reach the phone on the same Wi-Fi, so a call either failed or went
through the VPN with 240 ms instead of 4."""
import struct
import sys


def find(data):
    if struct.unpack_from('<I', data)[0] != 0xFEEDFACF:
        sys.exit('not a 64-bit Mach-O file')
    at = 32
    for _ in range(struct.unpack_from('<I', data, 16)[0]):
        cmd, size = struct.unpack_from('<II', data, at)
        if cmd == 0x1B:
            return at + 8
        at += size
    sys.exit('no LC_UUID')


with open(sys.argv[1], 'rb') as f:
    old = f.read()
with open(sys.argv[2], 'rb') as f:
    new = bytearray(f.read())
a, b = find(old), find(new)
new[b:b + 16] = old[a:a + 16]
with open(sys.argv[2], 'r+b') as f:
    f.write(new)

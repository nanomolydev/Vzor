#!/usr/bin/env python3
"""Adds "load this library" to a Mach-O executable (thin arm64), in the free space after its load
commands: the app then loads VzorNative.framework at start. Does nothing when it is there."""
import struct, sys

LC_LOAD_DYLIB = 0xC
exe, name = sys.argv[1], sys.argv[2].encode()
b = bytearray(open(exe, 'rb').read())
magic, cpu, sub, ftype, ncmds, sizeofcmds, flags, _ = struct.unpack_from('<IiiIIIII', b, 0)
assert magic == 0xFEEDFACF, 'not a thin 64-bit Mach-O'
off, first_section = 32, len(b)
for _ in range(ncmds):
    cmd, size = struct.unpack_from('<II', b, off)
    if cmd == LC_LOAD_DYLIB:
        str_off = struct.unpack_from('<I', b, off + 8)[0]
        if bytes(b[off + str_off:off + size]).split(b'\0')[0] == name:
            print('already loads', name.decode()); sys.exit(0)
    if cmd == 0x19:  # LC_SEGMENT_64: where the first section's bytes begin bounds the free space
        nsects = struct.unpack_from('<I', b, off + 64)[0]
        for i in range(nsects):
            s = off + 72 + i * 80
            soff = struct.unpack_from('<I', b, s + 48)[0]
            if soff: first_section = min(first_section, soff)
    off += size
assert off == 32 + sizeofcmds
body = name + b'\0'
size = (24 + len(body) + 7) // 8 * 8
assert off + size <= first_section, 'no room for another load command'
assert not any(b[off:off + size]), 'the free space is not empty'
# Versions 0: the library says 0.0.0 itself, and dyld wants at least the version asked for.
cmd = struct.pack('<IIIIII', LC_LOAD_DYLIB, size, 24, 2, 0, 0) + body
b[off:off + size] = cmd.ljust(size, b'\0')
struct.pack_into('<II', b, 16, ncmds + 1, sizeofcmds + size)
open(exe, 'wb').write(b)
print('loads', name.decode())

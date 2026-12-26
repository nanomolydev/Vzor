#!/usr/bin/env python3
"""The light APK for TVs: apk-light.py IN.apk OUT.apk (zipalign and sign it afterwards).

Leaves out the voice call's libraries (the app sees it and hides the voice, Voice.available) and
packs the other native libraries, stored as they are in a usual APK: about 19 MB instead of 45.
The manifest then has to let Android unpack them when it installs (extractNativeLibs)."""
import struct, sys, zipfile

DROP = ('libjingle_peerconnection_so.so', 'libvzor_denoise.so')
EXTRACT = 0x010104EA  # android:extractNativeLibs


def unpacking(xml):
    """The binary manifest with extractNativeLibs="true"."""
    m, pos, ids, done = bytearray(xml), 8, (), 0
    while pos < len(m):
        kind, head, size = struct.unpack_from('<HHI', m, pos)
        if kind == 0x0180:  # resource ids of the attribute names
            ids = struct.unpack_from('<%dI' % ((size - head) // 4), m, pos + head)
        elif kind == 0x0102:  # an element's start
            start, step, count = struct.unpack_from('<HHH', m, pos + head + 8)
            for i in range(count):
                a = pos + head + start + i * step
                name = struct.unpack_from('<I', m, a + 4)[0]
                if name < len(ids) and ids[name] == EXTRACT:
                    struct.pack_into('<I', m, a + 16, 0xFFFFFFFF)
                    done += 1
        pos += size
    if done != 1:
        sys.exit('extractNativeLibs is not in the manifest: %d' % done)
    return bytes(m)


src, out = sys.argv[1:]
with zipfile.ZipFile(src) as z, zipfile.ZipFile(out, 'w') as o:
    for i in z.infolist():
        name = i.filename
        if name.endswith(DROP) or (name.startswith('META-INF/') and name.endswith(('.SF', '.RSA', '.MF'))):
            continue
        data = z.read(i)
        if name == 'AndroidManifest.xml':
            data = unpacking(data)
        kind = zipfile.ZIP_DEFLATED if name.startswith('lib/') else i.compress_type
        o.writestr(zipfile.ZipInfo(name, (1981, 1, 1, 1, 1, 2)), data, kind, 9)

#!/usr/bin/env python3
"""Vzor's site relay: an HTTP CONNECT proxy for the film site only.

The site turns Russian addresses away (Cloudflare answers 403), while the video players turn away
American ones. So the app sends only the site's own pages through here (a server outside Russia)
and the video straight from the user. The connection is a tunnel: TLS stays between the app and the
site, this sees only the host name. Any host not on the list is refused, so it is no open proxy.
"""
import asyncio
import os
import re
import ssl
import time

PORT = int(os.environ.get('PORT', '8119'))
# The same over TLS: in Russia a plain CONNECT naming the site is cut off on the way (19.12), so the
# app talks to this one; the certificate is our own, the app pins it.
TLS_PORT = int(os.environ.get('TLS_PORT', '8120'))
CERT = os.environ.get('CERT', '/opt/vzor-relay/cert.pem')
KEY = os.environ.get('KEY', '/opt/vzor-relay/key.pem')
# The site, Cloudflare's check on it, and Supabase (Vzor's accounts, reports and watch parties).
ALLOWED = re.compile(r'^([a-z0-9-]+\.)*(kinogo-films\.vip|challenges\.cloudflare\.com|supabase\.co)$')
IDLE = 300  # seconds a quiet tunnel is kept

stats = {'ok': 0, 'refused': 0, 'failed': 0}


async def pipe(r, w):
    try:
        while True:
            data = await asyncio.wait_for(r.read(65536), IDLE)
            if not data:
                break
            w.write(data)
            await w.drain()
    except Exception:
        pass
    finally:
        try:
            w.close()
        except Exception:
            pass


async def handle(cr, cw):
    try:
        head = await asyncio.wait_for(cr.readuntil(b'\r\n\r\n'), 15)
        line = head.split(b'\r\n', 1)[0].decode('latin-1')
        m = re.match(r'^CONNECT ([^\s:]+):(\d+) HTTP/1\.[01]$', line)
        host = m.group(1).lower() if m else ''
        if not m or m.group(2) != '443' or not ALLOWED.match(host):
            stats['refused'] += 1
            cw.write(b'HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
            await cw.drain()
            cw.close()
            return
        try:
            sr, sw = await asyncio.wait_for(asyncio.open_connection(host, 443), 15)
        except Exception:
            stats['failed'] += 1
            cw.write(b'HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
            await cw.drain()
            cw.close()
            return
        stats['ok'] += 1
        cw.write(b'HTTP/1.1 200 Connection established\r\n\r\n')
        await cw.drain()
        await asyncio.gather(pipe(cr, sw), pipe(sr, cw))
    except Exception:
        try:
            cw.close()
        except Exception:
            pass


async def report():
    while True:
        await asyncio.sleep(3600)
        print(time.strftime('%Y-%m-%d %H:%M'), stats, flush=True)


async def main():
    servers = [await asyncio.start_server(handle, '0.0.0.0', PORT, limit=65536)]
    if os.path.exists(CERT):
        ctx = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH)
        ctx.load_cert_chain(CERT, KEY)
        servers.append(await asyncio.start_server(handle, '0.0.0.0', TLS_PORT, ssl=ctx, limit=65536))
    print('relay on', PORT, 'tls', TLS_PORT if len(servers) > 1 else 'off', flush=True)
    asyncio.ensure_future(report())
    await asyncio.gather(*(s.serve_forever() for s in servers))


asyncio.run(main())

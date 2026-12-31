#!/usr/bin/env python3
"""Vzor's relay: a CONNECT tunnel, over TLS, to the film site and Vzor's Supabase only.

In Russia the site's name is cut off on the way (and so is Supabase's), while the video players
are not and turn foreign addresses away besides. So the app sends only those hosts through here
(a server outside Russia) and the video straight from the user.

What this server sees and can do, by design:
- The tunnel carries the app's own TLS to the site: this sees the host name and the amount of
  data, never the pages or what is typed (a broken-into server can't read them either: the app
  checks the site's real certificate inside the tunnel).
- Only the hosts below on port 443, only with the app's key in the CONNECT; anything else is
  closed at once, so it is no open proxy for others.
- Limits per address and in all, timeouts for each step: a flood or a slow client can't take the
  server's memory or file handles.
- Nothing is logged but hourly counters.

It also hands out passes for room voice's TURN server (coturn on this server, tools/turn): `GET /turn`
with the app's key gives a username and password good for a day, made from TURN_SECRET (coturn's
use-auth-secret), so no lasting password is in the app or its code.
"""
import asyncio
import asyncio.sslproto
import base64
import collections
import hashlib
import hmac
import json
import os
import re
import ssl
import time

TLS_PORT = int(os.environ.get('TLS_PORT', '8120'))
CREDS = os.environ.get('CREDENTIALS_DIRECTORY', '/opt/vzor-relay')
CERT = os.path.join(CREDS, 'cert.pem')
KEY = os.path.join(CREDS, 'key.pem')
# The app's key: not a secret from someone who takes the app apart, but scanners and strangers
# who find the port get nothing.
TOKEN = os.environ.get('TOKEN', '')
TURN_SECRET = os.environ.get('TURN_SECRET', '')
TURN_TTL = 24 * 3600
ALLOWED = re.compile(r'^(([a-z0-9-]+\.)*kinogo-films\.vip|challenges\.cloudflare\.com|fpzaiysqbblkdtryqzle\.supabase\.co)$')
# Emil's own devices only: a second key, in no code or build, also opens the KINOGO player's hosts
# (its links work only from the address that took the page, so page and video both come this way).
OWN_TOKEN = os.environ.get('OWN_TOKEN', '')
OWN_ALLOWED = re.compile(r'^([a-z0-9-]+\.)*kinoton\.cc$')
IDLE = 120  # seconds a quiet tunnel is kept
# Tunnels at once from one address. With 48 a single device was refused while opening its home page
# (28.12), and an operator may put many people behind one address.
PER_IP = 2000
TOTAL = 3000  # tunnels at once in all

stats = collections.Counter()
open_by_ip = collections.Counter()
open_total = 0
peak = collections.Counter()  # the most at once, in the hour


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


def refuse(cw, why):
    stats[why] += 1
    try:
        cw.transport.abort()
    except Exception:
        pass


async def handle(cr, cw):
    global open_total
    ip = (cw.get_extra_info('peername') or ('?',))[0]
    if open_by_ip[ip] >= PER_IP or open_total >= TOTAL:
        return refuse(cw, 'busy')
    open_by_ip[ip] += 1
    open_total += 1
    peak['one'] = max(peak['one'], open_by_ip[ip])
    peak['all'] = max(peak['all'], open_total)
    try:
        try:
            head = await asyncio.wait_for(cr.readuntil(b'\r\n\r\n'), 10)
        except Exception:
            return refuse(cw, 'bad')
        lines = head.decode('latin-1').split('\r\n')
        key = next((l.split(':', 1)[1].strip() for l in lines[1:] if l.lower().startswith('x-vzor:')), '')
        if lines[0].lower() == 'get /turn http/1.1':
            if not TOKEN or key != TOKEN or not TURN_SECRET:
                return refuse(cw, 'bad')
            stats['turn'] += 1
            user = '%d:vzor' % (int(time.time()) + TURN_TTL)
            password = base64.b64encode(hmac.new(TURN_SECRET.encode(), user.encode(), hashlib.sha1).digest()).decode()
            body = json.dumps({'username': user, 'credential': password, 'ttl': TURN_TTL}).encode()
            cw.write(b'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n' % len(body) + body)
            await cw.drain()
            cw.close()
            return
        m = re.match(r'^connect ([a-z0-9.-]+):443 http/1\.1$', lines[0].lower())
        own = bool(OWN_TOKEN) and hmac.compare_digest(key.encode(), OWN_TOKEN.encode())
        if not own and (not TOKEN or key != TOKEN) or not m:
            return refuse(cw, 'bad')
        host = m.group(1)
        if not ALLOWED.match(host) and not (own and OWN_ALLOWED.match(host)):
            return refuse(cw, 'host')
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
    finally:
        open_by_ip[ip] -= 1
        if open_by_ip[ip] <= 0:
            del open_by_ip[ip]
        open_total -= 1


async def report():
    while True:
        await asyncio.sleep(3600)
        print(time.strftime('%Y-%m-%d %H:%M'), dict(stats), 'open', open_total, 'addresses', len(open_by_ip), 'peak', dict(peak), flush=True)
        stats.clear()
        peak.clear()


async def main():
    # Each tunnel holds a read buffer of this size, 256 KB by default: 3000 tunnels would need 1 GB.
    asyncio.sslproto.SSLProtocol.max_size = 32 * 1024
    ctx = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(CERT, KEY)
    server = await asyncio.start_server(handle, '0.0.0.0', TLS_PORT, ssl=ctx, limit=16384,
                                        ssl_handshake_timeout=10, backlog=512)
    print('relay on', TLS_PORT, 'key', 'set' if TOKEN else 'MISSING (all refused)', flush=True)
    asyncio.ensure_future(report())
    await server.serve_forever()


asyncio.run(main())

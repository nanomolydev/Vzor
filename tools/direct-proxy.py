"""A proxy on 127.0.0.1:18899 whose connections go by Wi-Fi (en0), past the VPN: its upload is ten
times slower. Use: https_proxy=http://127.0.0.1:18899 gh release upload ..."""
import asyncio, json, socket, sys
IP_BOUND_IF = 25
IFX = socket.if_nametoindex('en0')

async def doh(host):
    # The VPN's DNS answers with made-up addresses (240.0.0.x): asked past it.
    p = await asyncio.create_subprocess_exec('/usr/bin/curl', '-s', '-m', '8', '--interface', 'en0', '-H', 'accept: application/dns-json',
        'https://1.1.1.1/dns-query?type=A&name=' + host, stdout=-1)
    return [x['data'] for x in json.loads((await p.communicate())[0]).get('Answer', []) if x['type'] == 1][0]

async def pipe(r, w):
    try:
        while True:
            d = await r.read(65536)
            if not d: break
            w.write(d); await w.drain()
    except Exception: pass
    finally: w.close()

async def one(r, w):
    line = []
    try:
        line = (await r.readline()).decode().split()
        while (await r.readline()) not in (b'\r\n', b''): pass
        if not line or line[0] != 'CONNECT': w.close(); return
        host, port = line[1].rsplit(':', 1)
        s = socket.socket(); s.setblocking(False); s.setsockopt(socket.IPPROTO_IP, IP_BOUND_IF, IFX)
        await asyncio.wait_for(asyncio.get_running_loop().sock_connect(s, (await doh(host), int(port))), 15)
        r2, w2 = await asyncio.open_connection(sock=s)
        w.write(b'HTTP/1.1 200 OK\r\n\r\n')
        await asyncio.gather(pipe(r, w2), pipe(r2, w))
    except Exception as e:
        print('failed', line[:2], repr(e), file=sys.stderr, flush=True); w.close()

async def main():
    s = await asyncio.start_server(one, '127.0.0.1', 18899)
    async with s: await s.serve_forever()
asyncio.run(main())

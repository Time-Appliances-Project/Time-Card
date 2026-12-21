#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-3-Clause
"""Serve a read-only snapshot over paired HTTPS. Never accept host commands from clients."""
import argparse
import concurrent.futures
import hashlib
import http.server
import ipaddress
import json
import math
import os
from pathlib import Path
import re
import secrets
import ssl
import subprocess
import sys
import threading
import time

PROBE = r"""
import os, time, json, glob, pathlib, re
rows = []
for dev in sorted(glob.glob('/dev/ptp[0-9]*')):
    if not re.fullmatch(r'/dev/ptp[0-9]+', dev): continue
    root = pathlib.Path('/sys/class/ptp') / pathlib.Path(dev).name
    def attr(key):
        try: return (root / key).read_text().strip()
        except OSError: return ''
    fd = os.open(dev, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        def once():
            a = time.time_ns()
            t = time.clock_gettime_ns(((~fd) << 3) | 3)
            b = time.time_ns()
            return b-a, t-(a+b)//2, t
        width, delta, t = min(once() for _ in range(9))
        if not 0 <= width < 10000000: raise ValueError('Invalid PHC bracket')
        rows.append(dict(id=dev, name=attr('clock_name') or dev, source='Linux PHC',
            phase=delta, width=width, epoch=t, inputs=int(attr('n_external_timestamps') or 0),
            outputs=int(attr('n_periodic_outputs') or 0), pins=[p.name for p in sorted((root/'pins').glob('*'))],
            routes=[], frequencies=[], satellites=[]))
    finally: os.close(fd)
print(json.dumps(rows))
"""

def nmea(path):
    """Only accept recent, checksummed GSV. Never infer a fix from visibility."""
    if not path or time.time() - path.stat().st_mtime > 15:
        return []
    with path.open('rb') as f:
        f.seek(max(0, path.stat().st_size - 32768))
        lines = f.read().decode('ascii', 'ignore').splitlines()
    groups = {}
    for line in lines:
        if not re.fullmatch(r'\$G[A-Z]GSV,[^*]{1,100}\*[0-9A-Fa-f]{2}', line):
            continue
        message, crc = line[1:].split('*')
        checksum = 0
        for x in message.encode():
            checksum ^= x
        if checksum != int(crc, 16):
            continue
        values = message.split(',')
        system = message[:2]
        if values[2] == '1':
            groups[system] = {}
        for idx in range(4, len(values)-3, 4):
            try:
                code, elevation, azimuth, strength = values[idx:idx+4]
                el, az, snr = int(elevation), int(azimuth), int(strength or 0)
                if code.isdigit() and 0 <= el <= 90 and 0 <= az < 360 and 0 <= snr <= 99:
                    groups.setdefault(system, {})[code] = dict(id=system + code, el=el, az=az, snr=snr)
            except ValueError:
                pass
    return [sat for group in groups.values() for sat in group.values()][:128]

def run(host, command, payload):
    if not re.fullmatch(r'[a-zA-Z0-9_][a-zA-Z0-9_@.:-]{0,180}', host):
        raise ValueError('Invalid SSH host')
    p = subprocess.run(['ssh', '-T', '-oBatchMode=yes', '-oStrictHostKeyChecking=yes',
                        '-oConnectTimeout=4', host, command], input=payload, text=True,
                       capture_output=True, timeout=12, check=True)
    return json.loads(p.stdout)

def windows(host, bridge):
    if not re.fullmatch(r'[a-zA-Z0-9_:.\\/-]+', bridge):
        raise ValueError('Use a bridge alias or path without spaces')
    def snapshot(service=None):
        request = {'op':'snapshot'}
        if service is not None:
            request['service'] = service
        response = run(host, bridge, json.dumps(request) + '\n')
        if response.get('protocol') != 1 or not response.get('ok'):
            raise ValueError('Remote bridge error')
        return response['data']
    data = snapshot()
    result = []
    for item in data['cards'][:8]:
        if not item.get('accessible'):
            continue
        d = data if data.get('service') == item['id'] else snapshot(item['id'])
        if not d.get('connected') or d.get('service') != item['id']:
            continue
        ns = int(d['phc_seconds']) * 10**9 + int(d['phc_nanoseconds'])
        a, b = int(d['system_before_ns']), int(d['system_after_ns'])
        if not 0 <= b-a < 10000000:
            continue
        reported_fix = d.get('gnss_fix')
        fix = reported_fix if isinstance(reported_fix, str) and d.get('gnss_telemetry') else None
        result.append(dict(id='pci-' + item['id'], name=d['board'], source='Windows PHC',
            phase=ns-(a+b)//2, epoch=ns, width=b-a, locked=d.get('clock_sync'),
            fix=fix,
            visible=d.get('satellites_seen'), used=d.get('satellites_locked'),
            driver=d.get('driver'), pins=[], satellites=[],
            routes=[dict(id=str(v['connector']), direction=v['direction'], function=v['function_name'])
                    for v in d.get('sma',[])],
            frequencies=[dict(id=str(v['counter']), hz=v.get('measurement_hz'), state=v['state'])
                         for v in d.get('frequency',[])]))
    return result

def collect(opt):
    jobs = {}
    result = dict(version=1, clocks=[], satellites=[], warnings=[])
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        if opt.linux:
            cmd = ('sudo -n ' if opt.sudo else '') + 'python3 -I -B -'
            jobs['Linux'] = pool.submit(run, opt.linux, cmd, PROBE)
        if opt.windows:
            jobs['Windows'] = pool.submit(windows, opt.windows, opt.bridge)
        for label, job in jobs.items():
            try:
                clocks = job.result()
                if not clocks:
                    raise ValueError('No clocks')
                result['clocks'].extend(clocks)
            except Exception as err:
                result['warnings'].append(label + ' unavailable. Check SSH and clock access.')
                print(label, type(err).__name__, file=sys.stderr)
    try:
        result['satellites'] = nmea(opt.nmea)
    except OSError:
        result['warnings'].append('No receiver stream.')
    result['sampled'] = time.time()
    return result

class API(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path != '/v1/snapshot':
            return self.send_error(404)
        value = self.headers.get('Authorization', '').encode()
        if not secrets.compare_digest(value, self.server.authorization):
            return self.send_error(401)
        with self.server.lock:
            if time.monotonic() - self.server.last > 1:
                self.server.snapshot = json.dumps(collect(self.server.opt), allow_nan=False).encode()
                self.server.last = time.monotonic()
            body = self.server.snapshot
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

def main():
    p = argparse.ArgumentParser()
    p.add_argument('--linux')
    p.add_argument('--windows')
    p.add_argument('--bridge', default='TimeCardRemoteBridge.exe')
    p.add_argument('--sudo', action='store_true', help='Run the fixed Linux read probe through sudo -n')
    p.add_argument('--nmea', type=Path, help='Local tail of current NMEA sentences')
    p.add_argument('--bind', default='127.0.0.1')
    p.add_argument('--port', type=int, default=9462)
    p.add_argument('--state', type=Path, default=Path.home()/'.timecard-mobile')
    p.add_argument('--check', action='store_true')
    p.add_argument('--rotate', action='store_true')
    opt = p.parse_args()
    if not opt.linux and not opt.windows and not opt.nmea:
        p.error('Choose a timing host or receiver')
    address = ipaddress.IPv4Address(opt.bind)
    if address.is_unspecified or not (address.is_loopback or address.is_private) or address.is_multicast:
        p.error('Use a specific loopback or private interface')
    if opt.check:
        print(json.dumps(collect(opt), indent=2))
        return
    os.umask(0o077)
    root = opt.state.expanduser()
    root.mkdir(parents=True, exist_ok=True, mode=0o700)
    if root.is_symlink() or root.stat().st_uid != os.getuid() or root.stat().st_mode & 0o077:
        p.error('Use a private state folder owned by your account')
    cert, key, token = [root / x for x in (opt.bind+'.crt', opt.bind+'.key', 'token')]
    if not cert.exists() or not key.exists() or opt.rotate:
        subprocess.run(['openssl','req','-x509','-newkey','rsa:2048','-sha256','-nodes',
                        '-keyout',str(key),'-out',str(cert),'-days','180','-subj','/CN=Time Card Studio',
                        '-addext','subjectAltName=IP:'+opt.bind,'-addext','extendedKeyUsage=serverAuth'],
                       check=True, stderr=subprocess.PIPE)
    if not token.exists() or opt.rotate:
        token.write_text(secrets.token_urlsafe(32))
    secret = token.read_text().strip()
    if not re.fullmatch('[a-zA-Z0-9_-]{43}', secret):
        p.error('Invalid token. Rotate the pairing.')
    digest = hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text())).hexdigest()
    server = http.server.ThreadingHTTPServer((opt.bind, opt.port), API)
    server.authorization = ('Bearer ' + secret).encode()
    server.opt, server.lock, server.last = opt, threading.Lock(), -math.inf
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(cert, key)
    server.socket = ctx.wrap_socket(server.socket, server_side=True)
    pairing = f'https://{opt.bind}:{opt.port}/v1/snapshot#{digest}.{secret}'
    (root/'pairing.txt').write_text(pairing + '\n')
    print('Private pairing code written to', root/'pairing.txt', flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()

if __name__ == '__main__':
    main()

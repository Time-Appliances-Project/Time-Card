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

WINDOWS_STUDIO_BRIDGE = r'C:\Program Files\Time Card Studio\Remote Bridge\TimeCardRemoteBridge.exe'

# Sent with the fixed PHC probe only when the gateway operator enables --imu.
LINUX_IMU = r"""
import math, pathlib, re

def card_motion(phc, sysfs=pathlib.Path('/sys')):
    # Numeric IIO indices can change. Match both PHC and IMU to one Time Card.
    phc = phc.resolve(strict=True)
    cards = [p.resolve() for p in (sysfs/'class/timecard').glob('ocp[0-9]*')
             if (p/'ptp').resolve() == phc]
    if len(cards) != 1:
        return None
    pci = next((p for p in cards[0].parents if re.fullmatch(
        r'[\da-f]{4}:[\da-f]{2}:[\da-f]{2}\.[0-7]', p.name)), None)
    if pci is None or pci not in phc.parents:
        return None
    nodes = [p.resolve() for p in (sysfs/'bus/iio/devices').glob('iio:device*')
             if pci in p.resolve().parents and (p/'in_rot_quaternion_raw').is_file()]
    if len(nodes) != 1:
        return None
    node, = nodes
    name = (node/'name').read_text().strip().lower()
    # BNO055 and the Linux Studio WiWi path use scalar-first (w,x,y,z).
    if name not in ('bno055', 'bno08x', 'bno080', 'bno085', 'bno086'):
        return None
    chip = 'BNO055' if name == 'bno055' else 'BNO08x'
    values = (node/'in_rot_quaternion_raw').read_text().replace(',', ' ').split()
    q = [float(x) for x in values]
    if len(q) != 4 or not 1e-6 < math.hypot(*q) < 1e7:
        return None
    norm = math.hypot(*q)
    data = dict(chip=chip, wiwi=chip == 'BNO08x' and (pci/'vendor').read_text().strip() == '0x2163',
                quaternion=dict(zip('wxyz', (v / norm for v in q))))
    for key, kind, scale, factor in (
            ('acceleration','accel','accel',1), ('linear','accel_linear','accel',1),
            ('gravity','gravity','gravity',1), ('gyro','anglvel','anglvel',180/math.pi),
            ('magnetic','magn','magn',100)):
        try:
            multiplier = float((node/f'in_{scale}_scale').read_text()) * factor
            if multiplier <= 0:
                continue
            vector = {a: float((node/f'in_{kind}_{a}_raw').read_text()) * multiplier for a in 'xyz'}
            if math.hypot(*vector.values()) < 1e7:
                data[key] = vector
        except (OSError, ValueError, OverflowError):
            pass
    try:
        temp = float((node/'in_temp_input').read_text()) / 1000
        if math.isfinite(temp):
            data['temperature'] = temp
    except (OSError, ValueError):
        pass
    return data
"""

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
        if 'card_motion' in globals():
            try:
                motion = card_motion(root)
                if motion:
                    rows[-1]['imu'] = motion
            except (OSError, ValueError, OverflowError, RuntimeError):
                pass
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

def run(host, command, payload, multiple=False):
    if not re.fullmatch(r'[a-zA-Z0-9_][a-zA-Z0-9_@.:-]{0,180}', host):
        raise ValueError('Invalid SSH host')
    p = subprocess.run(['ssh', '-T', '-oBatchMode=yes', '-oStrictHostKeyChecking=yes',
                        '-oConnectTimeout=4', host, command], input=payload, text=True,
                        capture_output=True, timeout=4 if multiple else 12, check=True)
    if multiple:
        return [json.loads(line) for line in p.stdout.splitlines() if line.strip()]
    return json.loads(p.stdout)

def windows_motion(host, bridge, service):
    # The selection and imu-read must be in the same read-only bridge session.
    requests = [dict(op=op, service=service) for op in ('snapshot', 'imu-read')]
    payload = ''.join(json.dumps(request) + '\n' for request in requests)
    selected, reading = run(host, bridge, payload, multiple=True)
    for response in (selected, reading):
        if (response.get('protocol') != 1 or response.get('ok') is not True
                or response['data']['service'] != service):
            return None
    card, sample = selected['data'], reading['data']
    if not card.get('connected') or not supports_motion(card):
        return None
    chip = sample.get('chip')
    if chip not in ('BNO08x', 'BNO055'):
        return None
    def vector(key, axes):
        values = sample[key]
        if (not isinstance(values, list) or len(values) != len(axes)
                or not all(type(v) in (float, int) and math.isfinite(v) for v in values)):
            raise ValueError('Invalid IMU vector')
        return dict(zip(axes, values))
    q = vector('quaternion', 'xyzw')
    if not 0.8 <= math.hypot(*q.values()) <= 1.2:
        return None
    data = dict(chip=chip, wiwi=chip == 'BNO08x' and card.get('board_profile') == 4, quaternion=q)
    for key in ('acceleration', 'linear', 'gravity', 'gyro', 'magnetic'):
        if sample.get(key) is not None:
            data[key] = vector(key, 'xyz')
    temp, cal = sample.get('temperature'), sample.get('calibration')
    if type(temp) in (float, int) and math.isfinite(temp):
        data['temperature'] = temp
    if type(cal) is int and 0 <= cal <= 3:
        data['calibration'] = cal
    return data

def supports_motion(card):
    features, capabilities = card.get('features'), card.get('capabilities')
    return (card.get('platform') == 'windows'
            and isinstance(features, list) and 'imu-read-v1' in features
            and isinstance(capabilities, list) and 'Fused IMU' in capabilities)

def windows(host, bridge, imu=False, service=None):
    # Only quote the known Studio executable. Do not accept arbitrary shell arguments.
    if bridge.replace('/', '\\').casefold() == WINDOWS_STUDIO_BRIDGE.casefold():
        bridge = '"' + WINDOWS_STUDIO_BRIDGE + '"'
    elif not re.fullmatch(r'[a-zA-Z0-9_:.\\/-]+', bridge):
        raise ValueError('Use the installed Studio bridge or an alias or path without spaces')
    if service is not None and not re.fullmatch(r'[0-9]{1,20}', service):
        raise ValueError('Use the numeric Windows card service ID')
    def snapshot(service=None):
        request = {'op':'snapshot'}
        if service is not None:
            request['service'] = service
        response = run(host, bridge, json.dumps(request) + '\n')
        if response.get('protocol') != 1 or not response.get('ok'):
            raise ValueError('Remote bridge error')
        return response['data']
    data = snapshot(service)
    cards = data['cards']
    if service is not None:
        # Do not expose or sample another card if the selected one disappears.
        cards = [item for item in cards if item.get('id') == service]
        if data.get('service') != service or len(cards) != 1:
            return []
    result = []
    motion_deadline = time.monotonic() + 4
    for item in cards[:8]:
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
        if imu and supports_motion(d) and time.monotonic() < motion_deadline:
            try:
                motion = windows_motion(host, bridge, item['id'])
                if motion and time.monotonic() <= motion_deadline:
                    result[-1]['imu'] = motion
            except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError, AttributeError, OverflowError):
                # An optional sensor fault must not hide an otherwise healthy PHC.
                pass
    return result

def collect(opt):
    jobs = {}
    result = dict(version=1, clocks=[], satellites=[], warnings=[])
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        if opt.linux:
            cmd = ('sudo -n ' if opt.sudo else '') + 'python3 -I -B -'
            jobs['Linux'] = pool.submit(run, opt.linux, cmd, (LINUX_IMU if opt.imu else '') + PROBE)
        if opt.windows:
            jobs['Windows'] = pool.submit(windows, opt.windows, opt.bridge, opt.imu, opt.windows_service)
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
    p.add_argument('--windows-service', help='Only read this Windows card (numeric service ID without pci-)')
    p.add_argument('--imu', action='store_true', help='Include supported Time Card motion reports')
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
    if opt.windows_service is not None and (not opt.windows or not re.fullmatch(r'[0-9]{1,20}', opt.windows_service)):
        p.error('--windows-service needs --windows and a numeric card ID without pci-')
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

# SPDX-License-Identifier: BSD-3-Clause
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Gateway'))
import studio_gateway as gateway

class GatewayTests(unittest.TestCase):
    def test_gsv(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / 'receiver.log'
            text = 'GPGSV,1,1,02,01,40,120,42,05,91,020,33'
            value = 0
            for x in text.encode():
                value ^= x
            p.write_text(f'$' + text + f'*{value:02X}\n$GAGSV,1,1,01,08,13,039,20*ZZ\n')
            self.assertEqual(gateway.nmea(p), [dict(id='GP01', el=40, az=120, snr=42)])
            os.utime(p, (time.time()-60, time.time()-60))
            self.assertEqual(gateway.nmea(p), [])

    def test_host_validation(self):
        for host in ('-oProxyCommand=bad', 'wrong host', ''):
            with self.assertRaises(ValueError):
                gateway.run(host, 'true', '')
        with self.assertRaises(ValueError):
            gateway.windows('host','bridge --control')
        with self.assertRaises(ValueError):
            gateway.windows('host', gateway.WINDOWS_STUDIO_BRIDGE + ' --control')
        with self.assertRaises(ValueError):
            gateway.windows('host', 'bridge', service='pci-8')

    def test_windows_pinned_card_and_studio_bridge(self):
        other = dict(id='7', accessible=True)
        target = dict(id='8', accessible=True)
        data = dict(service='8', cards=[other, target], connected=True,
                    phc_seconds='1800000000', phc_nanoseconds=24,
                    system_before_ns='1800000000000000000', system_after_ns='1800000000000000020',
                    board='WiWi', board_profile=4, platform='windows',
                    capabilities=['Fused IMU'], features=['imu-read-v1'])
        selected = dict(protocol=1, ok=True, data=data)
        report = dict(protocol=1, ok=True, data=dict(service='8', chip='BNO08x', quaternion=[0, 0, 0, 1]))
        def read():
            return gateway.windows('host', gateway.WINDOWS_STUDIO_BRIDGE, imu=True, service='8')
        with patch.object(gateway, 'run', side_effect=[selected, [selected, report]]) as run:
            row, = read()
            self.assertEqual(row['id'], 'pci-8')
            self.assertTrue(row['imu']['wiwi'])
            for call in run.call_args_list:
                self.assertEqual(call.args[1], '"' + gateway.WINDOWS_STUDIO_BRIDGE + '"')
                for line in call.args[2].splitlines():
                    self.assertEqual(gateway.json.loads(line)['service'], '8')
        for change in (dict(service='7'), dict(cards=[other]), dict(connected=False),
                       dict(cards=[other, dict(id='8', accessible=False)])):
            with patch.object(gateway, 'run', return_value={**selected, 'data': {**data, **change}}) as run:
                self.assertEqual(read(), [])
                self.assertEqual(run.call_count, 1)

    def test_explicit_card(self):
        card = dict(id='7', accessible=True)
        inventory = dict(protocol=1, ok=True, data=dict(cards=[card]))
        snapshot = dict(protocol=1, ok=True, data=dict(service='8', connected=True))
        with patch.object(gateway, 'run', side_effect=[inventory,snapshot]):
            self.assertEqual(gateway.windows('host','bridge'), [])
        snapshot['data'].update(service='7',phc_seconds='1800000000',phc_nanoseconds=27,
            system_before_ns='1800000000000000000', system_after_ns='1800000000000000020',
            board='WiWi',gnss_telemetry=False,gnss_fix='No fix')
        with patch.object(gateway,'run',side_effect=[inventory,snapshot]) as run:
            data, = gateway.windows('host','bridge')
            self.assertEqual(data['phase'],17)
            self.assertIsNone(data['fix'])
            self.assertTrue(all('"op": "snapshot"' in call.args[2] for call in run.call_args_list))

    def test_linux_card_scope_and_units(self):
        env = {}
        exec(gateway.LINUX_IMU, env)
        self.assertIsNotNone(compile(gateway.LINUX_IMU + gateway.PROBE, 'probe', 'exec'))
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            pci = root / 'devices/0000:02:00.0'
            phc = pci / 'ptp/ptp0'
            board = pci / 'ocp0'
            phc.mkdir(parents=True)
            board.mkdir()
            (board / 'ptp').symlink_to(phc)
            (root / 'class/timecard').mkdir(parents=True)
            (root / 'class/timecard/ocp0').symlink_to(board)
            sensors = root / 'bus/iio/devices'
            sensors.mkdir(parents=True)
            def sensor(parent, index):
                node = parent / 'i2c-7' / ('iio:device' + str(index))
                node.mkdir(parents=True)
                (sensors / node.name).symlink_to(node)
                (node / 'name').write_text('bno085')
                (node / 'in_rot_quaternion_raw').write_text('16384,0,0,0')
                return node
            def read():
                return env['card_motion'](phc, root)
            sensor(root / 'devices/0000:03:00.0', 0)
            self.assertIsNone(read())
            matched = sensor(pci, 1)
            (pci / 'vendor').write_text('0x2163')
            (matched / 'in_accel_scale').write_text('0.01')
            (matched / 'in_temp_input').write_text('30100')
            for a, v in zip('xyz', ('1', '-100', '980')):
                (matched / ('in_accel_' + a + '_raw')).write_text(v)
            self.assertEqual(read(), dict(chip='BNO08x', wiwi=True, temperature=30.1,
                quaternion=dict(x=0, y=0, z=0, w=1), acceleration=dict(x=.01, y=-1, z=9.8)))
            (matched / 'in_accel_z_raw').unlink()
            self.assertNotIn('acceleration', read())
            for invalid in ('0,0,0,0', 'nan 0 1 0', '1 0 0'):
                (matched / 'in_rot_quaternion_raw').write_text(invalid)
                self.assertIsNone(read())
            (matched / 'in_rot_quaternion_raw').write_text('0 1 0 0')
            self.assertEqual(read()['quaternion']['x'], 1)
            sensor(pci, 2)
            self.assertIsNone(read())

    def test_windows_sensor_requires_matching_selection(self):
        data = dict(cards=[dict(id='7', accessible=True)], service='7', connected=True,
                    phc_seconds='1800000000', phc_nanoseconds=27,
                    system_before_ns='1800000000000000000', system_after_ns='1800000000000000020',
                    board='WiWi', board_profile=4, platform='windows',
                    capabilities=['Fused IMU'], features=['imu-read-v1'])
        selection = dict(protocol=1, ok=True, data=data)
        sample = dict(service='7', chip='BNO08x', quaternion=[0, 0, 0, 1],
                      gyro=[1, -2, 3], linear=[0, 0, 0], calibration=2)
        def read(**changes):
            report = dict(protocol=1, ok=True, data={**sample, **changes})
            with patch.object(gateway, 'run', side_effect=[selection, [selection, report]]) as run:
                row, = gateway.windows('host', 'bridge', imu=True)
                requests = [gateway.json.loads(line) for line in run.call_args.args[2].splitlines()]
                self.assertEqual(requests, [dict(op='snapshot', service='7'), dict(op='imu-read', service='7')])
                return row
        self.assertEqual(read()['imu'], dict(chip='BNO08x', wiwi=True, calibration=2,
                         quaternion=dict(w=1, x=0, y=0, z=0), gyro=dict(x=1, y=-2, z=3),
                         linear=dict(x=0, y=0, z=0)))
        for changes in [dict(service='8'), dict(quaternion=[0]*4), dict(gyro=[0, float('nan'), 0]),
                        dict(gyro=[1, 2]), dict(chip='other')]:
            self.assertNotIn('imu', read(**changes))
        with patch.object(gateway, 'run', side_effect=[selection, TimeoutError()]):
            self.assertEqual(gateway.windows('host', 'bridge', imu=True)[0]['phase'], 17)
        with patch.object(gateway.time, 'monotonic', side_effect=[0, 0, 5]):
            self.assertNotIn('imu', read())
        data['cards'].append(dict(id='8', accessible=True))
        other = dict(protocol=1, ok=True, data={**data, 'service':'8', 'features':[]})
        report = dict(protocol=1, ok=True, data=sample)
        with patch.object(gateway, 'run', side_effect=[selection, [selection, report], other]):
            first, second = gateway.windows('host', 'bridge', imu=True)
            self.assertEqual((first['id'], second['id']), ('pci-7', 'pci-8'))
            self.assertIn('imu', first)
            self.assertNotIn('imu', second)
        data['cards'].pop()
        for enabled in (False, True):
            if enabled:
                data['features'] = []
            with patch.object(gateway, 'run', return_value=selection) as run:
                self.assertNotIn('imu', gateway.windows('host', 'bridge', imu=enabled)[0])
                self.assertEqual(run.call_count, 1)

if __name__ == '__main__':
    unittest.main()

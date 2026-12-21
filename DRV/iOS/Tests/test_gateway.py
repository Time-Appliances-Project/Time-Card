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

if __name__ == '__main__':
    unittest.main()

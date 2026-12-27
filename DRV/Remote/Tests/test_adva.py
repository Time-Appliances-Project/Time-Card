# SPDX-License-Identifier: BSD-3-Clause
import errno
import json
import os
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import patch

from test_bridge import bridge


class AdvaTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.card = root / 'class/timecard/ocp7'
        self.card.parent.mkdir(parents=True)
        self.pci = root / '0000:81:00.1'
        actual = self.pci / 'timecard/ocp7'
        actual.mkdir(parents=True)
        self.card.symlink_to(actual)
        self.phc = self.pci / 'ptp/ptp8'
        self.phc.mkdir(parents=True)
        (self.card / 'ptp').symlink_to(self.phc)
        (self.phc / 'dev').write_text('45:8')
        self.pps = root / 'pps/pps3'
        self.pps.mkdir(parents=True)
        (self.card / 'pps').symlink_to(self.pps)
        (self.pps / 'assert').write_text('1730000000.000000012#320')
        (self.pci / 'vendor').write_text('0xad5a')
        (self.pci / 'device').write_text('0x0420')
        (self.card / 'gnss_sync').write_text('SYNC')
        (self.card / 'cpld_status').write_text('ready')
        self.hw = bridge.LinuxHardware(self.card.parent)
        self.session = bridge.Session(self.hw, True)

    def snapshot(self, fail=False):
        def ioctl(fd, command, buf):
            self.assertEqual(command, 0xc0403d08)
            if fail:
                raise OSError(errno.EOPNOTSUPP, 'unsupported')
            for i, ns in enumerate([989, 100, 123]):
                struct.pack_into('=qI', buf, i * 16, 1730000000, ns)
        from types import SimpleNamespace
        with patch.object(bridge.sys, 'platform', 'linux'), \
             patch.object(bridge.os, 'uname', return_value=SimpleNamespace(machine='x86_64')), \
             patch.object(bridge.os, 'open', return_value=11), \
             patch.object(bridge.os, 'close'), \
             patch.object(bridge.os, 'fstat', return_value=SimpleNamespace(st_rdev=os.makedev(45, 8))), \
             patch.object(bridge.time, 'clock_gettime_ns', return_value=1730000000123456789), \
             patch.object(bridge.fcntl, 'ioctl', side_effect=ioctl):
            return self.session.handle({'op': 'snapshot'})

    def test_x2_precise_and_pps(self):
        nic = self.pci / 'xilinx_axienet.27/net/eth5'
        (nic / 'statistics').mkdir(parents=True)
        (nic / 'statistics/rx_errors').write_text('2')
        (nic / 'operstate').write_text('up')
        (self.card / 'sma1').write_text('IN: PPS')
        data = self.snapshot()
        self.assertEqual(data['board'], 'ADVA Time Card X2')
        self.assertEqual(data['sma'], [])
        self.assertEqual(data['actions'], [])
        self.assertTrue(data['clock_sync'])
        d = data['adva']
        self.assertEqual(d['ptm']['phc_ns'], '1730000000000000989')
        self.assertEqual(d['ptm']['phc_minus_realtime_ns'], '889')
        self.assertEqual(d['pps']['sequence'], 320)
        self.assertEqual(d['pps']['timestamp'], '1730000000.000000012')
        self.assertEqual(d['interfaces'][0]['rx_errors'], 2)
        self.assertEqual(d['address'], '0000:81:00.1')
        self.assertEqual(d['cpld'], 'ready')
        self.assertIn('ADVA Time Card X2', json.dumps(data))

    def test_x1_fallback_and_read_only(self):
        (self.pci / 'device').write_text('0x0410')
        (self.card / 'gnss_sync').write_text('LOST @ 00:01')
        (self.pps / 'assert').write_text('0.000000000#0')
        (self.card / 'sma1').write_text('IN: PPS')
        data = self.snapshot(True)
        self.assertFalse(data['clock_sync'])
        self.assertNotIn('PTM', data['capabilities'])
        self.assertEqual(data['phc_nanoseconds'], 123456789)
        self.assertEqual(data['adva']['ptm']['errno'], errno.EOPNOTSUPP)
        self.assertNotIn('sequence', data['adva']['pps'])
        self.assertEqual(data['adva']['ethernet'], 'No Ethernet block')
        self.assertEqual(data['sma'][0]['direction'], 'input')
        with self.assertRaisesRegex(ValueError, 'read-only'):
            self.session.handle({'op': 'prepare', 'action': 'source', 'args': ['1']})

    def test_unbound_pci_diagnostics(self):
        devices = self.pci.parent / 'bus/pci/devices'
        devices.mkdir(parents=True)
        (devices / self.pci.name).symlink_to(self.pci)
        self.assertEqual(self.hw.unbound_adva(), [])
        self.card.unlink()
        for dev, model in [('0x0410', 'X1'), ('0x0420', 'X2')]:
            (self.pci / 'device').write_text(dev)
            data = self.session.handle({'op': 'snapshot'})
            self.assertFalse(data['connected'])
            self.assertEqual(data['cards'], [])
            self.assertIn(model, data['errors'][0])
            self.assertIn('unbound', data['errors'][0])
        (self.pci / 'device').write_text('0x0400')
        self.assertEqual(self.hw.unbound_adva(), [])

    def test_device_mismatch(self):
        (self.phc / 'dev').write_text('45:9')
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.snapshot()

    def test_other_boards_unaffected(self):
        for dev in ['0x0400', '0x0430']:
            (self.pci / 'device').write_text(dev)
            self.assertIsNone(bridge.adva_parent(self.card))
        (self.pci / 'device').write_text('0x0420')
        (self.pci / 'vendor').write_text('0x1234')
        self.assertIsNone(bridge.adva_parent(self.card))

# SPDX-License-Identifier: BSD-3-Clause
import importlib.machinery
import importlib.util
from pathlib import Path
import subprocess
import sys
import unittest

BRIDGE = Path(__file__).resolve().parents[1] / 'timecard-remote-bridge'
loader = importlib.machinery.SourceFileLoader('bridge', str(BRIDGE))
spec = importlib.util.spec_from_loader(loader.name, loader)
bridge = importlib.util.module_from_spec(spec)
loader.exec_module(bridge)


class Hardware:
    def __init__(self):
        self.ids, self.writes = ['42'], 0

    def cards(self):
        return [{'id': i, 'name': 'fixture'} for i in self.ids]

    def snapshot(self, service):
        return {'phc_seconds': '1796799999', 'phc_nanoseconds': 123456789}

    def prepare(self, service, action, args):
        def apply():
            self.writes += 1
            return {'applied': True}
        return {'summary': 'fixture', 'detail': 'fixture', 'apply': apply}


class BridgeTests(unittest.TestCase):
    def test_does_not_retarget_after_selected_card_disappears(self):
        h = Hardware()
        s = bridge.Session(h)
        self.assertEqual(s.handle({'op': 'snapshot'})['service'], '42')
        h.ids = ['43']
        self.assertFalse(s.handle({'op': 'snapshot'})['connected'])

    def test_requires_explicit_selection_for_multiple_cards(self):
        h = Hardware()
        h.ids = ['42', '43']
        self.assertFalse(bridge.Session(h).handle({'op': 'snapshot'})['connected'])

    def test_review_is_target_bound_and_one_use(self):
        h = Hardware()
        s = bridge.Session(h, True)
        review = s.handle({'op': 'prepare', 'action': 'source', 'args': ['3']})['review']
        self.assertEqual(h.writes, 0)
        apply = {'op': 'apply', 'service': '42', 'token': review['token']}
        s.handle(apply)
        with self.assertRaises(ValueError):
            s.handle(apply)
        self.assertEqual(h.writes, 1)

    def test_read_only_cannot_prepare(self):
        with self.assertRaises(ValueError):
            bridge.Session(Hardware()).handle({'op': 'prepare', 'action': 'source', 'args': ['3']})

    def test_unknown_operation_and_oversize_are_rejected_before_hardware(self):
        for request in [b'{"op":"shell","args":["id"]}\n', b'x' * 131074 + b'\n{"op":"snapshot"}\n', b'{"op":"cancel"}']:
            p = subprocess.run([sys.executable, str(BRIDGE)], input=request, capture_output=True, timeout=5)
            import json
            result = [json.loads(line) for line in p.stdout.splitlines()]
            self.assertEqual(len(result), 1)
            self.assertFalse(result[0]['ok'])


if __name__ == '__main__':
    unittest.main()

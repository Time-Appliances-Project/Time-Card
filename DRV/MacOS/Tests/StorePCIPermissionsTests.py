# SPDX-License-Identifier: BSD-3-Clause
from StorePCIPermissions import CARDS, KEY, covered, parse_entries, require_meta_grant
import unittest


class MatchTests(unittest.TestCase):
    def test_store_meta_grant(self):
        profile = [{KEY: "0x00001d9b&0x0000FFFF"}]
        require_meta_grant(profile, profile)
        for invalid in ([{KEY: "0x04001d9b"}], [{KEY: "0xFFFFFFFF&0x00000000"}], []):
            with self.assertRaises(ValueError):
                require_meta_grant(invalid, profile)
            with self.assertRaises(ValueError):
                require_meta_grant(invalid, invalid)

    def test_vendor_filter(self):
        grant = parse_entries([{KEY: "0x00001d9b&0x0000FFFF"}], True)
        self.assertEqual([v for v in CARDS if covered(v, grant)], [0x04001D9B])
        self.assertFalse(covered(0x10082163, grant))

    def test_vendor_and_device_order(self):
        grants = parse_entries([{KEY: "0x100818d4 0x0410ad5a"}, {KEY: "0x00002163&0x0000ffff"}], True)
        self.assertTrue(covered(0x10082163, grants))
        self.assertFalse(covered(0x21631008, grants))
        self.assertFalse(covered(0x0400AD5A, grants))
        self.assertFalse(covered(0x10082163, parse_entries([{KEY: "0x100818d4"}], True)))

    def test_complete_profile(self):
        entries = [{KEY: " ".join(hex(v) for v in CARDS)}]
        self.assertTrue(all(covered(v, parse_entries(entries, True)) for v in CARDS))

    def test_reject_unknown_constraints_and_signed_wildcards(self):
        for entry in ([], [{}], [{KEY: ""}], [{KEY: "0x123456789"}],
                      [{KEY: "0x10082163", "IOPCIClassMatch": "0x00"}]):
            with self.assertRaises(ValueError):
                parse_entries(entry, True)
        with self.assertRaises(ValueError):
            parse_entries([{KEY: "0xffffffff&0x00000000"}], False)


if __name__ == "__main__":
    unittest.main()

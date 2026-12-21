"""NTP client checks without an external time server or clock changes."""
import struct
import unittest
from unittest.mock import patch

import engine


class NtpTest(unittest.TestCase):
    def transaction(self, start, flags=0x24, valid=True, stratum=2):
        with patch.object(engine.socket, "socket") as factory, patch.object(
            engine.time, "time_ns", side_effect=[start, start + 1_000_000_000]
        ):
            sock = factory.return_value.__enter__.return_value

            def respond(_):
                sent = sock.send.call_args.args[0]
                self.assertEqual(sent[0], 0x23)
                response = bytearray(48)
                response[0], response[1] = flags, stratum
                if valid:
                    response[24:32] = sent[40:]
                epoch = start // 1_000_000_000 + 2_208_988_800
                for at, quarter in ((32, 1), (40, 3)):
                    struct.pack_into("!II", response, at, epoch % 2**32, quarter << 30)
                return bytes(response)

            sock.recv.side_effect = respond
            result = engine.ntp_sample("127.0.0.1")
            sock.connect.assert_called_once_with(("127.0.0.1", 123))
            return result

    def test_era_rollover(self):
        for sec in (1_770_000_000, 2_200_000_000):
            start = sec * 1_000_000_000
            self.assertEqual(int(self.transaction(start)["t2_ns"]), start + 250_000_000)

    def test_origin_mode_leap_and_stratum(self):
        for args in [dict(valid=False), dict(flags=0x23), dict(flags=0xE4), dict(stratum=0)]:
            with self.assertRaises(ValueError):
                self.transaction(1_770_000_000_000_000_000, **args)

    def test_no_multicast_and_no_fast_polling(self):
        with self.assertRaises(ValueError):
            engine.ntp_sample("224.0.1.1")
        with patch.object(engine, "ntp_sample", return_value={}) as client:
            host = engine.Host(False)
            msg = dict(op="ntp", address="127.0.0.1")
            host.request(msg)
            with self.assertRaises(ValueError):
                host.request(msg)
            client.assert_called_once()
            host.close()

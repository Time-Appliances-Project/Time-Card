# SPDX-License-Identifier: MIT
import struct
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "studio"))
import clocks
import cross


def trace(clock):
    return {
        "Clock": clock,
        "PhaseNs": [-2000 * i for i in range(60)],
        "Ppm": -2.0,
        "ResidualNs": 0,
        "CorrectionPpm": (1 / 0.999998 - 1) * 1e6,
        "Scale": 1 / 0.999998,
    }


def result():
    return {
        "Traces": [trace("WiWi PHC"), trace("Windows")],
        "Seconds": 60,
        "Elapsed": 60,
        "Edges": 60,
        "Finished": True,
        "Restored": True,
        "StartedUtc": "2026-12-01T12:00:00Z",
        "Fixes": 60,
        "Pulses": 60,
        "PtmPairs": 0,
        "Supervisor": 3,
    }


class CalibrationTests(unittest.TestCase):
    def test_fitted_rate_and_csv(self):
        data = result()
        series = clocks.validate(data, 60, False)
        with tempfile.TemporaryDirectory() as work:
            path = Path(work) / "phase.csv"
            with path.open("w") as out:
                clocks.save(out, data)
            self.assertEqual(clocks.load(path), series)
            self.assertEqual(clocks.fit(series["Windows"]), (-2, 0))
            path.write_text(path.read_text().replace(",18,Windows,", ",19,Windows,"))
            with self.assertRaises(ValueError):
                clocks.load(path)

    def test_unqualified(self):
        for param, value in [
            ("Restored", False),
            ("Fixes", 0),
            ("Elapsed", 90),
            ("Edges", 59),
            ("Finished", False),
        ]:
            with self.subTest(param=param), self.assertRaises(ValueError):
                clocks.validate({**result(), param: value}, 60, False)
        with self.assertRaises(ValueError):
            clocks.validate(result(), 60, True)

    def test_invalid_fit(self):
        for series in [[(0, 0)], [(1, 3), (1, 2)], [(0, 0), (1, float("nan"))]]:
            with self.assertRaises(ValueError):
                clocks.fit(series)

    @patch("clocks.subprocess.Popen")
    def test_reject_invalid_destinations(self, spawn):
        for host, path in [
            ("-flag", "/bin/helper"),
            ("lab;echo", "/bin/helper"),
            ("lab", "relative"),
            ("lab", "C:/helper.exe\n"),
        ]:
            with self.assertRaises(ValueError):
                clocks.Bridge(host, path)
        spawn.assert_not_called()

    def test_review_refuses_fallback(self):
        bridge = object.__new__(clocks.Bridge)
        bridge.call = lambda *_args, **_kwargs: {
            "service": "other",
            "features": ["gnss-calibration-v1"],
        }
        with self.assertRaises(ValueError):
            bridge.review("1", "none", 60)

    def test_kernel_clock_selection(self):
        def emulate(_fd, number, data):
            self.assertEqual(number, 0xC4C03D09)
            self.assertEqual(len(data), 1216)
            self.assertEqual(struct.unpack_from("=I", data)[0], 9)
            for i in range(9):
                for j, ns in enumerate([5, 50, 25 - i]):
                    struct.pack_into("=qI", data, 16 + 48 * i + 16 * j, 12, ns)

        with patch("cross.fcntl.ioctl", side_effect=emulate):
            sample = cross.extended_cross_timestamp(7, 0)
            self.assertEqual(sample.delay_ns, 12)
            self.assertEqual(sample.phc_minus_system_ns, 39)
            with self.assertRaises(OSError):
                cross.extended_cross_timestamp(7, cross.CLOCK_MONOTONIC_RAW)

    def test_precise_pair(self):
        def emulate(_fd, number, data):
            self.assertEqual(number, 0xC0403D08)
            struct.pack_into("=qI", data, 0, 30, 80)
            struct.pack_into("=qI", data, 32, 30, 40)

        with patch("cross.fcntl.ioctl", side_effect=emulate):
            self.assertEqual(cross.precise_cross_timestamp(7).phc_minus_system_ns, 40)

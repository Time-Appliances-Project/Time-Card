# SPDX-License-Identifier: MIT
import io
import json
import struct
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "studio"))
import card_agent
import lab_data
import receiver


class DeviceTests(unittest.TestCase):
    def setUp(self):
        store = tempfile.TemporaryDirectory()
        self.addCleanup(store.cleanup)
        root = Path(store.name)
        self.pci = root / "devices/0000:01:00.0"
        self.card = self.pci / "timecard/ocp0"
        self.card.mkdir(parents=True)
        (self.pci / "vendor").write_text("0x2163")
        (self.pci / "device").write_text("0x1008")
        (self.card / "serialnum").write_text("private-card-id")
        (self.card / "sma1").write_text("IN: PPS1")
        (self.card / "available_sma_outputs").write_text("PHC GEN1")
        (self.card / "external_pps_pulse_width").write_text("25")
        (self.card / "gen1").mkdir()
        (self.card / "gen1/signal").write_text("1000000000 50 0 1")
        (self.card / "gen1/running").write_text("0")
        (root / "class/timecard").mkdir(parents=True)
        (root / "class/timecard/ocp0").symlink_to(self.card)
        self.agent = card_agent.Agent(True, root=root)
        (self.service,) = self.agent.call("cards")

    def prepare(self, key, value):
        return self.agent.call("prepare", service=self.service, field=key, value=value)[
            "token"
        ]

    def apply(self, token):
        return self.agent.call("apply", service=self.service, token=token)

    def test_single_use(self):
        token = self.prepare("sma1", "OUT: PHC")
        self.assertEqual((self.card / "sma1").read_text(), "IN: PPS1")
        self.assertEqual(self.apply(token)["values"]["sma1"], "OUT: PHC")
        with self.assertRaises(ValueError):
            self.apply(token)

    def test_replaced_card(self):
        token = self.prepare("sma1", "OUT: PHC")
        (self.card / "serialnum").write_text("other")
        with self.assertRaises(ValueError):
            self.apply(token)

    def test_wrong_channel(self):
        for key, value in [
            ("sma1", "OUT: GEN2"),
            ("external_pps_pulse_width", "0"),
            ("gen1/signal", "1000 50 1001 0"),
            ("../../vendor", "5"),
        ]:
            with self.assertRaises(ValueError):
                self.prepare(key, value)

    def test_stale(self):
        with patch("card_agent.time.monotonic", return_value=1):
            token = self.prepare("sma1", "OUT: GEN1")
        with (
            patch("card_agent.time.monotonic", return_value=92),
            self.assertRaises(ValueError),
        ):
            self.apply(token)

    def test_mismatched_readback(self):
        token = self.prepare("gen1/signal", "1000000 50 25 1")
        with self.assertRaisesRegex(ValueError, "readback"):
            self.apply(token)

    def test_adva_and_read_only(self):
        self.agent.control = False
        with self.assertRaises(ValueError):
            self.prepare("sma1", "OUT: PHC")
        self.agent.control = True
        (self.pci / "vendor").write_text("0xad5a")
        with self.assertRaises(ValueError):
            self.prepare("sma1", "OUT: PHC")

    def test_profile(self):
        data = self.agent.call("inspect", service=self.service)
        profile = lab_data.capture(data)
        self.assertEqual(profile["fields"], {"external_pps_pulse_width": "25"})
        profile["fields"]["external_pps_pulse_width"] = "63"
        self.assertEqual(
            lab_data.changes(data, profile), [("external_pps_pulse_width", "25", "63")]
        )
        profile["pci"] = ["0x0000", "0x0000"]
        with self.assertRaises(ValueError):
            lab_data.changes(data, profile)

    def test_bundle(self):
        data = self.agent.call("inspect", service=self.service)
        out = io.BytesIO()
        lab_data.bundle(out, data, [], [])
        with zipfile.ZipFile(out) as archive:
            for path in archive.namelist():
                self.assertNotIn(b"private-card-id", archive.read(path))
                self.assertNotIn(self.service.encode(), archive.read(path))

    def test_firmware(self):
        path = self.card / "example.bin"
        path.write_bytes(
            struct.pack(">4sHHIHH", b"OCPC", 0x1D9B, 0x0400, 9, 1, 0x4B37)
            + b"123456789"
        )
        self.assertIn("4b37", lab_data.firmware(path))
        with self.assertRaises(ValueError):
            lab_data.firmware(path, (0x2163, 0x1008))
        path.write_bytes(path.read_bytes()[:-1] + b"A")
        with self.assertRaises(ValueError):
            lab_data.firmware(path)

    def test_tdc(self):
        self.assertEqual(lab_data.tdc([1000, 1992, 3007], 1000), [0, -8, 7])
        with self.assertRaises(ValueError):
            lab_data.tdc([10, 9], 1000)

    def test_replay(self):
        parser = receiver.Decoder()
        frame = receiver.ubx(10, 4, b"Test receiver")
        self.assertFalse(parser.feed(frame[:4]))
        self.assertIn("Test receiver", parser.feed(frame[4:])[0])
        self.assertEqual(parser.feed(b"$ABC*40\r\n$ABC*00\r\n"), ["$ABC*40"])
        self.assertEqual(parser.bad, 1)

    def test_satellites(self):
        parser = receiver.Decoder()
        packet = receiver.ubx(
            1,
            0x35,
            bytes([0, 0, 0, 0, 1, 1, 0, 0])
            + struct.pack("<BBBbhhI", 0, 9, 42, 39, 125, 0, 8),
        )
        self.assertIn("42 dB-Hz", parser.feed(packet)[0])

    def test_simulation(self):
        simulator = lab_data.Simulator()
        data = simulator.call("inspect", service="Simulation")
        self.assertTrue(
            {"gen1/signal", "sma4", "freq3/seconds", "tod_protocol"}
            <= data["settings"].keys()
        )
        self.assertEqual(json.loads(json.dumps(data))["service"], "Simulation")

    def test_receiver_sky_stream(self):
        parser = receiver.Decoder()
        lines = []
        for octet in receiver.sample():
            lines.extend(parser.feed(bytes([octet])))
        self.assertEqual(len(parser.stars), 12)
        self.assertEqual(sum(s[-1] for s in parser.stars), 8)
        self.assertIn("Galileo 3", parser.summary)
        self.assertIn("-412 ps", lines[-1])
        self.assertFalse(parser.feed(receiver.ubx(1, 0x35, bytes([0] * 5 + [1, 0, 0]))))
        self.assertEqual(parser.bad, 1)

    def test_receiver_ram(self):
        parser = receiver.Decoder()
        for key, (ident, lo, hi) in receiver.RATES.items():
            size = 1 if ident >> 28 == 2 else 2
            self.assertEqual(
                receiver.read_rate(key)[6:-2], struct.pack("<II", 0, ident)
            )
            raw = hi.to_bytes(size, "little")
            parser.feed(receiver.ubx(6, 0x8B, struct.pack("<II", 1, ident) + raw))
            self.assertEqual(parser.rate[:2], (key, hi))
            packet = receiver.write_rate(key, lo, parser.rate)
            self.assertEqual(
                packet[6:-2],
                struct.pack("<II", 256, ident) + lo.to_bytes(size, "little"),
            )
            for value, reading in [
                (hi + 1, parser.rate),
                (lo, None),
                (lo, ("wrong", hi, 0)),
                (lo, (key, hi, -100)),
            ]:
                with self.assertRaises(ValueError):
                    receiver.write_rate(key, value, reading)

    def test_paired_tdc(self):
        path = self.card / "events.csv"
        path.write_text("start_ns,stop_ns\n100,1105\n1100,2101\n")
        self.assertEqual(
            lab_data.paired(path, 1000, 3),
            [(100, 1105, 1002, 2), (1100, 2101, 998, -2)],
        )
        path.write_text("100,101\n110,101\n")
        with self.assertRaises(ValueError):
            lab_data.paired(path, 1000, 0)

    def test_sensor_channels(self):
        data = lab_data.Simulator().call("inspect", service="Simulation")
        sample = lab_data.channels(data)
        self.assertEqual(sample["freq2 (Hz)"], 10000000)
        self.assertEqual(sample["lm75 temp1 (m°C)"], 41230)
        csv = lab_data.table([("now", sample)])
        self.assertIn("41230", csv)
        self.assertNotIn("ttyGNSS", csv)

    def test_atomic_packets(self):
        import atomic_serial

        decoder = receiver.Decoder()
        clock = decoder.clock

        def reply(body):
            response = ("[" + body + "|" + atomic_serial.check(body) + "]").encode()
            self.assertFalse(decoder.feed(response[:3]))
            return decoder.feed(response[3:])[0]

        self.assertTrue(clock.read("device?").startswith(b"{device?#01|"))
        reply("#01=MAC-SA53")
        self.assertTrue(clock.read("PpsWidth").startswith(b"{get#02,PpsWidth|"))
        self.assertFalse(decoder.feed(b"[#02=120|ZZ]"))
        with self.assertRaises(ValueError):
            clock.review("PpsWidth", 200)
        reply("#02=120")
        with self.assertRaises(ValueError):
            clock.review("PpsWidth", 123)
        plan = clock.review("PpsWidth", 200)
        self.assertTrue(
            clock.apply("PpsWidth", 200, plan).startswith(
                b"{set,PpsWidth,200}{get#03,PpsWidth|"
            )
        )
        with self.assertRaises(ValueError):
            clock.apply("PpsWidth", 200, plan)
        self.assertIn("verified", reply("#03=200"))

# SPDX-License-Identifier: MIT
import json
import math
import struct
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "studio"))
import atomic_serial
import card_agent
import device_ops as ops
import instrument_io
import lab_data
import pose
import profiles
import receiver
import sensor_hub as hub
import ubx_config as cfg


class Extended(unittest.TestCase):
    def setUp(self):
        self.sim = lab_data.Simulator()
        self.svc = "Simulation"
        self.current = self.sim.call("inspect", service=self.svc)
        self.plan = [("clock_source", "TOD", "PPS"), ("freq1/seconds", "1", "10")]
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name).resolve()

    def test_motion(self):
        frames = self.sim.call("motion", service=self.svc, address=0x4A)
        self.assertEqual(len(frames), 60)
        self.assertTrue(
            all(
                math.isclose(math.hypot(*r["quaternion"]), 1) and len(r["linear"]) == 3
                for r in frames
            )
        )
        self.assertNotEqual(frames[0]["quaternion"], frames[-1]["quaternion"])
        for packet in (
            b"",
            bytes([4, 0, 7, 0]),
            bytes([5, 0, 3, 1, 5]),
            bytes([18, 0, 3, 1, 5]) + bytes(13),
        ):
            with self.assertRaises(ValueError):
                hub.parse(packet)

    def test_motion_shutdown(self):
        sent = []
        packets = iter([bytes([4, 0, 0, 0]), bytes([10, 0, 3, 0])])
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            hub.burst(lambda: next(packets), sent.append, sleep=lambda t: None)
        self.assertEqual(
            [struct.unpack_from("<BB3xI", p, 4) for p in sent],
            [(253, 4, 50000), (253, 5, 50000), (253, 4, 0), (253, 5, 0)],
        )
        self.assertEqual([p[3] for p in sent], list(range(4)))

    def test_profile_hex_readback(self):
        name = "freq1/seconds"
        self.sim.values[name] = "0x01"
        initial = self.sim.call("inspect", self.svc)
        call = self.sim.call

        def sysfs(op, **params):
            reply = call(op, **params)
            if op == "apply":
                self.sim.values[name] = "0x0a"
            return reply

        with patch.object(self.sim, "call", side_effect=sysfs):
            final = profiles.transact(self.sim, initial, [(name, "1", "10")])
        self.assertEqual(final["values"][name], "0x0a")

    def test_transaction(self):
        final = profiles.transact(self.sim, self.current, self.plan)
        self.assertEqual(final["values"]["freq1/seconds"], "10")
        with self.assertRaises(ValueError):
            profiles.transact(self.sim, self.current, self.plan)

    def test_rollback_after_write(self):
        call = self.sim.call

        def injected(op, **kw):
            result = call(op, **kw)
            if op == "apply" and self.sim.values["freq1/seconds"] == "10":
                raise OSError("injected read failure")
            return result

        with (
            patch.object(self.sim, "call", injected),
            self.assertRaisesRegex(ValueError, "Original settings verified"),
        ):
            profiles.transact(self.sim, self.current, self.plan)
        self.assertEqual(
            {k: self.sim.values[k] for k in self.sim.settings},
            {k: self.current["values"][k] for k in self.sim.settings},
        )

    def test_transaction_concurrent_change(self):
        call = self.sim.call

        def injected(op, **kw):
            result = call(op, **kw)
            if op == "apply":
                self.sim.values["clock_source"] = "PTP"
                raise OSError("state changed")
            return result

        with (
            patch.object(self.sim, "call", injected),
            self.assertRaisesRegex(ValueError, "manually"),
        ):
            profiles.transact(self.sim, self.current, self.plan)
        self.assertEqual(self.sim.values["clock_source"], "PTP")

    def test_windows(self):
        raw = profiles.windows_export(self.current).replace(
            "<ClockSource>1", "<ClockSource>3"
        )
        self.assertEqual(profiles.load(raw, self.current), ([self.plan[0]], []))
        for bad in [
            raw.replace("<Name>", "<SchemaVersion>9</SchemaVersion><Name>"),
            "<!DOCTYPE ConfigurationProfile>" + raw,
            raw.replace(
                "<Name>", "<RequiredFpgaCoreMask>5</RequiredFpgaCoreMask><Name>"
            ),
        ]:
            with self.assertRaises(ValueError):
                profiles.load(bad, self.current)
        self.assertEqual(
            profiles.load(json.dumps(lab_data.capture(self.current)), self.current),
            ([], []),
        )

    def test_led_success(self):
        reply = ops.led_test(self.sim, self.svc, "gnss1", wait=lambda _: None)
        self.assertTrue(reply["restored"])
        self.assertEqual(len(reply["readback"]), 3)
        self.assertEqual(
            {k: self.sim.values[k] for k in self.sim.settings},
            {k: self.current["values"][k] for k in self.sim.settings},
        )

    def test_led_interruption(self):
        def fail(_):
            raise OSError("injected")

        with self.assertRaises(OSError):
            ops.led_test(self.sim, self.svc, "gnss1", wait=fail)
        self.assertEqual(
            {k: self.sim.values[k] for k in self.sim.settings},
            {k: self.current["values"][k] for k in self.sim.settings},
        )

    def test_i2c(self):
        pci = self.tmp / "devices" / "0000:01:00.0"
        storage = pci / "bus-1" / "1-0050"
        storage.mkdir(parents=True)
        (storage / "eeprom").write_bytes(bytes(range(256)))
        bus = self.tmp / "bus/i2c/devices"
        bus.mkdir(parents=True)
        (bus / "1-0050").symlink_to(storage)
        agent = card_agent.Agent(root=self.tmp)
        self.assertEqual(ops.read_bus(agent, pci, "1-0050", 16, 2), "1011")
        for base, node, size in [
            (pci, "../1-0050", 1),
            (pci, "1-0050", 257),
            (pci / "other", "1-0050", 10),
            (pci, "1-0050", 250),
        ]:
            with self.assertRaises(ValueError):
                ops.read_bus(agent, base, node, 16, size)
        for mode in ("Hex", "ASCII", "Decimal", "Binary"):
            self.assertIn(
                {"Hex": "41", "ASCII": "A", "Decimal": "065", "Binary": "01000001"}[
                    mode
                ],
                ops.dump(b"A", 0, mode),
            )

    def test_art_ioctl(self):
        def command(fd, req, buffer):
            if isinstance(buffer, bytearray):
                struct.pack_into("=I", buffer, 0, 4500)

        with patch("device_ops.fcntl.ioctl", side_effect=command) as ioctl:
            self.assertEqual(ops.bridge(9, "fine", 4500), 4500)
            self.assertEqual(
                [args.args[1] for args in ioctl.call_args_list],
                [0x40044D03, 0x80084D01],
            )
            with self.assertRaises(ValueError):
                ops.bridge(9, "fine", 4801)
            self.assertEqual(ioctl.call_count, 2)

    def test_art_persistence(self):
        with patch("device_ops.fcntl.ioctl") as command:
            self.assertEqual(len(bytes.fromhex(ops.eeprom(9, 512))), 512)
            self.assertEqual(command.call_args.args[1], 0x80084D09)
            with self.assertRaises(ValueError):
                ops.eeprom(9, 1)
            with self.assertRaises(ValueError):
                ops.save_coarse(9, 100)
            self.assertNotIn(0x4D07, [c.args[1] for c in command.call_args_list])
            self.assertEqual(ops.save_coarse(9, 0)["requested"], 0)
            command.assert_called_with(9, 0x4D07)
        self.assertEqual(len(self.sim.call("art_eeprom", self.svc, size=256)), 512)
        with self.assertRaises(ValueError):
            self.sim.call("save_coarse", self.svc, before=1)
        self.assertTrue(
            self.sim.call("save_coarse", self.svc, before=15100)["simulation"]
        )

    def test_oscillator(self):
        response = self.sim.call(
            "adjust", self.svc, field="fine", before=2410, value=2450
        )
        self.assertEqual(response["fine"], 2450)
        with self.assertRaises(ValueError):
            self.sim.call("adjust", self.svc, field="fine", before=2410, value=25)

    def test_image_readback(self):
        path = self.tmp / "image.bin"
        path.write_bytes(
            struct.pack(">4sHHIHH", b"OCPC", 0x1D9B, 0x400, 9, 1, 0x4B37) + b"123456789"
        )
        self.assertEqual(ops.rehearse(path)["start"], 4194304)
        with self.assertRaisesRegex(ValueError, "mismatch"):
            ops.rehearse(path, True)
        with self.assertRaisesRegex(ValueError, "slot"):
            ops.image(path, None, 4194304, 4194305)
        with self.assertRaisesRegex(ValueError, "mismatch"):
            ops.image(path, (1, 1), 4194304, 8388608)

    def test_flash_review_guard(self):
        pci = self.tmp / "0000:01:00.0"
        pci.mkdir()
        (pci / "vendor").write_text("0x1d9b")
        (pci / "device").write_text("0x0400")
        a = card_agent.Agent(True, root=self.tmp)
        review = {"file": "test.bin", "sha256": "a"}
        with (
            patch.object(a, "connected", return_value=(self.tmp, pci)),
            patch.object(
                ops,
                "flash_target",
                side_effect=[
                    (None, None, review),
                    (None, None, dict(review, sha256="b")),
                ],
            ),
            patch.object(ops, "program") as write,
        ):
            token = a.call("review_flash", service="test", name="test.bin")["token"]
            with self.assertRaisesRegex(ValueError, "changed"):
                a.call("flash", service="test", token=token)
            with self.assertRaisesRegex(ValueError, "again"):
                a.call("flash", service="test", token=token)
            write.assert_not_called()

    def test_pose(self):
        q = pose.axis(0, 90)
        self.assertEqual(pose.vibration((0, 9.80665, 0), q), 0)
        self.assertEqual(pose.vibration((0, 10.80665, 0), q), 1000)
        self.assertAlmostEqual(math.hypot(*pose.camera(pose.board(q))), 1)
        self.assertAlmostEqual(pose.transform(pose.board(q), (1, 0, 0))[1], 1)
        with self.assertRaises(ValueError):
            pose.unit([0] * 4)

    def test_ubx(self):
        for name, fields in cfg.GROUPS.items():
            values = {k: max(0, lo) for _, k, lo, _ in fields}
            if name == "Time pulse":
                values.update(
                    {
                        0x40050002: 1000000,
                        0x40050003: 1000000,
                        0x40050004: 100,
                        0x40050005: 100,
                    }
                )
            if name == "Signals":
                values[0x1031001F] = 1
            decoder = receiver.Decoder()
            frame = receiver.ubx(6, 0x8B, bytes([1, 0, 0, 0]) + cfg.encode(values))
            decoder.feed(frame)
            self.assertEqual(decoder.config[0], values)
            sent = cfg.configure(name, values, decoder.config)
            self.assertEqual(sent[7], 1)
            self.assertEqual(cfg.configure(name, values, decoder.config, True)[7], 7)
            self.assertTrue(sent.endswith(cfg.poll(name)))
            with self.assertRaises(ValueError):
                cfg.configure(name, values, (values, time.monotonic() - 91))
            with self.assertRaises(ValueError):
                cfg.parse(frame[6:-3])

    def test_coordinates(self):
        vals = cfg.coordinates("-37.123456789", "122.987654321", "-2.1254")
        self.assertEqual(vals[0x40030009], -371234567)
        self.assertEqual(vals[0x2003000C], -89)
        self.assertEqual(vals[0x2003000E], -54)
        self.assertEqual(cfg.parse(bytes([1, 0, 0, 0]) + cfg.encode(vals)), vals)
        with self.assertRaises(ValueError):
            cfg.coordinates("NaN", 0, 0)

    def test_rf(self):
        decoder = receiver.Decoder()
        self.assertIn(
            "antenna 2",
            decoder.feed(
                receiver.ubx(10, 0x38, bytes([0, 1, 0, 0, 0, 1, 2]) + bytes(21))
            )[0],
        )
        self.assertFalse(decoder.feed(receiver.ubx(10, 0x38, bytes([0, 3, 0, 0]))))
        self.assertEqual(decoder.bad, 1)

    def test_sa53_actions(self):
        c = atomic_serial.Clock()
        for action in ("sync", "load", "store", "ackalm"):
            c.values["device?"] = ("MAC-SA53", time.monotonic())
            self.assertTrue(c.command(action, 1).startswith(("{" + action).encode()))
            with self.assertRaises(ValueError):
                c.command(action, 1)

    def test_midi_scope(self):
        for n, name in enumerate(["Time Stick 3", "Synthesizer"]):
            node = self.tmp / f"midiC{n}D0"
            device = self.tmp / str(n)
            device.mkdir()
            (device / "product").write_text(name)
            real = device / node.name
            real.mkdir()
            node.symlink_to(real)
        self.assertEqual(
            set(instrument_io.ports(self.tmp)), {"in-midiC0D0", "out-midiC0D0"}
        )
        self.assertEqual(instrument_io.midi_bytes([240, 1, 247]), bytes([240, 1, 247]))
        with self.assertRaises(ValueError):
            instrument_io.midi_bytes([256])

import json
import math
import unittest
from unittest.mock import Mock, patch

import analysis_tools
import engine as e
import simulation


def inventory():
    clocks = [
        dict(id="/dev/ptp" + str(i), inputs=1, outputs=2, pinCount=2, maxPpb=100000)
        for i in range(2)
    ]
    ports = [
        dict(id=n, phc=clocks[i % 2]["id"], hardware=True)
        for i, n in enumerate(["eth0", "eth1", "eth2"])
    ]
    return dict(
        clocks=clocks,
        interfaces=ports,
        research=simulation.research.exists(),
        processes=[],
        tools={"ptp4l": "ptp4l", "phc2sys": "phc2sys"},
    )


class Tests(unittest.TestCase):
    def setUp(self):
        self.inv = inventory()
        self.a = "/dev/ptp0"
        self.b = "/dev/ptp1"
        self.spec = dict(role="Discipline", source=self.a, target=self.b)

    def test_measure(self):
        ref = Mock()
        ref.now.side_effect = [0, 20, 30, 34]
        dest = Mock()
        dest.now.side_effect = [1_000_000_020, 1_000_000_037]
        self.assertEqual(e.measure(ref, dest, 2, 1), (5, 4))

    def test_commands(self):
        for role in e.NET:
            a = e.validate(dict(role=role, nic="eth0", peer="eth2"), self.inv)
            cmd = e.command(a, self.inv["tools"], "/private")
            self.assertEqual(cmd[0], "ptp4l")
            if role == "Grandmaster":
                self.assertIn("--serverOnly", cmd)
                self.assertFalse(e.writes(a))
            else:
                self.assertIn("--first_step_threshold", cmd)
            if role == "Follower":
                self.assertIn("--clientOnly", cmd)
        for mode in ["PI", "LinReg"]:
            a = e.validate(dict(self.spec, engine="phc2sys", servo=mode), self.inv)
            self.assertIn(mode.lower(), e.command(a, self.inv["tools"], "/private"))
        self.assertEqual(
            e.parse("master offset -432 s2 freq +103 path delay 875"),
            dict(offset=-432, freq=103, delay=875, state="Locked"),
        )

    def test_reject(self):
        for job in [
            dict(role="Boundary", nic="eth0", peer="eth1"),
            dict(role="Follower", nic="x"),
            dict(self.spec, hz=math.inf),
            dict(self.spec, servo="IMM", engine="phc2sys"),
            dict(self.spec, source=self.b),
            dict(role="PPS output", channel=2, target=self.a),
            dict(self.spec, kp=-1),
            dict(self.spec, hz=True),
        ]:
            with self.subTest(job=job), self.assertRaises(ValueError):
                e.validate(job, self.inv)

    def test_conflicts(self):
        x = e.validate(self.spec, self.inv)
        y = e.validate(dict(self.spec, source=self.b, target=self.a), self.inv)
        for jobs in [[x, x], [x, y]]:
            with self.assertRaises(ValueError):
                e.check_conflicts(jobs)
        e.check_conflicts([x, {**y, "role": "Compare"}])
        pin = dict(role="PPS input", target=self.a, channel=0, pin=0)
        with self.assertRaises(ValueError):
            e.check_conflicts([pin, dict(pin, role="PPS output")])

    @patch("engine.inventory", side_effect=inventory)
    def test_read_only(self, inv):
        host = e.Host()
        with self.assertRaisesRegex(ValueError, "read-only"):
            host.request(dict(op="plan", jobs=[self.spec]))
        result = host.request(dict(op="plan", jobs=[dict(self.spec, role="Compare")]))
        self.assertTrue(result["ticket"])
        with self.assertRaises(ValueError):
            host.request(dict(op="start", ticket="stale"))
        inv.side_effect = None
        inv.return_value = inventory()
        inv.return_value["clocks"].pop()
        with self.assertRaisesRegex(ValueError, "changed"):
            host.request(dict(op="start", ticket=result["ticket"]))
        with self.assertRaises(ValueError):
            host.request(dict(op="start", ticket=result["ticket"]))

    def test_one_shot(self):
        for source, target, sign in [(self.a, e.SYSTEM, -1), (e.SYSTEM, self.a, 1)]:
            a = e.validate(dict(role="Align once", source=source, target=target), self.inv)
            self.assertTrue(e.writes(a))
            self.assertEqual(a["offset"], 37 * sign)
            with self.assertRaises(ValueError):
                e.check_conflicts([a, self.spec])
            clock, dest, stop = Mock(), Mock(), Mock()
            stop.is_set.return_value = False
            clock.now.return_value = 100 * 10**9
            correct = (100 + 37 * sign) * 10**9
            dest.now.return_value = correct + 100
            with patch.object(e.time, "clock_settime_ns", create=True) as step:
                e.align_once(clock, dest, a, stop)
                step.assert_called_once_with(dest.id, correct)
                dest.now.return_value += 2000000
                with self.assertRaises(ValueError):
                    e.align_once(clock, dest, a, stop)
                self.assertEqual(step.call_count, 1)

    def test_system_daemon(self):
        with patch(
            "engine.inventory", return_value={**self.inv, "processes": ["chronyd"]}
        ):
            with self.assertRaisesRegex(ValueError, "owns system"):
                e.Host(True).request(
                    dict(op="plan", jobs=[dict(self.spec, target=e.SYSTEM)])
                )

    def test_pps_abi(self):
        with patch.object(e.fcntl, "ioctl") as f:
            e.capture(9, 0, "both", True)
            self.assertEqual(f.call_args.args[1], 0x40103D0B)
            self.assertEqual(f.call_args.args[2][4], 7)
            e.periodic(9, 1, 1234, 42, 1000, True)
            self.assertEqual(f.call_args.args[1], 0x40383D0C)
            self.assertEqual(len(f.call_args.args[2]), 56)

    def test_periodic_grid(self):
        a = dict(role="PPS output", target=self.a, period=1000000, phase=250000)
        params = e.validate(a, self.inv)
        for change in (dict(period=0), dict(width=1000000), dict(phase=1000000)):
            with self.assertRaises(ValueError):
                e.validate({**a, **change}, self.inv)
        job = Mock(args=params)
        job.stop.is_set.return_value = True
        with patch.object(e, "Clock") as clk, patch.object(
            e, "pin_request", return_value=(b"", 1, 0)
        ) as pin:
            clk.return_value.now.return_value = 4123456000
            e.pin_session(job)
            arm = pin.call_args_list[2].args
            self.assertEqual(arm[3:9], (5, 124250000, 0, 0, 1000000, 0))
            self.assertEqual(pin.call_args_list[3].args[6:8], (0, 0))
        with patch.object(e, "pin_request") as pin:
            e.periodic(7, 0, 8, 0, 1200000000, True, 2500000000)
            self.assertEqual(pin.call_args.args[6:14], (2, 500000000, 0, 0, 2, 1, 200000000, 0))

    def test_exact_start(self):
        a = dict(role="PPS output", target=self.a, startSecond=9, startNsec=731)
        for change in (dict(phase=10), dict(startSecond=0), dict(startNsec=10**9)):
            with self.assertRaises(ValueError):
                e.validate({**a, **change}, self.inv)
        job = Mock(args=e.validate(a, self.inv))
        job.stop.is_set.return_value = True
        with patch.object(e, "Clock") as clk, patch.object(
            e, "pin_request", return_value=(b"", 1, 0)
        ) as pin:
            clk.return_value.now.return_value = 4123456000
            e.pin_session(job)
            self.assertEqual(pin.call_args_list[2].args[3:5], (9, 731))
            clk.return_value.now.return_value = 9100000000
            with self.assertRaises(ValueError):
                e.pin_session(job)

    def test_pin_cleanup(self):
        job = Mock(
            args=dict(
                role="PPS output", target=self.a, channel=0, pin=1, phase=0, width=1000
            )
        )
        job.stop.is_set.return_value = True
        with patch.object(e, "Clock") as clock, patch.object(
            e, "pin_request", return_value=(b"", 1, 0)
        ) as pin:
            clock.return_value.now.return_value = 1234567890
            e.pin_session(job)
            self.assertEqual(
                [c.args[1] for c in pin.call_args_list], [15, 16, 12, 12, 16]
            )
            self.assertEqual(pin.call_args.args[5], 0)
            clock.return_value.close.assert_called_once()

    def test_servos(self):
        for mode in e.MODES[1:]:
            if not self.inv["research"] and mode in ["Adaptive Kalman", "IMM"]:
                continue
            a = e.validate(dict(self.spec, servo=mode), self.inv)
            s = e.Servo(a)
            row = s.step(400, 0)
            self.assertEqual(s.step(1000, 1, True)["freq"], row["freq"])
            self.assertEqual(s.step(10, 2, True)["state"], "Holdover")
            self.assertTrue(math.isfinite(s.step(10, 3)["freq"]))
            with self.assertRaises(ValueError):
                s.step(10000000, 4)
            values = simulation.compare(dict(modes=[mode], count=100))
            self.assertEqual(values, simulation.compare(dict(modes=[mode], count=100)))
            self.assertEqual(len(values[mode]), 100)
            json.dumps(values, allow_nan=False)

    @unittest.skipUnless(simulation.research.exists(), "Requires PTPBox")
    def test_analytics(self):
        phase = [math.sin(i * 0.1) + i * 0.001 for i in range(120)]
        for method in [
            "Stability",
            "Change points",
            "Fractal analysis",
            "Entropy",
            "PI optimization",
            "Ensemble clock",
            "Dynamic modes",
            "Spectral cascade",
            "ARX response",
            "Stability atlas",
        ]:
            result = analysis_tools.analyze(
                dict(
                    method=method,
                    channels=[phase, phase[1:] + [1]],
                    period=0.1,
                    kp=0.35,
                    ki=0.025,
                )
            )
            self.assertTrue(result)
            json.dumps(result, allow_nan=False)


if __name__ == "__main__":
    unittest.main()

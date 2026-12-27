"""Time Card Studio timing host. One JSON stream, no listener, no shell commands."""

import collections
import ctypes
import errno
import json
import ipaddress
import socket
import math
import os
import platform
import re
import select
import shutil
import statistics
import struct
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from pathlib import Path

if os.name == "posix":
    import fcntl

MODES = [
    "Monitor",
    "PI",
    "Adaptive PI",
    "LinReg",
    "Kalman",
    "Adaptive Kalman",
    "IMM",
    "Null frequency",
]
ROLES = [
    "Compare",
    "Discipline",
    "Grandmaster",
    "Follower",
    "Automatic",
    "Boundary",
    "PPS input",
    "PPS output",
    "Align once",
]
NET = ROLES[2:6]
SYSTEM = "CLOCK_REALTIME"


def require(ok, why):
    if not ok:
        raise ValueError(why)


def bounded(x, lo, hi, label, integer=False):
    require(
        type(x) in (float, int) and lo <= x <= hi and (not integer or int(x) == x),
        "Invalid " + label,
    )
    return int(x) if integer else x


def read(path, fallback=""):
    try:
        return Path(path).read_text().strip()
    except OSError:
        return fallback


def tools():
    return {
        name: shutil.which(
            name,
            path=globals().get(
                "TOOL_PATH", "/usr/sbin:/usr/bin:/usr/local/sbin:/usr/local/bin"
            ),
        )
        for name in ("ptp4l", "pmc", "phc2sys", "ts2phc", "ethtool")
    }


def inventory():
    clocks, interfaces = [], []
    for d in sorted(Path("/sys/class/ptp").glob("ptp[0-9]*")):
        name = "/dev/" + d.name
        if not re.fullmatch("/dev/ptp[0-9]+", name) or not Path(name).is_char_device():
            continue
        clocks.append(
            dict(
                id=name,
                name=read(d / "clock_name"),
                writable=os.access(name, os.W_OK),
                inputs=int(read(d / "n_external_timestamps", 0)),
                outputs=int(read(d / "n_periodic_outputs", 0)),
                maxPpb=int(read(d / "max_adjustment", 0)),
                pins=[
                    dict(name=p.name, state=read(p))
                    for p in sorted((d / "pins").glob("*"))
                ],
                pinCount=int(read(d / "n_programmable_pins", 0)),
            )
        )
    et = tools()["ethtool"]
    for d in sorted(Path("/sys/class/net").glob("*")):
        if (
            not re.fullmatch("[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,14}", d.name)
            or d.name == "lo"
        ):
            continue
        data = ""
        if et:
            try:
                data = subprocess.run(
                    [et, "-T", d.name], capture_output=True, text=True, timeout=3
                ).stdout
            except (OSError, subprocess.TimeoutExpired):
                pass
        match = re.search(
            r"(?:PTP Hardware Clock|Hardware timestamp provider index):\s*(\d+)", data
        )
        ids = list((d / "device/ptp").glob("ptp*"))
        phc = (
            "/dev/ptp" + match[1]
            if match
            else "/dev/" + ids[0].name if not data and len(ids) == 1 else None
        )
        hardware = bool(
            phc
            and all(
                k in data
                for k in ("hardware-transmit", "hardware-receive", "hardware-raw-clock")
            )
        )
        interfaces.append(
            dict(
                id=d.name,
                phc=phc,
                hardware=hardware,
                link=read(d / "operstate"),
                speed=read(d / "speed"),
                mac=read(d / "address"),
            )
        )
    processes = sorted(
        {
            s
            for p in Path("/proc").glob("[0-9]*/comm")
            if (s := read(p))
            in [
                "chronyd",
                "ntpd",
                "systemd-timesyn",
                "ptp4l",
                "phc2sys",
                "ts2phc",
                "timemaster",
                "synce4l",
            ]
        }
    )
    return dict(
        host=platform.node(),
        clocks=clocks,
        interfaces=interfaces,
        tools=tools(),
        processes=processes,
        cross="precise_cross_timestamp" in globals(),
        research="AdaptiveKalman3" in globals(),
    )


def validate(job, inv):
    role = job.get("role")
    require(role in ROLES, "Unknown role")
    clocks = {c["id"]: c for c in inv["clocks"]}
    ports = {n["id"]: n for n in inv["interfaces"]}
    args = dict(role=role)

    def num(k, default, a, b, whole=False):
        args[k] = bounded(job.get(k, default), a, b, k, whole)

    def pick(k, options, default=None):
        value = job.get(k, default)
        require(value in options, "Choose an available " + k)
        args[k] = value
        return value

    if role in NET:
        nic = pick("nic", ports)
        selection = [nic]
        if role == "Boundary":
            selection.append(pick("peer", ports))
            require(selection[0] != selection[1], "Choose different boundary ports")
        hw = pick("timestamp", ["hardware", "software"], "hardware") == "hardware"
        if hw:
            require(
                all(
                    ports[n]["hardware"] and ports[n]["phc"] in clocks
                    for n in selection
                ),
                "Hardware timestamps unavailable",
            )
            require(
                len({ports[n]["phc"] for n in selection}) == 1,
                "Boundary ports must share a PHC. Use PTPBox for separate clocks.",
            )
        args["target"] = ports[nic]["phc"] if hw else SYSTEM
        pick("transport", ["UDPv4", "UDPv6", "L2"], "UDPv4")
        pick("delay", ["E2E", "P2P"], "E2E")
        num("domain", 0, 0, 255, True)
        num("priority1", 128, 0, 255, True)
        num("priority2", 128, 0, 255, True)
        num("syncLog", 0, -7, 4, True)
        num("announceLog", 1, -3, 4, True)
        num("utc", 37, 0, 100, True)
        num("asymmetry", 0, -100000000, 100000000, True)
        pick("servo", ["PI", "LinReg", "Null frequency", "Monitor"], "PI")
        require(inv["tools"]["ptp4l"], "Install LinuxPTP on the host first")
    elif role == "Align once":
        source = pick("source", [SYSTEM, *clocks])
        target = pick("target", [SYSTEM, *clocks])
        require((source == SYSTEM) != (target == SYSTEM), "Choose the system and one PHC")
        num("tai", 37, 0, 100, True)
        num("maxStep", 1000000, 1, 1000000000, True)
        args.update(offset=args["tai"] if source == SYSTEM else -args["tai"], servo="One shot")
    elif role.startswith("PPS"):
        c = clocks[pick("target", clocks)]
        channels = c["inputs" if role == "PPS input" else "outputs"]
        require(channels > 0, "Driver does not offer that PPS function")
        num("channel", 0, 0, channels - 1, True)
        if c["pinCount"]:
            num("pin", 0, 0, c["pinCount"] - 1, True)
        if role == "PPS input":
            pick("edge", ["rising", "falling", "both"], "rising")
        else:
            num("period", 1000000000, 1000, 10000000000, True)
            num("phase", 0, 0, args["period"] - 1, True)
            num("width", 0, 0, args["period"] - 1, True)
            num("startSecond", 0, 0, 9223372035, True)
            num("startNsec", 0, 0, 999999999, True)
            require(args["startSecond"] or not args["startNsec"], "Set the PHC start second")
            require(not args["startSecond"] or not args["phase"], "Use exact start or relative phase")
    else:
        options = [SYSTEM, *clocks]
        source = pick("source", options)
        target = pick("target", options)
        require(source != target, "Select two different clocks")
        num("offset", 0, -86400, 86400, True)
        num("hz", 1, 0.125, 50)
        num("reads", 5, 1, 31, True)
        pick("engine", ["Studio", "phc2sys"], "Studio")
        if role == "Compare":
            args.update(engine="Studio", servo="Monitor")
            if pick("method", ["Bracket", "PTPBox"], "Bracket") == "PTPBox":
                require(
                    inv.get("cross") and SYSTEM not in (source, target),
                    "Choose two PHCs and prepare the PTPBox clock reader",
                )
        else:
            native = args["engine"] == "phc2sys"
            if native:
                require(inv["tools"]["phc2sys"], "Install phc2sys on the host first")
            pick("servo", ["PI", "LinReg"] if native else MODES[1:], "PI")
            if args["servo"] in ["Adaptive Kalman", "IMM"]:
                require(
                    inv["research"], "Attach the PTPBox research module for this servo"
                )
            if not native:
                num(
                    "limit",
                    50000,
                    1,
                    min(
                        500000, clocks[target]["maxPpb"] if target != SYSTEM else 500000
                    ),
                )
                num("guard", 5000000, 1, 1000000000)
                num("window", 24, 3, 512, True)
                num("noise", 100, 0.001, 1e8)
                num("process", 2, 0.001, 1e6)
                num("lock", 250, 0.01, 1e9)
    if (
        args.get("servo")
        in ("PI", "Adaptive PI", "LinReg", "Kalman", "IMM", "Adaptive Kalman")
        and role != "Grandmaster"
    ):
        num("kp", 0.35, 0.001, 1)
        num("ki", 0.025, 0.00001, 0.5)
    return args


def command(a, t, folder):
    if a["role"] in NET:
        role = a["role"]
        cmd = [
            t["ptp4l"],
            "-m",
            "-q",
            "-i",
            a["nic"],
            "--uds_address",
            folder + "/ptp",
            "--uds_ro_address",
            folder + "/ro",
            "--network_transport",
            a["transport"],
            "--delay_mechanism",
            a["delay"],
            "--time_stamping",
            a["timestamp"],
            "--domainNumber",
            str(a["domain"]),
            "--priority1",
            str(a["priority1"]),
            "--priority2",
            str(a["priority2"]),
            "--logSyncInterval",
            str(a["syncLog"]),
            "--logAnnounceInterval",
            str(a["announceLog"]),
            "--utc_offset",
            str(a["utc"]),
            "--delayAsymmetry",
            str(a["asymmetry"]),
        ]
        if role == "Boundary":
            cmd += ["-i", a["peer"]]
        if role == "Follower":
            cmd += ["--clientOnly", "1"]
        if role == "Grandmaster":
            # Class 248 is truthful for a free-running, unqualified source.
            cmd += ["--serverOnly", "1", "--clockClass", "248", "--free_running", "1"]
        elif a["servo"] == "Monitor":
            cmd += ["--free_running", "1"]
        else:
            cmd += [
                "--first_step_threshold",
                "0",
                "--step_threshold",
                "0",
                "--clock_servo",
                {"PI": "pi", "LinReg": "linreg", "Null frequency": "nullf"}[a["servo"]],
            ]
            if a["servo"] == "PI":
                cmd += [
                    "--pi_proportional_const",
                    str(a["kp"]),
                    "--pi_integral_const",
                    str(a["ki"]),
                ]
        return cmd
    if a.get("engine") == "phc2sys":
        args = [
            t["phc2sys"],
            "-m",
            "-q",
            "-s",
            a["source"],
            "-c",
            a["target"],
            "-O",
            str(a["offset"]),
            "-R",
            str(a["hz"]),
            "-N",
            str(a["reads"]),
            "-E",
            a["servo"].lower(),
            "-F",
            "0",
            "-S",
            "0",
        ]
        if a["servo"] == "PI":
            args += ["-P", str(a["kp"]), "-I", str(a["ki"])]
        return args


def claims(a):
    if a["role"] in NET:
        return {"nic:" + a[k] for k in ("nic", "peer") if k in a} | {
            "port:" + a["target"]
        }
    if a["role"].startswith("PPS"):
        keys = {a["target"] + ":" + a["role"] + ":" + str(a["channel"])}
        if "pin" in a:
            keys.add(a["target"] + ":pin:" + str(a["pin"]))
        return keys
    return set()


def writes(a):
    return a["role"] in ("Discipline", "Align once") or (
        a["role"] in NET and a["role"] != "Grandmaster" and a["servo"] != "Monitor"
    )


def check_conflicts(all_jobs):
    if any(a["role"] == "Align once" for a in all_jobs):
        require(len(all_jobs) == 1, "Run one-shot alignment by itself")
    used = set()
    upstream = {}
    for a in all_jobs:
        require(
            not used.intersection(claims(a)),
            "NIC, timestamp provider or PPS channel already reserved",
        )
        used.update(claims(a))
        if writes(a):
            require(a["target"] not in upstream, "Only one writer per clock")
            upstream[a["target"]] = a.get("source")
    for dest in upstream:
        visited = set()
        while dest in upstream:
            require(dest not in visited, "Feedback loop in clock discipline")
            visited.add(dest)
            dest = upstream[dest]


class Clock:
    def __init__(self, name, control=False):
        self.fd = None
        self.id = 0
        if name != SYSTEM:
            self.fd = os.open(
                name,
                (os.O_RDWR if control else os.O_RDONLY) | os.O_CLOEXEC | os.O_NOFOLLOW,
            )
            self.id = ((~self.fd) << 3) | 3

    def now(self):
        return time.clock_gettime_ns(self.id)

    def frequency(self, ppb=None):
        require(
            platform.machine() in ("x86_64", "aarch64")
            and ctypes.sizeof(ctypes.c_long) == 8,
            "Unsupported Linux timex ABI",
        )
        # Native 64-bit Linux timex layout. ADJ_FREQUENCY only, never step a clock.
        v = ctypes.create_string_buffer(256)
        if ppb is not None:
            struct.pack_into("@I", v, 0, 2)
            struct.pack_into("@l", v, 16, round(ppb * 65.536))
        libc = ctypes.CDLL(None, use_errno=True)
        if libc.clock_adjtime(self.id, ctypes.byref(v)) < 0:
            e = ctypes.get_errno()
            raise OSError(e, os.strerror(e))
        return struct.unpack_from("@l", v, 16)[0] / 65.536

    def close(self):
        if self.fd is not None:
            os.close(self.fd)


def measure(source, target, reads, offset):
    def once():
        start = source.now()
        value = target.now()
        end = source.now()
        return end - start, value - (start + end) // 2 - offset * 1000000000

    width, delta = min(once() for _ in range(reads))
    require(0 <= width < 10000000, "Unreliable clock read bracket")
    return delta, width


def align_once(source, target, args, stop):
    delta, span = measure(source, target, 9, args["offset"])
    bound = args["maxStep"]
    require(abs(delta) + span // 2 <= bound, "Offset exceeds the one-shot limit")
    # A second bounded read rejects a clock that moved during review.
    before = source.now()
    current = target.now()
    reference = source.now()
    requested = reference + args["offset"] * 10**9
    require(0 <= reference - before < 1000000 and abs(requested - current) <= bound,
            "Clock changed before alignment")
    require(not stop.is_set(), "Alignment cancelled")
    time.clock_settime_ns(target.id, requested)
    after, width = measure(source, target, 9, args["offset"])
    return dict(state="Aligned", before=delta, offset=after, bracket=width)


class CrossReader:
    # Interpolate reference and target in the same kernel clock domain.
    def __init__(self):
        self.index = 0

    def sample(self, source, target, offset):
        extended = globals()["extended_cross_timestamp"]
        methods = [
            globals()["precise_cross_timestamp"],
            lambda fd: extended(fd, globals()["CLOCK_MONOTONIC_RAW"]),
            lambda fd: extended(fd, 0),
        ]
        while self.index < len(methods):
            read = methods[self.index]
            try:
                left = read(source.fd)
                center = read(target.fd)
                right = read(source.fd)
            except OSError as err:
                if err.errno not in (
                    errno.EINVAL,
                    errno.EOPNOTSUPP,
                    errno.ENOTTY,
                    errno.ENOSYS,
                ):
                    raise
                self.index += 1
                continue
            span = right.system_ns - left.system_ns
            require(
                0 < span <= 10000000
                and left.system_ns <= center.system_ns <= right.system_ns,
                "Unreliable cross timestamp interval",
            )
            fraction = (center.system_ns - left.system_ns) / span
            delta = (
                center.phc_minus_system_ns
                - left.phc_minus_system_ns
                - offset * 1000000000
            )
            delta -= fraction * (right.phc_minus_system_ns - left.phc_minus_system_ns)
            width = (
                center.delay_ns
                + left.delay_ns
                + fraction * (right.delay_ns - left.delay_ns)
            )
            return delta, width, center.method
        raise ValueError("No common kernel cross timestamp method. Choose Bracket.")


class Servo:
    """Positive phase means target ahead. Output is absolute frequency in ppb."""

    def __init__(self, a, initial=0):
        self.a = a
        self.initial = self.out = self.bias = initial
        self.previous = None
        self.area = 0
        self.good = 0
        self.holding = False
        self.history = collections.deque(maxlen=a["window"])
        self.p = None
        self.filter = None
        if a["servo"] == "Adaptive Kalman":
            self.filter = globals()["AdaptiveKalman3"](a["noise"], a["process"])
        if a["servo"] == "IMM":
            self.filter = globals()["InteractingMultipleModel"](a["noise"])

    def step(self, x, t, hold=False):
        a = self.a
        mode = a["servo"]
        require(
            math.isfinite(x) and abs(x) <= a["guard"],
            "Offset outside capture range. Check UTC offset and coarse synchronization.",
        )
        if hold:
            self.holding = True
            return dict(freq=self.out, state="Holdover")
        if self.holding:
            # No hidden observations during an outage. Reacquire at the last held rate.
            self.__init__(a, self.out)
        dt = t - self.previous if self.previous is not None else 1 / a["hz"]
        require(0 < dt <= max(3, 4 / a["hz"]), "Observation gap, restart acquisition")
        self.previous = t
        self.area += self.out * dt
        gain = a.get("kp", 0)
        report = {}
        if mode in ("PI", "Adaptive PI"):
            if mode == "Adaptive PI":
                gain *= min(1.0, max(0.1, abs(x) / (4 * a["noise"])))
            integral = self.bias - a["ki"] * x / dt
            raw = integral - gain * x / dt
            if not hold and abs(raw) <= a["limit"]:
                self.bias = integral
        elif mode == "LinReg":
            self.history.append((t, x - self.area))
            mt = statistics.mean(p[0] for p in self.history)
            slope = sum((p - mt) * v for p, v in self.history) / max(
                1e-15, sum((p - mt) ** 2 for p, v in self.history)
            )
            raw = -slope - gain * x / dt if len(self.history) > 1 else self.out
            report["drift"] = slope
        elif mode == "Kalman":
            if self.p is None:
                self.p = (x, -self.initial, a["noise"] ** 2, 0.0, 1e6)
            phase, slope, p, q, r = self.p
            phase += (slope + self.out) * dt
            p, q, r = (
                p + 2 * dt * q + dt * dt * r,
                q + dt * r,
                r + a["process"] ** 2 * dt,
            )
            k = p / (p + a["noise"] ** 2)
            l = q / (p + a["noise"] ** 2)
            residual = x - phase
            phase += k * residual
            slope += l * residual
            self.p = phase, slope, (1 - k) * p, (1 - k) * q, r - l * q
            raw = -slope - gain * phase / dt
            report.update(
                estimate=phase,
                innovation=residual,
                drift=slope,
                sigma=math.sqrt(max(0, (1 - k) * p)),
            )
        elif self.filter:
            result = self.filter.update(x, t, -self.out)
            report.update(
                estimate=result["phase_estimate_ns"],
                drift=result["frequency_estimate_ppb"],
                innovation=result["innovation_ns"],
                sigma=result["phase_sigma_ns"],
                regime=result.get("regime"),
            )
            raw = (
                -report["drift"] - gain * report["estimate"] / dt
                if result["measurement_accepted"]
                else self.out
            )
        elif mode == "Null frequency":
            raw = 0
        else:
            raise ValueError("Unsupported servo")
        require(math.isfinite(raw), "Invalid correction")
        if not hold:
            self.out = max(-a["limit"], min(a["limit"], raw))
        self.good = (
            self.good + 1
            if abs(x) <= a["lock"] and abs(raw) <= a["limit"] and not hold
            else 0
        )
        report.update(
            freq=self.out,
            state=(
                "Holdover"
                if hold
                else (
                    "Limited"
                    if abs(raw) > a["limit"]
                    else "Locked" if self.good >= 5 else "Acquiring"
                )
            ),
        )
        return report


def pin_request(fd, nr, fmt, *values, readback=False):
    data = bytearray(struct.pack(fmt, *values))
    ioctl = (3 if readback else 1) << 30 | len(data) << 16 | ord("=") << 8 | nr
    fcntl.ioctl(fd, ioctl, data, True)
    return struct.unpack(fmt, data)


def periodic(fd, channel, epoch, phase, width, enabled, period=1000000000):
    # PTP_PEROUT_REQUEST2. Zero period disables only the selected output.
    pin_request(
        fd,
        12,
        "=qIIqIIIIqII",
        epoch,
        phase,
        0,
        *divmod(period if enabled else 0, 10**9),
        0,
        channel,
        2 if width else 0,
        *divmod(width, 10**9),
        0,
    )


def capture(fd, channel, edge, enabled):
    flags = 1 | {"rising": 2, "falling": 4, "both": 6}[edge] if enabled else 0
    pin_request(fd, 11, "=IIII", channel, flags, 0, 0)


def pin_session(job):
    a = job.args
    clk = Clock(a["target"], True)
    fd = clk.fd
    ch = a["channel"]
    incoming = a["role"] == "PPS input"
    pin = a.get("pin")
    assigned = active = False
    pinfmt = "=64sIIIIIIII"
    try:
        if pin is not None:
            info = pin_request(
                fd, 15, pinfmt, b"", pin, 0, 0, 0, 0, 0, 0, 0, readback=True
            )
            require(info[2] == 0, "Pin in use, release its current owner first")
            pin_request(
                fd, 16, pinfmt, b"", pin, 1 if incoming else 2, ch, 0, 0, 0, 0, 0
            )
            assigned = True
        if incoming:
            capture(fd, ch, a["edge"], True)
        else:
            period = a.get("period", 10**9)
            # Both channels share a PHC epoch grid, even if armed on different cycles.
            ready = clk.now() + 10**9
            first = ((ready + period - 1) // period) * period + a["phase"]
            if a.get("startSecond"):
                first = a["startSecond"] * 10**9 + a["startNsec"]
                require(first >= ready, "Exact PHC start must be at least one second ahead")
            periodic(fd, ch, *divmod(first, 10**9), a["width"], True, period)
        active = True
        job.emit(state="Listening" if incoming else "Output armed")
        previous = None
        while not job.stop.is_set():
            if not incoming:
                job.stop.wait(0.5)
            elif select.select([fd], [], [], 0.25)[0]:
                sec, ns, _, index, flags, *_ = struct.unpack(
                    "=qIIIIII", os.read(fd, 32)
                )
                if index != ch:
                    continue
                epoch = sec * 10**9 + ns
                row = dict(
                    state="Capturing",
                    timestamp=str(epoch),
                    phase=(ns + 500000000) % 1000000000 - 500000000,
                    flags=flags,
                )
                if previous is not None:
                    row["interval"] = epoch - previous
                previous = epoch
                job.emit(**row)
    finally:
        try:
            if active:
                if incoming:
                    capture(fd, ch, a["edge"], False)
                else:
                    periodic(fd, ch, 0, 0, 0, False)
        finally:
            try:
                if assigned:
                    pin_request(fd, 16, pinfmt, b"", pin, 0, 0, 0, 0, 0, 0, 0)
            finally:
                clk.close()


def parse(line):
    event = {}
    for field, pattern in [
        ("offset", r"offset\s+([+-]?\d+)"),
        ("freq", r"freq\s+([+-]?\d+)"),
        ("delay", r"delay\s+([+-]?\d+)"),
    ]:
        match = re.search(pattern, line)
        if match:
            event[field] = int(match[1])
    state = re.search(
        r"\bto (MASTER|SLAVE|LISTENING|PASSIVE|FAULTY|UNCALIBRATED|GRAND_MASTER)\b",
        line,
    )
    if state:
        event["state"] = state[1]
    if "offset" in event:
        event["state"] = "Locked" if re.search(r"\bs[23]\b", line) else "Tracking"
    return event


class Job:
    def __init__(self, a, host):
        self.args = a
        self.id = uuid.uuid4().hex[:12]
        self.host = host
        self.stop = threading.Event()
        self.hold = False
        self.done = False
        self.state = "Starting"
        self.error = ""
        self.rows = collections.deque(maxlen=6000)
        self.n = 0
        self.folder = None
        self.thread = threading.Thread(target=self.run, daemon=True)
        self.change = None

    def emit(self, **values):
        with self.host.lock:
            self.n += 1
            if "state" in values:
                self.state = values["state"]
            self.rows.append(dict(t=time.time_ns() // 1000000, seq=self.n, **values))

    def run(self):
        try:
            with tempfile.TemporaryDirectory(prefix="studio-", dir="/tmp") as path:
                self.folder = path
                cmd = command(self.args, tools(), path)
                if cmd:
                    self.external(cmd)
                elif self.args["role"].startswith("PPS"):
                    pin_session(self)
                else:
                    self.sync()
        except Exception as exc:
            self.error = str(exc)[:512]
        finally:
            self.emit(
                state="Error" if self.error else "Stopped",
                message=self.error or "Stopped",
            )
            self.done = True

    def external(self, cmd):
        proc = subprocess.Popen(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            stdin=subprocess.DEVNULL,
            cwd=self.folder,
            env={"LC_ALL": "C", "PATH": "/usr/sbin:/usr/bin"},
            start_new_session=True,
        )
        self.process = proc
        try:
            self.emit(state="Running", message=" ".join(cmd))
            tail = collections.deque(maxlen=3)
            for raw in proc.stdout:
                line = raw.decode("utf8", "replace").strip()[:512]
                tail.append(line)
                self.emit(message=line, **parse(line))
                if self.stop.is_set():
                    break
            if not self.stop.is_set():
                raise RuntimeError("Timing daemon exited. " + " ".join(tail))
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
            proc.stdout.close()

    def sync(self):
        a = self.args
        source = Clock(a["source"])
        control = writes(a)
        target = None
        original = None
        adjusted = False
        try:
            target = Clock(a["target"], control)
            if a["role"] == "Align once":
                self.emit(**align_once(source, target, a, self.stop))
                return
            if control:
                original = target.frequency()
                require(
                    abs(original) <= a["limit"],
                    "Existing frequency exceeds configured limit",
                )
                servo = Servo(a, original)
            cross = CrossReader() if a.get("method") == "PTPBox" else None
            deadline = time.monotonic()
            while not self.stop.is_set():
                if cross:
                    delta, width, method = cross.sample(source, target, a["offset"])
                else:
                    delta, width = measure(source, target, a["reads"], a["offset"])
                    method = "Bracket"
                now = time.monotonic()
                details = dict(state="Measuring")
                if control:
                    with self.host.lock:
                        if self.change:
                            a.update(self.change)
                            self.change = None
                            servo = Servo(a, servo.out)
                    details = servo.step(delta, now, self.hold)
                    if not self.hold:
                        target.frequency(servo.out)
                        adjusted = True
                self.emit(offset=delta, bracket=width, method=method, **details)
                deadline = max(deadline + 1 / a["hz"], now)
                self.stop.wait(max(0, deadline - time.monotonic()))
        finally:
            try:
                if adjusted and original is not None:
                    target.frequency(original)
            finally:
                source.close()
                if target:
                    target.close()

    def end(self):
        self.stop.set()
        p = getattr(self, "process", None)
        if p and p.poll() is None:
            p.terminate()
        self.thread.join(5)
        require(self.done, "Stop pending. Check the timing host.")


def ntp_sample(address):
    """One read-only NTPv4 exchange using host software timestamps."""
    ip = ipaddress.ip_address(address)
    require(not (ip.is_multicast or ip.is_unspecified or ip.is_reserved or
                 str(ip) == "255.255.255.255"), "Enter a unicast NTP server address.")
    billion = 1_000_000_000
    epoch = 2_208_988_800
    scale = 1 << 32
    with socket.socket(socket.AF_INET6 if ip.version == 6 else socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.settimeout(1.5)
        sock.connect((str(ip), 123))
        req = bytearray(48)
        req[0] = 0x23
        t1 = time.time_ns()
        sec, frac = divmod(t1, billion)
        struct.pack_into("!II", req, 40, (sec + epoch) % scale, frac * scale // billion)
        sock.send(req)
        msg = sock.recv(2048)
        t4 = time.time_ns()
    require(len(msg) >= 48 and msg[0] & 7 == 4 and (msg[0] >> 3) & 7 in (3, 4)
            and msg[24:32] == req[40:48], "Unexpected NTP reply or origin timestamp.")
    require(msg[0] >> 6 != 3 and 0 < msg[1] < 16, "NTP server unsynchronized or rate limited.")

    def decode(pos):
        seconds, fraction = struct.unpack_from("!II", msg, pos)
        require(seconds or fraction, "Missing NTP timestamp.")
        era = (sec + epoch - seconds + scale // 2) // scale
        return (seconds + era * scale - epoch) * billion + (fraction * billion + scale // 2) // scale

    t2, t3 = decode(32), decode(40)
    require(t4 >= t1 and t3 >= t2 and t4 - t1 >= t3 - t2, "Inconsistent NTP exchange.")
    return dict(t=t1 / 1e6, stratum=msg[1], t1_ns=str(t1), t2_ns=str(t2),
                t3_ns=str(t3), t4_ns=str(t4))


class Host:
    def __init__(self, control=False):
        self.control = control
        self.lock = threading.RLock()
        self.jobs = {}
        self.plans = {}

    def close(self):
        pending = []
        for job in list(self.jobs.values()):
            if not job.done:
                try:
                    job.end()
                except (ValueError, OSError):
                    pending.append(job.id)
        require(not pending, "Check pending instances: " + ", ".join(pending))

    def request(self, r):
        op = r["op"]
        if op == "ntp":
            now = time.monotonic()
            require(now >= getattr(self, "next_ntp", 0), "Wait 16 seconds between NTP requests.")
            self.next_ntp = now + 16
            return ntp_sample(str(r["address"]))
        if op == "ping":
            return True
        if op == "inventory":
            return dict(**inventory(), control=self.control, servos=MODES, roles=ROLES)
        if op == "poll":
            with self.lock:
                return [
                    dict(
                        id=j.id,
                        args=j.args.copy(),
                        done=j.done,
                        state=j.state,
                        error=j.error,
                        hold=j.hold,
                        rows=[
                            row
                            for row in j.rows
                            if row["seq"] > r.get("after", {}).get(j.id, 0)
                        ][-1000:],
                    )
                    for j in self.jobs.values()
                ]
        if op in ("plan", "start"):
            inv = inventory()
            proposed = r.get("jobs")
            if op == "start":
                until, proposed, devices = self.plans.pop(
                    r.get("ticket", ""), (0, [], None)
                )
                require(
                    time.monotonic() < until, "Review the current configuration first"
                )
                require(
                    devices == (inv["clocks"], inv["interfaces"]),
                    "Inventory changed. Review again.",
                )
            require(
                isinstance(proposed, list) and 1 <= len(proposed) <= 24,
                "Choose 1 to 24 instances",
            )
            specs = [validate(a, inv) for a in proposed]
            running = [j for j in self.jobs.values() if not j.done]
            require(len(specs) + len(running) <= 32, "Too many simultaneous jobs")
            check_conflicts([j.args for j in running] + specs)
            for a in specs:
                if writes(a) and a.get("target") == SYSTEM:
                    require(
                        not set(inv["processes"]).intersection(
                            ["chronyd", "ntpd", "systemd-timesyn", "timemaster"]
                        ),
                        "Another daemon owns system time. Leave it running or arrange an explicit handoff outside Studio.",
                    )
                if a["role"] != "Compare":
                    require(
                        self.control,
                        "Host is read-only. Enable control at launch to operate hardware.",
                    )
                if a["role"] in NET or writes(a):
                    for proc in Path("/proc").glob("[0-9]*/comm"):
                        if read(proc) in (
                            "ptp4l",
                            "phc2sys",
                            "ts2phc",
                            "timemaster",
                        ) and not any(
                            getattr(getattr(j, "process", None), "pid", None)
                            == int(proc.parent.name)
                            for j in running
                        ):
                            raise ValueError(
                                "Unmanaged LinuxPTP instance detected. Review external clock ownership."
                            )
            if op == "plan":
                self.plans.clear()
                ticket = uuid.uuid4().hex
                self.plans[ticket] = (
                    time.monotonic() + 90,
                    specs,
                    (inv["clocks"], inv["interfaces"]),
                )
                return dict(
                    ticket=ticket,
                    configs=specs,
                    commands=[command(a, inv["tools"], "{private}") for a in specs],
                )
            for key in list(self.jobs):
                if len(self.jobs) + len(specs) > 64 and self.jobs[key].done:
                    del self.jobs[key]
            created = []
            try:
                for a in specs:
                    j = Job(a, self)
                    self.jobs[j.id] = j
                    j.thread.start()
                    created.append(j)
                time.sleep(0.15)
                for j in created:
                    require(not j.done or (j.args["role"] == "Align once" and not j.error),
                            j.error or "Startup failed")
            except Exception:
                for j in created:
                    j.end()
                raise
            return [j.id for j in created]
        if op == "stopAll":
            self.close()
            return True
        job = self.jobs[r["id"]]
        if op == "forget":
            require(job.done, "Stop this instance first")
            del self.jobs[job.id]
            return True
        if op == "stop":
            job.end()
            return True
        a = job.args
        require(not job.done, "Instance is stopped")
        if op == "pmc":
            require(
                a["role"] in NET and tools()["pmc"],
                "No running PTP management interface",
            )
            return subprocess.run(
                [
                    tools()["pmc"],
                    "-u",
                    "-b",
                    "0",
                    "-d",
                    str(a["domain"]),
                    "-s",
                    job.folder + "/ro",
                    "GET PORT_DATA_SET",
                    "GET CURRENT_DATA_SET",
                    "GET PARENT_DATA_SET",
                    "GET TIME_STATUS_NP",
                ],
                cwd=job.folder,
                capture_output=True,
                text=True,
                timeout=6,
                check=True,
            ).stdout[:8192]
        require(
            a.get("engine") == "Studio" and writes(a),
            "Only Studio discipline supports live tuning",
        )
        if op == "hold":
            job.hold = bool(r["value"])
            return True
        if op == "tune":
            params = {
                k: v
                for k, v in r["tuning"].items()
                if k in ("servo", "kp", "ki", "window", "noise", "process", "lock")
            }
            job.change = validate({**a, **params}, inventory())
            return True
        raise ValueError("Unknown operation")


def serve(control=False):
    host = Host(control)
    try:
        while select.select([sys.stdin], [], [], 25)[0]:
            line = sys.stdin.readline(131072)
            if not line:
                break
            try:
                result = host.request(json.loads(line))
                print(json.dumps({"result": result}, allow_nan=False), flush=True)
            except Exception as e:
                print(json.dumps({"error": str(e)[:512]}), flush=True)
    finally:
        host.close()


if __name__ == "__main__":
    serve("--control" in sys.argv)

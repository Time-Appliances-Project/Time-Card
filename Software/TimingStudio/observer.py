"""Portless PTPBox observer for a Linux timing host. Only read operations."""

import json
import os
import re
import select
import shutil
import sys
import tempfile
import threading
import time
from dataclasses import asdict
from pathlib import Path


def open_phcs():
    handles = {}
    for p in sorted(Path("/sys/class/ptp").glob("ptp*")):
        if re.fullmatch("ptp[0-9]+", p.name):
            device = Path("/dev") / p.name
            if device.is_char_device():
                try:
                    handles[str(device)] = os.open(device, os.O_RDONLY | os.O_NOFOLLOW)
                except OSError:
                    continue
    if os.geteuid() == 0:
        uid = int(os.environ.get("SUDO_UID", 0))
        gid = int(os.environ.get("SUDO_GID", 0))
        if uid <= 0 or gid <= 0:
            raise RuntimeError("Observer requires a non-root login")
        os.setgroups([])
        os.setgid(gid)
        os.setuid(uid)
    return handles


def run_observer(modules, tool_dir=None):
    handles = open_phcs()
    os.environ.clear()
    os.environ.update(PATH="/usr/bin:/usr/sbin:/bin:/sbin", LANG="C.UTF-8")
    if tool_dir:
        os.environ["PATH"] = tool_dir + ":" + os.environ["PATH"]
    with tempfile.TemporaryDirectory(prefix="timing-observer-", dir="/tmp") as scratch:
        top = Path(scratch)
        os.chdir(top)
        os.environ.update(
            HOME=scratch,
            PTPBOX_ROOT=scratch,
            PTPBOX_CONTROL=scratch + "/disabled",
            PTPBOX_LOG_DIR=scratch + "/logs",
            PTPBOX_STATE_DIR=scratch + "/runtime",
            PTPBOX_PHC_MAP=scratch + "/phcs.json",
            PTPBOX_TOPOLOGY=scratch + "/topology.json",
            PTPBOX_PHC_STORE=scratch + "/samples.sqlite3",
        )
        for name, source in modules.items():
            (top / name).write_text(source)
        sys.path.insert(0, scratch)
        import ptpbox_agent as lab

        if not shutil.which("ptp4l"):
            lab.linuxptp_version = lambda: "unavailable"
        if tool_dir:
            # The confined app cannot run host iproute2 or enumerate other
            # users' jobs. Keep live PHCs available even without that inventory.
            def namespaces():
                try:
                    return sorted(p.name for p in Path("/run/netns").iterdir())
                except OSError:
                    return []

            lab.namespaces = namespaces
            if not shutil.which("ps"):
                lab.running_processes = lambda: []
        lab.PHC_FDS.update(handles)
        rows = []
        nodes = []
        for i, path in enumerate(handles):
            identifier = "BC" + str(i + 1)
            name = Path(path).name
            port = next(
                (
                    n.name
                    for n in Path("/sys/class/net").glob("*")
                    if (n / "device/ptp" / name).exists()
                ),
                "",
            )
            rows.append(dict(id=identifier, measurement_phc=name))
            nodes.append(dict(name=identifier, ingress=port, egress=""))
        (top / "phcs.json").write_text(json.dumps(rows))
        (top / "topology.json").write_text(json.dumps(dict(nodes=nodes)))
        stop = threading.Event()
        worker = threading.Thread(
            target=lab.phc_sampler_loop, args=(stop,), daemon=True
        )
        worker.start()

        def query(request):
            if request["op"] == "ping":
                return True
            route = request["route"]
            params = request["params"]
            history = min(1800, max(1, float(params.get("history", 120))))
            since = float(params["since"]) if "since" in params else None
            limit = min(4096, max(1, int(params.get("limit", 4096))))
            return {
                "phc": lambda: lab.phc_telemetry(history, since),
                "status": lab.status,
                "config": lab.load_config,
                "interfaces": lambda: dict(
                    interfaces=[asdict(n) for n in lab.interfaces()],
                    timestamp=time.time(),
                ),
                "telemetry": lambda: lab.telemetry(history, since, limit),
                "capabilities": lab.hardware_capabilities,
                "thermal": lambda: lab.thermal_snapshot(history),
                "holdover/compensator": lambda: lab.holdover_controller_snapshot(
                    history
                ),
                "holdover/compensation": lambda: lab.holdover_compensation_snapshot(
                    history
                ),
                "system": lab.system_snapshot,
                "research": lambda: lab.research_snapshot(history),
                "holdover": lab.holdover_session_snapshot,
                "profiles": lab.profile_compliance,
                "access": lambda: dict(
                    role="viewer", may_control=False, observer_only=True
                ),
                "servo": lambda: dict(
                    supported=sorted(lab.SUPPORTED_SERVOS),
                    state=lab.load_servo_state(),
                    timestamp=time.time(),
                ),
                "experiments": lambda: dict(
                    active=lab.experiment_store().active(),
                    runs=lab.experiment_store().list(100),
                    timestamp=time.time(),
                ),
                "album": lab.album_snapshot,
            }[route]()

        try:
            while select.select([sys.stdin], [], [], 25)[0]:
                line = sys.stdin.readline(4096)
                if not line:
                    break
                try:
                    print(
                        json.dumps(
                            dict(result=query(json.loads(line))), allow_nan=False
                        ),
                        flush=True,
                    )
                except Exception as exc:
                    print(json.dumps(dict(error=str(exc)[:240])), flush=True)
        finally:
            stop.set()
            worker.join(timeout=3)
            os.chdir("/")

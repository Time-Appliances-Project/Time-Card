"""Loopback UI for a local or SSH-connected Linux timing host."""

import argparse
import contextlib
import http.server
import json
import mimetypes
import os
import re
import secrets
import shlex
import signal
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request
import webbrowser
from http.cookies import SimpleCookie
from pathlib import Path

from analysis_tools import analyze, box_capture
from simulation import compare

ROOT = Path(__file__).resolve().parent
VENDOR = ROOT / "vendor"
ORIGIN = "https://api.ispcs.app/v1/timestick/firmware/"


class Direct(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        raise ValueError("Unexpected firmware redirect")


def firmware(params):
    if "digest" in params:
        digest = params["digest"]
        if not re.fullmatch("[0-9a-f]{64}", digest):
            raise ValueError("Invalid release identifier")
        path = "releases/" + digest + "/package"
        limit = 5 * 1024 * 1024
    else:
        if set(params) != {
            "model",
            "chip",
            "hardwareRevision",
            "imageABI",
            "purpose",
            "channel",
            "after",
        } or not (
            params["model"] == "TimeStick3"
            and params["chip"] == "AX88279A"
            and params["purpose"] in ["persistent", "volatile-ram"]
            and params["channel"] in ["stable", "beta"]
            and type(params["after"]) is int
            and 0 <= params["after"] < 2**32
            and all(
                re.fullmatch("[A-Za-z0-9._-]{1,64}", params[k])
                for k in ["hardwareRevision", "imageABI"]
            )
        ):
            raise ValueError("Invalid firmware query")
        path = "catalog?" + urllib.parse.urlencode(params)
        limit = 1024 * 1024
    if sys.platform == "darwin":
        # Use the system TLS trust store, including current Apple root updates.
        result = subprocess.run(
            [
                "/usr/bin/curl",
                "-q",
                "--proto",
                "=https",
                "--max-time",
                "15",
                "--fail",
                "--silent",
                "--show-error",
                "--max-filesize",
                str(limit),
                ORIGIN + path,
            ],
            capture_output=True,
            check=True,
            timeout=18,
        )
        data = result.stdout
    else:
        request = urllib.request.Request(
            ORIGIN + path, headers={"User-Agent": "TimeCardStudio/1.56.3"}
        )
        with urllib.request.build_opener(Direct()).open(request, timeout=15) as res:
            data = res.read(limit + 1)
    if len(data) > limit:
        raise ValueError("Release exceeds download limit")
    return data


class Connection:
    def __init__(self, opt, observer=False):
        self.observer = observer
        self.opt = opt
        self.lock = threading.Lock()
        self.process = None
        self.last = 0
        self.generation = 0
        self.closing = False
        threading.Thread(target=self.keepalive, daemon=True).start()

    def open(self):
        opt = self.opt
        command = [
            "/usr/bin/python3" if opt.ssh or not os.environ.get("SNAP") else sys.executable,
            "-I",
            "-u",
            "-c",
            'import sys,os;n=int(sys.argv[1]);buf=bytearray()\nwhile len(buf)<n:\n b=os.read(0,n-len(buf))\n if not b: raise EOFError\n buf.extend(b)\nexec(compile(buf, "studio_host", "exec"))',
        ]
        research = VENDOR / "research.py"
        code = "import sys;sys.modules['timing_host']=sys.modules['__main__'];__name__='timing_host'\n"
        if research.exists():
            code += "exec(" + repr(research.read_text(encoding="utf-8")) + ")\n"
        reader = VENDOR / "cross.py"
        if reader.exists():
            code += "exec(" + repr(reader.read_text(encoding="utf-8")) + ")\n"
        if opt.tool_dir:
            code += (
                "TOOL_PATH=" + repr(str(opt.tool_dir) + ":/usr/sbin:/usr/bin") + "\n"
            )
        code += (
            (ROOT / "engine.py").read_text(encoding="utf-8") + "\nserve(" + repr(opt.control) + ")\n"
        )
        if self.observer:
            modules = {
                f.name: f.read_text(encoding="utf-8") for f in (VENDOR / "observer").glob("*.py")
            }
            modules["ptpbox_research.py"] = research.read_text(encoding="utf-8")
            code = (
                (ROOT / "observer.py").read_text(encoding="utf-8")
                + "\nrun_observer("
                + repr(modules)
                + ","
                + repr(opt.tool_dir)
                + ")\n"
            )
        blob = code.encode()
        command.append(str(len(blob)))
        if opt.sudo:
            command = ["sudo", "-n", "--", *command]
        direct = None
        if opt.ssh and sys.platform == "win32":
            import ssh_channel

            direct = ssh_channel.connect(opt.ssh, shlex.join(command))
        if opt.ssh and direct is None:
            command = [
                "ssh",
                "-T",
                "-o",
                "BatchMode=yes",
                "-o",
                "ConnectTimeout=6",
                "-o",
                "StrictHostKeyChecking=yes",
                "-o",
                "ClearAllForwardings=yes",
                "-o",
                "ServerAliveInterval=8",
                "-o",
                "ServerAliveCountMax=2",
                "--",
                opt.ssh,
                shlex.join(command),
            ]
        self.process = direct or subprocess.Popen(
            command,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        try:
            self.process.stdin.write(blob)
            self.process.stdin.flush()
        except OSError:
            self.process.terminate()
            raise
        self.generation += 1

    def request(self, p):
        with self.lock:
            if not self.process or self.process.poll() is not None:
                if p["op"] != "inventory":
                    raise ValueError(
                        "Host disconnected. Refresh inventory. Operations are never replayed."
                    )
                if self.process:
                    self.close_worker()
                self.open()
            return self.exchange(p)

    def exchange(self, p):
        self.process.stdin.write(json.dumps(p, allow_nan=False).encode() + b"\n")
        self.process.stdin.flush()
        line = self.process.stdout.readline()
        if not line:
            raise ValueError("Timing host stopped. Check the SSH login and PHC access.")
        result = json.loads(line)
        if "error" in result:
            raise ValueError(result["error"])
        return result["result"]

    def keepalive(self):
        while not self.closing:
            time.sleep(7)
            with self.lock, contextlib.suppress(Exception):
                if self.process and self.process.poll() is None:
                    self.exchange({"op": "ping"})

    def close(self):
        self.closing = True
        self.close_worker()

    def close_worker(self):
        if self.process:
            with contextlib.suppress(OSError):
                self.process.stdin.close()
            try:
                self.process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                self.process.terminate()


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send(self, body, kind="application/json", status=200):
        if kind == "application/json":
            body = json.dumps(body, allow_nan=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Length", str(len(body)))
        if not self.server.box:
            self.send_header(
                "Content-Security-Policy",
                "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self' blob:; object-src 'none'; base-uri 'none'; frame-ancestors 'self'; frame-src 'self' http://127.0.0.1:"
                + str(self.server.server_port + 1),
            )
        self.end_headers()
        self.wfile.write(body)

    def local(self):
        return self.headers.get("Host") == "127.0.0.1:" + str(self.server.server_port)

    def valid(self):
        if not self.local():
            return False
        opt = self.server.options
        if not opt.native:
            return True
        cookies = SimpleCookie()
        cookies.load(self.headers.get("Cookie", ""))
        item = cookies.get("studio" + str(opt.port))
        return item is not None and secrets.compare_digest(item.value, opt.session)

    def do_GET(self):
        opt = self.server.options
        if (
            opt.native
            and not self.server.box
            and self.local()
            and self.path.startswith("/start/")
        ):
            with opt.bootstrap_lock:
                if opt.bootstrap and secrets.compare_digest(
                    self.path, "/start/" + opt.bootstrap
                ):
                    opt.bootstrap = None
                    self.send_response(303)
                    self.send_header("Cache-Control", "no-store")
                    self.send_header("Referrer-Policy", "no-referrer")
                    self.send_header(
                        "Set-Cookie",
                        f"studio{opt.port}={opt.session}; HttpOnly; SameSite=Strict; Path=/",
                    )
                    self.send_header("Location", "/?native=1")
                    self.end_headers()
                    return
        if not self.valid():
            return self.send_error(403)
        path = urllib.parse.urlsplit(self.path).path.lstrip("/")
        if self.server.box and path.startswith("api/") and self.server.observer:
            if self.headers.get("Sec-Fetch-Site", "same-origin") not in (
                "none",
                "same-origin",
            ):
                return self.send_error(403)
            try:
                query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
                params = {
                    k: v[0][:40]
                    for k, v in query.items()
                    if k in ("history", "since", "limit")
                }
                if not re.fullmatch(r"api/[a-z/]{1,48}", path):
                    raise ValueError("Invalid observer path")
                return self.send(
                    self.server.observer.request(
                        dict(op="inventory", route=path[4:], params=params)
                    )
                )
            except (OSError, ValueError, TypeError) as exc:
                return self.send(dict(error=str(exc)), status=400)
        base = VENDOR / "ptpbox" if self.server.box else ROOT / "web"
        if (
            self.server.box
            and path == "standalone/index.html"
            and "agent"
            not in urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        ):
            return self.send_error(400)
        if not self.server.box and (
            path.startswith("stick/") or path == "firmware.mjs"
        ):
            base = VENDOR
        file = (base / (path or "index.html")).resolve()
        if not file.is_relative_to(base.resolve()) or not file.is_file():
            return self.send_error(404)
        kind = (
            "text/javascript"
            if file.suffix in (".mjs", ".js")
            else mimetypes.guess_type(str(file))[0]
        )
        self.send(file.read_bytes(), kind or "application/octet-stream")

    def do_POST(self):
        if (
            self.server.box
            or not self.valid()
            or self.headers.get("Origin") != "http://" + self.headers["Host"]
            or self.headers.get("X-Studio") != "timing"
        ):
            return self.send_error(403)
        try:
            size = int(self.headers["Content-Length"])
            if not 0 < size < 120000:
                raise ValueError("Request too large")
            body = json.loads(self.rfile.read(size))
            if self.path == "/firmware":
                return self.send(firmware(body), "application/octet-stream")
            if self.path != "/api":
                raise ValueError("Unknown path")
            if body["op"] == "features":
                return self.send(
                    dict(
                        box=(VENDOR / "ptpbox/standalone/index.html").exists(),
                        research=(VENDOR / "research.py").exists(),
                        stick=(VENDOR / "stick/timestick-api.js").exists(),
                        firmware=(VENDOR / "firmware.mjs").exists(),
                        observer=bool(self.server.observer),
                        agent=self.server.options.agent,
                        host=self.server.options.ssh or "local",
                    )
                )
            if body["op"] == "research":
                return self.send(dict(result=analyze(body)))
            if body["op"] == "phc" and self.server.observer:
                data = self.server.observer.request(
                    dict(
                        op="inventory",
                        route="phc",
                        params={"history": 60, "since": float(body.get("since", 0))},
                    )
                )
                return self.send(dict(result=data["clocks"]))
            if body["op"] == "phc":
                return self.send(
                    dict(
                        result=box_capture(
                            self.server.options.agent, body.get("since", 0), Direct
                        )
                    )
                )
            if body["op"] == "simulate":
                return self.send(dict(result=compare(body)))
            if self.server.options.offline:
                raise ValueError(
                    "Offline mode. Use the signal generators or replay an exported session."
                )
            result = self.server.backend.request(body)
            self.send(dict(result=result))
        except (
            ValueError,
            KeyError,
            OSError,
            TypeError,
            ArithmeticError,
            IndexError,
            subprocess.SubprocessError,
        ) as exc:
            self.send({"error": str(exc)[:420]}, status=400)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--ssh")
    parser.add_argument(
        "--control",
        action="store_true",
        help="Allow reviewed hardware operations for this session",
    )
    parser.add_argument(
        "--sudo", action="store_true", help="Use sudo -n for the Linux worker only"
    )
    parser.add_argument(
        "--observe",
        action="store_true",
        help="Read PTPBox telemetry over the existing SSH host configuration",
    )
    parser.add_argument("--offline", action="store_true")
    parser.add_argument("--port", type=int, default=18420)
    parser.add_argument(
        "--tool-dir", help="Trusted host directory of LinuxPTP binaries"
    )
    parser.add_argument(
        "--agent", default="http://127.0.0.1:8090", help="Trusted PTPBox endpoint"
    )
    parser.add_argument(
        "--native",
        action="store_true",
        help="Private Studio session, tied to parent standard input",
    )
    parser.add_argument("--open", action="store_true")
    opt = parser.parse_args()
    if opt.ssh and not re.fullmatch(r"[a-zA-Z0-9_][a-zA-Z0-9_@.:-]{0,180}", opt.ssh):
        parser.error("Use an SSH host or alias")
    if not opt.ssh and not sys.platform.startswith("linux"):
        opt.offline = True
    if opt.tool_dir and not re.fullmatch(r"/[A-Za-z0-9_./-]+", opt.tool_dir):
        parser.error("Specify an absolute LinuxPTP directory")
    agent = urllib.parse.urlsplit(opt.agent)
    if (
        agent.scheme not in ("https", "http")
        or not agent.hostname
        or agent.username
        or agent.password
        or agent.fragment
        or agent.query
    ):
        parser.error("Use a trusted HTTP(S) agent address without credentials")
    if opt.native:
        if opt.open:
            parser.error("Native sessions are private")
        opt.bootstrap = secrets.token_hex(32)
        opt.session = secrets.token_hex(32)
        opt.bootstrap_lock = threading.Lock()
    if opt.observe and (
        opt.offline or not (VENDOR / "observer/ptpbox_agent.py").exists()
    ):
        parser.error(
            "The observer requires a Linux timing host and prepared PTPBox bundle"
        )
    with contextlib.ExitStack() as stack:
        for attempt in range(32):
            if opt.native:
                opt.port = 49152 + secrets.randbelow(16382)
            try:
                with contextlib.ExitStack() as resources:
                    servers = [
                        resources.enter_context(
                            http.server.ThreadingHTTPServer(
                                ("127.0.0.1", opt.port + delta), Handler
                            )
                        )
                        for delta in (0, 1)
                    ]
                    stack.enter_context(resources.pop_all())
                break
            except OSError:
                if not opt.native or attempt == 31:
                    raise
        if opt.observe:
            opt.agent = f"http://127.0.0.1:{opt.port+1}"
        observer = Connection(opt, True) if opt.observe else None
        backend = Connection(opt)
        for i, server in enumerate(servers):
            server.box = bool(i)
            server.options = opt
            server.backend = backend
            server.observer = observer
        server, box = servers
        threading.Thread(target=box.serve_forever, daemon=True).start()
        url = f"http://127.0.0.1:{opt.port}/"
        if opt.native:

            def follow_parent():
                sys.stdin.buffer.read(1)
                server.shutdown()

            threading.Thread(target=follow_parent, daemon=True).start()
            print(url + "start/" + opt.bootstrap, flush=True)
        else:
            print(url, "Control enabled" if opt.control else "Read only", flush=True)
        if opt.open:
            webbrowser.open(url)
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
        try:
            server.serve_forever(poll_interval=0.15)
        except KeyboardInterrupt:
            pass
        finally:
            box.shutdown()
            backend.close()
            if observer:
                observer.close()

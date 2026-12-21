"""Exercise the exact process, session and shutdown contract used by both clients."""
from http.cookiejar import CookieJar
import json
from pathlib import Path
import subprocess
import sys
import unittest
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import build_opener, HTTPCookieProcessor, ProxyHandler, Request


class NativeSession(unittest.TestCase):
    def test_private_session_lifecycle(self):
        root = Path(__file__).resolve().parents[1]
        with subprocess.Popen(
            [sys.executable, "-B", str(root / "studio.py"), "--native", "--offline"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        ) as child:
            try:
                bootstrap = child.stdout.readline().decode().strip()
                url = urlsplit(bootstrap)
                self.assertEqual(url.hostname, "127.0.0.1")
                base = "http://" + url.netloc
                outsider = build_opener(ProxyHandler({}))
                cookies = CookieJar()
                client = build_opener(ProxyHandler({}), HTTPCookieProcessor(cookies))
                with client.open(bootstrap, timeout=5) as view:
                    self.assertEqual(view.url, base + "/?native=1")
                self.assertTrue(next(iter(cookies)).has_nonstandard_attr("HttpOnly"))
                for path in (bootstrap, base, f"http://127.0.0.1:{url.port+1}/"):
                    with self.assertRaises(HTTPError) as error:
                        outsider.open(path, timeout=5)
                    self.assertEqual(error.exception.code, 403)
                req = Request(base + "/api", b'{"op":"features"}', {"X-Studio": "timing"})
                with self.assertRaises(HTTPError) as error:
                    client.open(req, timeout=5)
                self.assertEqual(error.exception.code, 403)
                req.add_header("Origin", base)
                with client.open(req, timeout=5) as response:
                    self.assertEqual(json.load(response)["host"], "local")
            finally:
                child.stdin.close()
                try:
                    self.assertEqual(child.wait(timeout=5), 0)
                except subprocess.TimeoutExpired:
                    child.kill()
                    raise

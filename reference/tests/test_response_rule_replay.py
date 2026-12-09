"""Exercise direct and proxied calls against a loopback fixture."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import threading
import time
import unittest
import uuid


ENGINE = os.environ.get("TRAFFICLAB_MITMDUMP")
ADDON = Path(__file__).resolve().parents[1] / "desktop_addon.py"


class Origin(BaseHTTPRequestHandler):
    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        body = b'{"source":"origin"}'
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


@unittest.skipUnless(ENGINE, "Set TRAFFICLAB_MITMDUMP to run the response-rule replay test")
class ResponseRuleReplayTests(unittest.TestCase):
    def test_explicit_proxy_applies_saved_and_edited_response(self):
        server = ThreadingHTTPServer(("127.0.0.1", 0), Origin)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)

        with tempfile.TemporaryDirectory(prefix="trafficlab-rule-replay-") as directory:
            root = Path(directory)
            overrides = root / "overrides.json"
            rule = dict(id=str(uuid.uuid4()), enabled=True, host="127.0.0.1", method="POST",
                        pattern=r"^/mock/items/(?:\?.*)?$", status=404,
                        contentType="application/json", body="{}",
                        capturedOrigin={"scheme": "http", "port": server.server_port})

            def write_rule():
                pending = overrides.with_suffix(".tmp")
                pending.write_text(json.dumps([rule]))
                pending.replace(overrides)

            write_rule()
            with socket.socket() as listener:
                listener.bind(("127.0.0.1", 0))
                port = listener.getsockname()[1]
            environment = os.environ.copy()
            environment.update(TRAFFICLAB_RESPONSE_OVERRIDES=str(overrides),
                               TRAFFICLAB_CAPTURE_DOMAINS="127.0.0.1")
            with (root / "engine.log").open("w+") as log, subprocess.Popen([
                ENGINE, "--listen-host", "127.0.0.1", "--listen-port", str(port),
                "--set", f"confdir={root / 'ca'}", "--set", "connection_strategy=lazy", "-s", str(ADDON)
            ], env=environment, stdout=log, stderr=log) as proxy:
                try:
                    for _ in range(100):
                        try:
                            with socket.create_connection(("127.0.0.1", port), timeout=.1):
                                break
                        except OSError:
                            self.assertIsNone(proxy.poll(), "Proxy exited before it was ready")
                            time.sleep(.05)
                    else:
                        self.fail("Proxy did not become ready")

                    def request(route, proxied):
                        options = ["--noproxy", "*"]
                        if proxied:
                            options = ["--proxy", f"http://127.0.0.1:{port}", "--noproxy", ""]
                        output = subprocess.check_output([
                            "/usr/bin/curl", "-q", "--max-time", "5", "--compressed", "--silent", "--show-error",
                            "--request", "POST", "--data-raw", "synthetic",
                            "--write-out", "\n%{http_code}", *options,
                            f"http://127.0.0.1:{server.server_port}{route}"
                        ], text=True, env=environment | {"NO_PROXY": "*"})
                        body, status = output.rsplit("\n", 1)
                        return int(status), json.loads(body)

                    self.assertEqual(request("/mock/items/?id=42", False), (200, {"source": "origin"}))
                    self.assertEqual(request("/mock/items/?id=42", True), (404, {}))
                    self.assertEqual(request("/mock/items?id=42", True), (200, {"source": "origin"}))
                    rule.update(status=418, body='{"source":"edited"}')
                    write_rule()
                    self.assertEqual(request("/mock/items/?id=42", True), (418, {"source": "edited"}))
                    log.seek(0)
                    captures = [json.loads(line[7:]) for line in log if line.startswith("TLFLOW ")]
                    self.assertTrue(any(event["status"] == 418 and event["responseOverrideID"] == rule["id"]
                                        for event in captures))
                finally:
                    if proxy.poll() is None:
                        proxy.terminate()
                        try:
                            proxy.wait(timeout=5)
                        except subprocess.TimeoutExpired:
                            proxy.kill()

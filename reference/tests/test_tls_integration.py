"""Real mitmproxy HTTPS tests; no OS trust, hosts or system proxy changes."""
import contextlib
import copy
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import unittest

from trafficlab.config import LabError, plan
from trafficlab.launcher import build_environment, launch, probe
from test_contract import config


ENGINE = os.environ.get("TRAFFICLAB_MITMDUMP")
ADDON = Path(__file__).resolve().parents[1] / "desktop_addon.py"


@unittest.skipUnless(ENGINE, "Set TRAFFICLAB_MITMDUMP to run real HTTPS tests")
class TLSIntegrationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix="trafficlab-real-tls-")
        cls.root = Path(cls.tmp.name)
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0)); cls.port = s.getsockname()[1]
        cls.proxy = f"http://127.0.0.1:{cls.port}"
        cls.log = (cls.root / "engine.log").open("w+")
        cls.engine = subprocess.Popen([
            ENGINE, "--listen-host", "127.0.0.1", "--listen-port", str(cls.port),
            "--set", f"confdir={cls.root / 'ca'}", "--set", "connection_strategy=lazy",
            "--set", "upstream_cert=false", "-s", str(ADDON)
        ], stdout=cls.log, stderr=cls.log, start_new_session=True)
        cls.ca = cls.root / "ca/mitmproxy-ca-cert.pem"
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            if cls.engine.poll() is not None:
                cls.log.seek(0); raise RuntimeError(cls.log.read())
            try:
                with socket.create_connection(("127.0.0.1", cls.port), timeout=0.1):
                    if cls.ca.exists(): return
            except OSError: pass
            time.sleep(0.05)
        cls.tearDownClass()
        raise RuntimeError("mitmdump did not become ready")

    @classmethod
    def tearDownClass(cls):
        if cls.engine.poll() is None:
            os.killpg(cls.engine.pid, signal.SIGTERM)
            cls.engine.wait(timeout=5)
        cls.log.close(); cls.tmp.cleanup()

    def setUp(self):
        self.case = tempfile.TemporaryDirectory(dir=self.root, prefix="case-")
        self.cwd = Path(self.case.name)
        self.data = config(self.cwd)
        self.path = self.cwd / "project.json"
        self.base = {"PATH": os.environ.get("PATH", "/usr/bin:/bin")}

    def tearDown(self): self.case.cleanup()

    def make_plan(self):
        self.path.write_text(json.dumps(self.data))
        return plan(self.path)

    def test_actual_python_ca_and_proxy_injection_then_custom_command(self):
        marker = self.cwd / "result.json"
        self.data["commands"][0]["argv"] = [sys.executable, "-c",
            "import os,pathlib,json; pathlib.Path('result.json').write_text(json.dumps({"
            "'proxy':os.environ['HTTPS_PROXY'],'ca':pathlib.Path(os.environ['SSL_CERT_FILE']).is_file(),"
            "'run':os.environ['TRAFFICLAB_RUN_ID']}))"]
        events = []
        code = launch(self.make_plan(), self.ca, self.proxy, report=events.append, base=self.base)
        self.assertEqual(code, 0)
        result = json.loads(marker.read_text())
        self.assertEqual(result["proxy"], self.proxy)
        self.assertTrue(result["ca"])
        self.assertEqual(len(result["run"]), 48)
        self.assertEqual(events[-1]["state"], "finished")

    def test_actual_curl_trust_probe(self):
        c = self.data["commands"][0]
        c["runtime"] = {"kind": "curl", "executable": "/usr/bin/curl"}
        c["argv"] = ["/usr/bin/true"]
        self.assertEqual(launch(self.make_plan(), self.ca, self.proxy, base=self.base), 0)

    def test_actual_node_trust_probe(self):
        node = shutil.which("node")
        if node is None: self.skipTest("Node unavailable")
        c = self.data["commands"][0]
        c["runtime"] = {"kind": "node", "executable": node}
        c["argv"] = ["/usr/bin/true"]
        self.assertEqual(launch(self.make_plan(), self.ca, self.proxy, base=self.base), 0)

    def test_wrong_ca_blocks_command(self):
        # System public roots do not trust the unique mitmproxy CA.
        marker = self.cwd / "should-not-exist"
        self.data["commands"][0]["argv"] = [sys.executable, "-c", f"open({str(marker)!r},'w').close()"]
        system_ca = Path("/etc/ssl/cert.pem")
        with self.assertRaises(LabError) as error:
            launch(self.make_plan(), system_ca, self.proxy, base=self.base)
        self.assertEqual(error.exception.code, "PROBE_FAILED")
        self.assertFalse(marker.exists())

    def test_disabled_tls_environment_blocks_command(self):
        with self.assertRaises(LabError):
            launch(self.make_plan(), self.ca, self.proxy,
                   base=self.base | {"NODE_TLS_REJECT_UNAUTHORIZED": "0"})

    def test_shell_multiline_and_exit_code(self):
        c = self.data["commands"][0]; del c["argv"]
        c.update(mode="shell", shell="/bin/zsh", script="printf '%s' 'a b' | tr a A > output\nexit 7")
        self.assertEqual(launch(self.make_plan(), self.ca, self.proxy, base=self.base), 7)
        self.assertEqual((self.cwd / "output").read_text(), "A b")

    def test_timeout_cleans_up_process_group(self):
        c = self.data["commands"][0]; del c["argv"]
        c.update(mode="shell", shell="/bin/zsh", script="sleep 120 &\necho $! > child.pid\nwait", timeoutSeconds=1)
        with self.assertRaises(LabError) as error:
            launch(self.make_plan(), self.ca, self.proxy, base=self.base)
        self.assertEqual(error.exception.code, "COMMAND_TIMEOUT")
        pid = int((self.cwd / "child.pid").read_text())
        time.sleep(0.1)
        # A reaped process is absent; a transient zombie is also not running work.
        status = subprocess.run(["/bin/ps", "-p", str(pid), "-o", "stat="], capture_output=True, text=True).stdout.strip()
        self.assertTrue(not status or status.startswith("Z"), status)


if __name__ == "__main__": unittest.main()

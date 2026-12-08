import importlib.util
import json
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "mcp_server.py"
spec = importlib.util.spec_from_file_location("trafficlab_mcp", SCRIPT)
mcp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mcp)


class MCPTests(unittest.TestCase):
    def setUp(self):
        self.server = mcp.MCPServer("/tmp/trafficlab-no-such-socket")

    def request(self, method, params=None):
        return self.server.handle({"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}})

    def ready(self):
        self.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "test", "version": "1"}})
        self.server.handle({"jsonrpc": "2.0", "method": "notifications/initialized"})

    def test_initialization_is_required(self):
        self.assertEqual(self.request("tools/list")["error"]["code"], -32002)
        self.ready()
        result = self.request("tools/list")["result"]["tools"]
        self.assertEqual(len(result), 9)
        self.assertNotIn("project_run", [t["name"] for t in result])

    def test_protocol_and_notifications(self):
        response = self.request("initialize", {"protocolVersion": "2099-01-01"})
        self.assertEqual(response["result"]["protocolVersion"], "2025-06-18")
        self.assertIsNone(self.server.handle({"jsonrpc": "2.0", "method": "notifications/initialized"}))
        self.assertEqual(self.request("ping")["result"], {})

    def test_invalid_arguments_never_reach_bridge(self):
        self.ready()
        for arguments in ({"limit": True}, {"limit": 201}, {"status": "anything"}, {"shell": "touch x"}):
            response = self.request("tools/call", {"name": "traffic_search", "arguments": arguments})
            self.assertEqual(response["error"]["code"], -32602)

    def test_missing_app_returns_tool_error(self):
        self.ready()
        result = self.request("tools/call", {"name": "app_status"})["result"]
        self.assertTrue(result["isError"])
        self.assertIn("Open the app", result["content"][0]["text"])

    def test_inspect_requires_an_id(self):
        self.ready()
        self.assertEqual(self.request("tools/call", {"name": "traffic_inspect"})["error"]["code"], -32602)

    def test_socket_roundtrip_preserves_arguments(self):
        with tempfile.TemporaryDirectory(prefix="tl-") as folder:
            path = str(Path(folder) / "mcp.sock")
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener:
                listener.bind(path); listener.listen(1)
                def reply():
                    connection, _ = listener.accept()
                    with connection:
                        data = b""
                        while b"\n" not in data: data += connection.recv(4096)
                        request = json.loads(data)
                        response = {"result": {"method": request["method"], "arguments": request["arguments"]}}
                        connection.sendall(json.dumps(response).encode() + b"\n")
                thread = threading.Thread(target=reply); thread.start()
                self.server.path = path
                self.ready()
                response = self.request("tools/call", {"name": "traffic_search", "arguments": {"query": "결제", "limit": 10}})
                payload = json.loads(response["result"]["content"][0]["text"])
                self.assertEqual(payload["arguments"], {"query": "결제", "limit": 10})
                thread.join(timeout=2)

    def test_stdio_has_only_mcp_json_and_no_notification_response(self):
        requests = [
            {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"}
        ]
        result = subprocess.run([sys.executable, str(SCRIPT)], input="\n".join(map(json.dumps, requests)) + "\n",
                                text=True, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0)
        lines = [json.loads(line) for line in result.stdout.splitlines()]
        self.assertEqual([line["id"] for line in lines], [1, 2])
        self.assertEqual(len(lines[1]["result"]["tools"]), 9)

    def test_invalid_json_does_not_crash_stdio(self):
        result = subprocess.run([sys.executable, str(SCRIPT)], input="not-json\n", text=True,
                                capture_output=True, timeout=5)
        self.assertEqual(json.loads(result.stdout)["error"]["code"], -32700)


if __name__ == "__main__": unittest.main()

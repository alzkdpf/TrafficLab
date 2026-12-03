"""TrafficLab-owned addon using only mitmproxy's public HTTP hook API.

Run with connection_strategy=lazy and upstream_cert=false so the reserved
.invalid probe host never needs a real DNS or upstream connection.
"""
import json
import re
from mitmproxy import http


def request(flow: http.HTTPFlow):
    if flow.request.pretty_host != "trafficlab-probe.invalid":
        return
    if flow.request.scheme != "https" or not re.fullmatch(r"/[0-9a-f]{48}", flow.request.path):
        flow.response = http.Response.make(400, b"Invalid probe")
        return
    body = json.dumps({"service": "trafficlab-probe", "nonce": flow.request.path[1:]}).encode()
    flow.response = http.Response.make(200, body, {
        "Content-Type": "application/json", "Cache-Control": "no-store"
    })

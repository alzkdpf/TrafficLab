"""Public mitmproxy hooks -> bounded, redacted NDJSON for the native inspector."""
import asyncio
import json
import os
import re
import ssl
import tempfile
import time
import uuid
from pathlib import Path
from urllib.parse import urlsplit
import certifi
from mitmproxy import ctx, http

try:
    import regex
except ImportError:
    regex = None

SENSITIVE = {"authorization", "proxy-authorization", "cookie", "set-cookie", "x-api-key"}
BODY_LIMIT = 65536
CAPTURE_DOMAINS = frozenset(filter(None, os.getenv("TRAFFICLAB_CAPTURE_DOMAINS", "").split(",")))


def in_capture_scope(host):
    hostname = host.lower()
    return not CAPTURE_DOMAINS or any(
        hostname.endswith(pattern[1:]) if pattern.startswith("*.") else hostname == pattern
        for pattern in CAPTURE_DOMAINS
    )

HOST_ROUTES = json.loads(os.environ.get("TRAFFICLAB_HOST_ROUTES", "{}"))
LOCAL_RULE = json.loads(os.environ.get("TRAFFICLAB_LOCAL_RULE", "null"))


OVERRIDE_FILE = os.environ.get("TRAFFICLAB_RESPONSE_OVERRIDES")
LOOPBACK = {"127.0.0.1", "::1", "localhost"}
_override_snapshot = None
_override_rules = []


GRAPHQL_NAME = re.compile(r"[_A-Za-z][_0-9A-Za-z]{0,127}")
GRAPHQL_IGNORED = r"(?:[\s,\ufeff]+|#[^\r\n]*)*+"
GRAPHQL_DOCUMENT = re.compile(
    GRAPHQL_IGNORED + r"(?:\{|(?:query|mutation|subscription)\b"
    + GRAPHQL_IGNORED + r"(?:([_A-Za-z][_0-9A-Za-z]*)" + GRAPHQL_IGNORED + r")?[{(@]"
    + r"|fragment\s+[_A-Za-z][_0-9A-Za-z]*\s+on\s+[_A-Za-z][_0-9A-Za-z]*"
    + GRAPHQL_IGNORED + r"[{@])"
)


def graphql_operations(request):
    media_type = request.headers.get("content-type", "").split(";", 1)[0].strip().lower()
    try:
        if request.method == "GET":
            if len(request.path) > 8192:
                return ()
            values = [dict(request.query.items())]
        elif request.method == "POST" and (media_type == "application/json" or media_type.endswith("+json")):
            if request.raw_content is None or len(request.raw_content) > BODY_LIMIT:
                return ()
            data = request.get_content(strict=False)
            if not data or len(data) > BODY_LIMIT:
                return ()
            value = json.loads(data)
            values = value if isinstance(value, list) else [value]
        elif request.method == "POST" and media_type == "application/graphql":
            if request.raw_content is None or len(request.raw_content) > BODY_LIMIT:
                return ()
            document = request.get_content(strict=False)
            if not document or len(document) > BODY_LIMIT:
                return ()
            values = [{"query": document.decode("utf-8")}]
        else:
            return ()
    except (ValueError, RecursionError):
        return ()
    if not values or len(values) > 32:
        return ()
    names = []
    for data in values:
        if not isinstance(data, dict):
            return ()
        document = data.get("query")
        extensions = data.get("extensions")
        persisted = isinstance(extensions, dict) and isinstance(extensions.get("persistedQuery"), dict)
        match = GRAPHQL_DOCUMENT.match(document) if isinstance(document, str) else None
        if match is None and not persisted:
            return ()
        name = data.get("operationName")
        if name is None and match is not None:
            name = match[1]
        names.append(name if isinstance(name, str) and GRAPHQL_NAME.fullmatch(name) else "")
    return tuple(names)


def response_overrides():
    global _override_snapshot, _override_rules
    if not OVERRIDE_FILE:
        return []
    try:
        stat = os.stat(OVERRIDE_FILE)
    except OSError:
        return []
    snapshot = (stat.st_ino, stat.st_mtime_ns, stat.st_size)
    if snapshot == _override_snapshot:
        return _override_rules

    _override_snapshot = snapshot
    _override_rules = []
    try:
        with open(OVERRIDE_FILE, "rb") as source:
            rules = json.loads(source.read(8 * 1024 * 1024 + 1))
        if not isinstance(rules, list):
            return []
        if regex is None:
            if any(isinstance(rule, dict) and rule.get("enabled") for rule in rules):
                print("TLOVERRIDEERROR Response override rules require the bundled regex module.", flush=True)
            return []
        for rule in rules[:100]:
            if not isinstance(rule, dict) or not rule.get("enabled"):
                continue
            try:
                selected = rule.get("selectedResponseID")
                if selected is None:
                    if rule.get("primaryResponseDisabled"):
                        continue
                    response = rule
                else:
                    options = rule.get("alternatives") or []
                    if not isinstance(options, list):
                        continue
                    response = next((item for item in options[:15] if isinstance(item, dict)
                                     and item.get("id") == selected), None)
                    if response is None or not response.get("enabled"):
                        continue
                status = response["status"]
                profile = response["contentType"]
                payload = response["body"].encode("utf-8")
                if not isinstance(status, int) or not 200 <= status <= 599 or len(payload) > BODY_LIMIT:
                    continue
                if profile not in {"application/json", "text/html", "text/plain"} or len(rule["pattern"]) > 2048:
                    continue
                identifier = str(uuid.UUID(rule["id"]))
                origin = rule.get("capturedOrigin")
                if origin is not None:
                    if (not isinstance(origin, dict) or origin.get("scheme") not in {"http", "https"}
                            or type(origin.get("port")) is not int or not 1 <= origin["port"] <= 65535):
                        continue
                    origin = (origin["scheme"], origin["port"])
                cors_origin = rule.get("corsAllowedOrigin")
                if cors_origin is not None and (
                    not isinstance(cors_origin, str) or len(cors_origin) > 300
                    or re.fullmatch(r"https?://(?:[A-Za-z0-9.-]+|\[[0-9A-Fa-f:.]+\])(?::[0-9]{1,5})?", cors_origin) is None
                ):
                    cors_origin = None
                operation = rule.get("graphQLOperation")
                if operation is not None and (not isinstance(operation, str) or not GRAPHQL_NAME.fullmatch(operation)):
                    continue
                _override_rules.append((rule["host"], rule["method"], regex.compile(rule["pattern"]),
                                        status, profile, payload, identifier, origin,
                                        cors_origin, rule.get("corsAllowsCredentials") is True, operation))
            except (KeyError, ValueError, TypeError, AttributeError, regex.error):
                print("TLOVERRIDEERROR A response override rule has an invalid pattern or value.", flush=True)
    except (OSError, ValueError):
        print("TLOVERRIDEERROR Could not load response override rules.", flush=True)
    return _override_rules


def override_response(flow):
    request = flow.request
    host = request.host.lower().strip("[]")
    route = HOST_ROUTES.get(host, {})
    if not in_capture_scope(host) or len(request.path) > 8192:
        return False
    local_target = host in LOOPBACK or route.get("host") in LOOPBACK
    for rule_host, method, pattern, status, media_type, payload, identifier, origin, cors_origin, credentials, operation in response_overrides():
        if host != rule_host or request.method != method:
            continue
        if origin is None:
            if not local_target:
                continue
        elif origin != (request.scheme, request.port):
            continue
        try:
            matched = pattern.fullmatch(request.path, timeout=0.005)
        except TimeoutError:
            return False
        if matched is None or (operation is not None and graphql_operations(request) != (operation,)):
            continue
        body_bytes = b"" if request.method == "HEAD" or status in {204, 205, 304} else payload
        headers = {"Content-Type": media_type + "; charset=utf-8", "Cache-Control": "no-store"}
        if cors_origin is not None:
            headers["Vary"] = "Origin"
            if request.headers.get_all("Origin") == [cors_origin]:
                headers["Access-Control-Allow-Origin"] = cors_origin
                if credentials:
                    headers["Access-Control-Allow-Credentials"] = "true"
        flow.response = http.Response.make(status, body_bytes, headers)
        flow.metadata["trafficlab_response_override_id"] = identifier
        return True
    return False


def build_upstream_ca(source, destination):
    with open(source, "rb") as handle:
        custom = handle.read(1_048_577)
    if len(custom) > 1_048_576 or b"PRIVATE KEY" in custom:
        raise ValueError("Expected a public CA PEM file of at most 1 MiB.")
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.load_verify_locations(cadata=custom.decode("ascii"))
    if context.cert_store_stats()["x509_ca"] == 0:
        raise ValueError("The selected PEM file does not contain a CA certificate.")
    defaults = Path(certifi.where()).read_bytes()
    with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as output:
        temp_path = Path(output.name)
    try:
        temp_path.write_bytes(defaults.rstrip() + b"\n" + custom.strip() + b"\n")
        temp_path.replace(destination)
    finally:
        temp_path.unlink(missing_ok=True)


def running():
    source = os.environ.get("TRAFFICLAB_UPSTREAM_CA")
    if source:
        try:
            build_upstream_ca(source, Path(ctx.options.ssl_verify_upstream_trusted_ca))
        except (OSError, ValueError, TypeError) as error:
            print(f"TLUPSTREAMCAERROR {error}", flush=True)
            ctx.master.shutdown()
            return
    print("TLREADY", flush=True)


def headers(value):
    return [[k, "[redacted]" if k.lower() in SENSITIVE else v] for k, v in value.items(multi=True)]


def body(message):
    if message is None or message.raw_content is None:
        return "", False, True
    raw = message.content or b""
    mime = message.headers.get("content-type", "").lower()
    textual = any(t in mime for t in ("text/", "json", "xml", "javascript", "x-www-form-urlencoded"))
    if not textual and raw:
        return "[Binary content: %d bytes]" % len(raw), len(raw) > BODY_LIMIT, False
    return raw[:BODY_LIMIT].decode("utf-8", errors="replace"), len(raw) > BODY_LIMIT, False


async def request(flow: http.HTTPFlow):
    if flow.request.pretty_host == "trafficlab-probe.invalid":
        if re.fullmatch(r"/[0-9a-f]{48}", flow.request.path):
            flow.response = http.Response.make(200, json.dumps({
                "service": "trafficlab-probe", "nonce": flow.request.path[1:]
            }).encode(), {"Content-Type": "application/json", "Cache-Control": "no-store"})
        else:
            flow.response = http.Response.make(400, b"Invalid probe")

        return
    if override_response(flow):
        return
    target = HOST_ROUTES.get(flow.request.host.lower())
    if target and in_capture_scope(flow.request.host):
        flow.metadata["trafficlab_original_host"] = flow.request.host
        flow.metadata["trafficlab_original_url"] = flow.request.pretty_url
        authority = flow.request.host_header
        flow.request.scheme = "http"
        flow.request.host = target["host"]
        flow.request.port = target["port"]
        flow.request.host_header = authority
        return
    rule = matching_rule(flow)
    if not rule or not in_capture_scope(flow.request.host):
        return
    if rule["action"] == "delay":
        await asyncio.sleep(rule["delay"] / 1000)
    elif rule["action"] == "map":
        destination = rule.get("destination") or ""
        target = urlsplit(destination)
        if (target.scheme == "http" and target.hostname in {"localhost", "127.0.0.1", "::1"}
                and target.port and not target.username and not target.password and not target.fragment):
            flow.metadata["trafficlab_original_host"] = flow.request.host
            flow.request.url = destination
            flow.request.host_header = target.netloc
    elif rule["action"] == "no-cache":
        flow.request.headers.pop("if-none-match", None)
        flow.request.headers.pop("if-modified-since", None)
        flow.request.headers["Cache-Control"] = "no-cache"
    elif rule["action"] == "breakpoint":
        await pause_request(flow)
    elif rule["action"] == "mock":
        payload = b"" if rule["status"] in {204, 205, 304} else rule["body"].encode()
        flow.response = http.Response.make(rule["status"], payload, {
            "Content-Type": "text/plain; charset=utf-8",
            "Cache-Control": "no-store",
            "X-TrafficLab-Rule": "local-mock",
        })


def matching_rule(flow):
    rule = LOCAL_RULE
    if (rule and flow.request.scheme == "http" and
            flow.request.host in {"127.0.0.1", "::1", "localhost"} and
            flow.request.pretty_url == rule["url"] and flow.request.method == rule["method"]):
        return rule
    return None


async def pause_request(flow, phase="request"):
    directory = os.getenv("TRAFFICLAB_DECISIONS")
    if not directory:
        return
    token = str(uuid.uuid4())
    file = Path(directory) / token
    message = flow.request if phase == "request" else flow.response
    content, truncated, unavailable = body(message)
    editable = (not truncated and not unavailable and not content.startswith("[Binary content:")
                and (phase == "request" or
                     (flow.request.method != "HEAD" and message.status_code not in {204, 205, 304})))
    print("TLPENDING " + json.dumps({
        "id": token, "method": flow.request.method, "url": flow.request.pretty_url,
        "phase": phase, "editableBody": content if editable else None,
    }), flush=True)
    loop = asyncio.get_running_loop()
    deadline = loop.time() + 30
    try:
        while loop.time() < deadline:
            try:
                decision = file.read_text()
            except FileNotFoundError:
                await asyncio.sleep(0.1)
                continue
            if decision == "continue":
                return
            if decision.startswith("edit\n") and editable:
                replacement = decision[5:].encode()
                if len(replacement) <= BODY_LIMIT:
                    for header in ("etag", "digest", "content-md5", "content-digest"):
                        message.headers.pop(header, None)
                    message.content = replacement
                    return
            if decision == "cancel":
                flow.response = http.Response.make(403, b"Request canceled in TrafficLab")
                return
            break
        flow.response = http.Response.make(504, b"TrafficLab breakpoint timed out")
    finally:
        file.unlink(missing_ok=True)


def emit(flow):
    if flow.request.pretty_host == "trafficlab-probe.invalid" or not in_capture_scope(
            flow.metadata.get("trafficlab_original_host", flow.request.host)):
        return
    request_body, request_truncated, request_unavailable = body(flow.request)
    response_body, response_truncated, response_unavailable = body(flow.response)
    end = flow.response.timestamp_end if flow.response else None
    if end is None and flow.error:
        end = flow.error.timestamp
    start = flow.request.timestamp_start
    event = {
        "id": flow.id, "url": flow.metadata.get("trafficlab_original_url", flow.request.pretty_url), "method": flow.request.method,
        "status": flow.response.status_code if flow.response else 0,
        "timestamp": start, "completedTimestamp": end, "durationMs": max(0, ((end or start) - start) * 1000),
        "httpVersion": flow.request.http_version,
        "requestHeaders": headers(flow.request.headers),
        "responseHeaders": headers(flow.response.headers) if flow.response else [],
        "requestBody": request_body, "responseBody": response_body,
        "requestBodyTruncated": request_truncated, "responseBodyTruncated": response_truncated,
        "requestBodyUnavailable": request_unavailable, "responseBodyUnavailable": response_unavailable,
        "size": len(flow.response.raw_content or b"") if flow.response else 0,
        "error": str(flow.error) if flow.error else "",
        "responseOverrideID": flow.metadata.get("trafficlab_response_override_id"),
        "graphQLOperations": graphql_operations(flow.request) or None,
    }
    print("TLFLOW " + json.dumps(event, ensure_ascii=False), flush=True)


async def response(flow: http.HTTPFlow):
    rule = matching_rule(flow)
    if "trafficlab_response_override_id" not in flow.metadata and rule and rule["action"] == "response-breakpoint" and in_capture_scope(flow.request.host):
        await pause_request(flow, "response")
    emit(flow)


def error(flow: http.HTTPFlow):
    emit(flow)


def websocket_message(flow: http.HTTPFlow):
    if not flow.websocket or not in_capture_scope(flow.metadata.get("trafficlab_original_host", flow.request.host)):
        return
    message = flow.websocket.messages[-1]
    limit = 4096
    preview = message.content[:limit]
    event = {
        "flowID": flow.id, "sequence": len(flow.websocket.messages),
        "timestamp": message.timestamp, "sent": message.from_client,
        "isText": message.is_text, "length": len(message.content),
        "preview": preview.decode("utf-8", errors="replace") if message.is_text else preview.hex(" "),
        "truncated": len(message.content) > limit,
    }
    print("TLWS " + json.dumps(event, ensure_ascii=False), flush=True)


def emit_tls_failure(data, phase):
    """Record the connection even when no HTTP flow could be decoded."""
    client, server = data.context.client, data.context.server
    address = server.address
    host = client.sni or server.sni or (address[0] if address else None)
    if not host or host == "trafficlab-probe.invalid" or not in_capture_scope(host):
        return
    authority = f"[{host}]" if ":" in host else host
    port = address[1] if address else 443
    diagnostic = {
        "phase": phase,
        "sni": client.sni,
        "destination": address,
        "alpnOffers": [offer.decode("ascii", errors="replace") for offer in client.alpn_offers],
        "tlsVersion": data.conn.tls_version,
        "error": data.conn.error,
    }
    event = {
        "id": f"{client.id}:{server.id}:tls:{phase}",
        "url": f"https://{authority}:{port}",
        "method": "TLS", "status": 0, "timestamp": client.timestamp_start,
        "completedTimestamp": time.time(),
        "durationMs": 0, "httpVersion": "TLS", "requestHeaders": [],
        "responseHeaders": [], "requestBody": "", "responseBody": json.dumps(diagnostic, ensure_ascii=False),
        "requestBodyTruncated": False, "responseBodyTruncated": False,
        "requestBodyUnavailable": True, "responseBodyUnavailable": True,
        "size": 0, "error": f"TLS handshake failed ({phase})",
    }
    print("TLFLOW " + json.dumps(event, ensure_ascii=False), flush=True)


def tls_failed_client(data):
    emit_tls_failure(data, "client")


def tls_failed_server(data):
    emit_tls_failure(data, "upstream")

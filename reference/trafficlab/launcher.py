"""Managed launch: scoped trust, real HTTPS probe, then the user's command.

This is a reference for pre-launch gating, not an OS network isolation boundary.
"""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import signal
import ssl
import subprocess
import tempfile
from urllib.parse import urlsplit

from .config import LabError, LaunchPlan


def public_ca(path: Path):
    try:
        pem = path.read_text()
        if "PRIVATE KEY" in pem:
            raise ValueError("A public CA certificate is required, never a private-key PEM")
        ssl.create_default_context(cafile=str(path))
        first = re.search(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", pem, re.S)
        if first is None:
            raise ValueError("No PEM certificate found")
        der = ssl.PEM_cert_to_DER_cert(first.group())
        return pem, hashlib.sha256(der).hexdigest()
    except (OSError, ValueError, ssl.SSLError) as exc:
        raise LabError("CA_INVALID", str(exc)) from exc


def proxy_url(value):
    try:
        u = urlsplit(value)
        if (u.scheme != "http" or u.hostname not in ("127.0.0.1", "::1") or
                u.port is None or u.username or u.password or u.path not in ("", "/") or
                u.query or u.fragment):
            raise ValueError("Use a loopback HTTP proxy URL with an explicit port")
    except ValueError as exc:
        raise LabError("CONFIG_INVALID", str(exc)) from exc
    return value


def build_environment(command, ca: Path, proxy: str, bundle: Path, base=None):
    base = dict(os.environ if base is None else base)
    if base.get("NODE_TLS_REJECT_UNAUTHORIZED") == "0" or base.get("PYTHONHTTPSVERIFY") == "0":
        raise LabError("CONFIG_INVALID", "Inherited TLS verification is disabled")
    pem, fingerprint = public_ca(ca)
    # Preserve common enterprise/default trust roots instead of replacing them.
    sources = [ssl.get_default_verify_paths().cafile, "/etc/ssl/cert.pem"]
    sources += [base.get(k) for k in (
        "SSL_CERT_FILE", "REQUESTS_CA_BUNDLE", "CURL_CA_BUNDLE", "NODE_EXTRA_CA_CERTS")]
    blocks, seen = [], set()
    for source in sources:
        if not source or source in seen:
            continue
        seen.add(source)
        extra, _ = public_ca(Path(source))
        blocks.append(extra)
    blocks.append(pem)
    bundle.write_text("\n".join(blocks))
    bundle.chmod(0o600)
    env = base | command.get("environment", {})
    # Make the runtime selected in the GUI available to npm/python child commands.
    runtime_directory = str(Path(command["runtime"]["executable"]).parent)
    env["PATH"] = runtime_directory + os.pathsep + env.get("PATH", "/usr/bin:/bin")
    # Avoid implicit bypasses and inherited loaders in the probe process.
    for key in list(env):
        if key.upper() in {"ALL_PROXY", "NODE_OPTIONS", "SSL_CERT_DIR"} or key in {"BASH_ENV", "ENV", "ZDOTDIR"}:
            env.pop(key)
    for key in ("HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy"):
        env[key] = proxy_url(proxy)
    for key in ("NO_PROXY", "no_proxy"):
        env[key] = ""
    for key in ("SSL_CERT_FILE", "REQUESTS_CA_BUNDLE", "CURL_CA_BUNDLE", "NODE_EXTRA_CA_CERTS"):
        env[key] = str(bundle)
    env["NODE_USE_ENV_PROXY"] = "1"
    return env, fingerprint


def checked_process(args, env, cwd, timeout=15):
    try:
        p = subprocess.run(args, cwd=cwd, env=env, capture_output=True, timeout=timeout, check=False)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise LabError("PROBE_FAILED", f"Runtime probe did not complete: {type(exc).__name__}") from exc
    if p.returncode != 0:
        # Do not leak raw runtime stderr: it may contain URLs, credentials or env data.
        raise LabError("PROBE_FAILED", f"Runtime probe exited {p.returncode}")
    return p.stdout.decode("utf-8", errors="replace").strip()


def probe(plan: LaunchPlan, env, nonce):
    runtime = plan.command["runtime"]
    kind, executable = runtime["kind"], runtime["executable"]
    if kind == "custom":
        raise LabError("RUNTIME_UNSUPPORTED", "Custom runtime requires a dedicated trust probe adapter")
    version_flag = "--version"
    version = checked_process([executable, version_flag], env, plan.cwd)
    url = f"https://trafficlab-probe.invalid/{nonce}"
    probe_env = env | {"TRAFFICLAB_PROBE_URL": url}
    if kind == "node":
        match = re.fullmatch(r"v(\d+)\.(\d+)\.(\d+)", version)
        if match is None:
            raise LabError("RUNTIME_UNSUPPORTED", "Cannot identify Node version")
        major, minor, _ = map(int, match.groups())
        if not ((major == 22 and minor >= 21) or major >= 24):
            raise LabError("RUNTIME_UNSUPPORTED", "Use Node 22.21+ (22.x) or 24+")
        script = (
            "fetch(process.env.TRAFFICLAB_PROBE_URL,{signal:AbortSignal.timeout(10000)})"
            ".then(async r=>{if(!r.ok)throw Error('status');console.log(await r.text())})"
            ".catch(()=>process.exit(2))"
        )
        args = [executable, "-e", script]
    elif kind == "python":
        if not version.startswith("Python 3."):
            raise LabError("RUNTIME_UNSUPPORTED", "Python 3 required")
        script = (
            "import os,urllib.request; "
            "print(urllib.request.urlopen(os.environ['TRAFFICLAB_PROBE_URL'],timeout=10).read().decode())"
        )
        args = [executable, "-c", script]
    else:
        if not version.startswith("curl "):
            raise LabError("RUNTIME_UNSUPPORTED", "Cannot identify curl")
        # -q must be first: ignore ~/.curlrc, including insecure or bypass defaults.
        args = [executable, "-q", "--fail", "--silent", "--show-error", "--max-time", "10", url]
    body = checked_process(args, probe_env, plan.cwd)
    try:
        response = json.loads(body)
    except ValueError as exc:
        raise LabError("PROBE_FAILED", "Unexpected probe response") from exc
    if not isinstance(response, dict) or response != {"service": "trafficlab-probe", "nonce": nonce}:
        raise LabError("PROBE_FAILED", "Probe response did not match this launch")
    return version.splitlines()[0]


def stop_group(proc):
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    try:
        proc.wait(timeout=3)
    except subprocess.TimeoutExpired:
        pass
    # Parent exit does not imply all members of a shell pipeline exited.
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    proc.wait()


def launch(plan: LaunchPlan, ca: Path, proxy: str, *, report=lambda event: None, base=None):
    if plan.command["runtime"]["kind"] == "custom":
        raise LabError("RUNTIME_UNSUPPORTED", "Custom runtime has no strict trust adapter")
    with tempfile.TemporaryDirectory(prefix="trafficlab-launch-") as tmp:
        bundle = Path(tmp) / "trust.pem"
        env, fingerprint = build_environment(plan.command, ca, proxy, bundle, base)
        nonce = secrets.token_hex(24)
        report({"state": "probing", "caFingerprint": fingerprint})
        version = probe(plan, env, nonce)
        # Detect CA changes across setup and probe. Production also watches during execution.
        if public_ca(ca)[1] != fingerprint:
            raise LabError("CA_CHANGED", "CA changed during preparation")
        env["TRAFFICLAB_RUN_ID"] = nonce
        report({"state": "starting", "runtimeVersion": version, "caFingerprint": fingerprint})
        try:
            proc = subprocess.Popen(plan.argv, cwd=plan.cwd, env=env, start_new_session=True)
        except OSError as exc:
            raise LabError("EXECUTABLE_MISSING", str(exc)) from exc
        report({"state": "running", "pid": proc.pid})
        try:
            code = proc.wait(timeout=plan.command.get("timeoutSeconds", 300))
        except subprocess.TimeoutExpired as exc:
            raise LabError("COMMAND_TIMEOUT", "Managed command exceeded its timeout") from exc
        finally:
            stop_group(proc)
        report({"state": "finished", "exitCode": code})
        return code

"""Strict local configuration validation. Keep parity with project.schema.json."""
from __future__ import annotations

import json
import os
import re
from dataclasses import dataclass
from pathlib import Path


class LabError(Exception):
    def __init__(self, code: str, message: str):
        self.code = code
        super().__init__(message)


RESERVED = frozenset({
    "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
    "NODE_EXTRA_CA_CERTS", "NODE_USE_ENV_PROXY", "NODE_OPTIONS",
    "NODE_TLS_REJECT_UNAUTHORIZED", "PYTHONHTTPSVERIFY",
    "SSL_CERT_FILE", "SSL_CERT_DIR", "REQUESTS_CA_BUNDLE", "CURL_CA_BUNDLE",
    "TRAFFICLAB_RUN_ID", "TRAFFICLAB_PROBE_URL",
})


def require(condition, message):
    if not condition:
        raise LabError("CONFIG_INVALID", message)


def text(value, field, maximum=None):
    require(isinstance(value, str) and len(value) > 0 and "\x00" not in value,
            f"{field}: nonempty string without NUL required")
    require(maximum is None or len(value) <= maximum, f"{field}: too long")


def identifier(value, field):
    text(value, field)
    require(re.fullmatch(r"[a-z][a-z0-9-]{0,63}", value) is not None, f"{field}: invalid ID")


def fields(value, required, allowed, label):
    require(isinstance(value, dict), f"{label}: object required")
    require(required <= value.keys(), f"{label}: missing fields {sorted(required - value.keys())}")
    require(value.keys() <= allowed, f"{label}: unknown fields {sorted(value.keys() - allowed)}")


def validate(data):
    fields(data, {"schemaVersion", "id", "name", "projectRoot", "commands"},
           {"schemaVersion", "id", "name", "projectRoot", "commands"}, "project")
    if type(data["schemaVersion"]) is not int or data["schemaVersion"] != 1:
        raise LabError("SCHEMA_UNSUPPORTED", "Only schemaVersion 1 is supported")
    identifier(data["id"], "project.id")
    text(data["name"], "project.name", 120)
    text(data["projectRoot"], "projectRoot")
    require(isinstance(data["commands"], list) and 1 <= len(data["commands"]) <= 32,
            "commands: 1 to 32 commands required")
    seen = set()
    for c in data["commands"]:
        fields(c, {"id", "name", "mode", "runtime", "certificatePolicy"},
               {"id", "name", "mode", "runtime", "certificatePolicy", "argv", "script",
                "shell", "workingDirectory", "environment", "timeoutSeconds"}, "command")
        identifier(c["id"], "command.id")
        require(c["id"] not in seen, "command.id must be unique")
        seen.add(c["id"])
        text(c["name"], "command.name", 120)
        require(c["mode"] in ("argv", "shell"), "mode must be argv or shell")
        if c["mode"] == "argv":
            require("script" not in c and "shell" not in c, "argv mode cannot contain script/shell")
            a = c.get("argv")
            require(isinstance(a, list) and len(a) > 0 and all(
                isinstance(x, str) and "\x00" not in x for x in a), "argv: string array required")
            text(a[0], "argv[0]")
        else:
            require("argv" not in c, "shell mode cannot contain argv")
            text(c.get("script"), "script", 32768)
            require(c.get("shell") in ("/bin/zsh", "/bin/bash"), "Unsupported shell")
        fields(c["runtime"], {"kind", "executable"}, {"kind", "executable"}, "runtime")
        require(c["runtime"]["kind"] in ("node", "python", "curl", "custom"), "Unknown runtime")
        text(c["runtime"]["executable"], "runtime.executable")
        require(Path(c["runtime"]["executable"]).is_absolute(), "runtime executable must be absolute")
        require(c["certificatePolicy"] == "strict", "Only strict certificatePolicy is supported")
        cwd = c.get("workingDirectory", ".")
        text(cwd, "workingDirectory")
        env = c.get("environment", {})
        require(isinstance(env, dict), "environment must be an object")
        for key, value in env.items():
            require(isinstance(key, str) and re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", key) is not None,
                    "Invalid environment key")
            require(isinstance(value, str) and "\x00" not in value, "Environment values must be strings without NUL")
            if key.upper() in RESERVED:
                raise LabError("ENV_RESERVED", f"{key} is managed by TrafficLab")
        limit = c.get("timeoutSeconds", 300)
        require(limit is None or (type(limit) is int and 1 <= limit <= 86400), "Invalid timeoutSeconds")
    return data


@dataclass(frozen=True)
class LaunchPlan:
    config: dict
    command: dict
    cwd: Path
    argv: list[str]


def load(path: Path):
    try:
        return validate(json.loads(path.read_text()))
    except (OSError, ValueError) as exc:
        raise LabError("CONFIG_INVALID", f"Cannot read configuration: {exc}") from exc


def plan(path: Path, command_id=None):
    path = path.resolve()
    data = load(path)
    command = next((c for c in data["commands"] if command_id is None or c["id"] == command_id), None)
    require(command is not None, "Unknown command ID")
    root = (path.parent / data["projectRoot"]).resolve()
    cwd = (root / command.get("workingDirectory", ".")).resolve()
    require(cwd.is_relative_to(root), "workingDirectory escapes projectRoot")
    if not cwd.is_dir():
        raise LabError("DIRECTORY_MISSING", str(cwd))
    runtime = Path(command["runtime"]["executable"])
    if not runtime.is_file() or not os.access(runtime, os.X_OK):
        raise LabError("EXECUTABLE_MISSING", str(runtime))
    if command["mode"] == "shell":
        # -f (zsh) and --noprofile/--norc (bash) avoid user startup scripts.
        shell = command["shell"]
        args = [shell, "-f", "-c", command["script"]] if shell.endswith("zsh") else [
            shell, "--noprofile", "--norc", "-c", command["script"]]
    else:
        args = list(command["argv"])
        executable = Path(args[0])
        if not executable.is_absolute():
            executable = (cwd / executable).resolve()
        if not executable.is_file() or not os.access(executable, os.X_OK):
            raise LabError("EXECUTABLE_MISSING", str(executable))
        args[0] = str(executable)
    return LaunchPlan(data, command, cwd, args)

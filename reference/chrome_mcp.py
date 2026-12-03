"""Attach the pinned Chrome MCP server to TrafficLab's isolated Chrome."""
import os
import re
import sys
from pathlib import Path


def main():
    profile, npx = map(Path, sys.argv[1:])
    try:
        port, endpoint = (profile / "DevToolsActivePort").read_text().splitlines()[:2]
        if not port.isascii() or not port.isdecimal() or not 1 <= int(port) <= 65535:
            raise ValueError("invalid port")
        if not re.fullmatch(r"/devtools/browser/[0-9a-f-]+", endpoint):
            raise ValueError("invalid browser endpoint")
    except (OSError, ValueError):
        print("TrafficLab: open Capture Chrome before starting this MCP session.", file=sys.stderr)
        return 1

    os.environ["PATH"] = os.pathsep.join((str(npx.parent), os.environ.get("PATH", "/usr/bin:/bin")))
    os.execv(npx, [
        str(npx), "--yes", "chrome-devtools-mcp@1.15.0",
        f"--wsEndpoint=ws://127.0.0.1:{port}{endpoint}",
        "--no-usage-statistics", "--no-performance-crux", "--redact-network-headers",
        "--no-javascript-evaluation",
    ])


if __name__ == "__main__":
    sys.exit(main())

"""CLI entry point for the reference contract. No host or global trust mutation."""
import argparse
import fcntl
import json
import os
import signal
from pathlib import Path
import sys
import tempfile

from .config import LabError, load, plan
from .launcher import launch


def register(path, registry):
    data = load(path)
    # Registry stores a path binding, not secrets or an automatically executable copy.
    registry.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with registry.with_suffix(".lock").open("a+") as lock:
        os.chmod(lock.name, 0o600)
        fcntl.flock(lock, fcntl.LOCK_EX)
        items = json.loads(registry.read_text()) if registry.exists() else {}
        items[data["id"]] = {"name": data["name"], "configPath": str(path.resolve())}
        fd, tmp = tempfile.mkstemp(dir=registry.parent, prefix=".registry-")
        try:
            with os.fdopen(fd, "w") as handle:
                json.dump(items, handle, ensure_ascii=False, indent=2)
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(tmp, registry)
        finally:
            if os.path.exists(tmp):
                os.unlink(tmp)
    return {"registered": data["id"], "registry": str(registry)}


def main():
    def terminate(signum, frame):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, terminate)
    parser = argparse.ArgumentParser(description="TrafficLab managed launch reference")
    parser.add_argument("action", choices=["validate", "plan", "register", "list", "run"])
    parser.add_argument("config", nargs="?", type=Path)
    parser.add_argument("--command")
    parser.add_argument("--ca", type=Path)
    parser.add_argument("--proxy")
    parser.add_argument("--registry", type=Path, default=Path.home() /
                        "Library/Application Support/TrafficLab/reference-projects.json")
    args = parser.parse_args()
    try:
        if args.action == "list":
            result = json.loads(args.registry.read_text()) if args.registry.exists() else {}
        else:
            if args.config is None:
                parser.error("config is required")
            if args.action == "validate":
                data = load(args.config)
                result = {"valid": True, "projectId": data["id"]}
            elif args.action == "register":
                result = register(args.config, args.registry)
            else:
                p = plan(args.config, args.command)
                if args.action == "plan":
                    result = {"projectId": p.config["id"], "commandId": p.command["id"],
                              "cwd": str(p.cwd), "argv": p.argv, "runtime": p.command["runtime"],
                              "certificatePolicy": "strict", "executed": False}
                else:
                    if args.ca is None or args.proxy is None:
                        parser.error("run requires --ca and --proxy")
                    return launch(p, args.ca, args.proxy, report=lambda e:
                                  print(json.dumps(e), file=sys.stderr, flush=True))
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return 0
    except LabError as exc:
        print(json.dumps({"code": exc.code, "message": str(exc)}, ensure_ascii=False), file=sys.stderr)
        return 2
    except (OSError, ValueError) as exc:
        print(json.dumps({"code": "IO_ERROR", "message": str(exc)}), file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    raise SystemExit(main())

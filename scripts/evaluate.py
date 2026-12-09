#!/usr/bin/env python3
"""Score local checks and track recurring failures without saving test output."""
import fcntl
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
from datetime import datetime, timezone


ROOT = Path(__file__).resolve().parents[1]
STATE = ROOT / ".trafficlab-eval"
REPEAT_THRESHOLD = 2
SKIPPED = re.compile(r"^OK \(skipped=\d+\)", re.MULTILINE)


def executable(override, local, fallback):
    candidate = os.environ.get(override) or (str(local) if local.is_file() else fallback)
    return shutil.which(candidate)


def checks():
    python = executable("TRAFFICLAB_EVAL_PYTHON", ROOT / ".runtime/bin/python", sys.executable)
    engine = executable("TRAFFICLAB_MITMDUMP", ROOT / ".runtime/bin/mitmdump", "mitmdump")
    environment = os.environ | {"PYTHONPATH": str(ROOT / "reference")}
    if engine:
        environment["TRAFFICLAB_MITMDUMP"] = engine
    return [
        ("native", 30, ["bash", "scripts/test-native.sh"], ROOT, {}, bool(shutil.which("swift"))),
        ("python-contract", 20, [python, "-m", "unittest", "test_contract", "test_mcp"],
         ROOT / "reference/tests", environment, bool(python)),
        ("tls-integration", 25, [python, "-m", "unittest", "test_tls_integration"],
         ROOT / "reference/tests", environment, bool(python and engine)),
        ("response-rule-replay", 25, [python, "-m", "unittest", "test_response_rule_replay"],
         ROOT / "reference/tests", environment, bool(python and engine)),
    ]


def run_check(command, cwd, environment, ready):
    if not ready:
        print("Required tool missing.", flush=True)
        return "blocked"
    try:
        result = subprocess.run(command, cwd=cwd, env=os.environ | environment,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, errors="replace", timeout=300)
    except (OSError, subprocess.TimeoutExpired) as error:
        print(f"Could not finish check: {error}", flush=True)
        return "blocked"
    print(result.stdout, end="", flush=True)
    if result.returncode:
        return "failed"
    return "blocked" if SKIPPED.search(result.stdout) else "passed"


def update_failures(history, results, timestamp):
    for check, outcome in results.items():
        if outcome == "failed":
            entry = history.setdefault(check, {"total": 0, "consecutive": 0})
            entry["total"] += 1
            entry["consecutive"] += 1
            entry["last_failure"] = timestamp
        elif outcome == "passed" and check in history:
            history[check]["consecutive"] = 0
            history[check]["last_pass"] = timestamp
    return history


def save_json(file, value):
    pending = file.with_suffix(".tmp")
    pending.write_text(json.dumps(value, indent=2) + "\n")
    pending.replace(file)


def main():
    STATE.mkdir(mode=0o700, exist_ok=True)
    results, reproductions = {}, {}
    score = 0
    for check, weight, command, cwd, environment, ready in checks():
        print(f"\n[{check}] {weight} points", flush=True)
        outcome = run_check(command, cwd, environment, ready)
        results[check] = outcome
        score += weight if outcome == "passed" else 0
        assignment = [f"{key}={value}" for key, value in environment.items()]
        if ready:
            reproductions[check] = (
                f"cd {shlex.quote(str(cwd))} && "
                + shlex.join(["env", *assignment, *command])
            )

    timestamp = datetime.now(timezone.utc).isoformat()
    with (STATE / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        failures = STATE / "failures.json"
        history = json.loads(failures.read_text()) if failures.exists() else {}
        update_failures(history, results, timestamp)
        save_json(failures, history)
        save_json(STATE / "latest.json", {"timestamp": timestamp, "score": score, "results": results})

    print(f"\nEvaluation: {score}/100")
    for check, outcome in results.items():
        print(f"  {check}: {outcome}")
        count = history.get(check, {}).get("consecutive", 0)
        if outcome == "failed" and count >= REPEAT_THRESHOLD:
            print(f"    High-capability model review required ({count} consecutive failures).")
            print(f"    Reproduce: {reproductions[check]}")
            print("    Diagnose the repeated failure, make a minimal fix, and rerun the full evaluation.")
    return 0 if score == 100 else 1


if __name__ == "__main__":
    sys.exit(main())

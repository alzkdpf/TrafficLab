#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
if ! command -v uv >/dev/null 2>&1; then
    printf '%s\n' 'uv is required for this developer setup. Install uv or select an existing mitmdump in the app.' >&2
    exit 1
fi
uv venv "$project_root/.runtime" --python 3.14
uv pip sync --python "$project_root/.runtime/bin/python" "$project_root/reference/requirements-validation.lock"
printf '%s\n' "$project_root/.runtime/bin/mitmdump"

"""File and content checks shared by Git hooks and release verification."""
import re

PRIVATE_DIRS = {".git", ".build", ".runtime", ".trafficlab-eval", "dist", "__pycache__", "capture-chrome", "capture-chrome-devtools"}
PRIVATE_NAMES = {".ds_store", ".env", "hosts-profiles.json", "response-overrides.json", "projects.json", "devtoolsactiveport", "cookies", "login data"}
PRIVATE_EXTENSIONS = {".har", ".key", ".pcap", ".pcapng", ".p12", ".pfx", ".sock", ".sqlite", ".log"}
PRIVATE_KEY = re.compile(rb"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\r\n]+[A-Za-z0-9+/=]{32,}")
LIVE_TOKEN = re.compile(rb"(?:gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{40,}|sk-(?:proj|ant)-[A-Za-z0-9_-]{30,})")
PRIVATE_PATH = re.compile(rb"/Users/[^/\x00\s]+/(?:Documents|Downloads|Desktop|Library/Application Support)/")


def require(condition, problem):
    if not condition:
        raise RuntimeError(problem)



def check_path(path):
    name = path.name.lower()
    require(name not in PRIVATE_NAMES and not name.startswith((".env.", "mitmproxy-ca")), f"Private file: {path}")
    require(path.suffix.lower() not in PRIVATE_EXTENSIONS, f"Unexpected release file: {path}")


def check_content(content, label):
    require(not PRIVATE_KEY.search(content), f"Private key material: {label}")
    if b"\0" not in content:
        require(not LIVE_TOKEN.search(content), f"Credential-like text: {label}")
    require(not PRIVATE_PATH.search(content), f"User-specific build path: {label}")

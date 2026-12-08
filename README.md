# TrafficLab for macOS

[English](README.md) · [한국어](README.ko.md)

TrafficLab is a native macOS traffic inspector for local development and QA. Capture HTTP and HTTPS requests, inspect headers and bodies, switch Hosts profiles, and test replacement responses in an isolated Chrome profile or the iOS Simulator.

## Install

Download the Apple Silicon DMG and its SHA-256 checksum from the [latest GitHub release](https://github.com/alzkdpf/TrafficLab/releases/latest). Open the DMG and drag **TrafficLab.app** into **Applications**. The installer includes mitmproxy and Python. Capture Chrome requires Google Chrome. Chrome DevTools MCP also requires Node.js and npx.

TrafficLab follows your macOS language and supports English and Korean. To override the language for TrafficLab, open **System Settings → General → Language & Region → Applications**, add TrafficLab, and choose a language. Reopen TrafficLab to apply the change. The published release may predate features described in this source checkout.

Current release builds use ad-hoc signing and are not notarized. [Apple’s guide to opening apps](https://support.apple.com/en-us/102445).

## Capture and inspect requests

1. Select **Start Capture**, then **Open Capture Chrome**. You can also point a test client at the local HTTP proxy at `127.0.0.1:8899`.
2. For HTTPS inspection, add the target under **Inspect Domains** and trust the TrafficLab capture CA on the test client.
3. Browse requests by domain, search URLs or response bodies, and filter by method, type or status.
4. Select a request to view headers and bodies. Use **Raw** or **Pretty** for line-numbered source. JSON supports folding, and HTML can be opened as a local preview in your browser.
5. Export the filtered list as JSON, HAR or CSV, or print it to PDF.

To simulate a response for a captured development API, right-click the request or choose **Actions → Create Response Override**. The rule keeps the original scheme, host, and port. Edit the path and query regex, HTTP status, content type and replacement body, or load the body from a local UTF-8 file. For HTTPS, the domain must be inspected and the client must trust the capture CA. Use **Response Overrides** above the request list to manage rules, and **Overridden Only** to filter the list to calls that received a replacement response.

Capture history uses a temporary local database for headers and bodies. The list shows up to 250 requests per page. The session retains up to 100,000 requests, with older records removed sooner if the database reaches its size limit. **Clear** removes the current history. The app discards session history on exit and cleans up abandoned sessions on the next launch. Export any capture you want to keep.

## Local development and Simulator

- In **Hosts Profiles**, add an entry such as `127.0.0.1:3000 app.example.test` and select **Save and Apply**. TrafficLab uses the port for its proxy routing and manages its own section in `/etc/hosts` after administrator authentication.
- Use **Open Capture Chrome** or **Open iOS Simulator** to test the same URL. The Simulator requires Xcode and an installed iOS runtime. Turn on **Simulator Proxy** to apply a temporary proxy to the configured test domains. TrafficLab preserves existing proxy settings.
- If a local HTTPS server uses mkcert or another private CA, add its public root CA PEM under **Engine Settings → Upstream TLS** and restart capture. This configures validation from TrafficLab to the server. HTTPS inspection also requires the client to trust TrafficLab’s capture CA.

## MCP

Enable **Allow Local MCP Connections** in **Engine Settings**, then choose **Claude** or **Codex** and your Desktop or CLI destination. TrafficLab checks both local MCP servers and provides a connection prompt. The TrafficLab server exposes requests, details, export and filter tools. Chrome DevTools MCP uses the dedicated Capture Chrome profile. See [MCP setup and permissions](docs/MCP.md).

## Build and test

Run these commands from the repository root on a Mac:

```sh
bash scripts/setup-engine.sh
bash scripts/build-app.sh
bash scripts/test-native.sh
PYTHONPATH=reference .runtime/bin/python -m unittest discover -s reference/tests -v
```

Build an installer on Apple Silicon with `bash scripts/build-dmg.sh`. See [security and release checks](SECURITY.md) before publishing.

The Python reference implementation contains the project configuration schema, custom command launcher, and TLS preflight. `validate` checks the schema, and `plan` checks the working directory and executable without running the command.

```sh
cd reference
python3 -m trafficlab validate ../examples/project.json
python3 -m trafficlab plan ../examples/project.json
```

For maintenance, see the [product specification](docs/SPEC.md), [architecture](docs/ARCHITECTURE.md), and [maintenance guide](docs/MAINTENANCE.md).

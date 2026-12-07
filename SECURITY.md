# Security and data handling

Use TrafficLab with traffic you own or have permission to inspect.

- Captured URLs, headers and bodies can contain personal data or credentials. TrafficLab masks common authorization and cookie headers, and a capture, export or MCP response can still contain sensitive data. Review them before sharing.
- Trust the capture CA only on development clients that need it. Keep the CA private key and the capture browser profile on the local machine.
- The proxy and the capture browser debugging endpoint listen on loopback. Chrome DevTools is available to local processes while the capture browser is open. Use the dedicated profile for test sessions.
- The TrafficLab MCP socket is restricted by local file permissions. The receiving AI client may process tool output remotely. Keep MCP disabled when sharing capture data with an AI client is unnecessary.
- Run project commands only from configurations you trust. They run with the current user's permissions.

The repository contains source code and test fixtures. Captures, the development runtime, generated app bundles and certificates are excluded. The bundled Public Suffix List retains its upstream license.

The development lock pins Brotli 1.2.1 and Tornado 6.6.2. The latter intentionally exceeds mitmproxy 12.3.0's declared Tornado upper bound to use a patched version. The supported integration is the `mitmdump` sidecar. The Python and TLS integration suites were run against that exact lock. Recheck the upstream constraint when updating mitmproxy.

## Release checks

Before a GitHub upload, run `python3 scripts/verify-release.py <DMG> <version>` against the exact artifact. Review the Git diff and run secret detection on the changed files. Audit the pinned Python lockfile with `pip-audit` and the pinned Chrome DevTools MCP package with `npm audit --omit=dev` in a temporary npm project. Verify the mounted app from a separate path and confirm the published asset's digest matches the audited file.

The DMG build removes the publicly disclosed eMudhra signing material from mitmproxy 12.3.0 and disables that optional signing mode. TrafficLab continues to use a locally generated capture CA. The release file scanner rejects embedded PEM private keys.

## Git checks

Enable the tracked hooks in each clone with `git config --local core.hooksPath .githooks`.
The pre-commit hook inspects staged blobs and commit email metadata, and the commit-msg hook checks the message. The pre-push hook checks the outgoing commit trees, including intermediate commits, and rejects personal email patterns, common secret formats, user-specific paths, captures, and generated files. Both hooks print the offending location without displaying the matched data. These checks complement the release artifact and dependency audits.

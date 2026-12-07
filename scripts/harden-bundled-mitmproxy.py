#!/usr/bin/env python3
"""Remove the compromised signing material from the pinned release runtime."""
from pathlib import Path
import re
import sys

package = Path(sys.argv[1]) / "mitmproxy"

certs = package / "certs.py"
patched, count = re.subn(r'^EMUDHRA_CHAIN_PEM = b"""\n.*?^"""\n', "", certs.read_text(),
                         flags=re.MULTILINE | re.DOTALL)
if count != 1:
    sys.exit("Bundled mitmproxy changed: review the signing material removal.")
certs.write_text(patched)

tls_config = package / "addons" / "tlsconfig.py"
source = tls_config.read_text()
begin = "            if ctx.options.emudhra or ctx.options.emudhra_old:\n"
end = "            if self.certstore.default_ca.has_expired():"
start = source.index(begin)
finish = source.index(end, start)
tls_config.write_text(source[:start] + begin +
                      '                raise exceptions.OptionsError("This signing mode is disabled in TrafficLab.")\n' +
                      source[finish:])

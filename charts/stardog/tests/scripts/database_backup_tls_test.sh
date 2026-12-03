#!/usr/bin/env bash
# Exercise the rendered trust initialization and real JVM TLS validation locally.
set -euo pipefail
CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
python3 - "$CHART_DIR" <<'PY'
import http.server
import os
from pathlib import Path
import re
import shutil
import ssl
import subprocess
import sys
import tempfile
import textwrap
import threading

chart = Path(sys.argv[1])
for tool in ('java', 'keytool', 'openssl'):
    if not shutil.which(tool):
        raise SystemExit('TLS regression test requires ' + tool)
rendered = subprocess.check_output([
    'helm', 'template', 'tls-test', str(chart),
    '--set', 'global.skipSecretValidation=true',
    '--set', 'databaseBackup.enabled=true,databaseBackup.cronjob.enabled=true',
    '--set', 'databaseBackup.credentialsSecret=db-user',
    '--set', 'databaseBackup.location.azure.existingSecretName=azure-url',
    '--set', 'tls.sparql.enabled=true,tls.sparql.required=true',
    '--set', 'tls.sparql.secretName=server-tls',
    '-s', 'templates/backup/database-job.yaml',
], text=True)
init = textwrap.dedent(rendered.split('                  #!/usr/bin/env bash\n', 1)[1].split('          containers:', 1)[0])
properties = subprocess.run(['java', '-XshowSettings:properties', '-version'], capture_output=True, text=True, check=True)
java_home = re.search(r'java.home = (.+)', properties.stderr).group(1).strip()

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'trusted connection')
    def log_message(self, *args):
        pass

with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    ca_dir = work / 'ca'; ca_dir.mkdir()
    trust_dir = work / 'trust'; trust_dir.mkdir()
    key = work / 'server.key'; cert = ca_dir / 'ca.pem'
    subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes',
                    '-keyout', str(key), '-out', str(cert), '-days', '1', '-subj', '/CN=localhost',
                    '-addext', 'subjectAltName=DNS:localhost', '-addext', 'basicConstraints=critical,CA:TRUE'],
                   check=True, capture_output=True)
    script = work / 'init.sh'
    script.write_text(init.replace('/etc/stardog-backup-trust', str(trust_dir))
                          .replace('/etc/stardog-backup-ca', str(ca_dir)))
    env = dict(os.environ, JAVA_HOME=java_home, SOURCE_PASS='changeit')
    result = subprocess.run(['bash', '-x', str(script)], env=env, capture_output=True, text=True)
    assert result.returncode == 0, result.stderr
    assert (trust_dir / 'trust.p12').is_file()
    server = http.server.HTTPServer(('127.0.0.1', 0), Handler)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    server.socket = context.wrap_socket(server.socket, server_side=True)
    thread = threading.Thread(target=server.serve_forever, daemon=True); thread.start()
    probe = work / 'TlsProbe.java'
    probe.write_text('''import java.net.URI;
public class TlsProbe {
    public static void main(String[] args) throws Exception {
        try (var input = URI.create(args[0]).toURL().openStream()) {
            System.out.print(new String(input.readAllBytes()));
        }
    }
}
''')
    options = re.search(r'value: "(-Djavax.net.ssl.trustStore=[^\n]+)"', rendered).group(1)
    options = options.replace('/etc/stardog-backup-trust', str(trust_dir))
    url = 'https://localhost:' + str(server.server_port)
    def connect(url, trusted):
        test_env = dict(os.environ)
        test_env.pop('JAVA_TOOL_OPTIONS', None)
        if trusted:
            test_env['JAVA_TOOL_OPTIONS'] = options
        return subprocess.run(['java', str(probe), url], env=test_env, capture_output=True, text=True)
    try:
        assert connect(url, False).returncode != 0, 'private CA unexpectedly trusted without setup'
        result = connect(url, True)
        assert result.returncode == 0 and result.stdout == 'trusted connection', result.stderr
        assert connect(url.replace('localhost', '127.0.0.1'), True).returncode != 0, 'hostname verification bypassed'
    finally:
        server.shutdown(); server.server_close(); thread.join()
    # The helper must reject invalid trust material and propagate keytool failures.
    cert.write_text('not a certificate')
    assert subprocess.run(['bash', str(script)], env=env, capture_output=True).returncode != 0
    (trust_dir / 'trust.p12').unlink(missing_ok=True)
    cert.write_text('')
    assert subprocess.run(['bash', str(script)], env=env, capture_output=True).returncode != 0
    print('PASS: rendered backup trust, private-CA TLS handshake, rejected untrusted CA/hostname mismatch and invalid bundle')
PY

#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - <<'PY'
import os, pathlib, subprocess, tempfile
source = pathlib.Path('files/pre-hook-script.sh').read_text()
start = source.index('generateTruststore() {')
end = source.index('########Need to clean up', start)
with tempfile.TemporaryDirectory() as td:
    root = pathlib.Path(td)
    store = root/'keystore'
    bin_dir = root/'bin'; bin_dir.mkdir()
    keytool = bin_dir/'keytool'
    keytool.write_text('''#!/bin/bash
if [[ "$1" == -importcert ]]; then
  printf '%s\\n' "$*" >> "$IMPORT_LOG"
  [[ "${FAIL_IMPORT:-0}" == 0 ]]
fi
''')
    keytool.chmod(0o755)
    ca = root/'ca.crt'
    ca.write_text('-----BEGIN CERTIFICATE-----\nfixture\n-----END CERTIFICATE-----\n')
    fn = source[start:end].replace('KEYSTORE_PATH="/var/opt/stardog/keystore"', 'KEYSTORE_PATH="$TEST_KEYSTORE_PATH"')
    command = 'findDefaultCacerts() { return 1; }\n' + fn + '\ngenerateTruststore test.p12 testpass changeit "$TEST_CA_PATH"\n'
    env = dict(os.environ, PATH=str(bin_dir)+':'+os.environ['PATH'],
               TMPDIR=str(root/'not-writable'), TEST_KEYSTORE_PATH=str(store),
               TEST_CA_PATH=str(ca), IMPORT_LOG=str(root/'imports'))
    result = subprocess.run(['bash', '-c', command], env=env, text=True, capture_output=True)
    assert result.returncode == 0, result.stderr
    assert 'extra-ca-ca-001' in (root/'imports').read_text()
    assert not list(store.glob('ca.*'))
    result = subprocess.run(['bash', '-c', command], env=dict(env, FAIL_IMPORT='1'), text=True, capture_output=True)
    assert result.returncode != 0
    assert 'Failed to import additional CA certificate' in result.stderr
    assert 'Truststore generated at:' not in result.stdout
    assert not list(store.glob('ca.*'))
print('TLS truststore read-only filesystem regressions passed')
PY

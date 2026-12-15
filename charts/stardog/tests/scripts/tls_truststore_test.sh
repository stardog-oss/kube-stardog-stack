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
operation="$1"; shift
alias=""; cert=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -alias) alias="$2"; shift 2 ;;
    -file) cert="$2"; shift 2 ;;
    *) shift ;;
  esac
done
case "$operation" in
  -list) [[ -f "$KEYTOOL_STATE/$alias" ]] ;;
  -delete)
    [[ "${FAIL_DELETE:-0}" == 0 ]] || exit 1
    rm -f "$KEYTOOL_STATE/$alias" ;;
  -printcert) [[ "${FAIL_VALIDATION:-0}" == 0 ]] ;;
  -importcert)
    printf '%s\\n' "$alias" >> "$IMPORT_LOG"
    [[ "${FAIL_IMPORT:-0}" == 0 ]] || exit 1
    [[ ! -e "$KEYTOOL_STATE/$alias" ]] || exit 1
    cp "$cert" "$KEYTOOL_STATE/$alias" ;;
  *) exit 0 ;;
esac
''')
    keytool.chmod(0o755)
    ca = root/'ca.crt'
    ca.write_text('-----BEGIN CERTIFICATE-----\nfixture\n-----END CERTIFICATE-----\n')
    fn = source[start:end].replace('KEYSTORE_PATH="/var/opt/stardog/keystore"', 'KEYSTORE_PATH="$TEST_KEYSTORE_PATH"')
    command = 'findDefaultCacerts() { return 1; }\n' + fn + '\ngenerateTruststore test.p12 testpass changeit "$TEST_CA_PATH"\n'
    state = root/'state'; state.mkdir()
    env = dict(os.environ, KEYTOOL_STATE=str(state), PATH=str(bin_dir)+':'+os.environ['PATH'],
               TMPDIR=str(root/'not-writable'), TEST_KEYSTORE_PATH=str(store),
               TEST_CA_PATH=str(ca), IMPORT_LOG=str(root/'imports'))
    result = subprocess.run(['bash', '-c', command], env=env, text=True, capture_output=True)
    assert result.returncode == 0, result.stderr
    assert 'extra-ca-ca-001' in (root/'imports').read_text()
    assert not list(store.glob('ca.*'))
    # A retry encounters the alias retained by the first attempt.
    result = subprocess.run(['bash', '-c', command], env=env, text=True, capture_output=True)
    assert result.returncode == 0, result.stderr
    ca.write_text('-----BEGIN CERTIFICATE-----\nrotated-fixture\n-----END CERTIFICATE-----\n')
    result = subprocess.run(['bash', '-c', command], env=env, text=True, capture_output=True)
    assert result.returncode == 0, result.stderr
    assert (state/'extra-ca-ca-001').read_text() == ca.read_text()
    for flag, message in [
        ('FAIL_VALIDATION', 'Invalid additional CA certificate'),
        ('FAIL_DELETE', 'Failed to replace additional CA certificate'),
        ('FAIL_IMPORT', 'Failed to import additional CA certificate'),
    ]:
        result = subprocess.run(['bash', '-c', command], env=dict(env, **{flag: '1'}), text=True, capture_output=True)
        assert result.returncode != 0, flag
        assert message in result.stderr, result.stderr
        assert 'Truststore generated at:' not in result.stdout
        assert not list(store.glob('ca.*'))
print('TLS truststore read-only filesystem, retry, rotation, and failure regressions passed')
PY

#!/usr/bin/env bash
set -euo pipefail
chart_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
python3 - "$chart_root/files/recovery-probe.sh" <<'PY'
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

PROBE = sys.argv.pop()


class RecoveryProbeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.child = subprocess.Popen(['sleep', '60'])
        # No real network or Stardog instance: the fake endpoint appears only
        # after both ZooKeeper and server-initialization gates have completed.
        curl = self.root / 'curl'
        curl.write_text('''#!/bin/bash
printf '%s\\n' "$@" > "$STARDOG_RECOVERY_STATE_DIR/curl-args"
[[ -f "$STARDOG_RECOVERY_STATE_DIR/zookeeper-ready" && -f "$STARDOG_RECOVERY_STATE_DIR/server-ready" ]] || exit 7
''')
        curl.chmod(0o755)
        self.env = dict(os.environ, PATH=str(self.root) + os.pathsep + os.environ['PATH'],
                        STARDOG_RECOVERY_STATE_DIR=str(self.root), PORT='5820', SSLPORT='5821')
        self.state('normal', 'running', str(self.child.pid))

    def tearDown(self):
        self.child.terminate()
        self.child.wait()
        self.tmp.cleanup()

    def state(self, mode, phase, pid=''):
        (self.root / 'state').write_text(f'{mode}|{mode}|{phase}|{pid}\n')

    def probe(self, kind):
        return subprocess.run(['bash', PROBE, kind], env=self.env,
                              capture_output=True, text=True).returncode

    def test_startup_waits_for_zookeeper_and_server_then_retains_real_liveness(self):
        # More failures than the default liveness threshold are allowed during
        # startup. Helm tests verify these checks are installed as startupProbe,
        # which Kubernetes uses to gate ordinary liveness/readiness probes.
        for _ in range(4):
            self.assertNotEqual(self.probe('startup'), 0)
        self.assertIsNone(self.child.poll())
        (self.root / 'zookeeper-ready').touch()
        self.assertNotEqual(self.probe('startup'), 0)
        (self.root / 'server-ready').touch()
        self.assertEqual(self.probe('startup'), 0)
        self.assertIn('/admin/alive', (self.root / 'curl-args').read_text())
        self.assertEqual(self.probe('readiness'), 0)
        self.assertIn('/admin/healthcheck', (self.root / 'curl-args').read_text())
        (self.root / 'server-ready').unlink()
        self.assertNotEqual(self.probe('liveness'), 0)
        self.state('normal', 'failed')
        self.assertNotEqual(self.probe('startup'), 0)

    def test_recovery_modes_pass_startup_but_never_become_ready(self):
        for mode, phase in [('shell', 'running'), ('safe', 'running'), ('safe', 'blocked'), ('invalid', 'blocked')]:
            with self.subTest(mode=mode, phase=phase):
                self.state(mode, phase)
                self.assertEqual(self.probe('startup'), 0)
                self.assertEqual(self.probe('liveness'), 0)
                self.assertNotEqual(self.probe('readiness'), 0)
        self.assertFalse((self.root / 'curl-args').exists())

    def test_required_tls_applies_to_startup_probe(self):
        (self.root / 'zookeeper-ready').touch()
        (self.root / 'server-ready').touch()
        self.env['STARDOG_RECOVERY_TLS_REQUIRED'] = 'true'
        self.assertEqual(self.probe('startup'), 0)
        args = (self.root / 'curl-args').read_text()
        self.assertIn('https://127.0.0.1:5821/admin/alive', args)


unittest.main()
PY

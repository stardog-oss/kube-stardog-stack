#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - <<'PY'
import os, pathlib, subprocess, tempfile
root = pathlib.Path.cwd()
with tempfile.TemporaryDirectory() as tmp:
    tmp = pathlib.Path(tmp)
    bin = tmp / 'bin'; bin.mkdir()
    for name, body in {
        'timeout': 'shift; exec "$@"',
        'admin': 'touch "$STARDOG_HOME/stardog.node-id"; echo restored >> "$CALLS"',
    }.items():
        path = bin / name
        path.write_text('#!/bin/bash\n' + body + '\n'); path.chmod(0o755)
    env = dict(os.environ, PATH=str(bin)+':'+os.environ['PATH'],
        STARDOG_ADMIN=str(bin/'admin'), POD_NAME='node-0', RESTORE_ID='test',
        RESTORE_BACKUP_PATH='backups', RESTORE_BACKUP_ID='7', RESTORE_TIMEOUT_SECONDS='30',
        RESTORE_SOURCE_ROOT=str(tmp), RESTORE_S3_BUCKET='my.backups',
        RESTORE_S3_REGION='us-east-1', RESTORE_S3_NODE_ID='source-node',
        AWS_ACCESS_KEY_ID='test', AWS_SECRET_ACCESS_KEY='test', CALLS=str(tmp/'calls'))
    (tmp/'backups').mkdir()
    for source in ['persistentVolume', 'azure', 's3']:
        home = tmp/source; home.mkdir()
        env.update(STARDOG_HOME=str(home), RESTORE_SOURCE_TYPE=source)
        subprocess.run(['bash', 'files/restore.sh'], env=env, check=True)
        assert not (home/'stardog.node-id').exists()
        assert (home/'.restore/test.complete').exists()
        before = (tmp/'calls').read_text()
        subprocess.run(['bash', 'files/restore.sh'], env=env, check=True)
        assert (tmp/'calls').read_text() == before
    # Exercise the actual metadata listing block with a two-page S3 response.
    template = (root/'templates/backup/job.yaml').read_text()
    block = template[template.index('                  S3_PREFIX='):template.index('                  RESTORE_VALUES=')]
    curl = bin/'curl'
    curl.write_text('''#!/bin/bash
printf '%s\\n' "$*" >> "$REQUESTS"
case "$*" in
  *continuation-token=next*) echo '<ListBucketResult><Contents><Key>backups/node-uuid/meta/7</Key></Contents></ListBucketResult>' ;;
  *) echo '<ListBucketResult><IsTruncated>true</IsTruncated><NextContinuationToken>next</NextContinuationToken></ListBucketResult>' ;;
esac
'''); curl.chmod(0o755)
    env.update(AWS_BUCKET='my.backups', AWS_BUCKET_DIR='backups', AWS_REGION='us-east-1',
               BACKUP_ID='7', REQUESTS=str(tmp/'requests'))
    subprocess.run(['bash', '-ec', block+'\n[ "$RESTORE_NODE_ID" = node-uuid ]'], env=env, check=True)
    requests = (tmp/'requests').read_text().splitlines()
    assert len(requests) == 2
    assert all('https://s3.us-east-1.amazonaws.com/my.backups/' in r for r in requests)
    assert 'continuation-token=next' in requests[1]
print('Restore and S3 metadata regressions passed')
PY

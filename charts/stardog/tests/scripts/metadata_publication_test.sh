#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - <<'PY'
import os, pathlib, subprocess, tempfile
from urllib.parse import quote

def render(backend):
    flags = 'image.tag=12.2.1,backup.enabled=true,backup.cronjob.enabled=true,backup.restoreMetadata.enabled=true'
    if backend == 's3':
        flags += ',backup.location.s3.enabled=true,backup.location.s3.accessKey=test,backup.location.s3.secretKey=test'
    else:
        flags += ',backup.location.persistentVolume.enabled=true,backup.location.persistentVolume.customPersitentVolumeClaim=test'
    return subprocess.check_output(['helm', 'template', 'review', '.', '-f', '../../values.skip-secret-validation.yaml', '--set', flags, '-s', 'templates/backup/job.yaml'], text=True)

with tempfile.TemporaryDirectory() as temporary:
    root = pathlib.Path(temporary)
    template = render('pvc')
    block = template[template.index('                  METADATA_DIR='):template.index('                  echo "Restore values written to ${VERSIONED_FILE}')]
    block = block.replace('/var/opt/stardog/backups/.restore', str(root/'metadata'))
    env = dict(os.environ, BACKUP_ID='7', BACKUP_RELATIVE_PATH='backups/node')
    for operation in ['success', 'mkdir', 'write', 'first-mv', 'cp', 'last-mv']:
        subprocess.run(['rm', '-rf', str(root/'metadata')], check=True)
        (root/'metadata').mkdir()
        latest = root/'metadata/latest-values.yaml'
        latest.write_text('previous backup\n')
        injection = ''
        if operation == 'mkdir':
            injection = 'mkdir() { return 1; }; '
        elif operation == 'write':
            (root/'metadata/backup-7-values.yaml.tmp').mkdir()
        elif operation == 'cp':
            injection = 'cp() { return 1; }; '
        elif operation in ['first-mv', 'last-mv']:
            target = 'backup-7-values.yaml' if operation == 'first-mv' else 'latest-values.yaml'
            injection = f'mv() {{ case "$2" in */{target}) return 1 ;; *) command mv "$@" ;; esac; }}; '
        result = subprocess.run(['bash', '-c', 'set +e; '+injection+block], env=env, capture_output=True, text=True)
        if operation == 'success':
            assert result.returncode == 0, result.stderr
            assert 'backupId:' in latest.read_text(), latest.read_text()
        else:
            assert result.returncode != 0, operation
            assert 'restore metadata publication failed' in result.stderr, operation
            assert latest.read_text() == 'previous backup\n', operation
    # Execute the rendered upload with a fake curl that requires literal URLs.
    s3 = render('s3')
    upload = s3[s3.index('                  encode_s3_key()'):s3.index('                  echo "Restore values written to s3:')]
    stub = root/'curl'
    stub.write_text('''#!/bin/bash
case " $* " in *" --globoff "*) ;; *) exit 99 ;; esac
case " $* " in *" --path-as-is "*) ;; *) exit 98 ;; esac
printf '%s\\n' "${@: -1}" >> "$REQUESTS"
cat > /dev/null
''')
    stub.chmod(0o755)
    env.update(PATH=str(root)+':'+os.environ['PATH'], RESTORE_VALUES='test', RESTORE_VALUES_LENGTH='5', S3_ENDPOINT='https://example.invalid/bucket', AWS_REGION='us-east-1', AWS_ACCESS_KEY_ID='test', AWS_SECRET_ACCESS_KEY='test', REQUESTS=str(root/'requests'))
    keys = ['restore[1-2]/backup.yaml', 'restore{a,b}/latest.yaml',
            'restore metadata/backup.yaml', 'restore#metadata/latest.yaml',
            'restore?metadata/100%.yaml', 'répertoire/备份.yaml',
            "restore'quoted/backup.yaml", 'restore/../literal.yaml']
    for key in keys:
        (root/'requests').unlink(missing_ok=True)
        env.update(VERSIONED_KEY=key, LATEST_KEY=key + '.latest')
        subprocess.run(['bash', '-c', upload], env=env, check=True)
        assert (root/'requests').read_text().splitlines() == [
            'https://example.invalid/bucket/' + quote(k, safe='/')
            for k in [key, key + '.latest']], key
print('Metadata publication: success, five filesystem failures, and encoded S3 keys passed')
PY

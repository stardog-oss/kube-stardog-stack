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
    # Execute rendered metadata code, then load its output through Helm's YAML parser.
    rendered = subprocess.check_output([
        'helm', 'template', 'review', '.', '-f', '../../values.skip-secret-validation.yaml',
        '--set', 'image.tag=12.2.1,backup.enabled=true,backup.cronjob.enabled=true,backup.restoreMetadata.enabled=true,backup.location.s3.enabled=true,backup.location.s3.bucketName=test,backup.location.s3.region=us-east-1,backup.location.s3.accessKey=test,backup.location.s3.secretKey=test',
        '-s', 'templates/backup/job.yaml'], text=True)
    block = rendered[rendered.index('                  yaml_quote()'):rendered.index('                  METADATA_PREFIX=')]
    node = '881a39ca-cb9e-49eb-ba30-f99efac9ccf7'
    generated = tmp/'generated.yaml'
    env.update(AWS_BUCKET='my.backups', AWS_REGION='cn-north-1', BACKUP_OUTPUT='BackupId: 7',
               GENERATED=str(generated))
    for prefix in ['*archive', "it's backups", 'yes', 'backups']:
        env.update(AWS_BUCKET_DIR=prefix, BACKUP_ABSOLUTE_PATH=f's3:///my.backups/{prefix}/{node}/meta/7')
        subprocess.run(['bash', '-ec', block+'\nprintf "%s\\n" "$RESTORE_VALUES" > "$GENERATED"\n[ "$S3_ENDPOINT" = "https://s3.cn-north-1.amazonaws.com.cn/my.backups" ]'], env=env, check=True)
        values = generated.read_text()
        assert f'nodeId: "{node}"' in values
        assert f'path: "{prefix}"' in values
        subprocess.run(['helm', 'template', 'review', '.', '-f', '../../values.skip-secret-validation.yaml',
            '-f', str(generated), '--set', 'image.tag=12.2.1', '-s', 'templates/statefulset.yaml'],
            check=True, stdout=subprocess.DEVNULL)
    # Never guess a node when the completed backup only reports a shared prefix.
    env['BACKUP_ABSOLUTE_PATH'] = 's3:///my.backups/backups'
    result = subprocess.run(['bash', '-ec', block], env=env, capture_output=True)
    assert result.returncode != 0
    assert b'refusing to generate restore metadata' in result.stderr
    # Stardog 12's real output reports a bucket and prefix, without a UUID.
    output = 'Backup of Stardog server and all the databases saved to my.backups and key backups in 00:00:04.448 ms. BackupId: 4'
    env.update(BACKUP_OUTPUT=output, AWS_BUCKET_DIR='backups', S3_SOURCE_NODE_ID=node)
    env['BACKUP_ABSOLUTE_PATH'] = subprocess.check_output(
        ['bash', '-c', "printf '%s\\n' \"$BACKUP_OUTPUT\" | sed -n 's/.*saved to \\(.*\\) in [0-9].*/\\1/p' | tail -1"],
        env=env, text=True).strip()
    assert env['BACKUP_ABSOLUTE_PATH'] == 'my.backups and key backups'
    for path in ['my.backups and key backups', 's3:///my.backups/backups', 's3://my.backups/backups/']:
        env['BACKUP_ABSOLUTE_PATH'] = path
        subprocess.run(['bash', '-ec', block+'\nprintf "%s\\n" "$RESTORE_VALUES" > "$GENERATED"'], env=env, check=True)
        values = generated.read_text()
        assert f'nodeId: "{node}"' in values
        assert 'backupId: "4"' in values
        assert 'path: "backups"' in values
    # Configuring a UUID must not override a conflicting reported source/location.
    other_node = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
    for path in [f's3:///my.backups/backups/{other_node}/meta/4',
                 'another.bucket and key backups', 'my.backups and key another-prefix',
                 's3:///my.backups/another-prefix', '', 'unexpected output']:
        env['BACKUP_ABSOLUTE_PATH'] = path
        result = subprocess.run(['bash', '-ec', block], env=env, capture_output=True)
        assert result.returncode != 0, path
        assert b'refusing to generate restore metadata' in result.stderr
    env.update(BACKUP_ABSOLUTE_PATH='my.backups and key backups', S3_SOURCE_NODE_ID='invalid-node')
    result = subprocess.run(['bash', '-ec', block], env=env, capture_output=True)
    assert result.returncode != 0
    assert b'must be the source Stardog node UUID' in result.stderr
    # Automatic discovery reads the mounted source file before backup and checks it after.
    capture_start = rendered.index('              # Capture the identity')
    capture_end = rendered.index('              STORAGE_TYPE=', capture_start)
    capture = rendered[capture_start:capture_end]
    identity_file = tmp/'source-node-id'
    identity_file.write_text(node+'\n')
    env.update(S3_SOURCE_NODE_ID_FILE=str(identity_file), S3_SOURCE_NODE_ID='',
               BACKUP_ABSOLUTE_PATH='my.backups and key backups')
    subprocess.run(['bash', '-ec', capture+block+'\nprintf "%s\\n" "$RESTORE_VALUES" > "$GENERATED"'], env=env, check=True)
    assert f'nodeId: "{node}"' in generated.read_text()
    # A changed identity cannot be paired with the just-completed backup.
    env['S3_SOURCE_NODE_ID'] = node
    identity_file.write_text(other_node+'\n')
    decoder = (root/'files/read-node-id.sh').read_text()
    result = subprocess.run(['bash', '-ec', decoder+'\n'+block], env=env, capture_output=True)
    assert result.returncode != 0
    assert b'identity changed during backup' in result.stderr
    identity_file.write_text('not-a-node-id\n')
    result = subprocess.run(['bash', '-ec', capture], env=env, capture_output=True)
    assert result.returncode != 0
    assert b'identity is missing or invalid' in result.stderr
    # Real Stardog binary record: member.id key, type 0x80, length-prefixed UUID.
    header = bytes.fromhex('000000096d656d6265722e69640000008000000024')
    for content in [header+node.encode(), node.encode(), (node+'\r\n').encode()]:
        identity_file.write_bytes(content)
        result = subprocess.run(['bash', '-ec', capture+block+'\nprintf "%s\\n" "$RESTORE_VALUES" > "$GENERATED"'], env=env, capture_output=True)
        assert result.returncode == 0, result.stderr
        assert b'null byte' not in result.stderr
        assert f'nodeId: "{node}"' in generated.read_text()
    for content in [header+node[:-1].encode(), header+b'x'*36, b'\x00'*36, b'', header+node.encode()+b'extra']:
        identity_file.write_bytes(content)
        result = subprocess.run(['bash', '-ec', capture], env=env, capture_output=True)
        assert result.returncode != 0
        assert b'identity is missing or invalid' in result.stderr
    env['S3_SOURCE_NODE_ID_FILE'] = str(tmp/'missing-node-id')
    result = subprocess.run(['bash', '-ec', capture], env=env, capture_output=True)
    assert result.returncode != 0
    azure_flags = ['--set', 'image.tag=12.2.1,restore.enabled=true,restore.id=test,restore.source.type=azure,restore.source.path=backups,restore.source.azure.accountName=test,restore.source.azure.containerName=test,restore.source.azure.credentialsSecret=test,restore.safety.confirmEmptyVolumes=true', '--set-string', 'restore.source.backupId=7']
    for namespace in ['recovery-one', 'recovery-two']:
        azure = subprocess.check_output(['helm', 'template', 'review', '.', '-n', namespace,
            '-f', '../../values.skip-secret-validation.yaml', '-s', 'templates/restore-azure-volume.yaml'] + azure_flags, text=True)
        name = f'stardog-review-{namespace}-restore-azure-pv'
        assert f'name: {name}\n' in azure
        assert f'volumeName: {name}\n' in azure
        assert 'name: stardog-review-restore-azure-pvc\n' in azure
    disabled = subprocess.check_output(['helm', 'template', 'review', '.',
        '-f', '../../values.skip-secret-validation.yaml', '--set-string', 'restore.enabled=false'], text=True)
    assert 'name: restore-stardog' not in disabled
    assert 'kind: PersistentVolume\n' not in disabled
print('Restore and S3 metadata regressions passed')
PY

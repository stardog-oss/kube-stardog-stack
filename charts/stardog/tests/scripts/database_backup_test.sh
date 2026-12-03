#!/usr/bin/env bash
# Run the rendered database backup command with a mocked Stardog CLI.
set -euo pipefail
CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
python3 - "$CHART_DIR" <<'PY'
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap

chart = Path(sys.argv[1])
rendered = subprocess.check_output([
    'helm', 'template', 'test', str(chart),
    '--set', 'global.skipSecretValidation=true',
    '--set', 'databaseBackup.enabled=true', '--set', 'databaseBackup.cronjob.enabled=true',
    '--set', 'databaseBackup.credentialsSecret=db-user',
    '--set', 'databaseBackup.location.azure.existingSecretName=azure-url',
    '-s', 'templates/backup/database-job.yaml',
], text=True)
block = rendered.split('                  #!/usr/bin/env bash\n', 1)[1].split('          volumes:', 1)[0]
script = textwrap.dedent(block)
password = 'PASSWORD_SENTINEL space * $(touch EVALUATED)'
url = 'https://account.blob.core.windows.net/container/prefix?sv=1&sig=SAS_SENTINEL%2B%2F%3D'
table = '+-------------+\n| Databases   |\n+-------------+\n| db1         |\n| Databases   |\n| db2         |\n+-------------+\n'

with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    log = work / 'commands.jsonl'
    mock = work / 'stardog-admin'
    mock.write_text('''#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
with open(os.environ['COMMAND_LOG'], 'a') as f:
    f.write(json.dumps(args) + '\\n')
if args[3] == 'list':
    print(os.environ['LIST_OUTPUT'])
    sys.exit(int(os.environ.get('LIST_STATUS', '0')))
# Deliberately echo credentials like a failing CLI might. The runner must not leak them.
print(os.environ['BACKUP_URL'])
print(os.environ['STARDOG_PASSWORD'], file=sys.stderr)
sys.exit(17 if args[-1] == os.environ.get('FAIL_DATABASE') else 0)
''')
    mock.chmod(0o755)
    runner = work / 'runner.sh'
    runner.write_text(script.replace('/opt/stardog/bin/stardog-admin', str(mock)))
    subprocess.run(['bash', '-n', str(runner)], check=True)
    base = dict(os.environ, COMMAND_LOG=str(log), STARDOG_HOST='http://host:5820',
                STARDOG_USERNAME='backup user', STARDOG_PASSWORD=password,
                BACKUP_PROVIDER='azure', BACKUP_URL=url, BACKUP_DATABASES='', LIST_OUTPUT=table,
                BACKUP_RUN_ID='test-run')

    def run(expected=0, **overrides):
        log.write_text('')
        result = subprocess.run(['bash', '-x', str(runner)], env=dict(base, **overrides),
                                cwd=work, capture_output=True, text=True)
        assert result.returncode == expected, (result.returncode, result.stdout, result.stderr)
        for secret in (password, overrides.get('BACKUP_URL', url), 'SAS_SENTINEL', 'ACCESS_SENTINEL', 'SECRET_SENTINEL'):
            assert not secret or secret not in result.stdout + result.stderr, 'secret leaked into pod logs'
        assert not (work / 'EVALUATED').exists(), 'shell evaluated a credential'
        calls = [json.loads(line) for line in log.read_text().splitlines()]
        for args in calls:
            assert args[args.index('-u') + 1] == 'backup user'
            assert args[args.index('-p') + 1] == password
            assert args[2] == 'db', 'used server backup instead of database backup'
            if args[3] == 'backup':
                path, query = overrides.get('BACKUP_URL', url).split('?', 1)
                assert args[args.index('--to') + 1] == path + '/' + overrides.get('BACKUP_RUN_ID', 'test-run') + '?' + query
                assert args[-2] == '--'
        return calls

    calls = run()
    assert [args[-1] for args in calls[1:]] == ['db1', 'Databases', 'db2']
    calls = run(BACKUP_DATABASES='db2\ndb1')
    assert [args[-1] for args in calls] == ['db2', 'db1'], 'listed databases despite explicit selection'
    first = run(BACKUP_DATABASES='db1', BACKUP_RUN_ID='first-run')[0]
    second = run(BACKUP_DATABASES='db1', BACKUP_RUN_ID='retry-run')[0]
    assert first[first.index('--to') + 1] != second[second.index('--to') + 1], 'runs share a backup prefix'
    assert not run(expected=1, BACKUP_RUN_ID='../invalid')
    calls = run(expected=1, FAIL_DATABASE='db1')
    assert calls[-1][-1] == 'db2', 'did not attempt remaining databases after one failure'
    assert len(run(expected=1, LIST_STATUS='17')) == 1
    for listing in ('', 'No databases in the system; use create.', '| Databases |\n',
                    '| Wrong header |\n| db1 |', '| Databases |\n| db1;bad |'):
        assert len(run(expected=1, LIST_OUTPUT=listing)) == 1
    assert not run(expected=1, BACKUP_DATABASES='db1;touch EVALUATED')
    for invalid_url in ('', 's3:///bucket/prefix', 'https://account/container',
                        'https://account/container?', 'https://account/container?sig=a b'):
        assert not run(expected=1, BACKUP_URL=invalid_url)
    assert not run(expected=1, BACKUP_PROVIDER='gcp')
    # S3 uses the same runner for encoded credentials, IAM, custom endpoints and discovery.
    s3_urls = [
        's3:///bucket/path%20prefix?region=us-east-1&AWS_ACCESS_KEY_ID=ACCESS_SENTINEL&AWS_SECRET_ACCESS_KEY=SECRET_SENTINEL%2B%2F%3D%26',
        's3:///bucket?region=us-east-1',
        's3://minio.example:9000/bucket/prefix?region=us-east-1&AWS_ACCESS_KEY_ID=access&AWS_SECRET_ACCESS_KEY=secret',
    ]
    for destination in s3_urls:
        calls = run(BACKUP_PROVIDER='s3', BACKUP_URL=destination)
        assert len(calls) == 4, 'S3 did not discover and back up all visible databases'
        calls = run(BACKUP_PROVIDER='s3', BACKUP_URL=destination, BACKUP_DATABASES='db2\ndb1')
        assert [args[-1] for args in calls] == ['db2', 'db1']
        calls = run(expected=1, BACKUP_PROVIDER='s3', BACKUP_URL=destination, FAIL_DATABASE='db1')
        assert calls[-1][-1] == 'db2', 'S3 stopped after one failed backup'
    for destination in (
        'https://bucket/prefix?region=us-east-1',
        's3://bucket/prefix?region=us-east-1',  # AWS bucket belongs in the path, not authority.
        's3:///bucket/prefix',
        's3:///bucket/prefix?region=',
        's3:///bucket/prefix?region=us-east-1&region=us-east-2',
        's3:///bucket/prefix?region=us-east-1&AWS_ACCESS_KEY_ID=access',
        's3:///bucket/prefix?region=us-east-1&AWS_SECRET_ACCESS_KEY=secret',
        's3:///bucket/prefix?region=us-east-1&AWS_ACCESS_KEY_ID=a&AWS_SECRET_ACCESS_KEY=',
        's3:///bucket/prefix?region=us-east-1&AWS_ACCESS_KEY_ID=a&AWS_ACCESS_KEY_ID=b&AWS_SECRET_ACCESS_KEY=c',
        's3:///bucket/prefix?region=us-east-1&AWS_SESSION_TOKEN=unsupported',
        's3:///bucket/prefix?region=us-east-1#fragment',
        's3:///bucket/path with space?region=us-east-1',
        's3://host:0/bucket/prefix?region=us-east-1',
        's3://host:65536/bucket/prefix?region=us-east-1',
        's3://host:1234567890123456789012345/bucket/prefix?region=us-east-1',
    ):
        assert not run(expected=1, BACKUP_PROVIDER='s3', BACKUP_URL=destination), 'invalid S3 URL reached CLI'

    # Enabling database backups must not change the rendered CSI server-backup resources.
    args = ['helm', 'template', 'test', str(chart), '--set', 'global.skipSecretValidation=true',
            '--set', 'backup.enabled=true', '--set', 'backup.cronjob.enabled=true',
            '--set', 'backup.location.azure.enabled=true', '--set', 'backup.location.azure.accountName=account',
            '--set', 'backup.location.azure.accountKey=key', '--set', 'backup.location.azure.containerName=container']
    extra = ['--set', 'databaseBackup.enabled=true', '--set', 'databaseBackup.cronjob.enabled=true', '--set', 'databaseBackup.credentialsSecret=db-user',
             '--set', 'databaseBackup.location.azure.existingSecretName=azure-url']
    s3_extra = extra + ['--set', 'databaseBackup.location.provider=s3',
                       '--set', 'databaseBackup.location.s3.existingSecretName=s3-url']
    for template in ('backup/job.yaml', 'backup/persistent-volume.yaml', 'backup/persistent-volume-claim.yaml',
                     'storage-class.yaml', 'statefulset.yaml'):
        before = subprocess.check_output(args + ['-s', 'templates/' + template], text=True)
        for provider_args in (extra, s3_extra):
            after = subprocess.check_output(args + provider_args + ['-s', 'templates/' + template], text=True)
            assert before == after, 'database backups changed CSI behaviour: ' + template

    # Remote database backups must not require disabling file-based server backups.
    for props in ('', 'pack.backups.replicated.scheme=file'):
        clustered = args + ['--set', 'cluster.enabled=true', '--set', 'cluster.zookeeperService=zk:2181',
                            '--set-string', 'stardogProperties=' + props]
        for template in ('configmap.yaml', 'statefulset.yaml', 'backup/job.yaml'):
            before = subprocess.check_output(clustered + ['-s', 'templates/' + template], text=True)
            for provider_args in (extra, s3_extra):
                after = subprocess.check_output(clustered + provider_args + ['-s', 'templates/' + template], text=True)
                assert before == after, 'database backups changed clustered server backups: ' + template

    # Long release names must stay distinct and fit Kubernetes' CronJob name limit.
    names = []
    for release in ('shared-very-long-release-prefix-one', 'shared-very-long-release-prefix-two'):
        output = subprocess.check_output([
            'helm', 'template', release, str(chart), *extra,
            '--set', 'global.skipSecretValidation=true',
            '-s', 'templates/backup/database-job.yaml',
        ], text=True)
        name = next(line.strip().split(': ', 1)[1] for line in output.splitlines() if line.startswith('  name:'))
        assert len(name) <= 52, 'CronJob name exceeds the Kubernetes limit'
        names.append(name)
    assert names[0] != names[1], 'long release names produced colliding CronJob names'
    print('PASS: discovery, explicit selection, CLI arguments, failure propagation, URL validation, secret handling and CSI compatibility')
PY

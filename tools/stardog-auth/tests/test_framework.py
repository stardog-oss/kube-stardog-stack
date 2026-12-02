import copy
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from stardog_auth.runner import AuthError, Redactor, Runner


class FrameworkTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.work = Path(self.tmp.name)
        self.calls = self.work / 'calls.jsonl'
        self.requests = self.work / 'requests.jsonl'
        self.response = self.work / 'response.json'
        self.response.write_text(json.dumps({'version': 1, 'access_token': 'TOKEN_SENTINEL', 'expires_at': time.time()+3600}))
        self.provider = self.executable('provider', '''import json,sys
from pathlib import Path
root=Path(__file__).parent
request=json.load(sys.stdin)
with (root/'requests.jsonl').open('a') as stream: stream.write(json.dumps(request)+'\\n')
print((root/'response.json').read_text())
''')
        self.cli = self.executable('stardog-cli', '''import json,sys
from pathlib import Path
root=Path(__file__).parent
with (root/'calls.jsonl').open('a') as stream: stream.write(json.dumps(sys.argv[1:])+'\\n')
if '--token' in sys.argv:
 credential=sys.argv[sys.argv.index('--token')+1]
else:
 credential=sys.argv[sys.argv.index('-p')+1]
print('command result '+credential)
print('diagnostic '+credential,file=sys.stderr)
sys.exit(int((root/'status').read_text()) if (root/'status').exists() else 0)
''')
        self.config = {
            'version': 1, 'mode': 'token',
            'executables': {'stardog-admin': str(self.cli), 'stardog': str(self.cli)},
            'provider': {'command': [str(self.provider)], 'settings': {
                'audience': 'urn:stardog', 'scopes': ['urn:stardog/.default'],
                'identity': {'client_id': 'workload'},
                'credentials': {'client_secret_file': '/mounted/secret'},
            }},
        }

    def executable(self, name, body):
        p = self.work / name
        p.write_text('#!'+sys.executable+'\n'+body)
        p.chmod(0o755)
        return p

    def run_cli(self, runner=None, tool='stardog-admin', command=('db','list'), arguments=()):
        out, err = io.BytesIO(), io.BytesIO()
        code = (runner or Runner(self.config)).run(tool, command, arguments, server='https://stardog.example:5821', stdout=out, stderr=err)
        return code, out.getvalue(), err.getvalue()

    def records(self, path):
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def test_admin_auth_precedes_options_and_positional_separator(self):
        args=['--to', 'https://storage/prefix?sig=$(touch NEVER)&x=1', '--', 'database']
        code,out,err=self.run_cli(command=('db','backup'),arguments=args)
        self.assertEqual(code,0)
        self.assertEqual(self.records(self.calls)[0],['--server','https://stardog.example:5821','db','backup','--token','TOKEN_SENTINEL',*args])
        self.assertNotIn(b'TOKEN_SENTINEL',out+err)
        self.assertIn(b'[REDACTED]',out+err)
        self.assertFalse((self.work/'NEVER').exists())

    def test_query_auth_precedes_database_and_query(self):
        self.run_cli(tool='stardog',command=('query',),arguments=['--','db1','SELECT * WHERE { ?s ?p ?o }'])
        self.assertEqual(self.records(self.calls)[0][2:6],['query','--token','TOKEN_SENTINEL','--'])

    def test_server_backup_command_path(self):
        self.run_cli(command=('server','backup'),arguments=['--','/backup/path'])
        self.assertEqual(self.records(self.calls)[0][2:7],['server','backup','--token','TOKEN_SENTINEL','--'])

    def test_grouped_stardog_commands_place_auth_after_subcommand(self):
        for command in [('data','add'),('query','execute'),('namespace','list'),('tx','begin')]:
            self.run_cli(tool='stardog',command=command,arguments=['--','db1'])
            self.assertEqual(self.records(self.calls)[-1][2:7],[*command,'--token','TOKEN_SENTINEL','--'])

    def test_provider_response_size_is_bounded_before_json_parsing(self):
        self.provider.write_text('#!'+sys.executable+'\nimport sys\nsys.stdout.write("X"*1100000)\n')
        with self.assertRaises(AuthError):self.run_cli()
        self.assertFalse(self.calls.exists())

    def test_provider_receives_opaque_provider_specific_settings(self):
        self.run_cli()
        self.assertEqual(self.records(self.requests),[{'version':1,'settings':self.config['provider']['settings']}])

    def test_cache_and_refresh_between_calls(self):
        wall=[1000.0]; mono=[50.0]
        self.response.write_text(json.dumps({'version':1,'access_token':'first','expires_at':1100}))
        runner=Runner(self.config,clock=lambda:wall[0],monotonic=lambda:mono[0])
        self.run_cli(runner); self.run_cli(runner)
        self.assertEqual(len(self.records(self.requests)),1)
        wall[0]=1041;mono[0]=91
        self.response.write_text(json.dumps({'version':1,'access_token':'second','expires_at':1200}))
        self.run_cli(runner)
        self.assertEqual(len(self.records(self.requests)),2)
        self.assertEqual(self.records(self.calls)[-1][-1],'second')

    def test_backwards_wall_clock_does_not_extend_cached_lifetime(self):
        wall=[1000.0];mono=[0.0]
        self.response.write_text(json.dumps({'version':1,'access_token':'first','expires_at':1100}))
        runner=Runner(self.config,clock=lambda:wall[0],monotonic=lambda:mono[0]);self.run_cli(runner)
        wall[0]=900;mono[0]=41
        self.run_cli(runner)
        self.assertEqual(len(self.records(self.requests)),2)

    def test_failed_renewal_does_not_use_previous_token_or_run_cli(self):
        wall=[1000.0];mono=[0.0]
        self.response.write_text(json.dumps({'version':1,'access_token':'first','expires_at':1100}))
        runner=Runner(self.config,clock=lambda:wall[0],monotonic=lambda:mono[0]);self.run_cli(runner)
        mono[0]=41;wall[0]=1041;self.response.write_text('{bad secret TOKEN_SENTINEL')
        with self.assertRaisesRegex(AuthError,'Token acquisition failed') as caught:self.run_cli(runner)
        self.assertNotIn('TOKEN_SENTINEL',str(caught.exception));self.assertIsNone(runner.token)
        self.assertEqual(len(self.records(self.calls)),1)

    def test_bad_token_responses_fail_closed(self):
        for value in ({}, [], {'version':2,'access_token':'secret','expires_at':1e10},
                      {'version':1,'access_token':'','expires_at':1e10},
                      {'version':1,'access_token':'line\nbreak','expires_at':1e10},
                      {'version':1,'access_token':'secret','expires_at':True},
                      {'version':1,'access_token':'secret','expires_at':float('nan')},
                      {'version':1,'access_token':'secret','expires_at':time.time()-1},
                      {'version':1,'access_token':'secret','expires_at':time.time()+5}):
            with self.subTest(value=value):
                self.response.write_text(json.dumps(value))
                with self.assertRaises(AuthError):self.run_cli()
        self.assertFalse(self.calls.exists())

    def test_provider_error_output_is_discarded_and_retries_are_bounded(self):
        self.provider.write_text('#!'+sys.executable+'\nimport sys\nfrom pathlib import Path\np=Path(__file__).parent/"attempts"\np.open("a").write("called\\n")\nprint("CREDENTIAL_SENTINEL",file=sys.stderr)\nsys.exit(1)\n')
        self.config['provider']['attempts']=3
        with self.assertRaisesRegex(AuthError,'Token acquisition failed') as caught:self.run_cli()
        self.assertNotIn('CREDENTIAL_SENTINEL',str(caught.exception))
        self.assertEqual(len((self.work/'attempts').read_text().splitlines()),3)
        self.assertFalse(self.calls.exists())

    def test_provider_timeout_is_bounded(self):
        self.provider.write_text('#!'+sys.executable+'\nimport time\ntime.sleep(10)\n')
        self.config['provider']['timeout_seconds']=0.1
        started=time.monotonic()
        with self.assertRaises(AuthError):self.run_cli()
        self.assertLess(time.monotonic()-started,3)
        self.assertFalse(self.calls.exists())

    def test_downstream_failure_and_permission_denial_are_not_retried(self):
        for status in (1,13,23):
            (self.work/'status').write_text(str(status))
            self.assertEqual(self.run_cli()[0],status)
        self.assertEqual(len(self.records(self.calls)),3)

    def test_signal_exit_is_preserved_as_shell_status(self):
        self.cli.write_text('#!'+sys.executable+'\nimport os,signal\nos.kill(os.getpid(),signal.SIGTERM)\n')
        self.assertEqual(self.run_cli()[0],143)

    def test_command_timeout_never_replays_a_mutation(self):
        self.cli.write_text('#!'+sys.executable+'\nfrom pathlib import Path\nimport time\n(Path(__file__).parent/"called").open("a").write("once\\n")\ntime.sleep(10)\n')
        self.config['command_timeout_seconds']=1
        with self.assertRaisesRegex(AuthError,'not retried'):self.run_cli(command=('db','backup'))
        self.assertEqual((self.work/'called').read_text(),'once\n')

    def password_config(self):
        config=copy.deepcopy(self.config);config['mode']='password';del config['provider']
        username=self.work/'username';username.write_text('backup user\n')
        password=self.work/'password';password.write_text('PASSWORD space * $(touch NEVER)\n')
        config['password']={'username':{'file':str(username)},'password':{'file':str(password)}}
        return config,password

    def test_password_mode_reads_secret_files_and_preserves_literal_arguments(self):
        config,password=self.password_config();runner=Runner(config)
        code,out,err=self.run_cli(runner)
        self.assertEqual(code,0)
        self.assertEqual(self.records(self.calls)[0][-4:],['-u','backup user','-p','PASSWORD space * $(touch NEVER)'])
        self.assertNotIn(b'PASSWORD',out+err);self.assertFalse(self.requests.exists())
        password.write_text('rotated\n');self.run_cli(runner)
        self.assertEqual(self.records(self.calls)[-1][-1],'rotated')

    def test_password_file_only_strips_one_line_terminator(self):
        config,password=self.password_config();runner=Runner(config)
        for stored,expected in [(b'secret\r\n','secret'),(b'secret\r','secret\r'),(b'secret \n','secret '),(b'secret\n\n','secret\n')]:
            with self.subTest(stored=stored):
                password.write_bytes(stored);self.run_cli(runner)
                self.assertEqual(self.records(self.calls)[-1][-1],expected)

    def test_password_environment_references_are_explicit(self):
        config,_=self.password_config();config['password']={'username':{'env':'TEST_AUTH_USER'},'password':{'env':'TEST_AUTH_PASSWORD'}}
        with patch.dict(os.environ,{'TEST_AUTH_USER':'user','TEST_AUTH_PASSWORD':'pass'}):self.run_cli(Runner(config))
        self.assertEqual(self.records(self.calls)[0][-4:],['-u','user','-p','pass'])

    def test_missing_password_fails_without_any_cli_fallback(self):
        config,password=self.password_config();password.unlink()
        with self.assertRaises(AuthError):self.run_cli(Runner(config))
        self.assertFalse(self.calls.exists())

    def test_conflicting_auth_modes_and_malformed_configuration_rejected(self):
        for changes in ({'mode':'automatic'}, {'password':{}}, {'mode':'password'}, {'version':True},
                        {'provider':{'command':'shell command','settings':{}}},
                        {'provider':{'command':['relative-provider'],'settings':{}}},
                        {'provider':{'command':[str(self.provider)],'settings':{},'attempts':4}},
                        {'provider':{'command':[str(self.provider)],'settings':{},'timeout_seconds':0}},
                        {'command_timeout_seconds':float('inf')}):
            with self.subTest(changes=changes):
                config=copy.deepcopy(self.config);config.update(changes)
                with self.assertRaises(AuthError):Runner(config)

    def test_credential_literals_and_ambiguous_references_rejected(self):
        config,_=self.password_config()
        for ref in ('literal password',{'file':'relative'},{'file':'/file','env':'PASSWORD'},{}):
            config['password']['password']=ref
            with self.assertRaises(AuthError):Runner(config)

    def test_command_boundary_and_auth_overrides_rejected_before_token_acquisition(self):
        for arguments in (['--token','other'],['--username=user'],['-psecret'],['--ask-password'],['--krb5'],['--server','http://other']):
            with self.subTest(arguments=arguments):
                with self.assertRaises(AuthError):self.run_cli(arguments=arguments)
        for command in (('db',),('db','backup','--'),('db;touch','backup')):
            with self.assertRaises(AuthError):self.run_cli(command=command)
        self.assertFalse(self.requests.exists())

    def test_auth_looking_positional_after_separator_remains_literal(self):
        self.run_cli(arguments=['--','--token'])
        self.assertEqual(self.records(self.calls)[0][-2:],['--','--token'])

    def test_server_url_rejects_credentials_controls_and_non_http_schemes(self):
        runner=Runner(self.config)
        for server in ('https://user:password@host','file:///tmp','https://host?token=secret','https://host/\n',None):
            with self.subTest(server=server):
                with self.assertRaises(AuthError):runner.run('stardog-admin',('db','list'),server=server)
        self.assertFalse(self.requests.exists())

    def test_redactor_preserves_nonsecret_bytes_across_every_chunk_boundary(self):
        data=b'prefix TOKEN_SENTINEL middle PASSWORD tail'
        for split in range(len(data)+1):
            redactor=Redactor(['TOKEN_SENTINEL','PASSWORD'])
            actual=redactor.feed(data[:split])+redactor.feed(data[split:])+redactor.feed(b'',final=True)
            self.assertEqual(actual,b'prefix [REDACTED] middle [REDACTED] tail')

    def test_redactor_overlapping_values_and_byte_by_byte_reads(self):
        redactor=Redactor(['abc','abcdef','def'])
        data=b'--abcdef--'
        actual=b''.join(redactor.feed(bytes([c])) for c in data)+redactor.feed(b'',final=True)
        self.assertEqual(actual,b'--[REDACTED]--')

    def test_zipapp_is_deterministic_and_runs_real_cli_entrypoint(self):
        outputs=[self.work/'one.pyz',self.work/'two.pyz']
        for output in outputs:subprocess.run([sys.executable,str(ROOT/'build.py'),str(output)],check=True)
        self.assertEqual(hashlib.sha256(outputs[0].read_bytes()).digest(),hashlib.sha256(outputs[1].read_bytes()).digest())
        config=self.work/'config.json';config.write_text(json.dumps(self.config))
        result=subprocess.run([sys.executable,str(outputs[0]),'--config',str(config),'--tool','stardog-admin','--server','https://host','--command','db','backup','--','--to','url','--','db1'],capture_output=True)
        self.assertEqual(result.returncode,0,result.stderr)
        self.assertEqual(self.records(self.calls)[0][-4:],['--to','url','--','db1'])
        self.assertNotIn(b'TOKEN_SENTINEL',result.stdout+result.stderr)

    def test_cli_configuration_errors_do_not_echo_input_secrets(self):
        config=self.work/'bad.json';config.write_text('{CREDENTIAL_SENTINEL')
        result=subprocess.run([sys.executable,'-m','stardog_auth','--config',str(config),'--tool','stardog-admin','--server','https://host','--command','db','list'],cwd=ROOT,capture_output=True)
        self.assertEqual(result.returncode,125)
        self.assertNotIn(b'CREDENTIAL_SENTINEL',result.stdout+result.stderr)
        self.assertNotIn(b'Traceback',result.stderr)


if __name__=='__main__':unittest.main()

import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

IMAGE_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(IMAGE_ROOT))
spec = importlib.util.spec_from_file_location('resolve_inputs', IMAGE_ROOT/'resolve_inputs.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class BuildInputTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name)/'pins.json'
        self.original = json.loads((IMAGE_ROOT/'build-inputs.json').read_text())
        self.path.write_text(json.dumps(self.original))

    def test_pr_build_resolves_all_pinned_inputs_without_manual_arguments(self):
        values = module.resolve(self.path)
        for key in module.FIELDS:self.assertEqual(values[key], self.original[key])
        self.assertEqual(values['artifact_name'], 'stardog-cli-client-0.1.0-dev-cli12.2.3-amd64-validation')

    def test_empty_workflow_overrides_preserve_the_pins(self):
        self.assertEqual(module.resolve(self.path, {key:'' for key in module.FIELDS}), module.resolve(self.path))

    def test_manual_overrides_are_validated_and_change_artifact_identity(self):
        value = module.resolve(self.path, {'cli_version':'12.2.4','image_version':'0.1.1'})
        self.assertEqual(value['artifact_name'], 'stardog-cli-client-0.1.1-cli12.2.4-amd64-validation')

    def test_invalid_or_missing_pins_fail_closed(self):
        for changed in ({'cli_sha256':'wrong'}, {'cli_url':'https://user:secret@downloads.stardog.com/archive.zip'},
                        {'cli_url':'http://downloads.stardog.com/archive.zip'},
                        {'cli_url':'https://other.example/archive.zip'},
                        {'python_image':'python:latest'}, {'java_image':'temurin:21'},
                        {'image_version':'latest'}, {'cli_version':'12.2.3\nINJECT=value'}):
            with self.subTest(changed=changed):
                with self.assertRaises(ValueError):module.resolve(self.path, changed)
        self.path.write_text('{}')
        with self.assertRaises(ValueError):module.resolve(self.path)

    def test_unknown_or_nonstring_inputs_are_rejected(self):
        with self.assertRaises(ValueError):module.resolve(self.path, {'unknown':'value'})
        self.original['cli_version'] = 12
        self.path.write_text(json.dumps(self.original))
        with self.assertRaises(ValueError):module.resolve(self.path)

    def test_output_file_contains_only_validated_single_line_values(self):
        import os
        output=Path(self.tmp.name)/'outputs'
        env={key:value for key,value in os.environ.items() if not key.startswith('INPUT_')}
        env['GITHUB_OUTPUT']=str(output)
        subprocess.run([sys.executable,str(IMAGE_ROOT/'resolve_inputs.py'),'--pins',str(self.path)],env=env,check=True,capture_output=True)
        parsed=dict(line.split('=',1) for line in output.read_text().splitlines())
        self.assertEqual(parsed,module.resolve(self.path))

    def test_invalid_override_does_not_emit_output_or_credential_text(self):
        import os
        output=Path(self.tmp.name)/'outputs'
        env=dict(os.environ,GITHUB_OUTPUT=str(output),INPUT_CLI_URL='https://secret-sentinel@example/archive.zip')
        result=subprocess.run([sys.executable,str(IMAGE_ROOT/'resolve_inputs.py'),'--pins',str(self.path)],env=env,capture_output=True,text=True)
        self.assertNotEqual(result.returncode,0)
        self.assertFalse(output.exists())
        self.assertNotIn('secret-sentinel',result.stdout+result.stderr)


if __name__=='__main__':unittest.main()

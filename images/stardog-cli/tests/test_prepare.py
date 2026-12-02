import hashlib
import importlib.util
import json
from pathlib import Path
import stat
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('prepare', ROOT/'images/stardog-cli/prepare.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
PIN = 'python:3.11@sha256:'+'a'*64
JAVA = 'temurin:21@sha256:'+'b'*64


class ArchiveTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup)
        self.work=Path(self.tmp.name); self.archive=self.work/'cli.zip'; self.output=self.work/'context'

    def archive_with(self, extra=(), root='stardog-cli-12.2.3/'):
        with zipfile.ZipFile(self.archive,'w') as archive:
            for name,data,mode in [(root+'bin/stardog',b'#!/bin/sh\n',0o100755),
                                   (root+'bin/stardog-admin',b'#!/bin/sh\n',0o100755),
                                   (root+'client/example.jar',b'jar',0o100644), *extra]:
                entry=zipfile.ZipInfo(name);entry.external_attr=mode<<16
                archive.writestr(entry,data)
        return hashlib.sha256(self.archive.read_bytes()).hexdigest()

    def prepare(self, digest=None, **kwargs):
        values=dict(archive=self.archive,expected_sha256=digest or self.archive_with(),
                    cli_version='12.2.3',image_version='0.1.0',runtime_image=PIN,java_image=JAVA,
                    output=self.output,repo=ROOT)
        values.update(kwargs)
        return module.prepare(**values)

    def test_valid_zip_is_prepared_with_metadata_and_executable_scripts(self):
        metadata=self.prepare()
        self.assertEqual(metadata['providers'],[])
        self.assertEqual(metadata['supported_operations'],'remote-cli')
        self.assertTrue((self.output/'cli/bin/stardog').stat().st_mode & stat.S_IXUSR)
        self.assertEqual(json.loads((self.output/'build-info.json').read_text()),metadata)
        self.assertTrue((self.output/'smoke.py').exists())
        self.assertTrue((self.output/'stardog_auth/runner.py').exists())

    def test_checksum_mismatch_creates_no_context(self):
        self.archive_with()
        with self.assertRaises(module.InvalidInput):self.prepare(digest='0'*64)
        self.assertFalse(self.output.exists())

    def test_unsafe_paths_are_rejected_before_extraction(self):
        for path in ('../outside','/absolute','root/../../outside','root\\outside'):
            with self.subTest(path=path):
                digest=self.archive_with([(path,b'x',0o100644)])
                with self.assertRaises(module.InvalidInput):self.prepare(digest)
                self.assertFalse(self.output.exists())

    def test_symlinks_and_special_files_are_rejected(self):
        for mode in (stat.S_IFLNK|0o777,stat.S_IFIFO|0o600,stat.S_IFREG|0o4755):
            digest=self.archive_with([('stardog-cli-12.2.3/link',b'/outside',mode)])
            with self.assertRaises(module.InvalidInput):self.prepare(digest)
            self.assertFalse(self.output.exists())

    def test_full_server_archives_and_license_keys_are_rejected(self):
        for path in ('server/server.jar','data/db','lib/libStarrocks.so','stardog-license-key.bin'):
            digest=self.archive_with([('stardog-cli-12.2.3/'+path,b'private',0o100644)])
            with self.assertRaises(module.InvalidInput):self.prepare(digest)
            self.assertFalse(self.output.exists())

    def test_executable_permissions_are_required(self):
        with zipfile.ZipFile(self.archive,'w') as archive:
            for path in ('bin/stardog','bin/stardog-admin'):
                archive.writestr(path,'script')
        digest=hashlib.sha256(self.archive.read_bytes()).hexdigest()
        with self.assertRaises(module.InvalidInput):self.prepare(digest)
        self.assertFalse(self.output.exists())

    def test_ambiguous_installations_are_rejected(self):
        digest=self.archive_with([('other/bin/stardog',b'x',0o100755),('other/bin/stardog-admin',b'x',0o100755)])
        with self.assertRaises(module.InvalidInput):self.prepare(digest)
        self.assertFalse(self.output.exists())

    def test_mutable_runtime_refs_and_latest_versions_are_rejected(self):
        for values in ({'runtime_image':'python:latest'},{'java_image':'java:21'},
                       {'cli_version':'latest'},{'image_version':'1.0;bad'}):
            with self.subTest(values=values):
                with self.assertRaises(module.InvalidInput):self.prepare(**values)
                self.assertFalse(self.output.exists())

    def test_image_names_identify_cli_image_release_and_architecture(self):
        first=module.image_reference('12.2.3','0.1.0','amd64')
        self.assertEqual(first,'stardog-cli-auth:0.1.0-cli12.2.3-amd64')
        self.assertNotEqual(first,module.image_reference('12.2.4','0.1.0','amd64'))
        self.assertNotEqual(first,module.image_reference('12.2.3','0.1.1','amd64'))
        self.assertNotEqual(first,module.image_reference('12.2.3','0.1.0','arm64'))

    def test_docker_incompatible_versions_are_rejected_before_build(self):
        for cli,image,arch in [('12.2.3+build','0.1.0','amd64'),
                               ('12.2.3','0.1.0','s390x'),
                               ('12.2.3','0.1.0-'+'a'*130,'amd64')]:
            with self.subTest(cli=cli,image=image,arch=arch):
                with self.assertRaises(module.InvalidInput):module.image_reference(cli,image,arch)

    def test_existing_output_is_never_overwritten(self):
        self.output.mkdir();(self.output/'keep').write_text('original')
        with self.assertRaises(module.InvalidInput):self.prepare()
        self.assertEqual((self.output/'keep').read_text(),'original')


if __name__=='__main__':unittest.main()

from contextlib import redirect_stdout
import io
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from zipfile import ZipFile

from verify_android_release import compiled_aot, verify


class NativeAssetTests(unittest.TestCase):
    def test_stale_or_missing_bridge_rejected_even_with_current_dart(self):
        for suffix, prefix, abi in [
            ('apk', 'lib', 'armeabi-v7a'),
            ('aab', 'base/lib', 'arm64-v8a'),
        ]:
            with self.subTest(suffix=suffix), TemporaryDirectory() as tmp:
                root = Path(tmp)
                archive = root / f'app.{suffix}'
                dart = compiled_aot(root, 'directRelease', abi)
                bridge = (root / 'build/app/intermediates/flutter/directRelease'
                          / 'native_assets/jniLibs/lib' / abi / 'libjellume_dovi.so')
                for path, data in [(dart, b'dart'), (bridge, b'new')]:
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(data)

                def check(version):
                    with ZipFile(archive, 'w') as package:
                        package.writestr(f'{prefix}/{abi}/libapp.so', b'dart')
                        if version:
                            package.writestr(f'{prefix}/{abi}/{bridge.name}', version)
                    with patch('verify_android_release.elf_build_id', bytes.hex), \
                            redirect_stdout(io.StringIO()):
                        verify(archive, dart, abi)

                with self.assertRaises(KeyError):
                    check(None)
                with self.assertRaisesRegex(ValueError, 'compiled libdovi'):
                    check(b'old')
                check(b'new')

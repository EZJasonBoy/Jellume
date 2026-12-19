#!/usr/bin/env python3
"""Reject an APK or AAB containing a stale Dart AOT image or libdovi bridge."""
import argparse
import hashlib
from pathlib import Path
import struct
from zipfile import ZipFile


def elf_build_id(data):
    """Read GNU build-id notes; stripping debug sections preserves this ID."""
    if data[:4] != b'\x7fELF' or data[5:6] != b'\x01':
        raise ValueError('Expected a little-endian ELF library')
    if data[4] == 1:
        section_offset = struct.unpack_from('<I', data, 32)[0]
        entry_size, count = struct.unpack_from('<HH', data, 46)
        note_range_format, note_range_offset = '<II', 16
    elif data[4] == 2:
        section_offset = struct.unpack_from('<Q', data, 40)[0]
        entry_size, count = struct.unpack_from('<HH', data, 58)
        note_range_format, note_range_offset = '<QQ', 24
    else:
        raise ValueError('Unknown ELF class')
    for index in range(count):
        section = section_offset + index * entry_size
        if struct.unpack_from('<I', data, section + 4)[0] != 7:
            continue
        offset, size = struct.unpack_from(
            note_range_format, data, section + note_range_offset,
        )
        end = offset + size
        while offset + 12 <= end:
            name_size, value_size, kind = struct.unpack_from('<III', data, offset)
            offset += 12
            name = data[offset:offset + name_size].rstrip(b'\0')
            offset += (name_size + 3) & ~3
            value = data[offset:offset + value_size]
            offset += (value_size + 3) & ~3
            if offset > end:
                raise ValueError('Truncated ELF note')
            if name == b'GNU' and kind == 3 and value:
                return value.hex()
    raise ValueError('ELF library has no GNU build ID')


def compiled_aot(root, variant, abi='arm64-v8a'):
    # Compare to flutter assemble's output, before Gradle copies and strips it.
    return root / 'build/app/intermediates/flutter' / variant / abi / 'app.so'


def verify(archive, compiled, abi='arm64-v8a'):
    is_bundle = archive.suffix.lower() == '.aab'
    kind = 'AAB' if is_bundle else 'APK'
    lib_prefix = 'base/lib' if is_bundle else 'lib'
    native = compiled.parents[1] / 'native_assets/jniLibs/lib' / abi / 'libjellume_dovi.so'
    with ZipFile(archive) as package:
        for name, label, source in [
            ('libapp.so', 'Dart AOT', compiled),
            (native.name, 'libdovi', native),
        ]:
            current_id = elf_build_id(source.read_bytes())
            packaged = package.read(f'{lib_prefix}/{abi}/{name}')
            packaged_id = elf_build_id(packaged)
            if packaged_id != current_id:
                raise ValueError(
                    f'STALE {kind}: compiled {label} build ID {current_id}, '
                    f'packaged {packaged_id}. Do not distribute this archive.'
                )
            print(f'{label} build ID matches: {current_id}')
            print(f'Packaged {name} SHA-256: {hashlib.sha256(packaged).hexdigest()}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--flavor', choices=['direct', 'play'], default='direct')
    parser.add_argument('--abi', choices=['arm64-v8a', 'armeabi-v7a'], default='arm64-v8a')
    archive = parser.add_mutually_exclusive_group()
    archive.add_argument('--apk', type=Path)
    archive.add_argument('--aab', type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    path = args.aab or args.apk or root / f'build/app/outputs/flutter-apk/app-{args.flavor}-release.apk'
    compiled = compiled_aot(root, f'{args.flavor}Release', args.abi)
    try:
        verify(path, compiled, args.abi)
    except (ValueError, OSError, KeyError, struct.error) as error:
        parser.exit(1, f'{error}\n')


if __name__ == '__main__':
    main()

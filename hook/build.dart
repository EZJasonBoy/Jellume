import 'dart:convert';
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    final code = input.config.code;
    final android = code.targetOS == OS.android;
    // Host builds exercise the real library in flutter test. Apple mobile
    // playback does not use the Android TV relay conversion.
    if (!android && code.targetOS != OS.current) return;

    final source = input.packageRoot.resolve('native/dovi/');
    final targetDir = input.outputDirectory.resolve('cargo/');
    final library = code.targetOS.dylibFileName('jellume_dovi');
    // Stripping symbols leaves the source locations used by Rust panics.
    // Remap those paths for dependencies as well as the final library.
    final env = Platform.environment;
    final cache = env['CARGO_HOME'] ?? env['HOME'] ?? env['USERPROFILE'];
    final command = [
      'run',
      'stable',
      'cargo',
      'rustc',
      '--locked',
      '--release',
      '--target-dir',
      targetDir.toFilePath(),
      if (cache != null && cache.isNotEmpty) ...[
        '--config',
        'build.rustflags=${jsonEncode(['--remap-path-prefix=$cache=/build'])}',
      ],
    ];
    var directory = targetDir;
    if (android) {
      final target = switch (code.targetArchitecture) {
        Architecture.arm => 'armv7-linux-androideabi',
        Architecture.arm64 => 'aarch64-linux-android',
        Architecture.x64 => 'x86_64-linux-android',
        _ => throw UnsupportedError(
          'Unsupported Android ABI: ${code.targetArchitecture}',
        ),
      };
      final clang = target.replaceFirst('armv7-', 'armv7a-');
      final linker = code.cCompiler!.compiler.resolve(
        '$clang${code.android.targetNdkApi}-clang${Platform.isWindows ? ".cmd" : ""}',
      );
      command.addAll([
        '--target',
        target,
        '--',
        '-C',
        'linker=${linker.toFilePath()}',
        '-C',
        'link-arg=-Wl,--build-id=sha1',
        '-C',
        'link-arg=-Wl,-z,max-page-size=16384',
        '-C',
        'link-arg=-Wl,-soname=$library',
      ]);
      directory = targetDir.resolve('$target/');
    }
    final result = await Process.run(
      'rustup',
      command,
      workingDirectory: source.toFilePath(),
    );
    if (result.exitCode != 0) {
      throw StateError('Failed to build libdovi\n${result.stderr}');
    }
    for (final path in ['Cargo.toml', 'Cargo.lock', 'src/lib.rs']) {
      output.dependencies.add(source.resolve(path));
    }
    output.assets.code.add(
      CodeAsset(
        package: input.packageName,
        name: 'player/dolby_vision_rpu.dart',
        file: directory.resolve('release/$library'),
        linkMode: DynamicLoadingBundled(),
      ),
    );
  });
}

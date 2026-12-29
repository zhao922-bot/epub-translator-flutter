// Build the optional native cache accelerator before the Flutter build.
// No global Cargo configuration, Rust installation or SDK changes.
import 'dart:io';

import 'package:path/path.dart' as path;

const _ndkVersion = '28.2.13676358'; // Flutter 3.44, Android API 24+
const _android = [
  ('arm64-v8a', 'aarch64-linux-android', 'aarch64-linux-android'),
  ('armeabi-v7a', 'armv7-linux-androideabi', 'armv7a-linux-androideabi'),
  ('x86_64', 'x86_64-linux-android', 'x86_64-linux-android'),
];

final _root = Directory.fromUri(Platform.script.resolve('../')).path;
final _build = path.join(_root, 'build', 'folio_native');
final _targetDir = path.join(_build, 'cargo');

Future<void> main(List<String> args) async {
  if (args.length != 1 || !const ['windows', 'android'].contains(args.single)) {
    stderr.writeln('Usage: dart tool/build_native.dart windows|android');
    exitCode = 64;
    return;
  }
  if (args.single == 'windows') {
    if (!Platform.isWindows) {
      throw UnsupportedError('Windows x64 requires MSVC on Windows');
    }
    await _buildTarget(
      'x86_64-pc-windows-msvc',
      'folio_cache.dll',
      path.join(_build, 'windows'),
    );
    return;
  }

  final clang = _androidClang();
  for (final (abi, target, triple) in _android) {
    final key = 'CARGO_TARGET_${target.toUpperCase().replaceAll('-', '_')}';
    await _buildTarget(
      target,
      'libfolio_cache.so',
      path.join(_build, 'android', abi),
      {
        '${key}_LINKER': clang,
        '${key}_RUSTFLAGS':
            '-C link-arg=--target=${triple}24 -C link-arg=-Wl,-z,max-page-size=16384',
      },
    );
  }
}

String _androidClang() {
  final env = Platform.environment;
  final sdk = env['ANDROID_HOME'] ?? env['ANDROID_SDK_ROOT'];
  final pinned = sdk == null ? null : path.join(sdk, 'ndk', _ndkVersion);
  final ndk = pinned != null && Directory(pinned).existsSync()
      ? pinned
      : env['ANDROID_NDK_HOME'] ?? env['ANDROID_NDK_ROOT'];
  if (ndk == null) {
    throw StateError(
      'Install ndk;$_ndkVersion under ANDROID_HOME or set ANDROID_NDK_HOME.',
    );
  }
  final host = switch (Platform.operatingSystem) {
    'windows' => 'windows-x86_64',
    'linux' => 'linux-x86_64',
    'macos' => 'darwin-x86_64',
    _ => throw UnsupportedError('Unsupported NDK host'),
  };
  final clang = path.join(
    ndk,
    'toolchains',
    'llvm',
    'prebuilt',
    host,
    'bin',
    Platform.isWindows ? 'clang.exe' : 'clang',
  );
  if (!File(clang).existsSync()) {
    throw StateError('Android NDK compiler missing at $clang');
  }
  return clang;
}

Future<void> _buildTarget(
  String target,
  String file,
  String dest, [
  Map<String, String> env = const {},
]) async {
  final cargo = await Process.start(
    'cargo',
    [
      'build',
      '--release',
      '--locked',
      '--target',
      target,
      '--target-dir',
      _targetDir,
    ],
    workingDirectory: path.join(_root, 'native', 'folio_cache'),
    environment: env,
    mode: ProcessStartMode.inheritStdio,
  );
  if (await cargo.exitCode != 0) {
    throw StateError('Native build failed for $target');
  }
  await Directory(dest).create(recursive: true);
  final result = await File(
    path.join(_targetDir, target, 'release', file),
  ).copy(path.join(dest, file));
  stdout.writeln('${result.path} (${await result.length()} bytes)');
}

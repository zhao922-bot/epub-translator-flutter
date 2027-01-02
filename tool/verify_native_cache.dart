// Compile next to the bundled DLL. Never accesses settings, books or network.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:epub_translator_flutter/shared/io/cache_key_prefix.dart';
import 'package:epub_translator_flutter/shared/io/file_fingerprint.dart';
import 'package:epub_translator_flutter/shared/io/native_sha256.dart';

Future<void> main(List<String> arguments) async {
  final native = !arguments.contains('--dart-only');
  final count = await Isolate.run(() => _checkKeys(native));
  stdout.writeln('Verified $count cache keys (native = $native).');
  await _checkFiles(native);
}

Future<void> _checkFiles(bool native) async {
  final scratch = await Directory.systemTemp.createTemp('folio-hash-');
  final file = File('${scratch.path}/sample');
  try {
    for (final n in [
      0,
      1,
      63,
      64,
      65,
      262143,
      262144,
      262145,
      1048576,
      2097181,
    ]) {
      final data = List.generate(n, (i) => (i * 113 + (i ~/ 8191)) & 255);
      await file.writeAsBytes(data);
      final expected = sha256.convert(data).toString();
      for (final sync in [true, false]) {
        final reader = FileFingerprint(
          length: n,
          checkSize: (_) {},
          accelerator: RustFileHash.open,
        );
        final handle = await file.open();
        try {
          final result = sync
              ? reader.readSync(handle)
              : await reader.read(handle, checkCancelled: () {});
          if (result.usedNative != native ||
              result.digest != expected ||
              result.bytesRead != n) {
            throw StateError(
              'Invalid file hash for $n bytes (synchronous = $sync)',
            );
          }
        } finally {
          await handle.close();
        }
      }
    }
    stdout.writeln('Verified 20 streamed file digests (native = $native).');
  } finally {
    if (await file.exists()) await file.delete();
    await scratch.delete();
  }
}

int _checkKeys(bool native) {
  final random = Random(791);
  var checked = 0;
  void compare(CacheKeyPrefix state, String head, String text) {
    final expected = sha256.convert(utf8.encode(head + text)).toString();
    if (state.digest(text) != expected) {
      throw StateError('Key $checked changed');
    }
    checked++;
  }

  for (final n in [511, 512, 513, 1023, 4096, 16384]) {
    final head = '${'x' * (n - 1)}|';
    final state = CacheKeyPrefix(head);
    if (state.isAccelerated != (native && n >= 512)) {
      throw StateError('Unexpected backend for $n bytes');
    }
    for (var i = 0; i < 256; i++) {
      compare(state, head, 'y' * i);
    }
    if (state.isAccelerated != (native && n >= 512)) {
      throw StateError('Unexpected fallback');
    }
  }
  for (var i = 0; i < 128; i++) {
    final head = '模型|$i|${'Mélanie => 梅拉妮\n' * 80}|';
    final state = CacheKeyPrefix(head);
    if (state.isAccelerated != native) throw StateError('Unavailable backend');
    for (var j = 0; j < 8; j++) {
      final chars = List.generate(
        random.nextInt(500),
        (_) => random.nextInt(65536),
      );
      compare(state, head, '章📖|$j|${String.fromCharCodes(chars)}');
    }
  }
  const growingHead = 'configuration/配置/|';
  final longHead = growingHead * 100;
  final growing = CacheKeyPrefix(longHead);
  for (final n in [0, 1, 512, 513, 0, 1024, 1025, 32769, 31, 1 << 20, 1, 0]) {
    compare(growing, longHead, 'z' * n);
  }
  if (growing.isAccelerated != native) {
    throw StateError('Buffer resize fallback');
  }
  final head = 'a' * (1 << 20);
  final state = CacheKeyPrefix(head);
  if (state.isAccelerated != native) throw StateError('Boundary not supported');
  compare(state, head, 'b' * ((1 << 20) + 1));
  compare(state, head, 'small after large');
  final large = CacheKeyPrefix('$head|');
  if (large.isAccelerated) throw StateError('Oversized native prefix');
  compare(large, '$head|', 'fallback');
  return checked;
}

import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'native_sha256.dart';

/// SHA-256 of the original UTF-8 cache key, with a reusable settings prefix.
/// No key schema change. Every native failure uses the same Dart calculation.
final class CacheKeyPrefix {
  CacheKeyPrefix(this._prefix, {DynamicLibrary? library}) {
    // Block keys always split on '|'. Keep a possible surrogate pair intact
    // if another caller splits a string at a different position.
    if (_prefix.isNotEmpty) {
      final last = _prefix.codeUnitAt(_prefix.length - 1);
      _maySplitPair = last >= 0xd800 && last <= 0xdbff;
    }
    if (_maySplitPair || _prefix.length > _limit) return;
    final bytes = _bytes;
    if (bytes.length < 512 || bytes.length > _limit) return;
    _native = NativeSha256Prefix.create(bytes, library: library);
  }

  static const _limit = NativeSha256Prefix.maxBytes;
  final String _prefix;
  late final Uint8List _bytes = utf8.encode(_prefix);
  bool _maySplitPair = false;
  NativeSha256Prefix? _native;

  bool get isAccelerated => _native != null;

  String digest(String suffix) {
    if (_maySplitPair) {
      return sha256.convert(utf8.encode(_prefix + suffix)).toString();
    }
    final tail = utf8.encode(suffix);
    final native = _native;
    if (native != null && tail.length <= _limit) {
      final result = native.digest(tail);
      if (result != null) return result;
      _native = null;
    }
    final head = _bytes;
    final data = Uint8List(head.length + tail.length)
      ..setAll(0, head)
      ..setAll(head.length, tail);
    return sha256.convert(data).toString();
  }
}

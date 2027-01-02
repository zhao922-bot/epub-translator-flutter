import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as path;

import 'file_hash.dart';

typedef _New = Pointer<Void> Function(Pointer<Uint8>, UintPtr);
typedef _Hash =
    Int32 Function(
      Pointer<Void>,
      Pointer<Uint8>,
      UintPtr,
      Pointer<Uint8>,
      UintPtr,
    );

final class _Bindings {
  _Bindings(DynamicLibrary lib)
    : create = lib
          .lookupFunction<_New, Pointer<Void> Function(Pointer<Uint8>, int)>(
            'folio_sha256_new_v1',
          ),
      hash = lib
          .lookupFunction<
            _Hash,
            int Function(
              Pointer<Void>,
              Pointer<Uint8>,
              int,
              Pointer<Uint8>,
              int,
            )
          >('folio_sha256_digest_v1'),
      update = lib
          .lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Uint8>, UintPtr),
            int Function(Pointer<Void>, Pointer<Uint8>, int)
          >('folio_sha256_update_v1'),
      free = lib
          .lookupFunction<
            Void Function(Pointer<Void>),
            void Function(Pointer<Void>)
          >('folio_sha256_free_v1'),
      release = NativeFinalizer(
        lib.lookup<NativeFinalizerFunction>('folio_sha256_free_v1'),
      );

  final Pointer<Void> Function(Pointer<Uint8>, int) create;
  final int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Uint8>, int)
  hash;
  final int Function(Pointer<Void>, Pointer<Uint8>, int) update;
  final void Function(Pointer<Void>) free;
  final NativeFinalizer release;
  static final bundled = tryLoad();

  static DynamicLibrary? _open() {
    if (Platform.isWindows) {
      // Never search the working directory for a DLL.
      final dir = path.dirname(Platform.resolvedExecutable);
      return DynamicLibrary.open(path.join(dir, 'folio_cache.dll'));
    }
    if (Platform.isAndroid) return DynamicLibrary.open('libfolio_cache.so');
    return null;
  }

  static _Bindings? tryLoad([DynamicLibrary? library]) {
    try {
      final lib = library ?? _open();
      if (lib == null) return null;
      final api = _Bindings(lib);
      return api._matchesDart() ? api : null;
    } on ArgumentError {
      // Optional library absent, wrong architecture or incompatible symbols.
    } on UnsupportedError {
      // Dart-only builds can use the same translation engine.
    }
    return null;
  }

  // Check both modes once per isolate, including partial blocks, before a
  // bundled binary can affect file identities or paid translations.
  bool _matchesDart() => using((arena) {
    const length = 139;
    const split = 65;
    final bytes = arena<Uint8>(length);
    final sample = bytes.asTypedList(length);
    for (var i = 0; i < length; i++) {
      sample[i] = i;
    }
    final expected = sha256.convert(sample);
    final out = arena<Uint8>(32);
    final handle = create(bytes, split);
    if (handle == nullptr) return false;
    arena.onReleaseAll(() => free(handle));
    bool matches(Pointer<Uint8> suffix, int n) {
      final bytes = out.asTypedList(32)..fillRange(0, 32, 0);
      return hash(handle, suffix, n, out, 32) == 1 && Digest(bytes) == expected;
    }

    return matches(bytes + split, length - split) &&
        update(handle, bytes + split, length - split) == 1 &&
        matches(bytes, 0);
  });
}

/// An immutable state retained by the current isolate for one configuration.
final class NativeSha256Prefix implements Finalizable {
  static const maxBytes = 1 << 20;
  NativeSha256Prefix._(this._api, this._handle) {
    _api.release.attach(this, _handle, externalSize: 128);
  }

  final _Bindings _api;
  final Pointer<Void> _handle;

  static NativeSha256Prefix? create(
    Uint8List bytes, {
    DynamicLibrary? library,
  }) {
    if (bytes.isEmpty || bytes.length > maxBytes) return null;
    final api = library == null
        ? _Bindings.bundled
        : _Bindings.tryLoad(library);
    if (api == null) return null;
    final input = malloc<Uint8>(bytes.length);
    try {
      input.asTypedList(bytes.length).setAll(0, bytes);
      final handle = api.create(input, bytes.length);
      if (handle == nullptr) return null;
      return NativeSha256Prefix._(api, handle);
    } finally {
      malloc.free(input);
    }
  }

  // Keep the digest and suffix in disjoint regions. This synchronous method
  // never shares its scratch space across isolates or with Rust after return.
  static final _releaseBuffer = NativeFinalizer(malloc.nativeFree);
  static const _digestBytes = 32;
  Pointer<Uint8> _buffer = nullptr;
  late Uint8List _suffix;
  late Uint8List _output;
  int _capacity = 0;

  void _reserve(int length) {
    var next = 512;
    while (next < length) {
      next *= 2;
    }
    final bytes = next + _digestBytes;
    final buffer = malloc<Uint8>(bytes);
    if (_buffer != nullptr) {
      _releaseBuffer.detach(this);
      malloc.free(_buffer);
    }
    _releaseBuffer.attach(
      this,
      buffer.cast(),
      detach: this,
      externalSize: bytes,
    );
    _buffer = buffer;
    _output = buffer.asTypedList(_digestBytes);
    _suffix = (buffer + _digestBytes).asTypedList(next);
    _capacity = next;
  }

  String? digest(Uint8List tail) {
    if (tail.length > maxBytes) return null;
    if (_buffer == nullptr || tail.length > _capacity) _reserve(tail.length);
    _suffix.setAll(0, tail);
    if (_api.hash(
          _handle,
          _buffer + _digestBytes,
          tail.length,
          _buffer,
          _digestBytes,
        ) !=
        1) {
      return null;
    }
    return Digest(_output).toString();
  }
}

/// One mutable state per file. The caller owns the file descriptor and
/// enforces size and cancellation between reads, just like Windows CNG.
final class RustFileHash implements FileHash {
  RustFileHash._(this._api, this._arena, this._handle, this._bytes)
    : _buffer = _bytes.asTypedList(FileHash.chunkBytes);

  static bool get available => _Bindings.bundled != null;

  final _Bindings _api;
  final Arena _arena;
  final Pointer<Void> _handle;
  final Pointer<Uint8> _bytes;
  final Uint8List _buffer;
  bool _closed = false;

  @override
  Uint8List get buffer {
    if (_closed) throw StateError('File hash disposed');
    return _buffer;
  }

  static RustFileHash open() {
    final api = _Bindings.bundled;
    if (api == null) throw const NativeHashFailure();
    final arena = Arena();
    try {
      final bytes = arena<Uint8>(FileHash.chunkBytes);
      final handle = api.create(bytes, 0);
      if (handle == nullptr) throw const NativeHashFailure();
      arena.onReleaseAll(() => api.free(handle));
      return RustFileHash._(api, arena, handle, bytes);
    } catch (_) {
      arena.releaseAll();
      rethrow;
    }
  }

  @override
  void add(int length) {
    RangeError.checkValueInInterval(length, 0, buffer.length);
    if (_api.update(_handle, _bytes, length) != 1) {
      throw const NativeHashFailure();
    }
  }

  @override
  String finish() {
    if (_closed) throw StateError('File hash disposed');
    // The suffix is empty. Write the result to a disjoint buffer region.
    if (_api.hash(_handle, _bytes, 0, _bytes + 32, 32) != 1) {
      throw const NativeHashFailure();
    }
    return Digest(buffer.sublist(32, 64)).toString();
  }

  @override
  void dispose() {
    if (_closed) return;
    _closed = true;
    _arena.releaseAll();
  }
}

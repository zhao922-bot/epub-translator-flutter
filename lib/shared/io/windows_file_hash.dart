part of 'file_fingerprint.dart';

/// One CNG SHA-256 operation. readInto writes directly to the native buffer.
/// The arena owns all handles and storage until the scan's finally block.
final class _WindowsFileHash implements FileHash {
  _WindowsFileHash._(this._arena, this._hash, this._bytes)
    : buffer = _bytes.asTypedList(FileFingerprint.chunkBytes);

  final Arena _arena;
  final Pointer<Void> _hash;
  final Pointer<Uint8> _bytes;
  @override
  final Uint8List buffer;

  static void _check(int status) {
    if (status < 0) throw const NativeHashFailure();
  }

  static _WindowsFileHash open() {
    if (!Platform.isWindows) throw const NativeHashFailure();
    final arena = Arena();
    try {
      final api = _Cng.instance;
      final provider = arena<Pointer<Void>>();
      final hash = arena<Pointer<Void>>();
      _check(
        api.open(
          provider,
          'SHA256'.toNativeUtf16(allocator: arena),
          nullptr,
          0,
        ),
      );
      arena.onReleaseAll(() => api.close(provider.value, 0));
      // With a null object buffer, CNG owns the hash state until DestroyHash.
      _check(api.create(provider.value, hash, nullptr, 0, nullptr, 0, 0));
      arena.onReleaseAll(() => api.destroy(hash.value));
      return _WindowsFileHash._(
        arena,
        hash.value,
        arena<Uint8>(FileFingerprint.chunkBytes),
      );
    } catch (error) {
      arena.releaseAll();
      if (error is ArgumentError || error is UnsupportedError) {
        // Dynamic library or symbol unavailable.
        throw const NativeHashFailure();
      }
      rethrow;
    }
  }

  @override
  void add(int length) {
    RangeError.checkValueInInterval(length, 0, buffer.length);
    _check(_Cng.instance.update(_hash, _bytes, length, 0));
  }

  @override
  String finish() {
    _check(_Cng.instance.finish(_hash, _bytes, 32, 0));
    return Digest(buffer.sublist(0, 32)).toString();
  }

  @override
  void dispose() => _arena.releaseAll();
}

typedef _BlockNative =
    Int32 Function(Pointer<Void>, Pointer<Uint8>, Uint32, Uint32);
typedef _BlockDart = int Function(Pointer<Void>, Pointer<Uint8>, int, int);

/// Resolve the full interface before opening a provider. Never load a DLL
/// from the EPUB directory or the application's working directory.
final class _Cng {
  static final instance = _Cng();
  static DynamicLibrary _library() {
    final root = Platform.environment['SystemRoot'];
    if (root == null || !Directory(root).isAbsolute) {
      throw const NativeHashFailure();
    }
    return DynamicLibrary.open('$root\\System32\\bcrypt.dll');
  }

  static final _dll = _library();

  final open = _dll
      .lookupFunction<
        Int32 Function(
          Pointer<Pointer<Void>>,
          Pointer<Utf16>,
          Pointer<Utf16>,
          Uint32,
        ),
        int Function(
          Pointer<Pointer<Void>>,
          Pointer<Utf16>,
          Pointer<Utf16>,
          int,
        )
      >('BCryptOpenAlgorithmProvider');
  final close = _dll
      .lookupFunction<
        Int32 Function(Pointer<Void>, Uint32),
        int Function(Pointer<Void>, int)
      >('BCryptCloseAlgorithmProvider');
  final create = _dll
      .lookupFunction<
        Int32 Function(
          Pointer<Void>,
          Pointer<Pointer<Void>>,
          Pointer<Uint8>,
          Uint32,
          Pointer<Uint8>,
          Uint32,
          Uint32,
        ),
        int Function(
          Pointer<Void>,
          Pointer<Pointer<Void>>,
          Pointer<Uint8>,
          int,
          Pointer<Uint8>,
          int,
          int,
        )
      >('BCryptCreateHash');
  final update = _dll.lookupFunction<_BlockNative, _BlockDart>(
    'BCryptHashData',
  );
  final finish = _dll.lookupFunction<_BlockNative, _BlockDart>(
    'BCryptFinishHash',
  );
  final destroy = _dll
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('BCryptDestroyHash');
}

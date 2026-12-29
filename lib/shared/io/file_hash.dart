import 'dart:typed_data';

/// A streaming digest owns the buffer into which the file is read. Only the
/// first `length` bytes are valid on each call to [add].
abstract interface class FileHash {
  static const chunkBytes = 256 * 1024;

  Uint8List get buffer;
  void add(int length);
  String finish();
  void dispose();
}

class NativeHashFailure implements Exception {
  const NativeHashFailure();
}

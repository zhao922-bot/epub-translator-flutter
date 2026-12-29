/// An output or dialog path exceeded the Windows path limit.
/// Hosts can localize this error without loading a platform channel.
class WindowsLongPathException implements Exception {
  WindowsLongPathException(this.detail);

  final String detail;

  @override
  String toString() => 'WindowsLongPathException: $detail';
}

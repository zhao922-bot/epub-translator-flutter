import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as path;
import 'package:win32/win32.dart' as win32;

import '../../../shared/platform/platform_utils.dart';
import 'edition_store.dart' show hasWindowsAlternateDataStream;

Future<void> openEditionFile(String file) async {
  if (!path.isAbsolute(file) ||
      file.contains('\x00') ||
      path.extension(file).toLowerCase() != '.epub' ||
      await FileSystemEntity.type(file, followLinks: false) !=
          FileSystemEntityType.file) {
    throw const FileSystemException('Not a regular EPUB file');
  }
  if (Platform.isAndroid) {
    await PlatformUtils.shareFile(
      sourcePath: file,
      displayName: path.basename(file),
    );
    return;
  }
  if (Platform.isWindows) {
    // Pass the path directly to the associated reader, never through cmd.exe.
    if (hasWindowsAlternateDataStream(file)) throw const FormatException();
    final code = using(
      (arena) => win32.ShellExecute(
        null,
        win32.PCWSTR('open'.toNativeUtf16(allocator: arena)),
        win32.PCWSTR(file.toNativeUtf16(allocator: arena)),
        null,
        null,
        win32.SW_SHOWNORMAL,
      ).address,
    );
    if (code <= 32) throw const FileSystemException('Could not open EPUB');
    return;
  }
  final result = await OpenFilex.open(file);
  if (result.type != ResultType.done) {
    throw const FileSystemException('Could not open EPUB');
  }
}

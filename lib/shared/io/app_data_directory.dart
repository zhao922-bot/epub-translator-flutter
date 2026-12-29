import 'dart:io';

import 'package:path/path.dart' as path;

/// Shared desktop default for the app and its standalone Dart engine.
/// The Android host resolves its private directory on the platform thread.
String desktopAppDataDirectory() {
  if (Platform.isAndroid) {
    throw StateError('Android storage requires an app-private directory.');
  }
  // Keep the legacy data directory when the display brand changes: settings,
  // encrypted credentials, job history and translation caches live here.
  final String? appData = Platform.environment['APPDATA'];
  if (appData != null && appData.isNotEmpty) {
    return path.join(appData, 'EPUB Translator');
  }

  final String? home = Platform.environment['USERPROFILE'];
  if (home != null && home.isNotEmpty) {
    return path.join(home, 'EPUB Translator');
  }

  if (Platform.isMacOS) {
    final String? macHome = Platform.environment['HOME'];
    if (macHome != null && macHome.isNotEmpty) {
      return path.join(
        macHome,
        'Library',
        'Application Support',
        'EPUB Translator',
      );
    }
  }

  if (Platform.isLinux) {
    final String? xdgDataHome = Platform.environment['XDG_DATA_HOME'];
    if (xdgDataHome != null && xdgDataHome.isNotEmpty) {
      return path.join(xdgDataHome, 'EPUB Translator');
    }
    final String? linuxHome = Platform.environment['HOME'];
    if (linuxHome != null && linuxHome.isNotEmpty) {
      return path.join(linuxHome, '.local', 'share', 'EPUB Translator');
    }
  }

  return Directory.current.path;
}

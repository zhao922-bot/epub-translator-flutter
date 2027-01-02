import 'dart:async';
import 'dart:convert';
import 'dart:io'
    show
        Directory,
        File,
        FileSystemException,
        Platform,
        Process,
        ProcessException,
        ProcessResult,
        SocketException;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

import '../io/app_data_directory.dart';
import '../io/atomic_file_writer.dart';
import '../io/windows_long_path_exception.dart';
import '../logging/app_logger.dart';
import 'windows_elevation_check.dart';

export '../io/windows_long_path_exception.dart';

/// Windows-only observations about file selection that the UI may want to
/// surface as log lines. The bridge cannot localize these itself (importing
/// AppStrings here would create an import cycle), so callers map each notice
/// to the matching AppStrings getter and append it to the user-visible logs.
enum WindowsPathNotice {
  /// A native file dialog was opened. It has no owner window and may open
  /// behind the app window.
  dialogOpened,

  /// The chosen path is close enough to MAX_PATH (260 chars) that the
  /// suffixes the app appends (`.tmp.*`, `.bak.*`, `\name.epub`) could push
  /// the final write path over the limit, while the system long-path
  /// policy (LongPathsEnabled) is off.
  longPathWithoutPolicy,

  /// The chosen path is under OneDrive; on-demand placeholder files may
  /// need to download before import can proceed.
  oneDrivePlaceholder,
}

/// Thrown when the Android KeyStore key was invalidated (the user changed
/// their lock-screen credential or biometric enrollment) and the native side
/// had to regenerate it: anything encrypted with the old key is
/// unrecoverable. Callers should tell the user to re-enter their keys
/// rather than reporting a transient read failure.
class SecretKeyRotatedException implements Exception {
  const SecretKeyRotatedException();

  @override
  String toString() =>
      'SecretKeyRotatedException: device key was rotated; '
      'stored secrets can no longer be decrypted.';
}

class NativePlatformBridge {
  const NativePlatformBridge._();

  static const MethodChannel _androidChannel = MethodChannel(
    'epub_translator_flutter/android_export',
  );

  static const MethodChannel _windowsNativeChannel = MethodChannel(
    'epub_translator/windows_native',
  );

  /// Invokes the C++ Win32 MethodChannel when running inside the Windows runner.
  /// Returns `const (handled: false, value: null)` when the channel is not
  /// registered (e.g. headless Dart unit tests) or [debugWindowsProcessStarter]
  /// is active so legacy PowerShell test seams continue working.
  static Future<({bool handled, T? value})> _tryWindowsNative<T>(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    if (debugWindowsProcessStarter != null) {
      return (handled: false, value: null);
    }
    try {
      final T? result = await _windowsNativeChannel.invokeMethod<T>(
        method,
        arguments,
      );
      return (handled: true, value: result);
    } on MissingPluginException {
      return (handled: false, value: null);
    } on PlatformException catch (error) {
      throw StateError(error.message ?? 'Windows native "$method" failed.');
    } catch (error) {
      // Headless `flutter test` units that never initialize ServicesBinding
      // throw FlutterError/AssertionError when accessing a MethodChannel.
      if (error is FlutterError || error is AssertionError) {
        return (handled: false, value: null);
      }
      rethrow;
    }
  }

  /// Timeout for Android KeyStore secret operations. The native side runs
  /// them on a single-thread executor, so a wedged keystore daemon would
  /// otherwise hang the settings page forever; the file operations already
  /// use the same 5-minute budget.
  @visibleForTesting
  static Duration androidSecretTimeout = const Duration(minutes: 5);

  /// Runs an Android KeyStore secret operation with [androidSecretTimeout].
  /// Public (not private) so tests can drive the timeout without an
  /// Android device; the production callers below use it too.
  ///
  /// A `SECRET_KEY_ROTATED` platform error (the Android KeyStore key was
  /// invalidated and regenerated) is translated into
  /// [SecretKeyRotatedException] so callers can tell the user to re-enter
  /// their keys instead of reporting a generic read failure.
  static Future<T?> invokeAndroidSecret<T>(
    String method,
    Map<String, Object?> args,
  ) async {
    try {
      return await _androidChannel
          .invokeMethod<T>(method, args)
          .timeout(androidSecretTimeout);
    } on PlatformException catch (error) {
      if (error.code == 'SECRET_KEY_ROTATED') {
        throw const SecretKeyRotatedException();
      }
      rethrow;
    }
  }

  /// Service grouping for desktop secret helpers: `secret-tool` attributes
  /// on Linux and the keychain service on macOS. Keeps the three API-key
  /// slots namespaced under one service.
  static const String _desktopSecretService = 'epub-translator';

  /// Returns paths in Windows shell order, or an empty list on cancellation.
  /// Other platforms and older Windows runners use the single-file picker.
  static Future<List<String>> pickEpubFiles() async {
    if (!kIsWeb && Platform.isWindows) {
      final nativeResult = await _tryWindowsNative<List<Object?>>(
        'pickEpubFiles',
      );
      if (nativeResult.handled) {
        final paths = nativeResult.value ?? const <Object?>[];
        return [
          for (final raw in paths.whereType<String>())
            if (raw.trim().isNotEmpty) path.normalize(raw.trim()),
        ];
      }
    }

    final selected = await pickEpubFile();
    return [if (selected != null && selected.trim().isNotEmpty) selected];
  }

  static Future<String?> pickEpubFile({
    void Function(WindowsPathNotice notice)? onWindowsNotice,
  }) async {
    if (!kIsWeb && Platform.isAndroid) {
      return _androidChannel.invokeMethod<String>('pickEpubFile');
    }

    if (!kIsWeb && Platform.isWindows) {
      final nativeResult = await _tryWindowsNative<String>('pickEpubFile');
      if (nativeResult.handled) {
        final String? raw = nativeResult.value?.trim();
        final String? selected = (raw == null || raw.isEmpty)
            ? null
            : path.normalize(raw);
        await _notifyWindowsPathObservations(selected, onWindowsNotice);
        return selected;
      }
      const String script = r'''
Add-Type -AssemblyName System.Windows.Forms
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom
$dialog = New-Object System.Windows.Forms.OpenFileDialog
$dialog.Filter = 'EPUB files (*.epub)|*.epub|All files (*.*)|*.*'
if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
  [Console]::Out.WriteLine($dialog.FileName)
}
''';
      final String? selected = await _runWindowsDialog(
        script,
        onWindowsNotice: onWindowsNotice,
      );
      await _notifyWindowsPathObservations(selected, onWindowsNotice);
      return selected;
    }

    return null;
  }

  /// Protect imports referenced by the open book, history, queue or saved
  /// draft from Android's stale-import sweep when picking another book.
  static Future<void> setProtectedImportPaths(List<String> paths) async {
    if (kIsWeb || !Platform.isAndroid) {
      return;
    }
    await _androidChannel.invokeMethod<void>(
      'setProtectedImportPaths',
      <String, Object?>{'paths': protectedImportPathsFromJobs(paths)},
    );
  }

  /// Normalizes the raw input-path list for [setProtectedImportPaths]:
  /// drops blanks and de-duplicates, preserving first-seen order. Pure so
  /// it can be unit tested off Android.
  @visibleForTesting
  static List<String> protectedImportPathsFromJobs(Iterable<String> paths) =>
      paths.where((p) => p.isNotEmpty).toSet().toList(growable: false);

  static Future<String?> appDocumentsDirectory() async {
    if (!kIsWeb && Platform.isAndroid) {
      return _androidChannel.invokeMethod<String>('appDocumentsDirectory');
    }

    return desktopAppDataDirectory();
  }

  static Future<String?> pickDirectory({
    void Function(WindowsPathNotice notice)? onWindowsNotice,
  }) async {
    if (!kIsWeb && Platform.isWindows) {
      final nativeResult = await _tryWindowsNative<String>('pickDirectory');
      if (nativeResult.handled) {
        final String? raw = nativeResult.value?.trim();
        final String? selected = (raw == null || raw.isEmpty)
            ? null
            : path.normalize(raw);
        await _notifyWindowsPathObservations(selected, onWindowsNotice);
        return selected;
      }
      const String script = r'''
Add-Type -AssemblyName System.Windows.Forms
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom
$dialog = New-Object System.Windows.Forms.FolderBrowserDialog
$dialog.Description = 'Choose output directory'
$dialog.ShowNewFolderButton = $true
if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
  [Console]::Out.WriteLine($dialog.SelectedPath)
}
''';
      final String? selected = await _runWindowsDialog(
        script,
        onWindowsNotice: onWindowsNotice,
      );
      await _notifyWindowsPathObservations(selected, onWindowsNotice);
      return selected;
    }

    return null;
  }

  static Future<String?> saveToDownloads({
    required String sourcePath,
    required String displayName,
  }) async {
    if (!kIsWeb && Platform.isAndroid) {
      try {
        return await _androidChannel
            .invokeMethod<String>('saveToDownloads', {
              'sourcePath': sourcePath,
              'displayName': displayName,
              'mimeType': 'application/epub+zip',
            })
            .timeout(const Duration(minutes: 5));
      } on TimeoutException {
        // The native side may be stuck on a permission dialog after an
        // activity recreation; never hang the UI forever.
        throw StateError('Save to Downloads timed out.');
      }
    }

    return null;
  }

  static Future<String?> pickGlossaryPath() async {
    if (kIsWeb || !Platform.isWindows) return null;
    final result = await _tryWindowsNative<String>('pickGlossary');
    final file = result.value;
    if (!result.handled || file == null || file.trim().isEmpty) return null;
    return path.normalize(file);
  }

  static Future<void> revealEdition(String file) async {
    if (kIsWeb || !Platform.isWindows) throw UnsupportedError('Windows only');
    final result = await _tryWindowsNative<bool>('revealEdition', {
      'path': file,
    });
    if (!result.handled || result.value != true) {
      throw const FileSystemException('Could not select the EPUB in Explorer');
    }
  }

  static Future<Map<String, Object?>?> importGlossary() =>
      _androidChannel.invokeMapMethod<String, Object?>('importGlossary');

  static Future<bool> exportGlossary(String name, Uint8List data) async =>
      await _androidChannel.invokeMethod<bool>('exportGlossary', {
        'name': name,
        'data': data,
      }) ??
      false;

  static Future<bool> openSavedDownload(String location) async {
    if (kIsWeb || !Platform.isAndroid) return false;
    return await _androidChannel
            .invokeMethod<bool>('openSavedDownload', {'location': location})
            .timeout(const Duration(seconds: 10)) ??
        false;
  }

  static Future<void> shareFile({
    required String sourcePath,
    required String displayName,
    String? chooserTitle,
  }) async {
    if (!kIsWeb && Platform.isAndroid) {
      try {
        await _androidChannel
            .invokeMethod<void>('shareFile', {
              'sourcePath': sourcePath,
              'displayName': displayName,
              'mimeType': 'application/epub+zip',
              'chooserTitle': chooserTitle,
            })
            .timeout(const Duration(minutes: 5));
      } on TimeoutException {
        throw StateError('Share timed out.');
      }
    }
  }

  // Migration only. Never expose arbitrary legacy records to the caller.
  static Future<String?> legacyProxy({bool retire = false}) async {
    if (Platform.isAndroid) {
      return invokeAndroidSecret<String>('legacyProxy', {'retire': retire});
    }
    if (!Platform.isWindows) return null;
    final roaming = Platform.environment['APPDATA'];
    if (roaming == null || !path.isAbsolute(roaming)) return null;
    return migrateWindowsProxyStores(roaming, retire: retire);
  }

  @visibleForTesting
  static Future<String?> migrateWindowsProxyStores(
    String roaming, {
    required bool retire,
  }) async {
    final files = [
      for (final product in ['页渡 · FolioFerry', 'EPUB Translator'])
        File(path.join(roaming, 'Yang', product, 'flutter_secure_storage.dat')),
    ];
    Future<String?> visit(File file) async {
      if (!await file.exists()) return null;
      return migrateWindowsProxy(
        file,
        retire: retire,
        unprotect: (bytes) => _unprotectWindowsSecret(base64Encode(bytes)),
      );
    }

    if (retire) {
      // Both locations can exist after an upgrade. Visit both even if one
      // cleanup fails, and propagate the error to the best-effort caller.
      await Future.wait(files.map(visit));
    } else {
      // An unrelated settings map is not a proxy record. A decryption
      // failure, however, must not silently reactivate an older credential.
      for (final file in files) {
        final value = await visit(file);
        if (value != null && value.trim().isNotEmpty) return value;
      }
    }
    return null;
  }

  @visibleForTesting
  static Future<String?> migrateWindowsProxy(
    File file, {
    required bool retire,
    required Future<String> Function(List<int>) unprotect,
  }) async {
    const key = 'http_proxy_authentication';
    if (await file.length() > 1048576) throw const FormatException();
    final bytes = await file.readAsBytes();
    final decoded = jsonDecode(await unprotect(bytes)) as Map<String, dynamic>;
    final value = decoded[key] as String?;
    // Never delete a shared map or a concurrent replacement.
    if (retire &&
        value != null &&
        decoded.length == 1 &&
        listEquals(await file.readAsBytes(), bytes)) {
      await file.delete();
    }
    return retire ? null : value;
  }

  static Future<String> _unprotectWindowsSecret(String encrypted) async {
    final result = await _tryWindowsNative<String>('unprotectSecret', {
      'encrypted': encrypted,
    });
    if (result.handled) return result.value ?? '';
    return _runWindowsSecretScript(r'''
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
[Console]::OutputEncoding = $utf8NoBom
Add-Type -AssemblyName System.Security
# NB: [System.Text.Encoding]::UTF8 emits a BOM on .NET Framework
# (Windows PowerShell 5.1); the $false constructor above avoids it.
# Read raw stdin bytes and decode as UTF-8 explicitly: [Console]::In decodes
# with the OEM code page (e.g. GBK on Chinese Windows) and would mangle any
# non-ASCII secret.
$ms = New-Object System.IO.MemoryStream
[Console]::OpenStandardInput().CopyTo($ms)
$raw = [System.Text.Encoding]::UTF8.GetString($ms.ToArray()).Trim()
if ([string]::IsNullOrWhiteSpace($raw)) { return }
$protected = [Convert]::FromBase64String($raw)
$bytes = [System.Security.Cryptography.ProtectedData]::Unprotect($protected, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
[Console]::Out.Write([System.Text.Encoding]::UTF8.GetString($bytes))
''', encrypted);
  }

  static Future<String?> readSecret(String name) async {
    if (!kIsWeb && Platform.isAndroid) {
      return invokeAndroidSecret<String>('readSecret', {'name': name});
    }

    if (!kIsWeb && Platform.isWindows) {
      final File file = await _windowsSecretFile(name);
      if (!await file.exists()) {
        return null;
      }
      final String encrypted = (await file.readAsString()).trim();
      if (encrypted.isEmpty) {
        return null;
      }
      final decrypted = await _unprotectWindowsSecret(encrypted);
      // Belt and braces: never let a stray BOM/whitespace prefix reach the
      // API key (a \uFEFF prefix would cause 401s on every request).
      final String clean = decrypted.trim();
      return clean.isEmpty ? null : clean;
    }

    if (!kIsWeb && Platform.isLinux) {
      return _readLinuxSecret(name);
    }

    if (!kIsWeb && Platform.isMacOS) {
      return _readMacosSecret(name);
    }

    return null;
  }

  static Future<void> writeSecret(String name, String value) async {
    if (!kIsWeb && Platform.isAndroid) {
      await invokeAndroidSecret<void>('writeSecret', {
        'name': name,
        'value': value,
      });
      return;
    }

    if (!kIsWeb && Platform.isWindows) {
      final File file = await _windowsSecretFile(name);
      await file.parent.create(recursive: true);
      final nativeResult = await _tryWindowsNative<String>(
        'protectSecret',
        <String, Object?>{'value': value},
      );
      final String encrypted;
      if (nativeResult.handled) {
        encrypted = nativeResult.value ?? '';
      } else {
        encrypted = await _runWindowsSecretScript(r'''
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
[Console]::OutputEncoding = $utf8NoBom
Add-Type -AssemblyName System.Security
# NB: [System.Text.Encoding]::UTF8 emits a BOM on .NET Framework
# (Windows PowerShell 5.1); the $false constructor above avoids it.
# See readSecret: decode stdin as UTF-8 explicitly, independent of the OEM
# code page, so non-ASCII secrets round-trip intact.
$ms = New-Object System.IO.MemoryStream
[Console]::OpenStandardInput().CopyTo($ms)
$plain = [System.Text.Encoding]::UTF8.GetString($ms.ToArray())
$bytes = [System.Text.Encoding]::UTF8.GetBytes($plain)
$protected = [System.Security.Cryptography.ProtectedData]::Protect($bytes, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
[Console]::Out.Write([Convert]::ToBase64String($protected))
''', value);
      }
      // Atomic write: a kill mid-save must not leave a truncated DPAPI file
      // behind (that would force the user to re-enter the key).
      await writeFileAtomically(file, encrypted);
    }

    if (!kIsWeb && Platform.isLinux) {
      await _writeLinuxSecret(name, value);
      return;
    }

    if (!kIsWeb && Platform.isMacOS) {
      await _writeMacosSecret(name, value);
      return;
    }
  }

  static Future<void> deleteSecret(String name) async {
    if (!kIsWeb && Platform.isAndroid) {
      await invokeAndroidSecret<void>('deleteSecret', {'name': name});
      return;
    }

    if (!kIsWeb && Platform.isWindows) {
      // A transient antivirus/indexer lock must not fail the delete, but a
      // file that survives deletion must not be reported as deleted either:
      // _saveSecret marks the slot "missing" unconditionally, so a silent
      // failure would leave the old key readable while the UI claims it is
      // gone. Retry once, then verify and throw honestly.
      final File file = await _windowsSecretFile(name);
      for (int attempt = 0; attempt < 2; attempt++) {
        try {
          if (await file.exists()) {
            await file.delete();
          }
        } catch (_) {
          // Best effort per attempt; the verification below decides.
        }
        if (!await file.exists()) {
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
      throw StateError(
        'Could not delete the stored secret file '
        '(still present after retry): ${file.path}',
      );
    }

    if (!kIsWeb && Platform.isLinux) {
      await _deleteLinuxSecret(name);
      return;
    }

    if (!kIsWeb && Platform.isMacOS) {
      await _deleteMacosSecret(name);
      return;
    }
  }

  // ---------------------------------------------------------------------------
  // Linux secrets via `secret-tool` (libsecret / Secret Service).
  // ---------------------------------------------------------------------------

  /// Builds the argv for `secret-tool store`. The password is passed on
  /// stdin (never argv), which `secret-tool` reads in full.
  @visibleForTesting
  static List<String> linuxSecretStoreArgs(String service, String name) {
    return <String>[
      'secret-tool',
      'store',
      '--label',
      'FolioFerry ($name)',
      'service',
      service,
      'name',
      name,
    ];
  }

  /// Builds the argv for `secret-tool lookup`. Prints the secret (if any) to
  /// stdout; a missing item yields empty output.
  @visibleForTesting
  static List<String> linuxSecretLookupArgs(String service, String name) {
    return <String>['secret-tool', 'lookup', 'service', service, 'name', name];
  }

  /// Builds the argv for `secret-tool clear`.
  @visibleForTesting
  static List<String> linuxSecretClearArgs(String service, String name) {
    return <String>['secret-tool', 'clear', 'service', service, 'name', name];
  }

  static Future<String?> _readLinuxSecret(String name) async {
    // Only "no such item" degrades to null. A missing secret-tool is a
    // deterministic UnsupportedError (propagated: the store must not retry
    // it like a transient failure), and any other helper failure is a
    // genuine read failure (propagated: the store records readFailure so
    // the UI can warn and _saveSecret never blind-deletes the key).
    // Desktop startup still never breaks: the settings store catches these
    // per slot.
    try {
      final String output = await _runDesktopSecretHelper(
        'secret-tool',
        linuxSecretLookupArgs(_desktopSecretService, name),
      );
      final String clean = output.trim();
      return clean.isEmpty ? null : clean;
    } on _SecretHelperExitFailure catch (error) {
      // `secret-tool lookup` signals a missing item with exit 1 and no
      // output at all; any stderr detail (or a different exit code) means
      // the lookup itself failed. (A missing secret-tool throws
      // UnsupportedError above and propagates untouched.)
      if (error.exitCode == 1 && error.stderr.trim().isEmpty) return null;
      AppLogger.debug(
        'Linux secret lookup failed for "$name": $error',
        tag: 'secrets',
      );
      rethrow;
    }
  }

  static Future<void> _writeLinuxSecret(String name, String value) async {
    await _runDesktopSecretHelper(
      'secret-tool',
      linuxSecretStoreArgs(_desktopSecretService, name),
      stdinInput: value,
    );
  }

  static Future<void> _deleteLinuxSecret(String name) async {
    await _runDesktopSecretHelper(
      'secret-tool',
      linuxSecretClearArgs(_desktopSecretService, name),
    );
  }

  // ---------------------------------------------------------------------------
  // macOS secrets via the `security` CLI (login keychain).
  // ---------------------------------------------------------------------------

  /// Builds the argv for `security -i` (interactive mode). Writes go through
  /// the interactive command reader instead of the bare `-w` flag: the full
  /// command, with the password quoted for `security -i`'s own tokenizer
  /// (see [securityInteractiveQuote]), is fed via stdin, so the secret never
  /// appears in argv (visible via `ps`) and never passes through
  /// readpassphrase(3), which prefers /dev/tty over the pipe when a
  /// controlling terminal exists.
  @visibleForTesting
  static List<String> macosSecretStoreArgs() {
    return <String>['security', '-i'];
  }

  /// Quotes [value] for `security -i`'s line tokenizer (Apple's
  /// `split_line`), which is NOT a POSIX shell: lines are split on
  /// whitespace, double-quoted segments group into one token, and a
  /// backslash escapes `"` and `\`. Single quotes have no special meaning
  /// there.
  ///
  /// The previous POSIX single-quote wrapping was incompatible with this
  /// tokenizer: `security -i` stripped the backslash, so an API key like
  /// `ab\cd` was stored as `abcd` (P2-#30). Double-quote the value and
  /// escape backslashes and double quotes inside.
  @visibleForTesting
  static String securityInteractiveQuote(String value) {
    final String escaped = value.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
    return '"$escaped"';
  }

  /// Builds the complete `add-generic-password` command line fed to
  /// `security -i`'s stdin. `-U` updates an existing item instead of failing
  /// with "already exists". All values are quoted with
  /// [securityInteractiveQuote] because `security -i` parses stdin with its
  /// own tokenizer, not a shell.
  @visibleForTesting
  static String macosSecretStoreCommand(
    String service,
    String account,
    String password,
  ) {
    return 'add-generic-password'
        ' -a ${securityInteractiveQuote(account)}'
        ' -s ${securityInteractiveQuote(service)}'
        ' -U'
        ' -w ${securityInteractiveQuote(password)}';
  }

  /// Rejects multiline values loudly: the keychain cannot store them, and a
  /// silent truncation would corrupt the saved key. (API keys are single-line
  /// tokens; this guard is just belt & braces.)
  @visibleForTesting
  static void rejectMultilineMacosSecret(String value) {
    if (value.contains('\n') || value.contains('\r')) {
      throw StateError(
        'Cannot store a multiline secret in the macOS keychain.',
      );
    }
  }

  /// Builds the argv for `security find-generic-password -w`, which prints
  /// just the password to stdout.
  @visibleForTesting
  static List<String> macosSecretLookupArgs(String service, String account) {
    return <String>[
      'security',
      'find-generic-password',
      '-a',
      account,
      '-s',
      service,
      '-w',
    ];
  }

  /// Builds the argv for `security delete-generic-password`.
  @visibleForTesting
  static List<String> macosSecretDeleteArgs(String service, String account) {
    return <String>[
      'security',
      'delete-generic-password',
      '-a',
      account,
      '-s',
      service,
    ];
  }

  static Future<String?> _readMacosSecret(String name) async {
    // Same policy as Linux: only "no such item" degrades to null.
    // errSecItemNotFound (exit 44) means the item simply isn't stored;
    // anything else propagates as UnsupportedError (no backend) or a
    // genuine read failure.
    final String output = await _runDesktopSecretHelper(
      'security',
      macosSecretLookupArgs(_desktopSecretService, name),
      missingExitCode: 44, // errSecItemNotFound: not stored, not an error.
    );
    final String clean = output.trim();
    return clean.isEmpty ? null : clean;
  }

  // security -i has a 4096-byte line buffer; reserve room for the newline
  // and terminator so a long command cannot partially overwrite a secret.
  static const int _macosSecretCommandMaxBytes = 4000;

  @visibleForTesting
  static Future<void> writeMacosSecretForTest(
    String name,
    String value, {
    required Future<void> Function(String command) storeCommand,
  }) => _writeMacosSecret(name, value, storeCommand: storeCommand);

  static Future<void> _writeMacosSecret(
    String name,
    String value, {
    Future<void> Function(String command)? storeCommand,
  }) async {
    rejectMultilineMacosSecret(value);
    // The old bare `-w` flag made `security` read the password via
    // readpassphrase(3), which prefers /dev/tty over the pipe when a
    // controlling terminal exists: the terminal would show password:/retype:
    // prompts, and on stdin EOF two empty reads "agree" with each other,
    // silently storing an empty password. Drive `security -i` instead — the
    // complete, shell-quoted command goes through stdin, bypassing the
    // getpass/readpassphrase path entirely.
    final String command = macosSecretStoreCommand(
      _desktopSecretService,
      name,
      value,
    );
    if (utf8.encode(command).length > _macosSecretCommandMaxBytes) {
      throw StateError(
        'Secret too long for macOS keychain write; refusing to overwrite.',
      );
    }
    if (storeCommand != null) {
      await storeCommand(command);
      return;
    }
    await _runDesktopSecretHelper(
      'security',
      macosSecretStoreArgs(),
      stdinInput: '$command\n',
    );
  }

  static Future<void> _deleteMacosSecret(String name) async {
    await _runDesktopSecretHelper(
      'security',
      macosSecretDeleteArgs(_desktopSecretService, name),
      missingExitCode: 44, // errSecItemNotFound: already absent.
    );
  }

  /// Runs a desktop secret helper (`secret-tool` / `security`) and returns
  /// its stdout. Throws [UnsupportedError] when the helper executable is
  /// missing (no secret backend on this machine — deterministic, the
  /// settings store must not respawn it on every load); throws [StateError]
  /// when the helper exits non-zero or times out (30s, mirroring the Windows
  /// secret path); a hung helper is killed so it can never wedge the app.
  ///
  /// [args] follows the argv[0] convention: its first element is the
  /// executable name itself, exactly as the `*SecretArgs` builders return it.
  /// `Process.start`'s `arguments` already map to the child's argv[1..], so
  /// the duplicate is stripped here.
  static Future<String> _runDesktopSecretHelper(
    String executable,
    List<String> args, {
    String? stdinInput,
    int? missingExitCode,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    assert(
      args.isNotEmpty && args.first == executable,
      'Desktop secret helper args must start with the executable name.',
    );
    late final Process process;
    try {
      // No shell: args are passed verbatim, so secret names cannot inject.
      // NB: pass args.sublist(1), NOT args — builders include the program
      // name as args[0], and passing it again would run e.g.
      // `secret-tool secret-tool store …` (unknown subcommand, exit 2).
      process = await Process.start(executable, args.sublist(1));
    } on ProcessException catch (error) {
      throw UnsupportedError(
        'Secret helper "$executable" is not available (${error.message}).',
      );
    }
    try {
      return await (() async {
        final Future<List<int>> stdoutBytes = process.stdout.fold<List<int>>(
          <int>[],
          (List<int> acc, List<int> chunk) => acc..addAll(chunk),
        );
        final Future<List<int>> stderrBytes = process.stderr.fold<List<int>>(
          <int>[],
          (List<int> acc, List<int> chunk) => acc..addAll(chunk),
        );
        final String? input = stdinInput;
        try {
          if (input != null) {
            process.stdin.write(input);
          }
          await process.stdin.close();
        } on SocketException {
          // Child exited early before reading stdin; let stderr & exitCode surface.
        } on FileSystemException {
          // Broken-pipe when child exits before stdin drains.
        }
        return _collectHelperOutput(
          process,
          executable,
          missingExitCode: missingExitCode,
          stdoutBytes: stdoutBytes,
          stderrBytes: stderrBytes,
        );
      })().timeout(timeout);
    } on TimeoutException {
      process.kill();
      throw StateError('Secret helper "$executable" timed out.');
    }
  }

  static Future<String> _collectHelperOutput(
    Process process,
    String executable, {
    int? missingExitCode,
    Future<List<int>>? stdoutBytes,
    Future<List<int>>? stderrBytes,
  }) async {
    final Future<List<int>> drainedStdout =
        stdoutBytes ??
        process.stdout.fold<List<int>>(
          <int>[],
          (List<int> acc, List<int> chunk) => acc..addAll(chunk),
        );
    final Future<List<int>> drainedStderr =
        stderrBytes ??
        process.stderr.fold<List<int>>(
          <int>[],
          (List<int> acc, List<int> chunk) => acc..addAll(chunk),
        );
    final int exitCode = await process.exitCode;
    // Same policy as the Windows paths: never let one malformed byte mask the
    // real error behind a FormatException.
    final String stderrText = utf8.decode(
      await drainedStderr,
      allowMalformed: true,
    );
    if (exitCode != 0 && exitCode != missingExitCode) {
      drainedStdout.ignore();
      throw _SecretHelperExitFailure(executable, exitCode, stderrText);
    }
    return utf8.decode(await drainedStdout, allowMalformed: true);
  }

  static Future<String?> _runWindowsDialog(
    String script, {
    void Function(WindowsPathNotice notice)? onWindowsNotice,
  }) async {
    // The dialog has no owner window and may open behind the app window;
    // let the UI warn the user to check the taskbar before showing it.
    onWindowsNotice?.call(WindowsPathNotice.dialogOpened);
    // Process.start (not Process.run) so we keep a handle: if the caller
    // gives up (its own 5-minute timeout), the modal dialog may still be
    // open, so kill PowerShell instead of leaving it lingering.
    final Process process = await Process.start('powershell', <String>[
      '-NoProfile',
      // Harmless safety net for enterprise machines with a Restricted
      // execution policy; -Command is not policy-gated, but this costs
      // nothing if some wrapper re-interprets the invocation.
      '-ExecutionPolicy',
      'Bypass',
      '-STA',
      '-Command',
      script,
    ]);
    try {
      final ProcessResult result = await _collectProcessResult(
        process,
      ).timeout(const Duration(minutes: 5));
      if (result.exitCode != 0) {
        final String stderr = decodeWindowsDialogBytes(result.stderr).trim();
        // The PowerShell host (powershell.exe 5.1) is not covered by the
        // app's longPathAware manifest entry, so over-long paths fail
        // inside the WinForms dialog even when the system policy is on.
        // Surface that as a dedicated, actionable error instead of a raw
        // .NET stack trace.
        if (looksLikeLongPathFailure(stderr)) {
          throw WindowsLongPathException(stderr);
        }
        throw StateError(
          stderr.isNotEmpty ? stderr : 'Windows file dialog failed.',
        );
      }

      return decodeWindowsDialogSelection(result.stdout);
    } on TimeoutException {
      process.kill();
      return null;
    }
  }

  /// True when PowerShell stderr looks like a .NET path-too-long failure
  /// from the WinForms file dialog.
  @visibleForTesting
  static bool looksLikeLongPathFailure(String stderr) {
    final String lower = stderr.toLowerCase();
    return lower.contains('pathtoolongexception') ||
        lower.contains('less than 260 characters');
  }

  /// Collects a [ProcessResult] from an already-started process, keeping
  /// stdout/stderr as raw bytes (same shape as `Process.run` with null
  /// encodings produced).
  static Future<ProcessResult> _collectProcessResult(Process process) async {
    final Future<List<int>> stdoutFuture = process.stdout.fold<List<int>>(
      <int>[],
      (List<int> acc, List<int> chunk) => acc..addAll(chunk),
    );
    final Future<List<int>> stderrFuture = process.stderr.fold<List<int>>(
      <int>[],
      (List<int> acc, List<int> chunk) => acc..addAll(chunk),
    );
    final int exitCode = await process.exitCode;
    return ProcessResult(
      process.pid,
      exitCode,
      await stdoutFuture,
      await stderrFuture,
    );
  }

  @visibleForTesting
  static Future<String?> runWindowsDialogScriptForTest(String script) {
    return _runWindowsDialog(script);
  }

  /// Fires [WindowsPathNotice]s for a path chosen on Windows. Best-effort:
  /// never throws, and skips the (slow) registry read unless the path
  /// actually exceeds MAX_PATH.
  static Future<void> _notifyWindowsPathObservations(
    String? selectedPath,
    void Function(WindowsPathNotice notice)? onWindowsNotice,
  ) async {
    if (onWindowsNotice == null ||
        selectedPath == null ||
        selectedPath.isEmpty) {
      return;
    }
    try {
      // Warn with headroom: the app appends its own suffixes after
      // selection (`.tmp.<16 digits>` = 22 chars, `.bak.<13 digits>` = 18,
      // plus `\name.epub` on output dirs), and MAX_PATH counts the
      // terminating NUL. A path that merely fits today can overflow at
      // commit time — after the translation has already been paid for.
      if (isLongPathWarningCandidate(selectedPath)) {
        final bool? enabled = await _windowsLongPathsEnabled();
        // null = registry read failed: stay silent rather than nagging.
        if (enabled == false) {
          onWindowsNotice(WindowsPathNotice.longPathWithoutPolicy);
        }
      }
      if (selectedPath.toLowerCase().contains('onedrive')) {
        onWindowsNotice(WindowsPathNotice.oneDrivePlaceholder);
      }
    } catch (_) {
      // Observations must never break path selection.
    }
  }

  /// Headroom reserved in the long-path warning for suffixes the app
  /// appends after selection: `.tmp.<16 digits>` (22), `.bak.<13 digits>`
  /// (18), plus a path separator and `.epub` on output directories.
  static const int _windowsPathSuffixHeadroom = 48;

  /// Public read of the Windows long-path policy
  /// (HKLM\SYSTEM\CurrentControlSet\Control\FileSystem\LongPathsEnabled).
  /// Returns null when the policy could not be determined; callers must fail
  /// open on null (stay silent rather than blocking on a guess). Cached per
  /// process: spawning PowerShell is slow.
  static Future<bool?> windowsLongPathsEnabled() {
    return _windowsLongPathsEnabled();
  }

  /// Fires [WindowsPathNotice]s for a path that did not come from one of the
  /// picker dialogs (drag-drop or manual entry), which bypass the observation
  /// hook inside [pickEpubFile]/[pickDirectory]. Best-effort: never throws.
  /// Callers must skip [WindowsPathNotice.dialogOpened] (only the dialogs
  /// produce it) and should only call this on Windows.
  static Future<void> observeWindowsPath(
    String? selectedPath,
    void Function(WindowsPathNotice notice)? onWindowsNotice,
  ) {
    return _notifyWindowsPathObservations(selectedPath, onWindowsNotice);
  }

  /// True when [selectedPath] is close enough to MAX_PATH (260) that the
  /// suffixes the app appends after selection could push the final write
  /// path over the limit.
  ///
  /// Visible for testing.
  @visibleForTesting
  static bool isLongPathWarningCandidate(String selectedPath) {
    return selectedPath.length > 260 - _windowsPathSuffixHeadroom;
  }

  /// Best-effort read of the Windows long-path policy
  /// (HKLM\SYSTEM\CurrentControlSet\Control\FileSystem\LongPathsEnabled).
  /// Returns null when the query fails; a missing value counts as disabled.
  /// Cached per process (including failures): spawning PowerShell is slow,
  /// and a broken registry read must not respawn it on every selection.
  static bool? _windowsLongPathsEnabledCache;
  static bool _windowsLongPathsQueried = false;
  static Future<bool?>? _windowsLongPathsInFlight;

  @visibleForTesting
  static void resetWindowsLongPathsCacheForTest() {
    assert(_windowsLongPathsInFlight == null);
    _windowsLongPathsQueried = false;
    _windowsLongPathsEnabledCache = null;
  }

  static Future<bool?> _windowsLongPathsEnabled() {
    if (_windowsLongPathsQueried) {
      return Future.value(_windowsLongPathsEnabledCache);
    }
    return _windowsLongPathsInFlight ??= _queryWindowsLongPathsEnabled()
        .whenComplete(() => _windowsLongPathsInFlight = null);
  }

  static Future<bool?> _queryWindowsLongPathsEnabled() async {
    try {
      if (debugWindowsProcessStarter == null) {
        final nativeResult = await _tryWindowsNative<bool>(
          'isLongPathsEnabled',
        );
        if (nativeResult.handled) {
          _windowsLongPathsEnabledCache = nativeResult.value;
          _windowsLongPathsQueried = true;
          return _windowsLongPathsEnabledCache;
        }
      }
      // Process.start (not Process.run) so a 30s timeout kills the child:
      // Process.run's timeout only stops *waiting* and leaves the
      // PowerShell behind.
      final starter = debugWindowsProcessStarter ?? Process.start;
      final Process process = await starter('powershell', <String>[
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
        r"(Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -Name LongPathsEnabled -ErrorAction SilentlyContinue).LongPathsEnabled",
      ]);
      try {
        final ProcessResult result = await _collectProcessResult(
          process,
        ).timeout(const Duration(seconds: 30));
        _windowsLongPathsEnabledCache = resolveLongPathsPolicy(
          exitCode: result.exitCode,
          stdout: decodeWindowsDialogBytes(result.stdout),
        );
      } on TimeoutException {
        process.kill();
        _windowsLongPathsEnabledCache = null;
      }
    } catch (_) {
      _windowsLongPathsEnabledCache = null;
    }
    // Cache the outcome even when the query failed: without this a
    // persistently failing registry read would spawn a PowerShell (and
    // block up to 30s) on every long-path selection.
    _windowsLongPathsQueried = true;
    return _windowsLongPathsEnabledCache;
  }

  /// Decides the long-path policy from a finished PowerShell query.
  /// A non-zero exit code (GPO execution policy, broken PowerShell, …)
  /// means the query itself failed: return null (unknown, fail open)
  /// instead of misreporting "disabled". An empty stdout with exit code 0
  /// means the registry value is missing, which counts as disabled.
  ///
  /// Visible for testing.
  @visibleForTesting
  static bool? resolveLongPathsPolicy({
    required int exitCode,
    required String stdout,
  }) {
    if (exitCode != 0) {
      return null;
    }
    // Exit 0 with empty stdout = the registry value is missing, which
    // counts as disabled (see [parseLongPathsEnabledOutput]).
    return parseLongPathsEnabledOutput(stdout);
  }

  /// Parses the LongPathsEnabled registry value as printed by PowerShell:
  /// '1' means enabled; anything else (including empty = missing value)
  /// means disabled.
  @visibleForTesting
  static bool parseLongPathsEnabledOutput(String output) {
    return output.trim() == '1';
  }

  /// Test hook for the desktop secret helpers: runs [executable] with
  /// builder-style [args] (first element is the executable name) exactly as
  /// the Linux/macOS secret paths do, without needing the real `secret-tool`
  /// or `security` installed.
  @visibleForTesting
  static Future<String> runDesktopSecretHelperForTest(
    String executable,
    List<String> args, {
    String? stdinInput,
    Duration timeout = const Duration(seconds: 30),
  }) {
    return _runDesktopSecretHelper(
      executable,
      args,
      stdinInput: stdinInput,
      timeout: timeout,
    );
  }

  @visibleForTesting
  static String? decodeWindowsDialogSelection(Object? stdout) {
    final String selected = decodeWindowsDialogBytes(stdout).trim();
    return selected.isEmpty ? null : path.normalize(selected);
  }

  @visibleForTesting
  static String decodeWindowsDialogBytes(Object? output) {
    if (output is List<int>) {
      // Never let one malformed byte turn into a FormatException that masks
      // the real dialog error.
      return utf8.decode(output, allowMalformed: true);
    }
    return output?.toString() ?? '';
  }

  static bool _cleanedSecretTempFiles = false;

  static Future<File> _windowsSecretFile(String name) async {
    final String appDirectory =
        await appDocumentsDirectory() ?? Directory.current.path;
    final Directory secretsDir = Directory(path.join(appDirectory, 'secrets'));
    if (!_cleanedSecretTempFiles) {
      _cleanedSecretTempFiles = true;
      // Lazily GC `.tmp.*` files left behind by interrupted atomic writes,
      // once per process (not on every secret operation).
      unawaited(cleanStaleAtomicTempFiles(secretsDir));
    }
    final String safeName = name
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .trim();
    return File(path.join(secretsDir.path, '$safeName.dpapi'));
  }

  /// Test seam: replaces the real [Process.start] for Windows secret
  /// scripts so the [ProcessException]-to-[StateError] mapping can be
  /// tested off Windows.
  @visibleForTesting
  static Future<Process> Function(String executable, List<String> arguments)?
  debugWindowsProcessStarter;

  /// Whether this process runs elevated (UAC administrator) on Windows.
  /// DPAPI-encrypted secrets are tied to the user *and* the logon session
  /// type: keys saved while elevated are not decryptable from a
  /// non-elevated process and vice versa. The settings page warns when
  /// elevated so the user isn't confused by "missing" keys. Successful results
  /// are cached for the process; off Windows it always returns false.
  static Future<bool> isWindowsElevated() {
    return startWindowsElevationCheck().result;
  }

  static bool? _windowsElevatedResult;

  /// The settings widget owns this handle and cancels it on disposal. Only
  /// completed probes are cached, so timeouts can be retried on the next visit.
  static WindowsElevationCheck startWindowsElevationCheck() {
    if (!Platform.isWindows || _windowsElevatedResult != null) {
      return WindowsElevationCheck.completed(_windowsElevatedResult ?? false);
    }
    // Query the current process token directly instead of parsing
    // `whoami /groups`: the group listing's "deny only" marker text is
    // localized on non-English Windows and easy to misparse, while this
    // prints a culture-invariant True/False.
    const String script =
        r'$p = New-Object Security.Principal.WindowsPrincipal('
        r'[Security.Principal.WindowsIdentity]::GetCurrent());'
        r'$p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)';
    return WindowsElevationCheck(
      probe: debugWindowsProcessStarter != null
          ? null
          : () async {
              final result = await _tryWindowsNative<bool>('isProcessElevated');
              return result.handled ? result.value ?? false : null;
            },
      start: () => startWindowsSecretProcess(<String>[
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
        script,
      ]),
      parseOutput: parseWindowsElevationResult,
      onSuccess: (bool value) => _windowsElevatedResult = value,
    );
  }

  /// Parses the elevation check output: the script prints a single
  /// culture-invariant `True`/`False`. Anything unrecognized fails closed.
  @visibleForTesting
  static bool parseWindowsElevationResult(String output) {
    final String normalized = output.trim().toLowerCase();
    if (normalized == 'true') {
      return true;
    }
    if (normalized == 'false') {
      return false;
    }
    // Tolerate PowerShell wrapping the boolean in extra whitespace or a
    // trailing newline variant; anything else fails closed.
    if (normalized.contains('true') && !normalized.contains('false')) {
      return true;
    }
    return false;
  }

  /// Starts the PowerShell child process for Windows secret operations.
  /// A missing/unlaunchable powershell.exe (broken PATH, broken execution
  /// host) surfaces as an [UnsupportedError] — no usable secret backend —
  /// instead of a raw [ProcessException] escaping to the caller, so the
  /// settings store's `isUnsupported` classification recognizes it and does
  /// not respawn the helper on every load.
  @visibleForTesting
  static Future<Process> startWindowsSecretProcess(
    List<String> arguments,
  ) async {
    final Future<Process> Function(String, List<String>) starter =
        debugWindowsProcessStarter ?? Process.start;
    try {
      return await starter('powershell', arguments);
    } on ProcessException catch (error) {
      throw UnsupportedError('无法启动 PowerShell 子进程：${error.message}');
    }
  }

  static Future<String> _runWindowsSecretScript(
    String script,
    String input,
  ) async {
    final Process process = await startWindowsSecretProcess(<String>[
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-Command',
      script,
    ]);
    try {
      return await _communicateWithSecretProcess(
        process,
        input,
      ).timeout(const Duration(seconds: 30));
    } on TimeoutException {
      // Never leave a hung PowerShell behind; _readSecret already degrades a
      // failure to "no saved key", so timing out is safe.
      process.kill();
      throw StateError('Windows secret operation timed out.');
    }
  }

  static Future<String> _communicateWithSecretProcess(
    Process process,
    String input,
  ) async {
    final Future<List<int>> stdoutBytes = process.stdout.fold<List<int>>(
      <int>[],
      (List<int> acc, List<int> chunk) => acc..addAll(chunk),
    );
    final Future<List<int>> stderrBytes = process.stderr.fold<List<int>>(
      <int>[],
      (List<int> acc, List<int> chunk) => acc..addAll(chunk),
    );
    // Dart's process stdin is UTF-8; the script reads raw stdin bytes and
    // decodes them as UTF-8 explicitly (see script header comment).
    try {
      process.stdin.write(input);
      await process.stdin.close();
    } on SocketException {
      // Child exited early before reading stdin; let stderr & exitCode surface.
    } on FileSystemException {
      // Broken-pipe when child exits before stdin drains.
    }
    final int exitCode = await process.exitCode;
    // Never let one malformed byte turn into a FormatException that masks
    // the real script error (same policy as the dialog path).
    final List<List<int>> streams = await Future.wait<List<int>>(
      <Future<List<int>>>[stdoutBytes, stderrBytes],
    );
    final String stdoutText = utf8.decode(streams[0], allowMalformed: true);
    final String stderrText = utf8.decode(streams[1], allowMalformed: true);
    if (exitCode != 0) {
      final String error = stderrText.trim();
      throw StateError(
        error.isNotEmpty ? error : 'Windows secret operation failed.',
      );
    }
    return stdoutText;
  }
}

/// A desktop secret helper (`secret-tool` / `security`) exited non-zero.
///
/// A [StateError] subtype (existing callers keep catching [StateError]),
/// carrying the exit code and stderr so readers can distinguish "no such
/// item" from a genuine backend failure without parsing the message:
/// `secret-tool lookup` reports a missing item as exit 1 with no output at
/// all, while a real failure (D-Bus unavailable, keyring locked) prints
/// detail to stderr.
class _SecretHelperExitFailure extends StateError {
  _SecretHelperExitFailure(this.executable, this.exitCode, String stderr)
    : stderr = stderr,
      super(
        'Secret helper "$executable" failed'
        '${stderr.trim().isNotEmpty ? ': ${stderr.trim()}' : '.'}',
      );

  final String executable;
  final int exitCode;
  final String stderr;
}

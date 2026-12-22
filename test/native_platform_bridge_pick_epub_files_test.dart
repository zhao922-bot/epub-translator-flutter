import 'dart:io' show Platform;

import 'package:epub_translator_flutter/shared/platform/native_platform_bridge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const windows = MethodChannel('epub_translator/windows_native');
  const android = MethodChannel('epub_translator_flutter/android_export');

  if (!Platform.isWindows) {
    test('batch selection delegates to the existing single picker', () async {
      const file = '/imports/世界.epub';
      final calls = <String>[];
      messenger.setMockMethodCallHandler(android, (call) async {
        calls.add(call.method);
        return file;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(android, null));

      expect(
        await NativePlatformBridge.pickEpubFiles(),
        Platform.isAndroid ? [file] : isEmpty,
      );
      expect(calls, Platform.isAndroid ? ['pickEpubFile'] : isEmpty);
    });
    return;
  }

  final calls = <String>[];
  void mockPicker(Future<Object?> Function(MethodCall) handler) {
    messenger.setMockMethodCallHandler(windows, (call) async {
      calls.add(call.method);
      return handler(call);
    });
  }

  tearDown(() {
    messenger.setMockMethodCallHandler(windows, null);
    calls.clear();
  });

  test('preserves shell order, Unicode, spaces and UNC paths', () async {
    const first = r'C:\电子书\春天 📚; 第 2 卷.epub';
    const second = r'\\server\library\Été, 日本語.EPUB';
    mockPicker((_) async => [first, second]);

    expect(await NativePlatformBridge.pickEpubFiles(), [first, second]);
    expect(calls, ['pickEpubFiles']);
  });

  test('normalizes Windows paths and skips blank or invalid entries', () async {
    mockPicker((_) async => [null, ' ', 42, r' C:\Books\.\书.epub ']);
    expect(await NativePlatformBridge.pickEpubFiles(), [r'C:\Books\书.epub']);
    expect(calls, ['pickEpubFiles']);
  });

  test('cancelled selections never reopen the single picker', () async {
    for (final cancelled in [<String>[], null]) {
      mockPicker((_) async => cancelled);
      expect(await NativePlatformBridge.pickEpubFiles(), isEmpty);
    }
    expect(calls, ['pickEpubFiles', 'pickEpubFiles']);
  });

  test(
    'older runners fall back once and preserve single picker cancellation',
    () async {
      const file = r'C:\Books\一.epub';
      String? selection = file;
      mockPicker((call) async {
        if (call.method == 'pickEpubFiles') throw MissingPluginException();
        return selection;
      });

      expect(await NativePlatformBridge.pickEpubFiles(), [file]);
      selection = null;
      expect(await NativePlatformBridge.pickEpubFiles(), isEmpty);
      expect(calls, [
        'pickEpubFiles',
        'pickEpubFile',
        'pickEpubFiles',
        'pickEpubFile',
      ]);
    },
  );

  test('dialog errors propagate without starting another picker', () async {
    mockPicker(
      (_) async => throw PlatformException(
        code: 'DIALOG_FAILED',
        message: 'GetResults failed',
      ),
    );
    await expectLater(
      NativePlatformBridge.pickEpubFiles(),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'GetResults failed',
        ),
      ),
    );
    expect(calls, ['pickEpubFiles']);
  });
}

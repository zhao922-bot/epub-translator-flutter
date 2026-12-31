import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

void main() {
  test('manifest merger removes unrelated library media permissions', () {
    final doc = XmlDocument.parse(
      File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
    );
    for (final type in ['IMAGES', 'VIDEO', 'AUDIO']) {
      final nodes = doc
          .findAllElements('uses-permission')
          .where(
            (item) =>
                item.getAttribute('android:name') ==
                'android.permission.READ_MEDIA_$type',
          );
      expect(nodes, hasLength(1), reason: type);
      expect(nodes.single.getAttribute('tools:node'), 'remove');
    }
  });
  test('release Android manifest does not allow all cleartext traffic', () {
    final String manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();

    expect(manifest, isNot(contains('android:usesCleartextTraffic="true"')));
  });

  test('MainActivity handles legacy Downloads write permission', () {
    final String activity = File(
      'android/app/src/main/kotlin/com/yang/epubtranslator/MainActivity.kt',
    ).readAsStringSync();

    expect(activity, contains('requestPermissions'));
    expect(activity, contains('WRITE_EXTERNAL_STORAGE'));
  });
}

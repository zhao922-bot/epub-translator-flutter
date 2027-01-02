import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('keep bilingual labels in the localization files', () {
    final inlineLabel = RegExp(r'''\b(?:isChinese|zh)\s*\?\s*['"]''');
    final violations = <String>[];
    for (final file in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart') ||
          file.path.endsWith('_strings.dart') ||
          file.path.endsWith('app_messages.dart')) {
        continue;
      }
      if (inlineLabel.hasMatch(file.readAsStringSync())) {
        violations.add(file.path);
      }
    }
    expect(violations, isEmpty);
  });

  test('presentation and domain do not depend on infrastructure', () {
    final root = Directory('lib').absolute.uri;
    const package = 'package:epub_translator_flutter/';
    final directive = RegExp(
      r'''^\s*(?:import|export|part(?:\s+of)?)\s+([^;]+);''',
      multiLine: true,
    );
    final uri = RegExp(r'''['"]([^'"]+)['"]''');
    final violations = <String>[];
    for (final file in Directory(
      'lib/features',
    ).listSync(recursive: true).whereType<File>()) {
      final path = file.absolute.uri;
      if (!file.path.endsWith('.dart') ||
          !path.pathSegments.any({'presentation', 'domain'}.contains)) {
        continue;
      }
      for (final d in directive.allMatches(file.readAsStringSync())) {
        for (final match in uri.allMatches(d[1]!)) {
          final value = match[1]!;
          final target = value.startsWith(package)
              ? root.resolve(value.substring(package.length))
              : path.resolve(value);
          if (target.pathSegments.contains('infrastructure')) {
            violations.add('${file.path} imports $value');
          }
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason:
          'Expose application contracts to the UI and keep domain planning independent.',
    );
  });
}

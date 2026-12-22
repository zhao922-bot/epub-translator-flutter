import 'dart:convert';
import 'dart:io';

import 'package:epub_translator_flutter/features/settings/infrastructure/glossary_library_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

void main() {
  late Directory tempDir;
  late File storeFile;
  late GlossaryLibraryStore store;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('glossary_lib_test_');
    storeFile = File(path.join(tempDir.path, 'glossary_libraries.json'));
    store = GlossaryLibraryStore(file: storeFile);
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });
  });

  test('missing file returns empty list', () async {
    expect(await store.list(), isEmpty);
  });

  test(
    'save, list ordering, update, delete, and persistence roundtrip',
    () async {
      final first = await store.save(
        name: 'Fantasy',
        content: 'Rivendell => 瑞文戴尔\n保留古风语气',
      );
      expect(first.entryCount, 1);
      expect(first.noteCount, 1);

      await Future<void>.delayed(const Duration(milliseconds: 5));
      final second = await store.save(
        name: 'Sci-Fi',
        content: 'Ansible = 瞬时通信器\nWarp drive：曲速引擎',
      );
      final listed = await store.list();
      expect(listed.map((item) => item.id), [second.id, first.id]);

      final updated = await store.save(
        id: first.id,
        name: 'High Fantasy',
        content: 'Rivendell => 瑞文戴尔\nElrond => 埃尔隆德',
      );
      expect(updated.id, first.id);
      expect(updated.entryCount, 2);
      expect(updated.noteCount, 0);

      final reloaded = await GlossaryLibraryStore(file: storeFile).list();
      expect(reloaded.first.name, 'High Fantasy');
      expect(reloaded.last.name, 'Sci-Fi');

      await store.delete(second.id);
      final afterDelete = await store.list();
      expect(afterDelete.map((item) => item.id), [first.id]);
    },
  );

  test(
    'validation rejects invalid names, blank content, duplicates, and missing ids',
    () async {
      await expectLater(
        () => store.save(name: '   ', content: 'A => 甲'),
        throwsA(GlossaryLibraryError.invalid),
      );
      await expectLater(
        () => store.save(name: 'a' * 65, content: 'A => 甲'),
        throwsA(GlossaryLibraryError.invalid),
      );
      await expectLater(
        () => store.save(name: 'Bad\nName', content: 'A => 甲'),
        throwsA(GlossaryLibraryError.invalid),
      );
      await expectLater(
        () => store.save(name: 'Valid', content: '   '),
        throwsA(GlossaryLibraryError.invalid),
      );
      await store.save(name: 'Novel', content: 'Hero => 主角');
      await expectLater(
        () => store.save(name: 'novel', content: 'Hero => 英雄'),
        throwsA(GlossaryLibraryError.duplicate),
      );
      await expectLater(
        () => store.save(
          id: '00000000000000000000000000000000',
          name: 'Missing',
          content: 'A => 甲',
        ),
        throwsA(GlossaryLibraryError.notFound),
      );
      await expectLater(
        () => store.delete('00000000000000000000000000000000'),
        throwsA(GlossaryLibraryError.notFound),
      );
    },
  );

  test(
    'corrupt JSON or unsupported version throws unavailable without overwriting',
    () async {
      await storeFile.writeAsString('{not valid json');
      await expectLater(store.list, throwsA(GlossaryLibraryError.unavailable));
      expect(await storeFile.readAsString(), '{not valid json');

      final badVersion = jsonEncode({'version': 99, 'libraries': []});
      await storeFile.writeAsString(badVersion);
      await expectLater(
        () => store.save(name: 'Test', content: 'A => 甲'),
        throwsA(GlossaryLibraryError.unavailable),
      );
      expect(await storeFile.readAsString(), badVersion);
    },
  );

  test(
    'analyzeGlossaryMerge and mergeLockedGlossary handle conflicts, aliases, separators, and notes',
    () {
      const current =
          'Alice => 爱丽丝\n'
          'Bob / Robert = 鲍勃\n'
          'Keep tone formal\n'
          'Unique => 唯一';
      const incoming =
          'alice：阿丽丝\n'
          'Robert => 鲍勃\n'
          'Charlie => 查理\n'
          'Keep tone formal\n'
          'Preserve punctuation';

      final preview = analyzeGlossaryMerge(
        current: current,
        incoming: incoming,
      );
      expect(preview.addedEntries, 1);
      expect(preview.unchangedEntries, 1);
      expect(preview.addedNotes, 1);
      expect(preview.conflicts.length, 1);
      expect(preview.conflicts.single.source, 'alice');
      expect(preview.conflicts.single.currentTarget, '爱丽丝');
      expect(preview.conflicts.single.incomingTarget, '阿丽丝');

      final kept = mergeLockedGlossary(
        current: current,
        incoming: incoming,
        mode: GlossaryMergeMode.mergeKeepCurrent,
      );
      expect(kept, contains('Alice => 爱丽丝'));
      expect(kept, isNot(contains('阿丽丝')));
      expect(kept, contains('Charlie => 查理'));
      expect(kept, contains('Unique => 唯一'));
      expect(kept, contains('Keep tone formal'));
      expect(kept, contains('Preserve punctuation'));

      final preferred = mergeLockedGlossary(
        current: current,
        incoming: incoming,
        mode: GlossaryMergeMode.mergePreferIncoming,
      );
      expect(preferred, isNot(contains('Alice => 爱丽丝')));
      expect(preferred, contains('alice => 阿丽丝'));
      expect(preferred, contains('Bob / Robert = 鲍勃'));
      expect(preferred, contains('Charlie => 查理'));
      expect(preferred, contains('Unique => 唯一'));
      expect(preferred, contains('Keep tone formal'));
      expect(preferred, contains('Preserve punctuation'));

      final replaced = mergeLockedGlossary(
        current: current,
        incoming: incoming,
        mode: GlossaryMergeMode.replace,
      );
      expect(replaced, incoming);
    },
  );

  test(
    'partial alias override preserves unaffected aliases and duplicate incoming keys obey last-wins',
    () {
      const current = 'Jon | Snow => 琼恩\nAlice => 爱丽丝';
      const incoming = 'Jon => 乔恩';
      final preview = analyzeGlossaryMerge(
        current: current,
        incoming: incoming,
      );
      expect(preview.conflicts.single.source, 'Jon');
      final preferred = mergeLockedGlossary(
        current: current,
        incoming: incoming,
        mode: GlossaryMergeMode.mergePreferIncoming,
      );
      expect(preferred, contains('Snow => 琼恩'));
      expect(preferred, contains('Jon => 乔恩'));
      expect(preferred, contains('Alice => 爱丽丝'));

      final overlapPreview = analyzeGlossaryMerge(
        current: 'Jon => 琼恩',
        incoming: 'Jon | Snow => 琼恩',
      );
      expect(overlapPreview.addedEntries, 1);
      expect(overlapPreview.unchangedEntries, 1);
      expect(overlapPreview.conflicts, isEmpty);

      final overlapKept = mergeLockedGlossary(
        current: 'Jon => 琼恩',
        incoming: 'Jon | Snow => 琼恩',
        mode: GlossaryMergeMode.mergeKeepCurrent,
      );
      expect(overlapKept, contains('Jon => 琼恩'));
      expect(overlapKept, contains('Snow => 琼恩'));

      final dupPreview = analyzeGlossaryMerge(
        current: '',
        incoming: 'Beta => 乙\nBeta => 丙',
      );
      expect(dupPreview.addedEntries, 1);
      final dupKept = mergeLockedGlossary(
        current: 'Alpha => 甲',
        incoming: 'Beta => 乙\nBeta => 丙',
        mode: GlossaryMergeMode.mergeKeepCurrent,
      );
      expect(dupKept, isNot(contains('Beta => 乙')));
      expect(dupKept, contains('Beta => 丙'));
    },
  );
}

import 'package:epub_translator_flutter/features/translation/presentation/pages/translation_manual_review_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, String> _paragraph(
  String id,
  String source, {
  String chapter = 'first.xhtml',
  bool inline = false,
}) => {
  'chapter': chapter,
  'key': '$chapter\u0000$id',
  'id': id,
  'sourceHtml': '<p>$source</p>',
  'beforeHtml': inline ? '<p><em>Draft</em> $id</p>' : '<p>Draft $id</p>',
};

Future<void> _open(WidgetTester tester) async {
  await tester.pumpWidget(
    MaterialApp(
      home: TranslationManualReviewPage(
        blocks: [
          _paragraph('a', 'Tea first'),
          _paragraph('b', 'Tea checked'),
          _paragraph('c', 'Water'),
          _paragraph('d', 'Tea inline', inline: true),
          _paragraph('e', 'Tea elsewhere', chapter: 'second.xhtml'),
        ],
        reviewed: const {'first.xhtml\u0000b'},
        edits: const {'first.xhtml\u0000b': '<p>Edited tea</p>'},
        isChinese: false,
      ),
    ),
  );
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label).last;
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _narrowScope(WidgetTester tester) async {
  await _tap(tester, 'All chapters');
  await _tap(tester, 'first.xhtml');
  await tester.enterText(find.byType(TextField), 'TEA');
  await tester.pump(const Duration(milliseconds: 250));
  await _tap(tester, 'All paragraphs');
  await _tap(tester, 'Not reviewed');
}

void main() {
  testWidgets(
    'status, chapter and search intersect and respond to confirmation and undo',
    (tester) async {
      await _open(tester);
      await _narrowScope(tester);
      expect(find.text('Tea first'), findsOneWidget);
      expect(find.text('Tea inline'), findsOneWidget);
      expect(find.text('Tea checked'), findsNothing);
      expect(find.text('Tea elsewhere'), findsNothing);
      expect(find.text('Water'), findsNothing);
      await _tap(tester, 'Tea first');
      await _tap(tester, 'I checked this paragraph against the source');
      expect(find.text('Tea first'), findsNothing);
      await _tap(tester, 'Not reviewed');
      await _tap(tester, 'Human-reviewed');
      expect(find.text('Tea first'), findsOneWidget);
      expect(find.text('Tea checked'), findsOneWidget);
      expect(find.text('Tea inline'), findsNothing);
      await _tap(tester, 'Human-reviewed');
      await _tap(tester, 'Edited');
      expect(find.text('Tea first'), findsNothing);
      await _tap(tester, 'Tea checked');
      await _tap(tester, 'Undo manual edit');
      expect(find.text('No matching results.'), findsOneWidget);
      await _tap(tester, 'Edited');
      await _tap(tester, 'All paragraphs');
      expect(find.text('b · Not reviewed'), findsOneWidget);
      expect(find.text('a · Human-reviewed'), findsOneWidget);
    },
  );

  testWidgets(
    'advance wraps in scope, rejects invalid replacements, and stops at completion',
    (tester) async {
      await _open(tester);
      await _narrowScope(tester);
      await _tap(tester, 'Tea inline');
      await _tap(tester, 'Edit paragraph');
      final dialogFields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(dialogFields.first, 'missing');
      await tester.enterText(dialogFields.last, 'Revised');
      await _tap(tester, 'Save & next pending');
      expect(find.textContaining('must appear exactly once'), findsOneWidget);
      await tester.enterText(dialogFields.first, 'Draft');
      await _tap(tester, 'Save & next pending');
      expect(
        tester.widget<TextField>(dialogFields).controller!.text,
        'Draft a',
      );
      await tester.enterText(dialogFields, 'First revised');
      await _tap(tester, 'Save & next pending');
      expect(find.byType(AlertDialog), findsNothing);
      expect(
        find.text('No pending paragraphs in this selection.'),
        findsOneWidget,
      );
      expect(find.text('No matching results.'), findsOneWidget);
      await _tap(tester, 'Not reviewed');
      await _tap(tester, 'Edited');
      expect(find.text('a · Edited'), findsOneWidget);
      expect(find.text('d · Edited'), findsOneWidget);
      expect(
        find.text('3 paragraphs; 3 human-reviewed, 3 edited.'),
        findsOneWidget,
      );
    },
  );
}

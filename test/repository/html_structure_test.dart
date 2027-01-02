import 'package:epub_translator_flutter/features/translation/infrastructure/repositories/epub_translation_repository.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/translation_quality.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('strict HTML structure lock', () {
    test('accepts translated text when tags and attributes match', () {
      expect(
        EpubTranslationRepository.htmlStructureMatchesForTest(
          sourceHtml:
              '<p class="lead" id="p1">Hello <a href="#fn1" class="ref">[1]</a> <em>world</em>.</p>',
          translatedHtml:
              '<p id="p1" class="lead">你好 <a class="ref" href="#fn1">[1]</a> <em>世界</em>。</p>',
        ),
        isTrue,
      );
    });

    test('rejects changed tags and attributes', () {
      expect(
        EpubTranslationRepository.htmlStructureMatchesForTest(
          sourceHtml:
              '<p class="lead">Hello <a href="#fn1">[1]</a> <em>world</em>.</p>',
          translatedHtml:
              '<p class="changed">你好 <span>[1]</span> <em>世界</em>。</p>',
        ),
        isFalse,
      );
    });

    test('rebuilds translated text into the original HTML skeleton', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml: '<p class="lead" id="p1">Hello <em>world</em>.</p>',
        translatedHtml:
            '<div><p class="other" id="p1">你好 <em>世界</em>。</p></div>',
      );

      expect(locked, '<p class="lead" id="p1">你好 <em>世界</em>。</p>');
    });

    test(
      'removes emptied inline emphasis after rebuilding a folded translation',
      () {
        final String
        locked = EpubTranslationRepository.lockHtmlStructureForTest(
          sourceHtml:
              '<p>Some of the <i class="calibre3">agri deserti,</i> or deserted farms were brought back.</p>',
          translatedHtml: '<p>部分荒废农地重新开垦利用。</p>',
        );

        expect(locked, '<p>部分荒废农地重新开垦利用。</p>');
        expect(locked, isNot(contains('<i')));
      },
    );

    test('folded audited term translation passes residual check after lock', () {
      const String sourceHtml =
          '<p class="noindent">Some of the <i class="calibre3">agri deserti,</i> or deserted farms were brought back into production.</p>';
      const String modelHtml = '<p class="noindent">部分荒废农地被重新开垦利用。</p>';
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml: sourceHtml,
        translatedHtml: modelHtml,
      );
      expect(locked, isNot(contains('<i')));
      expect(
        TranslationQuality.findSuspiciousHtmlResidual(
          sourceHtml: sourceHtml,
          translatedHtml: locked,
          targetLanguage: 'Chinese',
        ),
        isNull,
      );
    });

    test('keeps original links when the model removes footnote anchors', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml: '<p>See <a href="#note-1" id="ref-1">[1]</a>.</p>',
        translatedHtml: '<p>参见[1]。</p>',
      );

      expect(locked, contains('href="#note-1"'));
      expect(locked, contains('id="ref-1"'));
      expect(locked, contains('<a href="#note-1" id="ref-1">[1]</a>'));
      expect(locked, '<p>参见[1]。<a href="#note-1" id="ref-1">[1]</a></p>');
    });

    test('restores a cross-file body marker moved outside its anchor', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p>Source<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref">*</span></a></p>',
        translatedHtml:
            '<p>译文*<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref"></span></a></p>',
      );

      expect(
        locked,
        '<p>译文<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref">*</span></a></p>',
      );
      expect('*'.allMatches(locked), hasLength(1));
    });

    test('keeps a fullwidth star beside an empty protected anchor', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p>Source<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref">*</span></a></p>',
        translatedHtml:
            '<p>译文＊<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref"></span></a></p>',
      );

      expect(
        locked,
        '<p>译文＊<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref">*</span></a></p>',
      );
    });

    test('keeps a Chinese numeral beside an empty protected anchor', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p>Source<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref">1</span></a></p>',
        translatedHtml:
            '<p>译文一<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref"></span></a></p>',
      );

      expect(
        locked,
        '<p>译文一<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref">1</span></a></p>',
      );
    });

    test('keeps nonliteral marker variants beside an empty protected anchor', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p>Body *<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref">*</span></a></p>',
        translatedHtml:
            '<p>正文*＊<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref"></span></a></p>',
      );

      expect(
        locked,
        '<p>正文*＊<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref">*</span></a></p>',
      );
    });

    test('removes only the marker adjacent to an empty protected anchor', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p>Body＊<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref">*</span></a></p>',
        translatedHtml:
            '<p>正文＊*<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref"></span></a></p>',
      );

      expect(
        locked,
        '<p>正文＊<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref">*</span></a></p>',
      );
    });

    test('does not remove a source body symbol beside an empty protected anchor', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p>Body＊<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref">*</span></a></p>',
        translatedHtml:
            '<p>正文＊<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref"></span></a></p>',
      );

      expect(
        locked,
        '<p>正文＊<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"><span class="footnote_ref">*</span></a></p>',
      );
    });

    test('keeps an eleven marker variant beside its empty protected anchor', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p>Body<a href="chapter-fn.xhtml#footnote_11" id="footnote_ref_11"><span class="footnote_ref">11</span></a></p>',
        translatedHtml:
            '<p>正文十一<a href="chapter-fn.xhtml#footnote_11" id="footnote_ref_11"><span class="footnote_ref"></span></a></p>',
      );

      expect(
        locked,
        '<p>正文十一<a href="chapter-fn.xhtml#footnote_11" id="footnote_ref_11"><span class="footnote_ref">11</span></a></p>',
      );
    });

    test('keeps Chinese body text beside an empty numeric anchor', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p>First<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1">1</a></p>',
        translatedHtml:
            '<p>第一<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"></a></p>',
      );

      expect(
        locked,
        '<p>第一<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1">1</a></p>',
      );
    });

    test('keeps bracketed body prose beside an empty bracketed anchor', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p>Body [important]<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1">[1]</a></p>',
        translatedHtml:
            '<p>正文[重要]<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"></a></p>',
      );

      expect(
        locked,
        '<p>正文[重要]<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1">[1]</a></p>',
      );
    });

    test('protects a cross-file footnote anchor by its reference id', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p>Source<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1">*</a></p>',
        translatedHtml:
            '<p>译文*<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1"></a></p>',
      );

      expect(
        locked,
        '<p>译文<a href="chapter-fn.xhtml#footnote_1" id="footnote_ref_1">*</a></p>',
      );
    });

    test('protects a class-marked cross-file footnote anchor without an id', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p>Source<a href="chapter-fn.xhtml#footnote_1"><span class="footnote_ref">*</span></a></p>',
        translatedHtml:
            '<p>译文*<a href="chapter-fn.xhtml#footnote_1"><span class="footnote_ref"></span></a></p>',
      );

      expect(
        locked,
        '<p>译文<a href="chapter-fn.xhtml#footnote_1"><span class="footnote_ref">*</span></a></p>',
      );
    });

    test('moves translated prose out of a doc-backlink marker', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink"><span class="footnote_num">*</span></a> Original quotation.</p>',
        translatedHtml:
            '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink"><span class="footnote_num">* 译后引文</span></a></p>',
      );

      expect(
        locked,
        '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink"><span class="footnote_num">*</span></a>译后引文</p>',
      );
      expect(
        locked,
        isNot(contains('<span class="footnote_num">* 译后引文</span>')),
      );
    });

    test('moves overflow prose out of a structurally matching doc-backlink', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink"><span class="footnote_num">*</span></a></p>',
        translatedHtml:
            '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink"><span class="footnote_num">* 译后引文</span></a></p>',
      );

      expect(
        locked,
        '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink"><span class="footnote_num">*</span></a>译后引文</p>',
      );
    });

    test('keeps nested overflow text without moving model nodes', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink"><span class="footnote_num">*</span></a></p>',
        translatedHtml:
            '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink"><span class="footnote_num">*</span><i>译后</i><span>引文</span></a></p>',
      );

      expect(
        locked,
        '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink"><span class="footnote_num">*</span></a>译后引文</p>',
      );
      expect(locked, isNot(contains('<i>')));
    });

    test('keeps nested overflow text when source has following prose', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p><a href="chapter.xhtml#ref" role="doc-backlink"><span>*</span></a> Original.</p>',
        translatedHtml:
            '<p><a href="chapter.xhtml#ref" role="doc-backlink"><span>*</span><i>译后</i><span>引文</span></a></p>',
      );

      expect(
        locked,
        '<p><a href="chapter.xhtml#ref" role="doc-backlink"><span>*</span></a>译后引文</p>',
      );
    });

    test('keeps translated body slots while placing overflow in source text', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p><a href="chapter.xhtml#ref" role="doc-backlink"><span>*</span></a> First <em>second</em>.</p>',
        translatedHtml:
            '<p><a href="chapter.xhtml#ref" role="doc-backlink"><span>*译后</span></a> Translated <em>第二</em>.</p>',
      );

      expect(
        locked,
        '<p><a href="chapter.xhtml#ref" role="doc-backlink"><span>*</span></a>译后 Translated <em>第二</em>.</p>',
      );
    });

    test('extracts safe overflow text without model element nodes', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p><a href="chapter.xhtml#ref" role="doc-backlink"><span>*</span></a> Original.</p>',
        translatedHtml:
            '<p><a href="chapter.xhtml#ref" role="doc-backlink"><span>*</span><i>译后</i><span>引文</span></a></p>',
      );

      expect(locked, contains('译后引文'));
      expect(locked, isNot(contains('<i>')));
      expect(locked, isNot(contains('<span>引文</span>')));
    });

    test('drops unsafe overflow elements while keeping safe text', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p><a href="chapter.xhtml#ref" role="doc-backlink"><span>*</span></a> Original.</p>',
        translatedHtml:
            '<p><a href="chapter.xhtml#ref" role="doc-backlink"><span>*</span><script>alert(1)</script><img onerror="x">安全文本</a></p>',
      );

      expect(locked, contains('安全文本'));
      expect(locked, isNot(contains('<script')));
      expect(locked, isNot(contains('<img')));
      expect(locked, isNot(contains('onerror')));
      expect(locked, isNot(contains('alert(1)')));
    });

    test('keeps a word boundary between overflow and following text', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p><a href="chapter.xhtml#ref" role="doc-backlink"><span>*</span></a> quotation</p>',
        translatedHtml:
            '<p><a href="chapter.xhtml#ref" role="doc-backlink"><span>* Translated</span></a> quotation</p>',
      );

      expect(locked, contains('Translated quotation'));
      expect(locked, isNot(contains('Translatedquotation')));
    });

    test('keeps only prose explicitly moved out of a protected-only anchor', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink"><span class="footnote_num">*</span></a></p>',
        translatedHtml:
            '<p>unexpected<a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink"><span class="footnote_num">* 译后引文</span></a></p>',
      );

      expect(
        locked,
        '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink"><span class="footnote_num">*</span></a>译后引文</p>',
      );
    });

    test('keeps the inserted overflow instead of an identical outside text', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink"><span class="footnote_num">*</span></a></p>',
        translatedHtml:
            '<p>译后引文<a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink"><span class="footnote_num">* 译后引文</span></a></p>',
      );

      expect(
        locked,
        '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink"><span class="footnote_num">*</span></a>译后引文</p>',
      );
    });

    test('keeps a role-only backlink marker when no text slot can accept prose', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink">*</a></p>',
        translatedHtml:
            '<p>译后<a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink"></a>引文</p>',
      );

      expect(
        locked,
        '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink">*</a></p>',
      );
    });

    test('keeps prose-bearing doc-backlinks translatable', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink">Back to text</a></p>',
        translatedHtml:
            '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink">返回正文</a></p>',
      );

      expect(
        locked,
        '<p><a href="Chapter.xhtml#footnote_ref_1" role="doc-backlink">返回正文</a></p>',
      );
    });

    for (final String attribute in <String>[
      'role="doc-noteref"',
      'epub:type="noteref"',
    ]) {
      test('keeps prose-bearing noteref links translatable: $attribute', () {
        final String locked =
            EpubTranslationRepository.lockHtmlStructureForTest(
              sourceHtml:
                  '<p><a href="#note-1" $attribute>Read the note</a></p>',
              translatedHtml: '<p><a href="#note-1" $attribute>阅读注释</a></p>',
            );

        expect(locked, '<p><a href="#note-1" $attribute>阅读注释</a></p>');
      });
    }

    test('keeps prose-bearing class-marked cross-file links translatable', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p><a href="chapter-fn.xhtml#footnote_1"><span class="footnote_ref">See note</span></a></p>',
        translatedHtml:
            '<p><a href="chapter-fn.xhtml#footnote_1"><span class="footnote_ref">参见注释</span></a></p>',
      );

      expect(
        locked,
        '<p><a href="chapter-fn.xhtml#footnote_1"><span class="footnote_ref">参见注释</span></a></p>',
      );
    });

    for (final String role in <String>[' doc-backlink ', 'link doc-backlink']) {
      test('protects a marker when role tokens include doc-backlink: $role', () {
        final String
        locked = EpubTranslationRepository.lockHtmlStructureForTest(
          sourceHtml:
              '<p>Source<a href="Chapter.xhtml#footnote_ref_1" role="$role">*</a></p>',
          translatedHtml:
              '<p>译文*<a href="Chapter.xhtml#footnote_ref_1" role="$role"></a></p>',
        );

        expect(
          locked,
          '<p>译文<a href="Chapter.xhtml#footnote_ref_1" role="$role">*</a></p>',
        );
      });
    }

    test('restores protected footnote marker text when structure matches', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml: '<p>See <a href="#note-1" id="ref-1">[1]</a>.</p>',
        translatedHtml: '<p>参见<a href="#note-1" id="ref-1">[一]</a>。</p>',
      );

      expect(locked, '<p>参见<a href="#note-1" id="ref-1">[1]</a>。</p>');
    });

    test(
      'keeps translated-looking body text when rebuilding original anchors',
      () {
        final String locked =
            EpubTranslationRepository.lockHtmlStructureForTest(
              sourceHtml: '<p>See <a href="#note-1" id="ref-1">[1]</a>.</p>',
              translatedHtml: '<p>参见[一]。</p>',
            );

        expect(locked, '<p>参见[一]。<a href="#note-1" id="ref-1">[1]</a></p>');
      },
    );

    test('restores protected marker text when rebuilding same text slots', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml: '<p>See <a href="#note-1" id="ref-1">[1]</a>.</p>',
        translatedHtml: '<div>参见 <a href="#note-1" id="ref-1">[一]</a>。</div>',
      );

      expect(locked, '<p>参见 <a href="#note-1" id="ref-1">[1]</a>。</p>');
    });

    test('does not protect ordinary paragraph ids as translatable text', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml: '<p id="p1">Hello <em>world</em>.</p>',
        translatedHtml: '<p id="p1">你好世界。</p>',
      );

      expect(locked, '<p id="p1">你好世界。<em></em></p>');
    });

    test('does not restore ordinary hyperlink text', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml: '<p>Visit <a href="https://example.test">the site</a>.</p>',
        translatedHtml: '<p>访问 <a href="https://example.test">这个网站</a>。</p>',
      );

      expect(locked, '<p>访问 <a href="https://example.test">这个网站</a>。</p>');
    });

    test('does not protect an ordinary cross-file hyperlink', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p>Visit <a href="chapter-2.xhtml#section-1">the next section</a>.</p>',
        translatedHtml: '<p>访问<a href="chapter-2.xhtml#section-1">下一节</a>。</p>',
      );

      expect(locked, '<p>访问<a href="chapter-2.xhtml#section-1">下一节</a>。</p>');
    });

    test('restores short pagebreak markers when structure matches', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p>Before <span epub:type="pagebreak" role="doc-pagebreak">12</span> after.</p>',
        translatedHtml:
            '<p>Before <span epub:type="pagebreak" role="doc-pagebreak">twelve</span> after.</p>',
      );

      expect(
        locked,
        '<p>Before <span epub:type="pagebreak" role="doc-pagebreak">12</span> after.</p>',
      );
    });

    test('does not restore pagebreak text when it contains body prose', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml:
            '<p><span epub:type="pagebreak" role="doc-pagebreak">This was not a page number but a full sentence with several English words.</span></p>',
        translatedHtml:
            '<p><span epub:type="pagebreak" role="doc-pagebreak">Translated body prose.</span></p>',
      );

      expect(locked, contains('Translated body prose.'));
      expect(locked, isNot(contains('This was not a page number')));
    });

    test('does not restore translatable footnote body text', () {
      final String locked = EpubTranslationRepository.lockHtmlStructureForTest(
        sourceHtml: '<p epub:type="footnote">Original note.</p>',
        translatedHtml: '<p epub:type="footnote">译注。</p>',
      );

      expect(locked, '<p epub:type="footnote">译注。</p>');
    });
  });
}

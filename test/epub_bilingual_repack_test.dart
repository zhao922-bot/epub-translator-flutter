import 'package:epub_translator_flutter/features/translation/domain/models/inspected_chapter.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/epub_repacker.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/proper_name_normalizer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

InspectedChapter _chapter({
  required String path,
  required String originalHtml,
  required List<ExtractedBlock> blocks,
}) {
  return InspectedChapter(
    path: path,
    title: 'chapter',
    body: 'chapter',
    originalHtml: originalHtml,
    blocks: blocks,
    category: ChapterCategory.content,
    recommendedForTranslation: true,
    includeInTranslation: true,
  );
}

void main() {
  for (final bilingual in [false, true]) {
    test(
      'inline paragraph output matches the full glossary path (bilingual=$bilingual)',
      () {
        const samples = [
          (
            '<p id="h1"><em lang="en">A &amp; B</em> met <strong>C</strong>.</p>',
            '<p id="h1"><em lang="en">甲 &amp; 乙</em>碰到了<strong>丙</strong>。</p>',
          ),
          (
            '<p class="lead"><span class="dropcap">T</span><span class="smallcaps">HE</span> boat.</p>',
            '<p class="lead"><span class="dropcap">T</span><span class="smallcaps">小船</span>靠岸了。</p>',
          ),
          (
            '<p><a id="a1" name="ref" href="#h1">Heading</a>. <i>Text.</i></p>',
            '<p><a id="a1" name="ref" href="#h1">标题</a>。 <i lang="en">Text.</i></p>',
          ),
          (
            '<p><b>Water</b> <span>and sky</span>.</p>',
            '<p><b>&#x6C34;</b>\u00a0 <span>天 &lt; &amp; &gt;  空</span>。</p>',
          ),
          (
            '<p xml:lang="en">Hello <a href="https://example.com/?a=1&amp;b=2">there.</a></p>',
            '<p xml:lang="en">你好 <a href="https://example.com/?a=1&amp;b=2">世界。</a></p>',
          ),
        ];
        String render({
          String glossary = '',
        }) => EpubRepacker().renderTranslatedChapter(
          chapter: _chapter(
            path: 'inline.xhtml',
            originalHtml:
                '<html lang="en"><body>${samples.map((s) => s.$1).join("\n")}</body></html>',
            blocks: [
              for (final (i, pair) in samples.indexed)
                ExtractedBlock(
                  id: 'b$i',
                  tagName: 'p',
                  sourceHtml: pair.$1,
                  sourceText: 'Source $i',
                  translatedHtml: pair.$2,
                ),
            ],
          ),
          bilingual: bilingual,
          lockedGlossary: glossary,
        );
        final output = render();
        expect(output, render(glossary: 'Adam Smith => 亚当·斯密'));
        final doc = html_parser.parse(output);
        expect(doc.querySelectorAll('#a1'), hasLength(1));
        expect(doc.querySelectorAll('a[name="ref"]'), hasLength(1));
        expect(
          doc.querySelectorAll('em').last.attributes['lang'],
          startsWith('zh'),
        );
        expect(doc.querySelectorAll('i').last.attributes['lang'], 'en');
        expect(doc.querySelectorAll('.lead').last.text, '小船靠岸了。');
      },
    );

    test(
      'plain and entity-encoded paragraphs render identically (bilingual=$bilingual)',
      () {
        const source = [
          '<p id="p-1">An &amp; B.</p>',
          '<p>Two  spaces.</p>',
          '<p class="keep"><a href="#p-1">Return</a></p>',
          '<p id="fallback">Original.</p>',
        ];
        String render(String initial) => EpubRepacker().renderTranslatedChapter(
          chapter: _chapter(
            path: 'chapter.xhtml',
            originalHtml:
                '<html lang="en"><body>${source.join("\n<!-- separator -->\n")}</body></html>',
            blocks: [
              for (final (i, translated) in [
                '<p id="p-1">$initial文  🫧。</p>',
                '<p>  $initial文\n二。 </p>',
                '<p class="keep"><a href="#p-1">返回</a></p>',
                '<p id="fallback">Original.</p>',
              ].indexed)
                ExtractedBlock(
                  id: 'block$i',
                  tagName: 'p',
                  sourceHtml: source[i],
                  sourceText: 'Paragraph $i',
                  translatedHtml: translated,
                ),
            ],
          ),
          bilingual: bilingual,
          degradedBlockIds: {
            EpubRepacker.degradedKeyForBlock(
              chapterPath: 'chapter.xhtml',
              blockId: 'block3',
            ),
          },
        );
        final result = render('译');
        expect(result, render('&#x8BD1;'));
        final doc = html_parser.parse(result);
        expect(doc.querySelectorAll('#p-1'), hasLength(1));
        expect(
          doc.querySelectorAll('a[href="#p-1"]'),
          hasLength(bilingual ? 2 : 1),
        );
        final translated = doc
            .querySelectorAll('p')
            .firstWhere((p) => p.text.contains('🫧'));
        expect(translated.attributes['lang'], startsWith('zh'));
        expect(
          translated.attributes['xml:lang'],
          translated.attributes['lang'],
        );
        expect(translated.attributes['id'], bilingual ? null : 'p-1');
        expect(
          translated.attributes['data-translation'],
          bilingual ? 'true' : null,
        );
        expect(translated.text, '译文  🫧。');
        expect(result, contains('UNTRANSLATED'));
        expect('<!-- separator -->'.allMatches(result), hasLength(3));
      },
    );
  }

  group('bilingual repack', () {
    test('table cell translation keeps its td wrapper', () {
      const String source =
          '<html><body><table><tr>'
          '<td class="line"><p>Cell one</p></td>'
          '</tr></table></body></html>';
      final String output = EpubRepacker().renderTranslatedChapter(
        chapter: _chapter(
          path: 'text/ch.xhtml',
          originalHtml: source,
          blocks: const <ExtractedBlock>[
            ExtractedBlock(
              id: 'td-1',
              tagName: 'td',
              sourceHtml: '<td class="line"><p>Cell one</p></td>',
              sourceText: 'Cell one',
              translatedHtml: '<p>单元格一</p>',
            ),
          ],
        ),
        bilingual: true,
        targetLanguage: 'Chinese',
      );
      final dom.Document document = html_parser.parse(output);
      final List<dom.Element> rows = document.querySelectorAll('tr');
      expect(rows, hasLength(1));
      final dom.Element row = rows.first;
      // No bare translation text directly under <tr>: the translation must
      // live inside the original <td>, preserving the table grid.
      final Iterable<dom.Text> bareText = row.nodes.whereType<dom.Text>().where(
        (dom.Text node) => node.text.trim().isNotEmpty,
      );
      expect(bareText, isEmpty);
      final List<dom.Element> cells = row.querySelectorAll('td');
      expect(cells, hasLength(1));
      expect(cells[0].text, contains('Cell one'));
      final translation = cells[0].querySelector('[data-translation="true"]')!;
      expect(translation.text, contains('单元格一'));
    });

    test('table cell translation keeps td when the model returns one', () {
      const String source =
          '<html><body><table><tr>'
          '<td class="line"><p>Cell one</p></td>'
          '</tr></table></body></html>';
      final String output = EpubRepacker().renderTranslatedChapter(
        chapter: _chapter(
          path: 'text/ch.xhtml',
          originalHtml: source,
          blocks: const <ExtractedBlock>[
            ExtractedBlock(
              id: 'td-1',
              tagName: 'td',
              sourceHtml: '<td class="line"><p>Cell one</p></td>',
              sourceText: 'Cell one',
              translatedHtml: '<td><p>单元格一</p></td>',
            ),
          ],
        ),
        bilingual: true,
        targetLanguage: 'Chinese',
      );
      final dom.Document document = html_parser.parse(output);
      final List<dom.Element> cells = document.querySelectorAll('tr td');
      expect(cells, hasLength(1));
      expect(
        cells.single.querySelector('[data-translation="true"]')!.text,
        contains('单元格一'),
      );
    });

    test('translation paragraphs are marked and visually distinguished', () {
      const String source = '<html><body><p>Hello world</p></body></html>';
      final String output = EpubRepacker().renderTranslatedChapter(
        chapter: _chapter(
          path: 'text/ch.xhtml',
          originalHtml: source,
          blocks: const <ExtractedBlock>[
            ExtractedBlock(
              id: 'p-1',
              tagName: 'p',
              sourceHtml: '<p>Hello world</p>',
              sourceText: 'Hello world',
              translatedHtml: '<p>你好世界</p>',
            ),
          ],
        ),
        bilingual: true,
        targetLanguage: 'Chinese',
      );
      final dom.Document document = html_parser.parse(output);
      final List<dom.Element> translations = document.querySelectorAll(
        '[data-translation="true"]',
      );
      expect(translations, isNotEmpty);
      expect(translations.first.text, contains('你好世界'));
      // The injected compatibility CSS must actually style the marker.
      expect(output, contains('[data-translation="true"]'));
    });

    test('bilingual mode does not relabel the root language', () {
      const String source =
          '<html lang="en" xml:lang="en"><body><p>Hello world</p></body></html>';
      final String output = EpubRepacker().renderTranslatedChapter(
        chapter: _chapter(
          path: 'text/ch.xhtml',
          originalHtml: source,
          blocks: const <ExtractedBlock>[
            ExtractedBlock(
              id: 'p-1',
              tagName: 'p',
              sourceHtml: '<p>Hello world</p>',
              sourceText: 'Hello world',
              translatedHtml: '<p>你好世界</p>',
            ),
          ],
        ),
        bilingual: true,
        targetLanguage: 'Chinese',
      );
      final dom.Document document = html_parser.parse(output);
      // Source keeps its original language...
      expect(document.documentElement?.attributes['lang'], 'en');
      // ...while translation blocks carry the target language.
      final List<dom.Element> translations = document.querySelectorAll(
        '[data-translation="true"]',
      );
      expect(translations, isNotEmpty);
      for (final dom.Element element in translations) {
        expect(element.attributes['lang'], 'zh-CN');
      }
    });

    test('non-bilingual mode still labels the root language', () {
      const String source = '<html><body><p>Hello world</p></body></html>';
      final String output = EpubRepacker().renderTranslatedChapter(
        chapter: _chapter(
          path: 'text/ch.xhtml',
          originalHtml: source,
          blocks: const <ExtractedBlock>[
            ExtractedBlock(
              id: 'p-1',
              tagName: 'p',
              sourceHtml: '<p>Hello world</p>',
              sourceText: 'Hello world',
              translatedHtml: '<p>你好世界</p>',
            ),
          ],
        ),
        bilingual: false,
        targetLanguage: 'Chinese',
      );
      final dom.Document document = html_parser.parse(output);
      expect(document.documentElement?.attributes['lang'], 'zh-CN');
    });

    test('bilingual mode never rewrites the source paragraph', () {
      final ProperNameBookState state = ProperNameNormalizer.bookState();
      const String source =
          '<html><body><p>Adam Smith wrote the book.</p></body></html>';

      String render(String translated) {
        return EpubRepacker().renderTranslatedChapter(
          chapter: _chapter(
            path: 'text/ch.xhtml',
            originalHtml: source,
            blocks: <ExtractedBlock>[
              ExtractedBlock(
                id: 'p-1',
                tagName: 'p',
                sourceHtml: '<p>Adam Smith wrote the book.</p>',
                sourceText: 'Adam Smith wrote the book.',
                translatedHtml: translated,
              ),
            ],
          ),
          bilingual: true,
          targetLanguage: 'Chinese',
          lockedGlossary: 'Adam Smith => 亚当·斯密',
          properNameState: state,
        );
      }

      final String output = render('<p>Adam Smith 写了这本书。</p>');
      // The source paragraph must stay byte-identical: the normalizer only
      // ever sees the translation.
      expect(output, contains('<p>Adam Smith wrote the book.</p>'));
      expect(output, isNot(contains('亚当·斯密（Adam Smith） wrote the book')));
      // The translation takes the first-occurrence gloss (the space
      // after the name comes from the model-supplied translation text).
      expect(output, contains('亚当·斯密（Adam Smith） 写了这本书'));

      // The book state advanced on the translation hit only, so a later
      // chapter renders the now-known name without a gloss.
      final String output2 = render('<p>Adam Smith 写了第二章。</p>');
      expect(output2, contains('亚当·斯密 写了第二章'));
      expect(output2, isNot(contains('亚当·斯密（Adam Smith） 写了第二章')));
    });

    test('illegal tr child keeps its translation in place', () {
      // `<p>` is not a legal child of `<tr>`; the HTML parser foster-parents
      // it, and the bilingual sanitize step must not displace the
      // translation fragment out of the document.
      const String source =
          '<html><body><table><tr>'
          '<p id="x">hello</p><td><p>Cell one</p></td>'
          '</tr></table></body></html>';
      final String output = EpubRepacker().renderTranslatedChapter(
        chapter: _chapter(
          path: 'text/ch.xhtml',
          originalHtml: source,
          blocks: <ExtractedBlock>[
            ExtractedBlock(
              id: 'td-1',
              tagName: 'td',
              sourceHtml: '<td><p>Cell one</p></td>',
              sourceText: 'Cell one',
              translatedHtml: '<p>单元格一</p>',
            ),
          ],
        ),
        bilingual: true,
        targetLanguage: 'Chinese',
      );
      final dom.Document document = html_parser.parse(output);
      // The translation survived inside a td with the bilingual marker.
      final List<dom.Element> marked = document.querySelectorAll(
        '[data-translation="true"]',
      );
      expect(marked, isNotEmpty);
      expect(marked.map((dom.Element e) => e.text).join(), contains('单元格一'));
    });
  });

  group('TOC label synchronization heuristic', () {
    InspectedChapter translatedChapter() {
      return _chapter(
        path: 'text/ch2.xhtml',
        originalHtml:
            '<html><body><h2>Experiment</h2><p>Body.</p></body></html>',
        blocks: const <ExtractedBlock>[
          ExtractedBlock(
            id: 'h2-1',
            tagName: 'h2',
            sourceHtml: '<h2>Experiment</h2>',
            sourceText: 'Experiment',
            translatedHtml: '<h2>实验</h2>',
          ),
        ],
      );
    }

    test('toc-prefixed class hook does not mark a body chapter as a TOC', () {
      // Regression: `class="toc-entry"` / `class="toclevel1"` used to match
      // the `class="toc` prefix check, so intentional cross-reference prose
      // ("see the experiment section") was rewritten into the chapter title.
      const String ch1Html =
          '<html><body>'
          '<p class="toc-entry">See '
          '<a href="ch2.xhtml">the experiment section</a> for details.</p>'
          '</body></html>';
      final String output = EpubRepacker().synchronizeHtmlTocForTest(
        tocPath: 'text/ch1.xhtml',
        tocHtml: ch1Html,
        chapters: <InspectedChapter>[
          _chapter(
            path: 'text/ch1.xhtml',
            originalHtml: ch1Html,
            blocks: const <ExtractedBlock>[],
          ),
          translatedChapter(),
        ],
      );
      expect(output, contains('the experiment section'));
      expect(output, isNot(contains('>实验</a>')));
    });

    test('whole toc class token still synchronizes labels', () {
      // The legitimate signal — a whole `toc` class token — must keep
      // working: TOC documents get their anchor labels synchronized.
      const String tocHtml =
          '<html><body>'
          '<div class="toc"><a href="ch2.xhtml">old label</a></div>'
          '</body></html>';
      final String output = EpubRepacker().synchronizeHtmlTocForTest(
        tocPath: 'text/toc.xhtml',
        tocHtml: tocHtml,
        chapters: <InspectedChapter>[
          _chapter(
            path: 'text/toc.xhtml',
            originalHtml: tocHtml,
            blocks: const <ExtractedBlock>[],
          ),
          translatedChapter(),
        ],
      );
      expect(output, contains('>实验</a>'));
      expect(output, isNot(contains('old label')));
    });
  });
}

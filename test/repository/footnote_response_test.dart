import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/epub_chapter_translator.dart';
import 'package:epub_translator_flutter/features/translation/domain/planning/footnote_batch_planner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;

import 'repository_fixtures.dart';

void main() {
  group('cross-file footnote response ids', () {
    test('does not retry HTTP 413 for an HTML footnote batch', () async {
      final HtmlFootnotePayloadTooLargeAdapter adapter =
          HtmlFootnotePayloadTooLargeAdapter();
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;

      await expectLater(
        EpubChapterTranslator().translateFootnoteBatchForTest(
          dio: dio,
          config: TranslationConfig.defaults().copyWith(
            apiKey: 'sk-test',
            targetLanguage: 'Chinese',
            maxRetries: 3,
          ),
          references: <FootnoteBlockReference>[
            footnoteReference(0, 'A normal HTML footnote.'),
          ],
        ),
        completion(<String, String>{
          'f0:p-1': footnoteReference(
            0,
            'A normal HTML footnote.',
          ).block.sourceHtml,
        }),
      );

      expect(adapter.requestCount, 1);
    });

    test(
      'degrades timed-out HTML footnote blocks instead of aborting',
      () async {
        final AlwaysReceiveTimeoutAdapter adapter =
            AlwaysReceiveTimeoutAdapter();
        final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
          ..httpClientAdapter = adapter;
        final EpubChapterTranslator translator = EpubChapterTranslator();

        final Map<String, String> translated = await translator
            .translateFootnoteBatchForTest(
              dio: dio,
              config: TranslationConfig.defaults().copyWith(
                apiKey: 'sk-test',
                targetLanguage: 'Chinese',
                maxRetries: 4,
                retryDelaySeconds: 0,
              ),
              references: <FootnoteBlockReference>[
                footnoteReference(0, 'First timed-out note.'),
                footnoteReference(1, 'Second timed-out note.'),
              ],
            );

        expect(translated, <String, String>{
          'f0:p-1': '<p>First timed-out note.</p>',
          'f1:p-1': '<p>Second timed-out note.</p>',
        });
        expect(
          translator.getDegradedBlockIdsForTest(),
          containsAll(<String>{
            EpubChapterTranslator.degradedKeyForTest(
              chapterPath: 'OPS/Text/note-0-fn.xhtml',
              blockId: 'p-1',
            ),
            EpubChapterTranslator.degradedKeyForTest(
              chapterPath: 'OPS/Text/note-1-fn.xhtml',
              blockId: 'p-1',
            ),
          }),
        );
        expect(adapter.fetchCount, 3);
      },
    );

    test(
      'degrades connection-timed-out HTML footnote blocks after one retry',
      () async {
        final AlwaysConnectionTimeoutAdapter adapter =
            AlwaysConnectionTimeoutAdapter();
        final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
          ..httpClientAdapter = adapter;
        final EpubChapterTranslator translator = EpubChapterTranslator();

        final Map<String, String> translated = await translator
            .translateFootnoteBatchForTest(
              dio: dio,
              config: TranslationConfig.defaults().copyWith(
                apiKey: 'sk-test',
                targetLanguage: 'Chinese',
                maxRetries: 4,
                retryDelaySeconds: 0,
              ),
              references: <FootnoteBlockReference>[
                footnoteReference(0, 'First unreachable note.'),
                footnoteReference(1, 'Second unreachable note.'),
              ],
            );

        expect(translated, <String, String>{
          'f0:p-1': '<p>First unreachable note.</p>',
          'f1:p-1': '<p>Second unreachable note.</p>',
        });
        expect(
          translator.getDegradedBlockIdsForTest(),
          containsAll(<String>{
            EpubChapterTranslator.degradedKeyForTest(
              chapterPath: 'OPS/Text/note-0-fn.xhtml',
              blockId: 'p-1',
            ),
            EpubChapterTranslator.degradedKeyForTest(
              chapterPath: 'OPS/Text/note-1-fn.xhtml',
              blockId: 'p-1',
            ),
          }),
        );
        expect(adapter.fetchCount, 2);
      },
    );

    test('footnote translation survives block cache write failures', () async {
      final FootnoteResponseAdapter adapter = FootnoteResponseAdapter(
        <Map<String, Object?>>[
          <String, Object?>{'id': 'f0:p-1', 'html': '<p>第一条脚注。</p>'},
        ],
      );
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;
      // Every cache write throws, as if the disk were full: the cache is
      // an acceleration layer and must never abort the translation.
      final EpubChapterTranslator translator = EpubChapterTranslator(
        cacheStore: AlwaysFailingCacheStore(),
      );

      final Map<String, String> translated = await translator
          .translateFootnoteBatchForTest(
            dio: dio,
            config: TranslationConfig.defaults().copyWith(
              apiKey: 'sk-test',
              targetLanguage: 'Chinese',
              maxRetries: 1,
            ),
            references: <FootnoteBlockReference>[
              footnoteReference(0, 'First footnote.'),
            ],
          );

      expect(translated, <String, String>{'f0:p-1': '<p>第一条脚注。</p>'});
      expect(translator.getDegradedBlockIdsForTest(), isEmpty);
    });

    test('same-file short marker uses slots in the footnote batch', () async {
      final FootnoteResponseAdapter adapter = FootnoteResponseAdapter(
        <Map<String, Object?>>[
          <String, Object?>{
            'id': 'f0:p-1',
            'slots': <Object?>[
              <String, Object?>{'id': 's0', 'text': '正文译文'},
              <String, Object?>{'id': 's1', 'text': '尾部译文'},
            ],
          },
        ],
      );
      final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
        ..httpClientAdapter = adapter;

      final Map<String, String> translated = await EpubChapterTranslator()
          .translateFootnoteBatchForTest(
            dio: dio,
            config: TranslationConfig.defaults().copyWith(
              apiKey: 'sk-test',
              targetLanguage: 'Chinese',
              maxRetries: 1,
            ),
            references: <FootnoteBlockReference>[
              footnoteReference(
                0,
                'Body [1] tail.',
                sourceHtml:
                    '<p>Body <a href="#note-1"><span>[1]</span></a> tail.</p>',
              ),
            ],
          );

      final Map<String, dynamic> requestBlock =
          (adapter.lastPayload!['blocks'] as List<dynamic>).single
              as Map<String, dynamic>;
      expect(requestBlock.keys.toSet(), <String>{'id', 'slots'});
      expect(jsonEncode(requestBlock), isNot(contains('href')));
      expect(translated['f0:p-1'], contains('href="#note-1"'));
      expect(translated['f0:p-1'], contains('>[1]</span>'));
    });

    test(
      'maps a shuffled response by its globally unique request ids',
      () async {
        final FootnoteResponseAdapter adapter = FootnoteResponseAdapter(
          <Map<String, Object?>>[
            <String, Object?>{'id': 'f1:p-1', 'html': '<p>第二条脚注。</p>'},
            <String, Object?>{'id': 'f0:p-1', 'html': '<p>第一条脚注。</p>'},
          ],
        );
        final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
          ..httpClientAdapter = adapter;

        final Map<String, String> translated = await EpubChapterTranslator()
            .translateFootnoteBatchForTest(
              dio: dio,
              config: TranslationConfig.defaults().copyWith(
                apiKey: 'sk-test',
                targetLanguage: 'Chinese',
                maxRetries: 1,
              ),
              references: <FootnoteBlockReference>[
                footnoteReference(0, 'First footnote.'),
                footnoteReference(1, 'Second footnote.'),
              ],
            );

        expect(
          (adapter.lastPayload!['blocks'] as List<dynamic>)
              .cast<Map<String, dynamic>>()
              .map((Map<String, dynamic> block) => block.keys.toSet()),
          everyElement(<String>{'id', 'html'}),
        );
        expect(
          (adapter.lastPayload!['blocks'] as List<dynamic>)
              .cast<Map<String, dynamic>>()
              .map((Map<String, dynamic> block) => block['id']),
          <String>['f0:p-1', 'f1:p-1'],
        );
        expect(translated, <String, String>{
          'f0:p-1': '<p>第一条脚注。</p>',
          'f1:p-1': '<p>第二条脚注。</p>',
        });
      },
    );

    test(
      'uses one strict slot request and renders shuffled text into source anchors',
      () async {
        final FootnoteResponseAdapter adapter = FootnoteResponseAdapter(
          <Map<String, Object?>>[
            <String, Object?>{
              'id': 'f1:p-1',
              'slots': <Object?>[
                <String, Object?>{
                  'id': 's0',
                  'text': '<script>alert("note")</script>脚注译文。',
                },
              ],
            },
            <String, Object?>{
              'id': 'f0:p-1',
              'slots': <Object?>[
                <String, Object?>{'id': 's0', 'text': '正文开头'},
                <String, Object?>{
                  'id': 's1',
                  'text': '<script>alert("body")</script>正文结尾',
                },
              ],
            },
          ],
        );
        final Dio dio = Dio(BaseOptions(baseUrl: 'https://api.example.test/v1'))
          ..httpClientAdapter = adapter;

        final Map<String, String>
        translated = await EpubChapterTranslator().translateFootnoteBatchForTest(
          dio: dio,
          config: TranslationConfig.defaults().copyWith(
            apiKey: 'sk-test',
            targetLanguage: 'Chinese',
            maxRetries: 1,
            residualQualityCheck: false,
          ),
          references: <FootnoteBlockReference>[
            footnoteReference(
              0,
              'Body opening [1] body ending.',
              sourceHtml:
                  '<p id="body"><span>Body opening </span><a id="footnote_ref_1" href="notes.xhtml#note-1" role="doc-noteref" class="footnote_ref keep"><span aria-hidden="true">[1]</span></a><em> body ending.</em></p>',
            ),
            footnoteReference(
              1,
              'Footnote text. *',
              sourceHtml:
                  '<p id="note-1" role="doc-footnote">Footnote text. <a href="chapter.xhtml#footnote_ref_1" role="doc-backlink" class="return"><span class="footnote_num">*</span></a></p>',
            ),
          ],
        );

        final Map<String, dynamic> payload = adapter.lastPayload!;
        final List<Map<String, dynamic>> requestBlocks =
            (payload['blocks'] as List<dynamic>).cast<Map<String, dynamic>>();
        expect(
          requestBlocks.map((Map<String, dynamic> block) => block['id']),
          <String>['f0:p-1', 'f1:p-1'],
        );
        expect(
          requestBlocks.map((Map<String, dynamic> block) => block.keys.toSet()),
          everyElement(<String>{'id', 'slots'}),
        );
        expect(jsonEncode(payload), isNot(contains('notes.xhtml#note-1')));
        expect(jsonEncode(payload), isNot(contains('footnote_ref_1')));
        expect(jsonEncode(payload), isNot(contains('<a')));
        final List<dynamic> messages =
            adapter.lastRequestBody!['messages'] as List<dynamic>;
        final String systemPrompt =
            (messages.first as Map<String, dynamic>)['content'] as String;
        expect(systemPrompt, contains('never return HTML'));
        expect(systemPrompt, contains('strict JSON'));

        expect(translated.keys, <String>['f0:p-1', 'f1:p-1']);
        final String body = translated['f0:p-1']!;
        final String note = translated['f1:p-1']!;
        expect(body, contains('href="notes.xhtml#note-1"'));
        expect(body, contains('id="footnote_ref_1"'));
        expect(body, contains('role="doc-noteref"'));
        expect(body, contains('class="footnote_ref keep"'));
        expect(body, contains('[1]'));
        expect(note, contains('href="chapter.xhtml#footnote_ref_1"'));
        expect(note, contains('role="doc-backlink"'));
        expect(note, contains('class="footnote_num"'));
        expect(note, contains('>*</span>'));
        expect(body, contains('&lt;script&gt;'));
        expect(note, contains('&lt;script&gt;'));
        expect(html_parser.parseFragment(body).querySelector('script'), isNull);
        expect(html_parser.parseFragment(note).querySelector('script'), isNull);
      },
    );

    for (final MapEntry<String, List<Map<String, Object?>>> malformed
        in <String, List<Map<String, Object?>>>{
          'missing block id': <Map<String, Object?>>[],
          'duplicate block id': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'f0:p-1',
              'slots': <Object?>[
                <String, Object?>{'id': 's0', 'text': '甲'},
              ],
            },
            <String, Object?>{
              'id': 'f0:p-1',
              'slots': <Object?>[
                <String, Object?>{'id': 's0', 'text': '乙'},
              ],
            },
          ],
          'slot count mismatch': <Map<String, Object?>>[
            <String, Object?>{'id': 'f0:p-1', 'slots': <Object?>[]},
          ],
          'unknown slot id': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'f0:p-1',
              'slots': <Object?>[
                <String, Object?>{'id': 's9', 'text': '甲'},
              ],
            },
          ],
          'duplicate slot id': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'f0:p-1',
              'slots': <Object?>[
                <String, Object?>{'id': 's0', 'text': '甲'},
                <String, Object?>{'id': 's0', 'text': '乙'},
              ],
            },
          ],
          'non-string slot text': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'f0:p-1',
              'slots': <Object?>[
                <String, Object?>{
                  'id': 's0',
                  'text': <String, String>{'html': '<b>甲</b>'},
                },
              ],
            },
          ],
        }.entries) {
      test(
        'degrades slot response with ${malformed.key} instead of aborting',
        () async {
          final FootnoteResponseAdapter adapter = FootnoteResponseAdapter(
            malformed.value,
          );
          final Dio dio = Dio(
            BaseOptions(baseUrl: 'https://api.example.test/v1'),
          )..httpClientAdapter = adapter;
          final EpubChapterTranslator translator = EpubChapterTranslator();

          final bool duplicateBlock = malformed.key == 'duplicate block id';
          final bool duplicateSlot = malformed.key == 'duplicate slot id';
          const String firstSourceHtml =
              '<p>Footnote text. <a href="chapter.xhtml#footnote_ref_1" role="doc-backlink"><span class="footnote_num">*</span></a></p>';
          const String beforeAfterSourceHtml =
              '<p>Before <a href="chapter.xhtml#footnote_ref_1" role="doc-backlink"><span class="footnote_num">*</span></a> after</p>';
          const String secondSourceHtml =
              '<p>Second footnote. <a href="chapter.xhtml#footnote_ref_2" role="doc-backlink"><span class="footnote_num">*</span></a></p>';
          // The malformed slot reply is rejected — its slot texts are
          // never used and never cached — and each affected footnote keeps
          // its source HTML and is reported as degraded instead of
          // aborting the whole book, consistent with the normal block
          // path.
          final Map<String, String> translated = await translator
              .translateFootnoteBatchForTest(
                dio: dio,
                config: TranslationConfig.defaults().copyWith(
                  apiKey: 'sk-test',
                  targetLanguage: 'Chinese',
                  maxRetries: 1,
                ),
                references: <FootnoteBlockReference>[
                  footnoteReference(
                    0,
                    duplicateSlot ? 'Before * after' : 'Footnote text. *',
                    sourceHtml: duplicateSlot
                        ? beforeAfterSourceHtml
                        : firstSourceHtml,
                  ),
                  if (duplicateBlock)
                    footnoteReference(
                      1,
                      'Second footnote. *',
                      sourceHtml: secondSourceHtml,
                    ),
                ],
              );

          expect(translated, <String, String>{
            'f0:p-1': duplicateSlot ? beforeAfterSourceHtml : firstSourceHtml,
            if (duplicateBlock) 'f1:p-1': secondSourceHtml,
          });
          final Set<String> degraded = translator.getDegradedBlockIdsForTest();
          expect(degraded, isNotEmpty);
          expect(degraded, everyElement(endsWith('\u0000p-1')));
        },
      );
    }

    for (final MapEntry<String, MalformedFootnoteCase> malformed
        in <String, MalformedFootnoteCase>{
          'missing id': MalformedFootnoteCase(
            response: <Map<String, Object?>>[
              <String, Object?>{'id': 'f0:p-1', 'html': '<p>第一条脚注。</p>'},
            ],
            // f0 recovers on its single-reference retry; f1 still has no
            // usable reply and degrades to its source HTML.
            expected: <String, String>{
              'f0:p-1': '<p>第一条脚注。</p>',
              'f1:p-1': '<p>Second footnote.</p>',
            },
          ),
          'duplicate id': MalformedFootnoteCase(
            response: <Map<String, Object?>>[
              <String, Object?>{'id': 'f0:p-1', 'html': '<p>第一条脚注。</p>'},
              <String, Object?>{'id': 'f0:p-1', 'html': '<p>重复脚注。</p>'},
            ],
            expected: <String, String>{
              'f0:p-1': '<p>First footnote.</p>',
              'f1:p-1': '<p>Second footnote.</p>',
            },
          ),
          'unknown id': MalformedFootnoteCase(
            response: <Map<String, Object?>>[
              <String, Object?>{'id': 'f0:p-1', 'html': '<p>第一条脚注。</p>'},
              <String, Object?>{'id': 'f9:p-1', 'html': '<p>未知脚注。</p>'},
            ],
            expected: <String, String>{
              'f0:p-1': '<p>First footnote.</p>',
              'f1:p-1': '<p>Second footnote.</p>',
            },
          ),
          'empty html': MalformedFootnoteCase(
            response: <Map<String, Object?>>[
              <String, Object?>{'id': 'f0:p-1', 'html': '<p>第一条脚注。</p>'},
              <String, Object?>{'id': 'f1:p-1', 'html': ' '},
            ],
            // The valid f0 item is kept; only the empty f1 enters
            // per-reference recovery and degrades to its source HTML.
            expected: <String, String>{
              'f0:p-1': '<p>第一条脚注。</p>',
              'f1:p-1': '<p>Second footnote.</p>',
            },
          ),
        }.entries) {
      test(
        'degrades ${malformed.key} instead of guessing ownership or aborting',
        () async {
          final FootnoteResponseAdapter adapter = FootnoteResponseAdapter(
            malformed.value.response,
          );
          final Dio dio = Dio(
            BaseOptions(baseUrl: 'https://api.example.test/v1'),
          )..httpClientAdapter = adapter;
          final EpubChapterTranslator translator = EpubChapterTranslator();

          final Map<String, String> translated = await translator
              .translateFootnoteBatchForTest(
                dio: dio,
                config: TranslationConfig.defaults().copyWith(
                  apiKey: 'sk-test',
                  targetLanguage: 'Chinese',
                  maxRetries: 1,
                ),
                references: <FootnoteBlockReference>[
                  footnoteReference(0, 'First footnote.'),
                  footnoteReference(1, 'Second footnote.'),
                ],
              );

          // No id is ever guessed: each entry is either the model's reply
          // for exactly that request id or the block's own source HTML, and
          // the degraded blocks are reported instead of aborting the book.
          expect(translated, malformed.value.expected);
          final Set<String> degraded = translator.getDegradedBlockIdsForTest();
          // Degraded marks are scoped to the owning chapter, so two
          // footnotes that share block id 'p-1' record distinct entries.
          expect(degraded, isNotEmpty);
          expect(degraded, everyElement(endsWith('\u0000p-1')));
          if (malformed.key == 'missing id') {
            // Only the second footnote degrades here; its record must point
            // at chapter 1, not chapter 0.
            expect(degraded, <String>{
              EpubChapterTranslator.degradedKeyForTest(
                chapterPath: 'OPS/Text/note-1-fn.xhtml',
                blockId: 'p-1',
              ),
            });
          }
        },
      );
    }
  });
}

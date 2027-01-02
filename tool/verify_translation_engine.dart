// Offline integration check. Run as a standalone Dart program so an accidental
// dependency on Flutter in the translation engine is a build failure.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:epub_translator_flutter/translation_engine.dart';
import 'package:path/path.dart' as path;

const _chapterCount = 3;
const _perChapter = 4;
const _total = _chapterCount * _perChapter;
const _interrupted = 73;

void _check(bool ok, String message) {
  if (!ok) throw StateError(message);
}

Future<void> _writeBook(File file) async {
  final archive = Archive();
  void add(String name, String text) {
    final bytes = utf8.encode(text);
    final entry = ArchiveFile(name, bytes.length, bytes);
    if (name == 'mimetype') entry.compression = CompressionType.none;
    archive.addFile(entry);
  }

  add('mimetype', 'application/epub+zip');
  add(
    'META-INF/container.xml',
    '''<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="package.opf" media-type="application/oebps-package+xml"/></rootfiles></container>''',
  );
  final manifest = StringBuffer();
  final spine = StringBuffer();
  final links = StringBuffer();
  for (var i = 0; i < _chapterCount; i++) {
    manifest.write(
      '<item id="c$i" href="c$i.xhtml" media-type="application/xhtml+xml"/>',
    );
    spine.write('<itemref idref="c$i"/>');
    links.write('<li><a href="c$i.xhtml">Port $i</a></li>');
    final body = StringBuffer();
    for (var j = 0; j < _perChapter; j++) {
      body.write('<p>The ferry arrived at port ${i * _perChapter + j}.</p>');
    }
    add(
      'c$i.xhtml',
      '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Port $i</title></head><body>$body</body></html>',
    );
  }
  add(
    'package.opf',
    '''<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="uid">urn:local:ferry</dc:identifier>
  <dc:title>The Ferry</dc:title><dc:language>en</dc:language>
  <meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata>
  <manifest>$manifest<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/></manifest>
  <spine>$spine</spine></package>''',
  );
  add(
    'nav.xhtml',
    '''<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
  <head><title>Contents</title></head><body><nav epub:type="toc"><ol>$links</ol></nav></body></html>''',
  );
  await file.writeAsBytes(ZipEncoder().encodeBytes(archive));
}

/// The server lives in the parent process, so both runs use the same endpoint
/// identity. A repeated request for an already saved paragraph fails the check.
class _LocalApi {
  final paragraphs = <String>[];
  int requests = 0;

  Future<void> call(HttpRequest request) async {
    try {
      requests++;
      final input = jsonDecode(await utf8.decoder.bind(request).join());
      final messages = input['messages'] as List;
      final isTitle = (messages.first['content'] as String).startsWith(
        'Translate the book title',
      );
      final data = isTitle
          ? {'kind': 'title'}
          : jsonDecode(messages.last['content'] as String)
                as Map<String, dynamic>;
      final reply = switch (data['kind']) {
        'title' => '渡船',
        'initialBookMemory' => jsonEncode({
          'bookSummary': '渡船停靠各港口',
          'styleGuide': [],
          'glossary': [],
          'recentChapters': [],
        }),
        'chapterMemory' => jsonEncode({
          'title': '抵达',
          'summary': '渡船抵达港口。',
          'glossary': [],
          'continuityNotes': [],
        }),
        'entityGlossary' => '{"glossary":[]}',
        _ => jsonEncode({
          'blocks': [
            for (final block in data['blocks'] as List<dynamic>)
              {'id': block['id'], 'html': _translate(block['html'] as String)},
          ],
        }),
      };
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'choices': [
            {
              'finish_reason': 'stop',
              'message': {'role': 'assistant', 'content': reply},
            },
          ],
          'usage': {
            'prompt_tokens': 100,
            'completion_tokens': 30,
            'total_tokens': 130,
          },
        }),
      );
    } finally {
      await request.response.close();
    }
  }

  String _translate(String html) {
    paragraphs.add(html);
    return html
        .replaceAll('The ferry arrived at port ', '渡船抵达了港口 ')
        .replaceAll('.', '。');
  }
}

Future<void> _run(
  String dir,
  int port, {
  bool interrupt = false,
  required int expectedHits,
}) async {
  final input = path.join(dir, 'source.epub');
  final config = TranslationConfig.defaults().copyWith(
    apiBaseUrl: 'http://127.0.0.1:$port/v1',
    apiKey: 'local-only',
    model: 'fixture',
    maxRetries: 0,
    timeoutSeconds: 10,
    styleProfileEnabled: false,
  );
  final store = TranslationCacheStore(
    cacheRoot: Directory(path.join(dir, 'cache')),
  );
  final history = JobHistoryStore(
    historyFileProvider: () async => File(path.join(dir, 'history.json')),
  );
  final engine = TranslationEngine(
    EpubTranslationRepository(cacheStore: store),
  );
  try {
    final inspection = await engine.inspect(
      inputPath: input,
      outputDirectory: dir,
      config: config,
    );
    final chapters = [
      for (final c in inspection.chapters)
        c.copyWith(includeInTranslation: true),
    ];
    final selection = TranslationSelection(chapters);
    _check(
      selection.blocks == _total,
      'Unexpected source count: ${selection.blocks}',
    );
    if (!interrupt) {
      final previous = TranslationHistory.restoreInterruptedJob(
        (await history.load()).single,
        language: UiLanguage.english,
      );
      _check(
        previous.verifiedBlocks == _perChapter &&
            previous.status == TranslationJobStatus.cancelled &&
            previous.archiveDigest == selection.archiveDigest &&
            selection.matchesSavedPaths(previous.selectedChapterPaths!),
        'Wrong recovery metadata',
      );
    }
    final hits = await countReusableBlocks(
      cacheStore: store,
      inputPath: input,
      chapters: chapters,
      config: config,
    );
    _check(
      hits == expectedHits,
      'Preflight found $hits of $expectedHits expected hits',
    );
    final firstChapter = Completer<TranslationJob>();
    final task = engine.translate(
      inputPath: input,
      outputDirectory: dir,
      config: config,
      chapters: chapters,
      onProgress: (job, _) {
        if (interrupt && job.completedFiles == 1 && !firstChapter.isCompleted) {
          engine.setPaused(true);
          firstChapter.complete(job);
        }
      },
    );
    if (interrupt) {
      final saved = await Future.any([
        firstChapter.future,
        task.then((_) => throw StateError('Did not pause')),
      ]);
      await history.save([saved]);
      // Stop only this fixture child. No orderly cancellation or final save.
      exit(_interrupted);
    }
    final result = await task;
    final job = result.job;
    _check(
      job.hasExportableEpub &&
          job.cachedBlocks == expectedHits &&
          job.completedBlocks == _total &&
          job.degradedBlockCount == 0,
      'Unexpected completion state: ${job.status} / ${job.cachedBlocks}',
    );
    final book = ZipDecoder().decodeBytes(
      await File(job.outputPath).readAsBytes(),
      verify: true,
    );
    for (var i = 0; i < _total; i++) {
      final html = utf8.decode(
        book.findFile('c${i ~/ _perChapter}.xhtml')!.content,
      );
      _check(html.contains('渡船抵达了港口 $i。'), 'Translated paragraph $i missing');
    }
  } finally {
    await engine.close();
  }
}

Future<void> main(List<String> args) async {
  if (args.length == 3 && args.first == '--fixture-child') {
    return _run(args[1], int.parse(args[2]), interrupt: true, expectedHits: 0);
  }
  final dir = await Directory.systemTemp.createTemp('folio-engine-check-');
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  try {
    final api = _LocalApi();
    server.listen(api.call);
    await _writeBook(File(path.join(dir.path, 'source.epub')));
    final child = await Process.run(
      Platform.resolvedExecutable,
      [
        if (Platform.script.path.endsWith('.dart'))
          Platform.script.toFilePath(),
        '--fixture-child',
        dir.path,
        '${server.port}',
      ],
      environment: {
        for (final key in ['TMP', 'TEMP', 'TMPDIR']) key: dir.path,
      },
    );
    _check(
      child.exitCode == _interrupted,
      'Unexpected child exit: ${child.exitCode}\n${child.stdout}\n${child.stderr}',
    );
    _check(
      api.paragraphs.length == _perChapter,
      'Pause failed to stop new requests',
    );
    await _run(dir.path, server.port, expectedHits: _perChapter);
    _check(
      api.paragraphs.length == _total &&
          api.paragraphs.toSet().length == _total,
      'Missing or duplicate translation',
    );
    final requests = api.requests;
    await _run(dir.path, server.port, expectedHits: _total);
    _check(api.requests == requests, 'A fully cached book contacted the API');
    stdout.writeln(
      'PASS: restarted with $_perChapter/$_total hits, translated each paragraph once, warm export made zero requests.',
    );
  } finally {
    await server.close(force: true);
    await dir.delete(recursive: true);
  }
}

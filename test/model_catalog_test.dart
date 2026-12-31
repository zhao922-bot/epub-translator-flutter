import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_api_client.dart';
import 'package:epub_translator_flutter/features/translation/presentation/widgets/workbench_actions.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/model_catalog.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const catalog = ModelCatalog();
  const secret = 'offline-fixture-private-key';
  late HttpServer server;
  late TranslationConfig config;
  late List<HttpRequest> received;
  late FutureOr<void> Function(HttpRequest request) handle;

  setUp(() async {
    received = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      received.add(request);
      try {
        request.response.headers.contentType = ContentType.json;
        await handle(request);
        await request.response.close();
      } on SocketException {
        // Intentionally aborted by the cancellation / response-size tests.
      }
    });
    config = TranslationConfig.defaults().copyWith(
      apiBaseUrl:
          'http://127.0.0.1:${server.port}/team/v1/chat/completions?tenant=abc',
      apiKey: secret,
      model: '',
      apiProviderSelection: ApiProviderSelection.custom,
    );
  });
  tearDown(() async => server.close(force: true));

  test(
    'fetches with the typed host and bearer, never posts chat or requires a model',
    () async {
      handle = (request) {
        request.response.write(
          jsonEncode({
            'data': [
              {'id': 'zeta'},
              {'id': 'Alpha'},
              {'id': 'zeta'},
              {'id': '  '},
              {'name': 'display label only'},
              {'id': 99},
              {'id': 'unsafe\nmodel'},
              {'id': 'bad\u202Emodel'},
              {'id': '$secret-echo'},
              {
                'id': 'future:7b',
                'supported_reasoning_efforts': ['low', 'high', 'ultra'],
              },
            ],
          }),
        );
      };
      final results = await catalog.fetch(config);
      final request = received.single;
      expect(request.method, 'GET');
      expect(request.uri.path, '/team/v1/models');
      expect(request.uri.queryParameters, {'tenant': 'abc'});
      expect(request.headers.value('Authorization'), 'Bearer $secret');
      expect(results.map((m) => m.id), ['Alpha', 'future:7b', 'zeta']);
      expect(results[1].effortInfo!.levels, ['low', 'high', 'ultra']);
      expect(results.first.effortInfo, isNull);
    },
  );

  test(
    'local endpoints allow no bearer, remote endpoints require a key',
    () async {
      handle = (request) => request.response.write(
        '{"models":[{"name":"qwen3:8b"},"local",{"name":"models/gemini-local"}]}',
      );
      final results = await catalog.fetch(config.copyWith(apiKey: ''));
      expect(received.single.headers.value('authorization'), isNull);
      expect(results.map((e) => e.id), ['gemini-local', 'local', 'qwen3:8b']);
      await expectLater(
        catalog.fetch(
          config.copyWith(apiKey: '', apiBaseUrl: 'https://example.invalid'),
        ),
        throwsA(ModelCatalogError.missingKey),
      );
      expect(received, hasLength(1));
    },
  );

  test(
    'a keyless loopback service can be tested and used without a bearer header',
    () async {
      handle = (request) async {
        await request.drain<void>();
        request.response.write(
          '{"choices":[{"finish_reason":"stop","message":{"content":"OK"}}]}',
        );
      };
      final local = config.copyWith(apiKey: '', model: 'local');
      expect(
        await const TranslationApiClient().testConnection(config: local),
        contains('OK'),
      );
      expect(received.single.headers.value('authorization'), isNull);
      for (final host in ['127.0.0.1', 'localhost', '[::1]']) {
        expect(
          hasTranslationApi(
            local.copyWith(apiBaseUrl: 'http://$host:11434/v1'),
          ),
          isTrue,
        );
      }
      for (final host in [
        'localhost.evil.example',
        '192.168.1.2',
        '127.0.0.1.example',
        'example.invalid',
      ]) {
        expect(
          hasTranslationApi(local.copyWith(apiBaseUrl: 'http://$host/v1')),
          isFalse,
        );
      }
    },
  );

  test('official list endpoints and gateway prefixes use their own routes', () {
    for (final (given, expected) in [
      ('api.openai.com', 'https://api.openai.com/v1/models'),
      ('https://api.deepseek.com', 'https://api.deepseek.com/models'),
      ('https://api.deepseek.com/models', 'https://api.deepseek.com/models'),
      (
        'https://openrouter.ai/api/v1/models/user',
        'https://openrouter.ai/api/v1/models/user',
      ),
      (
        'https://generativelanguage.googleapis.com/v1beta/openai/models',
        'https://generativelanguage.googleapis.com/v1beta/openai/models',
      ),
      (
        'https://api.z.ai/api/paas/v4/models',
        'https://api.z.ai/api/paas/v4/models',
      ),
      (
        'https://openrouter.ai/api/v1',
        'https://openrouter.ai/api/v1/models/user',
      ),
      (
        'https://openrouter.ai.example/api/v1',
        'https://openrouter.ai.example/api/v1/models',
      ),
      ('https://api.z.ai/api/paas/v4', 'https://api.z.ai/api/paas/v4/models'),
      (
        'https://generativelanguage.googleapis.com/v1beta/openai/',
        'https://generativelanguage.googleapis.com/v1beta/openai/models',
      ),
      (
        'https://gateway.example/group/v1/models',
        'https://gateway.example/group/v1/models',
      ),
    ]) {
      expect(catalog.endpointFor(given).toString(), expected);
    }
    for (final bad in [
      'file:///temp/test',
      'https://u:p@example.test',
      'https://example.test/?api_key=bad',
      'https：／／example.test',
      'https://',
    ]) {
      expect(
        () => catalog.endpointFor(bad),
        throwsA(ModelCatalogError.address),
        reason: bad,
      );
    }
  });

  test(
    'errors and unexpected payloads never echo credentials or follow redirects',
    () async {
      for (final (status, body, error) in [
        (302, '', ModelCatalogError.unsupported),
        (401, secret, ModelCatalogError.credentials),
        (403, secret, ModelCatalogError.denied),
        (404, '', ModelCatalogError.unsupported),
        (429, secret, ModelCatalogError.rateLimited),
        (500, secret, ModelCatalogError.server),
        (200, '<html>$secret</html>', ModelCatalogError.invalidResponse),
        (200, '{"data":[]}', ModelCatalogError.empty),
        (200, '{"error":"$secret"}', ModelCatalogError.invalidResponse),
      ]) {
        handle = (request) {
          request.response.statusCode = status;
          if (status == 302) {
            request.response.headers.set('Location', '/redirected');
          }
          request.response.write(body);
        };
        await expectLater(catalog.fetch(config), throwsA(error));
      }
      expect(received, hasLength(9));
      expect(received.any((r) => r.uri.path.contains('redirected')), isFalse);
    },
  );

  test(
    'current fetch can be cancelled, and the next one uses a fresh client',
    () async {
      final arrived = Completer<void>();
      final release = Completer<void>();
      handle = (request) async {
        arrived.complete();
        await release.future;
      };
      final token = CancelToken();
      final result = expectLater(
        catalog.fetch(config, cancelToken: token),
        throwsA(ModelCatalogError.cancelled),
      );
      await arrived.future;
      token.cancel();
      await result.timeout(const Duration(seconds: 3));
      release.complete();
      handle = (request) => request.response.write('{"data":[{"id":"next"}]}');
      expect((await catalog.fetch(config)).single.id, 'next');
    },
  );

  test('bounds even chunked JSON input before decoding', () async {
    handle = (request) async {
      request.response.write('{"data":["ok"],"unused":"');
      for (int i = 0; i < 9; i++) {
        request.response.write('a' * (1024 * 1024));
        await request.response.flush();
      }
      request.response.write('"}');
    };
    await expectLater(
      catalog.fetch(config),
      throwsA(ModelCatalogError.tooLarge),
    );
  });
}

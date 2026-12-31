import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:epub_translator_flutter/features/settings/application/reasoning_probe.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/reasoning_probe_client.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

class _LocalTransport extends TranslationApiClient {
  const _LocalTransport(this.port);
  final int port;
  @override
  Dio buildDio(TranslationConfig config) {
    final dio = super.buildDio(config);
    dio.options.baseUrl = 'http://127.0.0.1:$port/v1';
    return dio;
  }
}

Map<String, dynamic> _reply(
  Object? count, {
  String finish = 'stop',
  String text = '31',
  String? thought,
  Object? usage,
  String? model,
}) => {
  'model': ?model,
  'choices': [
    {
      'finish_reason': finish,
      'message': {'content': text, 'reasoning_content': ?thought},
    },
  ],
  if (usage != null)
    'usage': usage
  else if (count != null)
    'usage': {
      'completion_tokens_details': {'reasoning_tokens': count},
    },
};

void main() {
  const key = 'fictional-offline-probe-key';
  const service = ReasoningProbeClient();
  late HttpServer server;
  late TranslationConfig config;
  late List<Map<String, dynamic>> requests;
  late List<HttpRequest> headers;
  late FutureOr<void> Function(HttpRequest r, Map<String, dynamic> body)
  respond;
  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    requests = [];
    headers = [];
    server.listen((r) async {
      try {
        headers.add(r);
        final body =
            jsonDecode(await utf8.decoder.bind(r).join())
                as Map<String, dynamic>;
        requests.add(body);
        r.response.headers.contentType = ContentType.json;
        await respond(r, body);
        await r.response.close();
      } on SocketException {
        /* cancelled */
      }
    });
    config = TranslationConfig.defaults().copyWith(
      apiBaseUrl:
          'http://127.0.0.1:${server.port}/tenant/v1/chat/completions?account=dev',
      apiProviderSelection: ApiProviderSelection.custom,
      model: 'probe-v4',
      apiKey: key,
      maxRetries: 3,
      useStreamingApi: true,
      tokenSavingMode: true,
      lockedGlossary: 'do not send glossary',
      reasoningEffort: ModelReasoningEffort.providerDefault,
    );
  });
  tearDown(() async => server.close(force: true));

  Future<ProbeReport?> run({
    ProbeDialect trial = ProbeDialect.deepSeek,
    CancelToken? cancel,
    void Function(int, int)? progress,
  }) {
    final plan = ProbePlan.forConfig(config, trial: trial);
    return service.run(
      plan,
      selected: plan.defaults,
      cancelToken: cancel ?? CancelToken(),
      onProgress: progress,
    );
  }

  test(
    'provider-specific switches and output fields reach the wire, including mandatory reasoning',
    () async {
      final client = ReasoningProbeClient(client: _LocalTransport(server.port));
      for (final (endpoint, model, off, level, limit) in [
        (
          'https://api.openai.com/v1',
          'gpt-5.4',
          {'reasoning_effort': 'none'},
          'low',
          'max_completion_tokens',
        ),
        (
          'https://api.deepseek.com',
          'deepseek-flash',
          {
            'thinking': {'type': 'disabled'},
          },
          'low',
          'max_tokens',
        ),
        (
          'https://dashscope.aliyuncs.com/compatible-mode/v1',
          'deepseek-v4-pro',
          {'enable_thinking': false},
          'high',
          'max_tokens',
        ),
      ]) {
        requests.clear();
        respond = (r, b) => r.response.write(
          jsonEncode(_reply([0, 21, 120, 127, 24, 0][requests.length - 1])),
        );
        final plan = ProbePlan.forConfig(
          config.copyWith(apiBaseUrl: endpoint, model: model),
        );
        final report = await client.run(
          plan,
          selected: plan.defaults,
          cancelToken: CancelToken(),
        );
        expect(report!.status, ProbeStatus.verified);
        expect(requests.first[off.keys.single], off.values.single);
        expect(requests[1]['reasoning_effort'], level);
        expect(
          requests.every((r) => r[limit] == ProbePlan.outputLimit),
          isTrue,
        );
        expect(
          requests.every(
            (r) =>
                r.containsKey('max_tokens') !=
                r.containsKey('max_completion_tokens'),
          ),
          isTrue,
        );
        expect(headers.last.uri.path, '/v1/chat/completions');
      }
      final before = requests.length;
      final locked = ProbePlan.forConfig(
        config.copyWith(
          apiBaseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
          model: 'deepseek-r1-distill-qwen-32b',
        ),
      );
      await expectLater(
        client.run(
          locked,
          selected: locked.defaults,
          cancelToken: CancelToken(),
        ),
        throwsArgumentError,
      );
      expect(requests, hasLength(before));
    },
  );

  test(
    'exactly two matched short tasks, a bounded non-streamed POST per choice per task',
    () async {
      final progress = <int>[];
      respond = (r, b) {
        final count = b['thinking']['type'] == 'disabled'
            ? 0
            : b['reasoning_effort'] == 'low'
            ? 22
            : 116;
        r.response.write(jsonEncode(_reply(count)));
      };
      final report = await run(
        progress: (done, total) {
          expect(total, 6);
          progress.add(done);
        },
      );
      expect(report!.status, ProbeStatus.verified);
      expect(report.requestCount, 6);
      expect(progress.last, 6);
      expect(requests.map((r) => r['reasoning_effort']), [
        null,
        'low',
        'high',
        'high',
        'low',
        null,
      ]);
      expect(
        headers.every(
          (r) =>
              r.method == 'POST' &&
              r.uri.path == '/tenant/v1/chat/completions' &&
              r.uri.query == 'account=dev' &&
              r.headers.value('Authorization') == 'Bearer $key',
        ),
        isTrue,
      );
      for (final r in requests) {
        expect(r['model'], 'probe-v4');
        expect(r['max_tokens'], ProbePlan.outputLimit);
        expect(r.containsKey('stream'), isFalse);
        expect(r.containsKey('temperature'), isFalse);
        expect(r['messages'], hasLength(1));
        expect(jsonEncode(r), isNot(contains('glossary')));
        expect(jsonEncode(r), isNot(contains(key)));
        expect((r['messages'][0]['content'] as String).length, lessThan(240));
      }
      expect(
        requests.map((r) => jsonEncode(r['messages'])).toSet(),
        hasLength(2),
      );
      expect(requests.first['messages'], requests[2]['messages']);
      expect(requests.last['messages'], requests[3]['messages']);
      expect(requests.first['thinking'], {'type': 'disabled'});
      expect(requests[1]['thinking'], {'type': 'enabled'});
      expect(jsonEncode(report.toJson()), isNot(contains('messages')));
    },
  );

  test('a visible answer with zero output usage cannot verify off', () async {
    respond = (r, data) => r.response.write(
      jsonEncode(
        data['enable_thinking'] == false
            ? _reply(
                null,
                usage: {
                  'completion_tokens': 0,
                  'total_tokens': 0,
                  'reasoning_tokens': 0,
                },
              )
            : _reply(24),
      ),
    );
    expect(
      (await run(trial: ProbeDialect.enableThinking))!.status,
      ProbeStatus.unknown,
    );
  });
  for (final usage in [
    {
      'input_tokens': 100,
      'output_tokens': 12,
      'total_tokens': 150,
      'output_tokens_details': {'reasoning_tokens': 8},
    },
    {
      'prompt_tokens': 100,
      'completion_tokens': 2,
      'total_tokens': 102,
      'completion_tokens_details': {'reasoning_tokens': 80},
    },
    {
      'input_tokens': 100,
      'output_tokens': 2,
      'total_tokens': 102,
      'output_tokens_details': {'reasoning_tokens': 80},
    },
    {
      'completion_tokens': -3,
      'completion_tokens_details': {'reasoning_tokens': 1},
    },
    {
      'completion_tokens': 2,
      'total_tokens': 1,
      'completion_tokens_details': {'reasoning_tokens': 1},
    },
  ]) {
    test('conflicting usage cannot verify a reasoning switch $usage', () async {
      respond = (r, data) => r.response.write(
        jsonEncode(
          data['enable_thinking'] == false
              ? _reply(0)
              : _reply(null, usage: usage),
        ),
      );
      final report = (await run(trial: ProbeDialect.enableThinking))!;
      expect(report.status, ProbeStatus.unknown);
    });
  }
  for (final end in ['end_turn', 'eos_token']) {
    test('probe and connection agree on normal $end completion', () async {
      respond = (r, data) => r.response.write(
        jsonEncode(
          _reply(data['enable_thinking'] == false ? 0 : 24, finish: end),
        ),
      );
      expect(
        (await run(trial: ProbeDialect.enableThinking))!.status,
        ProbeStatus.verified,
      );
      expect(
        await const TranslationApiClient().testConnection(config: config),
        contains('31'),
      );
    });
  }

  test(
    'a zero must be explicit. Text, a reasoning block, totals, bad counts and truncation prove nothing',
    () async {
      for (final payload in [
        _reply(null, thought: 'internal reasoning'),
        _reply(null, usage: {'total_tokens': 10, 'completion_tokens': 7}),
        _reply('0'),
        _reply(-1),
        _reply(6.5),
        _reply(true),
        _reply(
          null,
          usage: {
            'completion_tokens_details': {'reasoning_tokens': 0},
            'reasoning_tokens': 23,
          },
        ),
        _reply(0, thought: 'contradiction'),
        _reply(512, finish: 'length'),
        _reply(0, text: ''),
        _reply(2, finish: 'content_filter'),
        {
          'usage': {'reasoning_tokens': 0},
        },
        {'choices': []},
      ]) {
        requests.clear();
        respond = (r, b) => r.response.write(jsonEncode(payload));
        final report = (await run(trial: ProbeDialect.thinking))!;
        expect(report.status, ProbeStatus.unknown);
        expect(report.rows.every((row) => !row.complete), isTrue);
        expect(requests.length, lessThanOrEqualTo(2));
      }
    },
  );

  test(
    'different explicit accounting layouts work and flat paid counts flag an ignored switch',
    () async {
      respond = (r, b) => r.response.write(
        jsonEncode(
          _reply(
            null,
            usage: b['enable_thinking'] == false
                ? {'reasoning_tokens': 38}
                : {
                    'output_tokens_details': {'reasoning_tokens': 38},
                  },
          ),
        ),
      );
      final report = (await run(trial: ProbeDialect.enableThinking))!;
      expect(report.status, ProbeStatus.suspected);
      expect(report.rows.first.samples.map((s) => s.tokens), [38, 38]);
      expect(report.checks.first.reason, ProbeReason.offUsed);
      expect(requests, hasLength(4));
    },
  );

  test(
    'only explicit rejection of a sent reasoning parameter is a rejection, never retry that setting',
    () async {
      respond = (r, b) {
        if (b['reasoning_effort'] == 'high') {
          r.response.statusCode = 422;
          r.response.write(
            jsonEncode({
              'error': {
                'param': 'reasoning_effort',
                'message': 'unsupported value high $key',
              },
            }),
          );
        } else {
          r.response.write(
            jsonEncode(_reply(b['reasoning_effort'] == null ? 0 : 43)),
          );
        }
      };
      final result = (await run())!;
      expect(result.status, ProbeStatus.rejected);
      expect(result.rows.last.samples.single.httpStatus, 422);
      expect(result.rows.last.samples.single.issue, ProbeIssue.rejected);
      expect(
        result.checks.any((c) => c.reason == ProbeReason.offClean),
        isTrue,
      );
      expect(
        requests.where((r) => r['reasoning_effort'] == 'high'),
        hasLength(1),
      );
      expect(jsonEncode(result.toJson()), isNot(contains(key)));
      for (final status in [200, 400, 422]) {
        requests.clear();
        respond = (r, b) {
          r.response.statusCode = status;
          r.response.write(
            jsonEncode({
              'error': {'message': '该模型不支持参数 enable_thinking'},
            }),
          );
        };
        expect(
          (await run(trial: ProbeDialect.enableThinking))!.status,
          ProbeStatus.rejected,
        );
        expect(requests.length, lessThanOrEqualTo(2));
      }
    },
  );

  test(
    'plaintext rejection names the submitted field and no hidden retry follows',
    () async {
      respond = (r, b) {
        r.response.statusCode = 400;
        r.response.write('Unsupported parameter: enable_thinking $key');
      };
      final result = (await run(trial: ProbeDialect.enableThinking))!;
      expect(result.status, ProbeStatus.rejected);
      expect(requests, hasLength(2));
      expect(jsonEncode(result.toJson()), isNot(contains(key)));
      requests.clear();
      final unrelated = (await run(trial: ProbeDialect.thinking))!;
      expect(unrelated.status, ProbeStatus.unknown);
      expect(requests, hasLength(1));
    },
  );

  test(
    'changing serving models, missing usage or truncation cannot verify an off switch',
    () async {
      respond = (r, b) => r.response.write(
        jsonEncode(
          _reply(
            b['enable_thinking'] == true ? 23 : 0,
            model: b['enable_thinking'] == true
                ? 'different-route'
                : 'example-1',
          ),
        ),
      );
      final result = (await run(trial: ProbeDialect.enableThinking))!;
      expect(result.status, ProbeStatus.unknown);
      expect(jsonEncode(result.toJson()), isNot(contains('different-route')));
      expect(requests, hasLength(2));
      requests.clear();
      final token = CancelToken();
      respond = (r, b) => r.response.write(jsonEncode(_reply(42)));
      expect(
        await run(cancel: token, progress: (_, _) => token.cancel()),
        isNull,
      );
      expect(requests, hasLength(1));
    },
  );

  test(
    'auth, unrelated parameters, quota, redirection or network failures stop and never look verified',
    () async {
      for (final code in [301, 307, 400, 401, 402, 403, 404, 429, 500, 503]) {
        requests.clear();
        respond = (r, b) {
          r.response.statusCode = code;
          if (code < 400) r.response.headers.set('Location', '/wrong-endpoint');
          r.response.write(
            jsonEncode({
              'error': {
                'param': 'max_tokens',
                'message': 'unrelated request exception $key',
              },
            }),
          );
        };
        final report = (await run())!;
        expect(report.status, ProbeStatus.unknown, reason: 'HTTP $code');
        expect(requests, hasLength(1));
        expect(jsonEncode(report.toJson()), isNot(contains(key)));
      }
      respond = (r, b) {
        r.response.write('invalid JSON $key');
      };
      expect((await run())!.status, ProbeStatus.unknown);
      respond = (r, b) {
        r.response.write('x' * (300 * 1024));
      };
      expect((await run())!.status, ProbeStatus.unknown);
    },
  );

  test(
    'cancellation before and during a request cannot start another request',
    () async {
      final called = Completer<void>();
      final release = Completer<void>();
      final token = CancelToken();
      respond = (r, b) async {
        called.complete();
        await release.future;
        r.response.write(jsonEncode(_reply(3)));
      };
      expect(await run(cancel: CancelToken()..cancel()), isNull);
      expect(requests, isEmpty);
      final task = run(cancel: token);
      await called.future.timeout(const Duration(seconds: 5));
      token.cancel();
      expect(await task.timeout(const Duration(seconds: 3)), isNull);
      release.complete();
      expect(requests, hasLength(1));
    },
  );

  test(
    'reject bad endpoints, missing remote credentials and invalid proxies before billing',
    () async {
      for (final sample in [
        config.copyWith(apiBaseUrl: 'file:///tmp/v1'),
        config.copyWith(apiBaseUrl: 'https://x:y@example.invalid'),
        config.copyWith(
          apiBaseUrl: 'https://api.example.invalid?api_key=secret',
        ),
        config.copyWith(apiBaseUrl: 'https://other.invalid', apiKey: ''),
        config.copyWith(model: ''),
        config.copyWith(httpProxy: 'socks5://broken.invalid'),
      ]) {
        expect(ReasoningProbeClient.problem(sample), isNotNull);
        final plan = ProbePlan.forConfig(sample, trial: ProbeDialect.thinking);
        await expectLater(
          service.run(
            plan,
            selected: plan.defaults,
            cancelToken: CancelToken(),
          ),
          throwsArgumentError,
        );
      }
      expect(requests, isEmpty);
    },
  );
}

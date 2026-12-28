import 'dart:convert';
import 'dart:io';

import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_api_client.dart';
import 'package:epub_translator_flutter/features/translation/infrastructure/epub/translation_artifact_cache.dart';
import 'package:flutter_test/flutter_test.dart';

const _client = TranslationApiClient();

TranslationConfig _endpoint(String url, String model) =>
    TranslationConfig.defaults().copyWith(
      apiBaseUrl: url,
      model: model,
      apiProviderSelection: ApiProviderSelection.custom,
      customApiBaseUrl: url,
      customModel: model,
    );

class _Capture {
  _Capture(this.server);

  final HttpServer server;
  final requests = <Map<String, dynamic>>[];
  String finishReason = 'stop';

  static Future<_Capture> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final capture = _Capture(server);
    addTearDown(() => server.close(force: true));
    server.listen(capture.respond);
    return capture;
  }

  Future<void> respond(HttpRequest request) async {
    final body = await utf8.decoder.bind(request).join();
    requests.add(jsonDecode(body) as Map<String, dynamic>);
    request.response.headers.contentType = ContentType.json;
    request.response.write(
      jsonEncode({
        'choices': [
          {
            'finish_reason': finishReason,
            'message': {'content': 'fixture output'},
          },
        ],
      }),
    );
    await request.response.close();
  }

  Future<void> send(
    TranslationConfig config, {
    bool stream = false,
    Map<String, dynamic> data = const {},
  }) async {
    final dio = _client.buildDio(config);
    // Resolve the provider profile from the configured endpoint; capture the
    // resulting request on loopback without contacting the real service.
    dio.options.baseUrl = 'http://127.0.0.1:${server.port}';
    try {
      await _client.postChatCompletionsStream(
        dio: dio,
        stream: stream,
        data: {
          'model': config.model,
          'messages': [
            {'role': 'user', 'content': 'fixture body'},
          ],
          'max_tokens': 137,
          ...data,
        },
      );
    } finally {
      dio.close(force: true);
    }
  }
}

void main() {
  test(
    'token savings is opt-in and legacy reasoning selections round-trip',
    () {
      expect(TranslationConfig.defaults().tokenSavingMode, isFalse);
      for (final name in ['automatic', 'low', 'high', 'max']) {
        final legacy = TranslationConfig.fromJson({'reasoningEffort': name});
        expect(legacy.reasoningEffort.name, name);
        expect(legacy.thinkingMode, ModelThinkingMode.automatic);
        expect(legacy.tokenSavingMode, isFalse);
        final enabled = TranslationConfig.fromJson(
          legacy.copyWith(tokenSavingMode: true).toJson(),
        );
        expect(enabled.tokenSavingMode, isTrue);
        expect(enabled.reasoningEffort.name, name);
        expect(enabled.residualQualityCheck, legacy.residualQualityCheck);
      }
    },
  );

  test('known models expose documented effort values and context windows', () {
    final deepSeek = TranslationConfig.defaults().capabilities;
    expect(deepSeek.supportedEfforts, {
      ModelReasoningEffort.low,
      ModelReasoningEffort.high,
      ModelReasoningEffort.max,
    });
    expect(deepSeek.supportsThinkingSwitch, isTrue);
    expect(deepSeek.contextWindowTokens, 1000000);
    final glm = _endpoint(
      'https://api.z.ai/api/paas/v4',
      'glm-5.3',
    ).capabilities;
    expect(glm.supportedEfforts, deepSeek.supportedEfforts);
    expect(glm.supportsThinkingSwitch, isFalse);
    expect(glm.contextWindowTokens, 1000000);
    final openAi = _endpoint(
      'https://api.openai.com/v1',
      'gpt-5.4',
    ).capabilities;
    expect(openAi.supportedEfforts, {
      ModelReasoningEffort.none,
      ModelReasoningEffort.low,
      ModelReasoningEffort.medium,
      ModelReasoningEffort.high,
      ModelReasoningEffort.xhigh,
    });
    expect(openAi.contextWindowTokens, 1050000);
    for (final config in [
      _endpoint('https://api.openai.com.example/v1', 'gpt-5.4'),
      _endpoint('https://api.openai.com/test/v1', 'gpt-5.4'),
      _endpoint('https://api.z.ai:8443/api/paas/v4', 'glm-5.3'),
      _endpoint('https://gateway.example/v1', 'zai-org/GLM-5.3-Flash'),
      _endpoint('https://api.deepseek.com', 'unlisted-model'),
    ]) {
      final profile = config.copyWith(tokenSavingMode: true).capabilities;
      expect(profile.supportedEfforts, isEmpty);
      expect(profile.contextWindowTokens, isNull);
      expect(profile.ordinaryBodyReasoningParameters, isEmpty);
    }
  });

  test(
    'thinking off is opt-in per endpoint and model, not a family prefix',
    () async {
      final capture = await _Capture.start();
      for (final model in [
        'deepseek-flash',
        'deepseek-v4-flash',
        'deepseek-v4-flash-vision-exp',
        'deepseek-v4-pro',
      ]) {
        final config = _endpoint('https://api.deepseek.com', model).copyWith(
          reasoningEffort: ModelReasoningEffort.max,
          thinkingMode: ModelThinkingMode.disabled,
        );
        expect(config.capabilities.supportsThinkingSwitch, isTrue);
        await capture.send(config);
        expect(capture.requests.last['thinking'], {'type': 'disabled'});
        expect(capture.requests.last.containsKey('reasoning_effort'), isFalse);
      }
      for (final config in [
        _endpoint('https://api.deepseek.com', 'deepseek-reasoner'),
        _endpoint('https://api.deepseek.com', 'deepseek-chat'),
        _endpoint('https://api.deepseek.com', 'deepseek-future'),
        _endpoint('https://other.example/v1', 'deepseek-v4-pro'),
        _endpoint('https://api.deepseek.com/custom/v1', 'deepseek-flash'),
        _endpoint('https://api.z.ai/api/paas/v4', 'glm-5.4'),
        _endpoint('https://api.z.ai/api/paas/v4', 'glm-5.3'),
        _endpoint(
          'https://api.siliconflow.cn/v1',
          'deepseek-ai/DeepSeek-V4-Flash',
        ),
      ]) {
        final disabled = config.copyWith(
          thinkingMode: ModelThinkingMode.disabled,
        );
        expect(disabled.capabilities.supportsThinkingSwitch, isFalse);
        await capture.send(disabled);
        expect(capture.requests.last.containsKey('thinking'), isFalse);
        expect(capture.requests.last.containsKey('enable_thinking'), isFalse);
      }
    },
  );

  test(
    'model levels follow the exact verified Chat Completions route',
    () async {
      for (final (url, model, levels) in [
        (
          'https://api.openai.com/v1',
          'gpt-5.4-mini',
          'none low medium high xhigh',
        ),
        (
          'https://api.openai.com/v1',
          'gpt-5.4-nano',
          'none low medium high xhigh',
        ),
        ('https://api.openai.com/v1', 'gpt-5.5', 'none low medium high xhigh'),
        (
          'https://api.openai.com/v1',
          'gpt-5.6',
          'none low medium high xhigh max',
        ),
        ('https://api.z.ai/api/paas/v4', 'glm-5.4', 'low high max'),
        ('https://api.z.ai/api/paas/v4', 'glm-5.2', 'high max'),
        (
          'https://dashscope.aliyuncs.com/compatible-mode/v1',
          'qwen4-max',
          'none low high xhigh',
        ),
        (
          'https://dashscope-intl.aliyuncs.com/compatible-mode/v1',
          'qwen3.8-flash',
          'none low medium xhigh',
        ),
        (
          'https://dashscope.aliyuncs.com/compatible-mode/v1',
          'qwen3.6-flash',
          'low medium xhigh',
        ),
        (
          'https://demo.cn-beijing.maas.aliyuncs.com/compatible-mode/v1',
          'glm-5.3',
          'low high max',
        ),
        (
          'https://demo.cn-beijing.maas.aliyuncs.com/compatible-mode/v1',
          'MiniMax/MiniMax-M4',
          'low medium high xhigh max',
        ),
        (
          'https://example.cn-hongkong.maas.aliyuncs.com/compatible-mode/v1',
          'deepseek-v4-pro-0813',
          'low high max',
        ),
        (
          'https://generativelanguage.googleapis.com/v1beta/openai/',
          'gemini-3.1-flash-lite',
          'minimal low medium high',
        ),
        (
          'https://api.siliconflow.cn/v1',
          'deepseek-ai/DeepSeek-V4-Flash',
          'high max',
        ),
      ]) {
        final config = _endpoint(url, model);
        final caps = config.capabilities;
        expect(
          caps.supportedEfforts.map((e) => e.name),
          unorderedEquals(levels.split(' ')),
          reason: model,
        );
        for (final effort in ModelReasoningEffort.wireValues) {
          final actual = config
              .copyWith(reasoningEffort: effort)
              .capabilities
              .reasoningParameters;
          expect(
            actual,
            levels.split(' ').contains(effort.name)
                ? {'reasoning_effort': effort.name}
                : <String, Object>{},
            reason: '$model / $effort',
          );
        }
      }
      expect(
        _client.normalizedBaseUrl(
          'https://generativelanguage.googleapis.com/v1beta/openai/',
        ),
        'https://generativelanguage.googleapis.com/v1beta/openai',
      );
      expect(
        _client.normalizedBaseUrl('https://gateway.example/v1beta/openai/'),
        'https://gateway.example/v1beta/openai/v1',
      );
    },
  );

  test('switch-only providers use their own boolean or object field', () async {
    final capture = await _Capture.start();
    for (final (url, model, field, value) in <(String, String, String, Object)>[
      (
        'https://dashscope.aliyuncs.com/compatible-mode/v1',
        'qwen3.5-plus',
        'enable_thinking',
        false,
      ),
      (
        'https://api.z.ai/api/paas/v4',
        'glm-5.1',
        'thinking',
        {'type': 'disabled'},
      ),
    ]) {
      final config = _endpoint(
        url,
        model,
      ).copyWith(thinkingMode: ModelThinkingMode.disabled);
      expect(config.capabilities.supportsThinkingSwitch, isTrue);
      expect(config.capabilities.supportedEfforts, isEmpty);
      await capture.send(config);
      expect(capture.requests.last[field], value);
      expect(capture.requests.last.containsKey('reasoning_effort'), isFalse);
    }
  });

  test(
    'future models honor advertised levels, required reasoning and changes on refresh',
    () async {
      final capture = await _Capture.start();
      final router = _endpoint(
        'https://openrouter.ai/api/v1',
        'lab/book-future',
      );
      ModelEffortInfo limits(List<String>? levels, {bool mandatory = true}) =>
          ModelEffortInfo.fromModel(Uri.parse(router.apiBaseUrl), {
            'reasoning': {'supported_efforts': levels, 'mandatory': mandatory},
          })!;
      TranslationConfig refresh(
        TranslationConfig config,
        ModelEffortInfo info,
      ) =>
          config.selectReasoningFrom(config, refreshed: true, advertised: info);
      final selected = refresh(
        router,
        limits(['none', 'low', 'ultra', 'high', 'unsafe param', 'low']),
      );
      expect(selected.capabilities.requiresThinking, isTrue);
      expect(selected.capabilities.additionalEfforts, ['ultra']);
      expect(selected.capabilities.supportedEfforts, {
        ModelReasoningEffort.low,
        ModelReasoningEffort.high,
      });
      final high = selected.copyWith(
        reasoningEffort: ModelReasoningEffort.high,
      );
      final restored = TranslationConfig.fromJson(high.toJson());
      for (final stream in [false, true]) {
        await capture.send(restored, stream: stream);
        expect(capture.requests.last['reasoning'], {'effort': 'high'});
        expect(capture.requests.last.containsKey('reasoning_effort'), isFalse);
      }
      final reduced = refresh(high, limits(['low']));
      expect(reduced.reasoningEffort, ModelReasoningEffort.providerDefault);
      expect(reduced.capabilities.reasoningParameters, isEmpty);
      final custom = CustomReasoningParameters.forEndpoint(
        baseUrl: router.apiBaseUrl,
        model: router.model,
        field: CustomReasoningField.routerEffort,
        value: 'ultra',
      );
      expect(custom, isNotNull);
      final ultra = selected.copyWith(
        reasoningEffort: ModelReasoningEffort.custom,
        customReasoning: custom,
      );
      await capture.send(ultra);
      expect(capture.requests.last['reasoning'], {'effort': 'ultra'});
      expect(
        refresh(ultra, limits(['low'])).capabilities.reasoningParameters,
        isEmpty,
      );
      final reopened = TranslationConfig.fromJson(ultra.toJson());
      expect(reopened.capabilities.additionalEfforts, ['ultra']);
      expect(reopened.capabilities.reasoningParameters, {
        'reasoning': {'effort': 'ultra'},
      });
      final noMetadata = reopened.selectReasoningFrom(
        reopened,
        refreshed: true,
      );
      expect(noMetadata.customReasoning, isNull);
      expect(noMetadata.reasoningEffort, ModelReasoningEffort.providerDefault);
      expect(noMetadata.capabilities.reasoningParameters, isEmpty);
      final optional = refresh(
        router,
        limits(null, mandatory: false),
      ).copyWith(reasoningEffort: ModelReasoningEffort.none);
      expect(optional.capabilities.reasoningParameters, {
        'reasoning': {'effort': 'none'},
      });
      final required = refresh(optional, limits(null));
      expect(required.capabilities.reasoningParameters, isEmpty);
      expect(
        required.capabilities.supportedEfforts,
        isNot(contains(ModelReasoningEffort.none)),
      );
      expect(
        ModelEffortInfo.fromModel(Uri.parse(router.apiBaseUrl), {
          'supported_parameters': ['reasoning'],
          'reasoning': {'default_enabled': true},
        }),
        isNull,
      );
      final forced = CustomReasoningParameters.forEndpoint(
        baseUrl: router.apiBaseUrl,
        model: router.model,
        field: CustomReasoningField.routerEnabled,
        value: 'disabled',
      );
      expect(
        selected
            .copyWith(
              reasoningEffort: ModelReasoningEffort.custom,
              customReasoning: forced,
            )
            .capabilities
            .reasoningParameters,
        isEmpty,
      );
    },
  );

  test(
    'model names never grant a new DeepSeek version an undocumented switch',
    () {
      final config = _endpoint(
        'https://api.deepseek.com',
        'deepseek-unknown-next',
      );
      final info = ModelEffortInfo.fromModel(
        Uri.parse('https://api.deepseek.com/v1'),
        {
          'effort': {
            'supported_levels': ['none', 'minimal', 'high', 'ultra'],
          },
        },
      )!;
      final selection = config.selectReasoningFrom(
        config,
        refreshed: true,
        advertised: info,
      );
      expect(selection.capabilities.supportsThinkingSwitch, isFalse);
      expect(selection.capabilities.supportedEfforts, {
        ModelReasoningEffort.minimal,
        ModelReasoningEffort.high,
      });
      expect(selection.capabilities.additionalEfforts, ['ultra']);
      expect(
        selection
            .copyWith(reasoningEffort: ModelReasoningEffort.high)
            .capabilities
            .reasoningParameters,
        {'reasoning_effort': 'high'},
      );
      final plain = _endpoint(
        'https://relay.example/v1',
        'deepseek-unknown-next',
      );
      expect(
        plain.selectReasoningFrom(selection).capabilities.supportedEfforts,
        isEmpty,
      );
      expect(
        ModelEffortInfo.fromModel(Uri.parse(plain.apiBaseUrl), {
          'reasoning': {
            'supported_efforts': ['low', 'high'],
          },
          'effort': {
            'supported_levels': ['high'],
          },
        }),
        isNull,
      );
    },
  );

  test(
    'a DeepSeek ID has different wire controls on different services',
    () async {
      const ali = 'https://dashscope.aliyuncs.com/compatible-mode/v1';
      final capture = await _Capture.start();
      const highMax = {ModelReasoningEffort.high, ModelReasoningEffort.max};
      const lowHighMax = {ModelReasoningEffort.low, ...highMax};
      for (final (url, model, levels, field, value) in [
        (
          'https://api.deepseek.com',
          'deepseek-v4-pro',
          lowHighMax,
          'thinking',
          const {'type': 'disabled'},
        ),
        (ali, 'deepseek-v4-pro', highMax, 'enable_thinking', false),
        (ali, 'deepseek-v4-pro-0813', lowHighMax, 'enable_thinking', false),
        (ali, 'deepseek-v4.1-flash', lowHighMax, 'enable_thinking', false),
      ]) {
        final cfg = _endpoint(url, model).copyWith(
          reasoningEffort: ModelReasoningEffort.max,
          thinkingMode: ModelThinkingMode.disabled,
        );
        expect(cfg.capabilities.supportedEfforts, levels, reason: model);
        for (final stream in [false, true]) {
          await capture.send(cfg, stream: stream);
          final request = capture.requests.last;
          expect(request[field], value);
          expect(
            request.containsKey(
              field == 'thinking' ? 'enable_thinking' : 'thinking',
            ),
            isFalse,
          );
          expect(request.containsKey('reasoning_effort'), isFalse);
        }
      }
      for (final id in [
        'deepseek-r1-distill-qwen-32b',
        'siliconflow/deepseek-r1-0528',
        'vanchin/deepseek-r1',
      ]) {
        final cfg = _endpoint(ali, id).copyWith(
          tokenSavingMode: true,
          thinkingMode: ModelThinkingMode.disabled,
        );
        expect(cfg.capabilities.requiresThinking, isTrue);
        expect(cfg.capabilities.ordinaryBodyReasoningParameters, isEmpty);
        expect(cfg.capabilities.supportsThinkingSwitch, isFalse);
        for (final stream in [false, true]) {
          await capture.send(cfg, stream: stream);
          final request = capture.requests.last;
          expect(request.containsKey('enable_thinking'), isFalse);
          expect(request.containsKey('thinking'), isFalse);
          expect(request.containsKey('reasoning_effort'), isFalse);
        }
        final old = CustomReasoningParameters.forEndpoint(
          baseUrl: ali,
          model: id,
          field: CustomReasoningField.enableThinking,
          value: 'disabled',
        );
        expect(
          cfg
              .copyWith(
                reasoningEffort: ModelReasoningEffort.custom,
                customReasoning: old,
              )
              .capabilities
              .reasoningParameters,
          isEmpty,
        );
      }
    },
  );

  test(
    'mandatory model metadata overrides the legacy EdgeFN automatic switch',
    () async {
      final legacy = _endpoint(
        'https://api.edgefn.net/v1',
        'DeepSeek-V4-Flash-0731',
      ).copyWith(tokenSavingMode: true);
      expect(legacy.automaticThinkingDisabled, isTrue);
      final refreshed = legacy.selectReasoningFrom(
        legacy,
        refreshed: true,
        advertised: ModelEffortInfo.fromModel(Uri.parse(legacy.apiBaseUrl), {
          'reasoning_required': true,
          'supported_reasoning_efforts': ['none', 'low', 'high'],
        }),
      );
      final reopened = TranslationConfig.fromJson(refreshed.toJson());
      expect(reopened.capabilities.requiresThinking, isTrue);
      expect(reopened.automaticThinkingDisabled, isFalse);
      expect(reopened.capabilities.supportsThinkingSwitch, isFalse);
      expect(reopened.capabilities.ordinaryBodyReasoningParameters, {
        'reasoning_effort': 'low',
      });
      final capture = await _Capture.start();
      await capture.send(reopened);
      final request = capture.requests.single;
      expect(request.containsKey('thinking'), isFalse);
      expect(request.containsKey('enable_thinking'), isFalse);
      expect(request['reasoning_effort'], isNot('none'));
    },
  );

  test(
    'mandatory metadata never becomes a manual off option or survives a switch as stale configuration',
    () {
      final config = _endpoint('https://relay.example/v1', 'fresh');
      final base = Uri.parse(config.apiBaseUrl);
      final known = ModelEffortInfo.fromModel(base, {
        'supported_reasoning_efforts': [
          'off',
          'none',
          'disabled',
          'low',
          'extra_high',
          'no_thinking',
          'false',
        ],
        'reasoning_required': true,
      })!;
      expect(known.levels, ['low', 'extra_high']);
      expect(
        ModelEffortInfo.fromModel(base, {
          'reasoning_required': true,
        })!.mandatory,
        isTrue,
      );
      final old = config.copyWith(
        customReasoning: CustomReasoningParameters.forEndpoint(
          baseUrl: config.apiBaseUrl,
          model: config.model,
          field: CustomReasoningField.enableThinking,
          value: 'disabled',
        ),
      );
      final next = old.selectReasoningFrom(
        old,
        refreshed: true,
        advertised: known,
      );
      expect(next.customReasoning, isNull);
      expect(next.capabilities.supportsThinkingSwitch, isFalse);
      expect(next.capabilities.requiresThinking, isTrue);
    },
  );

  test(
    'provider defaults and a declared router budget survive a reload without forcing a level',
    () async {
      final capture = await _Capture.start();
      final ds = _endpoint('https://api.deepseek.com', 'deepseek-next');
      ModelEffortInfo dsInfo(String advertisedDefault) =>
          ModelEffortInfo.fromModel(Uri.parse('https://api.deepseek.com/v1'), {
            'effort': {
              'supported_levels': ['low', 'high', 'max'],
              'default_level': advertisedDefault,
            },
          })!;
      final selected = ds.selectReasoningFrom(
        ds,
        refreshed: true,
        advertised: dsInfo('high'),
      );
      final reopened = TranslationConfig.fromJson(selected.toJson());
      expect(reopened.advertisedEfforts!.defaultLevel, 'high');
      expect(dsInfo('invalid').defaultLevel, isNull);
      expect(reopened.capabilities.reasoningParameters, isEmpty);
      final router = _endpoint('https://openrouter.ai/api/v1', 'lab/next');
      final info = ModelEffortInfo.fromModel(Uri.parse(router.apiBaseUrl), {
        'reasoning': {
          'mandatory': true,
          'supports_max_tokens': true,
          'default_enabled': false,
        },
      })!;
      final active = router.selectReasoningFrom(
        router,
        refreshed: true,
        advertised: info,
      );
      expect(active.capabilities.requiresThinking, isTrue);
      expect(active.capabilities.supportsRouterBudget, isTrue);
      expect(active.capabilities.supportedEfforts, isEmpty);
      expect(active.advertisedEfforts!.offByDefault, isFalse);
      final configured = active.copyWith(
        reasoningEffort: ModelReasoningEffort.custom,
        customReasoning: CustomReasoningParameters.forEndpoint(
          baseUrl: active.apiBaseUrl,
          model: active.model,
          field: CustomReasoningField.routerBudget,
          value: '64',
        ),
      );
      await capture.send(TranslationConfig.fromJson(configured.toJson()));
      expect(capture.requests.last['reasoning'], {'max_tokens': 64});
      final fresh = configured.selectReasoningFrom(
        configured,
        refreshed: true,
        advertised: ModelEffortInfo.fromModel(Uri.parse(router.apiBaseUrl), {
          'reasoning': {
            'supported_efforts': ['none', 'high', 'persistent'],
            'default_effort': 'none',
          },
        }),
      );
      expect(fresh.advertisedEfforts!.offByDefault, isTrue);
      expect(fresh.capabilities.supportsRouterBudget, isFalse);
      expect(fresh.capabilities.additionalEfforts, isEmpty);
      expect(fresh.capabilities.reasoningParameters, isEmpty);
      expect(fresh.customReasoning, isNull);
    },
  );

  test(
    'a newly advertised level keeps the official thinking switch and respects disabled',
    () async {
      final capture = await _Capture.start();
      final original = _endpoint('https://api.deepseek.com', 'deepseek-flash');
      final cfg = original
          .selectReasoningFrom(
            original,
            refreshed: true,
            advertised: ModelEffortInfo.fromModel(
              Uri.parse('https://api.deepseek.com/v1'),
              {
                'effort': {
                  'supported_levels': ['low', 'high', 'ultra'],
                },
              },
            ),
          )
          .copyWith(
            reasoningEffort: ModelReasoningEffort.custom,
            customReasoning: CustomReasoningParameters.forEndpoint(
              baseUrl: original.apiBaseUrl,
              model: original.model,
              field: CustomReasoningField.effort,
              value: 'ultra',
            ),
          );
      await capture.send(cfg.copyWith(thinkingMode: ModelThinkingMode.enabled));
      expect(capture.requests.last['thinking'], {'type': 'enabled'});
      expect(capture.requests.last['reasoning_effort'], 'ultra');
      await capture.send(
        cfg.copyWith(thinkingMode: ModelThinkingMode.disabled),
      );
      expect(capture.requests.last['thinking'], {'type': 'disabled'});
      expect(capture.requests.last.containsKey('reasoning_effort'), isFalse);
    },
  );

  test('one immutable configuration reuses its resolved request fields', () {
    final config = _endpoint(
      'https://api.deepseek.com',
      'deepseek-flash',
    ).copyWith(thinkingMode: ModelThinkingMode.disabled);
    final resolved = config.capabilities;
    expect(config.capabilities, same(resolved));
    final child = resolved.reasoningParameters['thinking'] as Map;
    expect(() => child['type'] = 'enabled', throwsUnsupportedError);
    expect(
      config
          .copyWith(thinkingMode: ModelThinkingMode.enabled)
          .capabilities
          .reasoningParameters,
      {
        'thinking': {'type': 'enabled'},
      },
    );
    expect(config.capabilities.reasoningParameters, {
      'thinking': {'type': 'disabled'},
    });
  });

  test('registry and transport share the official completion endpoint', () {
    for (final base in [
      'https://api.z.ai/api/paas/v4',
      'https://api.z.ai/api/paas/v4/chat/completions',
    ]) {
      expect(_client.normalizedBaseUrl(base), 'https://api.z.ai/api/paas/v4');
      expect(
        _endpoint(base, 'glm-5.3').capabilities.contextWindowTokens,
        1000000,
      );
    }
    expect(
      _endpoint(
        'api.openai.com/v1/chat/completions',
        'gpt-5.2',
      ).capabilities.supportedEfforts,
      contains(ModelReasoningEffort.xhigh),
    );
    expect(
      _client.normalizedBaseUrl('https://gateway.example/api/paas/v4'),
      'https://gateway.example/api/paas/v4/v1',
    );
  });

  test(
    'provider default omits all reasoning fields in both request modes',
    () async {
      final capture = await _Capture.start();
      final config = TranslationConfig.defaults().copyWith(
        tokenSavingMode: true,
        reasoningEffort: ModelReasoningEffort.providerDefault,
        thinkingMode: ModelThinkingMode.enabled,
      );
      const reasoningKeys = [
        'reasoning_effort',
        'reasoning',
        'thinking',
        'enable_thinking',
        'thinking_budget',
      ];
      for (final stream in [false, true]) {
        await capture.send(
          config,
          stream: stream,
          data: {
            '_folioFerryBudgetedBody': true,
            '_folioFerryPreferLowReasoning': true,
            for (final key in reasoningKeys) key: 'should be omitted',
          },
        );
        final request = capture.requests.last;
        expect(reasoningKeys.any(request.containsKey), isFalse);
        expect(
          request.keys.any((key) => key.startsWith('_folioFerry')),
          isFalse,
        );
        expect(request['max_tokens'], 137);
        expect(request['stream'], stream ? true : null);
      }
    },
  );

  test(
    'ordinary-body policy is verified, explicit choices win, and budget does not retry',
    () async {
      final capture = await _Capture.start();
      final deepSeek = TranslationConfig.defaults().copyWith(
        tokenSavingMode: true,
      );
      const body = {
        '_folioFerryBudgetedBody': true,
        '_folioFerryPreferLowReasoning': true,
      };
      capture.finishReason = 'length';
      await capture.send(deepSeek, data: body);
      expect(capture.requests, hasLength(1));
      expect(capture.requests.single['thinking'], {'type': 'disabled'});
      expect(capture.requests.single['max_tokens'], 137);

      capture.finishReason = 'stop';
      await capture.send(deepSeek, data: {'_folioFerryBudgetedBody': true});
      expect(capture.requests.last.containsKey('thinking'), isFalse);
      await capture.send(
        deepSeek.copyWith(reasoningEffort: ModelReasoningEffort.high),
        data: body,
      );
      expect(capture.requests.last['reasoning_effort'], 'high');
      expect(capture.requests.last.containsKey('thinking'), isFalse);
      await capture.send(
        deepSeek.copyWith(thinkingMode: ModelThinkingMode.enabled),
        data: body,
      );
      expect(capture.requests.last['thinking'], {'type': 'enabled'});
      await capture.send(
        deepSeek.copyWith(apiBaseUrl: 'https://proxy.example/v1'),
        data: body,
      );
      expect(capture.requests.last.containsKey('thinking'), isFalse);
    },
  );

  test(
    'OpenAI uses exact effort and native completion limit in both request modes',
    () async {
      final capture = await _Capture.start();
      final config = _endpoint('https://api.openai.com/v1', 'gpt-5.4').copyWith(
        tokenSavingMode: true,
        reasoningEffort: ModelReasoningEffort.xhigh,
      );
      for (final stream in [false, true]) {
        await capture.send(
          config,
          stream: stream,
          data: {
            '_folioFerryBudgetedBody': true,
            '_folioFerryPreferLowReasoning': true,
            'temperature': 0.2,
          },
        );
        final request = capture.requests.last;
        expect(request['reasoning_effort'], 'xhigh');
        expect(request['max_completion_tokens'], 137);
        expect(request.containsKey('max_tokens'), isFalse);
        expect(request.containsKey('temperature'), isFalse);
      }
    },
  );

  test(
    'custom reasoning declarations are allowlisted and scoped to their route',
    () async {
      final capture = await _Capture.start();
      final config = _endpoint('https://proxy.example/v1', 'private-model');
      for (final (field, value, sentKey, sentValue) in [
        (CustomReasoningField.effort, 'medium', 'reasoning_effort', 'medium'),
        (
          CustomReasoningField.enableThinking,
          'disabled',
          'enable_thinking',
          false,
        ),
        (CustomReasoningField.thinkingBudget, '1024', 'thinking_budget', 1024),
        (
          CustomReasoningField.routerEffort,
          'xhigh',
          'reasoning',
          {'effort': 'xhigh'},
        ),
      ]) {
        final parameters = CustomReasoningParameters.forEndpoint(
          baseUrl: config.apiBaseUrl,
          model: config.model,
          field: field,
          value: value,
        );
        expect(parameters, isNotNull);
        final restored = TranslationConfig.fromJson(
          config
              .copyWith(
                customReasoning: parameters,
                reasoningEffort: ModelReasoningEffort.custom,
              )
              .toJson(),
        );
        await capture.send(restored);
        expect(capture.requests.last[sentKey], sentValue);
        await capture.send(restored.copyWith(model: 'other-model'));
        expect(capture.requests.last.containsKey(sentKey), isFalse);
        await capture.send(
          restored.copyWith(apiBaseUrl: 'https://proxy.example/other'),
        );
        expect(capture.requests.last.containsKey(sentKey), isFalse);
      }
      expect(
        CustomReasoningParameters.forEndpoint(
          baseUrl: config.apiBaseUrl,
          model: config.model,
          field: CustomReasoningField.effort,
          value: '{"messages": []}',
        ),
        isNull,
      );
    },
  );

  test('explicit and default thinking keep adaptive body headroom', () {
    final config = TranslationConfig.defaults().copyWith(tokenSavingMode: true);
    expect(
      config.capabilities.bodyNeedsReasoningHeadroom(preferLowReasoning: true),
      isFalse,
    );
    expect(
      config.capabilities.bodyNeedsReasoningHeadroom(preferLowReasoning: false),
      isTrue,
    );
    for (final effort in [
      ModelReasoningEffort.high,
      ModelReasoningEffort.providerDefault,
    ]) {
      expect(
        config
            .copyWith(reasoningEffort: effort)
            .capabilities
            .bodyNeedsReasoningHeadroom(preferLowReasoning: true),
        isTrue,
      );
    }
    expect(
      config
          .copyWith(thinkingMode: ModelThinkingMode.disabled)
          .capabilities
          .bodyNeedsReasoningHeadroom(preferLowReasoning: true),
      isFalse,
    );
  });

  test('mode and explicit reasoning changes are isolated in artifact keys', () {
    final config = TranslationConfig.defaults();
    String key(TranslationConfig config) => TranslationArtifactCache.key(
      config,
      'semanticDraft',
      {'fixture': true},
    );
    expect(key(config.copyWith(tokenSavingMode: true)), isNot(key(config)));
    expect(
      key(config.copyWith(thinkingMode: ModelThinkingMode.disabled)),
      isNot(key(config)),
    );
    expect(
      key(
        config.copyWith(reasoningEffort: ModelReasoningEffort.providerDefault),
      ),
      key(config),
    );
  });
}

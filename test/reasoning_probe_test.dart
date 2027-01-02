import 'dart:convert';
import 'dart:io';

import 'package:epub_translator_flutter/features/settings/application/reasoning_probe.dart';
import 'package:epub_translator_flutter/features/settings/infrastructure/reasoning_probe_store.dart';
import 'package:epub_translator_flutter/features/translation/domain/models/translation_config.dart';
import 'package:flutter_test/flutter_test.dart';

TranslationConfig _model(String url, String id) => TranslationConfig.defaults()
    .copyWith(apiBaseUrl: url, model: id, apiKey: 'test-only-private-key');

void main() {
  final deepSeek = _model('https://api.deepseek.com', 'deepseek-flash');
  final plan = ProbePlan.forConfig(deepSeek);
  const ali = 'https://dashscope.aliyuncs.com/compatible-mode/v1';

  test(
    'a probe has explicit bounded choices independent of normal translation settings',
    () {
      expect(plan.defaults.map((c) => c.value), ['disabled', 'low', 'max']);
      expect(plan.choices.map((c) => c.value), [
        'disabled',
        'low',
        'high',
        'max',
      ]);
      final off = plan.choices.first;
      expect(off.parameters, {
        'thinking': {'type': 'disabled'},
      });
      expect(plan.choices[1].parameters, {
        'thinking': {'type': 'enabled'},
        'reasoning_effort': 'low',
      });
      expect(() => plan.select(plan.choices), throwsArgumentError);
      expect(() => plan.select([off, off]), throwsArgumentError);
      final same = ProbePlan.forConfig(
        deepSeek.copyWith(
          tokenSavingMode: true,
          reasoningEffort: ModelReasoningEffort.providerDefault,
          thinkingMode: ModelThinkingMode.disabled,
        ),
      );
      expect(
        same.choices.map((c) => c.parameters),
        plan.choices.map((c) => c.parameters),
      );
      final dash = ProbePlan.forConfig(_model(ali, 'deepseek-v4-pro'));
      expect(dash.defaults.map((c) => c.value), ['disabled', 'high', 'max']);
      expect(dash.defaults.first.parameters, {'enable_thinking': false});
      expect(() => plan.select(dash.defaults), throwsArgumentError);
    },
  );

  test('mandatory models never offer off, including probe-only templates', () {
    final r1 = _model(ali, 'deepseek-r1-distill-qwen-32b');
    for (final dialect in ProbeDialect.values) {
      final locked = ProbePlan.forConfig(r1, trial: dialect);
      expect(locked.choices, isEmpty);
      expect(locked.allowTrial, isFalse);
    }
    final cfg = _model('https://openrouter.ai/api/v1', 'test/future');
    final selected = cfg.selectReasoningFrom(
      cfg,
      refreshed: true,
      advertised: ModelEffortInfo.fromModel(Uri.parse(cfg.apiBaseUrl), {
        'reasoning': {
          'mandatory': true,
          'supported_efforts': ['none', 'low', 'ultra'],
        },
      }),
    );
    final router = ProbePlan.forConfig(selected, trial: ProbeDialect.deepSeek);
    expect(router.allowTrial, isFalse);
    expect(router.defaults.map((c) => c.parameters), [
      {
        'reasoning': {'effort': 'low'},
      },
      {
        'reasoning': {'effort': 'ultra'},
      },
    ]);
    final switchOnly = ProbePlan.forConfig(_model(ali, 'qwen3.5-plus'));
    expect(switchOnly.defaults.map((c) => c.parameters), [
      {'enable_thinking': false},
      {'enable_thinking': true},
    ]);
  });

  test(
    'budget test values stay inside the output cap and a restricted effort list takes priority',
    () {
      final cfg = _model('https://openrouter.ai/api/v1', 'agency/future');
      final restricted = cfg.selectReasoningFrom(
        cfg,
        refreshed: true,
        advertised: ModelEffortInfo.fromModel(Uri.parse(cfg.apiBaseUrl), {
          'reasoning': {'mandatory': true, 'supports_max_tokens': true},
        }),
      );
      final plan = ProbePlan.forConfig(restricted);
      expect(plan.defaults.map((v) => v.parameters), [
        {
          'reasoning': {'max_tokens': 64},
        },
        {
          'reasoning': {'max_tokens': 256},
        },
      ]);
      expect(plan.defaults.every((v) => !v.off), isTrue);
    },
  );

  test(
    'unknown relays need an explicit trial dialect and never change stored preferences',
    () {
      final cfg = _model('https://unlisted.invalid/v1', 'deepseek-v4-pro');
      final before = cfg.toJson();
      final plain = ProbePlan.forConfig(cfg);
      expect(plain.allowTrial, isTrue);
      expect(plain.choices, isEmpty);
      final trial = ProbePlan.forConfig(cfg, trial: ProbeDialect.deepSeek);
      expect(trial.defaults.map((c) => c.value), ['disabled', 'low', 'high']);
      expect(trial.choices.last.value, 'max');
      expect(trial.defaults.first.parameters, {
        'thinking': {'type': 'disabled'},
      });
      final openai = ProbePlan.forConfig(cfg, trial: ProbeDialect.effort);
      expect(openai.defaults.first.parameters, {'reasoning_effort': 'none'});
      expect(
        openai.choices.map((c) => c.value),
        containsAll(['medium', 'xhigh']),
      );
      for (final dialect in ProbeDialect.values) {
        final plan = ProbePlan.forConfig(cfg, trial: dialect);
        expect(plan.select(plan.defaults).length, inInclusiveRange(2, 3));
      }
      expect(cfg.toJson(), before);
      final oai = ProbePlan.forConfig(
        _model('https://api.openai.com/v1', 'gpt-5.4'),
      );
      expect(oai.defaults.first.parameters, {'reasoning_effort': 'none'});
      expect(oai.choices.last.parameters, {'reasoning_effort': 'xhigh'});
    },
  );

  ProbeReport report(List<int?> off, List<int?> low, List<int?> high) {
    final raw = [off, low, high];
    return ProbeReport(DateTime.utc(2026, 12, 28), [
      for (var i = 0; i < 3; i++)
        ProbeRow(plan.defaults[i], [
          for (final value in raw[i])
            value == null
                ? const ProbeSample.failure(ProbeIssue.missingUsage)
                : ProbeSample.count(value),
        ]),
    ]);
  }

  test('only consistent, paired explicit usage is verified', () {
    final good = report([0, 0], [24, 48], [108, 149]);
    expect(good.status, ProbeStatus.verified);
    expect(good.checks.map((v) => v.reason), [
      ProbeReason.offClean,
      ProbeReason.separated,
    ]);
    final leaking = report([25, 9], [46, 43], [209, 145]);
    expect(leaking.checks.first.status, ProbeStatus.suspected);
    expect(leaking.checks.first.reason, ProbeReason.offUsed);
    final flat = report([0, 0], [42, 37], [43, 37]);
    expect(flat.checks.first.status, ProbeStatus.verified);
    expect(flat.checks.last.status, ProbeStatus.suspected);
    expect(flat.status, ProbeStatus.suspected);
    final ambiguous = report([0, 0], [20, 55], [134, 11]);
    expect(ambiguous.checks.last.status, ProbeStatus.unknown);
    expect(ambiguous.status, ProbeStatus.unknown);
    expect(
      report([0, 0], [0, 0], [0, 0]).checks.first.status,
      ProbeStatus.unknown,
    );
    expect(
      report([0, 0], [0, 0], [3, 8]).checks.last.status,
      isNot(ProbeStatus.verified),
    );
    expect(
      report([0, 0], [30, 25], [34, 27]).checks.last.status,
      isNot(ProbeStatus.verified),
    );
    expect(
      report([0, 0], [96, 82], [36, 31]).checks.last.status,
      isNot(ProbeStatus.verified),
    );
  });

  test('missing, rejected and truncated evidence remains distinguishable', () {
    final missing = report([null], [null], [null]);
    expect(missing.status, ProbeStatus.unknown);
    expect(
      missing.checks.every((v) => v.status == ProbeStatus.unknown),
      isTrue,
    );
    expect(report([0, 0], [null], [30, 70]).status, ProbeStatus.unknown);
    expect(report([0], [37, 63], [212, 200]).status, ProbeStatus.unknown);
    final limited = ProbeReport(DateTime.now(), [
      ProbeRow(plan.defaults[0], [
        const ProbeSample.count(0),
        const ProbeSample.count(0),
      ]),
      ProbeRow(plan.defaults[1], [
        const ProbeSample.failure(ProbeIssue.truncated),
      ]),
    ]);
    expect(limited.status, ProbeStatus.unknown);
    final rejected = ProbeReport(DateTime.now(), [
      ProbeRow(plan.defaults[0], [
        const ProbeSample.failure(ProbeIssue.rejected, httpStatus: 422),
      ]),
      ProbeRow(plan.defaults[1], [const ProbeSample.count(60)]),
    ]);
    expect(rejected.status, ProbeStatus.rejected);
    expect(rejected.rows.first.samples.single.httpStatus, 422);
    expect(
      ProbeReport.fromJson(rejected.toJson())!.status,
      ProbeStatus.rejected,
    );
  });

  test(
    'saved evidence is bounded, keyed only by canonical URL and model, and can be cleared',
    () async {
      final root = await Directory.systemTemp.createTemp('ff-probe-store');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/tests.json');
      final store = ReasoningProbeStore(file: file);
      final sample = report([0, 0], [18, 32], [104, 106]);
      final relay = _model(
        'https://relay.invalid/path/v1?zone=private-query',
        'same-id',
      );
      final other = relay.copyWith(model: 'another-id');
      expect(await store.load(relay), isNull);
      await Future.wait([
        store.save(relay, sample),
        store.save(other, report([0, 0], [31, 35], [31, 35])),
      ]);
      final reloaded = ReasoningProbeStore(file: file);
      expect(
        (await reloaded.load(relay.copyWith(apiKey: 'another-key')))!.status,
        ProbeStatus.verified,
      );
      expect((await reloaded.load(other))!.status, ProbeStatus.suspected);
      expect(
        await store.load(
          relay.copyWith(apiBaseUrl: 'https://elsewhere.invalid'),
        ),
        isNull,
      );
      await store.save(deepSeek, sample);
      expect(
        (await store.load(
          deepSeek.copyWith(
            apiBaseUrl: 'https://api.deepseek.com/v1/chat/completions',
          ),
        ))!.status,
        ProbeStatus.verified,
      );
      final json = await file.readAsString();
      for (final sensitive in [
        relay.apiKey,
        'same-id',
        'private-query',
        'relay.invalid',
        'messages',
        'Authorization',
        'reasoning_content',
      ]) {
        expect(json, isNot(contains(sensitive)));
      }
      expect(jsonDecode(json), isA<Map<dynamic, dynamic>>());
      await store.clear(relay);
      expect(await store.load(relay), isNull);
      expect(await store.load(other), isNotNull);
      for (var i = 0; i < ReasoningProbeStore.limit + 1; i++) {
        await store.save(other.copyWith(model: 'test-$i'), sample);
      }
      expect(await store.load(other), isNull);
      expect(
        await store.load(
          other.copyWith(model: 'test-${ReasoningProbeStore.limit}'),
        ),
        isNotNull,
      );
    },
  );
}

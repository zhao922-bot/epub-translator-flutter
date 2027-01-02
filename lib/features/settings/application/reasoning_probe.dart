import 'dart:math' as math;

import '../../translation/domain/models/translation_config.dart';

enum ProbeInputProblem { address, key, model, proxy }

/// For undocumented gateways these are hypotheses, never saved model rules.
enum ProbeDialect {
  effort,
  deepSeek,
  enableWithEffort,
  thinking,
  enableThinking,
  routerEffort,
  routerEnabled,
  thinkingBudget,
  routerBudget,
}

enum ProbeStatus { verified, rejected, suspected, unknown }

enum ProbeIssue {
  missingUsage,
  inconsistentUsage,
  truncated,
  rejected,
  access,
  rateLimit,
  timeout,
  network,
  invalidResponse,
  http,
}

enum ProbeReason {
  offClean,
  offUsed,
  noControl,
  separated,
  similar,
  noTrend,
  incomplete,
  rejected,
}

class ProbeChoice {
  const ProbeChoice._(this.field, this.value, [this.enable]);
  final CustomReasoningField? field;
  final String value;
  final CustomReasoningField? enable;

  bool get off => value == 'disabled' || value == 'none';
  Map<String, Object> get parameters => {
    if (enable != null) ...enable!.parametersFor('enabled'),
    if (field != null) ...field!.parametersFor(value),
  };

  String get wire => [
    if (enable != null) '${enable!.wireLabel}=${_display(enable!, 'enabled')}',
    if (field != null) '${field!.wireLabel}=${_display(field!, value)}',
  ].join(' · ');

  static String _display(CustomReasoningField field, String value) =>
      field == CustomReasoningField.enableThinking ||
          field == CustomReasoningField.routerEnabled
      ? (value == 'enabled' ? 'true' : 'false')
      : value;

  Map<String, Object> toJson() => {
    'field': ?field?.name,
    'value': value,
    'enable': ?enable?.name,
  };

  static ProbeChoice? _read(Object? raw) {
    if (raw is! Map || raw['value'] is! String) return null;
    final value = raw['value'] as String;
    final field = CustomReasoningField.values.asNameMap()[raw['field']];
    final enable = CustomReasoningField.values.asNameMap()[raw['enable']];
    if (field == null) {
      return raw['field'] == null && raw['enable'] == null && value == 'default'
          ? const ProbeChoice._(null, 'default')
          : null;
    }
    if (field.normalizeValue(value) != value) return null;
    if (raw['enable'] != null &&
        (field != CustomReasoningField.effort ||
            !const {
              CustomReasoningField.thinkingType,
              CustomReasoningField.enableThinking,
            }.contains(enable) ||
            value == 'none')) {
      return null;
    }
    return ProbeChoice._(field, value, enable);
  }
}

class ProbePlan {
  ProbePlan._(this.config, this.allowTrial, List<ProbeChoice> choices)
    : choices = List.unmodifiable(choices);

  static const outputLimit = 512;
  static const maxChoices = 3;
  static const questions = 2;

  /// In-memory snapshot only. Never included in the report or logs.
  final TranslationConfig config;
  final bool allowTrial;
  final List<ProbeChoice> choices;

  List<ProbeChoice> get defaults {
    if (choices.length <= maxChoices) return choices;
    if (allowTrial && choices.first.off) {
      return [
        choices.first,
        for (final choice in choices)
          if (const {'low', 'high'}.contains(choice.value)) choice,
      ];
    }
    return [choices.first, if (choices.first.off) choices[1], choices.last];
  }

  /// A report read from disk can never be replayed as a paid request.
  List<ProbeChoice> select(Iterable<ProbeChoice> requested) {
    final picked = requested.toList();
    if (picked.length < 2 ||
        picked.length > maxChoices ||
        picked.toSet().length != picked.length ||
        !picked.every(choices.contains)) {
      throw ArgumentError('Invalid probe selection');
    }
    return [
      for (final choice in choices)
        if (picked.contains(choice)) choice,
    ];
  }

  factory ProbePlan.forConfig(TranslationConfig config, {ProbeDialect? trial}) {
    final caps = config.capabilities;
    final choices = <ProbeChoice>[];
    var toggle = caps.thinkingField;
    var field = caps.effortField;
    final levels = [
      for (final effort in ModelReasoningEffort.wireValues)
        if (caps.supportedEfforts.contains(effort)) effort.name,
      ...caps.additionalEfforts,
    ];
    final unlisted =
        !caps.requiresThinking &&
        toggle == null &&
        levels.isEmpty &&
        config.advertisedEfforts == null &&
        !caps.supportsRouterBudget;
    if (unlisted) {
      if (trial == null) return ProbePlan._(config, true, const []);
      switch (trial) {
        case ProbeDialect.effort:
        case ProbeDialect.routerEffort:
          field = trial == ProbeDialect.effort
              ? CustomReasoningField.effort
              : CustomReasoningField.routerEffort;
          levels.addAll(ModelReasoningEffort.wireValues.map((e) => e.name));
        case ProbeDialect.deepSeek:
        case ProbeDialect.enableWithEffort:
          field = CustomReasoningField.effort;
          toggle = trial == ProbeDialect.deepSeek
              ? CustomReasoningField.thinkingType
              : CustomReasoningField.enableThinking;
          levels.addAll(['low', 'high', 'max']);
        case ProbeDialect.thinking:
          toggle = CustomReasoningField.thinkingType;
        case ProbeDialect.enableThinking:
          toggle = CustomReasoningField.enableThinking;
        case ProbeDialect.routerEnabled:
          toggle = CustomReasoningField.routerEnabled;
        case ProbeDialect.thinkingBudget:
        case ProbeDialect.routerBudget:
          field = trial == ProbeDialect.thinkingBudget
              ? CustomReasoningField.thinkingBudget
              : CustomReasoningField.routerBudget;
          levels.addAll(['64', '256']);
      }
      final custom = config.customReasoning;
      if (custom != null &&
          caps.acceptsSavedCustom &&
          custom.field == field &&
          levels.isNotEmpty &&
          custom.value != 'none' &&
          !levels.contains(custom.value) &&
          (!field.isBudget || int.parse(custom.value) < outputLimit)) {
        levels.add(custom.value);
      }
    } else if (levels.isEmpty && caps.supportsRouterBudget) {
      field = CustomReasoningField.routerBudget;
      levels.addAll(['64', '256']);
    }
    if (toggle != null) {
      choices.add(ProbeChoice._(toggle, 'disabled'));
      if (levels.isEmpty) choices.add(ProbeChoice._(toggle, 'enabled'));
    }
    for (final level in levels) {
      if (level == 'none' && (caps.requiresThinking || toggle != null)) {
        continue;
      }
      choices.add(ProbeChoice._(field, level, toggle));
    }
    if (choices.length == 1) {
      choices.insert(0, const ProbeChoice._(null, 'default'));
    }
    return ProbePlan._(config, unlisted, choices);
  }
}

/// Null usage is distinct from an explicit zero, including on a 2xx response.
class ProbeSample {
  const ProbeSample.count(int value)
    : tokens = value,
      issue = null,
      httpStatus = null;
  const ProbeSample.failure(ProbeIssue problem, {this.httpStatus})
    : tokens = null,
      issue = problem;
  final int? tokens;
  final ProbeIssue? issue;
  final int? httpStatus;

  Map<String, Object> toJson() => {
    'tokens': ?tokens,
    'issue': ?issue?.name,
    'http': ?httpStatus,
  };
  static ProbeSample? _read(Object? raw) {
    if (raw is! Map) return null;
    final count = raw['tokens'];
    final code = raw['http'];
    if (code != null && (code is! int || code < 100 || code > 599)) return null;
    if (count != null) {
      return count is int &&
              count >= 0 &&
              count <= 1000000000 &&
              raw['issue'] == null &&
              code == null
          ? ProbeSample.count(count)
          : null;
    }
    final issue = ProbeIssue.values.asNameMap()[raw['issue']];
    return issue == null
        ? null
        : ProbeSample.failure(issue, httpStatus: code as int?);
  }
}

class ProbeRow {
  ProbeRow(this.choice, List<ProbeSample> samples)
    : samples = List.unmodifiable(samples);
  final ProbeChoice choice;
  final List<ProbeSample> samples;

  bool get complete =>
      samples.length == ProbePlan.questions &&
      samples.every((s) => s.tokens != null);
  bool get rejected => samples.any((s) => s.issue == ProbeIssue.rejected);

  Map<String, Object> toJson() => {
    'choice': choice.toJson(),
    'samples': samples.map((s) => s.toJson()).toList(),
  };
  static ProbeRow? _read(Object? raw) {
    if (raw is! Map) return null;
    final choice = ProbeChoice._read(raw['choice']);
    final items = raw['samples'];
    if (choice == null ||
        items is! List ||
        items.length > ProbePlan.questions) {
      return null;
    }
    final samples = items
        .map(ProbeSample._read)
        .whereType<ProbeSample>()
        .toList();
    return samples.length != items.length ? null : ProbeRow(choice, samples);
  }
}

class ProbeCheck {
  const ProbeCheck(this.reason, this.first, [this.second]);
  final ProbeReason reason;
  final ProbeRow first;
  final ProbeRow? second;
  ProbeStatus get status => switch (reason) {
    ProbeReason.offClean || ProbeReason.separated => ProbeStatus.verified,
    ProbeReason.offUsed || ProbeReason.similar => ProbeStatus.suspected,
    ProbeReason.rejected => ProbeStatus.rejected,
    _ => ProbeStatus.unknown,
  };
}

class ProbeReport {
  ProbeReport(this.at, List<ProbeRow> rows) : rows = List.unmodifiable(rows);
  final DateTime at;
  final List<ProbeRow> rows;
  int get requestCount => rows.fold(0, (n, r) => n + r.samples.length);
  late final List<ProbeCheck> checks = List.unmodifiable(_evaluate());

  ProbeStatus get status {
    final statuses = checks.map((check) => check.status).toSet();
    if (statuses.contains(ProbeStatus.rejected)) return ProbeStatus.rejected;
    if (statuses.contains(ProbeStatus.suspected)) return ProbeStatus.suspected;
    if (statuses.isEmpty || statuses.contains(ProbeStatus.unknown)) {
      return ProbeStatus.unknown;
    }
    return ProbeStatus.verified;
  }

  Iterable<ProbeCheck> _evaluate() sync* {
    final enabled = rows.where((r) => !r.choice.off && r.complete).toList();
    for (final row in rows) {
      if (!row.complete) {
        yield ProbeCheck(
          row.rejected ? ProbeReason.rejected : ProbeReason.incomplete,
          row,
        );
      } else if (row.choice.off) {
        final used = row.samples.any((s) => s.tokens! > 0);
        final control = enabled.any(
          (r) => r.samples.every((s) => s.tokens! > 0),
        );
        yield ProbeCheck(
          used
              ? ProbeReason.offUsed
              : control
              ? ProbeReason.offClean
              : ProbeReason.noControl,
          row,
        );
      }
    }
    for (var i = 0; i < enabled.length; i++) {
      for (var j = i + 1; j < enabled.length; j++) {
        yield ProbeCheck(
          _compare(enabled[i], enabled[j]),
          enabled[i],
          enabled[j],
        );
      }
    }
  }

  // Fixed paired prompts reduce sampling noise. No claims of statistical
  // significance, model identity or server intent follow from two responses.
  static ProbeReason _compare(ProbeRow left, ProbeRow right) {
    final a = left.choice;
    final b = right.choice;
    if (a.field == null || a.field != b.field) return ProbeReason.noTrend;
    int rank(ProbeChoice option) => option.field!.isBudget
        ? int.parse(option.value)
        : ModelReasoningEffort.wireValues.indexWhere(
            (e) => e.name == option.value,
          );
    final x = rank(a), y = rank(b);
    final expected = x < 0 || y < 0 ? 0 : (y - x).sign;
    bool near = true, larger = true, smaller = true;
    for (var i = 0; i < ProbePlan.questions; i++) {
      final lo = left.samples[i].tokens!;
      final hi = right.samples[i].tokens!;
      final gap = hi - lo;
      final threshold = math.max(16, math.min(lo, hi) * .25);
      near &= gap.abs() <= math.max(4, math.max(lo, hi) * .10);
      larger &= gap >= threshold;
      smaller &= -gap >= threshold;
    }
    if (near) return ProbeReason.similar;
    if ((larger && expected >= 0) || (smaller && expected <= 0)) {
      return ProbeReason.separated;
    }
    return ProbeReason.noTrend;
  }

  // Store evidence rather than trusting a saved verdict.
  Map<String, Object> toJson() => {
    'at': at.toUtc().toIso8601String(),
    'rows': rows.map((r) => r.toJson()).toList(),
  };
  static ProbeReport? fromJson(Object? raw) {
    if (raw is! Map || raw['at'] is! String) return null;
    final at = DateTime.tryParse(raw['at'] as String);
    final entries = raw['rows'];
    if (at == null ||
        entries is! List ||
        entries.length < 2 ||
        entries.length > ProbePlan.maxChoices) {
      return null;
    }
    final rows = entries.map(ProbeRow._read).whereType<ProbeRow>().toList();
    if (rows.length != entries.length ||
        rows.map((r) => r.choice.wire).toSet().length != rows.length ||
        rows.where((r) => r.choice.off).length > 1) {
      return null;
    }
    return ProbeReport(at, rows);
  }
}

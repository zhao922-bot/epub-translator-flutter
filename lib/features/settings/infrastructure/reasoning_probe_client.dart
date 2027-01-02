import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../translation/domain/models/translation_config.dart';
import '../../translation/infrastructure/epub/translation_api_client.dart';
import '../application/reasoning_probe.dart';

export '../application/reasoning_probe.dart' show ProbeInputProblem;

/// Explicit one-shot measurements, intentionally outside the normal translation
/// retry, streaming fallback, prompt, history and token accounting paths.
class ReasoningProbeClient {
  const ReasoningProbeClient({this.client = const TranslationApiClient()});

  final TranslationApiClient client;
  static const _questions = [
    'A ferry starts with 37 passengers. At each of 3 stops, 8 leave and 13 board. At the last stop 6 more leave. How many remain? Reply with just the integer.',
    'Of 120 numbered tickets, how many numbers from 1 through 120 are divisible by 4 or 6 but not both? Reply with just the integer.',
  ];

  static ProbeInputProblem? problem(TranslationConfig config) {
    try {
      const TranslationApiClient().validatedBaseUri(config.apiBaseUrl);
      if (!config.hasApiCredential) {
        return ProbeInputProblem.key;
      }
      if (RegExp(r'[\x00-\x1f\x7f]').hasMatch(config.apiKey.trim())) {
        return ProbeInputProblem.key;
      }
      if (config.model.trim().isEmpty) return ProbeInputProblem.model;
      if (TranslationApiClient.validateProxySetting(config.httpProxy) != null) {
        return ProbeInputProblem.proxy;
      }
    } on FormatException {
      return ProbeInputProblem.address;
    }
    return null;
  }

  Future<ProbeReport?> run(
    ProbePlan plan, {
    required Iterable<ProbeChoice> selected,
    required CancelToken cancelToken,
    void Function(int completed, int total)? onProgress,
  }) async {
    if (cancelToken.isCancelled) return null;
    final config = plan.config;
    if (problem(config) != null) {
      throw ArgumentError('Invalid probe configuration');
    }
    final choices = plan.select(selected);
    final maxRequests = choices.length * _questions.length;
    final samples = [for (final _ in choices) <ProbeSample>[]];
    final dio = client.buildDio(config);
    final key = config.apiKey.trim();
    if (key.isEmpty) {
      dio.options.headers.remove('Authorization');
    } else {
      dio.options.headers['Authorization'] = 'Bearer $key';
    }
    final endpoint = TranslationApiClient.chatCompletionsEndpoint(
      Uri.parse(dio.options.baseUrl),
    );
    final timeout = Duration(seconds: config.timeoutSeconds.clamp(1, 30));
    final limit = config.capabilities.usesCompletionTokenLimit
        ? 'max_completion_tokens'
        : 'max_tokens';
    final at = DateTime.now().toUtc();
    var sent = 0;
    String? servingModel;
    try {
      rounds:
      for (var q = 0; q < _questions.length; q++) {
        // A failed, unmetered or truncated setting is never retried. If fewer
        // than two choices can be compared, skip the follow-up question.
        if (q > 0 &&
            samples.where((s) => s.lastOrNull?.tokens != null).length < 2) {
          break;
        }
        for (var offset = 0; offset < choices.length; offset++) {
          if (cancelToken.isCancelled) return null;
          final i = q == 0 ? offset : choices.length - 1 - offset;
          if (q > 0 && samples[i].lastOrNull?.tokens == null) continue;
          final choice = choices[i];
          final data = <String, Object>{
            'model': config.model.trim(),
            'messages': [
              {'role': 'user', 'content': _questions[q]},
            ],
            limit: ProbePlan.outputLimit,
            ...choice.parameters,
          };
          ProbeSample sample;
          try {
            final response = await _post(
              dio,
              endpoint,
              data,
              cancelToken,
            ).timeout(timeout);
            sample = _interpret(response.status, response.body, choice);
            final model = response.body is Map
                ? (response.body as Map)['model']
                : null;
            if (sample.tokens != null && model is String && model.isNotEmpty) {
              servingModel ??= model;
              if (servingModel != model) {
                sample = const ProbeSample.failure(
                  ProbeIssue.inconsistentUsage,
                );
              }
            }
          } on TimeoutException {
            sample = const ProbeSample.failure(ProbeIssue.timeout);
          } on DioException catch (error) {
            if (cancelToken.isCancelled || CancelToken.isCancel(error)) {
              return null;
            }
            sample = ProbeSample.failure(
              TranslationApiClient.isRequestTimeout(error)
                  ? ProbeIssue.timeout
                  : ProbeIssue.network,
            );
          } on FormatException {
            sample = const ProbeSample.failure(ProbeIssue.invalidResponse);
          } on Object {
            sample = const ProbeSample.failure(ProbeIssue.network);
          }
          if (cancelToken.isCancelled) return null;
          samples[i].add(sample);
          sent++;
          onProgress?.call(sent, maxRequests);
          if (cancelToken.isCancelled) return null;
          switch (sample.issue) {
            case null:
            case ProbeIssue.rejected:
            case ProbeIssue.missingUsage:
            case ProbeIssue.truncated:
              break;
            default:
              break rounds;
          }
        }
      }
      if (cancelToken.isCancelled) return null;
      return ProbeReport(at, [
        for (var i = 0; i < choices.length; i++)
          ProbeRow(choices[i], samples[i]),
      ]);
    } finally {
      dio.close(force: true);
    }
  }

  static Future<({int status, Object? body})> _post(
    Dio dio,
    Uri endpoint,
    Map<String, Object> data,
    CancelToken token,
  ) async {
    final response = await dio.postUri<ResponseBody>(
      endpoint,
      data: data,
      cancelToken: token,
      options: Options(
        responseType: ResponseType.stream,
        followRedirects: false,
        validateStatus: (_) => true,
        extra: const {'requestKind': 'reasoningProbe'},
      ),
    );
    final status = response.statusCode ?? 0;
    if (status != 400 && status != 422 && status != 200) {
      await response.data?.stream.listen(null).cancel();
      return (status: status, body: null);
    }
    if (response.data == null) throw const FormatException();
    final bytes = <int>[];
    await for (final chunk in response.data!.stream) {
      if (token.isCancelled || bytes.length + chunk.length > 256 * 1024) {
        throw const FormatException();
      }
      bytes.addAll(chunk);
    }
    final text = utf8.decode(bytes);
    try {
      return (status: status, body: jsonDecode(text));
    } on FormatException {
      if (status != 200) return (status: status, body: text);
      rethrow;
    }
  }

  static ProbeSample _interpret(int status, Object? body, ProbeChoice choice) {
    if (status != 200 || (body is Map && body['error'] != null)) {
      final issue = switch (status) {
        401 || 403 || 407 => ProbeIssue.access,
        402 || 429 => ProbeIssue.rateLimit,
        200 || 400 || 422 when _rejected(body, choice) => ProbeIssue.rejected,
        _ => ProbeIssue.http,
      };
      return ProbeSample.failure(issue, httpStatus: status);
    }
    final choices = body is Map ? body['choices'] : null;
    if (choices is! List || choices.length != 1 || choices.single is! Map) {
      return const ProbeSample.failure(ProbeIssue.invalidResponse);
    }
    final response = choices.first as Map;
    final message = response['message'];
    final finish = response['finish_reason'];
    if (finish == 'length' || finish == 'max_tokens') {
      return const ProbeSample.failure(ProbeIssue.truncated);
    }
    if (!TranslationApiClient.isNormalFinish(finish) ||
        message is! Map ||
        message['content'] is! String ||
        (message['content'] as String).trim().isEmpty ||
        message['refusal'] != null) {
      return const ProbeSample.failure(ProbeIssue.invalidResponse);
    }
    final usage = (body as Map)['usage'];
    if (usage is! Map) {
      return const ProbeSample.failure(ProbeIssue.missingUsage);
    }
    int? tokens;
    for (final source in [
      usage['completion_tokens_details'],
      usage['output_tokens_details'],
      usage,
    ]) {
      if (source is! Map || !source.containsKey('reasoning_tokens')) continue;
      final value = source['reasoning_tokens'];
      if (value is! int || value < 0 || (tokens != null && tokens != value)) {
        return const ProbeSample.failure(ProbeIssue.inconsistentUsage);
      }
      tokens = value;
    }
    if (tokens == null) {
      return const ProbeSample.failure(ProbeIssue.missingUsage);
    }
    if (tokens >= ProbePlan.outputLimit) {
      return const ProbeSample.failure(ProbeIssue.truncated);
    }
    // An explicit zero is evidence only when the counters are coherent.
    // A gateway need not return every counter. Check each one it does send.
    for (final name in const [
      'prompt_tokens',
      'input_tokens',
      'completion_tokens',
      'output_tokens',
      'total_tokens',
    ]) {
      if (!usage.containsKey(name)) continue;
      final value = usage[name];
      if (value is! int || value < 0) {
        return const ProbeSample.failure(ProbeIssue.inconsistentUsage);
      }
    }
    final input = (usage['prompt_tokens'] ?? usage['input_tokens']) as int?;
    final output =
        (usage['completion_tokens'] ?? usage['output_tokens']) as int?;
    final total = usage['total_tokens'] as int?;
    if ((usage['output_tokens'] != null && usage['output_tokens'] != output) ||
        (usage['input_tokens'] != null && usage['input_tokens'] != input) ||
        // A non-empty answer requires some output. If all three counters
        // exist, they must describe the same request.
        output == 0 ||
        total == 0 ||
        (output != null && output < tokens) ||
        (total != null &&
            input != null &&
            (total <= input || (output != null && total - input != output))) ||
        (total != null &&
            (total < tokens ||
                total < (output ?? 0) ||
                (input != null &&
                    (input > total || total - input < (output ?? tokens))))) ||
        (tokens == 0 &&
            ['reasoning_content', 'reasoning'].any(
              (key) =>
                  message[key] is String &&
                  (message[key] as String).trim().isNotEmpty,
            ))) {
      return const ProbeSample.failure(ProbeIssue.inconsistentUsage);
    }
    return ProbeSample.count(tokens);
  }

  // HTTP 400 alone does not identify which parameter failed. Only attribute a
  // rejection when the error explicitly names a reasoning field we submitted.
  static bool _rejected(Object? body, ProbeChoice choice) {
    if (choice.field == null) return false;
    final fields = {
      for (final field in [
        choice.field,
        choice.enable,
      ].whereType<CustomReasoningField>()) ...[
        field.wireLabel,
        field.wireLabel.split('.').first,
      ],
    };
    final error = body is Map ? body['error'] ?? body : body;
    final details = body is Map ? body['detail'] : null;
    final parts = [
      error,
      if (details is List) ...details.take(8) else ?details,
    ];
    for (final item in parts) {
      if (item is Map) {
        final param = item['param'] ?? item['parameter'];
        if (param is String && fields.contains(param.toLowerCase())) {
          return true;
        }
        final loc = item['loc'];
        if (loc is List && loc.any(fields.contains)) return true;
      }
      final text = item is Map
          ? [
              item['message'],
              item['msg'],
              item['code'],
            ].whereType<String>().join(' ')
          : item is String
          ? item
          : '';
      if (text.length > 4096 ||
          text.contains('<html') ||
          !_denied.hasMatch(text)) {
        continue;
      }
      if (fields.any(
        (name) => RegExp(
          '(?:^|[^a-z0-9_])${RegExp.escape(name)}(?![a-z0-9_])',
          caseSensitive: false,
        ).hasMatch(text),
      )) {
        return true;
      }
    }
    return false;
  }

  static final _denied = RegExp(
    r'unsupported|invalid|not[\s_-]+(?:supported|allowed|permitted|available|valid)|'
    r'unrecognized|unknown|does not support|cannot be|must be|only supports|'
    r'不支持|不允许|不可用|无效|非法|仅支持|只能|不合法|必须',
    caseSensitive: false,
  );
}

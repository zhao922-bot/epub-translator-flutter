part of 'translation_api_client.dart';

final RegExp _unsupportedParameter = RegExp(r'unsupported[\s_]+parameter');

void _clampCustomReasoningBudget(
  Map<String, Object?> request,
  int outputLimit,
) {
  final Object? rawBudget = request['thinking_budget'];
  if (rawBudget is int && rawBudget >= outputLimit) {
    if (outputLimit > 1) {
      request['thinking_budget'] = outputLimit - 1;
    } else {
      request.remove('thinking_budget');
    }
  }
  final Object? rawReasoning = request['reasoning'];
  if (rawReasoning is Map) {
    final Object? nested = rawReasoning['max_tokens'];
    if (nested is int && nested >= outputLimit) {
      if (outputLimit > 1) {
        request['reasoning'] = <String, Object?>{
          for (final MapEntry<Object?, Object?> entry in rawReasoning.entries)
            '${entry.key}': entry.value,
          'max_tokens': outputLimit - 1,
        };
      } else {
        final Map<String, Object?> updated = <String, Object?>{
          for (final MapEntry<Object?, Object?> entry in rawReasoning.entries)
            '${entry.key}': entry.value,
        }..remove('max_tokens');
        if (updated.isEmpty) {
          request.remove('reasoning');
        } else {
          request['reasoning'] = updated;
        }
      }
    }
  }
}

void _applyReasoningParameters(
  Map<String, Object?> request,
  ModelCapabilityProfile? capabilities,
  bool preferLowReasoning,
) {
  if (capabilities == null) return;
  if (capabilities.forceProviderDefaults) {
    for (final key in const [
      'reasoning_effort',
      'reasoning',
      'thinking',
      'enable_thinking',
      'thinking_budget',
    ]) {
      request.remove(key);
    }
  } else {
    final parameters = preferLowReasoning
        ? capabilities.ordinaryBodyReasoningParameters
        : capabilities.reasoningParameters;
    for (final entry in parameters.entries) {
      if (capabilities.automaticThinkingDisabled && entry.key == 'thinking') {
        request.putIfAbsent(entry.key, () => entry.value);
      } else {
        request[entry.key] = entry.value;
      }
    }
  }
  if (capabilities.usesCompletionTokenLimit) {
    // GPT-5 Chat Completions rejects these sampling controls with reasoning.
    // The app uses one compatible request shape for all supported efforts.
    request.remove('temperature');
    request.remove('top_p');
    request.remove('logprobs');
    request.remove('top_logprobs');
  }
}

Future<Response<Object?>?> _materializeErrorBody(
  Response<Object?>? response,
) async {
  if (response == null) return null;
  final Object? body = response.data;
  if (body is! ResponseBody) return response;
  final BytesBuilder builder = BytesBuilder(copy: false);
  try {
    await for (final Uint8List chunk in body.stream) {
      builder.add(chunk);
    }
  } catch (_) {
    return response;
  }
  final String text = utf8.decode(builder.takeBytes(), allowMalformed: true);
  Object? parsed = text;
  try {
    parsed = jsonDecode(text);
  } catch (_) {
    // Keep plain error text when error body is non-JSON.
  }
  return Response<Object?>(
    requestOptions: response.requestOptions,
    statusCode: response.statusCode,
    statusMessage: response.statusMessage,
    headers: response.headers,
    extra: response.extra,
    data: parsed,
  );
}

String _parameterError(Object? data) {
  final error = data is Map ? data['error'] ?? data : data;
  return (error is Map
          ? [
              error['param'],
              error['code'],
              error['type'],
              error['message'],
              error['detail'],
            ].join(' ')
          : error?.toString() ?? '')
      .toLowerCase();
}

bool _mentionsUsageOption(Object? data) => RegExp(
  r'\b(stream_options|include_usage)\b',
).hasMatch(_parameterError(data));

bool _isParameterRejection(Object? data) => RegExp(
  'unsupported|not support|not allowed|unknown|unrecognized|unexpected|invalid|extra_forbidden|extra inputs|不支持',
).hasMatch(_parameterError(data));

bool _errorMentionsUnsupportedStream(Object? body) {
  final String raw = switch (body) {
    Map<Object?, Object?> m when m['error'] is Map =>
      (m['error'] as Map)['message']?.toString() ?? m.toString(),
    Map<Object?, Object?> m => m['message']?.toString() ?? m.toString(),
    null => '',
    _ => body.toString(),
  };
  final String message = raw.toLowerCase();
  return message.contains('stream') &&
      (message.contains('unsupported') ||
          message.contains('invalid') ||
          message.contains('not support') ||
          message.contains('unexpected'));
}

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'cancellation_listener.dart';

/// Incomplete replies must not enter the parse/split/retry fallback. A new
/// request after a partial answer could charge the user for the same text.
class IncompleteChatStreamException implements Exception {
  const IncompleteChatStreamException({
    this.interrupted = false,
    this.chinese = false,
  });
  final bool interrupted;
  final bool chinese;
  @override
  String toString() => chinese
      ? interrupted
            ? '流式传输中断，未保存不完整的回复。请检查网络或关闭流式传输。'
            : '流式回复缺少 finish_reason 和 [DONE] 结束标记，未保存此回复。请检查接口或关闭流式传输。'
      : interrupted
      ? 'Chat stream interrupted. No partial answer was saved. Check the network or disable streaming.'
      : 'Chat stream ended without finish_reason or [DONE]. No partial answer was saved. Check the endpoint or disable streaming.';
}

/// Accumulates OpenAI-compatible Server-Sent Events into a chat completion.
/// A gateway that ignores `stream: true` may return a regular JSON object.
Future<Map<String, dynamic>> decodeChatCompletionStream({
  required Stream<Uint8List> stream,
  String? contentType,
  CancelToken? cancelToken,
  void Function(String delta)? onContentDelta,
  void Function(Map<String, dynamic> usage)? onUsage,
}) async {
  final String normalizedType = (contentType ?? '').toLowerCase();
  final bool declaredEventStream = normalizedType.contains('text/event-stream');
  bool sawSseFrame = false;
  bool isBufferedJson =
      !declaredEventStream && normalizedType.contains('application/json');
  final StringBuffer jsonBuffer = StringBuffer();
  final List<String> eventData = <String>[];
  final StringBuffer contentBuffer = StringBuffer();
  final StringBuffer reasoningBuffer = StringBuffer();
  String? finishReason;
  bool refused = false;
  String role = 'assistant';
  Map<String, dynamic>? usage;
  String? responseId;
  String? responseModel;

  // SSE joins all data fields with newlines before dispatching the event.
  bool dispatchEvent() {
    if (eventData.isEmpty) return false;
    final String payload = eventData.join('\n');
    eventData.clear();
    if (payload.trim().isEmpty) return false;
    if (payload.trim() == '[DONE]') return true;

    final Object? decoded;
    try {
      decoded = jsonDecode(payload);
    } on FormatException catch (error) {
      throw FormatException('Malformed SSE JSON chunk: ${error.message}');
    }
    if (decoded is! Map<Object?, Object?>) return false;

    final Object? errorObj = decoded['error'];
    if (errorObj != null) {
      final String message = errorObj is Map<Object?, Object?>
          ? (errorObj['message']?.toString() ?? errorObj.toString())
          : errorObj.toString();
      throw FormatException('Upstream SSE error: $message');
    }

    if (decoded['id'] is String) {
      responseId = decoded['id'] as String;
    }
    if (decoded['model'] is String) {
      responseModel = decoded['model'] as String;
    }
    if (decoded['usage'] is Map) {
      usage = {
        ...?usage,
        ...Map<String, dynamic>.from(decoded['usage'] as Map),
      };
      onUsage?.call(usage!);
    }

    final Object? rawChoices = decoded['choices'];
    if (rawChoices is List &&
        rawChoices.isNotEmpty &&
        rawChoices.first is Map) {
      final Map<dynamic, dynamic> choice = rawChoices.first as Map;
      final Object? reason = choice['finish_reason'];
      if (reason is String && reason.isNotEmpty) {
        if (finishReason != null && finishReason != reason) {
          throw const IncompleteChatStreamException(interrupted: true);
        }
        finishReason = reason;
      }
      final Object? delta = choice['delta'] ?? choice['message'];
      if (delta is Map) {
        refused |= delta['refusal'] != null;
        final Object? dRole = delta['role'];
        if (dRole is String && dRole.isNotEmpty) {
          role = dRole;
        }
        final Object? content = delta['content'];
        if (content is String && content.isNotEmpty) {
          contentBuffer.write(content);
          onContentDelta?.call(content);
        } else if (content is List) {
          for (final Object? part in content) {
            if (part is Map) {
              final Object? text = part['text'];
              if (text is String && text.isNotEmpty) {
                contentBuffer.write(text);
                onContentDelta?.call(text);
              }
            } else if (part is String && part.isNotEmpty) {
              contentBuffer.write(part);
              onContentDelta?.call(part);
            }
          }
        }
        final Object? rawReasoning = delta['reasoning_content'];
        final Object? reasoning =
            (rawReasoning is String && rawReasoning.isNotEmpty)
            ? rawReasoning
            : delta['reasoning'];
        if (reasoning is String && reasoning.isNotEmpty) {
          reasoningBuffer.write(reasoning);
        }
      }
    }
    return false;
  }

  final Stream<String> lines = stream
      .cast<List<int>>()
      .transform(utf8.decoder)
      .transform(const LineSplitter());
  final StreamIterator<String> iterator = StreamIterator<String>(lines);
  // Cancelling the iterator wakes a pending moveNext even when the server
  // has stopped sending bytes. Detach in finally so shared CancelTokens never
  // retain closed iterators or buffered payloads across requests.
  StreamIterator<String>? activeIterator = iterator;
  final void Function()? detachCancellation = cancelToken == null
      ? null
      : CancellationListener.listen(
          cancelToken,
          () => activeIterator?.cancel(),
        );
  try {
    final DioException? existingCancellation = cancelToken?.cancelError;
    if (existingCancellation != null) throw existingCancellation;
    bool done = false;
    bool isFirstLine = true;
    while (!done && await iterator.moveNext()) {
      final DioException? cancellationError = cancelToken?.cancelError;
      if (cancellationError != null) throw cancellationError;
      String line = iterator.current;
      if (isFirstLine) {
        isFirstLine = false;
        if (line.startsWith('\uFEFF')) {
          line = line.substring(1);
        }
      }
      if (isBufferedJson || (!sawSseFrame && line.trimLeft().startsWith('{'))) {
        isBufferedJson = true;
        jsonBuffer.writeln(line);
      } else if (line.isEmpty) {
        done = dispatchEvent();
      } else if (line.startsWith(':')) {
        sawSseFrame = true;
      } else if (line == 'data' || line.startsWith('data:')) {
        sawSseFrame = true;
        final String data = line == 'data' ? '' : line.substring(5);
        eventData.add(data.startsWith(' ') ? data.substring(1) : data);
      } else if (line.startsWith('event:') ||
          line.startsWith('id:') ||
          line.startsWith('retry:')) {
        sawSseFrame = true;
      }
    }
    final DioException? cancellationError = cancelToken?.cancelError;
    if (cancellationError != null) throw cancellationError;
    if (isBufferedJson) {
      final Object? decoded = jsonDecode(jsonBuffer.toString());
      if (decoded is Map<Object?, Object?>) {
        return Map<String, dynamic>.from(decoded);
      }
      throw const FormatException(
        'Expected JSON object response from chat API.',
      );
    }
    // Some gateways close after the last data line without a blank separator.
    done = done || dispatchEvent();
    if (!done && finishReason == null) {
      throw const IncompleteChatStreamException();
    }
    return _buildSynthesizedResponse(
      refused: refused,
      id: responseId,
      model: responseModel,
      role: role,
      content: contentBuffer.toString(),
      reasoningContent: reasoningBuffer.toString(),
      finishReason: finishReason,
      usage: usage,
    );
  } finally {
    activeIterator = null;
    detachCancellation?.call();
    jsonBuffer.clear();
    eventData.clear();
    contentBuffer.clear();
    reasoningBuffer.clear();
    await iterator.cancel();
  }
}

Map<String, dynamic> _buildSynthesizedResponse({
  required bool refused,
  required String? id,
  required String? model,
  required String role,
  required String content,
  required String reasoningContent,
  required String? finishReason,
  required Map<String, dynamic>? usage,
}) {
  return <String, dynamic>{
    'id': ?id,
    'model': ?model,
    'choices': <Map<String, dynamic>>[
      <String, dynamic>{
        'index': 0,
        'finish_reason': ?finishReason,
        'message': <String, dynamic>{
          'role': role,
          if (refused) 'refusal': true,
          'content': content,
          if (reasoningContent.isNotEmpty)
            'reasoning_content': reasoningContent,
        },
      },
    ],
    'usage': ?usage,
  };
}

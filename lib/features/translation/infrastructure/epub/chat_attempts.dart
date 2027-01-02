part of 'translation_api_client.dart';

extension _ChatAttempts on TranslationApiClient {
  Future<Response<Object?>> _postChatRequestWithStreamFallback({
    required ChatRequestAttempts attempts,
    required Dio dio,
    required Uri endpoint,
    required Map<String, Object?> request,
    required String kind,
    required bool streaming,
    CancelToken? cancelToken,
    void Function(String delta)? onStreamDelta,
    void Function()? onStreamUnsupported,
  }) async {
    Future<Response<Object?>> postBuffered() {
      request.remove('stream');
      request.remove('stream_options');
      return _postPhysicalAttempt(
        dio: dio,
        request: request,
        kind: kind,
        cancelToken: cancelToken,
        send: () => dio.post<Object?>(
          endpoint.toString(),
          data: request,
          cancelToken: cancelToken,
          options: Options(extra: {'requestKind': kind}),
        ),
      );
    }

    if (!streaming) return postBuffered();
    final allowUsage =
        !request.containsKey('stream_options') &&
        dio.options.extra['streamUsageUnavailable'] != true;
    final streamedPayload = <String, Object?>{
      ...request,
      'stream': true,
      if (allowUsage) 'stream_options': {'include_usage': true},
    };
    final chinese = dio.options.extra['chineseErrors'] == true;
    var accepted = false;
    var receivedContent = false;
    Map<String, Object?>? partialUsage;
    try {
      return await _postPhysicalAttempt(
        dio: dio,
        request: streamedPayload,
        kind: kind,
        cancelToken: cancelToken,
        partialUsage: () => partialUsage,
        send: () async {
          final Response<ResponseBody> rawResponse;
          try {
            rawResponse = await dio.post<ResponseBody>(
              endpoint.toString(),
              data: streamedPayload,
              cancelToken: cancelToken,
              options: Options(
                extra: {'requestKind': kind},
                responseType: ResponseType.stream,
              ),
            );
          } on DioException catch (error) {
            final response = await _materializeErrorBody(error.response);
            throw error.copyWith(response: response);
          }
          accepted = true;
          final body = rawResponse.data;
          final assembled = body == null
              ? <String, Object?>{}
              : await decodeChatCompletionStream(
                  stream: body.stream,
                  contentType: rawResponse.headers.value(
                    Headers.contentTypeHeader,
                  ),
                  cancelToken: cancelToken,
                  onContentDelta: (delta) {
                    receivedContent = true;
                    onStreamDelta?.call(delta);
                  },
                  onUsage: (usage) => partialUsage = usage,
                );
          return Response<Object?>(
            requestOptions: rawResponse.requestOptions,
            statusCode: rawResponse.statusCode,
            statusMessage: rawResponse.statusMessage,
            headers: rawResponse.headers,
            extra: rawResponse.extra,
            data: assembled,
          );
        },
      );
    } on IncompleteChatStreamException catch (error) {
      throw IncompleteChatStreamException(
        interrupted: error.interrupted,
        chinese: chinese,
      );
    } catch (error) {
      if (cancelToken?.isCancelled == true ||
          TranslationApiClient.isCancelError(error)) {
        rethrow;
      }
      if (receivedContent) {
        throw IncompleteChatStreamException(
          interrupted: true,
          chinese: chinese,
        );
      }
      if (accepted ||
          error is! DioException ||
          !const {400, 422}.contains(error.response?.statusCode) ||
          TranslationApiClient._isBillingFailure(error)) {
        rethrow;
      }
      final data = error.response?.data;
      if (_mentionsUsageOption(data)) {
        if (!allowUsage ||
            !_isParameterRejection(data) ||
            !attempts.takeNext()) {
          rethrow;
        }
        // Only retry a rejected parameter, before any answer. Keep streaming
        // and cache the capability on this client, never across endpoints.
        dio.options.extra['streamUsageUnavailable'] = true;
        return _postChatRequestWithStreamFallback(
          attempts: attempts,
          dio: dio,
          endpoint: endpoint,
          request: request,
          kind: kind,
          streaming: true,
          cancelToken: cancelToken,
          onStreamDelta: onStreamDelta,
          onStreamUnsupported: onStreamUnsupported,
        );
      }
      if (_errorMentionsUnsupportedStream(error.response?.data) &&
          attempts.takeNext()) {
        onStreamUnsupported?.call();
        return postBuffered();
      }
      rethrow;
    }
  }

  Future<Response<Object?>> _postPhysicalAttempt({
    required Dio dio,
    required Map<String, Object?> request,
    required String kind,
    required CancelToken? cancelToken,
    required Future<Response<Object?>> Function() send,
    Map<String, Object?>? Function()? partialUsage,
  }) async {
    void throwIfCancelled() {
      if (cancelToken?.isCancelled ?? false) {
        throw const TranslationCancelledException();
      }
    }

    final gate = TranslationPause.current;
    if (gate != null) await gate.wait();
    throwIfCancelled();
    final estimate = (
      input:
          16 + (utf8.encode(jsonEncode(request['messages'])).length / 3).ceil(),
      output:
          (request['max_completion_tokens'] ?? request['max_tokens']) as int,
    );
    final budget = dio.options.extra['bookBudget'] as TranslationBookBudget?;
    final reservation = await budget?.reserve(
      kind: kind,
      estimate: estimate,
      throwIfCancelled: throwIfCancelled,
      cancelToken: cancelToken,
    );
    final watch = Stopwatch();
    Object? body;
    bool sent = false;
    bool failed = true;
    try {
      // Reservation may have waited on another worker or a disk write.
      // Cancellation here settles the unsent reservation without charging it.
      if (gate != null) await gate.wait();
      throwIfCancelled();
      watch.start();
      sent = true;
      final response = await send();
      body = response.data;
      failed = false;
      return response;
    } on DioException catch (error) {
      body = error.response?.data;
      // Retry orchestration sees this failure after the ledger write. Sync the
      // callback now so transport cancellation does not depend on disk latency.
      (dio.options.extra['syncBookCancellation'] as void Function()?)?.call();
      rethrow;
    } finally {
      watch.stop();
      TranslationApiMetrics? attempt;
      if (sent) {
        final usage = body is Map ? body['usage'] : null;
        final choices = body is Map ? body['choices'] : null;
        final finish =
            choices is List && choices.isNotEmpty && choices.first is Map
            ? _safeFinishReason(choices.first['finish_reason'])
            : null;
        attempt = TranslationApiMetrics()
          ..recordAttempt(
            kind: kind,
            estimate: estimate,
            usage: usage is Map ? usage : partialUsage?.call(),
            elapsed: watch.elapsedMilliseconds,
            failed: failed,
            finishReason: finish,
          );
        metricsFor(dio).add(attempt);
      }
      if (reservation != null) {
        await budget!.settle(reservation, attempt);
        if (sent) {
          (dio.options.extra['onBookAttemptSettled'] as void Function()?)
              ?.call();
        }
      }
    }
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../../shared/security/sensitive_text.dart';
import '../../translation/domain/models/translation_config.dart';
import '../../translation/infrastructure/epub/translation_api_client.dart';

class AvailableModel {
  const AvailableModel(this.id, {this.effortInfo});
  final String id;
  final ModelEffortInfo? effortInfo;
}

/// Only these categories reach the UI. HTTP bodies, URLs, request headers
/// and Dio exceptions can contain credentials echoed by a gateway.
enum ModelCatalogError {
  address,
  missingKey,
  credentials,
  denied,
  unsupported,
  rateLimited,
  server,
  invalidResponse,
  empty,
  tooLarge,
  timeout,
  network,
  proxy,
  cancelled,
}

class ModelCatalog {
  const ModelCatalog({this.client = const TranslationApiClient()});
  final TranslationApiClient client;

  Uri _base(String input) {
    try {
      return client.validatedBaseUri(input);
    } on FormatException {
      throw ModelCatalogError.address;
    }
  }

  Uri endpointFor(String input) {
    final uri = _base(input);
    // Keep path prefixes and non-secret query parameters on the same origin.
    // OpenRouter's public /models includes models unavailable to the key.
    final path = switch ((uri.origin, uri.path)) {
      ('https://api.deepseek.com', '/v1') => '/models',
      ('https://openrouter.ai', '/api/v1') => '/api/v1/models/user',
      _ => '${uri.path}/models',
    };
    return uri.replace(path: path);
  }

  Future<List<AvailableModel>> fetch(
    TranslationConfig config, {
    CancelToken? cancelToken,
  }) async {
    final endpoint = endpointFor(config.apiBaseUrl);
    final key = config.apiKey.trim();
    if (key.isEmpty &&
        !const {'localhost', '127.0.0.1', '::1'}.contains(endpoint.host)) {
      throw ModelCatalogError.missingKey;
    }
    if (TranslationApiClient.validateProxySetting(config.httpProxy) != null) {
      throw ModelCatalogError.proxy;
    }
    final token = cancelToken ?? CancelToken();
    final dio = client.buildDio(config);
    try {
      if (key.isEmpty) {
        dio.options.headers.remove('Authorization');
      } else {
        dio.options.headers['Authorization'] = 'Bearer $key';
      }
      final bytes = await _read(
        dio,
        endpoint,
        token,
      ).timeout(Duration(seconds: config.timeoutSeconds.clamp(1, 30)));
      if (token.isCancelled) throw ModelCatalogError.cancelled;
      final base = Uri.parse(dio.options.baseUrl);
      final models = await _decode(bytes, base);
      if (token.isCancelled) throw ModelCatalogError.cancelled;
      // Do not let an echoed key become a model ID or a saved setting.
      models.removeWhere(
        (model) =>
            model.id == key ||
            (key.length >= 8 &&
                (model.id.contains(key) ||
                    model.effortInfo?.levels.any((v) => v.contains(key)) ==
                        true)),
      );
      if (models.isEmpty) throw ModelCatalogError.empty;
      return models;
    } on DioException catch (error) {
      if (token.isCancelled || CancelToken.isCancel(error)) {
        throw ModelCatalogError.cancelled;
      }
      if (error.error is ProxyAuthenticationException) {
        throw ModelCatalogError.proxy;
      }
      if (TranslationApiClient.isRequestTimeout(error)) {
        throw ModelCatalogError.timeout;
      }
      throw switch (error.response?.statusCode ?? 0) {
        401 => ModelCatalogError.credentials,
        403 => ModelCatalogError.denied,
        407 => ModelCatalogError.proxy,
        429 => ModelCatalogError.rateLimited,
        404 || 405 || 501 || (>= 300 && < 400) => ModelCatalogError.unsupported,
        0 => ModelCatalogError.network,
        _ => ModelCatalogError.server,
      };
    } on TimeoutException {
      throw ModelCatalogError.timeout;
    } on ModelCatalogError {
      rethrow;
    } on FormatException {
      throw ModelCatalogError.invalidResponse;
    } catch (_) {
      throw token.isCancelled
          ? ModelCatalogError.cancelled
          : ModelCatalogError.network;
    } finally {
      dio.close(force: true);
    }
  }

  static Future<Uint8List> _read(
    Dio dio,
    Uri endpoint,
    CancelToken token,
  ) async {
    final result = await dio.getUri<ResponseBody>(
      endpoint,
      cancelToken: token,
      options: Options(
        responseType: ResponseType.stream,
        followRedirects: false,
        receiveDataWhenStatusError: false,
      ),
    );
    final body = result.data;
    if (body == null) throw ModelCatalogError.invalidResponse;
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in body.stream) {
      if (token.isCancelled) throw ModelCatalogError.cancelled;
      if (bytes.length + chunk.length > 8 * 1024 * 1024) {
        throw ModelCatalogError.tooLarge;
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  // Large router catalogs include pricing, architecture and long descriptions.
  // Keep decoding off the UI isolate. Never capture the client or API key.
  static Future<List<AvailableModel>> _decode(
    Uint8List bytes,
    Uri base,
  ) => Isolate.run(() {
    final payload = jsonDecode(utf8.decode(bytes));
    final allowName =
        payload is Map && payload['data'] == null && payload['models'] is List;
    final rows = payload is Map
        ? payload['data'] ?? payload['models']
        : payload;
    if (rows is! List) throw ModelCatalogError.invalidResponse;
    if (rows.length > 10000) throw ModelCatalogError.tooLarge;
    final models = <String, AvailableModel>{};
    final unsafe = RegExp(r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]');
    for (final row in rows) {
      // In OpenAI responses "name" is a human-readable label, not an ID.
      final value = row is Map
          ? row['id'] ?? (allowName ? row['name'] : null)
          : row;
      if (value is! String || value.length > 256 || unsafe.hasMatch(value)) {
        continue;
      }
      var id = value.trim();
      if (row is Map && row['id'] == null && id.startsWith('models/')) {
        id = id.substring('models/'.length);
      }
      if (id.isEmpty ||
          models.containsKey(id) ||
          SensitiveText.redact(id) != id) {
        continue;
      }
      models[id] = AvailableModel(
        id,
        effortInfo: row is Map ? ModelEffortInfo.fromModel(base, row) : null,
      );
    }
    return models.values.toList()
      ..sort((a, b) => a.id.toLowerCase().compareTo(b.id.toLowerCase()));
  });
}

import '../../translation/domain/models/translation_config.dart';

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

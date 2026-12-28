/// Canonical base URI used by the Chat Completions transport and its registry.
Uri? normalizedChatApiBaseUri(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(
    trimmed.contains('://') ? trimmed : 'https://$trimmed',
  );
  if (uri == null) return null;

  final segments = uri.pathSegments
      .where((segment) => segment.isNotEmpty)
      .toList();
  if (segments.length >= 2 &&
      segments[segments.length - 2].toLowerCase() == 'chat' &&
      segments[segments.length - 1].toLowerCase() == 'completions') {
    segments.removeRange(segments.length - 2, segments.length);
  }
  // Accept the documented discovery URL as well as the completion endpoint.
  // Preserve arbitrary gateway prefixes, including ones that end in "models".
  final official = uri.scheme == 'https' && uri.port == 443;
  final path = segments.join('/');
  if (official && uri.host == 'openrouter.ai' && path == 'api/v1/models/user') {
    segments.removeRange(2, 4);
  } else if (segments.isNotEmpty &&
      segments.last == 'models' &&
      ((segments.length >= 2 &&
              segments[segments.length - 2].toLowerCase() == 'v1') ||
          (official &&
              switch (uri.host) {
                'api.deepseek.com' => path == 'models',
                'generativelanguage.googleapis.com' =>
                  path == 'v1beta/openai/models',
                'api.z.ai' => const {
                  'api/paas/v4/models',
                  'api/coding/paas/v4/models',
                }.contains(path),
                _ => false,
              }))) {
    segments.removeLast();
  }
  if (uri.scheme == 'https' &&
      uri.port == 443 &&
      uri.host == 'generativelanguage.googleapis.com' &&
      segments.join('/') == 'v1beta/openai') {
    return uri.replace(pathSegments: segments);
  }
  // Z.AI's official Chat Completions API uses /api/paas/v4 and the coding
  // plan uses /api/coding/paas/v4. Other custom gateway prefixes keep the
  // application's existing /v1 completion behavior.
  if (uri.scheme == 'https' &&
      uri.host == 'api.z.ai' &&
      uri.port == 443 &&
      const {
        'api/paas/v4',
        'api/coding/paas/v4',
      }.contains(segments.join('/'))) {
    return uri.replace(pathSegments: segments);
  }
  if (segments.isEmpty || segments.last.toLowerCase() != 'v1') {
    segments.add('v1');
  } else {
    segments[segments.length - 1] = 'v1';
  }
  return uri.replace(pathSegments: segments);
}

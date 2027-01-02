part of 'translation_api_client.dart';

bool _isValidProxyPort(int? port) => port != null && port >= 1 && port <= 65535;

String _proxyUriValue(String value) {
  final String uriValue = value.contains('://') ? value : 'http://$value';
  final int authorityStart = uriValue.indexOf('://') + 3;
  final int authorityEnd = uriValue.indexOf(RegExp(r'[/?#]'), authorityStart);
  final int end = authorityEnd < 0 ? uriValue.length : authorityEnd;
  final String authority = uriValue.substring(authorityStart, end);
  final int separator = authority.lastIndexOf('@');
  if (separator < 0) return uriValue;
  // The last @ separates credentials from the host. Escape earlier literal
  // @ characters so Uri parsing and transport agree on the same userinfo.
  return uriValue.replaceRange(
    authorityStart,
    authorityStart + separator,
    authority.substring(0, separator).replaceAll('@', '%40'),
  );
}

/// Validation and transport must agree, including explicit default ports
/// (which Uri normalizes away) and brackets required by HttpClient for IPv6.
({String? hostPort, ProxySettingError? error}) _parseProxySetting(
  String value,
) {
  final String trimmed = value.trim();
  if (trimmed.isEmpty) {
    return (hostPort: null, error: null);
  }
  const invalid = (hostPort: null, error: ProxySettingError.invalidFormat);
  final bool hasScheme = trimmed.contains('://');
  final String hostPort = trimmed.substring(trimmed.lastIndexOf('@') + 1);
  if (!hasScheme &&
      !RegExp(r'^(?:\[[^\]]+\]|[^:/?#\s]+):\d{1,5}$').hasMatch(hostPort)) {
    return invalid;
  }
  final String uriValue = _proxyUriValue(trimmed);
  final Uri? parsed = Uri.tryParse(uriValue);
  // Inspect the original authority so explicit :80 / :443 remain valid.
  final String authority = uriValue
      .substring(uriValue.indexOf('://') + 3)
      .split(RegExp(r'[/?#]'))
      .first;
  final RegExpMatch? portMatch = RegExp(r':(\d{1,5})$').firstMatch(authority);
  final int? port = int.tryParse(portMatch?.group(1) ?? '');
  if (parsed == null ||
      parsed.host.isEmpty ||
      RegExp(r'\s').hasMatch(authority) ||
      !_isValidProxyPort(port)) {
    return invalid;
  }
  if (parsed.scheme != 'http') {
    return (hostPort: null, error: ProxySettingError.unsupportedScheme);
  }
  final String host = parsed.host;
  final String formattedHost = host.contains(':') && !host.startsWith('[')
      ? '[$host]'
      : host;
  return (hostPort: '$formattedHost:$port', error: null);
}

bool _isProxyBypassHost(String host) {
  final String name = host.trim().toLowerCase().replaceFirst(
    RegExp(r'\.$'),
    '',
  );
  if (name.isEmpty || name == 'localhost' || name.endsWith('.localhost')) {
    return true;
  }
  // Parse IP literals before the single-label rule: an unbracketed IPv6
  // literal (Dart's Uri.host strips the brackets, e.g.
  // "2001:4860:4860::8888") contains no '.' and must not be mistaken for
  // a local intranet hostname.
  final String literal = name.startsWith('[') && name.endsWith(']')
      ? name.substring(1, name.length - 1)
      : name;
  final InternetAddress? address = InternetAddress.tryParse(literal);
  if (address == null) {
    // Single-label names (e.g. intranet hosts) are treated as local.
    if (!name.contains('.')) {
      return true;
    }
    return false;
  }
  final List<int> bytes = address.rawAddress;
  if (address.type == InternetAddressType.IPv4) {
    // 127/8 loopback, 10/8, 172.16/12, 192.168/16, 169.254/16 link-local.
    if (bytes[0] == 127 || bytes[0] == 10) {
      return true;
    }
    if (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) {
      return true;
    }
    if (bytes[0] == 192 && bytes[1] == 168) {
      return true;
    }
    if (bytes[0] == 169 && bytes[1] == 254) {
      return true;
    }
    return false;
  }
  // IPv4-mapped IPv6 (::ffff:a.b.c.d) arrives as a 16-byte address: judge
  // the embedded IPv4 octets with the IPv4 rules above instead of falling
  // through to the IPv6 checks (where ::ffff:127.0.0.1 would miss the
  // ::1 loopback test and be sent through the user's proxy).
  if (bytes.length == 16 &&
      bytes.sublist(0, 10).every((int b) => b == 0) &&
      bytes[10] == 0xff &&
      bytes[11] == 0xff) {
    final int m0 = bytes[12];
    if (m0 == 127 || m0 == 10) {
      return true;
    }
    if (m0 == 172 && bytes[13] >= 16 && bytes[13] <= 31) {
      return true;
    }
    if (m0 == 192 && bytes[13] == 168) {
      return true;
    }
    if (m0 == 169 && bytes[13] == 254) {
      return true;
    }
    return false;
  }
  // IPv6: ::1 loopback, fe80::/10 link-local, fc00::/7 unique-local.
  if (bytes.length == 16 &&
      bytes.sublist(0, 15).every((int b) => b == 0) &&
      bytes[15] == 1) {
    return true;
  }
  if (bytes.length == 16 && (bytes[0] & 0xfe) == 0xfc) {
    return true;
  }
  if (bytes.length == 16 && bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) {
    return true;
  }
  return false;
}

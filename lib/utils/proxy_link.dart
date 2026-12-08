import 'dart:convert';

import 'hysteria_uri.dart';

// общие правила разбора прокси-ссылок для валидатора, карточки сервера, выбора ядра и подписки
abstract final class ProxyLink {
  static bool isHysteriaScheme(String config) {
    final lower = config.trimLeft().toLowerCase();
    return lower.startsWith('hysteria://') ||
        lower.startsWith('hysteria2://') ||
        lower.startsWith('hy2://');
  }

  static String unbracketHost(String host) =>
      host.startsWith('[') && host.endsWith(']')
      ? host.substring(1, host.length - 1)
      : host;

  static String decodeFragment(String fragment) {
    if (fragment.isEmpty) return '';
    String decoded;
    try {
      decoded = Uri.decodeComponent(fragment);
    } catch (_) {
      decoded = fragment.replaceAll(RegExp(r'%[0-9A-Fa-f]{2}'), '');
    }
    final descAt = decoded.toLowerCase().indexOf('?serverdescription=');
    return descAt >= 0 ? decoded.substring(0, descAt).trimRight() : decoded;
  }

  // старая форма ss://base64(method:password@host:port)#tag без @ снаружи
  static String tryNormalizeShadowsocks(String config) {
    final trimmed = config.trim();
    if (!trimmed.toLowerCase().startsWith('ss://')) return trimmed;
    final rest = trimmed.substring('ss://'.length);
    final hashIdx = rest.indexOf('#');
    final fragment = hashIdx >= 0 ? rest.substring(hashIdx) : '';
    final beforeHash = hashIdx >= 0 ? rest.substring(0, hashIdx) : rest;
    final queryIdx = beforeHash.indexOf('?');
    final query = queryIdx >= 0 ? beforeHash.substring(queryIdx) : '';
    final rawBody =
        (queryIdx >= 0 ? beforeHash.substring(0, queryIdx) : beforeHash).trim();
    if (rawBody.contains('@')) {
      final at = rawBody.lastIndexOf('@');
      final userPart = rawBody.substring(0, at);
      if (userPart.contains('/') ||
          userPart.contains('[') ||
          userPart.contains(']')) {
        final escapedUser = userPart
            .replaceAll('/', '%2F')
            .replaceAll('[', '%5B')
            .replaceAll(']', '%5D');
        final hostPart = rawBody.substring(at + 1);
        return '${trimmed.substring(0, 5)}$escapedUser@$hostPart$query$fragment';
      }
      return trimmed;
    }
    var body = rawBody;
    while (body.endsWith('/')) {
      body = body.substring(0, body.length - 1).trimRight();
    }
    if (body.isEmpty) return trimmed;
    try {
      final padded = base64.normalize(
        body.replaceAll('-', '+').replaceAll('_', '/'),
      );
      final decoded = utf8.decode(base64.decode(padded)).trim();
      final at = decoded.lastIndexOf('@');
      final colon = at > 0 ? decoded.indexOf(':') : -1;
      if (at <= 0 || colon <= 0 || colon >= at) return trimmed;
      final creds = base64Url
          .encode(utf8.encode(decoded.substring(0, at)))
          .replaceAll('=', '');
      final hostPort = decoded.substring(at + 1).trim();
      final portColon = hostPort.lastIndexOf(':');
      final portNum = portColon > 0
          ? int.tryParse(hostPort.substring(portColon + 1))
          : null;
      if (hostPort.isEmpty ||
          portNum == null ||
          portNum <= 0 ||
          portNum > 65535) {
        return trimmed;
      }
      return 'ss://$creds@$hostPort$query$fragment';
    } catch (_) {
      return trimmed;
    }
  }

  // стандартный base64 и base64url без паддинга; null, если это AEAD-ссылка вида vmess://uuid@host:port
  static Map<String, dynamic>? tryDecodeVmessJson(String config) {
    final trimmed = config.trim();
    if (!trimmed.toLowerCase().startsWith('vmess://')) return null;
    final payload = trimmed
        .substring('vmess://'.length)
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll('-', '+')
        .replaceAll('_', '/');
    if (payload.isEmpty) return null;
    try {
      final decoded = utf8.decode(base64.decode(base64.normalize(payload)));
      final json = jsonDecode(decoded);
      return json is Map<String, dynamic> ? json : null;
    } catch (_) {
      return null;
    }
  }

  static ({Uri uri, String uuid, String host, int port, String name})?
  tryParseVmessAead(String config) {
    final trimmed = config.trim();
    if (!trimmed.toLowerCase().startsWith('vmess://')) return null;
    final payload = trimmed.substring('vmess://'.length);
    if (!payload.contains('@')) return null;
    try {
      final uri = Uri.parse(trimmed);
      final uuid = uri.userInfo.trim();
      final host = uri.host.trim();
      final port = uri.port;
      if (uuid.isEmpty || host.isEmpty || port <= 0 || port > 65535) {
        return null;
      }
      return (
        uri: uri,
        uuid: Uri.decodeComponent(uuid),
        host: host,
        port: port,
        name: decodeFragment(uri.fragment).trim(),
      );
    } catch (_) {
      return null;
    }
  }

  static final _certHex64 = RegExp(r'^[0-9a-fA-F]{64}$');
  static final _certHexDelimited = RegExp(r'^[0-9a-fA-F:-]+$');
  static final _certBase64Chars = RegExp(r'^[A-Za-z0-9+/_-]+={0,2}$');

  // xray и mihomo декодируют пин сертификата через hex (32 байта); ссылки нередко несут sha256/<base64> или дефисы
  static String normalizeCertSha256Pin(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    var body = trimmed;
    final lower = body.toLowerCase();
    for (final prefix in const [
      'sha256 fingerprint=',
      'sha256/',
      'sha256:',
      'sha-256:',
    ]) {
      if (lower.startsWith(prefix)) {
        body = body.substring(prefix.length).trim();
        break;
      }
    }
    if (_certHexDelimited.hasMatch(body)) {
      final compact = body.replaceAll(':', '').replaceAll('-', '');
      if (_certHex64.hasMatch(compact)) return compact.toLowerCase();
    }
    if (_certBase64Chars.hasMatch(body) &&
        body.length >= 43 &&
        body.length <= 44) {
      try {
        final padded = base64.normalize(
          body.replaceAll('-', '+').replaceAll('_', '/'),
        );
        final bytes = base64.decode(padded);
        if (bytes.length == 32) {
          final sb = StringBuffer();
          for (final b in bytes) {
            sb.write(b.toRadixString(16).padLeft(2, '0'));
          }
          return sb.toString();
        }
      } catch (_) {}
    }
    return trimmed;
  }

  static List<String> normalizedCertSha256Pins(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const [];
    final seen = <String>{};
    for (final item in trimmed.split(',')) {
      final pin = normalizeCertSha256Pin(item);
      if (pin.isNotEmpty) seen.add(pin);
    }
    return seen.toList();
  }

  static String normalizeCertSha256PinsCsv(String raw) =>
      normalizedCertSha256Pins(raw).join(',');

  static ({Uri uri, String host, int port})? parseStandardUri(String config) {
    final trimmed = tryNormalizeShadowsocks(config.trim());
    final isHy = isHysteriaScheme(trimmed);
    final normalized = isHy
        ? HysteriaLinkParams.splitPorts(trimmed).$1
        : trimmed;
    try {
      final uri = Uri.parse(normalized);
      final host = uri.host.trim();
      final scheme = uri.scheme.toLowerCase();
      final port = isHy
          ? HysteriaLinkParams.port(trimmed)
          : (!uri.hasPort && (scheme == 'tuic' || scheme == 'anytls'))
          ? 443
          : uri.port;
      return (uri: uri, host: host, port: port);
    } catch (_) {
      return null;
    }
  }
}

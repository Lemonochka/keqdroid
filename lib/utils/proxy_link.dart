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
    try {
      return Uri.decodeComponent(fragment);
    } catch (_) {
      return fragment.replaceAll(RegExp(r'%[0-9A-Fa-f]{2}'), '');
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
      if (uuid.isEmpty || host.isEmpty || port <= 0) return null;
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

  static String normalizeCertSha256PinsCsv(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    return trimmed
        .split(',')
        .map(normalizeCertSha256Pin)
        .where((p) => p.isNotEmpty)
        .join(',');
  }

  static ({Uri uri, String host, int port})? parseStandardUri(String config) {
    final trimmed = config.trim();
    final isHy = isHysteriaScheme(trimmed);
    final normalized = isHy
        ? HysteriaLinkParams.splitPorts(trimmed).$1
        : trimmed;
    try {
      final uri = Uri.parse(normalized);
      final host = uri.host.trim();
      final port = isHy ? HysteriaLinkParams.port(trimmed) : uri.port;
      return (uri: uri, host: host, port: port);
    } catch (_) {
      return null;
    }
  }
}

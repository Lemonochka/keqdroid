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

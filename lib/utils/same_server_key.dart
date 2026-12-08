import 'dart:convert';

import 'awg_profile.dart';
import 'proxy_chain.dart';
import 'proxy_link.dart';
import 'socks_uri.dart';

final _scheme = RegExp(r'^([a-z][a-z0-9+.-]*)://', caseSensitive: false);

// всё, кроме имени: у barry-far/V2ray-Config 15.11.2026 копий под тегами каналов 3582 из 9489,
// и ещё 352 адреса с тем же UUID, но другим SNI или путём, а такие уже разные серверы
String sameServerKeyOf(String config) {
  final s = config.trim();
  if (s.startsWith('{')) return _withoutJsonRemark(s) ?? s;
  if (AwgProfile.isAwgConfig(s)) return _awgWithoutLeadingRemark(s) ?? s;
  final match = _scheme.firstMatch(s);
  final scheme = match?[1]!.toLowerCase();
  if (scheme == null || scheme == ProxyChainConfig.scheme) return s;
  if (scheme == 'socks' || scheme == 'socks5' || scheme == 'socks5h') {
    final socks = SocksLink.tryParse(s);
    if (socks != null) {
      final host = socks.host.contains(':')
          ? '[${socks.host.toLowerCase()}]'
          : socks.host.toLowerCase();
      return 'socks5://${Uri.encodeComponent(socks.username)}:'
          '${Uri.encodeComponent(socks.password)}@$host:${socks.port}';
    }
  }
  if (scheme == 'ss') {
    final normalized = ProxyLink.tryNormalizeShadowsocks(s);
    final hash = normalized.indexOf('#');
    final body = hash < 0 ? normalized : normalized.substring(0, hash);
    return _canonicalSsKey(body);
  }
  final hash = s.indexOf('#');
  final body = hash < 0 ? s : s.substring(0, hash);
  if (scheme == 'vmess') return _vmessWithoutName(body) ?? body;
  final tail = body.substring(match!.end);
  if (scheme == 'hy2') return 'hysteria2://$tail';
  return '$scheme://$tail';
}

// копия с большим rank (выбранная или помеченная человеком) встаёт на место первой
List<String> withoutNameCopies(
  List<String> configs, {
  int Function(String config)? rank,
}) {
  final keys = [for (final c in configs) sameServerKeyOf(c)];
  final best = <String, String>{};
  for (var i = 0; i < configs.length; i++) {
    final current = best[keys[i]];
    if (current == null || (rank != null && rank(configs[i]) > rank(current))) {
      best[keys[i]] = configs[i];
    }
  }
  final seen = <String>{};
  return [
    for (var i = 0; i < configs.length; i++)
      if (seen.add(keys[i])) best[keys[i]]!,
  ];
}

String? _withoutJsonRemark(String json) {
  try {
    final decoded = jsonDecode(json);
    if (decoded is! Map<String, dynamic>) return null;
    if (decoded.containsKey('proxies') ||
        decoded.containsKey('proxy-providers')) {
      final copy = {...decoded};
      final topName =
          (copy['name'] ??
                  copy['remarks'] ??
                  copy['remark'] ??
                  copy['profile-name'])
              ?.toString();
      for (final key in const ['remarks', 'remark', 'name', 'profile-name']) {
        copy.remove(key);
      }
      final rawProxies = copy['proxies'];
      if (!copy.containsKey('proxy-providers') &&
          !copy.containsKey('proxy-groups') &&
          rawProxies is List &&
          rawProxies.length == 1 &&
          rawProxies.first is Map) {
        final p0 = {...(rawProxies.first as Map).cast<String, dynamic>()};
        final pName = p0['name']?.toString();
        if (pName != null &&
            (topName == null || pName == topName) &&
            p0['dialer-proxy'] == null) {
          p0['name'] = '';
          copy['proxies'] = [p0];
          final rawRules = copy['rules'];
          if (rawRules is List) {
            copy['rules'] = [
              for (final r in rawRules)
                if (r is String && r == 'MATCH,$pName') 'MATCH,' else r,
            ];
          }
        }
      }
      return jsonEncode(copy);
    }
    final copy = {...decoded};
    for (final key in const ['remarks', 'remark', 'ps', 'name', 'label']) {
      copy.remove(key);
    }
    return jsonEncode(copy);
  } on FormatException {
    return null;
  }
}

String _canonicalSsKey(String body) {
  final rest = body.substring('ss://'.length);
  final qIdx = rest.indexOf('?');
  final authority = qIdx < 0 ? rest : rest.substring(0, qIdx);
  final query = qIdx < 0 ? '' : rest.substring(qIdx);
  final at = authority.lastIndexOf('@');
  if (at <= 0) return 'ss://$rest';
  final rawUser = authority.substring(0, at);
  final hostPort = authority.substring(at + 1);
  String? creds;
  if (rawUser.contains(':')) {
    try {
      creds = Uri.decodeComponent(rawUser);
    } catch (_) {
      creds = rawUser;
    }
  } else {
    try {
      final decodedUser = Uri.decodeComponent(rawUser);
      final padded = base64.normalize(
        decodedUser.replaceAll('-', '+').replaceAll('_', '/'),
      );
      final plain = utf8.decode(base64.decode(padded));
      if (plain.contains(':')) creds = plain;
    } catch (_) {}
  }
  if (creds == null || !creds.contains(':')) {
    return 'ss://$rawUser@$hostPort$query';
  }
  final b64 = base64Url.encode(utf8.encode(creds)).replaceAll('=', '');
  return 'ss://$b64@$hostPort$query';
}

String? _awgWithoutLeadingRemark(String conf) {
  final lines = const LineSplitter().convert(conf);
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].trimLeft().toLowerCase().startsWith('[interface]')) {
      return lines.sublist(i).join('\n');
    }
  }
  return null;
}

String? _vmessWithoutName(String link) {
  try {
    final payload = link
        .substring('vmess://'.length)
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll('-', '+')
        .replaceAll('_', '/');
    final decoded = jsonDecode(
      utf8.decode(base64.decode(base64.normalize(payload))),
    );
    if (decoded is Map<String, dynamic>) {
      return 'vmess://${jsonEncode({...decoded}..remove('ps'))}';
    }
  } on FormatException {
    return null;
  }
  return null;
}

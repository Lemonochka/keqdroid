import 'dart:io' show InternetAddress, InternetAddressType;

String? normalizeIpOrCidr(String raw) {
  final v = raw.trim();
  if (v.isEmpty) return null;
  if (v.startsWith('[')) {
    final close = v.indexOf(']');
    if (close <= 1) return null;
    final host = v.substring(1, close);
    final tail = v.substring(close + 1);
    final addr = InternetAddress.tryParse(host);
    if (addr == null || addr.type != InternetAddressType.IPv6) return null;
    if (tail.isEmpty) return host;
    if (!tail.startsWith('/')) return null;
    final prefixStr = tail.substring(1);
    if (!RegExp(r'^\d{1,3}$').hasMatch(prefixStr)) return null;
    final prefix = int.tryParse(prefixStr);
    if (prefix == null || prefix < 0 || prefix > 128) return null;
    return '$host/$prefix';
  }
  if (v.contains('[') || v.contains(']')) return null;
  final slash = v.indexOf('/');
  final ipPart = slash < 0 ? v : v.substring(0, slash);
  final addr = InternetAddress.tryParse(ipPart);
  if (addr == null) return null;
  if (slash < 0) return ipPart;
  final prefixStr = v.substring(slash + 1);
  if (!RegExp(r'^\d{1,3}$').hasMatch(prefixStr)) return null;
  final prefix = int.tryParse(prefixStr);
  final maxBits = addr.type == InternetAddressType.IPv6 ? 128 : 32;
  if (prefix == null || prefix < 0 || prefix > maxBits) return null;
  return '$ipPart/$prefix';
}

bool looksLikeIpOrCidr(String value) => normalizeIpOrCidr(value) != null;

// своими адресами не считаем: у многих они в обходе со времён пресета, и стратегия резолва подниматься не должна;
// список общий на оба генератора
const Set<String> kBasePrivateRanges = {
  '0.0.0.0/8',
  '10.0.0.0/8',
  '100.64.0.0/10',
  '127.0.0.0/8',
  '169.254.0.0/16',
  '172.16.0.0/12',
  '172.19.0.0/30',
  '192.0.0.0/24',
  '192.168.0.0/16',
  '198.51.100.0/24',
  '203.0.113.0/24',
  '::1/128',
  'fc00::/7',
  'fe80::/10',
};

// Только подсети внутри LAN и CGNAT. Маршрут 0.0.0.0/0 не должен уводить роутер в VPN.
bool isExplicitLanIp(String value) {
  final parts = value.split('/');
  final ip = InternetAddress.tryParse(parts.first);
  if (ip == null) return false;
  final b = ip.rawAddress;
  final bits = parts.length == 1
      ? b.length * 8
      : int.tryParse(parts.last) ?? -1;
  if (b.length == 16) return bits >= 7 && (b[0] & 0xfe) == 0xfc;
  return b[0] == 10 && bits >= 8 ||
      b[0] == 172 && (b[1] & 240) == 16 && bits >= 12 ||
      b[0] == 192 && b[1] == 168 && bits >= 16 ||
      b[0] == 100 && (b[1] & 192) == 64 && bits >= 10;
}

// В TUN доступны только две штатные базы. Пути из подписки ядру не передаём.
String? normalizeExtGeoRule(String value) {
  final parts = value.toLowerCase().split(':');
  if (parts.length != 3 || parts.last.isEmpty) return null;
  return switch ((parts.first, parts[1])) {
    ('ext' || 'ext-ip', 'geoip.dat') => 'geoip:${parts.last}',
    ('ext' || 'ext-domain' || 'ext-site', 'geosite.dat') =>
      'geosite:${parts.last}',
    _ => null,
  };
}

({List<String> domains, List<String> ips}) splitDomainsAndIps(
  List<String> entries,
) {
  final domains = <String>[];
  final ips = <String>[];
  for (final raw in entries) {
    final v = raw.trim();
    if (v.isEmpty) continue;
    final lower = v.toLowerCase();
    if (lower.startsWith('geoip:')) {
      ips.add(v);
      continue;
    }
    if (lower.startsWith('ext:') ||
        lower.startsWith('ext-ip:') ||
        lower.startsWith('ext-domain:') ||
        lower.startsWith('ext-site:')) {
      final token = normalizeExtGeoRule(v);
      if (token != null) {
        (token.startsWith('geoip:') ? ips : domains).add(token);
      }
      continue;
    }
    final normalizedIp = normalizeIpOrCidr(v);
    if (normalizedIp != null) {
      ips.add(normalizedIp);
      continue;
    }
    if (!lower.startsWith('regexp:')) {
      if (v.contains('[') || v.contains(']') || v.contains('/')) continue;
      if (v.replaceAll('*', '').replaceAll('.', '').trim().isEmpty) continue;
    }
    domains.add(v);
  }
  return (domains: domains, ips: ips);
}

({List<String> plainIps, List<String> geoipCodes}) splitGeoipTokens(
  List<String> ips,
) {
  final plainIps = <String>[];
  final geoipCodes = <String>[];
  for (final raw in ips) {
    final v = raw.trim();
    if (v.isEmpty) continue;
    final lower = v.toLowerCase();
    if (lower.startsWith('geoip:')) {
      final code = v.substring('geoip:'.length).trim();
      if (code.isNotEmpty) geoipCodes.add(code);
      continue;
    }
    plainIps.add(v);
  }
  return (plainIps: plainIps, geoipCodes: geoipCodes);
}

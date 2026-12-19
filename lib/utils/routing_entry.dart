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

({List<int> bytes, int prefix})? _parseCidrBytes(String raw) {
  final normalized = normalizeIpOrCidr(raw);
  if (normalized == null) return null;
  final slash = normalized.indexOf('/');
  final ipPart = slash < 0 ? normalized : normalized.substring(0, slash);
  final addr = InternetAddress.tryParse(ipPart);
  if (addr == null) return null;
  final bytes = addr.rawAddress;
  final maxBits = bytes.length * 8;
  final prefix = slash < 0
      ? maxBits
      : int.tryParse(normalized.substring(slash + 1)) ?? -1;
  if (prefix < 0 || prefix > maxBits) return null;
  return (bytes: bytes, prefix: prefix);
}

bool _cidrsOverlap(
  ({List<int> bytes, int prefix}) a,
  ({List<int> bytes, int prefix}) b,
) {
  if (a.bytes.length != b.bytes.length) return false;
  final minPrefix = a.prefix < b.prefix ? a.prefix : b.prefix;
  final fullBytes = minPrefix ~/ 8;
  for (var i = 0; i < fullBytes; i++) {
    if (a.bytes[i] != b.bytes[i]) return false;
  }
  final remBits = minPrefix % 8;
  if (remBits > 0) {
    final mask = (0xFF << (8 - remBits)) & 0xFF;
    if ((a.bytes[fullBytes] & mask) != (b.bytes[fullBytes] & mask)) {
      return false;
    }
  }
  return true;
}

final List<({List<int> bytes, int prefix})> _parsedPrivateRanges = [
  for (final r in kBasePrivateRanges) ?_parseCidrBytes(r),
];

bool ipOverlapsPrivateRanges(String raw) {
  final parsed = _parseCidrBytes(raw);
  if (parsed == null) return false;
  // Catch-all 0.0.0.0/0 or ::/0 is not a deliberate private-subnet override.
  if (parsed.prefix == 0) return false;
  for (final priv in _parsedPrivateRanges) {
    if (_cidrsOverlap(parsed, priv)) return true;
  }
  return false;
}

({String prefix, String file, String code, bool negated, bool isIp})?
parseExtGeoToken(String raw) {
  var v = raw.trim();
  if (v.isEmpty) return null;
  var negated = false;
  while (v.startsWith('!')) {
    negated = !negated;
    v = v.substring(1).trimLeft();
  }
  final lower = v.toLowerCase();
  String? prefix;
  for (final p in const ['ext-ip:', 'ext-domain:', 'ext-site:', 'ext:']) {
    if (lower.startsWith(p)) {
      prefix = p;
      break;
    }
  }
  if (prefix == null) return null;
  final body = v.substring(prefix.length);
  final colon = body.indexOf(':');
  if (colon <= 0) return null;
  final file = body.substring(0, colon).trim();
  final code = body.substring(colon + 1).trim();
  if (file.isEmpty || code.isEmpty) return null;
  final lowerFile = file.toLowerCase();
  final isIp =
      prefix == 'ext-ip:' ||
      (prefix == 'ext:' && lowerFile == 'geoip.dat');
  return (
    prefix: prefix,
    file: file,
    code: code,
    negated: negated,
    isIp: isIp,
  );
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
    final ext = parseExtGeoToken(v);
    if (ext != null) {
      if (ext.isIp) {
        ips.add(v);
      } else {
        domains.add(v);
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
    final ext = parseExtGeoToken(v);
    if (ext != null && ext.isIp) {
      if (!ext.negated &&
          ext.file.toLowerCase() == 'geoip.dat' &&
          !ext.code.startsWith('!')) {
        geoipCodes.add(ext.code);
      } else {
        plainIps.add(v);
      }
      continue;
    }
    plainIps.add(v);
  }
  return (plainIps: plainIps, geoipCodes: geoipCodes);
}

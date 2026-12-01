library;

import 'dart:io' show InternetAddress;

// у mihomo тот же диапазон записан с .1: оттуда он берёт адрес своего tun-интерфейса
const kFakeIpRange = '198.18.0.0/16';

// dns.FakeIPv6Pool ядра (RFC 5180), не попадает в fc00::/7 из direct-private
const kFakeIpv6Range = '2001:2::/48';

// проверки связности ОС, STUN и FCM: получив немой адрес, система рисует нет интернета, а пуши виснут без снифера на 5228
const kFakeIpFilter = <String>[
  '+.lan',
  '+.local',
  '+.localdomain',
  '+.home.arpa',
  '+.arpa',
  '+.invalid',
  'localhost',
  'router.asus.com',
  '+.plex.direct',
  'connectivitycheck.gstatic.com',
  'connectivitycheck.android.com',
  '+.msftconnecttest.com',
  '+.msftncsi.com',
  'captive.apple.com',
  'detectportal.firefox.com',
  'nmcheck.gnome.org',
  'connect.rom.miui.com',
  'connectivitycheck.platform.hicloud.com',
  'time.*.com',
  '+.ntp.org',
  '+.mtalk.google.com',
  '+.stun.*.*',
  '+.stun.*.*.*',
  'stun.l.google.com',
  'lens.l.google.com',
  'turn.cloudflare.com',
  '+.srv.nintendo.net',
  '+.stun.playstation.net',
  '+.xboxlive.com',
];

List<String> fakeIpFilterAsRules() => [
  for (final pattern in kFakeIpFilter) _asRule(pattern),
];

String _asRule(String pattern) {
  if (!pattern.contains('*') && !pattern.startsWith('+.')) {
    return 'full:$pattern';
  }
  if ((pattern.startsWith('*.') || pattern.startsWith('+.')) &&
      !pattern.substring(2).contains('*')) {
    return 'domain:${pattern.substring(2)}';
  }
  final deepPrefix = pattern.startsWith('+.');
  final body = deepPrefix ? pattern.substring(2) : pattern;
  final labels = [
    for (final label in body.split('.'))
      label == '*' ? '[^.]+' : RegExp.escape(label),
  ];
  final prefix = deepPrefix ? r'^(?:.+\.)?' : '^';
  return 'regexp:$prefix${labels.join(r'\.')}\$';
}

bool _usableIpv4Bytes(List<int> b) {
  if (b.length != 4) return false;
  if (b[0] == 0 || b[0] == 127 || b[0] >= 224) return false;
  if (b[0] == 169 && b[1] == 254) return false;
  if (b[0] == 198 && (b[1] == 18 || b[1] == 19)) return false;
  return true;
}

// отсекает пулы Fake IP (198.18.0.0/15, 2001:2::/48, fc00::/18), чтобы подменный адрес не попал в hosts пинга
bool usableResolvedServerIp(String? raw) {
  final trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty || trimmed == '0.0.0.0' || trimmed == '::') return false;
  final parsed = InternetAddress.tryParse(trimmed);
  if (parsed == null ||
      parsed.isLoopback ||
      parsed.isLinkLocal ||
      parsed.isMulticast) {
    return false;
  }
  final bytes = parsed.rawAddress;
  if (bytes.length == 4) return _usableIpv4Bytes(bytes);
  var mappedV4 = bytes[10] == 0xff && bytes[11] == 0xff;
  for (var i = 0; mappedV4 && i < 10; i++) {
    if (bytes[i] != 0) mappedV4 = false;
  }
  if (mappedV4) return _usableIpv4Bytes(bytes.sublist(12, 16));
  if (bytes[0] == 0x20 &&
      bytes[1] == 0x01 &&
      bytes[2] == 0x00 &&
      bytes[3] == 0x02 &&
      bytes[4] == 0x00 &&
      bytes[5] == 0x00) {
    return false;
  }
  if (bytes[0] == 0xfc && bytes[1] == 0x00 && (bytes[2] & 0xc0) == 0) {
    return false;
  }
  return true;
}

bool usableResolvedServerIpv4(String? raw) {
  final trimmed = raw?.trim() ?? '';
  if (!usableResolvedServerIp(trimmed)) return false;
  return InternetAddress.tryParse(trimmed)?.rawAddress.length == 4;
}

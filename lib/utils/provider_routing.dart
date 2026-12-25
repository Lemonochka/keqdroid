import 'dart:convert';

import '../models/app_settings.dart';
import '../models/traffic_route.dart';
import 'rule_lists.dart';
import 'traffic_routes.dart';

// профиль Happ: ссылка <схема>://routing/add|onadd/<base64 json> или routing/off, тот же формат у Incy и у нас.
// v2RayTun шлёт в заголовке routing правила xray в base64
sealed class ProviderRouting {
  const ProviderRouting();
}

final class ProviderRoutingOff extends ProviderRouting {
  const ProviderRoutingOff();
}

final class ProviderRoutingRules extends ProviderRouting {
  const ProviderRoutingRules({
    required this.name,
    required this.finalOutbound,
    required this.routes,
  });

  final String? name;
  final String finalOutbound;
  final List<TrafficRoute> routes;
}

final _link = RegExp(
  r'^(?:happ|incy|keqdroid|keqdis)://routing/(add|onadd|off)(?:/(.*))?$',
  caseSensitive: false,
  dotAll: true,
);

final _linkInText = RegExp(
  r'(?<![A-Za-z0-9+.\-])(?:happ|incy|keqdroid|keqdis)://routing/(?:off\b|(?:add|onadd)/[A-Za-z0-9+/=_%\-]+)',
  caseSensitive: false,
);

bool isRoutingLink(String raw) => _link.hasMatch(raw.trim());

List<String> routingLinksInText(String raw) => [
  for (final m in _linkInText.allMatches(raw)) m.group(0)!,
];

List<String> routingCandidatesFromClipboard(String raw) {
  final out = <String>[];
  for (final rawLine in raw.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    if (isRoutingLink(line) && parseProviderRouting(line) != null) {
      out.add(line);
      continue;
    }
    final inLine = routingLinksInText(line);
    if (inLine.isNotEmpty) {
      out.addAll(inLine);
    } else if (isRoutingLink(line)) {
      out.add(line);
    }
  }
  return out;
}

ProviderRouting? parseProviderRouting(String raw) {
  final value = raw.trim();
  if (value.isEmpty) return null;
  final link = _link.firstMatch(value);
  if (link != null) {
    if (link.group(1)!.toLowerCase() == 'off') {
      return const ProviderRoutingOff();
    }
    final json = _decodeObject(link.group(2) ?? '');
    return json == null ? null : _fromObject(json);
  }
  final json = value.startsWith('{')
      ? _jsonObject(value)
      : _decodeObject(value);
  return json == null ? null : _fromObject(json);
}

// Happ берёт ссылку из тела подписки как есть, а тело бывает целиком в base64
ProviderRouting? providerRoutingInBody(String body) {
  final decoded = _decodeText(body.trim());
  for (final text in [body, ?decoded]) {
    for (final m in _linkInText.allMatches(text)) {
      final parsed = parseProviderRouting(m.group(0)!);
      if (parsed != null) return parsed;
    }
  }
  return null;
}

// у 3X-UI выключенная маршрутизация приходит заголовком Routing-Enable: 0, правила рядом могут остаться
ProviderRouting? providerRoutingFromHeaders(
  String? Function(String name) header,
) {
  final enable = header('routing-enable')?.trim().toLowerCase();
  if (enable == '0' || enable == 'false') return const ProviderRoutingOff();
  final value = header('routing');
  return value == null ? null : parseProviderRouting(value);
}

// явное отключение в заголовке сильнее ссылки, оставшейся в теле подписки
ProviderRouting? resolveProviderRouting(
  ProviderRouting? bodyRouting,
  String? Function(String name) header,
) {
  final headerRouting = providerRoutingFromHeaders(header);
  if (headerRouting is ProviderRoutingOff) return headerRouting;
  return bodyRouting ?? headerRouting;
}

ProviderRouting? _fromObject(Map<String, dynamic> json) {
  if (json['rules'] is List) return _fromXrayRouting(json);
  const happKeys = {
    'Name',
    'GlobalProxy',
    'DirectSites',
    'DirectIp',
    'ProxySites',
    'ProxyIp',
    'BlockSites',
    'BlockIp',
  };
  if (!json.keys.any(happKeys.contains)) return null;

  List<String> list(String key) => [
    for (final e in (json[key] is List ? json[key] as List : const []))
      if (e is String) e,
  ];
  TrafficRoute? route(String id, RouteTarget target, String sites, String ip) {
    final entries = [
      for (final e in list(sites)) ?_entry(e),
      for (final e in list(ip))
        if (e.trim() != '0.0.0.0/0' &&
            e.trim() != '::/0' &&
            e.trim() != '::0/0')
          ?_entry(e),
    ];
    if (entries.isEmpty) return null;
    return TrafficRoute(id: id, sites: entries.join('\n'), target: target);
  }

  // DNS, свои geo-базы, FakeDNS и DomainStrategy у нас общие на приложение, в профиль не ложатся.
  // RouteOrder тоже: порядок наш, блок, напрямую, через VPN, совпадает с порядком Happ по умолчанию
  return ProviderRoutingRules(
    name: _name(json['Name']),
    finalOutbound: _isFalse(json['GlobalProxy'])
        ? AppSettings.finalOutboundDirect
        : AppSettings.finalOutboundProxy,
    routes: [
      ?route('provider-block', RouteTarget.block, 'BlockSites', 'BlockIp'),
      ?route('provider-direct', RouteTarget.direct, 'DirectSites', 'DirectIp'),
      ?route('provider-proxy', RouteTarget.vpn, 'ProxySites', 'ProxyIp'),
    ],
  );
}

// правило с портом, протоколом, процессом и прочим не записать маршрутом: расширять его опаснее, чем пропустить
const _xrayRuleKeys = {
  'type',
  'domain',
  'domains',
  'ip',
  'outboundTag',
  'network',
  'port',
  'domainMatcher',
  'enabled',
  'id',
  '__name__',
  'remarks',
  'ruleTag',
};

List<String> _xrayStringList(Object? raw) {
  if (raw is List) {
    return [
      for (final e in raw)
        if (e is String && e.trim().isNotEmpty) e.trim(),
    ];
  }
  if (raw is String) {
    return [
      for (final part in raw.split(','))
        if (part.trim().isNotEmpty) part.trim(),
    ];
  }
  return const [];
}

ProviderRouting? _fromXrayRouting(Map<String, dynamic> json) {
  final routes = <TrafficRoute>[];
  var finalOutbound = AppSettings.finalOutboundProxy;
  var matchedCatchAll = false;
  final rules = json['rules'] as List;
  for (var i = 0; i < rules.length; i++) {
    final rule = rules[i];
    if (rule is! Map<String, dynamic>) continue;
    if (rule['enabled'] == false) continue;
    if (!rule.entries.every(
      (e) => e.value == null || _xrayRuleKeys.contains(e.key),
    )) {
      continue;
    }
    final tag = '${rule['outboundTag'] ?? ''}'.trim().toLowerCase();
    final target = switch (tag) {
      'direct' => RouteTarget.direct,
      'proxy' => RouteTarget.vpn,
      'block' => RouteTarget.block,
      _ => null,
    };
    if (target == null) continue;
    final rawPort = rule['port'];
    if (rawPort != null) {
      final port = rawPort.toString().replaceAll(' ', '');
      if (port.isNotEmpty && port != '0-65535' && port != '1-65535') continue;
    }
    final rawNetwork = rule['network'];
    if (rawNetwork != null) {
      final nets = {for (final n in _xrayStringList(rawNetwork)) n.toLowerCase()};
      if (nets.isNotEmpty && (!nets.contains('tcp') || !nets.contains('udp'))) {
        continue;
      }
    }
    final hasDomainKey = rule['domain'] != null || rule['domains'] != null;
    final hasIpKey = rule['ip'] != null;
    final rawDomains = [
      ..._xrayStringList(rule['domain']),
      ..._xrayStringList(rule['domains']),
    ];
    final rawIps = _xrayStringList(rule['ip']);
    if ((hasDomainKey && rawDomains.isEmpty) || (hasIpKey && rawIps.isEmpty)) {
      continue;
    }
    if (!hasDomainKey &&
        rawIps.isNotEmpty &&
        rawIps.every((e) => e == '::/0' || e == '::0/0')) {
      continue;
    }
    final rawIpSet = rawIps.toSet();
    final isIpCatchAll =
        !hasDomainKey &&
        (rawIpSet.contains('0.0.0.0/0') ||
            (rawIpSet.contains('0.0.0.0/1') &&
                rawIpSet.contains('128.0.0.0/1')));
    final hasCatchAllField =
        rule['network'] != null || rule['port'] != null;
    if ((!hasDomainKey && !hasIpKey && hasCatchAllField) || isIpCatchAll) {
      // правило на весь трафик: всё, что ниже, xray уже не увидит
      matchedCatchAll = true;
      finalOutbound = switch (target) {
        RouteTarget.direct => AppSettings.finalOutboundDirect,
        RouteTarget.block => AppSettings.finalOutboundBlock,
        _ => AppSettings.finalOutboundProxy,
      };
      break;
    }
    if (!hasDomainKey && !hasIpKey) continue;
    final cleanedDomains = [for (final e in rawDomains) ?_entry(e)];
    final cleanedIps = [
      for (final e in rawIps)
        if (e != '0.0.0.0/0' && e != '::/0' && e != '::0/0') ?_entry(e),
    ];
    // в чистом правиле xray домен и ip связаны через И, а у маршрутов v2RayTun (__name__, id, domains) они списком ИЛИ
    final isV2rayTunRoute =
        rule.containsKey('__name__') ||
        rule.containsKey('id') ||
        rule.containsKey('domains') ||
        json.containsKey('id');
    if ((hasDomainKey && cleanedDomains.isEmpty) ||
        (hasIpKey && cleanedIps.isEmpty) ||
        (!isV2rayTunRoute &&
            cleanedDomains.isNotEmpty &&
            cleanedIps.isNotEmpty)) {
      continue;
    }
    final entries = [...cleanedDomains, ...cleanedIps];
    if (entries.isEmpty) continue;
    routes.add(
      TrafficRoute(
        id: 'provider-$i',
        sites: entries.join('\n'),
        target: target,
      ),
    );
  }
  if (routes.isEmpty && !matchedCatchAll) return null;
  return ProviderRoutingRules(
    name: _name(json['name']),
    finalOutbound: finalOutbound,
    routes: routes,
  );
}

// при импорте keyword: оставляем regexp без якорей для совместимости; ext: ссылается на чужие .dat, ссылки на
// списки качались бы через туннель по воле провайдера
String? _entry(String raw) {
  final v = raw.trim();
  if (v.isEmpty || v.startsWith('!')) return null;
  final lower = v.toLowerCase();
  if (lower.startsWith('keyword:')) {
    final word = v.substring('keyword:'.length).trim();
    return word.isEmpty ? null : 'regexp:${RegExp.escape(word)}';
  }
  if (lower.startsWith('ext:') ||
      lower.startsWith('ext-domain:') ||
      lower.startsWith('ext-ip:') ||
      lower.startsWith('ext-site:') ||
      lower.startsWith('dotless:') ||
      lower.startsWith('http://') ||
      lower.startsWith('https://')) {
    return null;
  }
  return v;
}

String? _name(Object? raw) {
  final name = raw is String ? raw.trim() : '';
  return name.isEmpty ? null : name;
}

bool _isFalse(Object? raw) =>
    raw == false ||
    raw == 0 ||
    (raw is String &&
        (raw.trim().toLowerCase() == 'false' || raw.trim() == '0'));

Map<String, dynamic>? _decodeObject(String payload) {
  var text = payload.trim();
  if (text.contains('%')) {
    try {
      text = Uri.decodeComponent(text);
    } on Object {
      return null;
    }
  }
  final decoded = _decodeText(text);
  return decoded == null ? null : _jsonObject(decoded);
}

Map<String, dynamic>? _jsonObject(String text) {
  try {
    final json = jsonDecode(text);
    return json is Map<String, dynamic> ? json : null;
  } on FormatException {
    return null;
  }
}

bool _isBase64Whitespace(int c) =>
    c == 0x20 ||
    (c >= 0x09 && c <= 0x0d) ||
    c == 0x85 ||
    c == 0xa0 ||
    c == 0x1680 ||
    (c >= 0x2000 && c <= 0x200a) ||
    c == 0x2028 ||
    c == 0x2029 ||
    c == 0x202f ||
    c == 0x205f ||
    c == 0x3000 ||
    c == 0xfeff;

bool _looksLikeBase64(String input) {
  for (var i = 0; i < input.length; i++) {
    final c = input.codeUnitAt(i);
    final ok =
        (c >= 0x41 && c <= 0x5a) ||
        (c >= 0x61 && c <= 0x7a) ||
        (c >= 0x30 && c <= 0x39) ||
        c == 0x2b ||
        c == 0x2f ||
        c == 0x3d ||
        c == 0x2d ||
        c == 0x5f ||
        _isBase64Whitespace(c);
    if (!ok) return false;
  }
  return input.isNotEmpty;
}

String? _decodeText(String input) {
  if (!_looksLikeBase64(input)) return null;
  final compact = input
      .replaceAll(RegExp(r'\s+'), '')
      .replaceAll('-', '+')
      .replaceAll('_', '/');
  if (compact.isEmpty) return null;
  final padded = switch (compact.length % 4) {
    2 => '$compact==',
    3 => '$compact=',
    _ => compact,
  };
  try {
    return const Utf8Decoder().convert(base64.decode(base64.normalize(padded)));
  } on Object {
    return null;
  }
}

final _ipEntry = RegExp(
  r'^(geoip:|\d{1,3}(\.\d{1,3}){3}(/\d{1,2})?$|[0-9a-f]*:[0-9a-f:]+(/\d{1,3})?$)',
  caseSensitive: false,
);

// формат Happ не передаёт маршрут по приложениям, через другой сервер, список по ссылке и остальное в блок,
// они идут в skipped; записи отсеиваются те же, что выбросит разбор у получателя
({String link, int skipped}) routingLinkOf({
  required String name,
  required String finalOutbound,
  required List<TrafficRoute> routes,
}) {
  final sites = <RouteTarget, List<String>>{};
  final ips = <RouteTarget, List<String>>{};
  var skipped = finalOutbound == AppSettings.finalOutboundBlock ? 1 : 0;
  for (final route in routes) {
    if (!route.enabled) continue;
    // протокола в этом формате нет: блок QUIC у YouTube уехал бы блоком всего YouTube
    final all =
        route.allApps &&
            route.target != RouteTarget.server &&
            !routeHasProtocol(route)
        ? routingEntries(routeEntriesText(route))
        : const <String>[];
    final kept = [
      for (final e in all)
        if (_entry(e) != null) e,
    ];
    if (kept.isEmpty || kept.length < all.length) skipped++;
    for (final e in kept) {
      (_ipEntry.hasMatch(e) ? ips : sites)
          .putIfAbsent(route.target, () => [])
          .add(e);
    }
  }
  List<String> of(Map<RouteTarget, List<String>> m, RouteTarget t) =>
      m[t] ?? const [];
  final json = {
    'Name': name,
    'GlobalProxy': finalOutbound == AppSettings.finalOutboundDirect
        ? 'false'
        : 'true',
    'BlockSites': of(sites, RouteTarget.block),
    'BlockIp': of(ips, RouteTarget.block),
    'DirectSites': of(sites, RouteTarget.direct),
    'DirectIp': of(ips, RouteTarget.direct),
    'ProxySites': of(sites, RouteTarget.vpn),
    'ProxyIp': of(ips, RouteTarget.vpn),
  };
  return (
    link:
        'keqdroid://routing/add/${base64.encode(utf8.encode(jsonEncode(json)))}',
    skipped: skipped,
  );
}

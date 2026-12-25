import 'dart:convert';
import 'dart:io' show InternetAddress;

import 'core_geodata_token.dart';
import 'core_config_guard.dart';
import 'deprecated_xray_fields.dart';
import 'geo_asset_index.dart';
import 'geo_rule_sanitizer.dart';
import 'multi_ping_config.dart';
import 'proxy_link.dart';
import 'removed_tls_fields.dart';
import 'rule_lists.dart';
import 'xray_key_case.dart';

class XrayRouteInfo {
  const XrayRouteInfo({
    required this.tag,
    required this.protocol,
    required this.network,
    required this.security,
    this.hasMux = false,
    this.hasVision = false,
    this.hasFragment = false,
    this.dialerProxies = const [],
  });

  final String tag;
  final String protocol;
  final String network;
  final String security;
  final bool hasMux;
  final bool hasVision;
  final bool hasFragment;
  final List<String> dialerProxies;
}

class XrayBalancerInfo {
  const XrayBalancerInfo({
    required this.tag,
    required this.strategy,
    this.fallbackTag,
    this.fallbackIsDirect = false,
    required this.routes,
    this.isSynthetic = false,
  });

  final String tag;
  final String strategy;
  final String? fallbackTag;
  final bool fallbackIsDirect;
  final List<XrayRouteInfo> routes;
  final bool isSynthetic;
}

class CustomXrayConfig {
  CustomXrayConfig._(this.json);

  final Map<String, dynamic> json;

  static const _localOutboundProtocols = {
    'freedom',
    'blackhole',
    'dns',
    'loopback',
    'direct',
    'block',
  };

  static const _requiredKey = 'outbounds';

  static const _remarkKeys = ['remarks', 'remark', 'ps', 'name', 'label'];

  // остальное ядро исполняет на устройстве: api и metrics открывают порты, env меняет окружение ядра,
  // geodata по расписанию перезаписывает файлы в каталоге геобаз, а на Windows там каталог программы
  static const _providerKeys = CoreConfigGuard.xrayProviderTopSections;

  static bool looksLikeJson(String raw) {
    final trimmed = raw.startsWith('\uFEFF')
        ? raw.substring(1).trimLeft()
        : raw.trimLeft();
    if (trimmed.isEmpty) return false;
    if (trimmed.startsWith('{')) return true;
    if (trimmed.startsWith('//') ||
        trimmed.startsWith('/*') ||
        trimmed.startsWith('#')) {
      return _withoutComments(trimmed).trimLeft().startsWith('{');
    }
    return false;
  }

  static Object? _decodeJsonOrJsonc(String raw) {
    final text = raw.startsWith('\uFEFF') ? raw.substring(1) : raw;
    try {
      return jsonDecode(text);
    } on FormatException {
      return jsonDecode(_withoutComments(text));
    }
  }

  static CustomXrayConfig? tryParse(String raw) {
    if (!looksLikeJson(raw)) return null;
    final Object? decoded;
    try {
      decoded = _decodeJsonOrJsonc(raw);
    } on Object {
      return null;
    }
    if (decoded is! Map) return null;
    return _fromMap(canonicalXrayKeys(_asStringMap(decoded)));
  }

  static CustomXrayConfig? _fromMap(Map<String, dynamic> rawMap) {
    if (CoreConfigGuard.hasXrayEnvReference(rawMap)) return null;
    final map = _normalizeXrayTags(_deepCopy(rawMap));
    final outbounds = _outboundsOf(map);
    if (outbounds.isEmpty) return null;
    // у sing-box аутбаунд различается по type, у xray по protocol, а protocol у SSR-узла sing-box задаёт обфускацию
    if (!outbounds.any(_isXrayOutbound)) return null;
    return CustomXrayConfig._(map);
  }

  static String? describeProblem(String raw) {
    if (!looksLikeJson(raw)) return 'Not a JSON object';
    final Object? decoded;
    try {
      decoded = _decodeJsonOrJsonc(raw);
    } on Object catch (e) {
      return 'Invalid JSON: $e';
    }
    if (decoded is! Map) return 'JSON config must be an object';
    final map = _asStringMap(decoded);
    if (CoreConfigGuard.hasXrayEnvReference(map)) {
      return 'Xray config references environment variables (env:), '
          'which is not allowed';
    }
    final outbounds = _outboundsOf(map);
    if (outbounds.isEmpty) {
      return 'JSON config has no "outbounds" — this is not an Xray config';
    }
    if (!outbounds.any(_isXrayOutbound)) {
      return 'This looks like a sing-box config (outbounds use "type"). '
          'Only Xray JSON configs are supported.';
    }
    return null;
  }

  static bool _isXrayOutbound(Map<String, dynamic> outbound) =>
      CoreConfigGuard.foldedKeyOf(outbound, 'protocol') != null &&
      CoreConfigGuard.foldedKeyOf(outbound, 'type') == null;

  static List<String> extractConfigs(
    String raw, {
    bool Function(CustomXrayConfig)? where,
  }) {
    final text = raw.trim();
    if (text.isEmpty) return const [];
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on Object {
      try {
        decoded = jsonDecode(_withoutComments(text));
      } on Object {
        return const [];
      }
    }
    if (decoded is Map) {
      final config = _fromMap(_asStringMap(decoded));
      if (config == null || (where != null && !where(config))) return const [];
      return [config.encode()];
    }
    if (decoded is List) {
      final out = <String>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final config = _fromMap(_asStringMap(item));
        if (config != null && (where == null || where(config))) {
          out.add(config.encode());
        }
      }
      return out;
    }
    return const [];
  }

  // сам xray читает // /* */ и # вне строк в двойных кавычках (infra/conf/json/reader.go)
  static String _withoutComments(String text) {
    final out = StringBuffer();
    var inString = false;
    var i = 0;
    while (i < text.length) {
      final c = text[i];
      final next = i + 1 < text.length ? text[i + 1] : '';
      if (inString) {
        out.write(c);
        if (c == '\\' && next.isNotEmpty) {
          out.write(next);
          i += 2;
          continue;
        }
        if (c == '"') inString = false;
        i++;
      } else if (c == '"') {
        inString = true;
        out.write(c);
        i++;
      } else if (c == '#' || (c == '/' && next == '/')) {
        while (i < text.length && text[i] != '\n') {
          i++;
        }
      } else if (c == '/' && next == '*') {
        i += 2;
        while (i < text.length) {
          if (text[i] == '*' && i + 1 < text.length && text[i + 1] == '/') {
            i += 2;
            break;
          }
          if (text[i] == '\n') out.write('\n');
          i++;
        }
      } else {
        out.write(c);
        i++;
      }
    }
    return out.toString();
  }

  static Map<String, dynamic> _normalizeXrayTags(Map<String, dynamic> map) {
    void trimDialerSubtree(Object? node) {
      if (node is Map) {
        for (final key in node.keys.toList()) {
          final val = node[key];
          if (CoreConfigGuard.foldGoAsciiKey('$key') == 'dialerproxy' &&
              val is String) {
            node[key] = val.trim();
          } else {
            trimDialerSubtree(val);
          }
        }
      } else if (node is List) {
        for (final item in node) {
          trimDialerSubtree(item);
        }
      }
    }

    void trimKey(Map<dynamic, dynamic> map, String foldedKey) {
      final key = _foldedMapKey(map, foldedKey);
      if (key != null && map[key] is String) {
        map[key] = (map[key] as String).trim();
      }
    }

    void trimListKey(Map<dynamic, dynamic> map, String foldedKey) {
      final key = _foldedMapKey(map, foldedKey);
      if (key != null && map[key] is List) {
        map[key] = [
          for (final item in map[key] as List)
            item is String ? item.trim() : item,
        ];
      }
    }

    final outboundsKey = CoreConfigGuard.foldedKeyOf(map, 'outbounds');
    final outbounds = outboundsKey != null ? map[outboundsKey] : null;
    if (outbounds is List) {
      outbounds.removeWhere(CoreGeodataToken.isGeodataXrayOutbound);
      for (final item in outbounds) {
        if (item is! Map) continue;
        trimKey(item, 'tag');
        final psKey = _foldedMapKey(item, 'proxysettings');
        final ps = psKey != null ? item[psKey] : null;
        if (ps is Map) trimKey(ps, 'tag');
        trimDialerSubtree(item);
      }
    }
    final inboundsKey = CoreConfigGuard.foldedKeyOf(map, 'inbounds');
    final inbounds = inboundsKey != null ? map[inboundsKey] : null;
    if (inbounds is List) {
      for (final item in inbounds) {
        if (item is Map) trimKey(item, 'tag');
      }
    }
    final routingKey = CoreConfigGuard.foldedKeyOf(map, 'routing');
    final routing = routingKey != null ? map[routingKey] : null;
    if (routing is Map) {
      final rulesKey = _foldedMapKey(routing, 'rules');
      final rules = rulesKey != null ? routing[rulesKey] : null;
      if (rules is List) {
        for (final rule in rules) {
          if (rule is! Map) continue;
          trimKey(rule, 'outboundtag');
          trimKey(rule, 'balancertag');
          trimListKey(rule, 'inboundtag');
        }
      }
      final balancersKey = _foldedMapKey(routing, 'balancers');
      final balancers = balancersKey != null ? routing[balancersKey] : null;
      if (balancers is List) {
        for (final b in balancers) {
          if (b is! Map) continue;
          trimKey(b, 'tag');
          trimKey(b, 'fallbacktag');
          trimListKey(b, 'selector');
        }
      }
    }
    for (final entry in map.entries) {
      final folded = CoreConfigGuard.foldGoAsciiKey(entry.key);
      if ((folded == 'observatory' || folded == 'burstobservatory') &&
          entry.value is Map) {
        trimListKey(entry.value as Map, 'subjectselector');
      }
    }
    return map;
  }

  String encode() => const JsonEncoder.withIndent('  ').convert(json);

  String get remarks {
    for (final key in _remarkKeys) {
      final value = json[key];
      if (value is String && value.trim().isNotEmpty) return value.trim();
    }
    return '';
  }

  Map<String, dynamic>? get primaryOutbound {
    final outbounds = _outboundsOf(json);
    for (final outbound in outbounds) {
      final protocol =
          _foldedFieldValue(outbound, 'protocol')?.toString().toLowerCase() ??
          '';
      if (_localOutboundProtocols.contains(protocol)) continue;
      return outbound;
    }
    return outbounds.isEmpty ? null : outbounds.first;
  }

  String get primaryOutboundTag => _choosePrimaryTag(_outboundsOf(json));

  // в маршрут идёт главный выход и те, через которые он ходит сам, под тегами tag, tag-1...
  // теги автора совпали бы с тегами сессии. null, если dialerProxy ведёт мимо его выходов
  List<Map<String, dynamic>>? routeOutbounds(
    String tag, {
    String? domainStrategy,
  }) {
    final primary = primaryOutbound;
    if (primary == null) return null;
    final byTag = <String, Map<String, dynamic>>{
      for (final outbound in _outboundsOf(json))
        if ((outbound['tag']?.toString().trim() ?? '').isNotEmpty)
          outbound['tag'].toString().trim(): outbound,
    };
    final picked = [primary];
    final primaryTag = primary['tag']?.toString().trim() ?? '';
    final tags = <String, String>{if (primaryTag.isNotEmpty) primaryTag: tag};
    for (var i = 0; i < picked.length; i++) {
      for (final dialer in _dialerProxiesOf(picked[i])) {
        if (tags.containsKey(dialer)) continue;
        final next = byTag[dialer];
        if (next == null) return null;
        tags[dialer] = '$tag-${picked.length}';
        picked.add(next);
      }
    }

    final out = <Map<String, dynamic>>[];
    for (var i = 0; i < picked.length; i++) {
      final copy = _withoutReverse(
        (jsonDecode(jsonEncode(picked[i])) as Map).cast<String, dynamic>(),
      );
      copy['tag'] = i == 0 ? tag : tags[picked[i]['tag'].toString().trim()];
      out.add(copy);
    }
    final wrapped = <String, dynamic>{'outbounds': out};
    stripRemovedTlsFields(wrapped);
    // migrateDeprecatedXrayFields собирает новый список копий, читаем уже из wrapped
    migrateDeprecatedXrayFields(wrapped);
    final migrated = [
      for (final item in wrapped['outbounds'] as List)
        if (item is Map<String, dynamic>) item,
    ];
    for (final copy in migrated) {
      _renameDialerProxies(copy, tags);
      if (domainStrategy != null && _topDialerProxyOf(copy) == null) {
        _ensureOutboundDomainStrategy(copy, domainStrategy);
      }
    }
    return migrated;
  }

  // обратный прокси VLESS: сервер сам открывает соединения к пользователю, и direct-private пускает их в локальную сеть;
  // script, webhook, certificateFile и keyFile вычищаются во всём поддереве
  static Map<String, dynamic> _withoutReverse(Map<String, dynamic> outbound) {
    final out = (jsonDecode(jsonEncode(outbound)) as Map)
        .cast<String, dynamic>();
    var isVless = false;
    for (final entry in out.entries) {
      if (CoreConfigGuard.foldGoAsciiKey(entry.key) == 'protocol' &&
          entry.value?.toString().toLowerCase() == 'vless') {
        isVless = true;
        break;
      }
    }
    if (isVless) {
      for (final key in out.keys.toList()) {
        if (CoreConfigGuard.foldGoAsciiKey(key) == 'settings' &&
            out[key] is Map) {
          out[key] = _asStringMap(out[key] as Map)
            ..removeWhere(
              (k, _) => CoreConfigGuard.foldGoAsciiKey(k) == 'reverse',
            );
        }
      }
    }
    CoreConfigGuard.stripXrayDeniedKeys(out);
    return out;
  }

  // без domainStrategy на доменном прокси-аутбаунде xray обходит dns.hosts и зовёт системный dialer (dialer.go)
  static void _ensureOutboundDomainStrategy(
    Map<String, dynamic> outbound,
    String domainStrategy, {
    Set<String>? allowedHosts,
  }) {
    final protocol = outbound['protocol']?.toString().toLowerCase() ?? '';
    if (_localOutboundProtocols.contains(protocol)) return;
    if (_topDialerProxyOf(outbound) != null) return;
    final hasDomain = _allEndpointsOf(outbound).any((ep) {
      final host = ProxyLink.unbracketHost(ep.address.trim());
      if (host.isEmpty || InternetAddress.tryParse(host) != null) return false;
      return allowedHosts == null || allowedHosts.contains(host.toLowerCase());
    });
    if (!hasDomain) return;
    final stream = _asStringMap(
      outbound['streamSettings'] is Map
          ? outbound['streamSettings'] as Map
          : const <String, dynamic>{},
    );
    final sockopt = _asStringMap(
      stream['sockopt'] is Map
          ? stream['sockopt'] as Map
          : const <String, dynamic>{},
    );
    if ((sockopt['domainStrategy']?.toString().trim() ?? '').isEmpty) {
      sockopt['domainStrategy'] = domainStrategy;
      stream['sockopt'] = sockopt;
      outbound['streamSettings'] = stream;
    }
  }

  static int _primaryOutboundIndex(List<Object?> outbounds) {
    var firstMap = -1;
    for (var i = 0; i < outbounds.length; i++) {
      final item = outbounds[i];
      if (item is! Map) continue;
      if (firstMap < 0) firstMap = i;
      final proto =
          _foldedMapValue(item, 'protocol')?.toString().toLowerCase() ?? '';
      if (!_localOutboundProtocols.contains(proto)) return i;
    }
    return firstMap;
  }

  static String _choosePrimaryTag(List<Object?> outbounds) {
    final idx = _primaryOutboundIndex(outbounds);
    if (idx < 0) return 'proxy';
    final primary = outbounds[idx] as Map;
    final own = _foldedMapValue(primary, 'tag')?.toString().trim() ?? '';
    if (own.isNotEmpty) return own;
    final taken = <String>{
      for (var i = 0; i < outbounds.length; i++)
        if (i != idx && outbounds[i] is Map)
          if ((_foldedMapValue(outbounds[i] as Map, 'tag')?.toString().trim() ??
                  '')
              case final String t when t.isNotEmpty)
            t,
      'keq-direct',
      'keq-block',
      'keq-dns-out',
      'keq-ping-direct',
      'keq-udp-per-exit',
    };
    if (!taken.contains('proxy')) return 'proxy';
    if (!taken.contains('keq-primary')) return 'keq-primary';
    var n = 2;
    while (taken.contains('keq-primary-$n')) {
      n++;
    }
    return 'keq-primary-$n';
  }

  static void _ensurePrimaryTag(List<Object?> outbounds) {
    final idx = _primaryOutboundIndex(outbounds);
    if (idx < 0) return;
    final primary = outbounds[idx];
    if (primary is Map<String, dynamic> &&
        (_foldedFieldValue(primary, 'tag')?.toString().trim() ?? '').isEmpty) {
      _removeFoldedKeys(primary, 'tag');
      primary['tag'] = _choosePrimaryTag(outbounds);
    }
  }

  // script запускает Lua со стандартными библиотеками, а с ними и os.execute; webhook шлёт сведения о соединениях
  // на чужой адрес
  static Map<String, dynamic> _routingForCore(Map<dynamic, dynamic> routing) {
    final out = (jsonDecode(jsonEncode(_asStringMap(routing))) as Map)
        .cast<String, dynamic>();
    CoreConfigGuard.stripXrayDeniedKeys(out);
    return out;
  }

  static String? _topDialerProxyOf(Map<String, dynamic> outbound) {
    final stream = outbound['streamSettings'];
    if (stream is Map) {
      final sockopt = stream['sockopt'];
      if (sockopt is Map) {
        final dialer = sockopt['dialerProxy']?.toString().trim() ?? '';
        if (dialer.isNotEmpty) return dialer;
      }
    }
    final ps = outbound['proxySettings'];
    if (ps is Map) {
      final tag = ps['tag']?.toString().trim() ?? '';
      if (tag.isNotEmpty) return tag;
    }
    return null;
  }

  static List<String> _dialerProxiesOf(Map<String, dynamic> outbound) {
    final found = <String>[];
    void add(String raw) {
      final t = raw.trim();
      if (t.isNotEmpty && !found.contains(t)) found.add(t);
    }

    void walk(Object? node) {
      if (node is Map) {
        for (final entry in node.entries) {
          final keyLower = CoreConfigGuard.foldGoAsciiKey('${entry.key}');
          final val = entry.value;
          if (keyLower == 'dialerproxy' && val is String) {
            add(val);
          } else {
            walk(val);
          }
        }
      } else if (node is List) {
        for (final item in node) {
          walk(item);
        }
      }
    }

    walk(outbound);
    final ps = outbound['proxySettings'];
    if (ps is Map && ps['tag'] is String) {
      add(ps['tag'] as String);
    }
    return found;
  }

  static void _renameDialerProxies(Object? node, Map<String, String> renamed) {
    if (node is Map) {
      for (final key in node.keys.toList()) {
        final val = node[key];
        if (CoreConfigGuard.foldGoAsciiKey('$key') == 'dialerproxy' &&
            val is String) {
          final next = renamed[val.trim()];
          if (next != null) node[key] = next;
        } else {
          _renameDialerProxies(val, renamed);
        }
      }
    } else if (node is List) {
      for (final item in node) {
        _renameDialerProxies(item, renamed);
      }
    }
  }

  // по адресу tcp-пинг и исключение сервера из TUN, иначе коннект ядра к серверу уйдёт в петлю
  ({String address, int port}) get endpoint {
    for (final outbound in _outboundsOf(json)) {
      final protocol = outbound['protocol']?.toString().toLowerCase() ?? '';
      if (_localOutboundProtocols.contains(protocol)) continue;
      final found = _endpointOf(outbound);
      if (found != null) return found;
    }
    return (address: '', port: 0);
  }

  List<String> get allServerAddresses {
    final seen = <String>{};
    for (final outbound in _outboundsOf(json)) {
      final protocol = outbound['protocol']?.toString().toLowerCase() ?? '';
      if (_localOutboundProtocols.contains(protocol)) continue;
      for (final ep in _allEndpointsOf(outbound)) {
        if (ep.address.isNotEmpty) seen.add(ep.address);
      }
    }
    return seen.toList();
  }

  // в пинге burstObservatory ещё не успел опросить узлы и leastLoad сваливается на мёртвый fallbackTag;
  // разбираем selector и штрафы costs сами (weight.go), чтобы мерить живые выходы в порядке приоритета
  List<String> pingExitTags({int? maxCandidates = 6}) => pingExitGroups(
    maxCandidates: maxCandidates,
  ).expand((group) => group).toList();

  List<List<String>> pingExitGroups({int? maxCandidates = 6}) {
    final limit = (maxCandidates == null || maxCandidates <= 0)
        ? null
        : maxCandidates;
    final outbounds = [
      for (final o in _outboundsOf(json)) Map<String, dynamic>.of(o),
    ];
    _ensurePrimaryTag(outbounds);
    final nonLocalTags = _proxyTags(outbounds);
    final outboundsByTag = _outboundsByTag(outbounds);

    final routing = json['routing'];
    if (routing is Map) {
      final routingMap = _asStringMap(routing);
      final catchAll = _rulesOf(
        routingMap,
      )?.where(_isDefaultExitRule).firstOrNull;
      if (catchAll != null) {
        final outboundTag = catchAll['outboundTag']?.toString().trim() ?? '';
        if (outboundTag.isNotEmpty) {
          if (nonLocalTags.contains(outboundTag)) {
            return [
              [outboundTag],
            ];
          }
        } else {
          final balancerTag = catchAll['balancerTag']?.toString().trim() ?? '';
          if (balancerTag.isNotEmpty) {
            final resolved = _resolveBalancerGroups(
              routingMap,
              balancerTag,
              nonLocalTags,
              outboundsByTag: outboundsByTag,
              maxCandidates: limit,
            );
            if (resolved.isNotEmpty) {
              return resolved;
            }
          }
        }
      }
    }
    return [
      [primaryOutboundTag],
    ];
  }

  static List<List<String>> _resolveBalancerGroups(
    Map<String, dynamic> routing,
    String balancerTag,
    Set<String> nonLocalTags, {
    required Map<String, Map<String, dynamic>> outboundsByTag,
    required int? maxCandidates,
  }) {
    final balancers = routing['balancers'];
    if (balancers is! List) return const [];
    final groups = <({Map<String, dynamic> balancer, List<String> tags})>[];
    final remaining = {...nonLocalTags};
    final visited = <String>{};
    final loopbacks = <String>{};
    var tag = balancerTag;
    // пустые группы и loopback не расходуют лимит проб
    const maxRouteSteps = 32;
    while (tag.isNotEmpty &&
        visited.length < maxRouteSteps &&
        visited.add(tag)) {
      final balancer = balancers
          .whereType<Map<String, dynamic>>()
          .where((b) => b['tag'] == tag)
          .firstOrNull;
      if (balancer == null) break;
      final selectors = _rawSelectorList(balancer['selector']);
      final matched = remaining
          .where((t) => selectors.any(t.startsWith))
          .toList();
      if (matched.isNotEmpty) {
        groups.add((balancer: balancer, tags: matched));
        remaining.removeAll(matched);
      }
      if ((maxCandidates != null && groups.length == maxCandidates) ||
          remaining.isEmpty) {
        break;
      }

      var outbound = balancer['fallbackTag'];
      tag = '';
      while (outbound is String && outbound.isNotEmpty) {
        if (remaining.contains(outbound)) {
          groups.add((balancer: const {}, tags: [outbound]));
          break;
        }
        // loopback возвращает запрос в начало правил с новым inboundTag
        final node = outboundsByTag[outbound];
        if (node?['protocol'] != 'loopback' ||
            loopbacks.length >= maxRouteSteps ||
            !loopbacks.add(outbound)) {
          break;
        }
        final settings = node?['settings'];
        if (settings is! Map) break;
        final inbound = settings['inboundTag'];
        if (inbound is! String || inbound.isEmpty) break;
        final rule = _loopbackRule(routing, inbound);
        if (rule == null) break;
        outbound = rule['outboundTag'];
        if (outbound == null || outbound == '') {
          tag = rule['balancerTag']?.toString() ?? '';
        }
      }
    }

    // оставляем хотя бы одно место каждой следующей группе
    var extra = maxCandidates == null ? null : maxCandidates - groups.length;
    final result = <List<String>>[];
    for (final group in groups) {
      final tags = _balancerExits(
        group.balancer,
        group.tags,
        outboundsByTag,
        extra == null ? null : extra + 1,
      );
      result.add(tags);
      if (extra != null) extra -= tags.length - 1;
    }
    return result;
  }

  static Map<String, dynamic>? _loopbackRule(
    Map<String, dynamic> routing,
    String inbound,
  ) {
    final rules = _rulesOf(routing);
    if (rules == null) return null;
    for (final rule in rules) {
      final networks = _stringList(_foldedFieldValue(rule, 'network'));
      if (networks.isNotEmpty &&
          !networks.any((n) => n.toLowerCase() == 'tcp')) {
        continue;
      }
      final tags = _rawSelectorList(_foldedFieldValue(rule, 'inboundtag'));
      if (tags.isEmpty) {
        // общий catch-all без inboundTag сработает в router.go раньше правила для loopback
        if (_isDefaultExitRule(rule)) return null;
        continue;
      }
      if (!tags.contains(inbound)) continue;
      final rest = Map<String, dynamic>.of(rule);
      _removeFoldedKeys(rest, 'inboundtag');
      return _isDefaultExitRule(rest) ? rule : null;
    }
    return null;
  }

  static List<String> _balancerExits(
    Map<String, dynamic> balancer,
    List<String> matched,
    Map<String, Map<String, dynamic>> outboundsByTag,
    int? maxCandidates,
  ) {
    Map<String, double>? weights;
    if (matched.length > 1) {
      weights = _balancerWeights(balancer, matched);
      final indexed = matched.indexed.toList()
        ..sort((a, b) {
          final byWeight = weights![a.$2]!.compareTo(weights[b.$2]!);
          return byWeight != 0 ? byWeight : a.$1.compareTo(b.$1);
        });
      matched
        ..clear()
        ..addAll(indexed.map((e) => e.$2));
    }
    if (maxCandidates == null || matched.length <= maxCandidates) {
      return matched;
    }
    final picked = _diversifyBalancerExits(
      matched,
      weights: weights,
      outboundsByTag: outboundsByTag,
      maxCandidates: maxCandidates,
    );
    final fallback = balancer['fallbackTag'];
    if (fallback is String &&
        picked.length > 1 &&
        matched.contains(fallback) &&
        !picked.contains(fallback)) {
      picked.last = fallback;
    }
    return picked;
  }

  static List<String> _diversifyBalancerExits(
    List<String> ordered, {
    required Map<String, double>? weights,
    required Map<String, Map<String, dynamic>> outboundsByTag,
    required int maxCandidates,
  }) {
    if (maxCandidates <= 0 || ordered.isEmpty) return const [];
    final groups = <List<String>>[];
    for (var i = 0; i < ordered.length; i++) {
      final tag = ordered[i];
      final w = weights?[tag] ?? 1.0;
      if (groups.isEmpty ||
          (weights != null && (weights[groups.last.first] ?? 1.0) != w)) {
        groups.add([tag]);
      } else {
        groups.last.add(tag);
      }
    }

    bool hasBypass(String tag) {
      final o = outboundsByTag[tag];
      if (o == null) return false;
      if (_dialerProxiesOf(o).isNotEmpty) return true;
      final stream = o['streamSettings'];
      if (stream is! Map) return false;
      final mask = stream['finalmask'];
      return (mask is Map && mask.isNotEmpty) ||
          (mask is List && mask.isNotEmpty);
    }

    String signature(String tag) {
      final o = outboundsByTag[tag];
      if (o == null) return tag;
      final ep = _endpointOf(o);
      if (ep == null || ep.address.isEmpty) return tag;
      final proto = o['protocol']?.toString().toLowerCase() ?? '';
      final stream = o['streamSettings'];
      final netRaw = stream is Map ? (stream['network']?.toString() ?? '') : '';
      final net = netRaw.isEmpty ? 'tcp' : netRaw;
      final sec = stream is Map ? (stream['security']?.toString() ?? '') : '';
      final dialer = _dialerProxiesOf(o).join(',');
      var sni = '';
      var extraTransport = '';
      var maskSig = '';
      if (stream is Map) {
        final tls = stream['tlsSettings'] ?? stream['realitySettings'];
        if (tls is Map) {
          sni = tls['serverName']?.toString() ?? '';
        }
        final transport =
            stream['xhttpSettings'] ??
            stream['splithttpSettings'] ??
            stream['wsSettings'] ??
            stream['httpupgradeSettings'] ??
            stream['grpcSettings'];
        if (transport is Map) {
          extraTransport =
              '${transport['mode'] ?? ''}|${transport['host'] ?? ''}|${transport['path'] ?? ''}|${transport['serviceName'] ?? ''}';
        }
        final mask = stream['finalmask'];
        if ((mask is Map && mask.isNotEmpty) ||
            (mask is List && mask.isNotEmpty)) {
          maskSig = jsonEncode(mask);
        }
      }
      var flow = '';
      final settings = o['settings'];
      if (settings is Map && settings['vnext'] is List) {
        for (final v in settings['vnext'] as List) {
          if (v is Map && v['users'] is List) {
            for (final u in v['users'] as List) {
              if (u is Map && (u['flow']?.toString() ?? '').isNotEmpty) {
                flow = u['flow'].toString();
                break;
              }
            }
          }
          if (flow.isNotEmpty) break;
        }
      }
      if (flow.isEmpty && settings is Map) {
        flow = settings['flow']?.toString() ?? '';
      }
      return '$proto|${ep.address}:${ep.port}|$net|$sec|$sni|$flow|$extraTransport|$dialer|$maskSig';
    }

    final picked = <String>[];
    final seenSignatures = <String>{};
    final seenAddresses = <String>{};
    final seenHostPorts = <String>{};
    var pickedHasBypass = false;

    void take(String tag) {
      picked.add(tag);
      seenSignatures.add(signature(tag));
      final ep = outboundsByTag[tag] != null
          ? _endpointOf(outboundsByTag[tag]!)
          : null;
      if (ep != null && ep.address.isNotEmpty) {
        seenAddresses.add(ep.address);
        seenHostPorts.add('${ep.address}:${ep.port}');
      }
      if (hasBypass(tag)) pickedHasBypass = true;
    }

    final groupUniques = <List<String>>[];
    final allDupes = <String>[];
    for (final group in groups) {
      final unique = <String>[];
      for (final tag in group) {
        final sig = signature(tag);
        if (seenSignatures.add(sig)) {
          unique.add(tag);
        } else {
          allDupes.add(tag);
        }
      }
      groupUniques.add(unique);
    }

    for (
      var g = 0;
      g < groupUniques.length && picked.length < maxCandidates;
      g++
    ) {
      final remaining = groupUniques[g];
      // одиночный пинг и первая пачка берут нулевой тег списка
      if (g == 0 && remaining.isNotEmpty) {
        take(remaining.removeAt(0));
      }

      while (remaining.isNotEmpty && picked.length < maxCandidates) {
        if (picked.length == maxCandidates - 1 && !pickedHasBypass) {
          final bypassIdx = remaining.indexWhere(hasBypass);
          if (bypassIdx >= 0) {
            take(remaining.removeAt(bypassIdx));
            break;
          }
          var tookFromLater = false;
          for (var k = g + 1; k < groupUniques.length; k++) {
            final laterIdx = groupUniques[k].indexWhere(hasBypass);
            if (laterIdx >= 0) {
              take(groupUniques[k].removeAt(laterIdx));
              tookFromLater = true;
              break;
            }
          }
          if (tookFromLater) break;
        }
        var nextIdx = remaining.indexWhere((tag) {
          final ep = outboundsByTag[tag] != null
              ? _endpointOf(outboundsByTag[tag]!)
              : null;
          return ep != null &&
              ep.address.isNotEmpty &&
              !seenAddresses.contains(ep.address);
        });
        if (nextIdx < 0) {
          nextIdx = remaining.indexWhere((tag) {
            final ep = outboundsByTag[tag] != null
                ? _endpointOf(outboundsByTag[tag]!)
                : null;
            return ep != null &&
                ep.address.isNotEmpty &&
                !seenHostPorts.contains('${ep.address}:${ep.port}');
          });
        }
        if (nextIdx < 0) nextIdx = 0;
        take(remaining.removeAt(nextIdx));
      }
    }

    for (final tag in allDupes) {
      if (picked.length >= maxCandidates) break;
      take(tag);
    }
    return picked;
  }

  static final _weightNumber = RegExp(r'\d+(\.\d+)?');

  static Map<String, double> _balancerWeights(
    Map<String, dynamic> balancer,
    List<String> tags,
  ) {
    final strategy = balancer['strategy'];
    final strategyType = strategy is Map
        ? strategy['type']?.toString().trim().toLowerCase()
        : null;
    if (strategyType != null &&
        strategyType.isNotEmpty &&
        strategyType != 'leastload') {
      return {for (final tag in tags) tag: 1.0};
    }
    final settings = strategy is Map ? strategy['settings'] : null;
    final costs = settings is Map ? settings['costs'] : null;
    if (costs is! List || costs.isEmpty) {
      return {for (final tag in tags) tag: 1.0};
    }
    double weightOf(String tag) {
      for (final raw in costs) {
        if (raw is! Map) continue;
        final find = raw['match']?.toString() ?? '';
        if (find.isEmpty) continue;
        final isRegexp = raw['regexp'] == true;
        String matched = '';
        if (!isRegexp) {
          if (tag.contains(find)) matched = find;
        } else {
          final re = MultiPingConfig.compileMihomoRegexp(find);
          if (re != null) {
            matched = re.firstMatch(tag)?.group(0) ?? '';
          }
        }
        if (matched.isEmpty) continue;
        final rawVal = raw['value'];
        final val = rawVal is num
            ? rawVal.toDouble()
            : double.tryParse(rawVal?.toString() ?? '') ?? 0.0;
        if (val > 0) return val;
        final numStr = _weightNumber.firstMatch(matched)?.group(0);
        if (numStr == null) return 1.0;
        return double.tryParse(numStr) ?? 1.0;
      }
      return 1.0;
    }

    return {for (final tag in tags) tag: weightOf(tag)};
  }

  String get address => endpoint.address;
  int get port => endpoint.port;

  // script запускает Lua и в dns, а useSystemHosts подмешивает системный hosts машины
  static Map<String, dynamic> _dnsForCore(Map<dynamic, dynamic> dns) {
    final out =
        (jsonDecode(jsonEncode(_asStringMap(dns))) as Map)
            .cast<String, dynamic>()
          ..removeWhere(
            (k, _) => CoreConfigGuard.foldGoAsciiKey(k) == 'usesystemhosts',
          );
    CoreConfigGuard.stripXrayDeniedKeys(out);
    return out;
  }

  Map<String, dynamic>? get authorDns {
    final raw = _foldedFieldValue(json, 'dns');
    if (raw is! Map) return null;
    final servers = _foldedMapValue(raw, 'servers');
    if (servers is! List || servers.isEmpty) return null;
    return {
      ..._dnsForCore(raw),
      'servers': [for (final server in servers) _overTcp(server)],
    };
  }

  // доменные резолверы автора (например 77.88.8.8 на мобильном белом списке) в пинге обязаны идти +local:
  // без +local запрос к DNS попадёт в роутер и уйдёт в ещё не поднятый прокси; geosite/geoip убираем, в пинге нет geoIndex
  List<Map<String, dynamic>> get authorPingDnsServers {
    final raw = _foldedFieldValue(json, 'dns');
    if (raw is! Map) return const [];
    final servers = _foldedMapValue(raw, 'servers');
    if (servers is! List || servers.isEmpty) return const [];
    final out = <Map<String, dynamic>>[];
    for (final server in servers) {
      if (server is! Map) continue;
      final map = _asStringMap(server);
      final rawDomains = _foldedFieldValue(map, 'domains');
      if (rawDomains is! List || rawDomains.isEmpty) continue;
      final domains = <String>[
        for (final item in rawDomains)
          if (_isPlainDnsRuleToken(item)) item.toString().trim(),
      ];
      if (domains.isEmpty) continue;
      final localAddr = _toLocalDnsAddress(
        _foldedFieldValue(map, 'address')?.toString().trim() ?? '',
        int.tryParse(_foldedFieldValue(map, 'port')?.toString() ?? ''),
      );
      if (localAddr == null) continue;
      var lostIpFilter = false;
      final cleaned = <String, dynamic>{
        'address': localAddr,
        'domains': domains,
        if (_foldedFieldValue(map, 'skipfallback') == true)
          'skipFallback': true,
      };
      for (final field in const ['expectIPs', 'expectedIPs', 'unexpectedIPs']) {
        final rawIps = map[field];
        if (rawIps is! List) continue;
        final ips = <String>[
          for (final item in rawIps)
            if (_isPlainDnsRuleToken(item)) item.toString().trim(),
        ];
        if (ips.isEmpty && rawIps.isNotEmpty) {
          lostIpFilter = true;
          break;
        }
        if (ips.isNotEmpty) cleaned[field] = ips;
      }
      if (!lostIpFilter) out.add(cleaned);
    }
    return out;
  }

  static bool _isPlainDnsRuleToken(Object? raw) {
    var lower = raw?.toString().trim().toLowerCase() ?? '';
    while (lower.startsWith('!')) {
      lower = lower.substring(1).trimLeft();
    }
    if (lower.isEmpty) return false;
    return !lower.startsWith('geosite:') &&
        !lower.startsWith('geoip:') &&
        !lower.startsWith('ext:') &&
        !lower.startsWith('ext-ip:') &&
        !lower.startsWith('ext-domain:') &&
        !lower.startsWith('ext-site:');
  }

  static String? _toLocalDnsAddress(String address, int? port) {
    if (address.isEmpty) return null;
    final lower = address.toLowerCase();
    if (lower.startsWith('tcp+local://') ||
        lower.startsWith('https+local://') ||
        lower.startsWith('h2c+local://') ||
        lower.startsWith('quic+local://')) {
      return address;
    }
    if (lower.startsWith('tcp://')) {
      return 'tcp+local://${address.substring('tcp://'.length)}';
    }
    if (lower.startsWith('https://')) {
      return 'https+local://${address.substring('https://'.length)}';
    }
    if (lower.startsWith('h2c://')) {
      return 'h2c+local://${address.substring('h2c://'.length)}';
    }
    return _publicDnsEndpoint(address, port, local: true);
  }

  // UDP-53 автора едет через его узел, а узел без UDP глотает запрос молча: по 4 с на сервер на каждое имя,
  // сайт открывался 16-25 с (стенд 20.11). тот же резолвер по TCP так не застревает
  static Object? _overTcp(Object? server) {
    final address = switch (server) {
      String s => s,
      Map<Object?, Object?> m => m['address']?.toString(),
      _ => null,
    };
    if (address == null) return server;
    final endpoint = _publicDnsEndpoint(
      address.trim(),
      server is Map ? int.tryParse(server['port']?.toString() ?? '') : null,
    );
    if (endpoint == null) return server;
    if (server is! Map) return endpoint;
    return {..._asStringMap(server), 'address': endpoint}..remove('port');
  }

  static String? _publicDnsEndpoint(
    String address,
    int? port, {
    bool local = false,
  }) {
    var host = address;
    var p = port ?? 53;
    if (address.startsWith('[')) {
      final close = address.indexOf(']');
      if (close < 0) return null;
      host = address.substring(1, close);
      final rest = address.substring(close + 1);
      if (rest.isNotEmpty) {
        if (!rest.startsWith(':')) return null;
        final parsed = int.tryParse(rest.substring(1));
        if (parsed == null) return null;
        p = parsed;
      }
    } else if (':'.allMatches(address).length == 1) {
      final colon = address.indexOf(':');
      host = address.substring(0, colon);
      final parsed = int.tryParse(address.substring(colon + 1));
      if (parsed == null) return null;
      p = parsed;
    }
    final ip = _parseIp(host);
    if (ip == null || _isLocalIp(ip)) return null;
    final scheme = local ? 'tcp+local' : 'tcp';
    return ip.length == 4 ? '$scheme://$host:$p' : '$scheme://[$host]:$p';
  }

  static List<int>? _parseIp(String host) {
    try {
      return host.contains(':')
          ? Uri.parseIPv6Address(host)
          : Uri.parseIPv4Address(host);
    } on FormatException {
      return null;
    }
  }

  // локальный DNS (роутер, сеть оператора) через узел не ходит, его не трогаем
  static bool _isLocalIp(List<int> ip) {
    if (ip.length == 4) {
      final a = ip[0], b = ip[1];
      return a == 10 ||
          a == 127 ||
          a == 0 ||
          (a == 172 && b >= 16 && b < 32) ||
          (a == 192 && b == 168) ||
          (a == 169 && b == 254) ||
          (a == 100 && b >= 64 && b < 128);
    }
    final loopback = ip.take(15).every((b) => b == 0) && ip[15] == 1;
    return loopback ||
        (ip[0] & 0xfe) == 0xfc ||
        (ip[0] == 0xfe && (ip[1] & 0xc0) == 0x80);
  }

  static Map<String, dynamic>? mergeDns(
    Map<String, dynamic>? author,
    Map<String, dynamic>? fallback,
  ) {
    if (author == null) return fallback;
    if (fallback == null) return author;

    final authorServers = (author['servers'] as List?) ?? const [];
    final seen = <String>{
      for (final server in authorServers) _dnsServerAddress(server),
    }..remove('');

    final tail = <Object?>[];
    for (final server in (fallback['servers'] as List?) ?? const []) {
      if (server is Map && server['domains'] != null) continue;
      final address = _dnsServerAddress(server);
      if (address.isEmpty || !seen.add(address)) continue;
      tail.add(server);
    }

    final fallbackHosts = fallback['hosts'];
    final authorHosts = author['hosts'];
    Map<String, dynamic>? mergedHosts;
    if (fallbackHosts is Map && fallbackHosts.isNotEmpty) {
      final existingLower = <String>{
        if (authorHosts is Map)
          for (final k in authorHosts.keys) k.toString().toLowerCase(),
      };
      final added = <String, dynamic>{
        for (final entry in fallbackHosts.entries)
          if (!existingLower.contains(entry.key.toString().toLowerCase()))
            entry.key.toString(): entry.value,
      };
      if (added.isNotEmpty) {
        mergedHosts = <String, dynamic>{
          ...added,
          if (authorHosts is Map)
            for (final entry in authorHosts.entries)
              entry.key.toString(): entry.value,
        };
      }
    }

    if (tail.isEmpty && mergedHosts == null) return author;
    return <String, dynamic>{
      ...author,
      'hosts': ?mergedHosts,
      if (tail.isNotEmpty) 'servers': [...authorServers, ...tail],
    };
  }

  static String _dnsServerAddress(Object? server) {
    if (server is String) return server.trim();
    if (server is Map) return server['address']?.toString().trim() ?? '';
    return '';
  }

  Map<String, dynamic> buildSessionConfig({
    required List<Map<String, dynamic>> inbounds,
    required String logLevel,
    Map<String, dynamic>? dns,
    bool ownDns = false,
    List<Map<String, dynamic>> prependRules = const [],
    List<Map<String, dynamic>> appendRules = const [],
    String? routingDomainStrategy,
    GeoAssetIndex? geoIndex,
    String? domainStrategy,
    Set<String>? domainStrategyHosts,
  }) {
    final out = <String, dynamic>{};
    for (final entry in _deepCopy(json).entries) {
      final lower = CoreConfigGuard.foldGoAsciiKey(entry.key);
      if (!_providerKeys.contains(lower) &&
          lower != 'log' &&
          lower != 'inbounds') {
        continue;
      }
      final canonical = switch (lower) {
        'burstobservatory' => 'burstObservatory',
        'fakedns' => entry.key == 'fakeDns' ? 'fakeDns' : 'fakedns',
        _ => lower,
      };
      out[canonical] = entry.value;
    }
    // по путям из журнала автора ядро писало бы в любой файл, на Windows в TUN от администратора
    out['log'] = {'loglevel': logLevel};
    out['inbounds'] = [
      for (final inbound in inbounds)
        (jsonDecode(jsonEncode(inbound)) as Map).cast<String, dynamic>(),
    ];
    if (out['routing'] is Map) {
      out['routing'] = _routingForCore(out['routing'] as Map);
    }
    if (out['outbounds'] is List) {
      final cleaned = <Object?>[
        for (final outbound in out['outbounds'] as List)
          outbound is Map
              ? (() {
                  final o = _withoutReverse(_asStringMap(outbound));
                  if (domainStrategy != null) {
                    _ensureOutboundDomainStrategy(
                      o,
                      domainStrategy,
                      allowedHosts: domainStrategyHosts,
                    );
                  }
                  return o;
                })()
              : outbound,
      ];
      _ensurePrimaryTag(cleaned);
      out['outbounds'] = cleaned;
    }

    if (ownDns) {
      out
        ..remove('fakedns')
        ..remove('fakeDns');
    }
    final mergedDns = ownDns ? dns : mergeDns(authorDns, dns);
    if (mergedDns != null) {
      out['dns'] = _dnsForCore(mergedDns);
    } else if (out['dns'] is Map) {
      out['dns'] = _dnsForCore(out['dns'] as Map);
    }

    if (prependRules.isNotEmpty ||
        appendRules.isNotEmpty ||
        (routingDomainStrategy != null && routingDomainStrategy.isNotEmpty)) {
      final routing = Map<String, dynamic>.from(
        (out['routing'] as Map?)?.cast<String, dynamic>() ?? const {},
      );
      if (routingDomainStrategy != null && routingDomainStrategy.isNotEmpty) {
        _removeOtherFoldedKeys(routing, 'domainStrategy');
        routing['domainStrategy'] = routingDomainStrategy;
      }
      if (prependRules.isNotEmpty || appendRules.isNotEmpty) {
        final reservedRuleTags = <String>{
          for (final r in [...prependRules, ...appendRules])
            if (_foldedFieldValue(r, 'ruletag') case final Object v
                when v.toString().isNotEmpty)
              v.toString(),
        };
        final usedRuleTags = <String>{...reservedRuleTags};
        Map<String, dynamic> renameCollidingRuleTag(Map<String, dynamic> r) {
          final rawTag = _foldedFieldValue(r, 'ruletag')?.toString() ?? '';
          if (rawTag.isEmpty) return r;
          if (!reservedRuleTags.contains(rawTag) && usedRuleTags.add(rawTag)) {
            return r;
          }
          var candidate = 'author-$rawTag';
          var n = 2;
          while (usedRuleTags.contains(candidate)) {
            candidate = 'author-$rawTag-$n';
            n++;
          }
          usedRuleTags.add(candidate);
          final next = Map<String, dynamic>.of(r);
          _removeFoldedKeys(next, 'ruletag');
          next['ruleTag'] = candidate;
          return next;
        }
        final authorRules = <Map<String, dynamic>>[
          for (final r in _rulesOf(routing) ?? const <Map<String, dynamic>>[])
            renameCollidingRuleTag(r),
        ];
        _removeOtherFoldedKeys(routing, 'rules');
        routing['rules'] = <Map<String, dynamic>>[
          ...prependRules,
          ...authorRules,
          ...appendRules,
        ];
      }
      out['routing'] = routing;
    }

    CoreConfigGuard.stripXrayDeniedKeys(out);
    if (geoIndex != null && !geoIndex.isEmpty) {
      stripUnknownGeoFromConfig(out, geoIndex);
    }
    stripRemovedTlsFields(out);
    migrateDeprecatedXrayFields(out);
    return out;
  }

  Map<String, dynamic> buildPingConfig({
    required List<Map<String, dynamic>> inbounds,
    required List<Map<String, dynamic>> rules,
    Map<String, dynamic>? dns,
    String domainStrategy = 'UseIPv4',
  }) {
    final outbounds = [
      for (final o in _outboundsOf(json))
        (() {
          final cleaned = _withoutReverse(o);
          _ensureOutboundDomainStrategy(cleaned, domainStrategy);
          return cleaned;
        })(),
    ];
    // без tag на главном выходе правило на primaryOutboundTag не найдёт аутбаунд ни в одиночном замере, ни в пачке
    _ensurePrimaryTag(outbounds);
    final out = <String, dynamic>{
      'log': {'loglevel': 'none'},
      'dns':
          dns ??
          {
            'servers': [
              'https+local://1.1.1.1/dns-query',
              'https+local://8.8.8.8/dns-query',
            ],
            'queryStrategy': 'UseIPv4',
          },
      'inbounds': [
        for (final inbound in inbounds)
          (jsonDecode(jsonEncode(inbound)) as Map).cast<String, dynamic>(),
      ],
      'outbounds': outbounds,
      'routing': {'domainStrategy': 'AsIs', 'rules': rules},
    };
    CoreConfigGuard.stripXrayDeniedKeys(out);
    stripRemovedTlsFields(out);
    migrateDeprecatedXrayFields(out);
    return out;
  }

  Set<String> get proxyOutboundTags {
    final outbounds = [
      for (final o in _outboundsOf(json)) Map<String, dynamic>.of(o),
    ];
    _ensurePrimaryTag(outbounds);
    return _proxyTags(outbounds);
  }

  bool get hasBalancerOrMultipleExits {
    final tags = proxyOutboundTags;
    if (tags.length > 1) return true;
    final routing = _foldedFieldValue(json, 'routing');
    if (routing is Map) {
      final balancers = _foldedMapValue(routing, 'balancers');
      if (balancers is List) {
        for (final raw in balancers) {
          if (raw is! Map) continue;
          final selectors = _rawSelectorList(_foldedMapValue(raw, 'selector'));
          if (tags.any((t) => selectors.any(t.startsWith))) return true;
        }
      }
    }
    return false;
  }

  List<XrayBalancerInfo> inspectBalancers() {
    final outbounds = [
      for (final o in _outboundsOf(json)) Map<String, dynamic>.of(o),
    ];
    _ensurePrimaryTag(outbounds);
    final outboundsByTag = _outboundsByTag(outbounds);
    final proxyTags = _proxyTags(outbounds).toList();

    final result = <XrayBalancerInfo>[];
    final claimed = <String>{};
    final routing = json['routing'];
    final routingMap = routing is Map ? _asStringMap(routing) : null;
    final rawBalancers = routingMap?['balancers'];

    bool fallsBackToDirect(Map<String, dynamic> balancer) {
      if (routingMap == null) return false;
      final balancersList = rawBalancers is List
          ? rawBalancers
          : const <Object?>[];
      final visitedBal = <String>{};
      final visitedLoop = <String>{};
      var outbound = balancer['fallbackTag'];
      var nextBal = '';
      for (var step = 0; step < 32; step++) {
        if (outbound is String && outbound.isNotEmpty) {
          final node = outboundsByTag[outbound];
          final proto = node?['protocol']?.toString().toLowerCase() ?? '';
          if (proto == 'freedom' || proto == 'direct') return true;
          if (proto == 'loopback' && visitedLoop.add(outbound)) {
            final settings = node?['settings'];
            final inbound = settings is Map
                ? settings['inboundTag']?.toString() ?? ''
                : '';
            if (inbound.isEmpty) return false;
            final rule = _loopbackRule(routingMap, inbound);
            if (rule == null) return false;
            outbound = rule['outboundTag'];
            nextBal = (outbound == null || outbound == '')
                ? rule['balancerTag']?.toString().trim() ?? ''
                : '';
            continue;
          }
          return false;
        }
        if (nextBal.isEmpty || !visitedBal.add(nextBal)) return false;
        final next = balancersList
            .whereType<Map<Object?, Object?>>()
            .map(_asStringMap)
            .where((b) => b['tag']?.toString().trim() == nextBal)
            .firstOrNull;
        if (next == null) return false;
        outbound = next['fallbackTag'];
        nextBal = '';
      }
      return false;
    }

    if (rawBalancers is List) {
      for (final raw in rawBalancers) {
        if (raw is! Map) continue;
        final balancer = _asStringMap(raw);
        final tag = balancer['tag']?.toString().trim() ?? '';
        final selectors = _rawSelectorList(balancer['selector']);
        final matched = [
          for (final t in proxyTags)
            if (selectors.any(t.startsWith)) t,
        ];
        if (matched.isEmpty) continue;
        if (matched.length > 1) {
          final weights = _balancerWeights(balancer, matched);
          final indexed = matched.indexed.toList()
            ..sort((a, b) {
              final byWeight = weights[a.$2]!.compareTo(weights[b.$2]!);
              return byWeight != 0 ? byWeight : a.$1.compareTo(b.$1);
            });
          matched
            ..clear()
            ..addAll(indexed.map((e) => e.$2));
        }
        claimed.addAll(matched);
        final strategy = balancer['strategy'];
        final strategyType = strategy is Map
            ? strategy['type']?.toString().trim() ?? ''
            : '';
        final rawFallback = balancer['fallbackTag']?.toString().trim() ?? '';
        result.add(
          XrayBalancerInfo(
            tag: tag.isEmpty ? 'balancer' : tag,
            strategy: strategyType.isEmpty ? 'random' : strategyType,
            fallbackTag: rawFallback.isEmpty ? null : rawFallback,
            fallbackIsDirect: fallsBackToDirect(balancer),
            routes: [
              for (final t in matched) _routeInfoOf(t, outboundsByTag[t]!),
            ],
          ),
        );
      }
    }

    final unclaimed = [
      for (final t in proxyTags)
        if (!claimed.contains(t)) t,
    ];
    if (unclaimed.isNotEmpty) {
      result.add(
        XrayBalancerInfo(
          tag: '',
          strategy: '',
          isSynthetic: true,
          routes: [
            for (final t in unclaimed) _routeInfoOf(t, outboundsByTag[t]!),
          ],
        ),
      );
    }
    return result;
  }

  static XrayRouteInfo _routeInfoOf(String tag, Map<String, dynamic> outbound) {
    final protocol = outbound['protocol']?.toString().trim() ?? '';
    final stream = outbound['streamSettings'];
    final streamMap = stream is Map ? _asStringMap(stream) : null;
    final networkRaw = streamMap?['network']?.toString().trim() ?? '';
    final network = networkRaw.isEmpty ? 'tcp' : networkRaw;
    final security = streamMap?['security']?.toString().trim() ?? '';

    final mux = outbound['mux'];
    final settings = outbound['settings'];
    final multiplex = settings is Map ? settings['multiplex'] : null;
    var hasMux = mux is Map && mux['enabled'] == true;
    if (multiplex is Map) {
      bool positive(Object? v) => v is num && v > 0;
      hasMux =
          positive(multiplex['maxInnerConns']) ||
          positive(multiplex['xudpMaxInnerConns']);
    }

    var hasVision = false;
    if (settings is Map) {
      if ((settings['flow']?.toString().toLowerCase() ?? '').contains(
        'vision',
      )) {
        hasVision = true;
      }
      final vnext = settings['vnext'];
      if (vnext is List) {
        for (final entry in vnext) {
          if (entry is! Map) continue;
          final users = entry['users'];
          if (users is! List) continue;
          for (final user in users) {
            if (user is! Map) continue;
            final flow = user['flow']?.toString().toLowerCase() ?? '';
            if (flow.contains('vision')) {
              hasVision = true;
              break;
            }
          }
          if (hasVision) break;
        }
      }
    }

    final mask = streamMap?['finalmask'];
    final dialers = _dialerProxiesOf(outbound);
    final hasFragment =
        (mask is Map && mask.isNotEmpty) ||
        (mask is List && mask.isNotEmpty) ||
        dialers.any((d) => d.toLowerCase().contains('fragment'));

    return XrayRouteInfo(
      tag: tag,
      protocol: protocol,
      network: network,
      security: security,
      hasMux: hasMux,
      hasVision: hasVision,
      hasFragment: hasFragment,
      dialerProxies: dialers,
    );
  }

  CustomXrayConfig withPinnedExit(String exitTag, {bool addCatchAll = true}) {
    final target = exitTag.trim();
    if (target.isEmpty || !proxyOutboundTags.contains(target)) return this;
    final copy = _deepCopy(json)
      ..removeWhere((k, _) {
        final lower = CoreConfigGuard.foldGoAsciiKey(k);
        return lower == 'observatory' || lower == 'burstobservatory';
      });
    final local = _localTags(_outboundsOf(copy));
    final outboundsByTag = _outboundsByTag(_outboundsOf(copy));

    final routingKey = CoreConfigGuard.foldedKeyOf(copy, 'routing');
    final routing = routingKey != null && copy[routingKey] is Map
        ? Map<String, dynamic>.from(copy[routingKey] as Map)
        : <String, dynamic>{};
    routing.removeWhere(
      (k, _) => CoreConfigGuard.foldGoAsciiKey(k) == 'balancers',
    );
    final rulesKey = CoreConfigGuard.foldedKeyOf(routing, 'rules');
    final rawRules = rulesKey != null ? routing[rulesKey] : null;
    final nextRules = <Map<String, dynamic>>[];
    var hasCatchAll = false;
    if (rawRules is List) {
      for (final raw in rawRules) {
        if (raw is! Map) continue;
        final rule = _asStringMap(raw);
        // в infra/conf/router.go:169-177 outboundTag сильнее balancerTag
        final outVal =
            _foldedFieldValue(rule, 'outboundtag')?.toString().trim() ?? '';
        final balVal =
            _foldedFieldValue(rule, 'balancertag')?.toString().trim() ?? '';
        if (outVal.isEmpty && balVal.isNotEmpty) {
          _removeFoldedKeys(rule, 'balancertag');
          _removeFoldedKeys(rule, 'outboundtag');
          rule['outboundTag'] = target;
          if (_isDefaultExitRule(rule)) hasCatchAll = true;
        } else if (_isCatchAll(rule)) {
          if (outVal.isNotEmpty) {
            final loopbackTarget = _resolveLoopbackExit(
              routing,
              outboundsByTag,
              outVal,
            );
            final isLocal = loopbackTarget != null
                ? loopbackTarget.isLocal
                : local.contains(outVal);
            if (!isLocal) {
              _removeFoldedKeys(rule, 'outboundtag');
              _removeFoldedKeys(rule, 'balancertag');
              rule['outboundTag'] = target;
            }
          }
          if (_isDefaultExitRule(rule)) hasCatchAll = true;
        }
        nextRules.add(rule);
      }
    }
    _pinLoopbackDefaults(nextRules, outboundsByTag, local, target);
    if (!hasCatchAll && addCatchAll) {
      nextRules.add({
        'type': 'field',
        'network': 'tcp,udp',
        'outboundTag': target,
      });
    }
    _removeOtherFoldedKeys(routing, 'rules');
    routing['rules'] = nextRules;
    _removeOtherFoldedKeys(copy, 'routing');
    copy['routing'] = routing;
    return CustomXrayConfig._(copy);
  }

  // общее правило в loopback с частными правилами внутри не заменить целиком,
  // закрепляем только остаток трафика, который дошёл бы до общего правила его входа
  static void _pinLoopbackDefaults(
    List<Map<String, dynamic>> rules,
    Map<String, Map<String, dynamic>> outboundsByTag,
    Set<String> local,
    String target,
  ) {
    String? inboundOf(String tag) {
      final node = outboundsByTag[tag];
      if (node == null ||
          _foldedFieldValue(node, 'protocol')?.toString().toLowerCase() !=
              'loopback') {
        return null;
      }
      final settings = _foldedFieldValue(node, 'settings');
      if (settings is! Map) return null;
      final inbound =
          _foldedMapValue(settings, 'inboundtag')?.toString().trim() ?? '';
      return inbound.isEmpty ? null : inbound;
    }

    String outOf(Map<String, dynamic> rule) =>
        _foldedFieldValue(rule, 'outboundtag')?.toString().trim() ?? '';

    final visited = <String>{};
    final pending = [
      for (final rule in rules)
        if (_isCatchAll(rule)) ?inboundOf(outOf(rule)),
    ];
    while (pending.isNotEmpty) {
      final inbound = pending.removeLast();
      if (!visited.add(inbound)) continue;
      for (var i = 0; i < rules.length; i++) {
        final tags = _stringList(_foldedFieldValue(rules[i], 'inboundtag'));
        if (!tags.contains(inbound)) continue;
        final rest = Map<String, dynamic>.of(rules[i]);
        _removeFoldedKeys(rest, 'inboundtag');
        if (!_isCatchAll(rest)) continue;
        final out = outOf(rest);
        final next = inboundOf(out);
        if (next != null) {
          pending.add(next);
        } else if (out.isNotEmpty && out != target && !local.contains(out)) {
          // тот же вход может делить правило с чужим loopback, поэтому ставим своё выше
          for (final key in const ['ruletag', 'outboundtag', 'balancertag']) {
            _removeFoldedKeys(rest, key);
          }
          rules.insert(i, {
            ...rest,
            'inboundTag': [inbound],
            'outboundTag': target,
          });
          i++;
        }
      }
    }
  }

  // Не учитывать правила провайдера: уходят его сайты напрямую и в блок и его catch-all. Правила к его узлам
  // и технические (протокол, порт, вход) остаются, без них ломаются конфиги на несколько узлов
  CustomXrayConfig withoutProviderRules() {
    final routing = _foldedFieldValue(json, 'routing');
    if (routing is! Map) return this;
    final routingMap = _asStringMap(routing);
    final rawRules = _foldedFieldValue(routingMap, 'rules');
    if (rawRules is! List) return this;
    final rules = [
      for (final item in rawRules)
        if (item is Map) _asStringMap(item),
    ];
    final outbounds = _outboundsOf(json);
    final outboundsByTag = _outboundsByTag(outbounds);
    final local = <String>{
      for (final outbound in outbounds)
        if (const {
              'freedom',
              'blackhole',
              'direct',
              'block',
            }.contains(_protocolOf(outbound)) &&
            !hasDialerProxy(outbound))
          _tagOf(outbound),
    }..remove('');
    for (final entry in outboundsByTag.entries) {
      final resolved = _resolveLoopbackExit(
        routingMap,
        outboundsByTag,
        entry.key,
      );
      if (resolved != null && resolved.isLocal) local.add(entry.key);
    }
    final nextRouting = Map<String, dynamic>.of(routingMap);
    _removeOtherFoldedKeys(nextRouting, 'rules');
    nextRouting['rules'] = [
      for (final rule in rules)
        if (!_isProviderSiteRule(rule, local) && !_isCatchAll(rule)) rule,
    ];
    final nextJson = Map<String, dynamic>.of(json);
    _removeOtherFoldedKeys(nextJson, 'routing');
    nextJson['routing'] = nextRouting;
    return CustomXrayConfig._(nextJson);
  }

  // куда вело его правило на всё остальное, если не напрямую и не в блок. null, если на главный выход
  Map<String, String>? get providerExit {
    final routing = _foldedFieldValue(json, 'routing');
    if (routing is! Map) return null;
    final routingMap = _asStringMap(routing);
    final catchAll = _rulesOf(routingMap)?.where(_isDefaultExitRule).firstOrNull;
    if (catchAll == null) return null;
    final outbounds = _outboundsOf(json);
    final outboundsByTag = _outboundsByTag(outbounds);
    final local = _localTags(outbounds);
    final outbound =
        _foldedFieldValue(catchAll, 'outboundtag')?.toString().trim() ?? '';
    if (outbound.isNotEmpty) {
      final loopback = _resolveLoopbackExit(
        routingMap,
        outboundsByTag,
        outbound,
      );
      if (loopback != null) {
        if (loopback.isLocal ||
            loopback.exit?['outboundTag'] == primaryOutboundTag) {
          return null;
        }
        return loopback.exit;
      }
      if (outbound == primaryOutboundTag || local.contains(outbound)) {
        return null;
      }
      return {'outboundTag': outbound};
    }
    final balancer =
        _foldedFieldValue(catchAll, 'balancertag')?.toString().trim() ?? '';
    if (balancer.isNotEmpty) return {'balancerTag': balancer};
    return null;
  }

  bool get hasLocalCatchAll {
    final routing = _foldedFieldValue(json, 'routing');
    if (routing is! Map) return false;
    final routingMap = _asStringMap(routing);
    final catchAll = _rulesOf(routingMap)?.where(_isDefaultExitRule).firstOrNull;
    if (catchAll == null) return false;
    final outbound =
        _foldedFieldValue(catchAll, 'outboundtag')?.toString().trim() ?? '';
    if (outbound.isEmpty) return false;
    final outbounds = _outboundsOf(json);
    final outboundsByTag = _outboundsByTag(outbounds);
    final loopback = _resolveLoopbackExit(routingMap, outboundsByTag, outbound);
    if (loopback != null) return loopback.isLocal;
    final target = outboundsByTag[outbound] ?? const {};
    final proto = _protocolOf(target);
    return const {'freedom', 'blackhole', 'direct', 'block'}.contains(proto) &&
        !hasDialerProxy(target);
  }

  bool get hasProviderDns => authorDns != null;

  bool get hasProviderRules {
    final routing = _foldedFieldValue(json, 'routing');
    if (routing is! Map) return false;
    final routingMap = _asStringMap(routing);
    final beforeRaw = _foldedFieldValue(routingMap, 'rules');
    if (beforeRaw is! List) return false;
    final before = beforeRaw.whereType<Map<dynamic, dynamic>>().length;
    final cleanedRouting = withoutProviderRules().json['routing'];
    final after = cleanedRouting is Map
        ? _rulesOf(_asStringMap(cleanedRouting))?.length ?? 0
        : 0;
    return after < before;
  }

  static bool _hasRuleEntries(Object? raw) =>
      (raw is List &&
          raw.any((e) => e != null && e.toString().trim().isNotEmpty)) ||
      (raw is String && raw.trim().isNotEmpty);

  static String? _foldedMapKey(Map<dynamic, dynamic> map, String lowerKey) {
    String? found;
    for (final key in map.keys) {
      if (CoreConfigGuard.foldGoAsciiKey(key.toString()) == lowerKey) {
        found = key.toString();
      }
    }
    return found;
  }

  static Object? _foldedMapValue(Map<dynamic, dynamic> map, String lowerKey) {
    Object? found;
    var matched = false;
    for (final entry in map.entries) {
      if (CoreConfigGuard.foldGoAsciiKey(entry.key.toString()) == lowerKey) {
        found = entry.value;
        matched = true;
      }
    }
    return matched ? found : null;
  }

  static void _removeFoldedKeys(Map<String, dynamic> map, String lowerKey) {
    map.removeWhere((k, _) => CoreConfigGuard.foldGoAsciiKey(k) == lowerKey);
  }

  static void _removeOtherFoldedKeys(
    Map<String, dynamic> map,
    String canonical,
  ) {
    final lower = CoreConfigGuard.foldGoAsciiKey(canonical);
    map.removeWhere(
      (k, _) => k != canonical && CoreConfigGuard.foldGoAsciiKey(k) == lower,
    );
  }

  static ({bool isLocal, Map<String, String>? exit})? _resolveLoopbackExit(
    Map<String, dynamic> routing,
    Map<String, Map<String, dynamic>> outboundsByTag,
    String startTag,
  ) {
    final visited = <String>{};
    var tag = startTag;
    var sawLoopback = false;
    for (var step = 0; step < 32; step++) {
      final node = outboundsByTag[tag];
      if (node == null) return null;
      final proto = _protocolOf(node);
      if (proto != 'loopback') {
        if (!sawLoopback) return null;
        return (
          isLocal:
              const {'freedom', 'blackhole', 'direct', 'block'}
                  .contains(proto) &&
              !hasDialerProxy(node),
          exit: {'outboundTag': tag},
        );
      }
      if (!visited.add(tag)) return null;
      sawLoopback = true;
      final settings = _foldedFieldValue(node, 'settings');
      if (settings is! Map) return null;
      final inbound =
          _foldedMapValue(settings, 'inboundtag')?.toString().trim() ?? '';
      if (inbound.isEmpty) return null;
      final rule = _loopbackRule(routing, inbound);
      if (rule == null) return null;
      final nextOut =
          _foldedFieldValue(rule, 'outboundtag')?.toString().trim() ?? '';
      if (nextOut.isNotEmpty) {
        tag = nextOut;
        continue;
      }
      final nextBal =
          _foldedFieldValue(rule, 'balancertag')?.toString().trim() ?? '';
      if (nextBal.isNotEmpty) {
        return (isLocal: false, exit: {'balancerTag': nextBal});
      }
      return null;
    }
    return null;
  }

  static bool hasDialerProxy(Map<String, dynamic> outbound) {
    final stream = _foldedFieldValue(outbound, 'streamsettings');
    if (stream is! Map) return false;
    final sockopt = _foldedMapValue(stream, 'sockopt');
    if (sockopt is! Map) return false;
    final dialer = _foldedMapValue(sockopt, 'dialerproxy');
    return dialer is String && dialer.trim().isNotEmpty;
  }

  static Object? _foldedFieldValue(Map<String, dynamic> map, String lowerKey) {
    final key = CoreConfigGuard.foldedKeyOf(map, lowerKey);
    return key != null ? map[key] : null;
  }

  static bool _isProviderSiteRule(
    Map<String, dynamic> rule,
    Set<String> local,
  ) {
    final outTag = _foldedFieldValue(rule, 'outboundtag')?.toString().trim() ?? '';
    if (!local.contains(outTag)) return false;
    final folded = <String, Object?>{};
    for (final entry in rule.entries) {
      folded[CoreConfigGuard.foldGoAsciiKey(entry.key)] = entry.value;
    }
    return _hasRuleEntries(folded['domain']) ||
        _hasRuleEntries(folded['domains']) ||
        _hasRuleEntries(folded['ip']);
  }

  // порт 0-65535 и ip 0.0.0.0/0, ::/0 тоже catch-all (шаблон панели 16.11.2026);
  // правило только на ::/0 или udp не ловит IPv4 TCP и не перебивает выход ниже
  static bool _isCatchAll(Map<String, dynamic> rule) =>
      _matchesCatchAll(rule, ipv6OnlyCounts: true, singleNetworkCounts: true);

  static bool _isDefaultExitRule(Map<String, dynamic> rule) =>
      _matchesCatchAll(rule, ipv6OnlyCounts: false, singleNetworkCounts: false);

  static bool _coversAllIpv4(Iterable<String> ips) {
    final set = ips.toSet();
    return set.contains('0.0.0.0/0') ||
        (set.contains('0.0.0.0/1') && set.contains('128.0.0.0/1'));
  }

  static bool _coversAllIpv6(Iterable<String> ips) {
    final set = ips.toSet();
    return set.contains('::/0') ||
        set.contains('::0/0') ||
        (set.contains('::/1') && set.contains('8000::/1'));
  }

  static bool _coversAllPorts(Object rawPort) {
    final text = rawPort.toString().replaceAll(RegExp(r'\s+'), '');
    if (text == '0-65535' || text == '1-65535') return true;
    final ranges = <(int, int)>[];
    for (final part in text.split(',')) {
      if (part.isEmpty) continue;
      final dash = part.indexOf('-');
      final int? start;
      final int? end;
      if (dash < 0) {
        start = int.tryParse(part);
        end = start;
      } else {
        start = int.tryParse(part.substring(0, dash));
        end = int.tryParse(part.substring(dash + 1));
      }
      if (start == null || end == null || start > end) return false;
      ranges.add((start, end));
    }
    if (ranges.isEmpty) return false;
    ranges.sort((a, b) => a.$1.compareTo(b.$1));
    var coveredEnd = -1;
    for (final r in ranges) {
      if (coveredEnd < 0) {
        if (r.$1 > 1) return false;
        coveredEnd = r.$2;
      } else if (r.$1 <= coveredEnd + 1) {
        if (r.$2 > coveredEnd) coveredEnd = r.$2;
      } else {
        return false;
      }
    }
    return coveredEnd >= 65535;
  }

  static bool _matchesCatchAll(
    Map<String, dynamic> rule, {
    required bool ipv6OnlyCounts,
    required bool singleNetworkCounts,
  }) {
    // при дубликатах ключей в разном регистре берём последнее значение, как encoding/json
    final foldedFields = <String, Object?>{};
    for (final entry in rule.entries) {
      foldedFields[CoreConfigGuard.foldGoAsciiKey(entry.key)] = entry.value;
    }
    Object? rawNetwork;
    Object? rawPort;
    Object? rawIp;
    for (final entry in foldedFields.entries) {
      final folded = entry.key;
      if (!_ruleConditionFields.contains(folded)) continue;
      final val = entry.value;
      if (val == null) continue;
      if (val is List && val.isEmpty) continue;
      if (val is Map && val.isEmpty) continue;
      if (val is String && val.trim().isEmpty) continue;
      if (folded == 'network') {
        rawNetwork = val;
        continue;
      }
      if (folded == 'port') {
        rawPort = val;
        continue;
      }
      if (folded == 'ip') {
        rawIp = val;
        continue;
      }
      return false;
    }
    if (rawNetwork != null && !singleNetworkCounts) {
      final nets = {for (final n in _stringList(rawNetwork)) n.toLowerCase()};
      if (nets.isNotEmpty && !nets.contains('tcp')) return false;
    }
    if (rawPort != null && !_coversAllPorts(rawPort)) return false;
    if (rawIp != null) {
      final ips = _stringList(rawIp);
      if (ips.isNotEmpty) {
        if (ipv6OnlyCounts) {
          if (!_coversAllIpv4(ips) && !_coversAllIpv6(ips)) return false;
        } else if (!_coversAllIpv4(ips)) {
          return false;
        }
      }
    }
    return true;
  }

  static List<String> _rawSelectorList(Object? raw) {
    if (raw is List) {
      return [
        for (final item in raw)
          if (item != null) item.toString(),
      ];
    }
    if (raw is String) return raw.split(',');
    return const [];
  }

  static List<String> _stringList(Object? raw) {
    if (raw is List) {
      return [
        for (final item in raw)
          if (item != null && item.toString().trim().isNotEmpty)
            item.toString().trim(),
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

  // перевод устаревших полей правит карты на месте: без копии второй сбор того же конфига терял поля
  static Map<String, dynamic> _deepCopy(Map<String, dynamic> map) =>
      jsonDecode(jsonEncode(map)) as Map<String, dynamic>;

  static Map<String, dynamic> _asStringMap(Map<dynamic, dynamic> raw) =>
      <String, dynamic>{for (final e in raw.entries) e.key.toString(): e.value};

  static List<Map<String, dynamic>> _outboundsOf(Map<String, dynamic> map) {
    final raw = _foldedFieldValue(map, _requiredKey);
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map) _asStringMap(item),
    ];
  }

  static String _tagOf(Map<String, dynamic> outbound) =>
      _foldedFieldValue(outbound, 'tag')?.toString().trim() ?? '';

  static String _protocolOf(Map<String, dynamic> outbound) =>
      _foldedFieldValue(outbound, 'protocol')?.toString().toLowerCase() ?? '';

  static Map<String, Map<String, dynamic>> _outboundsByTag(
    List<Map<String, dynamic>> outbounds,
  ) => {
    for (final o in outbounds)
      if (_tagOf(o).isNotEmpty) _tagOf(o): o,
  };

  static Set<String> _proxyTags(List<Map<String, dynamic>> outbounds) => {
    for (final o in outbounds)
      if (!_localOutboundProtocols.contains(_protocolOf(o))) _tagOf(o),
  }..remove('');

  static Set<String> _localTags(List<Map<String, dynamic>> outbounds) => {
    for (final o in outbounds)
      if (_localOutboundProtocols.contains(_protocolOf(o))) _tagOf(o),
  }..remove('');

  static List<Map<String, dynamic>>? _rulesOf(Map<String, dynamic> routing) {
    final raw = _foldedFieldValue(routing, 'rules');
    if (raw is! List) return null;
    return [
      for (final item in raw)
        if (item is Map) _asStringMap(item),
    ];
  }

  static ({String address, int port})? _endpointOf(
    Map<String, dynamic> outbound,
  ) => _allEndpointsOf(outbound).firstOrNull;

  static Iterable<({String address, int port})> _allEndpointsOf(
    Map<String, dynamic> outbound,
  ) sync* {
    final settings = outbound['settings'];
    if (settings is Map) {
      final s = _asStringMap(settings);

      for (final key in const ['vnext', 'servers']) {
        final list = s[key];
        if (list is! List) continue;
        for (final item in list) {
          if (item is! Map) continue;
          final entry = _endpointFields(_asStringMap(item));
          if (entry != null) yield entry;
        }
      }

      final flat = _endpointFields(s);
      if (flat != null) yield flat;

      final peers = s['peers'];
      if (peers is List) {
        for (final peer in peers) {
          if (peer is! Map) continue;
          final endpoint = _asStringMap(peer)['endpoint']?.toString() ?? '';
          final split = _splitHostPort(endpoint);
          if (split != null) yield split;
        }
      }
    }

    final stream = outbound['streamSettings'];
    if (stream is Map) {
      final st = _asStringMap(stream);
      final sock = _endpointFields(st);
      if (sock != null) yield sock;
      for (final key in const ['xhttpSettings', 'splithttpSettings']) {
        final cfg = st[key];
        if (cfg is! Map) continue;
        final cfgMap = _asStringMap(cfg);
        final dl = cfgMap['downloadSettings'];
        if (dl is Map) {
          final ep = _endpointFields(_asStringMap(dl));
          if (ep != null) yield ep;
        }
        final extra = cfgMap['extra'];
        if (extra is Map) {
          final dlExtra = _asStringMap(extra)['downloadSettings'];
          if (dlExtra is Map) {
            final ep = _endpointFields(_asStringMap(dlExtra));
            if (ep != null) yield ep;
          }
        }
      }
    }
  }

  static ({String address, int port})? _endpointFields(
    Map<String, dynamic> map,
  ) {
    final address = (map['address'] ?? map['host'] ?? '').toString().trim();
    if (address.isEmpty) return null;
    final port = int.tryParse(map['port']?.toString() ?? '') ?? 0;
    return (address: address, port: port);
  }

  static ({String address, int port})? _splitHostPort(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return null;
    final colon = value.lastIndexOf(':');
    if (colon <= 0) return null;
    final host = value.substring(0, colon).replaceAll(RegExp(r'^\[|\]$'), '');
    final port = int.tryParse(value.substring(colon + 1)) ?? 0;
    if (host.isEmpty) return null;
    return (address: host, port: port);
  }
}

({List<String> tokens, int removedRules}) previewUnknownGeo(
  Map<String, dynamic> config,
  GeoAssetIndex index,
) {
  if (index.isEmpty) return (tokens: const <String>[], removedRules: 0);
  final copy = jsonDecode(jsonEncode(config)) as Map<String, dynamic>;
  final before = _routingRuleCount(copy);
  final tokens = stripUnknownGeoFromConfig(copy, index);
  return (tokens: tokens, removedRules: before - _routingRuleCount(copy));
}

({int rules, List<String> tags}) previewDeadInboundRules(
  Map<String, dynamic> config,
  List<String> keptTags,
) {
  final routing = config['routing'];
  if (routing is! Map) return (rules: 0, tags: const <String>[]);
  final rules = routing['rules'];
  if (rules is! List) return (rules: 0, tags: const <String>[]);

  final dnsOutbounds = <String>{
    for (final o in (config['outbounds'] as List? ?? const []))
      if (o is Map &&
          o['protocol']?.toString().toLowerCase() == 'dns' &&
          o['tag'] is String)
        o['tag'] as String,
  };

  final dnsServerTags = <String>{};
  final rawDns = config['dns'];
  if (rawDns is Map) {
    final topTag = rawDns['tag']?.toString().trim() ?? '';
    if (topTag.isNotEmpty) dnsServerTags.add(topTag);
    final servers = rawDns['servers'];
    if (servers is List) {
      for (final s in servers) {
        if (s is Map) {
          final tag = s['tag']?.toString().trim() ?? '';
          if (tag.isNotEmpty) dnsServerTags.add(tag);
        }
      }
    }
  }

  var dead = 0;
  final tags = <String>[];
  for (final rule in rules) {
    if (rule is! Map) continue;
    final ruleTags = CustomXrayConfig._stringList(rule['inboundTag']);
    if (ruleTags.isEmpty) continue;
    if (ruleTags.any(
      (t) => keptTags.contains(t) || dnsServerTags.contains(t),
    )) {
      continue;
    }
    if (dnsOutbounds.contains(rule['outboundTag']?.toString())) continue;
    dead++;
    tags.addAll(ruleTags);
  }
  return (rules: dead, tags: tags);
}

int _routingRuleCount(Map<String, dynamic> config) {
  final routing = CustomXrayConfig._foldedFieldValue(config, 'routing');
  if (routing is! Map) return 0;
  final rules = CustomXrayConfig._foldedMapValue(routing, 'rules');
  return rules is List ? rules.length : 0;
}

List<String> stripUnknownGeoFromConfig(
  Map<String, dynamic> config,
  GeoAssetIndex index,
) {
  final dropped = <String>[];
  if (index.isEmpty) return dropped;

  bool hadEntries(Object? raw) =>
      (raw is List && raw.isNotEmpty) ||
      (raw is String && raw.trim().isNotEmpty);

  List<String>? clean(Object? raw) {
    final Iterable<Object?> items;
    if (raw is List) {
      items = raw;
    } else if (raw is String) {
      items = routingEntries(raw);
    } else {
      return null;
    }
    final kept = <String>[];
    for (final item in items) {
      final token = item?.toString().trim() ?? '';
      if (token.isEmpty) continue;
      if (isKnownGeoToken(token, index)) {
        kept.add(token);
      } else if (geoSubstitutes(token, index) case final subs?) {
        kept.addAll(subs);
      } else {
        dropped.add(token);
      }
    }
    return kept;
  }

  const ruleGeoFields = {
    'domain',
    'domains',
    'ip',
    'source',
    'sourceip',
    'localip',
  };

  final routingKey = CoreConfigGuard.foldedKeyOf(config, 'routing');
  final rawRouting = routingKey != null ? config[routingKey] : null;
  if (rawRouting is Map) {
    final routing = Map<String, dynamic>.from(rawRouting);
    config.removeWhere(
      (k, _) => k != 'routing' && CoreConfigGuard.foldGoAsciiKey(k) == 'routing',
    );
    config['routing'] = routing;
    final rulesKey = CoreConfigGuard.foldedKeyOf(routing, 'rules');
    final rules = rulesKey != null ? routing[rulesKey] : null;
    if (rules is List) {
      final keptRules = <Map<String, dynamic>>[];
      for (final rawRule in rules) {
        if (rawRule is! Map) continue;
        final rule = Map<String, dynamic>.from(rawRule);
        var lostCondition = false;
        for (final key in rule.keys.toList()) {
          if (!ruleGeoFields.contains(CoreConfigGuard.foldGoAsciiKey(key))) {
            continue;
          }
          final original = rule[key];
          final cleaned = clean(original);
          if (cleaned == null) continue;
          if (cleaned.isEmpty) {
            rule.remove(key);
            if (hadEntries(original)) lostCondition = true;
          } else {
            rule[key] = cleaned;
          }
        }
        // Если условие вычистилось, правило стало бы шире задуманного ({ip: geoip:sberbank, port: 443} -> весь 443).
        // Урезать можно, расширять нельзя. Без условий xray падает на this rule has no effective fields
        if (lostCondition || !_ruleHasCondition(rule)) continue;
        keptRules.add(rule);
      }
      routing.removeWhere(
        (k, _) => k != 'rules' && CoreConfigGuard.foldGoAsciiKey(k) == 'rules',
      );
      routing['rules'] = keptRules;
    }
  }

  const serverIpFilterFields = {'expectips', 'expectedips', 'unexpectedips'};

  final dnsKey = CoreConfigGuard.foldedKeyOf(config, 'dns');
  final rawDns = dnsKey != null ? config[dnsKey] : null;
  if (rawDns is Map) {
    final dns = Map<String, dynamic>.from(rawDns);
    config.removeWhere(
      (k, _) => k != 'dns' && CoreConfigGuard.foldGoAsciiKey(k) == 'dns',
    );
    config['dns'] = dns;
    final serversKey = CoreConfigGuard.foldedKeyOf(dns, 'servers');
    final servers = serversKey != null ? dns[serversKey] : null;
    if (servers is List) {
      final keptServers = <Object?>[];
      for (final rawServer in servers) {
        if (rawServer is! Map) {
          keptServers.add(rawServer);
          continue;
        }
        final server = Map<String, dynamic>.from(rawServer);
        var dropServer = false;
        for (final key in server.keys.toList()) {
          final lower = CoreConfigGuard.foldGoAsciiKey(key);
          if (lower == 'domains') {
            final domains = clean(server[key]);
            // сервер без доменов стал бы общим для всех запросов
            if (domains != null && domains.isEmpty) {
              dropServer = true;
              break;
            }
            if (domains != null) server[key] = domains;
          } else if (serverIpFilterFields.contains(lower)) {
            // пустой фильтр IP пропускает или режет шире, чем хотел автор
            final original = server[key];
            final ips = clean(original);
            if (ips == null) continue;
            if (ips.isEmpty) {
              server.remove(key);
              if (hadEntries(original)) {
                dropServer = true;
                break;
              }
            } else {
              server[key] = ips;
            }
          }
        }
        if (!dropServer) keptServers.add(server);
      }
      dns.removeWhere(
        (k, _) =>
            k != 'servers' && CoreConfigGuard.foldGoAsciiKey(k) == 'servers',
      );
      dns['servers'] = keptServers;
    }

    for (final dKey in dns.keys.toList()) {
      if (CoreConfigGuard.foldGoAsciiKey(dKey) != 'hosts') continue;
      final hosts = dns[dKey];
      if (hosts is! Map) continue;
      final nextHosts = <String, dynamic>{};
      for (final hEntry in hosts.entries) {
        final rawVal = hEntry.value;
        Object? nextVal = rawVal;
        if (rawVal is String) {
          final v = rawVal.trim();
          if (v.isNotEmpty && !isKnownGeoToken(v, index)) {
            final subs = geoSubstitutes(v, index);
            if (subs != null) {
              nextVal = subs.length == 1 ? subs.single : subs;
            } else {
              dropped.add(v);
              continue;
            }
          }
        } else if (rawVal is List) {
          final cleanedVal = clean(rawVal)!;
          if (cleanedVal.isEmpty && rawVal.isNotEmpty) continue;
          nextVal = cleanedVal;
        }

        final keyStr = '${hEntry.key}'.trim();
        if (isKnownGeoToken(keyStr, index)) {
          nextHosts['${hEntry.key}'] = nextVal;
        } else if (geoSubstitutes(keyStr, index) case final subs?) {
          for (final sub in subs) {
            nextHosts.putIfAbsent(sub, () => nextVal);
          }
        } else {
          dropped.add(keyStr);
        }
      }
      dns[dKey] = nextHosts;
    }
  }

  return dropped;
}

const _ruleConditionFields = {
  'domain',
  'domains',
  'ip',
  'port',
  'sourceport',
  'network',
  'source',
  'sourceip',
  'user',
  'vlessroute',
  'inboundtag',
  'protocol',
  'attrs',
  'localip',
  'localport',
  'process',
  'localos',
};

// ruleTag и domainMatcher служат метками, а не условиями; список по RawFieldRule в infra/conf/router.go,
// без process правило по программе из готового конфига выбрасывалось как пустое
bool _ruleHasCondition(Map<dynamic, dynamic> rule) => rule.entries.any((entry) {
  if (!_ruleConditionFields.contains(
    CoreConfigGuard.foldGoAsciiKey('${entry.key}'),
  )) {
    return false;
  }
  final value = entry.value;
  if (value == null) return false;
  if (value is Iterable) return value.isNotEmpty;
  if (value is String) return value.trim().isNotEmpty;
  if (value is Map) return value.isNotEmpty;
  return true;
});

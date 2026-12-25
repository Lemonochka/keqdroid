import 'dart:convert';
import 'dart:io' show InternetAddress, InternetAddressType;
import 'dart:math' as math;

import 'package:yaml/yaml.dart';

import 'core_config_guard.dart';
import 'fake_ip.dart';
import 'geo_asset_index.dart';
import 'geo_rule_sanitizer.dart';
import 'proxy_link.dart';

// храним JSON: YAML 1.2 его надмножество, и mihomo разбирает тем же парсером; инбаунды автора не берём никогда
class CustomClashConfig {
  CustomClashConfig._(this.map, {String? primaryOverride})
    : _primaryOverride = primaryOverride;

  final Map<String, dynamic> map;
  final String? _primaryOverride;

  static const _requiredKey = 'proxies';

  static const _remarkKeys = ['remarks', 'remark', 'name', 'profile-name'];

  // tun самый опасный: ядро полезет поднимать своё устройство поверх VpnService, и сессия умрёт
  static const _strippedKeys = CoreConfigGuard.mihomoProviderStrippedTopKeys;

  static bool looksLikeClash(String raw) {
    final text = raw.trimLeft();
    if (text.isEmpty) return false;
    if (text.startsWith('{')) {
      // или proxy-providers: без этого профиль на провайдерах уезжал в неизвестный формат, то есть на xray
      return RegExp(r'"(proxies|proxy-providers)"\s*:').hasMatch(text);
    }
    return RegExp(
      r'^(proxies|proxy-groups|proxy-providers)\s*:',
      multiLine: true,
    ).hasMatch(text);
  }

  static CustomClashConfig? tryParse(String raw) {
    final decoded = _decode(raw);
    if (decoded == null) return null;
    return _fromMap(decoded);
  }

  static CustomClashConfig? _fromMap(Map<String, dynamic> rawMap) {
    final map = _normalizeClashMap(rawMap);
    if (proxiesOf(
      map,
    ).any((p) => p['type'] != null && serverOf(p).address.isNotEmpty)) {
      return CustomClashConfig._(map);
    }
    if (usesProviderNodes(map)) return CustomClashConfig._(map);
    return null;
  }

  // группы обязательны: без них primaryTarget вернёт DIRECT, и трафик молча пойдёт мимо туннеля
  static bool usesProviderNodes(Map<String, dynamic> map) {
    final providers = map['proxy-providers'];
    if (providers is! Map || providers.isEmpty) return false;
    final groups = map['proxy-groups'];
    return groups is List && groups.isNotEmpty;
  }

  // локальный direct рядом не мешает: так устроен пример docs/example/conf.md самого mihomo
  bool get usesProviders => usesProviderNodes(map);

  // у wireguard адрес бывает только в peers (WireGuardPeerOption в adapter/outbound/wireguard.go)
  static ({String address, int port}) serverOf(Map<String, dynamic> proxy) {
    var node = proxy;
    final peers = proxy['peers'];
    if ((proxy['server']?.toString().trim() ?? '').isEmpty &&
        peers is List &&
        peers.isNotEmpty &&
        peers.first is Map) {
      node = (peers.first as Map).cast<String, dynamic>();
    }
    return (
      address: ProxyLink.unbracketHost(node['server']?.toString().trim() ?? ''),
      port: int.tryParse(node['port']?.toString() ?? '') ?? 0,
    );
  }

  static String? describeProblem(String raw) {
    final decoded = _decode(raw);
    if (decoded == null) {
      final reason = _decodeError(raw);
      return reason == null
          ? 'not a Clash config: expected a YAML or JSON object'
          : 'YAML could not be parsed ($reason)';
    }
    if (_fromMap(decoded) != null) return null;
    if (proxiesOf(decoded).isEmpty) {
      final providers = decoded['proxy-providers'];
      if (providers is Map && providers.isNotEmpty) {
        return 'nodes live in "proxy-providers" but the config has no '
            '"proxy-groups" to route through';
      }
      return 'no "proxies" and no "proxy-providers" — nothing to connect '
          'through';
    }
    return '"proxies" carry no type/server — this is not a proxy list';
  }

  static String? _decodeError(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return 'empty response';
    try {
      final doc = loadYaml(text);
      _plain(doc, yamlMerge: true, maxNodes: _maxNodesFor(text));
      return null;
    } on Object catch (e) {
      final message = e.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
      return message.length > 200 ? '${message.substring(0, 200)}…' : message;
    }
  }

  static List<String> extractConfigs(
    String raw, {
    bool Function(CustomClashConfig)? where,
  }) {
    final text = raw.trim();
    if (text.isEmpty) return const [];
    final decoded = _decodeRaw(text);
    if (decoded is Map<String, dynamic>) {
      final config = _fromMap(decoded);
      if (config == null || (where != null && !where(config))) return const [];
      return [config.encode()];
    }
    if (decoded is List) {
      final out = <String>[];
      for (final item in decoded) {
        if (item is! Map<String, dynamic>) continue;
        final config = _fromMap(item);
        if (config != null && (where == null || where(config))) {
          out.add(config.encode());
        }
      }
      return out;
    }
    return const [];
  }

  static Map<String, dynamic>? _decode(String raw) {
    final decoded = _decodeRaw(raw);
    return decoded is Map<String, dynamic> ? decoded : null;
  }

  static Object? _decodeRaw(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    if (text.startsWith('{') || text.startsWith('[')) {
      try {
        return _plain(jsonDecode(text), maxNodes: _maxNodesFor(text));
      } on Object {
        // не JSON, пробуем как YAML
      }
    }
    try {
      return _plain(
        loadYaml(text),
        yamlMerge: true,
        maxNodes: _maxNodesFor(text),
      );
    } on Object {
      return null;
    }
  }

  // без якорей узлов не больше, чем символов: длинный список правил проходит, YAML-бомба нет
  static int _maxNodesFor(String text) => math.max(50000, text.length);

  // слияние << из YAML 1.1: package:yaml его не знает, а go-yaml у mihomo раскрывает; без этого узлы на якорях теряли type
  static Object? _plain(
    Object? node, {
    required int maxNodes,
    bool yamlMerge = false,
    Set<Object>? activeAncestors,
    List<int>? nodeCount,
  }) {
    final counter = nodeCount ?? <int>[0];
    if (++counter[0] > maxNodes) {
      throw const FormatException('YAML alias expansion limit exceeded');
    }
    if (node is Map) {
      final ancestors = activeAncestors ?? Set<Object>.identity();
      if (!ancestors.add(node)) {
        throw const FormatException('Cyclic YAML alias');
      }
      try {
        final out = <String, dynamic>{};
        for (final entry in node.entries) {
          final key = entry.key.toString();
          if (!yamlMerge || key != '<<') {
            out[key] = _plain(
              entry.value,
              maxNodes: maxNodes,
              yamlMerge: yamlMerge,
              activeAncestors: ancestors,
              nodeCount: counter,
            );
            continue;
          }
          final sources = entry.value;
          for (final source in sources is List ? sources : [sources]) {
            if (source is! Map) continue;
            final merged =
                _plain(
                      source,
                      maxNodes: maxNodes,
                      yamlMerge: true,
                      activeAncestors: ancestors,
                      nodeCount: counter,
                    )
                    as Map<String, dynamic>;
            for (final m in merged.entries) {
              if (!node.containsKey(m.key) && !out.containsKey(m.key)) {
                out[m.key] = m.value;
              }
            }
          }
        }
        return out;
      } finally {
        ancestors.remove(node);
      }
    }
    if (node is Iterable) {
      final ancestors = activeAncestors ?? Set<Object>.identity();
      if (!ancestors.add(node)) {
        throw const FormatException('Cyclic YAML alias');
      }
      try {
        return [
          for (final item in node)
            _plain(
              item,
              maxNodes: maxNodes,
              yamlMerge: yamlMerge,
              activeAncestors: ancestors,
              nodeCount: counter,
            ),
        ];
      } finally {
        ancestors.remove(node);
      }
    }
    return node;
  }

  static const _reservedProxyNodeNames = {
    'GLOBAL',
    ..._builtinTargets,
  };

  static Object? _scalarToString(Object? v) =>
      (v is num || v is bool) ? v.toString() : v;

  static Map<String, dynamic> _normalizeClashMap(Map<String, dynamic> rawMap) {
    final map = Map<String, dynamic>.from(rawMap);
    final rawProxies = map['proxies'];
    final proxyList = rawProxies is List
        ? [
            for (final item in rawProxies)
              item is Map ? Map<String, dynamic>.from(item) : item,
          ]
        : null;
    if (proxyList != null) {
      for (final item in proxyList) {
        if (item is! Map<String, dynamic>) continue;
        for (final key in const ['name', 'dialer-proxy']) {
          if (item.containsKey(key)) {
            item[key] = _scalarToString(item[key]);
          }
        }
      }
      map['proxies'] = proxyList;
    }

    final rawGroups = map['proxy-groups'];
    final groupList = rawGroups is List
        ? [
            for (final item in rawGroups)
              item is Map ? Map<String, dynamic>.from(item) : item,
          ]
        : null;
    if (groupList != null) {
      for (final item in groupList) {
        if (item is! Map<String, dynamic>) continue;
        for (final key in const [
          'name',
          'dialer-proxy',
          'default-selected',
          'empty-fallback',
        ]) {
          if (item.containsKey(key)) {
            item[key] = _scalarToString(item[key]);
          }
        }
        final members = item['proxies'];
        if (members is List) {
          item['proxies'] = [for (final m in members) _scalarToString(m)];
        }
      }
      map['proxy-groups'] = groupList;
    }

    final proxyMaps = [
      if (proxyList != null)
        for (final p in proxyList)
          if (p is Map<String, dynamic>) p,
    ];
    final groupMaps = [
      if (groupList != null)
        for (final g in groupList)
          if (g is Map<String, dynamic>) g,
    ];
    final hasReservedProxy = proxyMaps.any(
      (p) => _reservedProxyNodeNames.contains(
        (p['name']?.toString() ?? '').trim(),
      ),
    );
    final hasReservedGroup = groupMaps.any(
      (g) => _builtinTargets.contains((g['name']?.toString() ?? '').trim()),
    );
    if (!hasReservedProxy && !hasReservedGroup) return map;

    final taken = <String>{
      ..._reservedProxyNodeNames,
      for (final p in proxyMaps)
        if (p['name'] is String) ...[
          p['name'] as String,
          (p['name'] as String).trim(),
        ],
      for (final g in groupMaps)
        if (g['name'] is String) ...[
          g['name'] as String,
          (g['name'] as String).trim(),
        ],
    };
    String freshName(String base) {
      var i = 2;
      var candidate = '$base-$i';
      while (taken.contains(candidate)) {
        i++;
        candidate = '$base-$i';
      }
      taken.add(candidate);
      return candidate;
    }

    final hasGlobalGroup = groupMaps.any(
      (g) => (g['name']?.toString() ?? '').trim() == 'GLOBAL',
    );
    for (final g in groupMaps) {
      final rawName = g['name']?.toString() ?? '';
      final trimmed = rawName.trim();
      if (_builtinTargets.contains(trimmed)) {
        g['name'] = freshName(trimmed);
      }
    }

    final refRenames = <String, String>{};
    String? renamedGlobalNode;
    for (final p in proxyMaps) {
      final rawName = p['name']?.toString() ?? '';
      final trimmed = rawName.trim();
      if (!_reservedProxyNodeNames.contains(trimmed)) continue;
      final next = freshName(trimmed);
      p['name'] = next;
      if (trimmed == 'GLOBAL') {
        renamedGlobalNode ??= next;
        if (!hasGlobalGroup) {
          refRenames[rawName] = next;
          refRenames['GLOBAL'] = next;
        } else if (rawName != 'GLOBAL') {
          refRenames[rawName] = next;
        }
      } else if (rawName != trimmed) {
        refRenames[rawName] = next;
      }
    }

    if (renamedGlobalNode != null && hasGlobalGroup) {
      for (final p in proxyMaps) {
        if (p['dialer-proxy']?.toString().trim() == 'GLOBAL') {
          p['dialer-proxy'] = renamedGlobalNode;
        }
      }
      for (final g in groupMaps) {
        if ((g['name']?.toString() ?? '').trim() != 'GLOBAL') continue;
        final members = g['proxies'];
        if (members is List) {
          g['proxies'] = [
            for (final m in members)
              m.toString().trim() == 'GLOBAL' ? renamedGlobalNode : m,
          ];
        }
        for (final key in const ['default-selected', 'empty-fallback']) {
          if (g[key]?.toString().trim() == 'GLOBAL') {
            g[key] = renamedGlobalNode;
          }
        }
      }
    }

    if (refRenames.isNotEmpty) {
      String? mapped(Object? raw) {
        if (raw == null) return null;
        final s = raw.toString();
        return refRenames[s] ?? refRenames[s.trim()];
      }

      for (final p in proxyMaps) {
        final next = mapped(p['dialer-proxy']);
        if (next != null) p['dialer-proxy'] = next;
      }
      for (final g in groupMaps) {
        final members = g['proxies'];
        if (members is List) {
          g['proxies'] = [for (final m in members) mapped(m) ?? m];
        }
        for (final key in const [
          'dialer-proxy',
          'default-selected',
          'empty-fallback',
        ]) {
          final next = mapped(g[key]);
          if (next != null) g[key] = next;
        }
      }
      if (map['rules'] is List) {
        map['rules'] = [
          for (final r in map['rules'] as List)
            _rewriteRuleTarget(r.toString(), refRenames),
        ];
      }
      final subRules = map['sub-rules'];
      if (subRules is Map) {
        map['sub-rules'] = {
          for (final MapEntry(:key, :value) in subRules.entries)
            key.toString(): value is List
                ? [
                    for (final r in value)
                      _rewriteRuleTarget(r.toString(), refRenames),
                  ]
                : value,
        };
      }
    }
    return map;
  }

  static String _rewriteRuleTarget(
    String rule,
    Map<String, String> refRenames,
  ) {
    final parts = rule.split(',');
    if (parts.length < 2) return rule;
    final tp = parts[0].trim().toUpperCase();
    if (tp == 'SUB-RULE') return rule;
    final int idx;
    if (tp == 'MATCH') {
      idx = 1;
    } else if (const {
      'NOT',
      'OR',
      'AND',
      'DOMAIN-REGEX',
      'PROCESS-NAME-REGEX',
      'PROCESS-PATH-REGEX',
    }.contains(tp)) {
      if (parts.length < 3) return rule;
      idx = parts.length - 1;
    } else {
      if (parts.length < 3) return rule;
      idx = 2;
    }
    final rawTarget = parts[idx];
    final next = refRenames[rawTarget] ?? refRenames[rawTarget.trim()];
    if (next == null) return rule;
    parts[idx] = next;
    return parts.join(',');
  }

  String encode() => const JsonEncoder.withIndent('  ').convert(map);

  static List<Map<String, dynamic>> proxiesOf(Map<String, dynamic> map) {
    final raw = map[_requiredKey];
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map) item.cast<String, dynamic>(),
    ];
  }

  List<Map<String, dynamic>> get proxies => proxiesOf(map);

  String get remarks {
    for (final key in _remarkKeys) {
      final value = map[key];
      if (value is String && value.trim().isNotEmpty) return value.trim();
    }
    return '';
  }

  // на группу, а не на узел: узлы переключают внутри неё, и правило должно ехать за выбором
  String get primaryTarget {
    final raw = _primaryName;
    if (raw == null) return 'DIRECT';
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 'DIRECT';
    if (raw == trimmed) return trimmed;
    final taken = _takenTargetNames(map);
    if (!taken.contains(trimmed)) return trimmed;
    return _uniqueAliasName(trimmed, taken);
  }

  static Set<String> _takenTargetNames(Map<String, dynamic> source) {
    final authorGroups = source['proxy-groups'];
    return {
      ..._builtinTargets,
      for (final proxy in proxiesOf(source))
        if (proxy['name'] != null) proxy['name'].toString(),
      if (authorGroups is List)
        for (final group in authorGroups)
          if (group is Map && group['name'] != null) group['name'].toString(),
    };
  }

  static String _uniqueAliasName(String base, Set<String> taken) {
    var candidate = '$base (keq)';
    var n = 2;
    while (taken.contains(candidate)) {
      candidate = '$base (keq-$n)';
      n++;
    }
    return candidate;
  }

  String finalTarget(String finalOutbound) => switch (finalOutbound) {
    'direct' => 'DIRECT',
    'block' => 'REJECT',
    _ => primaryTarget,
  };

  bool get hasMatchRule => _rulesOf(map).any(_isTerminalMatchRule);

  Set<String> get hopGroups => _hopGroups;

  // без обрезки: в списках и группах узел зовут по точному имени, обрезанное годится только правилу
  String? get _primaryName {
    if (_primaryOverride != null) return _primaryOverride;
    final groups = map['proxy-groups'];
    final groupsByName = <String, Map<Object?, Object?>>{
      if (groups is List)
        for (final g in groups)
          if (g is Map && (g['name']?.toString() ?? '').trim().isNotEmpty)
            g['name'].toString(): g,
    };
    final proxiesByName = <String, Map<String, dynamic>>{
      for (final p in proxies)
        if ((p['name']?.toString() ?? '').trim().isNotEmpty)
          p['name'].toString(): p,
    };
    final hops = _hopGroups;
    final matched = _matchTargetName(
      groups,
      hops,
      groupsByName,
      proxiesByName,
    );
    if (matched != null) return matched;
    if (groups is List) {
      for (final group in groups) {
        if (group is! Map) continue;
        final name = group['name']?.toString() ?? '';
        if (name.trim().isEmpty || hops.contains(name)) continue;
        if (!_isNonProxyTarget(name, groupsByName, proxiesByName)) {
          return name;
        }
      }
    }
    for (final proxy in proxies) {
      final type = proxy['type']?.toString().trim().toLowerCase() ?? '';
      if (_localAdapterTypes.contains(type)) continue;
      final name = proxy['name']?.toString() ?? '';
      return name.trim().isEmpty ? null : name;
    }
    if (groups is List) {
      for (final group in groups) {
        if (group is! Map) continue;
        final name = group['name']?.toString() ?? '';
        if (name.trim().isEmpty || hops.contains(name)) continue;
        return name;
      }
    }
    final first = proxies.isEmpty ? null : proxies.first;
    final name = first?['name']?.toString() ?? '';
    return name.trim().isEmpty ? null : name;
  }

  static const _localAdapterTypes = {
    'direct',
    'reject',
    'reject-drop',
    'dns',
    'compatible',
    'pass',
    'rematch',
  };

  static bool _isNonProxyTarget(
    String rawName,
    Map<String, Map<Object?, Object?>> groupsByName,
    Map<String, Map<String, dynamic>> proxiesByName, [
    Set<String>? seen,
  ]) {
    final trimmed = rawName.trim();
    if (trimmed.isEmpty || _builtinTargets.contains(trimmed.toUpperCase())) {
      return true;
    }
    if (trimmed == 'GLOBAL' &&
        !groupsByName.keys.any((k) => k.trim() == 'GLOBAL')) {
      return true;
    }
    Map<String, dynamic>? proxy = proxiesByName[rawName];
    if (proxy == null) {
      for (final entry in proxiesByName.entries) {
        if (entry.key.trim() == trimmed) {
          proxy = entry.value;
          break;
        }
      }
    }
    if (proxy != null) {
      final type = proxy['type']?.toString().trim().toLowerCase() ?? '';
      return _localAdapterTypes.contains(type);
    }
    String? groupKey;
    Map<Object?, Object?>? group = groupsByName[rawName];
    if (group != null) {
      groupKey = rawName;
    } else {
      for (final entry in groupsByName.entries) {
        if (entry.key.trim() == trimmed) {
          groupKey = entry.key;
          group = entry.value;
          break;
        }
      }
    }
    if (group == null || groupKey == null) return true;
    final visited = seen ?? <String>{};
    if (!visited.add(groupKey)) return true;

    final type = group['type']?.toString().trim().toLowerCase() ?? '';
    final members = group['proxies'] is List
        ? [for (final m in group['proxies'] as List) m.toString()]
        : const <String>[];
    if (type == 'select') {
      final def = group['default-selected']?.toString();
      final hasDef =
          def != null &&
          def.isNotEmpty &&
          members.any((m) => m == def || m.trim() == def.trim());
      // при use:/include-all default-selected может указывать на узел из провайдера (selector.go:103-112)
      final defFromProvider =
          !hasDef &&
          def != null &&
          def.isNotEmpty &&
          _coreFillsGroup(group.cast<String, dynamic>());
      if (!defFromProvider) {
        final initial = hasDef ? def : (members.isEmpty ? null : members.first);
        if (initial != null &&
            _isNonProxyTarget(initial, groupsByName, proxiesByName, {
              ...visited,
            })) {
          return true;
        }
      }
    }
    if (!_coreFillsGroup(group.cast<String, dynamic>())) {
      if (members.isEmpty ||
          members.every(
            (m) => _isNonProxyTarget(m, groupsByName, proxiesByName, {
              ...visited,
            }),
          )) {
        return true;
      }
    }
    return false;
  }

  String? _matchTargetName(
    Object? groups,
    Set<String> hops,
    Map<String, Map<Object?, Object?>> groupsByName,
    Map<String, Map<String, dynamic>> proxiesByName,
  ) {
    for (final rule in _rulesOf(map)) {
      final comma = rule.indexOf(',');
      if (comma < 0) continue;
      if (rule.substring(0, comma).trim().toUpperCase() != 'MATCH') continue;
      final rest = rule.substring(comma + 1).trim();
      if (rest.isEmpty) continue;
      final firstPart = rest.split(',').first.trim();
      var passOnly = false;
      for (final candidate in [rest, if (firstPart != rest) firstPart]) {
        final upper = candidate.toUpperCase();
        if (upper == 'PASS' || upper == 'PASS-RULE') {
          passOnly = true;
          break;
        }
        if (candidate.isEmpty ||
            _builtinTargets.contains(upper) ||
            (candidate == 'GLOBAL' &&
                !groupsByName.keys.any((k) => k.trim() == 'GLOBAL'))) {
          continue;
        }
        if (groups is List) {
          for (final group in groups) {
            if (group is! Map) continue;
            final name = group['name']?.toString() ?? '';
            if (name.trim().isNotEmpty &&
                !hops.contains(name) &&
                (name == candidate || name.trim() == candidate)) {
              return _isNonProxyTarget(name, groupsByName, proxiesByName)
                  ? null
                  : name;
            }
          }
        }
        for (final proxy in proxies) {
          final name = proxy['name']?.toString() ?? '';
          if (name.trim().isNotEmpty &&
              (name == candidate || name.trim() == candidate)) {
            return _isNonProxyTarget(name, groupsByName, proxiesByName)
                ? null
                : name;
          }
        }
      }
      if (passOnly) continue;
      break;
    }
    return null;
  }

  // группа, до которой доходят только по dialer-proxy, звено цепочки: правило на неё вело бы мимо самого узла
  Set<String> get _hopGroups {
    final raw = map['proxy-groups'];
    final groups = <String, Map<Object?, Object?>>{
      if (raw is List)
        for (final group in raw)
          if (group is Map && group['name'] != null)
            group['name'].toString(): group,
    };
    Set<String> reachable(Iterable<Object?> starts) {
      final out = <String>{};
      final queue = [for (final s in starts) s?.toString() ?? ''];
      while (queue.isNotEmpty) {
        final name = queue.removeLast();
        final group = groups[name];
        if (group == null || !out.add(name)) continue;
        final members = group['proxies'];
        if (members is List) {
          queue.addAll([for (final m in members) m.toString()]);
        }
      }
      return out;
    }

    final viaDialer = reachable([for (final p in proxies) p['dialer-proxy']]);
    if (viaDialer.isEmpty) return const {};
    final knownTargets = groups.keys.toSet();
    final subRules = map['sub-rules'];
    return viaDialer.difference(
      reachable([
        ...groups.keys.where((name) => !viaDialer.contains(name)),
        for (final rule in [
          ..._rulesOf(map),
          if (subRules is Map)
            for (final list in subRules.values)
              if (list is List) ...list.map((r) => r.toString()),
        ])
          _parseRule(rule, knownTargets: knownTargets)?.target,
      ]),
    );
  }

  static const _builtinTargets = {
    'DIRECT',
    'REJECT',
    'REJECT-DROP',
    'COMPATIBLE',
    'PASS',
    'PASS-RULE',
  };

  // Узел со звеньями dialer-proxy, без них ядро его не соберёт. Звеном бывает и группа (BasicOption в base.go),
  // тогда едет её состав. null, если звена нет в конфиге или состав группы набирает ядро
  static ({
    List<Map<String, dynamic>> proxies,
    List<Map<String, dynamic>> groups,
  })?
  withHops(
    Map<String, dynamic> node,
    List<Map<String, dynamic>> proxies,
    List<Map<String, dynamic>> groups,
  ) {
    final proxyByName = {
      for (final proxy in proxies)
        if ((proxy['name']?.toString() ?? '').isNotEmpty)
          proxy['name'].toString(): proxy,
    };
    final groupByName = {
      for (final group in groups)
        if ((group['name']?.toString() ?? '').isNotEmpty)
          group['name'].toString(): group,
    };
    final seen = {node['name']?.toString() ?? ''};
    final outProxies = [node];
    final outGroups = <Map<String, dynamic>>[];
    bool reach(Object? ref) {
      final name = ref?.toString() ?? '';
      if (name.isEmpty || _builtinTargets.contains(name) || !seen.add(name)) {
        return true;
      }
      if (proxyByName[name] case final proxy?) {
        outProxies.add(proxy);
        return true;
      }
      if (groupByName[name] case final group?) {
        outGroups.add(group);
        return true;
      }
      return false;
    }

    for (var p = 0, g = 0; p < outProxies.length || g < outGroups.length;) {
      if (p < outProxies.length) {
        if (!reach(outProxies[p++]['dialer-proxy'])) return null;
        continue;
      }
      final group = outGroups[g++];
      final members = group['proxies'];
      if (_coreFillsGroup(group) || members is! List || members.isEmpty) {
        return null;
      }
      if (!members.every(reach) || !reach(group['empty-fallback'])) return null;
    }
    return (proxies: outProxies, groups: outGroups);
  }

  // exclude-filter ядро сверяет с именами и у явного списка (groupbase.go), а имена мы меняем
  static bool _coreFillsGroup(Map<String, dynamic> group) {
    bool set(Object? value) =>
        value != null &&
        value != false &&
        !(value is List && value.isEmpty) &&
        !const {'', '0', 'false'}.contains(value.toString().toLowerCase());
    return set(group['use']) ||
        set(group['include-all']) ||
        set(group['include-all-proxies']) ||
        set(group['include-all-providers']) ||
        set(group['exclude-filter']);
  }

  // в маршрут идут узлы и группы, до которых дотягивается primaryTarget, под именами tag, tag-1...
  // имена автора совпали бы с узлами сессии. null, если состав группы набирает ядро (use, include-all)
  ({List<Map<String, dynamic>> proxies, List<Map<String, dynamic>> groups})?
  routeNodes(String tag) {
    final proxyByName = <String, Map<String, dynamic>>{
      for (final proxy in proxies)
        if ((proxy['name']?.toString() ?? '').isNotEmpty)
          proxy['name'].toString(): proxy,
    };
    final rawGroups = map['proxy-groups'];
    final groupByName = <String, Map<String, dynamic>>{
      if (rawGroups is List)
        for (final group in rawGroups)
          if (group is Map && (group['name']?.toString() ?? '').isNotEmpty)
            group['name'].toString(): group.cast<String, dynamic>(),
    };

    final start = _primaryName ?? '';
    if (!proxyByName.containsKey(start) && !groupByName.containsKey(start)) {
      return null;
    }
    final names = <String, String>{start: tag};
    final queue = [start];
    bool reach(Object? ref) {
      final name = ref?.toString() ?? '';
      if (name.isEmpty || _builtinTargets.contains(name)) return true;
      if (names.containsKey(name)) return true;
      if (!proxyByName.containsKey(name) && !groupByName.containsKey(name)) {
        return false;
      }
      names[name] = '$tag-${names.length}';
      queue.add(name);
      return true;
    }

    for (var i = 0; i < queue.length; i++) {
      final group = groupByName[queue[i]];
      if (group != null) {
        if (_coreFillsGroup(group)) return null;
        final members = group['proxies'];
        if (members is! List || members.isEmpty) return null;
        if (!members.every(reach)) return null;
        if (!reach(group['empty-fallback'])) return null;
      } else if (!reach(proxyByName[queue[i]]!['dialer-proxy'])) {
        return null;
      }
    }

    String rename(Object? ref) => names[ref?.toString()] ?? ref.toString();
    Map<String, dynamic> copy(Map<String, dynamic> node) =>
        (jsonDecode(jsonEncode(node)) as Map).cast<String, dynamic>();
    return (
      proxies: [
        for (final proxy in proxies)
          if (names.containsKey(proxy['name']?.toString()))
            {
              ...copy(proxy),
              'name': rename(proxy['name']),
              if (proxy['dialer-proxy'] != null)
                'dialer-proxy': rename(proxy['dialer-proxy']),
            },
      ],
      groups: [
        for (final MapEntry(key: name, value: group) in groupByName.entries)
          if (names.containsKey(name))
            {
              ...copy(group),
              'name': rename(name),
              'proxies': [for (final m in group['proxies'] as List) rename(m)],
              if (group['empty-fallback'] != null)
                'empty-fallback': rename(group['empty-fallback']),
              if (group['default-selected'] != null &&
                  (group['proxies'] as List).any(
                    (m) => m.toString() == group['default-selected'].toString(),
                  ))
                'default-selected': rename(group['default-selected']),
            }..removeWhere(
              (k, _) =>
                  k == 'default-selected' &&
                  (group['default-selected'] == null ||
                      !(group['proxies'] as List).any(
                        (m) =>
                            m.toString() ==
                            group['default-selected'].toString(),
                      )),
            ),
      ],
    );
  }

  // конфиги с include-all и exclude-filter нельзя переименовать для общей пачки, но в одиночном замере ядро соберёт их само
  Map<String, dynamic>? buildStandalonePingConfig({
    required Map<String, dynamic> inbound,
    required Map<String, dynamic> dns,
    String? outboundInterface,
  }) {
    if (usesProviders || proxies.isEmpty) return null;
    final target = primaryTarget;
    if (target == 'DIRECT') return null;

    bool hasProviderUse(Map<Object?, Object?> group) {
      final use = group['use'];
      return use != null &&
          use != false &&
          !(use is List && use.isEmpty) &&
          !const {'', '0', 'false'}.contains(use.toString().toLowerCase());
    }

    final stubNames = <String>{
      for (final p in proxies)
        if (_isStubProxyAddress(serverOf(p).address) &&
            (p['name']?.toString() ?? '').isNotEmpty)
          p['name'].toString(),
    };
    final known = <String>{
      ..._builtinTargets,
      for (final p in proxies)
        if ((p['name']?.toString() ?? '').isNotEmpty) p['name'].toString(),
    };
    final rawGroups = map['proxy-groups'];
    final groups = <Map<String, dynamic>>[];
    if (rawGroups is List) {
      for (final g in rawGroups) {
        if (g is! Map) continue;
        if (hasProviderUse(g)) return null;
        final copy = (jsonDecode(jsonEncode(g)) as Map).cast<String, dynamic>();
        final name = copy['name']?.toString() ?? '';
        if (name.isEmpty) return null;
        // заглушку 127.0.0.1 в proxies ставят на случай пустого filter, но parser.go кладёт её нулевым узлом
        // раньше include-all-proxies, и быстрый пинг бьётся об неё до первого url-test; в empty-fallback она сработает только пустой группе
        final includesAll =
            copy['include-all'] == true || copy['include-all-proxies'] == true;
        final members = copy['proxies'];
        if (includesAll && stubNames.isNotEmpty && members is List) {
          final realMembers = [
            for (final m in members)
              if (!stubNames.contains(m.toString())) m,
          ];
          final firstStub = members
              .map((m) => m.toString())
              .where(stubNames.contains)
              .firstOrNull;
          if (firstStub != null) {
            if (realMembers.isEmpty) {
              copy.remove('proxies');
            } else {
              copy['proxies'] = realMembers;
            }
            if ((copy['empty-fallback']?.toString() ?? '').isEmpty) {
              copy['empty-fallback'] = firstStub;
            }
          }
        }
        known.add(name);
        groups.add(copy);
      }
    }
    for (final p in proxies) {
      final via = p['dialer-proxy']?.toString() ?? '';
      if (via.isNotEmpty && !known.contains(via)) return null;
    }
    for (final g in groups) {
      final members = g['proxies'];
      if (members is List) {
        for (final m in members) {
          if (!known.contains(m.toString())) return null;
        }
      } else if (!_coreFillsGroup(g)) {
        return null;
      }
      final fallback = g['empty-fallback']?.toString() ?? '';
      if (fallback.isNotEmpty && !known.contains(fallback)) return null;
    }

    final out = <String, dynamic>{
      ...inbound,
      'bind-address': '127.0.0.1',
      'allow-lan': false,
      'ipv6': false,
      'mode': 'rule',
      'log-level': 'silent',
      'find-process-mode': 'off',
      'geo-auto-update': false,
      'interface-name': ?outboundInterface,
      'dns': dns,
      'proxies': [
        for (final p in proxies)
          (jsonDecode(jsonEncode(p)) as Map).cast<String, dynamic>(),
      ],
      if (groups.isNotEmpty) 'proxy-groups': groups,
      'rules': ['MATCH,$target'],
    };
    CoreConfigGuard.stripMihomoDeniedKeys(out);
    return _aliasCommaTargets(_aliasTrimmedTarget(out));
  }

  static bool _isStubProxyAddress(String address) {
    final lower = address.trim().toLowerCase();
    return lower == '127.0.0.1' ||
        lower == '0.0.0.0' ||
        lower == 'localhost' ||
        lower == '::1' ||
        lower == '::';
  }

  ({String address, int port}) get endpoint {
    for (final proxy in proxies) {
      final server = serverOf(proxy);
      if (server.address.isNotEmpty) return server;
    }
    return (address: '', port: 0);
  }

  String get address => endpoint.address;
  int get port => endpoint.port;

  // DNS автора только включённый: с выключенным ядро идёт в системный резолвер, а на Android его нет
  bool get _authorDnsEnabled {
    final dns = map['dns'];
    return dns is Map &&
        dns['enable'] == true &&
        (dns['nameserver'] as List?)?.isNotEmpty == true;
  }

  bool get hasProviderDns => _authorDnsEnabled;

  // правила автора стоят раньше наших: если выше есть нелокальное правило, автоматический DIRECT в DNS не выводим
  bool get hasPriorDnsOverride {
    for (final rule in _rulesOf(map)) {
      if (_isTerminalMatchRule(rule)) break;
      final parsed = _parseRule(rule);
      if (parsed == null ||
          parsed.type == 'SUB-RULE' ||
          !_localTargets.contains(parsed.target.trim())) {
        return true;
      }
    }
    return false;
  }

  // адрес своего tun ядро берёт из dns.fake-ip-range с маской /30, даже без fake-ip (parseTun)
  String? tunRange({required bool ownDns}) {
    final dns = map['dns'];
    if (ownDns || !_authorDnsEnabled || dns is! Map) return null;
    final range = dns['fake-ip-range']?.toString() ?? '';
    final octets = range.split('/').first.split('.').map(int.tryParse).toList();
    if (octets.length != 4 ||
        octets.any((o) => o == null || o < 0 || o > 255)) {
      return null;
    }
    return '${octets[0]}.${octets[1]}.${octets[2]}.${octets[3]! & ~3}/30';
  }

  // наши списки перед авторским MATCH: после catch-all правило не сработает никогда
  Map<String, dynamic> buildSessionConfig({
    required Map<String, dynamic> inbound,
    required Map<String, dynamic> sniffer,
    required String logLevel,
    Map<String, dynamic>? dns,
    bool ownDns = false,
    bool forceDisableDnsIpv6 = false,
    List<String> prependRules = const [],
    List<String> appendRules = const [],
    List<Map<String, dynamic>> extraProxies = const [],
    List<Map<String, dynamic>> extraGroups = const [],
    Map<String, dynamic> extra = const {},
  }) {
    final out = (jsonDecode(jsonEncode(map)) as Map).cast<String, dynamic>();
    out.removeWhere((key, _) {
      final lower = CoreConfigGuard.foldGoAsciiKey(key);
      return _remarkKeys.contains(lower) || _strippedKeys.contains(lower);
    });
    CoreConfigGuard.stripMihomoDeniedKeys(out);

    out.addAll(inbound);
    // global и direct ядро исполняет мимо правил, а с ними мимо защиты от утечки и сплита
    out['mode'] = 'rule';
    out['log-level'] = logLevel;
    out['sniffer'] = sniffer;
    out['geodata-mode'] = true;
    out['geo-auto-update'] = false;
    // с off ядро не ищет процесс вовсе, и правила автора по приложениям молча не срабатывают (tunnel.go)
    out['find-process-mode'] = _hasProcessRules(out) ? 'strict' : 'off';

    if ((ownDns || !_authorDnsEnabled) && dns != null) out['dns'] = dns;
    // свой DNS-сервер на устройстве не нужен, перехват туннеля идёт в резолвер ядра напрямую
    final keptDns = out['dns'];
    if (keptDns is Map) {
      final normalizedDns = {...keptDns}
        ..removeWhere(
          (k, _) => CoreConfigGuard.foldGoAsciiKey('$k') == 'listen',
        );
      if (forceDisableDnsIpv6) {
        normalizedDns['ipv6'] = false;
        var removedV6Range = false;
        normalizedDns.removeWhere((k, _) {
          if (CoreConfigGuard.foldGoAsciiKey('$k') == 'fake-ip-range6') {
            removedV6Range = true;
            return true;
          }
          return false;
        });
        if (removedV6Range &&
            normalizedDns['enhanced-mode']?.toString().toLowerCase() ==
                'fake-ip') {
          final v4Range = normalizedDns['fake-ip-range']?.toString().trim();
          if (v4Range == null || v4Range.isEmpty) {
            normalizedDns['fake-ip-range'] = kFakeIpRange;
          }
        }
      }
      out['dns'] = normalizedDns;
    }

    out['rules'] = _mergeRules(
      authorRules: _rulesOf(out),
      prepend: prependRules,
      append: appendRules,
    );

    // после авторских: первым у автора должен остаться его узел
    if (extraProxies.isNotEmpty) {
      final authorProxies = out['proxies'];
      out['proxies'] = [
        if (authorProxies is List) ...authorProxies,
        ...extraProxies,
      ];
    }
    if (extraGroups.isNotEmpty) {
      final authorGroups = out['proxy-groups'];
      out['proxy-groups'] = [
        if (authorGroups is List) ...authorGroups,
        ...extraGroups,
      ];
    }

    out.addAll(extra);
    CoreConfigGuard.stripMihomoDeniedKeys(out);
    return _aliasCommaTargets(_aliasTrimmedTarget(out));
  }

  // ядро срезает пробелы у цели правила (trimArr в rules/common/base.go), а у имени узла нет;
  // наши правила ведут на обрезанное имя, и ему заводится группа-двойник
  Map<String, dynamic> _aliasTrimmedTarget(Map<String, dynamic> out) {
    final raw = _primaryName;
    final target = primaryTarget;
    if (raw == null || raw == target) return out;
    final authorGroups = out['proxy-groups'];
    final taken = _takenTargetNames(out);
    if (taken.contains(target)) return out;
    return {
      ...out,
      'proxy-groups': [
        if (authorGroups is List) ...authorGroups,
        {
          'name': target,
          'type': 'select',
          'proxies': [raw],
        },
      ],
    };
  }

  // ядро режет правило по запятым без экранирования (rules/common/base.go), и узел с запятой в имени правилом
  // не найти; правила ведём на группу-двойник с широкой запятой, сам узел и ссылки на него прежние
  static Map<String, dynamic> _aliasCommaTargets(Map<String, dynamic> out) {
    final authorGroups = out['proxy-groups'];
    final taken = <String>{
      for (final proxy in proxiesOf(out)) proxy['name']?.toString() ?? '',
      if (authorGroups is List)
        for (final group in authorGroups)
          if (group is Map) group['name']?.toString() ?? '',
    };
    final unsafe = [
      for (final name in taken)
        if (name.contains(',')) name,
    ]..sort((a, b) => b.length.compareTo(a.length));
    if (unsafe.isEmpty) return out;

    final alias = <String, String>{};
    for (final name in unsafe) {
      final base = name.replaceAll(',', '，').trim();
      var candidate = base;
      for (var i = 2; taken.contains(candidate); i++) {
        candidate = '$base $i';
      }
      taken.add(candidate);
      alias[name] = candidate;
    }
    String retarget(Object? rule) {
      var text = rule.toString();
      for (final name in unsafe) {
        text = text.replaceAll(
          RegExp(',\\s*${RegExp.escape(name.trim())}\\s*(?=,|\$)'),
          ',${alias[name]}',
        );
      }
      return text;
    }

    final rules = out['rules'];
    if (rules is List) {
      out['rules'] = [for (final rule in rules) retarget(rule)];
    }
    final subRules = out['sub-rules'];
    if (subRules is Map) {
      out['sub-rules'] = {
        for (final MapEntry(:key, :value) in subRules.entries)
          key.toString(): value is List
              ? [for (final r in value) retarget(r)]
              : value,
      };
    }
    out['proxy-groups'] = [
      if (authorGroups is List) ...authorGroups,
      for (final name in unsafe)
        {
          'name': alias[name],
          'type': 'select',
          'proxies': [name],
        },
    ];
    return out;
  }

  // то же, что у xray: его сайты в DIRECT/REJECT/COMPATIBLE и локальные группы, его sub-rules и MATCH уходят
  CustomClashConfig withoutProviderRules() {
    final local = _localRuleTargets(map);
    final rawRules = map['rules'];
    final rawSubRules = map['sub-rules'];
    Map<String, dynamic>? nextSubRules;
    final emptySubRules = <String>{};
    if (rawSubRules is Map) {
      nextSubRules = <String, dynamic>{};
      for (final MapEntry(:key, :value) in rawSubRules.entries) {
        final name = key.toString();
        if (value is! List) {
          nextSubRules[name] = value;
          continue;
        }
        final kept = [
          for (final rule in value)
            if (!_isProviderSiteRule(rule.toString(), local, inSubRule: true))
              rule,
        ];
        if (kept.isEmpty) {
          emptySubRules.add(name);
        } else {
          nextSubRules[name] = kept;
        }
      }
      // удаляем висячие SUB-RULE и внутри других sub-rules до неподвижной точки (config.go:1113)
      var removedAny = emptySubRules.isNotEmpty;
      while (removedAny) {
        removedAny = false;
        for (final name in nextSubRules.keys.toList()) {
          final value = nextSubRules[name];
          if (value is! List) continue;
          final filtered = [
            for (final rule in value)
              if (!_referencesEmptySubRule(rule.toString(), emptySubRules))
                rule,
          ];
          if (filtered.isEmpty) {
            nextSubRules.remove(name);
            emptySubRules.add(name);
            removedAny = true;
          } else if (filtered.length != value.length) {
            nextSubRules[name] = filtered;
          }
        }
      }
    }
    List<Object?>? nextRules;
    if (rawRules is List) {
      nextRules = [
        for (final rule in rawRules)
          if (!_isProviderSiteRule(rule.toString(), local) &&
              !_referencesEmptySubRule(rule.toString(), emptySubRules))
            rule,
      ];
    }
    if (nextRules == null && nextSubRules == null) return this;
    final nextMap = Map<String, dynamic>.of(map);
    if (nextRules != null) nextMap['rules'] = nextRules;
    if (nextSubRules != null) {
      if (nextSubRules.isEmpty) {
        nextMap.remove('sub-rules');
      } else {
        nextMap['sub-rules'] = nextSubRules;
      }
    }
    final rawProviders = nextMap['rule-providers'];
    if (rawProviders is Map) {
      final referenced = _referencedRuleProviders(nextMap);
      final keptProviders = <String, dynamic>{
        for (final MapEntry(:key, :value) in rawProviders.entries)
          if (referenced.contains(key.toString())) key.toString(): value,
      };
      if (keptProviders.isEmpty) {
        nextMap.remove('rule-providers');
      } else {
        nextMap['rule-providers'] = keptProviders;
      }
    }
    return CustomClashConfig._(nextMap, primaryOverride: _primaryName);
  }

  static bool _referencesEmptySubRule(String rule, Set<String> emptySubRules) {
    if (emptySubRules.isEmpty) return false;
    final parsed = _parseRule(rule);
    return parsed != null &&
        parsed.type == 'SUB-RULE' &&
        emptySubRules.contains(parsed.target.trim());
  }

  static final _ruleSetCondition = RegExp(
    r'(^|\()\s*RULE-SET\s*,',
    caseSensitive: false,
  );

  // в имени набора бывают скобки: в простом правиле оно идёт до запятой, в логическом до парной скобки
  static String _ruleSetName(String text, RegExpMatch match) {
    final nested = match.group(1)!.isNotEmpty;
    var depth = 0;
    var end = match.end;
    for (; end < text.length; end++) {
      final c = text[end];
      if (c == ',') break;
      if (!nested) continue;
      if (c == '(') depth++;
      if (c == ')' && depth-- == 0) break;
    }
    return text.substring(match.end, end).trim();
  }

  static Set<String> _referencedRuleProviders(Map<String, dynamic> source) {
    final used = <String>{};
    void scanRule(Object? raw) {
      final text = raw.toString();
      for (final m in _ruleSetCondition.allMatches(text)) {
        final name = _ruleSetName(text, m);
        if (name.isNotEmpty) used.add(name);
      }
    }

    void scanList(Object? raw) {
      if (raw is List) {
        for (final item in raw) {
          scanRule(item);
        }
      }
    }

    scanList(source['rules']);
    final subRules = source['sub-rules'];
    if (subRules is Map) {
      for (final list in subRules.values) {
        scanList(list);
      }
    }
    final dns = source['dns'];
    if (dns is Map) {
      for (final key in const [
        'nameserver-policy',
        'proxy-server-nameserver-policy',
      ]) {
        final policy = dns[key];
        if (policy is Map) {
          for (final k in policy.keys) {
            final s = k.toString().trim();
            if (s.toLowerCase().startsWith('rule-set:')) {
              for (final part in s.substring('rule-set:'.length).split(',')) {
                final name = part.trim();
                if (name.isNotEmpty) used.add(name);
              }
            }
          }
        }
      }
      final filter = dns['fake-ip-filter'];
      if (filter is List) {
        for (final item in filter) {
          final s = item.toString().trim();
          if (s.toLowerCase().startsWith('rule-set:')) {
            for (final part in s.substring('rule-set:'.length).split(',')) {
              final name = part.trim();
              if (name.isNotEmpty) used.add(name);
            }
          } else {
            scanRule(s);
          }
        }
      }
    }
    return used;
  }

  // на коде, которого нет в geosite.dat, mihomo отказывает всему конфигу (list ru-direct not found);
  // правило заменяем по таблице или выбрасываем, как у xray, а lan у GEOIP ядро понимает без базы
  ({CustomClashConfig config, List<String> dropped}) withKnownGeo(
    GeoAssetIndex index,
  ) {
    final dropped = <String>[];
    List<Object?> clean(List<Object?> rules) {
      final out = <Object?>[];
      for (final rule in rules) {
        final text = rule.toString();
        final asn = _asnCondition.firstMatch(text);
        if (asn != null) {
          dropped.add('ip-asn:${asn.group(1)}');
          continue;
        }
        final unknown = index.isEmpty ? null : _unknownGeoIn(text, index);
        if (unknown == null) {
          out.add(rule);
          continue;
        }
        final parsed = _parseRule(text);
        final subs = geoSubstitutes(unknown, index);
        if (parsed != null && parsed.type == 'GEOSITE' && subs != null) {
          final tail = text.substring(
            text.indexOf(parsed.payload) + parsed.payload.length,
          );
          out.addAll([
            for (final s in subs)
              'GEOSITE,${s.substring('geosite:'.length)}$tail',
          ]);
        } else if (parsed != null &&
            (parsed.type == 'AND' || parsed.type == 'OR')) {
          final expanded = _expandDirectLogicGeosite(text, parsed, index);
          if (expanded != null &&
              expanded.every((r) => _unknownGeoIn(r, index) == null)) {
            out.addAll(expanded);
          } else {
            dropped.add(unknown);
          }
        } else {
          dropped.add(unknown);
        }
      }
      return out;
    }

    final out = Map<String, dynamic>.from(map);
    final rules = out['rules'];
    if (rules is List) out['rules'] = clean(rules);
    final subRules = out['sub-rules'];
    if (subRules is Map) {
      out['sub-rules'] = {
        for (final MapEntry(:key, :value) in subRules.entries)
          key.toString(): value is List ? clean(value) : value,
      };
    }
    final dns = out['dns'];
    if (dns is Map && !index.isEmpty) {
      out['dns'] = _cleanDnsGeo(dns, index, dropped, clean);
    }
    return (
      config: CustomClashConfig._(out, primaryOverride: _primaryOverride),
      dropped: dropped,
    );
  }

  static Map<String, dynamic> _cleanDnsGeo(
    Map<dynamic, dynamic> rawDns,
    GeoAssetIndex index,
    List<String> dropped,
    List<Object?> Function(List<Object?> raw) cleanRules,
  ) {
    final dns = Map<String, dynamic>.from(rawDns);
    List<String> resolveGeositeCode(String rawCode) {
      final trimmed = rawCode.trim();
      var code = trimmed.toLowerCase();
      final attr = code.indexOf('@');
      final attrSuffix = attr >= 0 ? trimmed.substring(attr) : '';
      if (attr >= 0) code = code.substring(0, attr);
      final token = 'geosite:$code';
      if (isKnownGeoToken(token, index)) return [trimmed];
      final subs = geoSubstitutes(token, index);
      if (subs != null) {
        return [
          for (final s in subs)
            '${s.substring('geosite:'.length)}$attrSuffix',
        ];
      }
      dropped.add(token);
      return const [];
    }

    Map<String, dynamic> cleanPolicy(Map<dynamic, dynamic> rawPolicy) {
      final out = <String, dynamic>{};
      for (final MapEntry(:key, :value) in rawPolicy.entries) {
        final k = key.toString().trim();
        final lower = k.toLowerCase();
        if (!lower.startsWith('geosite:')) {
          out[k] = value;
          continue;
        }
        final kept = <String>[];
        for (final part in k.substring('geosite:'.length).split(',')) {
          if (part.trim().isEmpty) continue;
          kept.addAll(resolveGeositeCode(part));
        }
        if (kept.isNotEmpty) {
          out['geosite:${kept.join(',')}'] = value;
        }
      }
      return out;
    }

    if (dns['nameserver-policy'] is Map) {
      dns['nameserver-policy'] = cleanPolicy(dns['nameserver-policy'] as Map);
    }
    if (dns['proxy-server-nameserver-policy'] is Map) {
      dns['proxy-server-nameserver-policy'] = cleanPolicy(
        dns['proxy-server-nameserver-policy'] as Map,
      );
    }

    final filterMode = dns['fake-ip-filter-mode']?.toString().toLowerCase();
    if (dns['fake-ip-filter'] is List) {
      if (filterMode == 'rule') {
        dns['fake-ip-filter'] = cleanRules(
          (dns['fake-ip-filter'] as List).cast<Object?>(),
        );
      } else {
        final cleanedFilter = <Object?>[];
        for (final item in dns['fake-ip-filter'] as List) {
          final s = item.toString().trim();
          if (s.toLowerCase().startsWith('geosite:')) {
            final kept = <String>[];
            for (final part in s.substring('geosite:'.length).split(',')) {
              if (part.trim().isEmpty) continue;
              kept.addAll(resolveGeositeCode(part));
            }
            if (kept.isNotEmpty) {
              cleanedFilter.add('geosite:${kept.join(',')}');
            }
          } else {
            cleanedFilter.add(item);
          }
        }
        dns['fake-ip-filter'] = cleanedFilter;
      }
    }

    final fbRaw = dns['fallback-filter'];
    if (fbRaw is Map) {
      final fb = Map<String, dynamic>.from(fbRaw);
      if (fb['geoip'] != false) {
        final rawCode = fb['geoip-code']?.toString().trim() ?? 'CN';
        final code = rawCode.toLowerCase();
        if (code.isNotEmpty &&
            code != 'lan' &&
            !isKnownGeoToken('geoip:$code', index)) {
          fb['geoip'] = false;
          dropped.add('geoip:$code');
        }
      }
      if (fb['geosite'] is List) {
        fb['geosite'] = [
          for (final item in fb['geosite'] as List)
            ...resolveGeositeCode(item.toString()),
        ];
      }
      dns['fallback-filter'] = fb;
    } else if (dns['enable'] == true &&
        dns['fallback'] is List &&
        (dns['fallback'] as List).isNotEmpty &&
        !isKnownGeoToken('geoip:cn', index)) {
      // без fallback-filter ядро включает geoip:cn по умолчанию (config/config.go:517-522)
      dns['fallback-filter'] = {'geoip': false};
      dropped.add('geoip:cn');
    }
    return dns;
  }

  // базы ASN мы не возим, а без неё ядро до подъёма туннеля качает её с GitHub и на отказе не берёт весь конфиг (geodata.InitASN)
  static final _asnCondition = RegExp(
    r'(?:^|\()\s*(?:SRC-)?IP-ASN\s*,\s*([^,)\s]+)',
    caseSensitive: false,
  );

  static final _geoCondition = RegExp(
    r'(?:^|\()\s*(GEOSITE|SRC-GEOIP|GEOIP)\s*,\s*([^,)\s]+)',
    caseSensitive: false,
  );

  static String? _unknownGeoIn(String rule, GeoAssetIndex index) {
    for (final m in _geoCondition.allMatches(rule)) {
      final geoip = m.group(1)!.toUpperCase().endsWith('GEOIP');
      var code = m.group(2)!.trim().toLowerCase();
      final attr = code.indexOf('@');
      if (attr >= 0) code = code.substring(0, attr);
      if (geoip && code == 'lan') continue;
      final token = '${geoip ? 'geoip' : 'geosite'}:$code';
      if (!isKnownGeoToken(token, index)) return token;
    }
    return null;
  }

  bool get hasProviderRules {
    final local = _localRuleTargets(map);
    if (_rulesOf(map).any((r) => _isProviderSiteRule(r, local))) return true;
    final subRules = map['sub-rules'];
    if (subRules is Map) {
      for (final list in subRules.values) {
        if (list is List &&
            list.any(
              (r) => _isProviderSiteRule(r.toString(), local, inSubRule: true),
            )) {
          return true;
        }
      }
    }
    return false;
  }

  static const _siteRuleTypes = {
    'DOMAIN',
    'DOMAIN-SUFFIX',
    'DOMAIN-KEYWORD',
    'DOMAIN-REGEX',
    'DOMAIN-WILDCARD',
    'GEOSITE',
    'GEOIP',
    'SRC-GEOIP',
    'IP-CIDR',
    'IP-CIDR6',
    'IP-SUFFIX',
    'IP-ASN',
    'SRC-IP-ASN',
    'RULE-SET',
  };

  static const _localTargets = {
    'DIRECT',
    'REJECT',
    'REJECT-DROP',
    'COMPATIBLE',
  };

  static List<String>? _expandDirectLogicGeosite(
    String text,
    ({String type, String payload, String target}) parsed,
    GeoAssetIndex index,
  ) {
    final payload = parsed.payload;
    if (!payload.startsWith('(') || !payload.endsWith(')')) return null;
    final inner = payload.substring(1, payload.length - 1);
    final payloadStart = text.indexOf(payload);
    if (payloadStart < 0) return null;
    final prefix = text.substring(0, payloadStart);
    final suffix = text.substring(payloadStart + payload.length);

    final clauses = <String>[];
    var i = 0;
    while (i < inner.length) {
      while (i < inner.length &&
          (inner[i] == ' ' || inner[i] == '\t' || inner[i] == ',')) {
        i++;
      }
      if (i >= inner.length) break;
      if (inner[i] != '(') return null;
      var depth = 0;
      var start = i;
      while (i < inner.length) {
        if (inner[i] == '(') depth++;
        if (inner[i] == ')' && --depth == 0) {
          i++;
          break;
        }
        i++;
      }
      if (depth != 0) return null;
      clauses.add(inner.substring(start, i));
    }
    if (clauses.isEmpty) return null;

    // раскрываем только прямых детей внешнего AND/OR, не трогая вложенные NOT/AND
    final directGeositeRe = RegExp(
      r'^\(\s*GEOSITE\s*,\s*([^,@)\s]+)(@[^,)\s]+)?\s*\)$',
      caseSensitive: false,
    );
    var branchLists = <List<String>>[[]];
    var changed = false;
    for (final clause in clauses) {
      final m = directGeositeRe.firstMatch(clause);
      if (m == null) {
        if (_unknownGeoIn(clause, index) != null) return null;
        for (final branch in branchLists) {
          branch.add(clause);
        }
        continue;
      }
      final rawCode = m.group(1)!.trim();
      final attr = m.group(2) ?? '';
      final token = 'geosite:${rawCode.toLowerCase()}';
      if (isKnownGeoToken(token, index)) {
        for (final branch in branchLists) {
          branch.add(clause);
        }
        continue;
      }
      final subs = geoSubstitutes(token, index);
      if (subs == null || subs.isEmpty) return null;
      changed = true;
      final replaced = [
        for (final s in subs) '(GEOSITE,${s.substring('geosite:'.length)}$attr)',
      ];
      if (parsed.type == 'OR') {
        for (final branch in branchLists) {
          branch.addAll(replaced);
        }
      } else {
        if (branchLists.length * replaced.length > 64) return null;
        branchLists = [
          for (final branch in branchLists)
            for (final rep in replaced) [...branch, rep],
        ];
      }
    }
    if (!changed) return null;
    return [for (final branch in branchLists) '$prefix(${branch.join(',')})$suffix'];
  }

  static Set<String> _localRuleTargets(Map<String, dynamic> source) {
    final groups = source['proxy-groups'];
    final groupsByName = <String, Map<Object?, Object?>>{
      if (groups is List)
        for (final g in groups)
          if (g is Map && (g['name']?.toString() ?? '').trim().isNotEmpty)
            g['name'].toString(): g,
    };
    final proxiesByName = <String, Map<String, dynamic>>{
      for (final p in proxiesOf(source))
        if ((p['name']?.toString() ?? '').trim().isNotEmpty)
          p['name'].toString(): p,
    };
    final out = <String>{..._localTargets};
    for (final entry in proxiesByName.entries) {
      if (_isAlwaysLocalTarget(entry.key, groupsByName, proxiesByName)) {
        out.add(entry.key.trim());
      }
    }
    for (final entry in groupsByName.entries) {
      if (_isAlwaysLocalTarget(entry.key, groupsByName, proxiesByName)) {
        out.add(entry.key.trim());
      }
    }
    return out;
  }

  // в mihomo имена узлов и групп регистрозависимы (config.go:895-910); для удаления правил берём лишь строго локальные цели
  static bool _isAlwaysLocalTarget(
    String rawName,
    Map<String, Map<Object?, Object?>> groupsByName,
    Map<String, Map<String, dynamic>> proxiesByName, [
    Set<String>? seen,
  ]) {
    final trimmed = rawName.trim();
    if (_localTargets.contains(trimmed)) return true;
    final proxy = proxiesByName[rawName] ??
        proxiesByName.entries
            .where((e) => e.key.trim() == trimmed)
            .map((e) => e.value)
            .firstOrNull;
    if (proxy != null) {
      final type = proxy['type']?.toString().trim().toLowerCase() ?? '';
      return const {'direct', 'reject', 'reject-drop', 'dns', 'compatible'}
          .contains(type);
    }
    final groupEntry = groupsByName.containsKey(rawName)
        ? MapEntry(rawName, groupsByName[rawName]!)
        : groupsByName.entries
              .where((e) => e.key.trim() == trimmed)
              .firstOrNull;
    if (groupEntry == null) return false;
    final visited = seen ?? <String>{};
    if (!visited.add(groupEntry.key)) return true;
    final group = groupEntry.value;
    if (_coreFillsGroup(group.cast<String, dynamic>())) return false;
    final members = group['proxies'] is List
        ? [for (final m in group['proxies'] as List) m.toString()]
        : const <String>[];
    return members.isNotEmpty &&
        members.every(
          (m) => _isAlwaysLocalTarget(m, groupsByName, proxiesByName, {
            ...visited,
          }),
        );
  }

  static final _logicSubRuleType = RegExp(r'\(\s*([A-Z0-9-]+)\s*,');

  static bool _isAllIpv6Prefix(String payload) {
    final trimmed = payload.trim();
    if (trimmed == '::/0' || trimmed == '::0/0') return true;
    final slash = trimmed.indexOf('/');
    if (slash < 0 || trimmed.substring(slash + 1) != '0') return false;
    final addr = InternetAddress.tryParse(trimmed.substring(0, slash));
    return addr != null && addr.type == InternetAddressType.IPv6;
  }

  static bool _isProviderSiteRule(
    String rule,
    Set<String> local, {
    bool inSubRule = false,
  }) {
    final parsed = _parseRule(rule);
    if (parsed == null) return false;
    final targetIsLocal = local.contains(parsed.target.trim());
    if (parsed.type == 'MATCH') return !inSubRule || targetIsLocal;
    if (parsed.type == 'IP-CIDR' || parsed.type == 'IP-CIDR6') {
      final p = parsed.payload.trim();
      final isAll = p == '0.0.0.0/0' || _isAllIpv6Prefix(p);
      if (isAll) return !inSubRule || targetIsLocal;
    }
    if (!targetIsLocal) return false;
    if (_siteRuleTypes.contains(parsed.type)) return true;
    if (const {'AND', 'OR', 'NOT'}.contains(parsed.type)) {
      final payload = parsed.payload.toUpperCase();
      return _logicSubRuleType
          .allMatches(payload)
          .any((m) => _siteRuleTypes.contains(m.group(1)));
    }
    return false;
  }

  // у AND, OR, NOT и SUB-RULE условие в скобках со своими запятыми, цель после закрывающей
  static ({String type, String payload, String target})? _parseRule(
    String rule, {
    Set<String> knownTargets = const {},
  }) {
    String resolveTarget(String tail) {
      final trimmed = tail.trim();
      if (knownTargets.contains(trimmed)) return trimmed;
      for (final known in knownTargets) {
        if (known.trim() == trimmed) return known;
      }
      final first = trimmed.split(',').first.trim();
      if (knownTargets.contains(first)) return first;
      for (final known in knownTargets) {
        if (known.trim() == first) return known;
      }
      return first;
    }

    final text = rule.trim();
    final comma = text.indexOf(',');
    if (comma < 0) return null;
    final type = text.substring(0, comma).trim().toUpperCase();
    var rest = text.substring(comma + 1).trimLeft();
    if (type == 'MATCH') {
      return (type: type, payload: '', target: resolveTarget(rest));
    }
    // в регулярке свои запятые ({1,3}), ядро берёт цель последней (ParseRulePayload)
    if (const {
      'DOMAIN-REGEX',
      'PROCESS-NAME-REGEX',
      'PROCESS-PATH-REGEX',
    }.contains(type)) {
      final last = rest.lastIndexOf(',');
      if (last < 0) return null;
      return (
        type: type,
        payload: rest.substring(0, last),
        target: resolveTarget(rest.substring(last + 1)),
      );
    }
    final String payload;
    if (rest.startsWith('(')) {
      var depth = 0;
      var end = -1;
      for (var i = 0; i < rest.length; i++) {
        if (rest[i] == '(') depth++;
        if (rest[i] == ')' && --depth == 0) {
          end = i;
          break;
        }
      }
      if (end < 0) return null;
      payload = rest.substring(0, end + 1);
      rest = rest.substring(end + 1).trimLeft();
      if (!rest.startsWith(',')) return null;
      rest = rest.substring(1);
    } else {
      final next = rest.indexOf(',');
      if (next < 0) return null;
      payload = rest.substring(0, next);
      rest = rest.substring(next + 1);
    }
    return (type: type, payload: payload, target: resolveTarget(rest));
  }

  static final _processCondition = RegExp(
    r'(?:^|\()\s*(?:PROCESS-[A-Z-]+|UID)\s*,',
    caseSensitive: false,
  );

  static bool _hasProcessRules(Map<String, dynamic> map) {
    final subRules = map['sub-rules'];
    return [
      ..._rulesOf(map),
      if (subRules is Map)
        for (final list in subRules.values)
          if (list is List) ...list.map((r) => r.toString()),
    ].any(_processCondition.hasMatch);
  }

  static List<String> _rulesOf(Map<String, dynamic> map) {
    final raw = map['rules'];
    if (raw is! List) return const [];
    return [for (final rule in raw) rule.toString()];
  }

  static bool _isTerminalMatchRule(String rule) {
    final parsed = _parseRule(rule);
    if (parsed == null || parsed.type != 'MATCH') return false;
    final upper = parsed.target.trim().toUpperCase();
    // в tunnel.go:679 на верхнем уровне пропускает только Pass (PASS-RULE работает лишь в sub-rules)
    return upper != 'PASS';
  }

  // своего MATCH не добавляем: без авторского ядро само шлёт в DIRECT, это его решение
  static List<String> _mergeRules({
    required List<String> authorRules,
    required List<String> prepend,
    required List<String> append,
  }) {
    final matchIndex = authorRules.indexWhere(_isTerminalMatchRule);
    if (matchIndex < 0) {
      return [...prepend, ...authorRules, ...append];
    }
    return [
      ...prepend,
      ...authorRules.take(matchIndex),
      ...append,
      ...authorRules.skip(matchIndex),
    ];
  }
}

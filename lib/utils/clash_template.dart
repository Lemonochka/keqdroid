import 'dart:convert';

import '../models/app_settings.dart';
import '../models/server_item.dart';
import '../tunnel/vpn_backend.dart';
import 'core_config_guard.dart';
import 'custom_clash_config.dart';
import 'multi_ping_config.dart';
import 'vpn_core_support.dart';

enum ClashMemberKind { node, group, direct, block, other }

// шаблон написан для mihomo: его серверы исполняет mihomo при любом ядре в настройках, как готовый конфиг Clash.
// "Не учитывать правила провайдера" выключает шаблон целиком, как и профиль от провайдера, и ядро снова из настроек
bool clashTemplateApplies(AppSettings settings) =>
    !settings.ignoreProviderRules && mihomoShipsHere;

// серверы, которые подключение отдаст шаблону: пинг и показ настроек обязаны решать ядро так же
Set<String> templateServerIds(
  Iterable<ServerItem> servers,
  AppSettings settings,
  String? Function(String subscriptionId) templateOf,
) {
  if (!clashTemplateApplies(settings)) return const {};
  final parsed = <String, ClashTemplate?>{};
  final ids = <String>{};
  for (final server in servers) {
    final sub = server.subscriptionId;
    if (sub == null) continue;
    final template = parsed.putIfAbsent(sub, () {
      final raw = templateOf(sub);
      return raw == null ? null : ClashTemplate.fromBody(raw);
    });
    if (template?.nodeFor(server) != null) ids.add(server.id);
  }
  return ids;
}

// ядро сервера так, как его решит подключение: сервер, взятый шаблоном, идёт через mihomo
VpnBackendChoice serverBackendChoice(
  ServerItem server, {
  required String preference,
  required bool viaTemplate,
}) {
  if (!viaTemplate) {
    return resolveVpnBackend(
      config: server.config,
      preference: preference,
      mihomoAvailable: mihomoShipsHere,
    );
  }
  return (
    backend: VpnBackend.mihomo,
    format: ServerFormat.clashYaml,
    skip: preferredBackend(preference) == VpnBackend.mihomo
        ? null
        : VpnCoreSkip.clashTemplate,
  );
}

String? templatedSessionConfig({
  required ServerItem server,
  required String? template,
  required AppSettings settings,
  Map<String, String> choices = const {},
}) {
  if (!clashTemplateApplies(settings) || template == null) return null;
  final parsed = ClashTemplate.fromBody(template);
  final node = parsed?.nodeFor(server);
  if (parsed == null || node == null) return null;
  return parsed.sessionConfig(node: node, choices: choices);
}

class ClashTemplateGroup {
  const ClashTemplateGroup({
    required this.name,
    required this.members,
    required this.fromProviders,
    this.defaultSelected,
  });

  final String name;
  final List<String> members;

  // состав из proxy-providers знает только запущенный mihomo
  final bool fromProviders;
  final String? defaultSelected;
}

// без групп select шаблон не храним: подписка работает как раньше
class ClashTemplate {
  ClashTemplate._(this.config, this.mainGroup, this.groups);

  final CustomClashConfig config;

  // цель MATCH: в ней выбирают нажатием на сервер
  final String mainGroup;

  final List<ClashTemplateGroup> groups;

  late final Set<String> _proxyNames = {
    for (final p in config.proxies)
      if ((p['name']?.toString() ?? '').isNotEmpty) p['name'].toString(),
  };

  static const _maxBodyCache = 8;
  static final _bodyCache = <String, ClashTemplate?>{};

  static ClashTemplate? fromBody(String body) {
    if (_bodyCache.containsKey(body)) return _bodyCache[body];
    if (!CustomClashConfig.looksLikeClash(body)) return null;
    final config = CustomClashConfig.tryParse(body.trim());
    final parsed = config == null ? null : _of(config);
    if (_bodyCache.length >= _maxBodyCache) {
      _bodyCache.remove(_bodyCache.keys.first);
    }
    _bodyCache[body] = parsed;
    return parsed;
  }

  String encode() => config.encode();

  static const _builtins = {
    'DIRECT',
    'REJECT',
    'REJECT-DROP',
    'PASS',
    'PASS-RULE',
    'COMPATIBLE',
  };

  static bool _isBuiltin(String name, Iterable<String> groupNames) {
    final trimmed = name.trim();
    if (_builtins.contains(trimmed.toUpperCase())) return true;
    if (trimmed == 'GLOBAL') {
      return !groupNames.any((g) => g.trim() == 'GLOBAL');
    }
    return false;
  }

  static ClashTemplate? _of(CustomClashConfig config) {
    final nodes = [
      for (final p in config.proxies)
        if ((p['name']?.toString() ?? '').isNotEmpty &&
            CustomClashConfig.serverOf(p).address.isNotEmpty)
          p['name'].toString(),
    ];
    if (nodes.isEmpty) return null;
    final allProxies = [
      for (final p in config.proxies)
        if ((p['name']?.toString() ?? '').isNotEmpty) p['name'].toString(),
    ]..sort();
    final raw = config.map['proxy-groups'];
    if (raw is! List) return null;
    final byName = <String, Map<String, dynamic>>{
      for (final g in raw)
        if (g is Map && (g['name']?.toString() ?? '').isNotEmpty)
          g['name'].toString(): g.cast<String, dynamic>(),
    };
    if (byName.isEmpty) return null;
    final typeByName = <String, String>{
      'DIRECT': 'Direct',
      'REJECT': 'Reject',
      'REJECT-DROP': 'RejectDrop',
      'PASS': 'Pass',
      'PASS-RULE': 'PassRule',
      'COMPATIBLE': 'Compatible',
      for (final p in config.proxies)
        if ((p['name']?.toString() ?? '').isNotEmpty)
          p['name'].toString(): p['type']?.toString() ?? '',
      for (final MapEntry(key: name, value: g) in byName.entries)
        name: g['type']?.toString() ?? '',
    };
    // на relay и незнакомом типе ядро отказало бы всему шаблону, а узлами подписка работает (outboundgroup/parser.go)
    if (byName.values.any(
      (g) => !_groupTypes.contains(g['type']?.toString()),
    )) {
      return null;
    }

    final hopOnlyGroups = config.hopGroups;

    bool isValidMainGroup(String name, [Set<String>? seen]) {
      if (hopOnlyGroups.contains(name)) return false;
      final g = byName[name];
      if (g == null) return false;
      final visited = seen ?? <String>{};
      if (!visited.add(name)) return false;
      bool isNonProxyMember(String m) {
        final trimmed = m.trim();
        if (trimmed.isEmpty) return true;
        if (_isBuiltin(trimmed, byName.keys)) return true;
        final t = (typeByName[m] ?? typeByName[trimmed] ?? '').toLowerCase();
        if (const {
          'direct',
          'reject',
          'reject-drop',
          'rejectdrop',
          'dns',
          'compatible',
          'pass',
          'passrule',
          'rematch',
        }.contains(t)) {
          return true;
        }
        if (byName.containsKey(m)) return !isValidMainGroup(m, {...visited});
        return false;
      }

      final members = _members(g, allProxies, typeByName);
      final gType = g['type']?.toString().trim().toLowerCase() ?? '';
      if (gType == 'select') {
        final def = g['default-selected']?.toString();
        final initial =
            def != null && def.isNotEmpty && members.contains(def)
            ? def
            : members.firstOrNull;
        if (initial != null && isNonProxyMember(initial)) return false;
      }
      final gFromProviders =
          _isSet(g['use']) ||
          _isSet(g['include-all']) ||
          _isSet(g['include-all-providers']);
      if (!gFromProviders &&
          (members.isEmpty || members.every(isNonProxyMember))) {
        return false;
      }
      return true;
    }

    final matched = _matchTarget(config.map['rules'], byName.keys);
    String main;
    if (matched != null &&
        byName.containsKey(matched) &&
        isValidMainGroup(matched)) {
      main = matched;
    } else {
      final candidate =
          byName.keys.where((k) => isValidMainGroup(k)).firstOrNull ??
          byName.keys.where((k) => !hopOnlyGroups.contains(k)).firstOrNull;
      if (candidate == null) return null;
      main = candidate;
    }

    final groups = <ClashTemplateGroup>[];
    for (final MapEntry(key: name, value: g) in byName.entries) {
      if (name == main || g['type']?.toString() != 'select') continue;
      if (_isSet(g['hidden'])) continue;
      final fromProviders =
          _isSet(g['use']) ||
          _isSet(g['include-all']) ||
          _isSet(g['include-all-providers']);
      final members = _members(g, allProxies, typeByName);
      if (members.length < 2 && !fromProviders) continue;
      final def = g['default-selected']?.toString();
      groups.add(
        ClashTemplateGroup(
          name: name,
          members: members,
          fromProviders: fromProviders,
          defaultSelected:
              def != null &&
                  def.isNotEmpty &&
                  (members.contains(def) || fromProviders)
              ? def
              : null,
        ),
      );
    }
    if (groups.isEmpty) return null;
    // нажатый сервер ставится в главную сам, но группы в ней (Public у Moondrop) иначе не выбрать ничем
    final mainGroup = byName[main]!;
    final mainMembers = _members(mainGroup, allProxies, typeByName);
    if (mainMembers.any((m) => m != main && byName.containsKey(m))) {
      final mainDef = mainGroup['default-selected']?.toString();
      final mainFromProviders =
          _isSet(mainGroup['use']) ||
          _isSet(mainGroup['include-all']) ||
          _isSet(mainGroup['include-all-providers']);
      groups.insert(
        0,
        ClashTemplateGroup(
          name: main,
          members: mainMembers,
          fromProviders: mainFromProviders,
          defaultSelected:
              mainDef != null &&
                  mainDef.isNotEmpty &&
                  (mainMembers.contains(mainDef) || mainFromProviders)
              ? mainDef
              : null,
        ),
      );
    }
    return ClashTemplate._(config, main, groups);
  }

  static const _groupTypes = {'select', 'url-test', 'fallback', 'load-balance'};

  static bool _isSet(Object? value) =>
      value != null &&
      value != false &&
      !(value is List && value.isEmpty) &&
      !const {'', '0', 'false'}.contains(value.toString().toLowerCase());

  static String? _matchTarget(Object? rules, Iterable<String> groupNames) {
    if (rules is! List) return null;
    for (final rule in rules) {
      final text = rule.toString();
      final comma = text.indexOf(',');
      if (comma < 0) continue;
      if (text.substring(0, comma).trim().toUpperCase() != 'MATCH') continue;
      final rest = text.substring(comma + 1).trim();
      if (rest.isEmpty) continue;
      final firstPart = rest.split(',').first.trim();
      final upper = firstPart.toUpperCase();
      if (upper == 'PASS' || upper == 'PASS-RULE') continue;
      for (final g in groupNames) {
        if (g == rest || g.trim() == rest) return g;
      }
      for (final g in groupNames) {
        if (g == firstPart || g.trim() == firstPart) return g;
      }
      return firstPart;
    }
    return null;
  }

  // как ядро (adapter/outboundgroup/parser.go и groupbase.go): свои пункты, потом узлы по filter,
  // затем отсев по exclude-filter и exclude-type
  static List<String> _members(
    Map<String, dynamic> g,
    List<String> allProxies,
    Map<String, String> typeByName,
  ) {
    final out = <String>[
      for (final m in (g['proxies'] is List ? g['proxies'] as List : const []))
        m.toString(),
    ];
    if (_isSet(g['include-all']) || _isSet(g['include-all-proxies'])) {
      final filter = MultiPingConfig.tryCompileBacktickRegexps(
        g['filter']?.toString() ?? '',
      );
      out.addAll(
        filter == null
            ? allProxies
            : allProxies.where((p) => filter.any((r) => r.hasMatch(p))),
      );
    }
    final exclude = MultiPingConfig.tryCompileBacktickRegexps(
      g['exclude-filter']?.toString() ?? '',
    );
    final excludeTypes = MultiPingConfig.parseExcludeTypes(
      g['exclude-type']?.toString() ?? '',
    );
    final seen = <String>{};
    return [
      for (final m in out)
        if (seen.add(m) &&
            !(exclude?.any((r) => r.hasMatch(m)) ?? false) &&
            !MultiPingConfig.matchesMihomoExcludeType(
              typeByName[m] ?? m,
              excludeTypes,
            ))
          m,
    ];
  }

  ClashMemberKind kindOf(String member) {
    final upper = member.toUpperCase();
    if (upper == 'DIRECT') return ClashMemberKind.direct;
    if (upper == 'REJECT' || upper == 'REJECT-DROP') {
      return ClashMemberKind.block;
    }
    if (_proxyNames.contains(member)) {
      return ClashMemberKind.node;
    }
    final raw = config.map['proxy-groups'];
    if (raw is List &&
        raw.any((g) => g is Map && g['name']?.toString() == member)) {
      return ClashMemberKind.group;
    }
    return ClashMemberKind.other;
  }

  String? groupType(String name) {
    final raw = config.map['proxy-groups'];
    if (raw is! List) return null;
    for (final g in raw) {
      if (g is Map && g['name']?.toString() == name) {
        return g['type']?.toString();
      }
    }
    return null;
  }

  // url-test и fallback ядро умеет держать на одном узле (URLTest.Set), пока тот жив
  bool pinnable(String group) =>
      const {'url-test', 'fallback'}.contains(groupType(group));

  // группа (или DIRECT автора), которую выбрали в главной вместо нажатого сервера
  String? mainChoice(Map<String, String> choices) {
    final chosen = choices[mainGroup];
    if (chosen == null || chosen == mainGroup) return null;
    if (const {
      ClashMemberKind.node,
      ClashMemberKind.other,
    }.contains(kindOf(chosen))) {
      return null;
    }
    final main = groups.where((g) => g.name == mainGroup).firstOrNull;
    return main != null && main.members.contains(chosen) ? chosen : null;
  }

  bool isRuleTarget(String group) {
    final subRules = config.map['sub-rules'];
    final rawGroups = config.map['proxy-groups'];
    final knownGroups = <String>{
      if (rawGroups is List)
        for (final g in rawGroups)
          if (g is Map && (g['name']?.toString() ?? '').isNotEmpty)
            g['name'].toString(),
    };
    final lists = [
      config.map['rules'],
      if (subRules is Map) ...subRules.values,
    ];
    for (final list in lists) {
      if (list is! List) continue;
      for (final rule in list) {
        final target = _ruleTarget(rule.toString(), knownGroups);
        if (target == group || target?.trim() == group.trim()) return true;
      }
    }
    return false;
  }

  // AND,((NETWORK,UDP),(DST-PORT,443)),REJECT: запятые внутри скобок цель не делят
  static String? _ruleTarget(String rule, [Set<String> knownGroups = const {}]) {
    String resolveTail(String tail) {
      final trimmed = tail.trim();
      for (final g in knownGroups) {
        if (g == trimmed || g.trim() == trimmed) return g;
      }
      final first = trimmed.split(',').first.trim();
      for (final g in knownGroups) {
        if (g == first || g.trim() == first) return g;
      }
      return first;
    }

    final trimmed = rule.trim();
    final firstComma = trimmed.indexOf(',');
    if (firstComma < 0) return null;
    final type = trimmed.substring(0, firstComma).trim().toUpperCase();
    var rest = trimmed.substring(firstComma + 1).trimLeft();
    if (type == 'MATCH') return resolveTail(rest);
    if (const {
      'DOMAIN-REGEX',
      'PROCESS-NAME-REGEX',
      'PROCESS-PATH-REGEX',
    }.contains(type)) {
      final last = rest.lastIndexOf(',');
      return last < 0 ? null : resolveTail(rest.substring(last + 1));
    }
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
      rest = rest.substring(end + 1).trimLeft();
      if (!rest.startsWith(',')) return null;
      return resolveTail(rest.substring(1));
    }
    final nextComma = rest.indexOf(',');
    if (nextComma < 0) return null;
    return resolveTail(rest.substring(nextComma + 1));
  }

  // в какой группе её выбирают, если правила на неё не ведут
  String? parentOf(String group) {
    for (final g in groups) {
      if (g.name != group && g.members.contains(group)) return g.name;
    }
    return null;
  }

  String? currentOf(ClashTemplateGroup group, Map<String, String> choices) {
    if (group.name == mainGroup) return mainChoice(choices);
    final chosen = choices[group.name];
    if (chosen != null &&
        (group.members.contains(chosen) || group.fromProviders)) {
      return chosen;
    }
    return group.defaultSelected ?? group.members.firstOrNull;
  }

  // правленный руками сервер исполняется как правлен, мимо шаблона
  String? nodeFor(ServerItem server) {
    if (server.configOverridden) return null;
    final names = _proxyNames;
    final single = server.protocol == 'clash'
        ? server.clashConfig?.proxies.firstOrNull
        : null;
    final own = single != null
        ? single['name']?.toString()
        : server.derivedName;
    if (own != null && names.contains(own)) return own;
    // ссылка несёт имя обрезанным, а у провайдера бывает пробел по краю (Германия, 02.11.2026)
    final trimmed = [
      for (final name in names)
        if (own != null && name.trim() == own.trim()) name,
    ];
    if (trimmed.length == 1) return trimmed.single;
    final byAddress = [
      for (final p in config.proxies)
        if (CustomClashConfig.serverOf(p).address == server.address &&
            CustomClashConfig.serverOf(p).port == server.port)
          p['name'].toString(),
    ];
    return byAddress.length == 1 ? byAddress.single : null;
  }

  // выбор передаём порядком: select без выбора берёт первый пункт (selector.go), а store-selected выключен,
  // иначе cache.db вернул бы прошлый выбор поверх сделанного без подключения
  String sessionConfig({
    required String node,
    Map<String, String> choices = const {},
  }) {
    final out = (jsonDecode(config.encode()) as Map).cast<String, dynamic>();
    final proxies = [...(out['proxies'] as List)];
    final at = proxies.indexWhere(
      (p) => p is Map && p['name']?.toString() == node,
    );
    // первый узел шаблона генератор берёт сервером сессии, и его адрес идёт напрямую
    if (at > 0) proxies.insert(0, proxies.removeAt(at));
    out['proxies'] = proxies;

    final groups = [
      for (final g in (out['proxy-groups'] as List))
        if (g is Map) g.cast<String, dynamic>(),
    ];
    final proxiesByName = <String, Map<String, dynamic>>{
      for (final p in proxies)
        if (p is Map && (p['name']?.toString() ?? '').isNotEmpty)
          p['name'].toString(): p.cast<String, dynamic>(),
    };
    final groupsByName = <String, Map<String, dynamic>>{
      for (final g in groups)
        if ((g['name']?.toString() ?? '').isNotEmpty) g['name'].toString(): g,
    };
    final known = {
      ..._builtins,
      ...proxiesByName.keys,
      ...groupsByName.keys,
    };

    bool createsCycle(String targetGroup, String candidate) {
      if (targetGroup.isEmpty || candidate.isEmpty) return false;
      if (targetGroup == candidate) return true;
      final reachableMembers = <String>{};
      final memberQueue = <String>[candidate];
      while (memberQueue.isNotEmpty) {
        final cur = memberQueue.removeLast();
        if (cur == targetGroup) return true;
        if (!reachableMembers.add(cur)) continue;
        final g = groupsByName[cur];
        if (g != null) {
          if (g['proxies'] is List) {
            for (final m in g['proxies'] as List) {
              memberQueue.add(m.toString());
            }
          }
          for (final k in const ['default-selected', 'empty-fallback']) {
            final v = g[k]?.toString() ?? '';
            if (v.isNotEmpty) memberQueue.add(v);
          }
        }
      }
      final dialVisited = <String>{};
      final dialQueue = <String>[
        for (final name in reachableMembers)
          if (proxiesByName[name]?['dialer-proxy']?.toString()
              case final String dp when dp.isNotEmpty)
            dp,
      ];
      while (dialQueue.isNotEmpty) {
        final cur = dialQueue.removeLast();
        if (cur == targetGroup) return true;
        if (!dialVisited.add(cur)) continue;
        final p = proxiesByName[cur];
        if (p != null) {
          final dp = p['dialer-proxy']?.toString() ?? '';
          if (dp.isNotEmpty) dialQueue.add(dp);
        }
        final g = groupsByName[cur];
        if (g != null) {
          if (g['proxies'] is List) {
            for (final m in g['proxies'] as List) {
              dialQueue.add(m.toString());
            }
          }
          for (final k in const ['default-selected', 'empty-fallback']) {
            final v = g[k]?.toString() ?? '';
            if (v.isNotEmpty) dialQueue.add(v);
          }
        }
      }
      return false;
    }

    // в proxies узел из proxy-providers роняет parser.go, а default-selected mihomo ищет уже вместе с провайдерами
    void prefer(Map<String, dynamic> g, String member) {
      final gName = g['name']?.toString() ?? '';
      if (createsCycle(gName, member)) return;
      final fromProviders =
          _isSet(g['use']) ||
          _isSet(g['include-all']) ||
          _isSet(g['include-all-providers']);
      if (!known.contains(member)) {
        if (fromProviders && member.isNotEmpty) {
          g['default-selected'] = member;
        }
        return;
      }
      final rest = [
        for (final m
            in (g['proxies'] is List ? g['proxies'] as List : const []))
          if (m.toString() != member) m,
      ];
      g['proxies'] = [member, ...rest];
      if ((fromProviders || _isSet(g['filter'])) &&
          g['type']?.toString() == 'select') {
        g['default-selected'] = member;
      } else {
        g.remove('default-selected');
      }
    }

    final main = groups.firstWhere((g) => g['name']?.toString() == mainGroup);
    // всё остальное идёт через сервер, который выбрали, даже если у автора тут автовыбор
    main['type'] = 'select';
    main.remove('exclude-filter');
    main.remove('exclude-type');
    prefer(main, mainChoice(choices) ?? node);
    for (final MapEntry(key: name, value: member) in choices.entries) {
      if (name == mainGroup) continue;
      for (final g in groups) {
        if (g['name']?.toString() == name &&
            g['type']?.toString() == 'select') {
          prefer(g, member);
        }
      }
    }
    groups
      ..remove(main)
      ..insert(0, main);
    out['proxy-groups'] = groups;

    final nodeNames = {
      for (final p in proxies)
        if (p is Map &&
            CustomClashConfig.serverOf(
              p.cast<String, dynamic>(),
            ).address.isNotEmpty)
          p['name']?.toString() ?? '',
    }..remove('');
    final groupNames = groupsByName.keys.toSet();
    final allProxyNames = [
      for (final p in proxies)
        if (p is Map && (p['name']?.toString() ?? '').isNotEmpty)
          p['name'].toString(),
    ]..sort();
    final sessionTypes = <String, String>{
      'DIRECT': 'Direct',
      'REJECT': 'Reject',
      'REJECT-DROP': 'RejectDrop',
      'PASS': 'Pass',
      'PASS-RULE': 'PassRule',
      'COMPATIBLE': 'Compatible',
      for (final p in proxies)
        if (p is Map && (p['name']?.toString() ?? '').isNotEmpty)
          p['name'].toString(): p['type']?.toString() ?? '',
      for (final g in groups)
        if ((g['name']?.toString() ?? '').isNotEmpty)
          g['name'].toString(): g['type']?.toString() ?? '',
    };

    String? findGroupKey(String rawTarget) {
      if (groupsByName.containsKey(rawTarget)) return rawTarget;
      final trimmed = rawTarget.trim();
      for (final k in groupNames) {
        if (k.trim() == trimmed) return k;
      }
      return null;
    }

    bool reachesAnyProxy(String rawTarget, [Set<String>? seen]) {
      final trimmed = rawTarget.trim();
      if (trimmed.isEmpty || _isBuiltin(trimmed, groupNames)) return false;
      if (nodeNames.contains(rawTarget) ||
          nodeNames.contains(trimmed) ||
          nodeNames.any((n) => n.trim() == trimmed)) {
        return true;
      }
      final gKey = findGroupKey(rawTarget);
      if (gKey == null) return false;
      final visited = seen ?? <String>{};
      if (!visited.add(gKey)) return false;
      final g = groupsByName[gKey]!;
      if (_isSet(g['use']) || _isSet(g['include-all-providers'])) return true;
      final members = _members(g, allProxyNames, sessionTypes);
      return members.any((m) => reachesAnyProxy(m, {...visited}));
    }

    if (out['rules'] is List) {
      final rawRules = out['rules'] as List;
      final subRules = out['sub-rules'];
      final reachableSubRules = <String>{};
      if (subRules is Map) {
        final queue = <String>[
          for (final r in rawRules) r.toString(),
        ];
        while (queue.isNotEmpty) {
          final text = queue.removeLast().trim();
          final firstComma = text.indexOf(',');
          if (firstComma < 0 ||
              text.substring(0, firstComma).trim().toUpperCase() !=
                  'SUB-RULE') {
            continue;
          }
          final rest = text.substring(firstComma + 1).trimLeft();
          if (!rest.startsWith('(')) continue;
          var depth = 0;
          var end = -1;
          for (var i = 0; i < rest.length; i++) {
            if (rest[i] == '(') depth++;
            if (rest[i] == ')' && --depth == 0) {
              end = i;
              break;
            }
          }
          if (end < 0) continue;
          final tail = rest.substring(end + 1).trimLeft();
          if (!tail.startsWith(',')) continue;
          final name = tail.substring(1).split(',').first.trim();
          if (name.isEmpty || !reachableSubRules.add(name)) continue;
          final list = subRules[name];
          if (list is List) {
            queue.addAll(list.map((e) => e.toString()));
          }
        }
      }
      final hasNonMatchProxyRule = [
        for (final r in rawRules)
          if (!r.toString().trimLeft().toUpperCase().startsWith('MATCH'))
            r.toString(),
        if (subRules is Map)
          for (final name in reachableSubRules)
            if (subRules[name] is List)
              for (final r in subRules[name] as List)
                if (!r.toString().trimLeft().toUpperCase().startsWith('MATCH'))
                  r.toString(),
      ].any((ruleText) {
        final t = _ruleTarget(ruleText, groupNames);
        return t != null && reachesAnyProxy(t);
      });

      out['rules'] = [
        for (final rawRule in rawRules)
          () {
            final text = rawRule.toString();
            final comma = text.indexOf(',');
            if (comma < 0 ||
                text.substring(0, comma).trim().toUpperCase() != 'MATCH') {
              return rawRule;
            }
            final target = text.substring(comma + 1).trim();
            final first = target.split(',').first.trim();
            final upperFirst = first.toUpperCase();
            if (upperFirst == 'PASS') {
              return rawRule;
            }
            final matchedGroup = findGroupKey(target) ?? findGroupKey(first);
            final pointsToGroup = matchedGroup != null;
            final pointsToNode =
                nodeNames.contains(target) ||
                nodeNames.contains(first) ||
                nodeNames.any((n) => n.trim() == target || n.trim() == first);
            final isBuiltinTarget = _isBuiltin(first, groupNames);
            if ((!pointsToGroup && pointsToNode) ||
                (!pointsToGroup && !isBuiltinTarget) ||
                (isBuiltinTarget && !hasNonMatchProxyRule) ||
                (pointsToGroup &&
                    matchedGroup != mainGroup &&
                    (!reachesAnyProxy(matchedGroup) ||
                        (!hasNonMatchProxyRule &&
                            !choices.containsKey(matchedGroup))))) {
              return 'MATCH,$mainGroup';
            }
            return rawRule;
          }(),
      ];
    }

    final profile = out['profile'];
    out['profile'] = {
      if (profile is Map) ...profile.cast<String, dynamic>(),
      'store-selected': false,
    };
    CoreConfigGuard.stripMihomoDeniedKeys(out);
    return const JsonEncoder.withIndent('  ').convert(out);
  }
}

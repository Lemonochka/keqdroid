import 'dart:convert';

typedef PingProbe = ({String id, String configJson, int port});

abstract final class MultiPingConfig {
  static String mergeXray(List<PingProbe> probes) {
    if (probes.isEmpty) throw ArgumentError('no probes');

    final inbounds = <Map<String, dynamic>>[];
    final outbounds = <Map<String, dynamic>>[];
    final rules = <Map<String, dynamic>>[];
    Map<String, dynamic>? dns;
    String domainStrategy = 'AsIs';

    for (var i = 0; i < probes.length; i++) {
      final probe = probes[i];
      final config = jsonDecode(probe.configJson) as Map<String, dynamic>;
      final suffix = '-$i';

      dns = _mergeXrayDns(dns, config['dns']);
      final routing = config['routing'] as Map<String, dynamic>?;
      if (i == 0 && routing?['domainStrategy'] is String) {
        domainStrategy = routing!['domainStrategy'] as String;
      }

      final renamed = <String, String>{};
      final probeInbounds = <Map<String, dynamic>>[];
      for (final raw in (config['inbounds'] as List? ?? const [])) {
        final inbound = Map<String, dynamic>.from(raw as Map);
        final tag = inbound['tag']?.toString();
        if (tag != null) {
          renamed[tag] = '$tag$suffix';
          inbound['tag'] = '$tag$suffix';
        }
        inbound['port'] = probe.port;
        probeInbounds.add(inbound);
      }
      final probeOutbounds = <Map<String, dynamic>>[];
      final rawOutbounds = config['outbounds'] as List? ?? const [];
      for (var j = 0; j < rawOutbounds.length; j++) {
        final outbound = Map<String, dynamic>.from(rawOutbounds[j] as Map);
        final tag = outbound['tag']?.toString().trim() ?? '';
        if (tag.isNotEmpty) {
          renamed[tag] = '$tag$suffix';
          outbound['tag'] = '$tag$suffix';
        } else {
          outbound['tag'] = 'untagged-$j$suffix';
        }
        probeOutbounds.add(outbound);
      }
      // вторым проходом: dialerProxy ссылается на соседний тег, и карта имён к этому моменту должна быть полной
      for (final outbound in probeOutbounds) {
        _renameDialerProxies(outbound, renamed);
      }
      outbounds.addAll(probeOutbounds);

      final inboundTags = [
        for (final inbound in probeInbounds) inbound['tag'].toString(),
      ];
      inbounds.addAll(probeInbounds);

      for (final raw in (routing?['rules'] as List? ?? const [])) {
        final rule = Map<String, dynamic>.from(raw as Map);
        final outboundTag = rule['outboundTag']?.toString();
        if (outboundTag != null && renamed.containsKey(outboundTag)) {
          rule['outboundTag'] = renamed[outboundTag];
        }
        final ruleInbounds = rule['inboundTag'];
        if (ruleInbounds is List) {
          rule['inboundTag'] = [
            for (final tag in ruleInbounds) renamed[tag.toString()] ?? tag,
          ];
        } else {
          // без inboundTag правило действовало бы на все пробы разом
          rule['inboundTag'] = inboundTags;
        }
        rules.add(rule);
      }
    }

    return jsonEncode({
      'log': {'loglevel': 'none'},
      'dns': ?dns,
      'inbounds': inbounds,
      'outbounds': outbounds,
      'routing': {'domainStrategy': domainStrategy, 'rules': rules},
    });
  }

  static Map<String, dynamic>? _mergeXrayDns(
    Map<String, dynamic>? current,
    Object? nextRaw,
  ) {
    if (nextRaw is! Map) return current;
    final next = Map<String, dynamic>.from(nextRaw);
    if (current == null) return next;
    final currentHosts = current['hosts'];
    final nextHosts = next['hosts'];
    final mergedHosts = <String, dynamic>{
      if (currentHosts is Map) ...Map<String, dynamic>.from(currentHosts),
      if (nextHosts is Map) ...Map<String, dynamic>.from(nextHosts),
    };
    final parallel =
        current['enableParallelQuery'] == true ||
        next['enableParallelQuery'] == true;
    Map<String, dynamic> withMeta(Map<String, dynamic> dns) =>
        <String, dynamic>{
          ...dns,
          if (mergedHosts.isNotEmpty) 'hosts': mergedHosts,
          if (parallel) 'enableParallelQuery': true,
        };

    final currentServers = current['servers'];
    final nextServers = next['servers'];
    if (currentServers is! List || nextServers is! List) {
      return withMeta(current);
    }

    String keyOf(Object? server) => jsonEncode(server);
    bool isLocalPrivateOnly(Object? server) =>
        server is Map &&
        server['address']?.toString().trim().toLowerCase() == 'localhost' &&
        ((server['domains'] as List?)?.contains('domain:local') ?? false);
    bool isDomainScoped(Object? server) =>
        server is Map &&
        server['domains'] != null &&
        !isLocalPrivateOnly(server);

    final seen = <String>{for (final s in currentServers) keyOf(s)};
    final scopedExtra = <Object?>[];
    final generalExtra = <Object?>[];
    for (final s in nextServers) {
      if (!seen.add(keyOf(s))) continue;
      if (isDomainScoped(s)) {
        scopedExtra.add(s);
      } else {
        generalExtra.add(s);
      }
    }
    if (scopedExtra.isEmpty && generalExtra.isEmpty) return withMeta(current);

    final head = <Object?>[];
    final tail = <Object?>[];
    for (final s in currentServers) {
      if (isDomainScoped(s)) {
        head.add(s);
      } else {
        tail.add(s);
      }
    }
    int localhostIdx = tail.indexWhere(isLocalPrivateOnly);
    final mergedServers = localhostIdx >= 0
        ? [
            ...head,
            ...scopedExtra,
            ...tail.sublist(0, localhostIdx),
            ...generalExtra,
            ...tail.sublist(localhostIdx),
          ]
        : [...head, ...scopedExtra, ...tail, ...generalExtra];
    return withMeta(<String, dynamic>{...current, 'servers': mergedServers});
  }

  static void _renameDialerProxies(Object? node, Map<String, String> renamed) {
    if (node is Map) {
      for (final key in node.keys.toList()) {
        final value = node[key];
        if (key == 'dialerProxy' && value is String) {
          final next = renamed[value];
          if (next != null) node[key] = next;
          continue;
        }
        _renameDialerProxies(value, renamed);
      }
    } else if (node is List) {
      for (final item in node) {
        _renameDialerProxies(item, renamed);
      }
    }
  }

  // у листенера mihomo нет поля ходи через этот прокси, привязка через rule и sub-rules с MATCH
  static String mergeMihomo(
    List<PingProbe> probes, {
    required bool httpListeners,
  }) {
    if (probes.isEmpty) throw ArgumentError('no probes');

    final proxies = <Map<String, dynamic>>[];
    final groups = <Map<String, dynamic>>[];
    final listeners = <Map<String, dynamic>>[];
    final subRules = <String, List<String>>{};
    final hosts = <String, dynamic>{};
    Map<String, dynamic>? base;

    for (var i = 0; i < probes.length; i++) {
      final probe = probes[i];
      final config = jsonDecode(probe.configJson) as Map<String, dynamic>;
      base ??= config;
      final probeHosts = config['hosts'];
      if (probeHosts is Map) {
        hosts.addAll(Map<String, dynamic>.from(probeHosts));
      }

      final renamed = <String, String>{};
      final rawProxies = (config['proxies'] as List? ?? const [])
          .map((raw) => Map<String, dynamic>.from(raw as Map))
          .toList();
      final originalNames = <String>[
        for (final p in rawProxies)
          if (p['name']?.toString() case final String n) n,
      ]..sort();
      final originalTypeByName = <String, String>{
        for (final p in rawProxies)
          if (p['name']?.toString() case final String n)
            n: p['type']?.toString() ?? '',
      };

      final probeProxies = <Map<String, dynamic>>[];
      for (final proxy in rawProxies) {
        final name = proxy['name']?.toString();
        if (name != null) {
          renamed[name] = '$name-$i';
          proxy['name'] = '$name-$i';
        }
        probeProxies.add(proxy);
      }
      // группы приходят от готового Clash; их имена в той же карте, на них ссылаются правило и узлы
      final probeGroups = <Map<String, dynamic>>[];
      for (final raw in (config['proxy-groups'] as List? ?? const [])) {
        final group = Map<String, dynamic>.from(raw as Map);
        _expandProbeIncludeAll(group, originalNames, originalTypeByName);
        final name = group['name']?.toString();
        if (name != null) {
          renamed[name] = '$name-$i';
          group['name'] = '$name-$i';
        }
        probeGroups.add(group);
      }
      // без этого звено цепочки ссылалось бы на имя до переименования, и ядро не нашло бы его
      for (final proxy in probeProxies) {
        final via = renamed[proxy['dialer-proxy']?.toString()];
        if (via != null) proxy['dialer-proxy'] = via;
      }
      for (final group in probeGroups) {
        final members = group['proxies'];
        if (members is List) {
          group['proxies'] = [
            for (final m in members) renamed[m.toString()] ?? m,
          ];
        }
        final fallback = renamed[group['empty-fallback']?.toString()];
        if (fallback != null) group['empty-fallback'] = fallback;
        if (group.containsKey('default-selected')) {
          final rawSel = group['default-selected']?.toString();
          final nextSel = rawSel == null ? null : (renamed[rawSel] ?? rawSel);
          final inMembers =
              nextSel != null &&
              group['proxies'] is List &&
              (group['proxies'] as List).any((m) => m.toString() == nextSel);
          if (inMembers) {
            group['default-selected'] = nextSel;
          } else {
            group.remove('default-selected');
          }
        }
      }
      proxies.addAll(probeProxies);
      groups.addAll(probeGroups);

      final ruleSet = 'probe-$i';
      subRules[ruleSet] = [
        for (final raw in (config['rules'] as List? ?? const []))
          _renameProxyInRule(raw.toString(), renamed),
      ];
      listeners.add({
        'name': ruleSet,
        'type': httpListeners ? 'http' : 'socks',
        'listen': '127.0.0.1',
        'port': '${probe.port}',
        if (!httpListeners) 'udp': false,
        'rule': ruleSet,
      });
    }

    final first = base!;
    return jsonEncode({
      'bind-address': '127.0.0.1',
      'allow-lan': false,
      'ipv6': first['ipv6'] ?? false,
      'mode': first['mode'] ?? 'rule',
      'log-level': 'silent',
      'find-process-mode': 'off',
      'geo-auto-update': false,
      // привязка к сетевой карте в TUN на Windows: без неё замер REALITY уходил на сайт маски
      if (first['interface-name'] != null)
        'interface-name': first['interface-name'],
      if (first['dns'] != null) 'dns': first['dns'],
      if (hosts.isNotEmpty) 'hosts': hosts,
      'proxies': proxies,
      if (groups.isNotEmpty) 'proxy-groups': groups,
      'listeners': listeners,
      'sub-rules': subRules,
      // без rules mihomo считает конфиг неполным
      'rules': const ['MATCH,DIRECT'],
    });
  }

  // в общей пачке include-all подтянул бы прокси соседних проб, а суффикс -$i сломал бы filter с $
  static void _expandProbeIncludeAll(
    Map<String, dynamic> group,
    List<String> sortedProxyNames,
    Map<String, String> typeByName,
  ) {
    final includeAll =
        group['include-all'] == true || group['include-all-proxies'] == true;
    if (!includeAll) return;

    final filterStr = group['filter']?.toString() ?? '';
    final excludeStr = group['exclude-filter']?.toString() ?? '';
    final excludeTypeStr = group['exclude-type']?.toString() ?? '';
    final filterRegs = _compileBacktickRegexps(filterStr);
    final excludeRegs = _compileBacktickRegexps(excludeStr);
    final excludeTypes = excludeTypeStr.isEmpty
        ? const <String>{}
        : excludeTypeStr
              .split('|')
              .map((s) => s.trim().toLowerCase())
              .where((s) => s.isNotEmpty)
              .toSet();

    final explicit = [
      for (final m in (group['proxies'] as List? ?? const [])) m.toString(),
    ];
    for (final name in sortedProxyNames) {
      if (excludeTypes.isNotEmpty &&
          excludeTypes.contains((typeByName[name] ?? '').toLowerCase())) {
        continue;
      }
      if (excludeRegs.any((r) => r.hasMatch(name))) continue;
      if (filterRegs.isNotEmpty && !filterRegs.any((r) => r.hasMatch(name))) {
        continue;
      }
      explicit.add(name);
    }
    if (explicit.isEmpty) {
      final fallback = group['empty-fallback']?.toString().trim() ?? '';
      explicit.add(fallback.isEmpty ? 'COMPATIBLE' : fallback);
    }
    group['proxies'] = explicit;
    group
      ..remove('include-all')
      ..remove('include-all-proxies')
      ..remove('include-all-providers')
      ..remove('filter')
      ..remove('exclude-filter')
      ..remove('exclude-type');
  }

  static List<RegExp> _compileBacktickRegexps(String raw) {
    if (raw.isEmpty) return const [];
    final out = <RegExp>[];
    for (final part in raw.split('`')) {
      if (part.isEmpty) continue;
      final compiled = _compileMihomoRegexp(part);
      if (compiled != null) out.add(compiled);
    }
    return out;
  }

  // mihomo компилирует filter через dlclark/regexp2, где приняты встроенные флаги вроде (?i)hk
  static RegExp? _compileMihomoRegexp(String part) {
    var caseSensitive = true;
    var multiLine = false;
    var dotAll = false;
    var body = part;
    final leading = RegExp(r'^(\^?)((?:\(\?[ims-]+\))+)').firstMatch(body);
    if (leading != null) {
      for (final g in RegExp(
        r'\(\?([ims-]+)\)',
      ).allMatches(leading.group(2)!)) {
        var enable = true;
        for (final ch in g.group(1)!.split('')) {
          if (ch == '-') {
            enable = false;
          } else if (ch == 'i') {
            caseSensitive = !enable;
          } else if (ch == 'm') {
            multiLine = enable;
          } else if (ch == 's') {
            dotAll = enable;
          }
        }
      }
      body = '${leading.group(1)!}${body.substring(leading.end)}';
    }
    try {
      return RegExp(
        body,
        caseSensitive: caseSensitive,
        multiLine: multiLine,
        dotAll: dotAll,
      );
    } on FormatException {
      final rewritten = _rewriteInlineIgnoreCase(body, !caseSensitive);
      if (rewritten == null) return null;
      try {
        return RegExp(
          rewritten,
          caseSensitive: caseSensitive,
          multiLine: multiLine,
          dotAll: dotAll,
        );
      } on FormatException {
        return null;
      }
    }
  }

  static String? _rewriteInlineIgnoreCase(String src, bool baseIgnoreCase) {
    final buf = StringBuffer();
    final stack = <bool>[];
    var ignoreCase = baseIgnoreCase;
    var inClass = false;
    var classStart = -1;
    var changed = false;
    for (var i = 0; i < src.length; i++) {
      final c = src[i];
      if (c == r'\' && i + 1 < src.length) {
        buf
          ..write(c)
          ..write(src[++i]);
        continue;
      }
      if (inClass) {
        if (c == ']' && i > classStart) inClass = false;
        buf.write(c);
        continue;
      }
      if (c == '[') {
        inClass = true;
        classStart = i + (i + 1 < src.length && src[i + 1] == '^' ? 2 : 1);
        buf.write(c);
        continue;
      }
      if (c == '(') {
        final m = RegExp(r'^\(\?([ims-]+)([:)])').firstMatch(src.substring(i));
        if (m != null) {
          var nextIgnore = ignoreCase;
          var enable = true;
          for (final ch in m.group(1)!.split('')) {
            if (ch == '-') {
              enable = false;
            } else if (ch == 'i') {
              nextIgnore = enable;
            }
          }
          changed = true;
          if (m.group(2) == ')') {
            ignoreCase = nextIgnore;
          } else {
            stack.add(ignoreCase);
            ignoreCase = nextIgnore;
            buf.write('(?:');
          }
          i += m.end - 1;
          continue;
        }
        stack.add(ignoreCase);
        buf.write(c);
        continue;
      }
      if (c == ')') {
        if (stack.isNotEmpty) ignoreCase = stack.removeLast();
        buf.write(c);
        continue;
      }
      final code = c.codeUnitAt(0);
      final isAsciiLetter =
          (code >= 0x41 && code <= 0x5a) || (code >= 0x61 && code <= 0x7a);
      if (ignoreCase && !baseIgnoreCase && isAsciiLetter) {
        buf.write('[${c.toLowerCase()}${c.toUpperCase()}]');
      } else {
        buf.write(c);
      }
    }
    return changed ? buf.toString() : null;
  }

  static const _commaPayloadRuleTypes = {
    'NOT',
    'OR',
    'AND',
    'DOMAIN-REGEX',
    'PROCESS-NAME-REGEX',
    'PROCESS-PATH-REGEX',
  };

  // по rules/common/base.go: у обычных правил после цели могут идти опции (,no-resolve)
  static String _renameProxyInRule(String rule, Map<String, String> renamed) {
    final parts = rule.split(',');
    if (parts.length < 2) return rule;
    final tp = parts[0].trim().toUpperCase();
    if (tp == 'SUB-RULE') return rule;
    final int targetIdx;
    if (tp == 'MATCH') {
      targetIdx = 1;
    } else if (_commaPayloadRuleTypes.contains(tp)) {
      if (parts.length < 3) return rule;
      targetIdx = parts.length - 1;
    } else {
      if (parts.length < 3) return rule;
      targetIdx = 2;
    }
    final target = parts[targetIdx].trim();
    final replacement = renamed[target];
    if (replacement == null) return rule;
    parts[targetIdx] = replacement;
    return parts.join(',');
  }
}

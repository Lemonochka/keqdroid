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
        final tag = inbound['tag']?.toString().trim();
        if (tag != null && tag.isNotEmpty) {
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
        final outboundTag = rule['outboundTag']?.toString().trim();
        if (outboundTag != null && outboundTag.isNotEmpty) {
          rule['outboundTag'] = renamed[outboundTag] ?? outboundTag;
        }
        final balancerTag = rule['balancerTag']?.toString().trim();
        if (balancerTag != null && balancerTag.isNotEmpty) {
          rule['balancerTag'] = renamed[balancerTag] ?? balancerTag;
        }
        final ruleInbounds = rule['inboundTag'];
        if (ruleInbounds is List) {
          rule['inboundTag'] = [
            for (final tag in ruleInbounds)
              () {
                final t = tag.toString().trim();
                return renamed[t] ?? t;
              }(),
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
          final trimmed = value.trim();
          node[key] = renamed[trimmed] ?? trimmed;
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
      final rawGroups = [
        for (final raw in (config['proxy-groups'] as List? ?? const []))
          Map<String, dynamic>.from(raw as Map),
      ];
      final originalNames = <String>[
        for (final p in rawProxies)
          if (p['name']?.toString() case final String n when n.isNotEmpty) n,
      ]..sort();
      final originalTypeByName = <String, String>{
        'DIRECT': 'Direct',
        'REJECT': 'Reject',
        'REJECT-DROP': 'RejectDrop',
        'PASS': 'Pass',
        'PASS-RULE': 'PassRule',
        'COMPATIBLE': 'Compatible',
        for (final p in rawProxies)
          if (p['name']?.toString() case final String n when n.isNotEmpty)
            n: p['type']?.toString() ?? '',
        for (final g in rawGroups)
          if (g['name']?.toString() case final String n when n.isNotEmpty)
            n: g['type']?.toString() ?? '',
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
      for (final group in rawGroups) {
        _expandProbeGroup(group, originalNames, originalTypeByName);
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

  // в общей пачке include-all подтянул бы прокси соседних проб, а суффикс -$i сломал бы якорь $ в фильтрах
  static void _expandProbeGroup(
    Map<String, dynamic> group,
    List<String> sortedProxyNames,
    Map<String, String> typeByName,
  ) {
    final includeAll =
        _isTruthyFlag(group['include-all']) ||
        _isTruthyFlag(group['include-all-proxies']);
    final filterStr = group['filter']?.toString() ?? '';
    final excludeStr = group['exclude-filter']?.toString() ?? '';
    final excludeTypeStr = group['exclude-type']?.toString() ?? '';
    if (!includeAll &&
        filterStr.isEmpty &&
        excludeStr.isEmpty &&
        excludeTypeStr.isEmpty) {
      return;
    }

    final filterRegs = compileBacktickRegexps(filterStr);
    final excludeRegs = compileBacktickRegexps(excludeStr);
    final excludeTypes = parseExcludeTypes(excludeTypeStr);

    final candidates = <String>[
      for (final m in (group['proxies'] as List? ?? const [])) m.toString(),
    ];
    if (includeAll) {
      if (filterStr.isNotEmpty) {
        for (final name in sortedProxyNames) {
          if (filterRegs.any((r) => r.hasMatch(name))) {
            candidates.add(name);
          }
        }
      } else {
        candidates.addAll(sortedProxyNames);
      }
    }

    var filtered = <String>[
      for (final name in candidates)
        if (!excludeRegs.any((r) => r.hasMatch(name)) &&
            !matchesMihomoExcludeType(typeByName[name] ?? name, excludeTypes))
          name,
    ];
    if (filtered.isEmpty) {
      final fallback = group['empty-fallback']?.toString().trim() ?? '';
      filtered = [fallback.isEmpty ? 'COMPATIBLE' : fallback];
    }
    group['proxies'] = filtered;
    group
      ..remove('include-all')
      ..remove('include-all-proxies')
      ..remove('include-all-providers')
      ..remove('filter')
      ..remove('exclude-filter')
      ..remove('exclude-type');
  }

  static bool _isTruthyFlag(Object? value) =>
      value == true ||
      value == 1 ||
      (value is String &&
          const {'true', '1'}.contains(value.trim().toLowerCase()));

  static Set<String> parseExcludeTypes(String raw) => raw.isEmpty
      ? const <String>{}
      : raw
            .split('|')
            .map((s) => s.trim().toLowerCase())
            .where((s) => s.isNotEmpty)
            .toSet();

  // groupbase.go сверяет exclude-type с AdapterType.String() (Shadowsocks для ss, Selector для select)
  static bool matchesMihomoExcludeType(
    String rawType,
    Set<String> excludeTypes,
  ) {
    if (excludeTypes.isEmpty) return false;
    final lower = rawType.trim().toLowerCase();
    if (lower.isEmpty) return false;
    if (excludeTypes.contains(lower)) return true;
    final adapterName = switch (lower) {
      'ss' => 'shadowsocks',
      'ssr' => 'shadowsocksr',
      'gost-relay' => 'gostrelay',
      'select' => 'selector',
      'url-test' => 'urltest',
      'load-balance' => 'loadbalance',
      'reject-drop' => 'rejectdrop',
      'pass-rule' => 'passrule',
      _ => lower,
    };
    return excludeTypes.contains(adapterName);
  }

  static List<RegExp> compileBacktickRegexps(String raw) {
    if (raw.isEmpty) return const [];
    final out = <RegExp>[];
    for (final part in raw.split('`')) {
      if (part.isEmpty) continue;
      final compiled = compileMihomoRegexp(part);
      if (compiled != null) out.add(compiled);
    }
    return out;
  }

  static List<RegExp>? tryCompileBacktickRegexps(String raw) {
    if (raw.isEmpty) return null;
    final out = <RegExp>[];
    for (final part in raw.split('`')) {
      if (part.isEmpty) {
        out.add(RegExp(''));
        continue;
      }
      final compiled = compileMihomoRegexp(part);
      if (compiled == null) return null;
      out.add(compiled);
    }
    return out;
  }

  // mihomo компилирует filter через dlclark/regexp2, где приняты встроенные флаги вроде (?i)foo(?-i)bar
  static RegExp? compileMihomoRegexp(String part) {
    var multiLine = false;
    var dotAll = false;
    var leadingIgnoreCase = false;
    final leading = RegExp(r'^(\^?)((?:\(\?[ims-]+\))+)').firstMatch(part);
    if (leading != null) {
      for (final g in RegExp(
        r'\(\?([ims-]+)\)',
      ).allMatches(leading.group(2)!)) {
        var enable = true;
        for (var i = 0; i < g.group(1)!.length; i++) {
          final ch = g.group(1)![i];
          if (ch == '-') {
            enable = false;
          } else if (ch == 'i') {
            leadingIgnoreCase = enable;
          } else if (ch == 'm') {
            multiLine = enable;
          } else if (ch == 's') {
            dotAll = enable;
          }
        }
      }
    }

    final rest = leading == null
        ? part
        : '${leading.group(1)!}${part.substring(leading.end)}';
    final hasBackref = RegExp(r'(?<!\\)\\[1-9]').hasMatch(rest);
    if (!_hasInlineModeModifiers(rest) && (!leadingIgnoreCase || hasBackref)) {
      final compiled = _tryRegExp(
        rest,
        caseSensitive: !leadingIgnoreCase,
        multiLine: multiLine,
        dotAll: dotAll,
      );
      if (compiled != null) return compiled;
    }

    final rewritten = _rewriteInlineFlags(part);
    if (rewritten == null) return null;
    return _tryRegExp(
      rewritten,
      caseSensitive: true,
      multiLine: multiLine,
      dotAll: dotAll,
    );
  }

  static RegExp? _tryRegExp(
    String pattern, {
    required bool caseSensitive,
    required bool multiLine,
    required bool dotAll,
  }) {
    try {
      return RegExp(
        pattern,
        caseSensitive: caseSensitive,
        multiLine: multiLine,
        dotAll: dotAll,
      );
    } on FormatException {
      try {
        return RegExp(
          pattern,
          caseSensitive: caseSensitive,
          multiLine: multiLine,
          dotAll: dotAll,
          unicode: true,
        );
      } on FormatException {
        return null;
      }
    }
  }

  static bool _hasInlineModeModifiers(String src) {
    var inClass = false;
    var classStart = -1;
    for (var i = 0; i < src.length; i++) {
      final c = src[i];
      if (c == r'\' && i + 1 < src.length) {
        i++;
        continue;
      }
      if (inClass) {
        if (c == ']' && i > classStart) inClass = false;
        continue;
      }
      if (c == '[') {
        inClass = true;
        classStart = i + (i + 1 < src.length && src[i + 1] == '^' ? 2 : 1);
        continue;
      }
      if (c == '(' &&
          RegExp(r'^\(\?[ims-]+[:)]').hasMatch(src.substring(i))) {
        return true;
      }
    }
    return false;
  }

  static String? _rewriteInlineFlags(String src) {
    final buf = StringBuffer();
    final stack = <bool>[];
    var ignoreCase = false;
    for (var i = 0; i < src.length;) {
      final c = src[i];
      if (c == r'\') {
        if (i + 1 >= src.length) return null;
        final next = src[i + 1];
        if ((next == 'p' || next == 'P' || next == 'u' || next == 'k') &&
            i + 2 < src.length &&
            src[i + 2] == '{') {
          final close = src.indexOf('}', i + 3);
          if (close < 0) return null;
          buf.write(src.substring(i, close + 1));
          i = close + 1;
          continue;
        }
        if (next == 'x' && i + 4 <= src.length) {
          buf.write(src.substring(i, i + 4));
          i += 4;
          continue;
        }
        if (next == 'u' && i + 6 <= src.length) {
          buf.write(src.substring(i, i + 6));
          i += 6;
          continue;
        }
        buf.write(src.substring(i, i + 2));
        i += 2;
        continue;
      }
      if (c == '[') {
        final nextIdx = _rewriteCharClass(src, i, ignoreCase, buf);
        if (nextIdx == null) return null;
        i = nextIdx;
        continue;
      }
      if (c == '(') {
        final tail = src.substring(i);
        final flagMatch = RegExp(r'^\(\?([ims-]+)([:)])').firstMatch(tail);
        if (flagMatch != null) {
          var nextIgnore = ignoreCase;
          var enable = true;
          final flags = flagMatch.group(1)!;
          for (var k = 0; k < flags.length; k++) {
            final ch = flags[k];
            if (ch == '-') {
              enable = false;
            } else if (ch == 'i') {
              nextIgnore = enable;
            }
          }
          if (flagMatch.group(2) == ')') {
            ignoreCase = nextIgnore;
          } else {
            stack.add(ignoreCase);
            ignoreCase = nextIgnore;
            buf.write('(?:');
          }
          i += flagMatch.end;
          continue;
        }
        final named = RegExp(r'^\(\?<[a-zA-Z0-9_]+>').firstMatch(tail);
        if (named != null) {
          stack.add(ignoreCase);
          buf.write(named.group(0)!);
          i += named.end;
          continue;
        }
        final special = RegExp(r'^\(\?(?:<=|<!|=|!|:)').firstMatch(tail);
        if (special != null) {
          stack.add(ignoreCase);
          buf.write(special.group(0)!);
          i += special.end;
          continue;
        }
        stack.add(ignoreCase);
        buf.write('(');
        i++;
        continue;
      }
      if (c == ')') {
        if (stack.isNotEmpty) ignoreCase = stack.removeLast();
        buf.write(')');
        i++;
        continue;
      }

      final String token;
      if (i + 1 < src.length &&
          _isSurrogatePair(src.codeUnitAt(i), src.codeUnitAt(i + 1))) {
        token = src.substring(i, i + 2);
        i += 2;
      } else {
        token = c;
        i++;
      }
      if (ignoreCase) {
        final lower = token.toLowerCase();
        final upper = token.toUpperCase();
        if (lower != upper) {
          if (lower.runes.length == 1 && upper.runes.length == 1) {
            buf.write('[${_escapeClassRune(lower.runes.single)}'
                '${_escapeClassRune(upper.runes.single)}]');
          } else {
            final alts = <String>{token, lower, upper}
                .map(RegExp.escape)
                .join('|');
            buf.write('(?:$alts)');
          }
          continue;
        }
      }
      buf.write(token);
    }
    return buf.toString();
  }

  static int? _rewriteCharClass(
    String src,
    int openIdx,
    bool ignoreCase,
    StringBuffer buf,
  ) {
    var i = openIdx + 1;
    final negated = i < src.length && src[i] == '^';
    if (negated) i++;
    final contentStart = i;
    if (!ignoreCase) {
      while (i < src.length) {
        if (src[i] == r'\') {
          i += 2;
          continue;
        }
        if (src[i] == ']' && i > contentStart) {
          buf.write(src.substring(openIdx, i + 1));
          return i + 1;
        }
        i++;
      }
      return null;
    }

    final atoms = <({String raw, int? singleRune, bool unescapedDash})>[];
    var closeIdx = -1;
    while (i < src.length) {
      final c = src[i];
      if (c == ']' && i > contentStart) {
        closeIdx = i;
        break;
      }
      if (c == r'\') {
        if (i + 1 >= src.length) return null;
        final esc = src[i + 1];
        if (const {'d', 'D', 'w', 'W', 's', 'S'}.contains(esc)) {
          atoms.add((
            raw: src.substring(i, i + 2),
            singleRune: null,
            unescapedDash: false,
          ));
          i += 2;
          continue;
        }
        if ((esc == 'p' || esc == 'P' || esc == 'u') &&
            i + 2 < src.length &&
            src[i + 2] == '{') {
          final close = src.indexOf('}', i + 3);
          if (close < 0) return null;
          final inner = src.substring(i + 3, close);
          atoms.add((
            raw: src.substring(i, close + 1),
            singleRune: esc == 'u' ? int.tryParse(inner, radix: 16) : null,
            unescapedDash: false,
          ));
          i = close + 1;
          continue;
        }
        if (esc == 'x' && i + 4 <= src.length) {
          final code = int.tryParse(src.substring(i + 2, i + 4), radix: 16);
          if (code != null) {
            atoms.add((
              raw: src.substring(i, i + 4),
              singleRune: code,
              unescapedDash: false,
            ));
            i += 4;
            continue;
          }
        }
        if (esc == 'u' && i + 6 <= src.length) {
          final code = int.tryParse(src.substring(i + 2, i + 6), radix: 16);
          if (code != null) {
            atoms.add((
              raw: src.substring(i, i + 6),
              singleRune: code,
              unescapedDash: false,
            ));
            i += 6;
            continue;
          }
        }
        final rune = switch (esc) {
          'n' => 0x0a,
          'r' => 0x0d,
          't' => 0x09,
          'f' => 0x0c,
          'v' => 0x0b,
          'b' => 0x08,
          '0' => 0x00,
          _ => src.codeUnitAt(i + 1),
        };
        atoms.add((
          raw: src.substring(i, i + 2),
          singleRune: rune,
          unescapedDash: false,
        ));
        i += 2;
        continue;
      }
      if (i + 1 < src.length &&
          _isSurrogatePair(src.codeUnitAt(i), src.codeUnitAt(i + 1))) {
        final pair = src.substring(i, i + 2);
        atoms.add((
          raw: pair,
          singleRune: pair.runes.single,
          unescapedDash: false,
        ));
        i += 2;
        continue;
      }
      atoms.add((
        raw: c == ']' ? r'\]' : c,
        singleRune: c.codeUnitAt(0),
        unescapedDash: c == '-',
      ));
      i++;
    }
    if (closeIdx < 0) return null;

    buf.write(negated ? '[^' : '[');
    for (var k = 0; k < atoms.length;) {
      if (k + 2 < atoms.length &&
          atoms[k].singleRune != null &&
          atoms[k + 1].unescapedDash &&
          atoms[k + 2].singleRune != null) {
        final startRune = atoms[k].singleRune!;
        final endRune = atoms[k + 2].singleRune!;
        if (startRune > endRune) return null;
        buf.write('${atoms[k].raw}-${atoms[k + 2].raw}');
        final extra = <int>{};
        final scanEnd = endRune < 0x1ffff ? endRune : 0x1ffff;
        for (var r = startRune; r <= scanEnd; r++) {
          if (r >= 0xd800 && r <= 0xdfff) continue;
          final ch = String.fromCharCode(r);
          final lo = ch.toLowerCase();
          final up = ch.toUpperCase();
          if (lo.runes.length == 1) {
            final lr = lo.runes.single;
            if (lr < startRune || lr > endRune) extra.add(lr);
          }
          if (up.runes.length == 1) {
            final ur = up.runes.single;
            if (ur < startRune || ur > endRune) extra.add(ur);
          }
        }
        if (extra.isNotEmpty) {
          final sorted = extra.toList()..sort();
          for (var s = 0; s < sorted.length;) {
            var e = s;
            while (e + 1 < sorted.length && sorted[e + 1] == sorted[e] + 1) {
              e++;
            }
            if (e == s) {
              buf.write(_escapeClassRune(sorted[s]));
            } else if (e == s + 1) {
              buf
                ..write(_escapeClassRune(sorted[s]))
                ..write(_escapeClassRune(sorted[e]));
            } else {
              buf.write(
                '${_escapeClassRune(sorted[s])}-${_escapeClassRune(sorted[e])}',
              );
            }
            s = e + 1;
          }
        }
        k += 3;
        continue;
      }

      final atom = atoms[k++];
      buf.write(atom.raw);
      final rune = atom.singleRune;
      if (rune != null && (rune < 0xd800 || rune > 0xdfff)) {
        final ch = String.fromCharCode(rune);
        final lo = ch.toLowerCase();
        final up = ch.toUpperCase();
        if (lo.runes.length == 1 && lo.runes.single != rune) {
          buf.write(_escapeClassRune(lo.runes.single));
        }
        if (up.runes.length == 1 &&
            up.runes.single != rune &&
            (lo.runes.length != 1 || up.runes.single != lo.runes.single)) {
          buf.write(_escapeClassRune(up.runes.single));
        }
      }
    }
    buf.write(']');
    return closeIdx + 1;
  }

  static bool _isSurrogatePair(int hi, int lo) =>
      hi >= 0xd800 && hi <= 0xdbff && lo >= 0xdc00 && lo <= 0xdfff;

  static String _escapeClassRune(int rune) => switch (rune) {
    0x5c => r'\\',
    0x5d => r'\]',
    0x5e => r'\^',
    0x2d => r'\-',
    _ => String.fromCharCode(rune),
  };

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

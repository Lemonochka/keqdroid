import 'dart:io';

// В dns.NewResolver соседние обычные ключи склеиваются в DomainTrie, где +.a пишет и корень, и поддомены,
// а более узкий дочерний ключ побеждает независимо от порядка в карте
Map<String, dynamic> mergeMihomoDnsPolicy(
  Map<dynamic, dynamic> primary,
  Map<dynamic, dynamic> secondary,
) {
  final out = <String, dynamic>{};
  final exact = <String>{};
  final suffix = <String>{};
  final children = <String>{};
  bool opaque = false;

  void remember(String key) {
    for (final raw in key.toLowerCase().split(',')) {
      if (raw.startsWith('geosite:') || raw.startsWith('rule-set:')) {
        opaque = true;
      } else if (raw.contains('*')) {
        opaque = true;
      } else if (raw.startsWith('+.')) {
        suffix.add(raw.substring(2));
      } else if (raw.startsWith('.')) {
        children.add(raw.substring(1));
      } else {
        exact.add(raw);
      }
    }
  }

  for (final entry in primary.entries) {
    final key = entry.key.toString();
    out[key] = entry.value;
    remember(key);
  }
  if (opaque) return out;
  for (final entry in secondary.entries) {
    final key = entry.key.toString();
    if (key.startsWith('geosite:') || key.startsWith('rule-set:')) {
      out.putIfAbsent(key, () => entry.value);
      continue;
    }
    final sub = key.startsWith('+.');
    final onlyChildren = key.startsWith('.');
    final name = key.substring(sub ? 2 : (onlyChildren ? 1 : 0)).toLowerCase();
    var covered = suffix.contains(name);
    for (
      var dot = name.indexOf('.');
      !covered && dot >= 0;
      dot = name.indexOf('.', dot + 1)
    ) {
      final parent = name.substring(dot + 1);
      covered = suffix.contains(parent) || children.contains(parent);
    }
    if (covered) continue;
    final selfFree = !onlyChildren && !exact.contains(name);
    final subFree = (sub || onlyChildren) && !children.contains(name);
    if (!selfFree && !subFree) continue;
    final adjusted = subFree ? (selfFree ? '+.$name' : '.$name') : name;
    out[adjusted] = entry.value;
    remember(adjusted);
  }
  return out;
}

// #DIRECT выводит запрос из-под respect-rules; у system и dhcp:// фрагментов нет, dhcp://eth0#DIRECT сломал бы имя интерфейса
String? pinMihomoDns(String server, String target) {
  if (server == 'system' || server.startsWith('dhcp://')) {
    return target == 'DIRECT' ? server : null;
  }
  if (server.contains('#')) {
    return server.split('#').length == 2 && server.endsWith('#$target')
        ? server
        : null;
  }
  final ip = InternetAddress.tryParse(server);
  final host = ip?.type == InternetAddressType.IPv6 ? '[$server]' : server;
  return '$host#$target';
}

// В nameserver-policy переносим только безусловные доменные правила: при встрече прокси-регулярки или IP-правила хвост останавливаем
Map<String, dynamic> projectMihomoDns({
  required Iterable<({String rule, String target})> routes,
  required List<String> direct,
  required List<String> remote,
}) {
  final policy = <String, dynamic>{};
  var lastDirect = 0;
  for (final route in routes) {
    final isDirect = route.target == 'DIRECT';
    final parts = route.rule.split(',');
    final kind = parts.first;
    final value = parts.length == 2 ? parts.last : '';
    final key = switch (kind) {
      'DOMAIN' when _domain(value) => value.toLowerCase(),
      'DOMAIN-SUFFIX' when _domain(value) => '+.${value.toLowerCase()}',
      'GEOSITE' when isDirect && _geo.hasMatch(value) => 'geosite:$value',
      'RULE-SET' when isDirect && _id.hasMatch(value) => 'rule-set:$value',
      _ => null,
    };
    if (key == null) {
      if (!isDirect) break;
      continue;
    }
    if (policy.containsKey(key)) continue;
    if (isDirect) {
      policy[key] = direct;
      lastDirect = policy.length;
    } else {
      if (!_id.hasMatch(route.target) ||
          const {
            'RULES',
            'PASS',
            'PASS-RULE',
            'REJECT',
            'REJECT-DROP',
          }.contains(route.target.toUpperCase())) {
        break;
      }
      final pinned = <String>[
        for (final ns in remote) ?pinMihomoDns(ns, route.target),
      ];
      if (pinned.isEmpty) break;
      policy[key] = pinned;
    }
  }
  return Map<String, dynamic>.fromEntries(policy.entries.take(lastDirect));
}

final _id = RegExp(r'^[a-zA-Z0-9._-]+$');
final _geo = RegExp(r'^[a-zA-Z0-9_][a-zA-Z0-9_!@.-]*$');
final _label = RegExp(r'^[a-zA-Z0-9_-]{1,63}$');

bool _domain(String text) =>
    text.length <= 253 &&
    text.split('.').every(_label.hasMatch) &&
    InternetAddress.tryParse(text) == null;

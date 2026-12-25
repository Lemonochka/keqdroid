// удалённое поле ядро не игнорирует, а роняет конфиг; переводим заранее по правилам самого ядра,
// а то, что ядро отвергло бы и сегодня, не трогаем
library;

import '../models/xray_core_settings.dart';

int migrateDeprecatedXrayFields(Map<String, dynamic> config) {
  final rawOutbounds = config['outbounds'];
  if (rawOutbounds is! List) return 0;
  final outbounds = config['outbounds'] = <Object?>[
    for (final item in rawOutbounds)
      item is Map ? Map<String, dynamic>.from(item) : item,
  ];
  var migrated = 0;
  for (final outbound in outbounds) {
    if (outbound is! Map<String, dynamic>) continue;
    final protocol = outbound['protocol']?.toString().toLowerCase();
    if (protocol == 'dns' && _migrateDnsOutbound(outbound)) migrated++;
    if (protocol == 'freedom' && _migrateFreedomStrategy(outbound)) migrated++;
    if (!const {'freedom', 'blackhole', 'dns', 'loopback'}.contains(protocol) &&
        _migrateProxySettings(outbound)) {
      migrated++;
    }
    if (protocol != null && _migrateNestedServers(outbound, protocol)) {
      migrated++;
    }
    if (protocol != null && _migrateLegacyMux(outbound, protocol)) {
      migrated++;
    }
    final rawStream = outbound['streamSettings'];
    if (rawStream is Map) {
      final stream = Map<String, dynamic>.from(rawStream);
      if (_migrateStream(stream)) {
        outbound['streamSettings'] = stream;
        migrated++;
      }
    }
  }
  return migrated;
}

// вместе с rules старые поля ядро не принимает, такой конфиг оставляем как есть
bool _migrateDnsOutbound(Map<String, dynamic> outbound) {
  final rawSettings = outbound['settings'];
  if (rawSettings is! Map) return false;
  if (!rawSettings.containsKey('nonIPQuery') &&
      !rawSettings.containsKey('blockTypes')) {
    return false;
  }
  if (rawSettings.containsKey('rules')) return false;

  final rawMode = rawSettings['nonIPQuery'];
  if (rawMode != null && rawMode is! String) return false;
  final mode = rawMode is String && rawMode.isNotEmpty ? rawMode : 'reject';
  if (!const {'reject', 'drop', 'skip'}.contains(mode)) return false;

  final rawTypes = rawSettings['blockTypes'];
  if (rawTypes != null && rawTypes is! List) return false;
  final types = <int>[];
  for (final t in (rawTypes as List?) ?? const []) {
    if (t is! int || t < 0 || t > 65535) return false;
    types.add(t);
  }

  final settings = outbound['settings'] = Map<String, dynamic>.from(
    rawSettings,
  );
  settings
    ..remove('nonIPQuery')
    ..remove('blockTypes')
    ..['rules'] = [
      if (types.isNotEmpty)
        mode == 'reject'
            ? {'action': 'return', 'rCode': 5, 'qType': types.join(',')}
            : {'action': 'drop', 'qType': types.join(',')},
      {'action': 'hijack', 'qType': '1,28'},
      switch (mode) {
        'drop' => {'action': 'drop'},
        'skip' => {'action': 'direct'},
        _ => {'action': 'return', 'rCode': 5},
      },
    ];
  return true;
}

const _strategies = {
  '',
  'asis',
  'useip',
  'useipv4',
  'useipv6',
  'useipv4v6',
  'useipv6v4',
  'forceip',
  'forceipv4',
  'forceipv6',
  'forceipv4v6',
  'forceipv6v4',
};

// свой targetStrategy на аутбаунде побеждает, поле freedom ядро тогда не читает
bool _migrateFreedomStrategy(Map<String, dynamic> outbound) {
  final rawSettings = outbound['settings'];
  if (rawSettings is! Map) return false;
  if (!rawSettings.containsKey('domainStrategy') &&
      !rawSettings.containsKey('targetStrategy')) {
    return false;
  }
  final target = rawSettings['targetStrategy'];
  final domain = rawSettings['domainStrategy'];
  if ((target != null && target is! String) ||
      (domain != null && domain is! String)) {
    return false;
  }
  final value = target is String && target.isNotEmpty
      ? target
      : (domain is String ? domain : '');
  if (!_strategies.contains(value.toLowerCase())) return false;

  final settings = outbound['settings'] = Map<String, dynamic>.from(
    rawSettings,
  );
  settings
    ..remove('targetStrategy')
    ..remove('domainStrategy');
  if (const {'', 'asis'}.contains(value.toLowerCase())) return true;

  final outer = outbound['targetStrategy'];
  if (outer is String && !const {'', 'asis'}.contains(outer.toLowerCase())) {
    return true;
  }

  final rawStream = outbound['streamSettings'];
  final stream = outbound['streamSettings'] = rawStream is Map
      ? Map<String, dynamic>.from(rawStream)
      : <String, dynamic>{};
  final rawSockopt = stream['sockopt'];
  final sockopt = stream['sockopt'] = rawSockopt is Map
      ? Map<String, dynamic>.from(rawSockopt)
      : <String, dynamic>{};
  sockopt['domainStrategy'] = value;
  return true;
}

bool _migrateProxySettings(Map<String, dynamic> outbound) {
  final proxyKeys = [
    for (final k in outbound.keys)
      if (k.toLowerCase() == 'proxysettings') k,
  ];
  if (proxyKeys.isEmpty) return false;
  final rawProxy = outbound[proxyKeys.first];
  if (rawProxy != null && rawProxy is! Map) return false;
  var hopTag = '';
  if (rawProxy is Map) {
    for (final e in rawProxy.entries) {
      if (e.key.toString().toLowerCase() == 'tag') {
        if (e.value != null && e.value is! String) return false;
        hopTag = (e.value as String?)?.trim() ?? '';
      }
    }
  }
  for (final k in proxyKeys) {
    outbound.remove(k);
  }
  if (hopTag.isEmpty) return true;
  final rawStream = outbound['streamSettings'];
  final stream = outbound['streamSettings'] = rawStream is Map
      ? Map<String, dynamic>.from(rawStream)
      : <String, dynamic>{};
  final rawSockopt = stream['sockopt'];
  final sockopt = stream['sockopt'] = rawSockopt is Map
      ? Map<String, dynamic>.from(rawSockopt)
      : <String, dynamic>{};
  final existing = sockopt['dialerProxy'];
  if (existing is! String || existing.trim().isEmpty) {
    sockopt['dialerProxy'] = hopTag;
  }
  return true;
}

const _hostHeaderSettingsKeys = [
  'wsSettings',
  'httpupgradeSettings',
  'xhttpSettings',
  'splithttpSettings',
];

bool migrateDeprecatedStreamFields(Object? stream) =>
    _migrateStream(stream);

// с 26.12.22 ядро отвергает brutal поверх xhttp; раньше по h2 оно его не читало, а по h3 падало.
// без поля берётся bbr
bool _dropXhttpBrutal(Map<dynamic, dynamic> stream) {
  final network = (stream['method'] ?? stream['network'])
      ?.toString()
      .toLowerCase();
  if (network != 'xhttp' && network != 'splithttp') return false;
  final mask = stream['finalmask'];
  final quic = mask is Map ? mask['quicParams'] : null;
  if (quic is! Map ||
      quic['congestion']?.toString().toLowerCase() != 'brutal') {
    return false;
  }
  stream['finalmask'] = Map<String, dynamic>.from(mask as Map)
    ..['quicParams'] = (Map<String, dynamic>.from(quic)..remove('congestion'));
  return true;
}

bool _migrateStream(Object? stream) {
  if (stream is! Map) return false;
  var changed = _dropXhttpBrutal(stream);
  for (final settingsKey in _hostHeaderSettingsKeys) {
    final rawSettings = stream[settingsKey];
    if (rawSettings is! Map) continue;
    final settings = Map<String, dynamic>.from(rawSettings);
    var settingsChanged = false;
    final isXhttp =
        settingsKey == 'xhttpSettings' || settingsKey == 'splithttpSettings';
    if (_extractHostHeaderInto(settings, settings)) settingsChanged = true;
    if (isXhttp) {
      final rawExtra = settings['extra'];
      if (rawExtra is Map) {
        final extra = Map<String, dynamic>.from(rawExtra);
        var extraChanged = false;
        if (_extractHostHeaderInto(extra, settings)) extraChanged = true;
        final rawExtraDl = extra['downloadSettings'];
        if (rawExtraDl is Map) {
          final extraDl = Map<String, dynamic>.from(rawExtraDl);
          if (_migrateStream(extraDl)) {
            extra['downloadSettings'] = extraDl;
            extraChanged = true;
          }
        }
        if (extraChanged) {
          settingsChanged = true;
          if (extra.isEmpty) {
            settings.remove('extra');
          } else {
            settings['extra'] = extra;
          }
        }
      }
      final rawDl = settings['downloadSettings'];
      if (rawDl is Map) {
        final dl = Map<String, dynamic>.from(rawDl);
        if (_migrateStream(dl)) {
          settings['downloadSettings'] = dl;
          settingsChanged = true;
        }
      }
    }
    if (settingsChanged) {
      stream[settingsKey] = settings;
      changed = true;
    }
  }
  return changed;
}

bool _extractHostHeaderInto(
  Map<String, dynamic> headersOwner,
  Map<String, dynamic> hostOwner,
) {
  final rawHeaders = headersOwner['headers'];
  if (rawHeaders is! Map) return false;
  final hostKeys = [
    for (final key in rawHeaders.keys)
      if (key.toString().toLowerCase() == 'host') key,
  ];
  if (hostKeys.isEmpty) return false;
  if (hostKeys.any((k) => rawHeaders[k] is! String)) return false;

  final own = hostOwner['host'];
  if (own != null && own is! String) return false;
  if (own is! String || own.isEmpty) {
    hostOwner['host'] = rawHeaders[hostKeys.first];
  }
  final headers = Map<String, dynamic>.from(rawHeaders);
  for (final key in hostKeys) {
    headers.remove(key);
  }
  if (headers.isEmpty) {
    headersOwner.remove('headers');
  } else {
    headersOwner['headers'] = headers;
  }
  return true;
}

const _nestedEndpointKey = {
  'vless': 'vnext',
  'vmess': 'vnext',
  'trojan': 'servers',
  'shadowsocks': 'servers',
  'socks': 'servers',
  'http': 'servers',
};

// плоские address/port вместо vnext и servers с xray 26.12 (infra/conf vless, vmess, trojan,
// shadowsocks, socks, http): переносим только форму, которую принимало и старое ядро
bool _migrateNestedServers(Map<String, dynamic> outbound, String protocol) {
  final nestedKey = _nestedEndpointKey[protocol];
  if (nestedKey == null) return false;
  final rawSettings = outbound['settings'];
  if (rawSettings is! Map) return false;
  final legacyKeys = [
    for (final k in rawSettings.keys)
      if (k.toLowerCase() == nestedKey) k,
  ];
  if (legacyKeys.isEmpty) return false;

  final settings = Map<String, dynamic>.from(rawSettings);
  for (final k in legacyKeys) {
    settings.remove(k);
  }
  // плоский address у старого ядра вытеснял vnext/servers целиком, даже не один элемент
  if (settings['address'] != null) {
    outbound['settings'] = settings;
    return true;
  }

  final list = rawSettings[legacyKeys.first];
  if (list is! List || list.length != 1 || list.first is! Map) return false;
  final entry = list.first as Map;
  if (entry['address'] == null) return false;

  void putIfPresent(String key, Object? value) {
    if (value != null) settings[key] = value;
  }

  void putEndpoint() {
    settings['address'] = entry['address'];
    settings.remove('port');
    putIfPresent('port', entry['port']);
  }

  void clearUserFields(List<String> keys) {
    settings.removeWhere((k, _) => keys.contains(k.toLowerCase()));
  }

  switch (protocol) {
    case 'vless':
      final u = _singleNestedUser(entry['users']);
      if (u == null) return false;
      clearUserFields(const [
        'level',
        'email',
        'id',
        'flow',
        'encryption',
        'seed',
        'testpre',
        'testseed',
      ]);
      putIfPresent('level', u['level']);
      putIfPresent('email', u['email']);
      putIfPresent('id', u['id']);
      putIfPresent('flow', u['flow']);
      putIfPresent('encryption', u['encryption']);
      putIfPresent('seed', u['seed']);
      putIfPresent('testpre', u['testpre']);
      putIfPresent('testseed', u['testseed']);
      putEndpoint();
    case 'vmess':
      final u = _singleNestedUser(entry['users']);
      if (u == null) return false;
      clearUserFields(const [
        'level',
        'email',
        'id',
        'security',
        'experiments',
      ]);
      putIfPresent('level', u['level']);
      putIfPresent('email', u['email']);
      putIfPresent('id', u['id']);
      putIfPresent('security', u['security']);
      putIfPresent('experiments', u['experiments']);
      putEndpoint();
    case 'trojan':
      clearUserFields(const ['level', 'email', 'password']);
      putIfPresent('level', entry['level']);
      putIfPresent('email', entry['email']);
      putIfPresent('password', entry['password']);
      putEndpoint();
    case 'shadowsocks':
      clearUserFields(const ['level', 'email', 'method', 'password']);
      putIfPresent('level', entry['level']);
      putIfPresent('email', entry['email']);
      putIfPresent('method', entry['method']);
      putIfPresent('password', entry['password']);
      putEndpoint();
    case 'socks' || 'http':
      final rawUsers = entry['users'];
      if (rawUsers != null && rawUsers is! List) return false;
      final users = (rawUsers as List?) ?? const [];
      if (users.length > 1) return false;
      clearUserFields(const ['level', 'email', 'user', 'pass']);
      if (users.isNotEmpty) {
        final u = users.first;
        if (u is! Map) return false;
        putIfPresent('level', u['level']);
        putIfPresent('email', u['email']);
        putIfPresent('user', u['user']);
        putIfPresent('pass', u['pass']);
      }
      putEndpoint();
    default:
      return false;
  }

  outbound['settings'] = settings;
  return true;
}

Map<dynamic, dynamic>? _singleNestedUser(Object? rawUsers) {
  if (rawUsers is! List || rawUsers.length != 1) return null;
  final u = rawUsers.first;
  return u is Map ? u : null;
}

const _muxProtocols = {'vless', 'vmess'};

// верхнеуровневый outbound.mux в xray 26.12 лишь печатает warning и не включается;
// settings.multiplex есть только у vless и vmess (infra/conf/vless.go, vmess.go)
bool _migrateLegacyMux(Map<String, dynamic> outbound, String protocol) {
  final muxKeys = [
    for (final k in outbound.keys)
      if (k.toLowerCase() == 'mux') k,
  ];
  if (muxKeys.isEmpty) return false;
  final rawMux = outbound[muxKeys.first];
  if (rawMux != null && rawMux is! Map) return false;
  for (final k in muxKeys) {
    outbound.remove(k);
  }
  if (rawMux is! Map || rawMux['enabled'] != true) return true;
  if (!_muxProtocols.contains(protocol)) return true;

  final rawSettings = outbound['settings'];
  final settings = rawSettings is Map
      ? Map<String, dynamic>.from(rawSettings)
      : <String, dynamic>{};
  if (settings['multiplex'] == null) {
    int asInt(Object? v) => v is num ? v.toInt().clamp(-32768, 32767) : 0;
    final multiplex = xrayMultiplexSettings(
      concurrency: asInt(rawMux['concurrency']),
      xudpConcurrency: asInt(rawMux['xudpConcurrency']),
      xudpProxyUDP443: rawMux['xudpProxyUDP443'] is String
          ? rawMux['xudpProxyUDP443'] as String
          : '',
    );
    // и здесь vision-сервер принимает в mux только UDP
    if ((settings['flow']?.toString().trim() ?? '').startsWith(
      'xtls-rprx-vision',
    )) {
      multiplex['maxInnerConns'] = 0;
    }
    settings['multiplex'] = multiplex;
  }
  outbound['settings'] = settings;
  return true;
}

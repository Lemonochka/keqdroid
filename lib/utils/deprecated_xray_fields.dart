// удалённое поле ядро не игнорирует, а роняет конфиг; переводим заранее по правилам самого ядра,
// а то, что ядро отвергло бы и сегодня, не трогаем
library;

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
    final rawStream = outbound['streamSettings'];
    if (rawStream is Map) {
      final stream = Map<String, dynamic>.from(rawStream);
      if (_migrateStreamHostHeaders(stream)) {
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

  final settings = outbound['settings'] = Map<String, dynamic>.from(rawSettings);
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

  final settings = outbound['settings'] = Map<String, dynamic>.from(rawSettings);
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

bool migrateStreamSettingsHostHeaders(Object? stream) =>
    _migrateStreamHostHeaders(stream);

bool _migrateStreamHostHeaders(Object? stream) {
  if (stream is! Map) return false;
  var changed = false;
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
          if (_migrateStreamHostHeaders(extraDl)) {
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
        if (_migrateStreamHostHeaders(dl)) {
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

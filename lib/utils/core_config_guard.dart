import 'dart:convert';

import '../core/exceptions.dart';

// те же правила, что в windows/tun_service/config_check.cpp и tool/macos_tun_daemon/config_check.go
class CoreConfigGuard {
  CoreConfigGuard._();

  static const xrayAllowedTopSections = {
    'log',
    'inbounds',
    'outbounds',
    'routing',
    'dns',
    'policy',
    'stats',
    'metrics',
    'fakedns',
    'observatory',
    'burstobservatory',
    'version',
  };

  static const xrayProviderTopSections = {
    'dns',
    'routing',
    'outbounds',
    'policy',
    'stats',
    'fakedns',
    'observatory',
    'burstobservatory',
    'version',
  };

  // script гоняет Lua с os.execute, webhook шлёт наружу, certificateFile и keyFile читают любой локальный файл
  static const xrayDeniedKeysAnywhere = {
    'script',
    'webhook',
    'certificatefile',
    'keyfile',
    'masterkeylog',
    'xdrivesettings',
    'remotefolder',
    'masquerade',
    'reverse',
  };

  static const mihomoDeniedTopSections = {
    'iptables',
    'tuic-server',
    'tunnels',
    'ss-config',
    'vmess-config',
    'external-ui',
    'external-ui-url',
    'external-ui-name',
    'external-doh-server',
    'geox-url',
    'external-controller-tls',
    'external-controller-cors',
  };

  static const mihomoDeniedKeysAnywhere = {
    'write-to-system',
    'external-controller-unix',
    'external-controller-pipe',
    'masquerade',
  };

  static const _mihomoAllowedListenerTypes = {'socks', 'http', 'mixed'};

  static const mihomoProviderStrippedTopKeys = {
    'tun',
    'port',
    'socks-port',
    'mixed-port',
    'redir-port',
    'tproxy-port',
    'bind-address',
    'authentication',
    'skip-auth-prefixes',
    'lan-allowed-ips',
    'lan-disallowed-ips',
    'listeners',
    'external-controller',
    'external-controller-tls',
    'external-controller-unix',
    'external-controller-pipe',
    'external-controller-cors',
    'external-controller-routing-mark',
    'external-ui',
    'external-ui-url',
    'external-ui-name',
    'external-doh-server',
    'secret',
    'tls',
    'interface-name',
    'routing-mark',
    'ss-config',
    'vmess-config',
    'tuic-server',
    'tunnels',
    'iptables',
    'geo-auto-update',
    'geo-update-interval',
    'geox-url',
    'keqdroid-geodata',
  };

  static final _xrayEnvValueRe = RegExp(
    r'(?:^|[,\s-])env:',
    caseSensitive: false,
  );

  // infra/conf/common.go подставляет переменные окружения из строк с префиксом env: в адресах и списках портов
  static bool hasXrayEnvReference(
    Object? node, {
    Set<String> ignoredStringKeys = const {'remarks', 'ps'},
  }) {
    if (node is String) {
      return _xrayEnvValueRe.hasMatch(node.trim());
    }
    if (node is Map) {
      for (final entry in node.entries) {
        final keyLower = foldGoAsciiKey('${entry.key}');
        if (ignoredStringKeys.contains(keyLower) && entry.value is String) {
          continue;
        }
        if (hasXrayEnvReference(
          entry.value,
          ignoredStringKeys: ignoredStringKeys,
        )) {
          return true;
        }
      }
    } else if (node is Iterable) {
      for (final item in node) {
        if (hasXrayEnvReference(
          item,
          ignoredStringKeys: ignoredStringKeys,
        )) {
          return true;
        }
      }
    }
    return false;
  }

  static bool isAsciiJsonKey(String key) {
    for (var i = 0; i < key.length; i++) {
      final code = key.codeUnitAt(i);
      if (code < 0x20 || code >= 0x80) return false;
    }
    return true;
  }

  static String? foldedKeyOf(Map<String, dynamic> map, String folded) {
    // в encoding/json при дубликатах ключей в разном регистре побеждает последний
    String? found;
    for (final key in map.keys) {
      if (foldGoAsciiKey(key) == folded) found = key;
    }
    return found;
  }

  // encoding/json и structure.go сверяют ключи через EqualFold, где U+017F и U+212A равны s и k
  static String foldGoAsciiKey(String key) {
    StringBuffer? buf;
    for (var i = 0; i < key.length; i++) {
      final code = key.codeUnitAt(i);
      final int? folded = switch (code) {
        >= 0x41 && <= 0x5a => code + 0x20,
        0x017f => 0x73,
        0x212a => 0x6b,
        _ => null,
      };
      if (folded != null) {
        buf ??= StringBuffer(key.substring(0, i));
        buf.writeCharCode(folded);
      } else if (buf != null) {
        buf.writeCharCode(code);
      }
    }
    return buf?.toString() ?? key;
  }

  static bool stripXrayDeniedKeys(Object? node, {bool asciiKeysOnly = false}) =>
      _stripDenied(
        node,
        denied: xrayDeniedKeysAnywhere,
        asciiKeysOnly: asciiKeysOnly,
      );

  static bool stripMihomoDeniedKeys(Object? node) {
    var changed = false;
    if (node is Map) {
      List<Object?>? dropTop;
      for (final key in node.keys) {
        final folded = foldGoAsciiKey('$key');
        if (mihomoDeniedTopSections.contains(folded)) {
          (dropTop ??= <Object?>[]).add(key);
          continue;
        }
        if (folded == 'rule-providers' || folded == 'proxy-providers') {
          if (_sanitizeMihomoProviders(node[key])) changed = true;
        }
      }
      if (dropTop != null) {
        for (final key in dropTop) {
          node.remove(key);
        }
        changed = true;
      }
    }
    if (_stripDenied(node, denied: mihomoDeniedKeysAnywhere)) {
      changed = true;
    }
    return changed;
  }

  static bool _sanitizeMihomoProviders(Object? rawProviders) {
    if (rawProviders is! Map) return false;
    var changed = false;
    List<Object?>? dropProviders;
    for (final entry in rawProviders.entries) {
      final prov = entry.value;
      if (prov is! Map) {
        (dropProviders ??= <Object?>[]).add(entry.key);
        continue;
      }
      var isFile = false;
      List<Object?>? dropFields;
      for (final fEntry in prov.entries) {
        final fLower = foldGoAsciiKey('${fEntry.key}');
        if (fLower == 'type') {
          final tv = fEntry.value;
          if (tv is! String || foldGoAsciiKey(tv.trim()) == 'file') {
            isFile = true;
            break;
          }
        } else if (fLower == 'path') {
          (dropFields ??= <Object?>[]).add(fEntry.key);
        }
      }
      if (isFile) {
        (dropProviders ??= <Object?>[]).add(entry.key);
      } else if (dropFields != null) {
        for (final fk in dropFields) {
          prov.remove(fk);
        }
        changed = true;
      }
    }
    if (dropProviders != null) {
      for (final pk in dropProviders) {
        rawProviders.remove(pk);
      }
      changed = true;
    }
    return changed;
  }

  static bool _stripDenied(
    Object? node, {
    required Set<String> denied,
    bool asciiKeysOnly = false,
  }) {
    var changed = false;
    if (node is Map) {
      List<Object?>? toRemove;
      for (final key in node.keys) {
        final text = '$key';
        if (denied.contains(foldGoAsciiKey(text)) ||
            (asciiKeysOnly && !isAsciiJsonKey(text))) {
          (toRemove ??= <Object?>[]).add(key);
        }
      }
      if (toRemove != null) {
        for (final key in toRemove) {
          node.remove(key);
        }
        changed = true;
      }
      for (final value in node.values) {
        if (_stripDenied(value, denied: denied, asciiKeysOnly: asciiKeysOnly)) {
          changed = true;
        }
      }
    } else if (node is List) {
      for (final item in node) {
        if (_stripDenied(item, denied: denied, asciiKeysOnly: asciiKeysOnly)) {
          changed = true;
        }
      }
    }
    return changed;
  }

  static bool xrayConfigIsSafe(String raw) => _checkJson(
    raw,
    topAllowed: xrayAllowedTopSections,
    deniedAnywhere: xrayDeniedKeysAnywhere,
    xrayLog: true,
    asciiKeysOnly: true,
  );

  static bool mihomoConfigIsSafe(String raw) => _checkJson(
    raw,
    topDenied: mihomoDeniedTopSections,
    deniedAnywhere: mihomoDeniedKeysAnywhere,
  );

  static bool sanitizeXrayMapForElevated(Map<String, dynamic> json) {
    var changed = false;
    json.removeWhere((key, _) {
      final drop =
          !xrayAllowedTopSections.contains(foldGoAsciiKey(key)) ||
          !isAsciiJsonKey(key);
      changed |= drop;
      return drop;
    });
    if (stripXrayDeniedKeys(json, asciiKeysOnly: true)) {
      changed = true;
    }
    List<String>? dropTopKeys;
    for (final entry in json.entries) {
      final keyLower = foldGoAsciiKey(entry.key);
      if (keyLower == 'metrics') {
        final metrics = entry.value;
        if (metrics is! Map) {
          (dropTopKeys ??= <String>[]).add(entry.key);
          continue;
        }
        for (final mEntry in metrics.entries) {
          if (foldGoAsciiKey('${mEntry.key}') != 'listen') continue;
          final listen = mEntry.value;
          if (listen != null &&
              (listen is! String || !_isLoopbackListen(listen))) {
            (dropTopKeys ??= <String>[]).add(entry.key);
            break;
          }
        }
        continue;
      }
      if (keyLower == 'inbounds') {
        final inbounds = entry.value;
        if (inbounds is List) {
          for (final item in inbounds) {
            if (item is! Map) continue;
            List<Object?>? dropListen;
            for (final iEntry in item.entries) {
              if (foldGoAsciiKey('${iEntry.key}') != 'listen') continue;
              final listen = iEntry.value;
              if (listen != null &&
                  (listen is! String || !_isSafeInboundListen(listen))) {
                (dropListen ??= <Object?>[]).add(iEntry.key);
              }
            }
            if (dropListen != null) {
              for (final k in dropListen) {
                item.remove(k);
              }
              changed = true;
            }
          }
        }
        continue;
      }
      final log = entry.value;
      if (keyLower != 'log' || log is! Map) continue;
      List<Object?>? clearLogKeys;
      for (final logEntry in log.entries) {
        final name = foldGoAsciiKey('${logEntry.key}');
        if (name != 'access' && name != 'error') continue;
        final value = logEntry.value;
        if (value == null || value == '' || '$value'.toLowerCase() == 'none') {
          continue;
        }
        (clearLogKeys ??= <Object?>[]).add(logEntry.key);
      }
      if (clearLogKeys != null) {
        for (final k in clearLogKeys) {
          log[k] = '';
        }
        changed = true;
      }
    }
    if (dropTopKeys != null) {
      for (final k in dropTopKeys) {
        json.remove(k);
      }
      changed = true;
    }
    return changed;
  }

  static bool isDecodedXrayMapSafe(Map<Object?, Object?> decoded) =>
      _checkDecodedMap(
        decoded,
        topAllowed: xrayAllowedTopSections,
        deniedAnywhere: xrayDeniedKeysAnywhere,
        xrayLog: true,
        asciiKeysOnly: true,
      );

  static String sanitizeXrayForElevated(String xrayConfig) {
    final hasBom = xrayConfig.startsWith('\uFEFF');
    final text = hasBom ? xrayConfig.substring(1) : xrayConfig;
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      return xrayConfig;
    }
    if (json is! Map<String, dynamic>) return xrayConfig;
    final changed = sanitizeXrayMapForElevated(json);
    if (changed ||
        hasBom ||
        _hasDuplicateJsonKeys(text, caseInsensitiveKeys: true)) {
      return jsonEncode(json);
    }
    return xrayConfig;
  }

  static String assertSafeXrayForElevated(String xrayConfig) {
    final text = xrayConfig.startsWith('\uFEFF')
        ? xrayConfig.substring(1)
        : xrayConfig;
    if (!text.trimLeft().startsWith('{')) {
      throw const VpnStartException(
        'Refusing to start elevated xray with unsafe config.',
      );
    }
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      throw const VpnStartException(
        'Refusing to start elevated xray with unsafe config.',
      );
    }
    if (json is! Map<String, dynamic>) {
      throw const VpnStartException(
        'Refusing to start elevated xray with unsafe config.',
      );
    }
    sanitizeXrayMapForElevated(json);
    if (!isDecodedXrayMapSafe(json)) {
      throw const VpnStartException(
        'Refusing to start elevated xray with unsafe config.',
      );
    }
    return jsonEncode(json);
  }

  static String assertSafeMihomoForElevated(String mihomoConfig) {
    final text = mihomoConfig.startsWith('\uFEFF')
        ? mihomoConfig.substring(1)
        : mihomoConfig;
    if (!text.trimLeft().startsWith('{')) {
      throw const VpnStartException(
        'Refusing to start elevated mihomo with unsafe config.',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      throw const VpnStartException(
        'Refusing to start elevated mihomo with unsafe config.',
      );
    }
    if (decoded is! Map ||
        !_checkDecodedMap(
          decoded,
          topDenied: mihomoDeniedTopSections,
          deniedAnywhere: mihomoDeniedKeysAnywhere,
        )) {
      throw const VpnStartException(
        'Refusing to start elevated mihomo with unsafe config.',
      );
    }
    return jsonEncode(decoded);
  }

  static bool _isLoopbackListen(String listen) =>
      listen.isEmpty ||
      listen.startsWith('127.0.0.1:') ||
      listen.startsWith('[::1]:');

  // путь к сокету в inbounds[].listen создаёт и обнуляет <path>.lock от имени root/SYSTEM
  static bool _isSafeInboundListen(String listen) {
    if (listen.isEmpty || listen.toLowerCase() == 'localhost') return true;
    for (var i = 0; i < listen.length; i++) {
      final c = listen.codeUnitAt(i);
      final ok =
          (c >= 0x30 && c <= 0x39) ||
          (c >= 0x41 && c <= 0x46) ||
          (c >= 0x61 && c <= 0x66) ||
          c == 0x2e ||
          c == 0x3a;
      if (!ok) return false;
    }
    return true;
  }

  static bool _hasDuplicateJsonKeys(
    String text, {
    required bool caseInsensitiveKeys,
  }) {
    final stack = <Set<String>?>[];
    final len = text.length;
    var i = 0;
    while (i < len) {
      final c = text.codeUnitAt(i);
      if (c == 0x7b) {
        stack.add(<String>{});
        i++;
      } else if (c == 0x7d) {
        if (stack.isNotEmpty) stack.removeLast();
        i++;
      } else if (c == 0x5b) {
        stack.add(null);
        i++;
      } else if (c == 0x5d) {
        if (stack.isNotEmpty) stack.removeLast();
        i++;
      } else if (c == 0x22) {
        final start = ++i;
        var hasEscape = false;
        while (i < len) {
          final ch = text.codeUnitAt(i);
          if (ch == 0x5c) {
            hasEscape = true;
            i += 2;
            continue;
          }
          if (ch == 0x22) break;
          i++;
        }
        final end = i;
        if (i < len) i++;
        while (i < len) {
          final ws = text.codeUnitAt(i);
          if (ws == 0x20 || ws == 0x09 || ws == 0x0a || ws == 0x0d) {
            i++;
          } else {
            break;
          }
        }
        if (i < len && text.codeUnitAt(i) == 0x3a) {
          i++;
          final keys = stack.isEmpty ? null : stack.last;
          if (keys != null) {
            final decodedKey = hasEscape
                ? (jsonDecode(text.substring(start - 1, end + 1)) as String)
                : text.substring(start, end);
            final norm = caseInsensitiveKeys
                ? foldGoAsciiKey(decodedKey)
                : decodedKey;
            if (!keys.add(norm)) return true;
          }
        }
      } else {
        i++;
      }
    }
    return false;
  }

  static bool _checkJson(
    String raw, {
    Set<String> topAllowed = const {},
    Set<String> topDenied = const {},
    required Set<String> deniedAnywhere,
    bool xrayLog = false,
    bool asciiKeysOnly = false,
  }) {
    final text = raw.startsWith('\uFEFF') ? raw.substring(1) : raw;
    if (!text.trimLeft().startsWith('{')) return false;
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      return false;
    }
    if (decoded is! Map) return false;
    if (_hasDuplicateJsonKeys(text, caseInsensitiveKeys: xrayLog)) return false;
    return _checkDecodedMap(
      decoded,
      topAllowed: topAllowed,
      topDenied: topDenied,
      deniedAnywhere: deniedAnywhere,
      xrayLog: xrayLog,
      asciiKeysOnly: asciiKeysOnly,
    );
  }

  static bool _checkDecodedMap(
    Map<Object?, Object?> decoded, {
    Set<String> topAllowed = const {},
    Set<String> topDenied = const {},
    required Set<String> deniedAnywhere,
    bool xrayLog = false,
    bool asciiKeysOnly = false,
  }) {
    var hasExternalController = false;
    var hasSecret = false;
    var invalidSecret = false;

    bool checkNode(Object? node, int depth, {required bool top}) {
      if (depth > 512) return false;
      if (node is Map) {
        for (final entry in node.entries) {
          final key = '${entry.key}';
          if (asciiKeysOnly && !isAsciiJsonKey(key)) return false;
          final lower = foldGoAsciiKey(key);
          if (deniedAnywhere.contains(lower)) return false;
          if (top && topDenied.contains(lower)) return false;
          if (top && topAllowed.isNotEmpty && !topAllowed.contains(lower)) {
            return false;
          }
          if (top && xrayLog && lower == 'log' && entry.value is Map) {
            final logMap = entry.value as Map;
            for (final logEntry in logMap.entries) {
              final logKey = '${logEntry.key}';
              if (!isAsciiJsonKey(logKey)) return false;
              final logLower = foldGoAsciiKey(logKey);
              if (deniedAnywhere.contains(logLower)) return false;
              if (logLower == 'access' || logLower == 'error') {
                final v = logEntry.value;
                if (v != null &&
                    (v is! String ||
                        (v.isNotEmpty && v.toLowerCase() != 'none'))) {
                  return false;
                }
              } else if (!checkNode(logEntry.value, depth + 1, top: false)) {
                return false;
              }
            }
          } else if (top && xrayLog && lower == 'metrics') {
            final mVal = entry.value;
            if (mVal != null) {
              if (mVal is! Map) return false;
              for (final mEntry in mVal.entries) {
                final mKey = '${mEntry.key}';
                if (!isAsciiJsonKey(mKey)) return false;
                final mLower = foldGoAsciiKey(mKey);
                if (deniedAnywhere.contains(mLower)) return false;
                if (mLower == 'listen') {
                  final v = mEntry.value;
                  if (v != null && (v is! String || !_isLoopbackListen(v))) {
                    return false;
                  }
                } else if (!checkNode(mEntry.value, depth + 1, top: false)) {
                  return false;
                }
              }
            }
          } else if (top && xrayLog && lower == 'inbounds') {
            final iVal = entry.value;
            if (iVal != null) {
              if (iVal is! List) return false;
              for (final item in iVal) {
                if (item is! Map) return false;
                for (final iEntry in item.entries) {
                  final iKey = '${iEntry.key}';
                  if (!isAsciiJsonKey(iKey)) return false;
                  final iLower = foldGoAsciiKey(iKey);
                  if (deniedAnywhere.contains(iLower)) return false;
                  if (iLower == 'listen') {
                    final v = iEntry.value;
                    if (v != null &&
                        (v is! String || !_isSafeInboundListen(v))) {
                      return false;
                    }
                  } else if (!checkNode(iEntry.value, depth + 2, top: false)) {
                    return false;
                  }
                }
              }
            }
          } else if (top && !xrayLog && lower == 'external-controller') {
            if (key != 'external-controller') return false;
            final v = entry.value;
            if (v != null) {
              if (v is! String || !_isLoopbackListen(v)) return false;
              if (v.isNotEmpty) hasExternalController = true;
            }
          } else if (top && !xrayLog && lower == 'secret') {
            if (key != 'secret') return false;
            final v = entry.value;
            if (v == null) {
              invalidSecret = true;
            } else if (v is! String) {
              return false;
            } else if (v.isEmpty) {
              invalidSecret = true;
            } else {
              hasSecret = true;
            }
          } else if (top && !xrayLog && lower == 'listeners') {
            final lVal = entry.value;
            if (lVal != null) {
              if (lVal is! List) return false;
              for (final item in lVal) {
                if (item is! Map) return false;
                var allowedType = false;
                for (final lEntry in item.entries) {
                  final lKey = '${lEntry.key}';
                  final lLower = foldGoAsciiKey(lKey);
                  if (deniedAnywhere.contains(lLower)) return false;
                  if (lLower == 'type') {
                    final v = lEntry.value;
                    if (v is! String ||
                        !_mihomoAllowedListenerTypes.contains(
                          foldGoAsciiKey(v),
                        )) {
                      return false;
                    }
                    allowedType = true;
                  } else if (!checkNode(lEntry.value, depth + 2, top: false)) {
                    return false;
                  }
                }
                if (!allowedType) return false;
              }
            }
          } else if (top &&
              !xrayLog &&
              (lower == 'rule-providers' || lower == 'proxy-providers')) {
            final pVal = entry.value;
            if (pVal != null) {
              if (pVal is! Map) return false;
              for (final pEntry in pVal.entries) {
                if (deniedAnywhere.contains(foldGoAsciiKey('${pEntry.key}'))) {
                  return false;
                }
                final prov = pEntry.value;
                if (prov is! Map) return false;
                for (final fEntry in prov.entries) {
                  final fLower = foldGoAsciiKey('${fEntry.key}');
                  if (deniedAnywhere.contains(fLower) || fLower == 'path') {
                    return false;
                  }
                  if (fLower == 'type') {
                    final tv = fEntry.value;
                    if (tv is! String || foldGoAsciiKey(tv.trim()) == 'file') {
                      return false;
                    }
                  } else if (!checkNode(fEntry.value, depth + 2, top: false)) {
                    return false;
                  }
                }
              }
            }
          } else if (!checkNode(entry.value, depth + 1, top: false)) {
            return false;
          }
        }
        return true;
      }
      if (node is List) {
        for (final item in node) {
          if (!checkNode(item, depth + 1, top: false)) return false;
        }
      }
      return true;
    }

    if (xrayLog && hasXrayEnvReference(decoded)) return false;
    if (!checkNode(decoded, 0, top: true)) return false;
    if (hasExternalController && (!hasSecret || invalidSecret)) return false;
    return true;
  }
}

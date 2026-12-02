import 'dart:convert';

// Отказ дозвона до сервера xray 26 пишет только на info, а по этим строкам автовыбор (CoreDialFailures) узнаёт об отказе.
// Поэтому встроенный xray работает на info, а строки ниже выбранного уровня видит только счётчик. На Android то же в forkexec.c
abstract final class XraySessionLog {
  static const _levels = ['debug', 'info', 'warning', 'error', 'none'];

  static int raiseMapInPlace(Map<String, dynamic> json) {
    final log = <String, dynamic>{};
    final dropLogKeys = <String>[];
    for (final entry in json.entries) {
      if (entry.key.toLowerCase() == 'log') {
        if (entry.value is Map) {
          for (final sub in (entry.value as Map).entries) {
            final subKey = '${sub.key}';
            if (subKey.toLowerCase() == 'loglevel') {
              log['loglevel'] = sub.value;
            } else {
              log[subKey] = sub.value;
            }
          }
        }
        if (entry.key != 'log') dropLogKeys.add(entry.key);
      }
    }
    for (final k in dropLogKeys) {
      json.remove(k);
    }
    // без поля xray пишет с warning
    final chosen = _levels.indexOf(
      (log['loglevel']?.toString() ?? 'warning').toLowerCase(),
    );
    final level = chosen < 0 ? _levels.indexOf('warning') : chosen;
    if (level <= _levels.indexOf('info')) {
      if (dropLogKeys.isNotEmpty) json['log'] = log;
      return 0;
    }
    json['log'] = {...log, 'loglevel': 'info'};
    return level;
  }

  static ({String config, int threshold}) raise(String xrayConfig) {
    final text = xrayConfig.startsWith('\uFEFF')
        ? xrayConfig.substring(1)
        : xrayConfig;
    try {
      final json = jsonDecode(text);
      if (json is! Map<String, dynamic>) {
        return (config: xrayConfig, threshold: 0);
      }
      final threshold = raiseMapInPlace(json);
      if (threshold == 0) return (config: xrayConfig, threshold: 0);
      return (config: jsonEncode(json), threshold: threshold);
    } on FormatException {
      // не разобрали: запускаем как есть, без счётчика отказов
      return (config: xrayConfig, threshold: 0);
    }
  }

  static const _mihomoLevels = ['debug', 'info', 'warning', 'error', 'silent'];

  // у mihomo отказ дозвона на warning, а строка о поднятом TUN на info; при error/silent поднимаем до info, как в CoreConfigText.kt
  static ({String config, int threshold}) raiseMihomo(String mihomoConfig) {
    final text = mihomoConfig.startsWith('\uFEFF')
        ? mihomoConfig.substring(1)
        : mihomoConfig;
    try {
      final json = jsonDecode(text);
      if (json is! Map<String, dynamic>) {
        return (config: mihomoConfig, threshold: 0);
      }
      final raw = json['log-level']?.toString().toLowerCase();
      if (raw == null) return (config: jsonEncode(json), threshold: 0);
      final chosen = _mihomoLevels.indexOf(raw);
      if (chosen <= _mihomoLevels.indexOf('info')) {
        return (config: jsonEncode(json), threshold: 0);
      }
      return (
        config: jsonEncode({...json, 'log-level': 'info'}),
        threshold: chosen,
      );
    } on FormatException {
      return (config: mihomoConfig, threshold: 0);
    }
  }

  static bool keep(String line, int threshold, {bool mihomo = false}) =>
      threshold == 0 || lineLevel(line, mihomo: mihomo) >= threshold;

  // строку без метки (баннер, access-лог) не режем никогда; форматы сверены с forkexec.c
  static int lineLevel(String line, {bool mihomo = false}) {
    if (mihomo && line.startsWith('time="')) {
      final idx = line.indexOf(' level=');
      if (idx < 0) return _levels.length - 1;
      final rest = line.substring(idx + ' level='.length);
      if (rest.startsWith('debug')) return 0;
      if (rest.startsWith('info')) return 1;
      if (rest.startsWith('warn')) return 2;
      if (rest.startsWith('error')) return 3;
      return _levels.length - 1;
    }
    final tag = line.indexOf('[');
    if (tag < 0) return _levels.length - 1;
    final rest = line.substring(tag);
    if (rest.startsWith('[Debug]')) return 0;
    if (rest.startsWith('[Info]')) return 1;
    if (rest.startsWith('[Warning]')) return 2;
    if (rest.startsWith('[Error]')) return 3;
    return _levels.length - 1;
  }
}

import 'dart:convert';

import '../core/exceptions.dart';
import '../utils/core_config_guard.dart';
import '../utils/off_ui_isolate.dart';
import '../utils/xray_session_log.dart';

// метка для tool/patches/xray-desktop-process.patch: с ней ядро ищет программу и у локальных SOCKS и HTTP
const kXrayProcessLogTag = 'keq-process-log';

// KEQ_STOP_ON_STDIN_EOF, tool/patches/xray-desktop-stdin-stop.patch
const kXrayStopOnStdinEof = 'KEQ_STOP_ON_STDIN_EOF';

const _offUiConfigThresholdChars = 8 * 1024;

Object? _takeCaseInsensitiveKey(Map<String, dynamic> map, String lowerKey) {
  Object? lastVal;
  final toRemove = <String>[];
  for (final entry in map.entries) {
    if (entry.key.toLowerCase() == lowerKey) {
      lastVal = entry.value;
      if (entry.key != lowerKey) toRemove.add(entry.key);
    }
  }
  for (final k in toRemove) {
    map.remove(k);
  }
  return lastVal;
}

void applyXrayDesktopSessionInPlace(
  Map<String, dynamic> map, {
  required int metricsPort,
  bool processLog = false,
  String? tunName,
}) {
  final rawInbounds = _takeCaseInsensitiveKey(map, 'inbounds');
  if (rawInbounds != null) map['inbounds'] = rawInbounds;
  if (tunName != null) {
    for (final inbound in (map['inbounds'] as List?) ?? const []) {
      if (inbound is Map &&
          inbound['protocol'] == 'tun' &&
          inbound['settings'] is Map) {
        (inbound['settings'] as Map)['name'] = tunName;
      }
    }
  }
  _takeCaseInsensitiveKey(map, 'stats');
  map['stats'] = <String, dynamic>{};
  _takeCaseInsensitiveKey(map, 'metrics');
  map['metrics'] = {'listen': '127.0.0.1:$metricsPort'};
  final rawPolicy = _takeCaseInsensitiveKey(map, 'policy');
  final policy = {...?(rawPolicy as Map?)?.cast<String, dynamic>()};
  policy['system'] = {
    ...?(policy['system'] as Map?)?.cast<String, dynamic>(),
    'statsInboundUplink': true,
    'statsInboundDownlink': true,
  };
  map['policy'] = policy;
  final rawOutbounds = _takeCaseInsensitiveKey(map, 'outbounds');
  if (rawOutbounds != null) map['outbounds'] = rawOutbounds;
  if (processLog) {
    final outbounds = [...?(map['outbounds'] as List?)];
    if (!outbounds.any((o) => o is Map && o['tag'] == kXrayProcessLogTag)) {
      outbounds.add({'protocol': 'blackhole', 'tag': kXrayProcessLogTag});
    }
    map['outbounds'] = outbounds;
  }
}

// счётчики и программу в журнале раньше давал мост keqrnel через clash API, теперь сам xray
String withXrayDesktopSession(
  String config, {
  required int metricsPort,
  bool processLog = false,
  String? tunName,
}) {
  final map = jsonDecode(config) as Map<String, dynamic>;
  applyXrayDesktopSessionInPlace(
    map,
    metricsPort: metricsPort,
    processLog: processLog,
    tunName: tunName,
  );
  return const JsonEncoder.withIndent('  ').convert(map);
}

typedef PreparedXrayDesktopSession = ({
  String config,
  String elevatedConfig,
  int threshold,
});

typedef _XrayPrepArgs = ({
  String config,
  int metricsPort,
  bool processLog,
  String? tunName,
  bool sanitizeForElevated,
  bool assertSafeForElevated,
});

PreparedXrayDesktopSession _prepareXrayDesktopSync(_XrayPrepArgs args) {
  final rawText = args.config.startsWith('\uFEFF')
      ? args.config.substring(1)
      : args.config;
  final Object? decoded;
  try {
    decoded = jsonDecode(rawText);
  } on FormatException {
    if (args.assertSafeForElevated) {
      throw const VpnStartException(
        'Refusing to start elevated xray with unsafe config.',
      );
    }
    rethrow;
  }
  if (decoded is! Map<String, dynamic>) {
    if (args.assertSafeForElevated) {
      throw const VpnStartException(
        'Refusing to start elevated xray with unsafe config.',
      );
    }
    throw const FormatException('Xray config root must be a JSON object');
  }
  final map = decoded;
  final threshold = XraySessionLog.raiseMapInPlace(map);
  applyXrayDesktopSessionInPlace(
    map,
    metricsPort: args.metricsPort,
    processLog: args.processLog,
    tunName: args.tunName,
  );
  final encoded = jsonEncode(map);
  if (!args.sanitizeForElevated && !args.assertSafeForElevated) {
    return (config: encoded, elevatedConfig: encoded, threshold: threshold);
  }
  final changed = args.sanitizeForElevated
      ? CoreConfigGuard.sanitizeXrayMapForElevated(map)
      : false;
  if (args.assertSafeForElevated &&
      !CoreConfigGuard.isDecodedXrayMapSafe(map)) {
    throw const VpnStartException(
      'Refusing to start elevated xray with unsafe config.',
    );
  }
  final elevated = changed ? jsonEncode(map) : encoded;
  return (config: encoded, elevatedConfig: elevated, threshold: threshold);
}

Future<PreparedXrayDesktopSession> prepareXrayDesktopSessionAsync(
  String config, {
  required int metricsPort,
  bool processLog = false,
  String? tunName,
  bool sanitizeForElevated = false,
  bool assertSafeForElevated = false,
}) {
  final args = (
    config: config,
    metricsPort: metricsPort,
    processLog: processLog,
    tunName: tunName,
    sanitizeForElevated: sanitizeForElevated,
    assertSafeForElevated: assertSafeForElevated,
  );
  if (config.length < _offUiConfigThresholdChars) {
    return Future.sync(() => _prepareXrayDesktopSync(args));
  }
  return OffUiIsolate.run(
    _prepareXrayDesktopSync,
    args,
    debugName: 'prepareXrayDesktopSession',
    userInteractive: true,
  );
}

typedef _MihomoPrepArgs = ({String config, bool assertSafeForElevated});

({String config, int threshold}) _prepareMihomoDesktopSync(
  _MihomoPrepArgs args,
) {
  final raised = XraySessionLog.raiseMihomo(args.config);
  if (args.assertSafeForElevated) {
    final safe = CoreConfigGuard.assertSafeMihomoForElevated(raised.config);
    return (config: safe, threshold: raised.threshold);
  }
  return raised;
}

Future<({String config, int threshold})> prepareMihomoDesktopSessionAsync(
  String config, {
  bool assertSafeForElevated = false,
}) {
  final args = (config: config, assertSafeForElevated: assertSafeForElevated);
  if (config.length < _offUiConfigThresholdChars) {
    return Future.sync(() => _prepareMihomoDesktopSync(args));
  }
  return OffUiIsolate.run(
    _prepareMihomoDesktopSync,
    args,
    debugName: 'prepareMihomoDesktopSession',
    userInteractive: true,
  );
}

// сумма по всем входам, как downloadTotal у clash
({int down, int up}) xrayInboundTotals(Map<String, dynamic> vars) {
  final stats = vars['stats'];
  final inbound = stats is Map ? stats['inbound'] : null;
  var down = 0;
  var up = 0;
  if (inbound is Map) {
    for (final counters in inbound.values) {
      if (counters is! Map) continue;
      down += (counters['downlink'] as num?)?.toInt() ?? 0;
      up += (counters['uplink'] as num?)?.toInt() ?? 0;
    }
  }
  return (down: down, up: up);
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/app_logger.dart';

typedef MacosNetworkTool =
    Future<ProcessResult?> Function(String executable, List<String> args);

class MacosSystemProxy {
  MacosSystemProxy({required this.run, required this.backupFile});

  static Future<MacosSystemProxy> system() async {
    final dir = await getApplicationSupportDirectory();
    return MacosSystemProxy(
      run: _runTool,
      backupFile: File(p.join(dir.path, 'system_proxy_backup.json')),
    );
  }

  final MacosNetworkTool run;
  final File backupFile;

  static const _tool = '/usr/sbin/networksetup';
  static const _host = '127.0.0.1';
  static const _appliedKey = '__keqdroid_applied__';
  static const loopbackBypassDomains = ['127.0.0.1', 'localhost', '::1'];
  static const bypassDomains = [
    'localhost',
    '127.0.0.1',
    '127.0.0.0/8',
    '::1',
    '10.0.0.0/8',
    '172.16.0.0/12',
    '192.168.0.0/16',
    '169.254/16',
    '*.local',
  ];
  static const _legacyBypassDomains = [
    'localhost',
    '127.0.0.1',
    '::1',
    '169.254/16',
    '*.local',
  ];

  static const _alwaysLoopbackSet = {
    'localhost',
    '127.0.0.1',
    '127.0.0.0/8',
    '::1',
  };

  static List<String> buildBypassDomains({
    bool bypassLan = true,
    Iterable<String> proxiedEntries = const [],
  }) {
    if (!bypassLan) return loopbackBypassDomains;
    final entries = [
      for (final raw in proxiedEntries)
        if (raw.trim().isNotEmpty) raw.trim(),
    ];
    if (entries.isEmpty) return bypassDomains;

    final proxiedSubnets = <_Ipv4Cidr>[];
    var overlapsLocal = false;
    for (final entry in entries) {
      if (_entryOverlapsDotLocal(entry)) {
        overlapsLocal = true;
      }
      final cidr = _parseIpv4Cidr(entry);
      if (cidr != null && cidr.prefix > 0) {
        proxiedSubnets.add(cidr);
      }
    }

    if (!overlapsLocal && proxiedSubnets.isEmpty) return bypassDomains;

    final out = <String>[];
    for (final item in bypassDomains) {
      if (_alwaysLoopbackSet.contains(item)) {
        out.add(item);
        continue;
      }
      if (item == '*.local') {
        if (!overlapsLocal) out.add(item);
        continue;
      }
      final itemCidr = _parseIpv4Cidr(item);
      if (itemCidr != null &&
          proxiedSubnets.any((p) => _cidrsOverlap(itemCidr, p))) {
        continue;
      }
      out.add(item);
    }
    return out;
  }

  Future<bool> enable({
    required int httpPort,
    required int socksPort,
    bool bypassLan = true,
    Iterable<String> proxiedEntries = const [],
  }) async {
    final services = await listActiveServices();
    if (services.isEmpty) return false;

    final effectiveBypass = buildBypassDomains(
      bypassLan: bypassLan,
      proxiedEntries: proxiedEntries,
    );

    // после сбоя сохраняем исходный снимок, добавляя только новые сетевые службы
    final existing = _readBackup();
    final snapshot = existing != null
        ? Map<String, Object?>.of(existing)
        : <String, Object?>{};
    final missing = [
      for (final service in services)
        if (!snapshot.containsKey(service)) service,
    ];
    if (missing.isNotEmpty) {
      final read = await Future.wait(missing.map(_readService));
      for (var i = 0; i < missing.length; i++) {
        final state = read[i];
        if (state != null) snapshot[missing[i]] = state;
      }
    }
    if (!snapshot.keys.any((k) => k != _appliedKey)) return false;

    for (final service in services) {
      final state = snapshot[service];
      if (state is Map) state.remove('appliedBypass');
    }
    snapshot[_appliedKey] = {
      'httpPort': httpPort,
      'socksPort': socksPort,
      'bypass': effectiveBypass,
    };
    backupFile.parent.createSync(recursive: true);
    backupFile.writeAsStringSync(jsonEncode(snapshot));

    var applied = false;
    for (final service in services) {
      final web = await _ok(['-setwebproxy', service, _host, '$httpPort']);
      final secure = await _ok([
        '-setsecurewebproxy',
        service,
        _host,
        '$httpPort',
      ]);
      final socks = await _ok([
        '-setsocksfirewallproxy',
        service,
        _host,
        '$socksPort',
      ]);
      await _ok(['-setproxybypassdomains', service, ...effectiveBypass]);
      if (web || secure || socks) applied = true;
    }
    return applied;
  }

  // обновляем только свои исключения, ручные правки прокси не сбрасываем
  Future<void> refreshBypass({
    required bool bypassLan,
    required Iterable<String> proxiedEntries,
  }) async {
    final backup = _readBackup();
    if (backup == null) return;
    final meta = backup[_appliedKey];
    if (meta is! Map || meta['bypass'] is! List) return;
    final http = meta['httpPort'];
    final socks = meta['socksPort'];
    if (http is! int || socks is! int) return;
    final next = buildBypassDomains(
      bypassLan: bypassLan,
      proxiedEntries: proxiedEntries,
    );
    for (final MapEntry(key: service, value: saved) in backup.entries) {
      if (service == _appliedKey || saved is! Map) continue;
      final applied = saved['appliedBypass'] ?? meta['bypass'];
      if (applied is! List) continue;
      final previous = applied.whereType<String>().toList();
      if (_sameList(previous, next)) continue;
      final current = await _readService(service);
      if (current == null ||
          !_isOurs(current['web'] as Map<String, Object?>?, http) ||
          !_isOurs(current['secure'] as Map<String, Object?>?, http) ||
          !_isOurs(current['socks'] as Map<String, Object?>?, socks)) {
        continue;
      }
      final domains = current['bypass'];
      if (domains is! List<String> || !_sameList(domains, previous)) continue;
      if (await _ok(['-setproxybypassdomains', service, ...next])) {
        saved['appliedBypass'] = next;
        backupFile.writeAsStringSync(jsonEncode(backup));
      } else {
        AppLogger.instance.warn(
          'Could not update macOS proxy exceptions for $service',
        );
      }
    }
  }

  Future<void> disable() async {
    final backup = _readBackup();
    if (backup == null) {
      await _resetUnbackedLeftovers();
      return;
    }

    final appliedMeta = backup[_appliedKey];
    final appliedHttpPort = appliedMeta is Map
        ? (appliedMeta['httpPort'] as num?)?.toInt()
        : null;
    final appliedSocksPort = appliedMeta is Map
        ? (appliedMeta['socksPort'] as num?)?.toInt()
        : null;
    final appliedBypass = appliedMeta is Map && appliedMeta['bypass'] is List
        ? (appliedMeta['bypass'] as List).whereType<String>().toList()
        : null;

    for (final MapEntry(key: service, value: raw) in backup.entries) {
      if (service == _appliedKey || raw is! Map) continue;
      await _restoreService(
        service,
        raw.cast<String, Object?>(),
        httpPort: appliedHttpPort,
        socksPort: appliedSocksPort,
        appliedBypass: raw['appliedBypass'] is List
            ? (raw['appliedBypass'] as List).whereType<String>().toList()
            : appliedBypass,
      );
    }

    try {
      backupFile.deleteSync();
    } on FileSystemException {
      // Already removed.
    }
  }

  @visibleForTesting
  Future<List<String>> listActiveServices() async {
    final r = await run(_tool, const ['-listallnetworkservices']);
    if (r == null || r.exitCode != 0) return const [];
    final out = <String>[];
    for (final rawLine in '${r.stdout}'.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('An asterisk') || line.startsWith('*')) continue;
      out.add(line);
    }
    return out;
  }

  Future<Map<String, Object?>?> _readService(String service) async {
    final results = await Future.wait([
      _readProxy('-getwebproxy', service),
      _readProxy('-getsecurewebproxy', service),
      _readProxy('-getsocksfirewallproxy', service),
    ]);
    final web = results[0];
    final secure = results[1];
    final socks = results[2];
    if (web == null && secure == null && socks == null) return null;
    final bypass = await _readBypassDomains(service);
    return {'web': ?web, 'secure': ?secure, 'socks': ?socks, 'bypass': ?bypass};
  }

  Future<Map<String, Object?>?> _readProxy(String flag, String service) async {
    final r = await run(_tool, [flag, service]);
    if (r == null || r.exitCode != 0) return null;
    var enabled = false;
    var server = '';
    var port = 0;
    for (final rawLine in '${r.stdout}'.split('\n')) {
      final colon = rawLine.indexOf(':');
      if (colon <= 0) continue;
      final key = rawLine.substring(0, colon).trim().toLowerCase();
      final value = rawLine.substring(colon + 1).trim();
      switch (key) {
        case 'enabled':
          enabled = value.toLowerCase() == 'yes';
        case 'server':
          server = value;
        case 'port':
          port = int.tryParse(value) ?? 0;
      }
    }
    return {'enabled': enabled, 'server': server, 'port': port};
  }

  Future<List<String>?> _readBypassDomains(String service) async {
    final r = await run(_tool, ['-getproxybypassdomains', service]);
    if (r == null || r.exitCode != 0) return null;
    final text = '${r.stdout}'.trim();
    if (text.isEmpty || text.startsWith("There aren't any")) {
      return const [];
    }
    return text
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
  }

  static bool _isOurs(Map<String, Object?>? proxy, int? expectedPort) {
    if (proxy == null || proxy['enabled'] != true || proxy['server'] != _host) {
      return false;
    }
    if (expectedPort == null) return true;
    return (proxy['port'] as num?)?.toInt() == expectedPort;
  }

  Future<void> _restoreService(
    String service,
    Map<String, Object?> saved, {
    int? httpPort,
    int? socksPort,
    List<String>? appliedBypass,
  }) async {
    final current = await Future.wait([
      _readProxy('-getwebproxy', service),
      _readProxy('-getsecurewebproxy', service),
      _readProxy('-getsocksfirewallproxy', service),
    ]);
    final webOurs = _isOurs(current[0], httpPort);
    final secureOurs = _isOurs(current[1], httpPort);
    final socksOurs = _isOurs(current[2], socksPort);

    if (webOurs) {
      await _restoreSingle(
        service,
        saved['web'],
        setFlag: '-setwebproxy',
        stateFlag: '-setwebproxystate',
      );
    }
    if (secureOurs) {
      await _restoreSingle(
        service,
        saved['secure'],
        setFlag: '-setsecurewebproxy',
        stateFlag: '-setsecurewebproxystate',
      );
    }
    if (socksOurs) {
      await _restoreSingle(
        service,
        saved['socks'],
        setFlag: '-setsocksfirewallproxy',
        stateFlag: '-setsocksfirewallproxystate',
      );
    }

    final currentBypass = await _readBypassDomains(service);
    final matchesApplied =
        appliedBypass != null &&
        currentBypass != null &&
        _sameList(currentBypass, appliedBypass);
    if (currentBypass == null ||
        (appliedBypass != null
            ? !matchesApplied
            : !_isOurBypass(currentBypass))) {
      return;
    }
    final bypass = saved['bypass'];
    if (bypass is List) {
      final domains = bypass.whereType<String>().toList();
      await _ok([
        '-setproxybypassdomains',
        service,
        ...(domains.isEmpty ? const ['Empty'] : domains),
      ]);
    }
  }

  Future<void> _restoreSingle(
    String service,
    Object? raw, {
    required String setFlag,
    required String stateFlag,
  }) async {
    if (raw is! Map) return;
    final enabled = raw['enabled'] == true;
    final server = (raw['server'] as String? ?? '').trim();
    final port = (raw['port'] as num?)?.toInt() ?? 0;
    if (enabled && server.isNotEmpty && port > 0) {
      await _ok([setFlag, service, server, '$port']);
      await _ok([stateFlag, service, 'on']);
    } else {
      await _ok([stateFlag, service, 'off']);
    }
  }

  Future<void> _resetUnbackedLeftovers() async {
    final services = await listActiveServices();
    for (final service in services) {
      final current = await Future.wait([
        _readProxy('-getwebproxy', service),
        _readProxy('-getsecurewebproxy', service),
        _readProxy('-getsocksfirewallproxy', service),
      ]);
      final webOurs = _isOurs(current[0], null);
      final secureOurs = _isOurs(current[1], null);
      final socksOurs = _isOurs(current[2], null);
      if (!webOurs && !secureOurs && !socksOurs) continue;
      final bypass = await _readBypassDomains(service);
      if (bypass == null || !_isOurBypass(bypass)) continue;
      if (webOurs) await _ok(['-setwebproxystate', service, 'off']);
      if (secureOurs) {
        await _ok(['-setsecurewebproxystate', service, 'off']);
      }
      if (socksOurs) await _ok(['-setsocksfirewallproxystate', service, 'off']);
      await _ok(['-setproxybypassdomains', service, 'Empty']);
    }
  }

  Map<String, Object?>? _readBackup() {
    try {
      if (!backupFile.existsSync()) return null;
      final data = jsonDecode(backupFile.readAsStringSync());
      return data is Map<String, Object?> ? data : null;
    } catch (e) {
      AppLogger.instance.warn('System proxy backup is unreadable', error: e);
      return null;
    }
  }

  Future<bool> _ok(List<String> args) async {
    final r = await run(_tool, args);
    return r != null && r.exitCode == 0;
  }

  static bool _isOurBypass(List<String> list) {
    if (_sameList(list, bypassDomains) ||
        _sameList(list, _legacyBypassDomains) ||
        _sameList(list, loopbackBypassDomains)) {
      return true;
    }
    if (list.length < 3 ||
        !list.contains('localhost') ||
        !list.contains('127.0.0.1') ||
        !list.contains('::1')) {
      return false;
    }
    return list.every(bypassDomains.contains);
  }

  static bool _sameList(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _entryOverlapsDotLocal(String raw) {
    var v = raw.trim().toLowerCase();
    if (v.isEmpty) return false;
    if (v == 'geosite:private') return true;
    if (v.startsWith('regexp:')) {
      return v.contains('local');
    }
    for (final prefix in const ['domain:', 'full:', 'keyword:', '+.', '*.', '.']) {
      if (v.startsWith(prefix)) {
        v = v.substring(prefix.length);
      }
    }
    return v == 'local' || v.endsWith('.local');
  }

  static _Ipv4Cidr? _parseIpv4Cidr(String raw) {
    var v = raw.trim();
    if (v.isEmpty || v.contains(':')) return null;
    var prefix = 32;
    final slash = v.indexOf('/');
    if (slash >= 0) {
      final parsedPrefix = int.tryParse(v.substring(slash + 1));
      if (parsedPrefix == null || parsedPrefix < 0 || parsedPrefix > 32) {
        return null;
      }
      prefix = parsedPrefix;
      v = v.substring(0, slash);
    }
    final parts = v.split('.');
    if (parts.isEmpty || parts.length > 4) return null;
    if (slash < 0 && parts.length != 4) return null;
    var addr = 0;
    for (var i = 0; i < 4; i++) {
      final octet = i < parts.length ? int.tryParse(parts[i]) : 0;
      if (octet == null || octet < 0 || octet > 255) return null;
      addr = ((addr << 8) | octet) & 0xFFFFFFFF;
    }
    return (addr: addr, prefix: prefix);
  }

  static bool _cidrsOverlap(_Ipv4Cidr a, _Ipv4Cidr b) {
    final minPrefix = a.prefix < b.prefix ? a.prefix : b.prefix;
    final mask = minPrefix <= 0
        ? 0
        : ((0xFFFFFFFF << (32 - minPrefix)) & 0xFFFFFFFF);
    return (a.addr & mask) == (b.addr & mask);
  }

  static Future<ProcessResult?> _runTool(String exe, List<String> args) async {
    try {
      return await Process.run(exe, args);
    } on ProcessException {
      return null;
    }
  }
}

typedef _Ipv4Cidr = ({int addr, int prefix});

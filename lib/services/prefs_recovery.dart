import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../core/app_logger.dart';
import '../utils/routing_presets.dart';

enum _ProbeKind { missing, locked, corrupt, usable }

final class _ProbeResult {
  final _ProbeKind kind;
  final Uint8List? bytes;
  final Map<String, Object?>? map;

  const _ProbeResult._(this.kind, [this.bytes, this.map]);

  static const missing = _ProbeResult._(_ProbeKind.missing);
  static const locked = _ProbeResult._(_ProbeKind.locked);
  static const corrupt = _ProbeResult._(_ProbeKind.corrupt);

  factory _ProbeResult.usable(Uint8List bytes, Map<String, Object?> map) =>
      _ProbeResult._(_ProbeKind.usable, bytes, map);
}

// перезагрузка посреди записи или карантин антивируса ломают основной JSON настроек;
// чтение через байты отделяет занятый антивирусом дескриптор от битого содержимого
class PrefsRecovery {
  PrefsRecovery._();

  static const fileName = 'shared_preferences.json';
  static const backupName = 'shared_preferences.backup.json';
  static const _corruptName = 'shared_preferences.corrupt.json';

  static const _retryDelaysMs = <int>[15, 30, 60, 120, 250, 500, 750, 1000];

  static const _explicitUserKeys = <String>[
    'flutter.keqdis_servers_v2',
    'flutter.keqdis_subscriptions',
    'flutter.keqdis_settings',
    'flutter.keqdis_routing_profiles',
    'flutter.keqdis_exclude_packages',
    'flutter.keqdis_include_packages',
    'flutter.keqdis_active_server',
  ];

  static Future<void> prepare() async {
    if (!Platform.isWindows && !Platform.isLinux) return;
    try {
      await repairInAsync(await getApplicationSupportDirectory());
    } catch (e, st) {
      // починка сама не должна мешать запуску
      AppLogger.instance.warn(
        'Prefs recovery skipped',
        error: e,
        stackTrace: st,
      );
    }
  }

  static bool hasExplicitUserState(Map<String, Object?> map) {
    for (final key in _explicitUserKeys) {
      if (map.containsKey(key)) return true;
    }
    final routes = map['flutter.keqdis_routes'];
    if (routes is String && routes.trim() == '[]') return true;
    return _hasCustomizedRoutes(routes);
  }

  static bool isCustomizedRoutesRaw(Object? raw) => _hasCustomizedRoutes(raw);

  static bool hasNonEmptyUserData(Map<String, Object?> map) =>
      _nonEmptyJsonArray(map['flutter.keqdis_servers_v2']) ||
      _nonEmptyJsonArray(map['flutter.keqdis_subscriptions']) ||
      _nonEmptyJsonObject(map['flutter.keqdis_settings']) ||
      _nonEmptyJsonArray(map['flutter.keqdis_routing_profiles']) ||
      _nonEmptyListValue(map['flutter.keqdis_exclude_packages']) ||
      _nonEmptyListValue(map['flutter.keqdis_include_packages']) ||
      _hasCustomizedRoutes(map['flutter.keqdis_routes']);

  // при пустом запуске getRoutes сам пишет один маршрут defaultDirectRules: отличаем его от маршрутов человека
  static bool _hasCustomizedRoutes(Object? raw) {
    if (raw is! String) return false;
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed == '[]') return false;
    try {
      final decoded = json.decode(trimmed);
      if (decoded is! List || decoded.isEmpty) return false;
      final valid = <Map<String, Object?>>[];
      for (final item in decoded) {
        if (item is Map &&
            item.containsKey('content') &&
            item.containsKey('target')) {
          valid.add(item.cast<String, Object?>());
        }
      }
      if (valid.isEmpty) return false;
      if (valid.length > 1) return true;
      final only = valid.single;
      final apps = only['apps'];
      final preset = (only['preset'] as String? ?? '').trim();
      final ports = (only['ports'] as String? ?? '').trim();
      final network = (only['network'] as String? ?? 'any').trim();
      final sites = (only['sites'] as String? ?? '').trim();
      return only['enabled'] == false ||
          (apps is List && apps.isNotEmpty) ||
          only['content'] != 'sites' ||
          only['target'] != 'direct' ||
          sites != RoutingPresets.defaultDirectRules.trim() ||
          preset.isNotEmpty ||
          ports.isNotEmpty ||
          network != 'any' ||
          only['order'] != null;
    } catch (_) {
      return false;
    }
  }

  static bool _nonEmptyJsonArray(Object? raw) {
    if (raw is! String) return false;
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed == '[]') return false;
    try {
      final decoded = json.decode(trimmed);
      return decoded is List && decoded.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  static bool _nonEmptyJsonObject(Object? raw) {
    if (raw is! String) return false;
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed == '{}') return false;
    try {
      final decoded = json.decode(trimmed);
      return decoded is Map && decoded.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  static bool _nonEmptyListValue(Object? raw) => raw is List && raw.isNotEmpty;

  @visibleForTesting
  static Future<void> repairInAsync(Directory dir) async {
    final sep = Platform.pathSeparator;
    final prefs = File('${dir.path}$sep$fileName');
    final tmp = File('${prefs.path}.tmp');
    final backup = File('${dir.path}$sep$backupName');
    final corrupt = File('${dir.path}$sep$_corruptName');

    final p = await _probeAsync(prefs);
    if (p.kind == _ProbeKind.locked) {
      AppLogger.instance.warn(
        'Prefs file is locked by another process, keeping existing files',
      );
      return;
    }

    final t = await _probeAsync(tmp);
    final b = await _probeAsync(backup);
    await _applyRepair(
      prefs: prefs,
      tmp: tmp,
      backup: backup,
      corrupt: corrupt,
      p: p,
      t: t,
      b: b,
    );
  }

  @visibleForTesting
  static void repairIn(Directory dir) {
    final sep = Platform.pathSeparator;
    final prefs = File('${dir.path}$sep$fileName');
    final tmp = File('${prefs.path}.tmp');
    final backup = File('${dir.path}$sep$backupName');
    final corrupt = File('${dir.path}$sep$_corruptName');

    final p = _probeSync(prefs);
    if (p.kind == _ProbeKind.locked) {
      AppLogger.instance.warn(
        'Prefs file is locked by another process, keeping existing files',
      );
      return;
    }

    final t = _probeSync(tmp);
    final b = _probeSync(backup);
    _applyRepairSync(
      prefs: prefs,
      tmp: tmp,
      backup: backup,
      corrupt: corrupt,
      p: p,
      t: t,
      b: b,
    );
  }

  static _ProbeResult? _pickRecoverySource(_ProbeResult t, _ProbeResult b) {
    final tOk = t.kind == _ProbeKind.usable;
    final bOk = b.kind == _ProbeKind.usable;
    if (tOk && bOk) {
      if (!hasExplicitUserState(t.map!) && hasNonEmptyUserData(b.map!)) {
        return b;
      }
      return t;
    }
    if (tOk) return t;
    if (bOk) return b;
    return null;
  }

  static Future<void> _applyRepair({
    required File prefs,
    required File tmp,
    required File backup,
    required File corrupt,
    required _ProbeResult p,
    required _ProbeResult t,
    required _ProbeResult b,
  }) async {
    if (p.kind == _ProbeKind.usable) {
      // пустой слепок от прерванного запуска не должен затирать живой бэкап с серверами и темой
      if (!hasExplicitUserState(p.map!) &&
          b.kind == _ProbeKind.usable &&
          hasNonEmptyUserData(b.map!)) {
        await writeAtomicBytes(prefs, b.bytes!, tempSuffix: '.restore.tmp');
        _deleteQuietlySync(tmp);
        AppLogger.instance.info(
          'Prefs skeleton replaced from populated backup',
        );
        return;
      }
      _deleteQuietlySync(tmp);
      if (b.kind != _ProbeKind.locked &&
          (b.kind != _ProbeKind.usable || !listEquals(p.bytes, b.bytes))) {
        await _refreshBackupAsync(p.bytes!, backup);
      }
      return;
    }

    if (p.kind == _ProbeKind.missing) {
      final source = _pickRecoverySource(t, b);
      if (source == null) return;
      await writeAtomicBytes(prefs, source.bytes!, tempSuffix: '.restore.tmp');
      if (identical(source, t) && b.kind != _ProbeKind.locked) {
        await _refreshBackupAsync(source.bytes!, backup);
      }
      _deleteQuietlySync(tmp);
      AppLogger.instance.info('Missing prefs file restored from backup');
      return;
    }

    AppLogger.instance.error('Prefs file is unreadable, recovering');
    _saveCorruptCopySync(prefs, corrupt);

    final source = _pickRecoverySource(t, b);
    if (source != null) {
      await writeAtomicBytes(prefs, source.bytes!, tempSuffix: '.restore.tmp');
      if (identical(source, t) && b.kind != _ProbeKind.locked) {
        await _refreshBackupAsync(source.bytes!, backup);
      }
      _deleteQuietlySync(tmp);
      AppLogger.instance.info('Prefs restored from backup');
      return;
    }

    _deleteQuietlySync(prefs);
    if (t.kind == _ProbeKind.corrupt) _deleteQuietlySync(tmp);
  }

  static void _applyRepairSync({
    required File prefs,
    required File tmp,
    required File backup,
    required File corrupt,
    required _ProbeResult p,
    required _ProbeResult t,
    required _ProbeResult b,
  }) {
    if (p.kind == _ProbeKind.usable) {
      if (!hasExplicitUserState(p.map!) &&
          b.kind == _ProbeKind.usable &&
          hasNonEmptyUserData(b.map!)) {
        _writeAtomicBytesSync(
          prefs,
          pBytes: b.bytes!,
          tempSuffix: '.restore.tmp',
        );
        _deleteQuietlySync(tmp);
        AppLogger.instance.info(
          'Prefs skeleton replaced from populated backup',
        );
        return;
      }
      _deleteQuietlySync(tmp);
      if (b.kind != _ProbeKind.locked &&
          (b.kind != _ProbeKind.usable || !listEquals(p.bytes, b.bytes))) {
        _refreshBackupSync(p.bytes!, backup);
      }
      return;
    }

    if (p.kind == _ProbeKind.missing) {
      final source = _pickRecoverySource(t, b);
      if (source == null) return;
      _writeAtomicBytesSync(
        prefs,
        pBytes: source.bytes!,
        tempSuffix: '.restore.tmp',
      );
      if (identical(source, t) && b.kind != _ProbeKind.locked) {
        _refreshBackupSync(source.bytes!, backup);
      }
      _deleteQuietlySync(tmp);
      AppLogger.instance.info('Missing prefs file restored from backup');
      return;
    }

    AppLogger.instance.error('Prefs file is unreadable, recovering');
    _saveCorruptCopySync(prefs, corrupt);

    final source = _pickRecoverySource(t, b);
    if (source != null) {
      _writeAtomicBytesSync(
        prefs,
        pBytes: source.bytes!,
        tempSuffix: '.restore.tmp',
      );
      if (identical(source, t) && b.kind != _ProbeKind.locked) {
        _refreshBackupSync(source.bytes!, backup);
      }
      _deleteQuietlySync(tmp);
      AppLogger.instance.info('Prefs restored from backup');
      return;
    }

    _deleteQuietlySync(prefs);
    if (t.kind == _ProbeKind.corrupt) _deleteQuietlySync(tmp);
  }

  static void _saveCorruptCopySync(File prefs, File corrupt) {
    try {
      if (prefs.existsSync() && prefs.lengthSync() > 0) {
        prefs.copySync(corrupt.path);
      }
    } catch (_) {}
  }

  static void _deleteQuietlySync(File file) {
    try {
      if (file.existsSync()) file.deleteSync();
    } catch (_) {}
  }

  static Future<void> _refreshBackupAsync(Uint8List bytes, File backup) async {
    try {
      await writeAtomicBytes(backup, bytes);
    } catch (_) {}
  }

  static void _refreshBackupSync(Uint8List bytes, File backup) {
    try {
      _writeAtomicBytesSync(backup, pBytes: bytes);
    } catch (_) {}
  }

  // FlushFileBuffers до rename: иначе журнал NTFS после перезагрузки поднимает имя с нулями вместо данных
  static Future<void> writeAtomicBytes(
    File target,
    Uint8List bytes, {
    String tempSuffix = '.tmp',
  }) async {
    await target.parent.create(recursive: true);
    final temp = File('${target.path}$tempSuffix');
    await temp.writeAsBytes(bytes, flush: true);
    for (var i = 0; ; i++) {
      try {
        await temp.rename(target.path);
        return;
      } on FileSystemException {
        if (i >= 5) break;
        await Future<void>.delayed(Duration(milliseconds: 15 << i));
      }
    }
    await target.writeAsBytes(bytes, flush: true);
    try {
      if (await temp.exists()) await temp.delete();
    } catch (_) {}
  }

  static void _writeAtomicBytesSync(
    File target, {
    required Uint8List pBytes,
    String tempSuffix = '.tmp',
  }) {
    target.parent.createSync(recursive: true);
    final temp = File('${target.path}$tempSuffix');
    temp.writeAsBytesSync(pBytes, flush: true);
    for (var i = 0; ; i++) {
      try {
        temp.renameSync(target.path);
        return;
      } on FileSystemException {
        if (i >= 5) break;
        sleep(Duration(milliseconds: 15 << i));
      }
    }
    target.writeAsBytesSync(pBytes, flush: true);
    _deleteQuietlySync(temp);
  }

  static _ProbeResult _decodeBytes(Uint8List bytes) {
    if (bytes.isEmpty) return _ProbeResult.corrupt;
    try {
      final text = utf8.decode(bytes);
      if (text.isEmpty) return _ProbeResult.corrupt;
      final decoded = json.decode(text);
      if (decoded is! Map) return _ProbeResult.corrupt;
      return _ProbeResult.usable(bytes, decoded.cast<String, Object?>());
    } catch (_) {
      return _ProbeResult.corrupt;
    }
  }

  static Future<_ProbeResult> _probeAsync(File file) async {
    for (var attempt = 0; ; attempt++) {
      try {
        final bytes = await file.readAsBytes();
        return _decodeBytes(bytes);
      } on PathNotFoundException {
        return _ProbeResult.missing;
      } on FileSystemException {
        if (!file.existsSync()) return _ProbeResult.missing;
        if (attempt >= _retryDelaysMs.length) return _ProbeResult.locked;
        await Future<void>.delayed(
          Duration(milliseconds: _retryDelaysMs[attempt]),
        );
      }
    }
  }

  static _ProbeResult _probeSync(File file) {
    for (var attempt = 0; ; attempt++) {
      try {
        final bytes = file.readAsBytesSync();
        return _decodeBytes(bytes);
      } on PathNotFoundException {
        return _ProbeResult.missing;
      } on FileSystemException {
        if (!file.existsSync()) return _ProbeResult.missing;
        // короткий повтор и для синхронных вызовов, когда антивирус сканирует файл на лету
        if (attempt >= 4) return _ProbeResult.locked;
        sleep(Duration(milliseconds: 15 << attempt));
      }
    }
  }
}

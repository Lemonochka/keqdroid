import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import '../utils/off_ui_isolate.dart';
import 'prefs_recovery.dart';

enum _LoadKind { missing, locked, corrupt, usable }

final class _LoadedPrefs {
  final _LoadKind kind;
  final Map<String, Object>? map;

  const _LoadedPrefs._(this.kind, [this.map]);

  static const missing = _LoadedPrefs._(_LoadKind.missing);
  static const locked = _LoadedPrefs._(_LoadKind.locked);
  static const corrupt = _LoadedPrefs._(_LoadKind.corrupt);

  factory _LoadedPrefs.usable(Map<String, Object> map) =>
      _LoadedPrefs._(_LoadKind.usable, map);
}

// Тот же файл и формат, что у SharedPreferencesWindows 2.4.1, но тот писал весь файл синхронно в потоке
// интерфейса: 575 КБ стоили 5,7 мс в медиане и до 22 мс (замер 18.11.2026). Запись начинается сразу,
// не по таймеру: закрытие окна без трея гасит процесс мимо Dart
class WindowsPrefsStore extends SharedPreferencesStorePlatform {
  WindowsPrefsStore({Future<Directory> Function()? directory})
    : _directory = directory ?? getApplicationSupportDirectory;

  static const fileName = PrefsRecovery.fileName;
  static const _backupName = PrefsRecovery.backupName;
  static const _prefix = 'flutter.';
  static const _readRetryDelaysMs = <int>[15, 30, 60, 120, 250, 500, 750, 1000];
  static const _throttledBackupMinGapMs = 5000;

  static const _immediateBackupKeys = <String>[
    'flutter.keqdis_subscriptions',
    'flutter.keqdis_settings',
    'flutter.keqdis_routes',
    'flutter.keqdis_routing_profiles',
    'flutter.keqdis_exclude_packages',
    'flutter.keqdis_include_packages',
  ];

  static const _throttledBackupKeys = <String>[
    'flutter.keqdis_servers_v2',
    'flutter.keqdis_active_server',
  ];

  final Future<Directory> Function() _directory;
  final Stopwatch _backupClock = Stopwatch()..start();
  Map<String, Object>? _cache;
  File? _file;
  File? _backupFile;
  Future<Map<String, Object>>? _loading;
  Future<void>? _writing;
  Future<void> _backupChain = Future<void>.value();
  var _backupWriteInFlight = false;
  var _dirty = false;
  var _lastOk = true;
  var _preserveLockedBackup = false;
  var _unloadedDueToLock = false;
  var _explicitlyRemovedUserState = false;
  var _backupSyncedOnce = false;
  var _deferredThrottledBackup = false;
  Uint8List? _lastEncodedBytes;
  Map<String, Object>? _lastEncodedSnapshot;
  Map<String, Object>? _lastBackupSnapshot;
  int? _lastThrottledBackupMs;

  static void register() =>
      SharedPreferencesStorePlatform.instance = WindowsPrefsStore();

  static Future<void> flushInstance() async {
    final store = SharedPreferencesStorePlatform.instance;
    if (store is WindowsPrefsStore) await store.flush();
  }

  @visibleForTesting
  bool get hasPendingWrite => _dirty;

  Future<void> flush() async {
    if (_dirty && _loading == null) {
      _writing ??= _drain();
    }
    while (_loading != null ||
        _writing != null ||
        _backupWriteInFlight ||
        (_deferredThrottledBackup && !_preserveLockedBackup)) {
      final loading = _loading;
      if (loading != null) await loading;
      final writing = _writing;
      if (writing != null) await writing;
      if (_backupWriteInFlight) {
        await _backupChain;
        continue;
      }
      if (_deferredThrottledBackup && !_preserveLockedBackup) {
        _deferredThrottledBackup = false;
        final backup = _backupFile;
        final bytes = _lastEncodedBytes;
        final snapshot = _lastEncodedSnapshot;
        _lastEncodedBytes = null;
        _lastEncodedSnapshot = null;
        if (backup != null &&
            bytes != null &&
            snapshot != null &&
            (PrefsRecovery.hasExplicitUserState(snapshot) ||
                _explicitlyRemovedUserState)) {
          await _enqueueBackupWrite(backup, bytes, snapshot);
        }
      }
    }
  }

  Future<void> _enqueueBackupWrite(
    File backup,
    Uint8List bytes,
    Map<String, Object> snapshot,
  ) {
    _backupWriteInFlight = true;
    late final Future<void> next;
    next = _backupChain
        .then((_) async {
          try {
            await PrefsRecovery.writeAtomicBytes(backup, bytes);
            _recordBackupSynced(snapshot);
          } catch (_) {}
        })
        .whenComplete(() {
          if (identical(_backupChain, next)) {
            _backupWriteInFlight = false;
          }
        });
    return _backupChain = next;
  }

  Future<Map<String, Object>> _read() {
    final cached = _cache;
    if (cached != null) return Future.value(cached);
    return _loading ??= _load();
  }

  static _LoadedPrefs _decodeLoadedBytes(Uint8List bytes) {
    if (bytes.isEmpty) return _LoadedPrefs.corrupt;
    try {
      final text = utf8.decode(bytes);
      if (text.isEmpty) return _LoadedPrefs.corrupt;
      final data = json.decode(text);
      if (data is! Map) return _LoadedPrefs.corrupt;
      return _LoadedPrefs.usable(Map<String, Object>.from(data));
    } catch (_) {
      return _LoadedPrefs.corrupt;
    }
  }

  static Future<_LoadedPrefs> _readFileWithRetry(File file) async {
    for (var attempt = 0; ; attempt++) {
      try {
        final bytes = await file.readAsBytes();
        return _decodeLoadedBytes(bytes);
      } on PathNotFoundException {
        return _LoadedPrefs.missing;
      } on FileSystemException {
        if (!file.existsSync()) return _LoadedPrefs.missing;
        if (attempt >= _readRetryDelaysMs.length) return _LoadedPrefs.locked;
        await Future<void>.delayed(
          Duration(milliseconds: _readRetryDelaysMs[attempt]),
        );
      }
    }
  }

  Future<Map<String, Object>> _load() async {
    var healDisk = false;
    try {
      final dir = await _directory();
      final sep = Platform.pathSeparator;
      final file = File('${dir.path}$sep$fileName');
      final tmp = File('${file.path}.tmp');
      final backup = File('${dir.path}$sep$_backupName');
      _file = file;
      _backupFile = backup;

      final p = await _readFileWithRetry(file);
      if (p.kind == _LoadKind.usable) {
        var chosen = p.map!;
        if (!PrefsRecovery.hasExplicitUserState(chosen)) {
          final b = await _readFileWithRetry(backup);
          if (b.kind == _LoadKind.usable &&
              PrefsRecovery.hasNonEmptyUserData(b.map!)) {
            chosen = b.map!;
            healDisk = true;
          } else if (b.kind == _LoadKind.locked) {
            _preserveLockedBackup = true;
          }
        }
        return _cache ??= chosen;
      }

      final t = await _readFileWithRetry(tmp);
      final b = await _readFileWithRetry(backup);
      if (t.kind == _LoadKind.usable) {
        if (!PrefsRecovery.hasExplicitUserState(t.map!) &&
            b.kind == _LoadKind.usable &&
            PrefsRecovery.hasNonEmptyUserData(b.map!)) {
          healDisk = p.kind != _LoadKind.locked;
          return _cache ??= b.map!;
        }
        healDisk = p.kind != _LoadKind.locked;
        return _cache ??= t.map!;
      }
      if (b.kind == _LoadKind.usable) {
        healDisk = p.kind != _LoadKind.locked;
        return _cache ??= b.map!;
      }
      if (p.kind == _LoadKind.locked) {
        _unloadedDueToLock = true;
        _preserveLockedBackup = b.kind == _LoadKind.locked;
      } else if (b.kind == _LoadKind.locked) {
        _preserveLockedBackup = true;
      }
      return _cache ??= <String, Object>{};
    } finally {
      _loading = null;
      if (healDisk && _cache != null) {
        _dirty = true;
        _writing ??= _drain();
      }
    }
  }

  void _recordBackupSynced(Map<String, Object> snapshot) {
    _backupSyncedOnce = true;
    if (!PrefsRecovery.hasExplicitUserState(snapshot)) {
      _explicitlyRemovedUserState = false;
    }
    _lastBackupSnapshot = <String, Object>{
      for (final key in _immediateBackupKeys)
        if (snapshot.containsKey(key)) key: snapshot[key]!,
      for (final key in _throttledBackupKeys)
        if (snapshot.containsKey(key)) key: snapshot[key]!,
    };
    _lastThrottledBackupMs = _backupClock.elapsedMilliseconds;
  }

  bool _shouldRefreshBackup(Map<String, Object> snapshot, File backup) {
    if (_preserveLockedBackup || _unloadedDueToLock) return false;
    final hasUser = PrefsRecovery.hasExplicitUserState(snapshot);
    if (!hasUser) {
      return _explicitlyRemovedUserState &&
          (_backupSyncedOnce || backup.existsSync());
    }
    if (!_backupSyncedOnce || !backup.existsSync()) return true;
    final prev = _lastBackupSnapshot;
    if (prev == null) return true;
    for (final key in _immediateBackupKeys) {
      if (prev[key] != snapshot[key]) return true;
    }
    var throttledChanged = false;
    for (final key in _throttledBackupKeys) {
      if (prev[key] != snapshot[key]) {
        throttledChanged = true;
        break;
      }
    }
    if (throttledChanged) {
      final lastMs = _lastThrottledBackupMs;
      if (lastMs == null ||
          _backupClock.elapsedMilliseconds - lastMs >=
              _throttledBackupMinGapMs) {
        return true;
      }
      _deferredThrottledBackup = true;
    }
    return false;
  }

  // при загруженном кэше изменение и запись ставятся синхронно: flush перед выходом их уже видит
  Future<bool> _mutate(void Function(Map<String, Object> prefs) change) {
    final cached = _cache;
    if (cached != null) {
      change(cached);
      return _save();
    }
    return _read().then((prefs) {
      change(prefs);
      return _save();
    });
  }

  Future<bool> _save() {
    _dirty = true;
    return (_writing ??= _drain()).then((_) => _lastOk);
  }

  static Uint8List _encodePrefsBytes(Map<String, Object> snapshot) =>
      Uint8List.fromList(utf8.encode(json.encode(snapshot)));

  static bool _isLargePrefs(Map<String, Object> prefs) {
    var chars = 0;
    for (final v in prefs.values) {
      if (v is String) {
        chars += v.length;
        if (chars >= 65536) return true;
      }
    }
    return false;
  }

  Future<void> _drain() async {
    try {
      while (_dirty) {
        await Future<void>.value();
        _dirty = false;
        final file = _file;
        final prefs = _cache;
        if (file == null || prefs == null) break;
        try {
          if (_unloadedDueToLock) {
            final retry = await _readFileWithRetry(file);
            if (retry.kind == _LoadKind.locked) {
              _lastOk = false;
              if (!_dirty) {
                _dirty = true;
                break;
              }
              continue;
            }
            if (retry.kind == _LoadKind.usable) {
              if (retry.map!.containsKey('flutter.keqdis_routes') &&
                  prefs.containsKey('flutter.keqdis_routes') &&
                  !PrefsRecovery.isCustomizedRoutesRaw(
                    prefs['flutter.keqdis_routes'],
                  ) &&
                  (prefs['flutter.keqdis_routes'] as String?)?.trim() != '[]') {
                prefs['flutter.keqdis_routes'] =
                    retry.map!['flutter.keqdis_routes']!;
              }
              for (final entry in retry.map!.entries) {
                prefs.putIfAbsent(entry.key, () => entry.value);
              }
            }
            _unloadedDueToLock = false;
            if (_preserveLockedBackup && _backupFile != null) {
              final bCheck = await _readFileWithRetry(_backupFile!);
              if (bCheck.kind != _LoadKind.locked) {
                _preserveLockedBackup = false;
              }
            }
          }

          final snapshot = Map<String, Object>.of(prefs);
          final bytes = _isLargePrefs(snapshot)
              ? await OffUiIsolate.run(
                  _encodePrefsBytes,
                  snapshot,
                  debugName: 'encodeWindowsPrefs',
                )
              : _encodePrefsBytes(snapshot);
          await file.parent.create(recursive: true);
          final backup =
              _backupFile ??
              File('${file.parent.path}${Platform.pathSeparator}$_backupName');
          // FlushFileBuffers на .tmp до замены и повтор при сканировании Защитником:
          // иначе обрезка основного файла на месте оставляет нули при перезагрузке
          final tmp = File('${file.path}.tmp');
          await tmp.writeAsBytes(bytes, flush: true);
          var renamed = false;
          for (var i = 0; i <= 5; i++) {
            try {
              await tmp.rename(file.path);
              renamed = true;
              break;
            } on FileSystemException {
              if (i == 5) break;
              await Future<void>.delayed(Duration(milliseconds: 15 << i));
            }
          }
          if (!renamed) {
            if (!_preserveLockedBackup &&
                (PrefsRecovery.hasExplicitUserState(snapshot) ||
                    _explicitlyRemovedUserState)) {
              await _enqueueBackupWrite(backup, bytes, snapshot);
            }
            await file.writeAsBytes(bytes, flush: true);
            await tmp.delete().catchError((_) => tmp);
          }
          if (_shouldRefreshBackup(snapshot, backup)) {
            _deferredThrottledBackup = false;
            _lastEncodedBytes = null;
            _lastEncodedSnapshot = null;
            await _enqueueBackupWrite(backup, bytes, snapshot);
          } else if (_deferredThrottledBackup) {
            _lastEncodedBytes = bytes;
            _lastEncodedSnapshot = snapshot;
          } else {
            _lastEncodedBytes = null;
            _lastEncodedSnapshot = null;
          }
          _lastOk = true;
        } catch (_) {
          _lastOk = false;
          if (!_dirty) {
            _dirty = true;
            break;
          }
        }
      }
    } finally {
      _writing = null;
    }
  }

  bool _matches(String key, PreferencesFilter filter) =>
      key.startsWith(filter.prefix) &&
      (filter.allowList?.contains(key) ?? true);

  @override
  Future<bool> clear() => clearWithParameters(
    ClearParameters(filter: PreferencesFilter(prefix: _prefix)),
  );

  @override
  Future<bool> clearWithPrefix(String prefix) => clearWithParameters(
    ClearParameters(filter: PreferencesFilter(prefix: prefix)),
  );

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) =>
      _mutate((prefs) {
        final before = PrefsRecovery.hasExplicitUserState(prefs);
        prefs.removeWhere((key, _) => _matches(key, parameters.filter));
        if (before && !PrefsRecovery.hasExplicitUserState(prefs)) {
          _explicitlyRemovedUserState = true;
        }
      });

  @override
  Future<Map<String, Object>> getAll() => getAllWithParameters(
    GetAllParameters(filter: PreferencesFilter(prefix: _prefix)),
  );

  @override
  Future<Map<String, Object>> getAllWithPrefix(String prefix) =>
      getAllWithParameters(
        GetAllParameters(filter: PreferencesFilter(prefix: prefix)),
      );

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async {
    final cache = await _read();
    if (_dirty && _loading == null) {
      await (_writing ??= _drain());
    }
    final all = Map<String, Object>.from(cache);
    all.removeWhere((key, _) => !_matches(key, parameters.filter));
    return all;
  }

  @override
  Future<bool> remove(String key) => _mutate((prefs) {
    final before = PrefsRecovery.hasExplicitUserState(prefs);
    prefs.remove(key);
    if (before && !PrefsRecovery.hasExplicitUserState(prefs)) {
      _explicitlyRemovedUserState = true;
    }
  });

  @override
  Future<bool> setValue(String valueType, String key, Object value) =>
      _mutate((prefs) {
        final before = PrefsRecovery.hasExplicitUserState(prefs);
        prefs[key] = value;
        final after = PrefsRecovery.hasExplicitUserState(prefs);
        if (after) {
          _explicitlyRemovedUserState = false;
        } else if (before) {
          _explicitlyRemovedUserState = true;
        }
      });
}

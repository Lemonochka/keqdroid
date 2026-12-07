import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../utils/gtk_css_colors.dart';
import '../utils/system_accent.dart';
import '../utils/system_theme.dart';
import 'vpn_native_bridge.dart';

/// Платформенный источник системной палитры и подписки на её изменения.
abstract class SystemThemeSource {
  Future<SystemThemeSnapshot?> read();

  Future<void> startWatch(void Function() onChanged);

  Future<void> stopWatch();

  /// Подсказывает провайдеру перечитать палитру при показе окна (например, если
  /// на Linux ещё не было каталогов `gtk-4.0`/`gtk-3.0`, за которыми можно следить).
  bool get shouldRefreshOnVisible => false;
}

class NoopSystemThemeSource implements SystemThemeSource {
  const NoopSystemThemeSource();

  @override
  Future<SystemThemeSnapshot?> read() async => null;

  @override
  Future<void> startWatch(void Function() onChanged) async {}

  @override
  Future<void> stopWatch() async {}

  @override
  bool get shouldRefreshOnVisible => false;
}

/// Фабрика источника для текущей ОС. В `FLUTTER_TEST` возвращает no-op, чтобы
/// локальный `~/.config/gtk-4.0/gtk.css` машины не протекал в виджет-тесты.
SystemThemeSource createSystemThemeSource() {
  if (Platform.environment.containsKey('FLUTTER_TEST')) {
    return const NoopSystemThemeSource();
  }
  if (Platform.isLinux) return LinuxSystemThemeSource();
  if (Platform.isAndroid || Platform.isWindows || Platform.isMacOS) {
    return ChannelSystemThemeSource();
  }
  return const NoopSystemThemeSource();
}

/// Разбирает значение `org.freedesktop.appearance accent-color` из XDG-портала.
/// По спецификации тип `(ddd)` со значениями в `[0.0, 1.0]`, но старые версии
/// `xdg-desktop-portal-cosmic` отдавали массив `ad` — принимаем оба варианта.
@visibleForTesting
Color? parsePortalAccentValue(DBusValue raw) {
  DBusValue current = raw;
  for (var depth = 0; depth < 4 && current is DBusVariant; depth++) {
    current = current.value;
  }

  final List<DBusValue> items;
  if (current is DBusStruct) {
    items = current.children.toList(growable: false);
  } else if (current is DBusArray) {
    items = current.children;
  } else {
    return null;
  }
  if (items.length != 3) return null;

  final rgb = <int>[];
  for (final item in items) {
    if (item is! DBusDouble) return null;
    final v = item.value;
    // по спецификации портала значения вне [0, 1] означают «цвет не задан»
    if (!v.isFinite || v < 0.0 || v > 1.0) return null;
    rgb.add((v * 255.0).round().clamp(0, 255));
  }
  return Color.fromARGB(0xFF, rgb[0], rgb[1], rgb[2]);
}

/// Источник системной темы на Linux: GTK CSS (`gtk-4.0`, затем `gtk-3.0`) с
/// inotify-наблюдением за прочитанными каталогами и ленивым фоллбэком на XDG-портал.
class LinuxSystemThemeSource implements SystemThemeSource {
  static const _portalService = 'org.freedesktop.portal.Desktop';
  static const _portalPath = '/org/freedesktop/portal/desktop';
  static const _portalInterface = 'org.freedesktop.portal.Settings';
  static const _appearanceNs = 'org.freedesktop.appearance';
  static const _accentKey = 'accent-color';
  static const _portalTimeout = Duration(milliseconds: 500);

  final String? _configDirOverride;
  final bool _enablePortal;

  final Map<String, StreamSubscription<FileSystemEvent>> _dirSubs = {};
  Set<String> _desiredDirs = {};
  Set<String> _watchedBasenames = {'gtk.css'};
  bool _hasMissingDefaultDir = false;

  bool _watching = false;
  int _watchGen = 0;
  void Function()? _onChanged;

  DBusClient? _dbusClient;
  StreamSubscription<DBusSignal>? _portalSub;
  bool _portalReachable = false;
  bool _lastNeededPortal = false;
  bool _watchWarned = false;

  LinuxSystemThemeSource({String? configDir, bool enablePortal = true})
    : _configDirOverride = configDir,
      _enablePortal = enablePortal;

  @override
  bool get shouldRefreshOnVisible => _hasMissingDefaultDir;

  String? _resolveConfigDir() {
    if (_configDirOverride != null) return _configDirOverride;
    final xdg = Platform.environment['XDG_CONFIG_HOME'];
    if (xdg != null && xdg.isNotEmpty) return xdg;
    final home = Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) return p.join(home, '.config');
    return null;
  }

  @override
  Future<SystemThemeSnapshot?> read() async {
    final configDir = _resolveConfigDir();
    final readResult = configDir == null
        ? null
        : _readGtkCssFromConfigDir(configDir);

    if (readResult != null) {
      _desiredDirs = readResult.dirs;
      _watchedBasenames = readResult.basenames;
      _hasMissingDefaultDir = readResult.hasMissingDefaultDir;
      if (_watching) _syncDirWatchers();

      if (readResult.palette != null) {
        _lastNeededPortal = false;
        // GTK CSS даёт полную палитру: держим ноль D-Bus сокетов
        await _closePortal();
        return snapshotFromGtkPalette(readResult.palette!);
      }
    }

    if (!_enablePortal) return null;

    _lastNeededPortal = true;
    final gen = _watchGen;
    final accent = await _readPortalAccent();
    if (_watching && gen == _watchGen && _portalReachable) {
      _ensurePortalSignalSubscription();
    }
    if (accent == null) return null;
    return snapshotFromSeed(accent, source: 'portal');
  }

  ({
    GtkCssPalette? palette,
    Set<String> dirs,
    Set<String> basenames,
    bool hasMissingDefaultDir,
  })
  _readGtkCssFromConfigDir(String configDir) {
    final gtk4Dir = p.join(configDir, 'gtk-4.0');
    final gtk3Dir = p.join(configDir, 'gtk-3.0');
    final dirs = <String>{gtk4Dir, gtk3Dir};
    final basenames = <String>{'gtk.css'};
    final resolvedByLogical = <String, String>{};

    GtkCssLoadedFile? loadFile(String logicalPath) {
      basenames.add(p.basename(logicalPath));
      dirs.add(p.dirname(logicalPath));
      try {
        final file = File(logicalPath);
        if (!file.existsSync()) return null;
        final resolved = file.resolveSymbolicLinksSync();
        resolvedByLogical[logicalPath] = resolved;
        dirs.add(p.dirname(resolved));
        basenames.add(p.basename(resolved));
        // stat до чтения: не читаем FIFO/устройства и файлы больше 64 КиБ
        final stat = FileStat.statSync(resolved);
        if (stat.type != FileSystemEntityType.file ||
            stat.size > kMaxGtkCssFileBytes) {
          return null;
        }
        return (
          canonicalKey: resolved,
          content: File(resolved).readAsStringSync(),
        );
      } catch (_) {
        return null;
      }
    }

    String? resolveImport(String currentPath, String target) {
      if (p.isAbsolute(target)) return p.normalize(target);
      final logicalCandidate = p.normalize(
        p.join(p.dirname(currentPath), target),
      );
      if (File(logicalCandidate).existsSync()) return logicalCandidate;
      // если gtk.css — симлинк в репозиторий дотфайлов, соседний импорт может лежать рядом с целью
      final resolvedCurrent = resolvedByLogical[currentPath];
      if (resolvedCurrent != null) {
        final resolvedCandidate = p.normalize(
          p.join(p.dirname(resolvedCurrent), target),
        );
        if (File(resolvedCandidate).existsSync()) return resolvedCandidate;
      }
      return logicalCandidate;
    }

    final gtk4 = parseGtkCssDocument(
      p.join(gtk4Dir, 'gtk.css'),
      loadFile: loadFile,
      resolveImport: resolveImport,
    );
    final palette =
        gtk4 ??
        parseGtkCssDocument(
          p.join(gtk3Dir, 'gtk.css'),
          loadFile: loadFile,
          resolveImport: resolveImport,
        );

    final hasMissingDefaultDir =
        !Directory(gtk4Dir).existsSync() || !Directory(gtk3Dir).existsSync();
    return (
      palette: palette,
      dirs: dirs,
      basenames: basenames,
      hasMissingDefaultDir: hasMissingDefaultDir,
    );
  }

  @override
  Future<void> startWatch(void Function() onChanged) async {
    final gen = ++_watchGen;
    _watching = true;
    _onChanged = onChanged;

    if (_desiredDirs.isEmpty) {
      final configDir = _resolveConfigDir();
      if (configDir != null) {
        final gtk4Dir = p.join(configDir, 'gtk-4.0');
        final gtk3Dir = p.join(configDir, 'gtk-3.0');
        _desiredDirs = {gtk4Dir, gtk3Dir};
        _hasMissingDefaultDir =
            !Directory(gtk4Dir).existsSync() ||
            !Directory(gtk3Dir).existsSync();
      }
    }
    _syncDirWatchers();

    if (_enablePortal && _lastNeededPortal && _portalReachable) {
      if (gen == _watchGen) {
        _ensurePortalSignalSubscription();
      }
    }
  }

  @override
  Future<void> stopWatch() async {
    _watchGen++;
    _watching = false;
    _onChanged = null;

    final subs = _dirSubs.values.toList();
    _dirSubs.clear();
    for (final sub in subs) {
      try {
        await sub.cancel();
      } catch (_) {}
    }
    await _closePortal();
  }

  void _syncDirWatchers() {
    final activeDirs = <String>{};
    for (final dir in _desiredDirs) {
      try {
        if (Directory(dir).existsSync()) activeDirs.add(dir);
      } catch (_) {}
    }

    for (final removed
        in _dirSubs.keys.where((d) => !activeDirs.contains(d)).toList()) {
      final sub = _dirSubs.remove(removed);
      if (sub != null) unawaited(sub.cancel().catchError((_) {}));
    }

    for (final dir in activeDirs) {
      if (_dirSubs.containsKey(dir)) continue;
      try {
        final sub = Directory(dir)
            .watch(recursive: false)
            .listen(
              _onDirEvent,
              onError: (Object err) {
                final stale = _dirSubs.remove(dir);
                if (stale != null) unawaited(stale.cancel().catchError((_) {}));
              },
            );
        _dirSubs[dir] = sub;
      } catch (e) {
        if (!_watchWarned) {
          _watchWarned = true;
          AppLogger.instance.warn(
            'Linux system theme watch unavailable for $dir',
            error: e,
          );
        }
      }
    }
  }

  void _onDirEvent(FileSystemEvent event) {
    if (!_watching) return;
    bool matches(String? path) {
      if (path == null || path.isEmpty) return false;
      final name = p.basename(path);
      return name.endsWith('.css') || _watchedBasenames.contains(name);
    }

    final relevant =
        matches(event.path) ||
        (event is FileSystemMoveEvent && matches(event.destination));
    if (relevant) {
      _onChanged?.call();
    }
  }

  DBusClient? _ensureDbusClient() {
    if (_dbusClient != null) return _dbusClient;
    try {
      return _dbusClient = DBusClient.session();
    } catch (_) {
      return null;
    }
  }

  Future<Color?> _readPortalAccent() async {
    final client = _ensureDbusClient();
    if (client == null) {
      _portalReachable = false;
      return null;
    }

    final portal = DBusRemoteObject(
      client,
      name: _portalService,
      path: DBusObjectPath(_portalPath),
    );
    final args = [
      const DBusString(_appearanceNs),
      const DBusString(_accentKey),
    ];

    Future<DBusMethodSuccessResponse> call(String method) => portal
        .callMethod(_portalInterface, method, args)
        .timeout(_portalTimeout);

    try {
      final reply = await call('ReadOne');
      _portalReachable = true;
      return reply.values.isEmpty
          ? null
          : parsePortalAccentValue(reply.values.first);
    } on DBusMethodResponseException catch (e) {
      if (e.errorName == 'org.freedesktop.DBus.Error.UnknownMethod') {
        try {
          final reply = await call('Read');
          _portalReachable = true;
          return reply.values.isEmpty
              ? null
              : parsePortalAccentValue(reply.values.first);
        } on DBusMethodResponseException catch (e2) {
          if (e2.errorName == 'org.freedesktop.portal.Error.NotFound') {
            _portalReachable = true;
            return null;
          }
          await _closePortal();
          return null;
        } catch (_) {
          await _closePortal();
          return null;
        }
      }
      if (e.errorName == 'org.freedesktop.portal.Error.NotFound') {
        // портал жив, но акцент пока не задан — подписка поймает, когда его выберут
        _portalReachable = true;
        return null;
      }
      await _closePortal();
      return null;
    } catch (_) {
      await _closePortal();
      return null;
    }
  }

  void _ensurePortalSignalSubscription() {
    if (_portalSub != null || !_watching) return;
    final client = _dbusClient;
    if (client == null) return;
    final portal = DBusRemoteObject(
      client,
      name: _portalService,
      path: DBusObjectPath(_portalPath),
    );
    final stream = DBusRemoteObjectSignalStream(
      object: portal,
      interface: _portalInterface,
      name: 'SettingChanged',
      signature: DBusSignature('ssv'),
    );
    _portalSub = stream.listen(
      (signal) {
        if (!_watching || signal.values.length < 2) return;
        final ns = signal.values[0];
        final key = signal.values[1];
        if (ns is DBusString &&
            key is DBusString &&
            ns.value == _appearanceNs &&
            key.value == _accentKey) {
          _onChanged?.call();
        }
      },
      onError: (_) {
        unawaited(_closePortal());
      },
    );
  }

  Future<void> _closePortal() async {
    _portalReachable = false;
    // в dbus 0.7.13 close() не выставляет _socketClosed: сначала отменяем подписку,
    // чтобы RemoveMatch ушёл до закрытия сокета
    final sub = _portalSub;
    _portalSub = null;
    if (sub != null) {
      try {
        await sub.cancel();
      } catch (_) {}
    }
    final client = _dbusClient;
    _dbusClient = null;
    if (client != null) {
      try {
        await client.close();
      } catch (_) {}
    }
  }
}

/// Источник системной темы на Android, Windows и macOS.
/// Нативная сторона шлёт только тик `onChanged` по каналу `keqdroid/system_theme`,
/// значения всегда читаются здесь одним путём.
class ChannelSystemThemeSource implements SystemThemeSource {
  static const MethodChannel channel = MethodChannel('keqdroid/system_theme');

  final MethodChannel _channel;
  int _watchGen = 0;
  void Function()? _onChanged;

  ChannelSystemThemeSource({MethodChannel? methodChannel})
    : _channel = methodChannel ?? channel;

  @override
  bool get shouldRefreshOnVisible => false;

  @override
  Future<SystemThemeSnapshot?> read() async {
    if (Platform.isAndroid) {
      try {
        final palette = await DynamicColorPlugin.getCorePalette();
        if (palette != null) {
          return snapshotFromCorePalette(palette);
        }
      } catch (_) {}

      final candidates = await VpnNativeBridge.getSystemAccentCandidates();
      final picked = pickSystemAccent(candidates);
      if (picked != null) {
        return snapshotFromSeed(
          picked.color,
          source: 'android-${picked.source.name}',
        );
      }
      return null;
    }

    if (Platform.isWindows || Platform.isMacOS) {
      try {
        final accent = await DynamicColorPlugin.getAccentColor();
        if (accent != null) {
          return snapshotFromSeed(accent, source: 'accent');
        }
      } catch (_) {}
    }

    return null;
  }

  @override
  Future<void> startWatch(void Function() onChanged) async {
    final gen = ++_watchGen;
    _onChanged = onChanged;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onChanged') {
        _onChanged?.call();
      }
    });
    try {
      await _channel.invokeMethod<void>('startWatch');
    } catch (_) {}
    // если успели выключить, пока шёл startWatch, сразу снимаем нативную подписку
    if (gen != _watchGen) {
      _channel.setMethodCallHandler(null);
      try {
        await _channel.invokeMethod<void>('stopWatch');
      } catch (_) {}
    }
  }

  @override
  Future<void> stopWatch() async {
    _watchGen++;
    _onChanged = null;
    _channel.setMethodCallHandler(null);
    try {
      await _channel.invokeMethod<void>('stopWatch');
    } catch (_) {}
  }
}

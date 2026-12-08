// список процессов Windows отдаёт Discord.exe, а старая версия сохраняла discord.exe
library;

import 'package:path/path.dart' as p;

import '../models/app_info.dart';
import 'macos_app_bundle.dart';
import 'process_name_utils.dart';

String? _bundleRootOf(String raw) => MacosAppBundle.bundleRootPath(raw);

String _bundleShortNameLower(String bundleRoot) =>
    p.posix.basenameWithoutExtension(bundleRoot).toLowerCase();

String _posixProcessNameLower(String raw) {
  final stripped = raw.trim().replaceAll('"', '').replaceAll(RegExp(r'[\\/]+$'), '');
  return normalizeProcessName(stripped, windows: false).toLowerCase();
}

String splitNameKey(String raw, {bool? windows}) {
  final bundleRoot = _bundleRootOf(raw);
  if (bundleRoot != null) return _bundleShortNameLower(bundleRoot);
  final stripped = raw.trim().replaceAll(RegExp(r'[\\/]+$'), '');
  return normalizeProcessName(stripped, windows: windows).toLowerCase();
}

// регистр пути снимаем на Windows и у .app на macOS (APFS); на Linux /opt/App и /opt/app разные файлы
String splitPathKey(String raw, {bool? windows}) {
  final bundleRoot = _bundleRootOf(raw);
  if (bundleRoot != null) return bundleRoot.toLowerCase();
  final onWindows = windowsProcessRules(windows);
  final path = normalizeProcessPath(raw, windows: onWindows);
  return onWindows ? path.toLowerCase() : path;
}

bool _hasPath(AppInfo app) =>
    app.installPath != null && app.installPath!.isNotEmpty;

String? _appPathOf(AppInfo app) {
  if (_hasPath(app)) return app.installPath!;
  if (isProcessPathEntry(app.packageName)) return app.packageName;
  return null;
}

Set<String> _macosEquivalentNames(String raw) {
  final out = <String>{};
  final bundleRoot = _bundleRootOf(raw);
  if (bundleRoot != null) {
    final short = _bundleShortNameLower(bundleRoot);
    if (short.isNotEmpty) out.add(short);
    final leaf = _posixProcessNameLower(raw);
    if (leaf.isNotEmpty && !leaf.endsWith('.app')) out.add(leaf);
  } else {
    final name = _posixProcessNameLower(raw);
    if (name.isNotEmpty) out.add(name);
  }
  return out;
}

bool splitEntryMatches(String entry, AppInfo app, {bool? windows}) {
  if (entry.trim().isEmpty) return false;
  final appPath = _appPathOf(app);
  final entryBundle = _bundleRootOf(entry);
  final appBundle =
      (appPath == null ? null : _bundleRootOf(appPath)) ??
      _bundleRootOf(app.packageName);

  if (entryBundle != null || appBundle != null) {
    if (isProcessPathEntry(entry) && appPath != null) {
      if (entryBundle != null && appBundle != null) {
        return entryBundle.toLowerCase() == appBundle.toLowerCase();
      }
      return splitPathKey(entry, windows: windows) ==
          splitPathKey(appPath, windows: windows);
    }
    final entryNames = _macosEquivalentNames(entry);
    final appNames = <String>{
      ..._macosEquivalentNames(app.packageName),
      if (appPath != null) ..._macosEquivalentNames(appPath),
    };
    return entryNames.any(appNames.contains);
  }

  if (isProcessPathEntry(entry)) {
    return _hasPath(app) &&
        splitPathKey(entry, windows: windows) ==
            splitPathKey(app.installPath!, windows: windows);
  }
  return splitNameKey(entry, windows: windows) ==
      splitNameKey(app.packageName, windows: windows);
}

class SplitSelection {
  SplitSelection(Iterable<String> entries, {bool? windows})
    : _windows = windows {
    for (final entry in entries) {
      if (entry.trim().isEmpty) continue;
      final bundleRoot = _bundleRootOf(entry);
      if (bundleRoot != null) {
        _paths.add(bundleRoot.toLowerCase());
        _bundleNames.addAll(_macosEquivalentNames(entry));
      } else if (isProcessPathEntry(entry)) {
        _paths.add(splitPathKey(entry, windows: windows));
      } else {
        _names.add(splitNameKey(entry, windows: windows));
        _posixNames.add(_posixProcessNameLower(entry));
      }
    }
  }

  final bool? _windows;
  final _paths = <String>{};
  final _names = <String>{};
  final _posixNames = <String>{};
  final _bundleNames = <String>{};

  bool covers(AppInfo app) {
    final appPath = _appPathOf(app);
    final appBundle =
        (appPath == null ? null : _bundleRootOf(appPath)) ??
        _bundleRootOf(app.packageName);
    if (appBundle != null) {
      if (_paths.contains(appBundle.toLowerCase())) return true;
      final names = <String>{
        ..._macosEquivalentNames(app.packageName),
        if (appPath != null) ..._macosEquivalentNames(appPath),
      };
      return names.any(_posixNames.contains);
    }
    if (_hasPath(app) &&
        _paths.contains(splitPathKey(app.installPath!, windows: _windows))) {
      return true;
    }
    if (_names.contains(splitNameKey(app.packageName, windows: _windows))) {
      return true;
    }
    if (appPath == null && _bundleNames.isNotEmpty) {
      return _bundleNames.contains(_posixProcessNameLower(app.packageName));
    }
    return false;
  }
}

AppInfo splitStubForEntry(String entry, {bool? windows}) {
  final bundleRoot = _bundleRootOf(entry);
  if (bundleRoot != null) {
    final name = p.posix.basenameWithoutExtension(bundleRoot);
    return AppInfo(packageName: bundleRoot, appName: name, installPath: bundleRoot);
  }
  if (isProcessPathEntry(entry)) {
    final path = normalizeProcessPath(entry, windows: windows);
    final name = normalizeProcessName(path, windows: windows);
    return AppInfo(packageName: name, appName: name, installPath: path);
  }
  return AppInfo(
    packageName: normalizeProcessName(entry, windows: windows),
    appName: entry.trim(),
  );
}

List<AppInfo> dedupeSplitEntries(List<AppInfo> apps, {bool? windows}) {
  final withPath = <String>{};
  final namesWithPath = <String>{};
  for (final app in apps) {
    final appPath = _appPathOf(app);
    if (appPath != null) {
      namesWithPath.add(splitNameKey(app.packageName, windows: windows));
      if (_bundleRootOf(appPath) != null) {
        namesWithPath.addAll(_macosEquivalentNames(appPath));
      }
    }
  }
  final pathless = <String>{};
  final out = <AppInfo>[];
  for (final app in apps) {
    final appPath = _appPathOf(app);
    final isBundle =
        (appPath != null && _bundleRootOf(appPath) != null) ||
        _bundleRootOf(app.packageName) != null;
    final name = isBundle
        ? _posixProcessNameLower(
            _bundleRootOf(appPath ?? app.packageName) != null
                ? p.posix.basenameWithoutExtension(
                    _bundleRootOf(appPath ?? app.packageName)!,
                  )
                : app.packageName,
          )
        : splitNameKey(app.packageName, windows: windows);
    if (name.isEmpty) continue;
    if (appPath != null) {
      if (withPath.add(splitPathKey(appPath, windows: windows))) {
        out.add(app);
      }
    } else if (!namesWithPath.contains(name) &&
        !namesWithPath.contains(_posixProcessNameLower(app.packageName)) &&
        pathless.add(name)) {
      out.add(app);
    }
  }
  return out;
}

import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../services/geo_custom_service.dart';

class WindowsCorePaths {
  WindowsCorePaths._();

  static const assetXray = 'assets/bin/windows/xray.exe';
  static const assetMihomo = 'assets/bin/windows/mihomo.exe';
  static const assetGeoip = 'assets/bin/windows/geoip.dat';
  static const assetGeosite = 'assets/bin/windows/geosite.dat';
  static const geoFileNames = ['geoip.dat', 'geosite.dat'];

  static const binariesHint =
      'Положите xray.exe, mihomo.exe и '
      'wintun.dll (нужен для TUN) в assets/bin/windows/ (см. README) и '
      'пересоберите приложение, или рядом с keqdroid.exe.';

  static Future<Directory> sessionDir() async {
    _sweepLegacyTempDirs();
    return Directory.systemTemp.createTemp('keqdis_session_');
  }

  // не %TEMP%: Defender строже к exe оттуда, а папки там копились
  static String _stableExtractRoot() {
    final localAppData = Platform.environment['LOCALAPPDATA'];
    final base = (localAppData != null && localAppData.isNotEmpty)
        ? localAppData
        : Directory.systemTemp.path;
    return p.join(base, 'keqdroid');
  }

  static bool _legacySweepStarted = false;

  static void _sweepLegacyTempDirs() {
    if (_legacySweepStarted) return;
    _legacySweepStarted = true;
    Future(() async {
      try {
        await for (final e in Directory.systemTemp.list(followLinks: false)) {
          if (e is! Directory) continue;
          final name = p.basename(e.path);
          if (!name.startsWith('keqdis_bin_') &&
              !name.startsWith('keqdis_geo_')) {
            continue;
          }
          try {
            await e.delete(recursive: true);
          } catch (_) {}
        }
      } catch (_) {}
    });
  }

  static String? _cachedXrayExe;
  static String? _cachedMihomoExe;
  static String? _cachedGeoDir;

  @visibleForTesting
  static void resetCacheForTests() {
    _cachedXrayExe = null;
    _cachedMihomoExe = null;
    _cachedGeoDir = null;
  }

  static bool _isBundledPath(String path) {
    final exeDir = p.dirname(Platform.resolvedExecutable);
    return p.equals(p.dirname(path), exeDir) || p.isWithin(exeDir, path);
  }

  static Future<String?> xrayExecutable() async {
    final cached = _cachedXrayExe;
    if (cached != null && await File(cached).exists()) return cached;
    final resolved = await _resolveExecutable(assetXray, 'xray.exe');
    if (resolved != null && _isBundledPath(resolved)) {
      _cachedXrayExe = resolved;
    }
    return resolved;
  }

  static Future<String?> mihomoExecutable() async {
    final cached = _cachedMihomoExe;
    if (cached != null && await File(cached).exists()) return cached;
    final resolved = await _resolveExecutable(assetMihomo, 'mihomo.exe');
    if (resolved != null && _isBundledPath(resolved)) {
      _cachedMihomoExe = resolved;
    }
    return resolved;
  }

  // отдельный дом: ядро создаёт в нём config.yaml и на недоступном для записи каталоге не стартует
  static Future<String> mihomoHomeDir() async {
    final dir = Directory(p.join(_stableExtractRoot(), 'mihomo'));
    if (!await dir.exists()) await dir.create(recursive: true);
    final geoDir = await geoAssetDir();
    if (geoDir != null && geoDir != dir.path) {
      for (final name in geoFileNames) {
        final src = File(p.join(geoDir, name));
        if (!await src.exists()) continue;
        final dst = File(p.join(dir.path, name));
        try {
          await GeoCustomService.copyToMihomo(src, dst);
        } catch (e) {
          AppLogger.instance.warn('Geo file not copied: $name', error: e);
        }
      }
    }
    return dir.path;
  }

  static Future<String?> geoAssetDir() =>
      GeoCustomService.instance.resolveDesktopDir(bundledGeoAssetDir);

  static Future<String?> bundledGeoAssetDir() async {
    final cached = _cachedGeoDir;
    if (cached != null && await _dirHasGeoFilesAsync(cached)) return cached;

    final exeDir = p.dirname(Platform.resolvedExecutable);
    if (await _dirHasGeoFilesAsync(exeDir)) return _cachedGeoDir = exeDir;

    final besideAssets = await _geoDirBesideFlutterAssetsAsync();
    if (besideAssets != null) return _cachedGeoDir = besideAssets;

    return _extractGeoFiles();
  }

  static Future<bool> _dirHasGeoFilesAsync(String dir) async {
    for (final f in geoFileNames) {
      if (!await File(p.join(dir, f)).exists()) return false;
    }
    return true;
  }

  static Future<String?> _geoDirBesideFlutterAssetsAsync() async {
    final dir = p.join(
      p.dirname(Platform.resolvedExecutable),
      'data',
      'flutter_assets',
      'assets',
      'bin',
      'windows',
    );
    return await _dirHasGeoFilesAsync(dir) ? dir : null;
  }

  static Future<String?> _extractGeoFiles() async {
    try {
      final outDir = Directory(p.join(_stableExtractRoot(), 'geo'));
      if (!await outDir.exists()) await outDir.create(recursive: true);

      var extracted = false;
      for (final entry in {
        assetGeoip: 'geoip.dat',
        assetGeosite: 'geosite.dat',
      }.entries) {
        try {
          final data = await rootBundle.load(entry.key);
          final bytes = data.buffer.asUint8List(
            data.offsetInBytes,
            data.lengthInBytes,
          );
          final outFile = File(p.join(outDir.path, entry.value));
          if (!await outFile.exists() ||
              await outFile.length() != bytes.length) {
            await outFile.writeAsBytes(bytes, flush: true);
          }
          extracted = true;
        } catch (e) {
          AppLogger.instance.warn(
            'Geo file not extracted: ${entry.value}',
            error: e,
          );
        }
      }
      return extracted ? outDir.path : null;
    } catch (_) {
      return null;
    }
  }

  static Future<String?> _resolveExecutable(
    String assetKey,
    String fileName,
  ) async {
    final fromFlutterBundle = await _pathBesideFlutterAssets(fileName);
    if (fromFlutterBundle != null) return fromFlutterBundle;

    final besideExe = p.join(p.dirname(Platform.resolvedExecutable), fileName);
    if (await File(besideExe).exists()) return besideExe;

    final fromAsset = await _extractAssetToStableDir(assetKey, fileName);
    if (fromAsset != null) return fromAsset;

    return _which(fileName);
  }

  static Future<String?> _pathBesideFlutterAssets(String fileName) async {
    final path = p.join(
      p.dirname(Platform.resolvedExecutable),
      'data',
      'flutter_assets',
      'assets',
      'bin',
      'windows',
      fileName,
    );
    return await File(path).exists() ? path : null;
  }

  static Future<String?> _extractAssetToStableDir(
    String assetKey,
    String fileName,
  ) async {
    try {
      final data = await rootBundle.load(assetKey.replaceAll('\\', '/'));
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final outDir = Directory(p.join(_stableExtractRoot(), 'cores'));
      if (!await outDir.exists()) await outDir.create(recursive: true);
      final outFile = File(p.join(outDir.path, fileName));
      if (await outFile.exists() && await outFile.length() == bytes.length) {
        return outFile.path;
      }
      try {
        await outFile.writeAsBytes(bytes, flush: true);
      } on FileSystemException {
        if (await outFile.exists()) return outFile.path;
        rethrow;
      }
      return outFile.path;
    } catch (_) {
      return null;
    }
  }

  static Future<String?> _which(String name) async {
    final pathEnv = Platform.environment['PATH'];
    if (pathEnv == null) return null;
    for (final dir in pathEnv.split(';')) {
      final trimmed = dir.trim();
      if (trimmed.isEmpty) continue;
      final candidate = p.join(trimmed, name);
      if (await File(candidate).exists()) return candidate;
    }
    return null;
  }
}

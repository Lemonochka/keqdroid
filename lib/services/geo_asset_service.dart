import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../core/app_logger.dart';
import '../models/app_settings.dart';
import '../models/traffic_route.dart';
import '../tunnel/linux_core_paths.dart';
import '../tunnel/macos_core_paths.dart';
import '../tunnel/windows_core_paths.dart';
import '../utils/geo_asset_index.dart';
import '../utils/geo_rule_sanitizer.dart';
import '../utils/off_ui_isolate.dart';
import '../utils/traffic_routes.dart';
import 'backup_crypto.dart';

class GeoAssetService {
  GeoAssetService._();

  static Future<GeoAssetIndex>? _cached;

  static Future<GeoAssetIndex> index() => _cached ??= _load();

  static void invalidate() => _cached = null;

  static void resetCacheForTests() => invalidate();

  static Future<GeoAssetIndex> _load() async {
    if (BackupKeys.release != null) {
      return GeoAssetIndex.builtin;
    }
    try {
      final dir = await _geoDir();
      if (dir != null) {
        final onDisk = await GeoAssetIndex.fromDirectory(dir);
        if (!onDisk.isEmpty) {
          AppLogger.instance.debug(
            'Geo assets in $dir: ${onDisk.geoipCodes.length} geoip, '
            '${onDisk.geositeCodes.length} geosite codes',
          );
          return onDisk;
        }
      }
    } catch (e) {
      AppLogger.instance.warn('Geo asset index unavailable: $e');
    }
    return GeoAssetIndex.builtin;
  }

  static Future<String?> geoDir() => _geoDir();

  static Future<String?> _geoDir() async {
    if (Platform.isAndroid) {
      return (await getApplicationSupportDirectory()).path;
    }
    if (Platform.isWindows) return WindowsCorePaths.geoAssetDir();
    if (Platform.isLinux) return LinuxCorePaths.geoAssetDir();
    if (Platform.isMacOS) return MacosCorePaths.geoAssetDir();
    return null;
  }

  static ({AppSettings settings, List<String> dropped}) _foldAndSanitizeSync(
    ({
      AppSettings stored,
      List<TrafficRoute> routes,
      Set<String> usableServerIds,
      GeoAssetIndex assets,
    })
    input,
  ) {
    final folded = foldRoutes(
      input.stored,
      input.routes,
      serverUsable: (r) => input.usableServerIds.contains(r.serverId),
    );
    return stripUnknownGeoTokens(folded, input.assets);
  }

  static Future<AppSettings> sanitizeFoldedRoutes(
    AppSettings stored,
    List<TrafficRoute> routes, {
    required Set<String> usableServerIds,
  }) async {
    final assets = await index();
    var sitesChars = 0;
    for (final r in routes) {
      sitesChars += r.sites.length;
    }
    final input = (
      stored: stored,
      routes: routes,
      usableServerIds: usableServerIds,
      assets: assets,
    );
    final result = sitesChars >= 512
        ? await OffUiIsolate.run(
            _foldAndSanitizeSync,
            input,
            debugName: 'foldAndSanitizeRoutes',
          )
        : _foldAndSanitizeSync(input);
    _logDroppedGeoTokens(result.dropped, assets);
    return result.settings;
  }

  static void _logDroppedGeoTokens(List<String> dropped, GeoAssetIndex assets) {
    if (dropped.isEmpty) return;
    final trimmedBase =
        !assets.hasFullGeoip &&
        dropped.any((t) => t.toLowerCase().startsWith('geoip:'));
    AppLogger.instance.warn(
      'Routing rules: dropped ${dropped.length} geo entries missing '
      'from the bundled geoip/geosite databases (they would abort the core '
      'at config load): ${dropped.join(', ')}'
      '${trimmedBase ? ' — the bundled country database is the trimmed one; '
                'download the full base in Settings -> About -> Internals' : ''}',
    );
  }

  static Future<AppSettings> sanitizeRules(AppSettings settings) async {
    final assets = await index();
    final result = stripUnknownGeoTokens(settings, assets);
    _logDroppedGeoTokens(result.dropped, assets);
    return result.settings;
  }

  static Future<bool> hasFullGeoip() async => (await index()).hasFullGeoip;
}

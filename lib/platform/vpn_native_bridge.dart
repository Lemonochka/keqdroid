import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

import '../core/app_logger.dart';
import '../services/hotkey_service.dart';
import '../services/linux_deep_links.dart';
import '../services/macos_background_service.dart';
import '../utils/system_accent.dart';

class VpnNativeBridge {
  VpnNativeBridge._();

  static const channel = MethodChannel('keqdroid_vpn_channel');

  @visibleForTesting
  static bool? debugIsAndroidOverride;

  static bool get isAndroid => debugIsAndroidOverride ?? Platform.isAndroid;

  static bool get supportsNotificationLaunch => isAndroid;
  static bool get supportsDeepLinks =>
      Platform.isAndroid ||
      Platform.isWindows ||
      Platform.isLinux ||
      Platform.isMacOS;
  static bool get supportsAutostartNotification => Platform.isWindows;
  static bool get supportsWindowVisibilityEvents => Platform.isWindows;
  static bool get supportsGlobalHotkeys => Platform.isWindows;

  static Future<void> Function(MethodCall call)? _launchHandler;
  static Future<void> Function()? _autostartHandler;
  static void Function(bool visible)? _windowVisibilityHandler;
  static void Function()? _openSettingsHandler;

  static Future<String?> getLaunchAction() async {
    if (!supportsNotificationLaunch) return null;
    return channel.invokeMethod<String>('getLaunchAction');
  }

  static Future<void> clearLaunchAction() async {
    if (!supportsNotificationLaunch) return;
    await channel.invokeMethod<void>('clearLaunchAction');
  }

  static Future<void> setWindowBackgroundColor(int argb) async {
    if (!Platform.isAndroid) return;
    try {
      await channel.invokeMethod<void>('setWindowBackgroundColor', {
        'color': argb,
      });
    } on PlatformException catch (e) {
      AppLogger.instance.debug('Window background color not set', error: e);
    }
  }

  static Future<void> updateHomeWidget({
    Map<String, int>? colors,
    Map<String, int>? lightColors,
    Map<String, int>? darkColors,
    Map<String, Object?>? server,
  }) async {
    if (!isAndroid) return;
    try {
      await channel.invokeMethod<void>('updateHomeWidget', {
        'colors': ?colors,
        'lightColors': ?lightColors,
        'darkColors': ?darkColors,
        'server': ?server,
      });
    } on PlatformException catch (e) {
      AppLogger.instance.debug('Home widget not updated', error: e);
    } on MissingPluginException {
      return;
    }
  }

  static Future<bool> syncSessionSnapshot(Map<String, dynamic> args) async {
    if (!isAndroid) return false;
    try {
      return await channel.invokeMethod<bool>('syncSessionSnapshot', args) ??
          false;
    } on PlatformException catch (e) {
      AppLogger.instance.debug('Session snapshot not synced', error: e);
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<bool> clearSessionSnapshot() async {
    if (!isAndroid) return false;
    try {
      return await channel.invokeMethod<bool>('clearSessionSnapshot') ?? false;
    } on PlatformException catch (e) {
      AppLogger.instance.debug('Session snapshot not cleared', error: e);
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<String?> getPendingDeepLink() async {
    if (!supportsDeepLinks) return null;
    // на Linux ссылку принимает Dart: из командной строки или от второго запуска
    if (Platform.isLinux) return LinuxDeepLinks.takePending();
    return channel.invokeMethod<String>('getPendingDeepLink');
  }

  static Future<String?> installedApkPath() async {
    if (!Platform.isAndroid) return null;
    try {
      return await channel.invokeMethod<String>('getInstalledApk');
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, Object?>> getNativeInternals() async {
    if (!Platform.isAndroid) return const {};
    try {
      final info = await channel.invokeMapMethod<String, Object?>(
        'getNativeInternals',
      );
      return info ?? const {};
    } catch (_) {
      return const {};
    }
  }

  static Future<List<Map<Object?, Object?>>> getProcessExits() async {
    if (!Platform.isAndroid) return const [];
    try {
      final list = await channel.invokeListMethod<Object?>('getProcessExits');
      return [
        for (final item in list ?? const <Object?>[])
          if (item is Map) item.cast<Object?, Object?>(),
      ];
    } catch (_) {
      return const [];
    }
  }

  static Future<SystemAccentCandidates> getSystemAccentCandidates() async {
    if (!Platform.isAndroid) return const SystemAccentCandidates.empty();
    try {
      final map = await channel.invokeMethod<Map<Object?, Object?>>(
        'getSystemAccentColor',
      );
      return SystemAccentCandidates.fromMap(map);
    } catch (_) {
      return const SystemAccentCandidates.empty();
    }
  }

  static Future<({int port, String secret})?> getMihomoApi() async {
    if (!Platform.isAndroid) return null;
    try {
      final result = await channel.invokeMethod<Map<Object?, Object?>>(
        'getMihomoApi',
      );
      final port = result?['port'] as int? ?? 0;
      final secret = result?['secret'] as String? ?? '';
      if (port <= 0 || secret.isEmpty) return null;
      return (port: port, secret: secret);
    } catch (_) {
      return null;
    }
  }

  static Future<int?> dialFailures() async {
    if (!Platform.isAndroid) return null;
    try {
      return await channel.invokeMethod<int>('getDialFailures');
    } catch (_) {
      return null;
    }
  }

  static Future<({int count, int changes})?> physicalNetworks() async {
    if (!Platform.isAndroid) return null;
    try {
      final map = await channel.invokeMapMethod<String, Object?>(
        'getPhysicalNetworks',
      );
      final count = map?['count'];
      final changes = map?['changes'];
      if (count is! int || changes is! int || count < 0) return null;
      return (count: count, changes: changes);
    } catch (_) {
      return null;
    }
  }

  static Future<String?> physicalNetworkTag({bool preferWifi = false}) async {
    if (!Platform.isAndroid && !Platform.isWindows) return null;
    try {
      final tag = await channel.invokeMethod<String>(
        'getPhysicalNetworkTag',
        Platform.isWindows ? {'preferWifi': preferWifi} : null,
      );
      return (tag != null && tag.isNotEmpty) ? tag : null;
    } catch (_) {
      return null;
    }
  }

  static Future<List<String>> resolveConnectionOwners(
    List<Map<String, Object?>> connections,
  ) async {
    if (!Platform.isAndroid || connections.isEmpty) {
      return List.filled(connections.length, '');
    }
    try {
      final names = await channel.invokeListMethod<Object?>(
        'resolveConnectionOwners',
        {'connections': connections},
      );
      if (names == null) return List.filled(connections.length, '');
      return [for (final n in names) n?.toString() ?? ''];
    } catch (_) {
      return List.filled(connections.length, '');
    }
  }

  static void registerLaunchHandler(
    Future<void> Function(MethodCall call)? handler,
  ) {
    _launchHandler = handler;
    if (Platform.isLinux) {
      // как пуш onDeepLink без данных у Windows: сама ссылка ждёт getPendingDeepLink
      LinuxDeepLinks.onArrived = handler == null
          ? null
          : () => unawaited(handler(const MethodCall('onDeepLink')));
    }
    _syncMethodCallHandler();
  }

  static void registerAutostartHandler(Future<void> Function()? handler) {
    _autostartHandler = handler;
    _syncMethodCallHandler();
  }

  static void registerWindowVisibilityHandler(
    void Function(bool visible)? handler,
  ) {
    _windowVisibilityHandler = handler;
    _syncMethodCallHandler();
  }

  static void registerOpenSettingsHandler(void Function()? handler) {
    _openSettingsHandler = handler;
    _syncMethodCallHandler();
  }

  static void _syncMethodCallHandler() {
    final needsHandler =
        supportsNotificationLaunch ||
        supportsDeepLinks ||
        supportsAutostartNotification ||
        supportsWindowVisibilityEvents;
    if (!needsHandler) {
      channel.setMethodCallHandler(null);
      return;
    }
    channel.setMethodCallHandler((call) async {
      if (call.method == 'onAutostartConnect' &&
          supportsAutostartNotification) {
        await _autostartHandler?.call();
        return;
      }
      if (call.method == 'onWindowVisibility' &&
          supportsWindowVisibilityEvents) {
        final args = call.arguments;
        final visible = args is Map ? args['visible'] as bool? ?? true : true;
        _windowVisibilityHandler?.call(visible);
        return;
      }
      if (call.method == 'onHotkeyPressed' && supportsGlobalHotkeys) {
        final args = call.arguments;
        HotkeyService.dispatchAction(
          args is Map ? args['action'] as String? : null,
        );
        return;
      }
      if (call.method == 'onOpenSettings' && Platform.isMacOS) {
        _openSettingsHandler?.call();
        return;
      }
      if (call.method == 'onAppWillTerminate' && Platform.isMacOS) {
        await MacosBackgroundService.instance.quit(fromAppTerminate: true);
        return;
      }
      await _launchHandler?.call(call);
    });
  }
}

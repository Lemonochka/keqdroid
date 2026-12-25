import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/app_settings.dart';
import '../models/server_item.dart';
import '../providers/providers.dart';
import '../services/ping_service.dart';
import '../tunnel/tunnel_state.dart';
import '../tunnel/vpn_backend.dart';
import 'vpn_native_bridge.dart';

// виджет рабочего стола рисует лаунчер без Flutter: тему и сервер он знает только из того, что прислали отсюда
Map<String, int> homeWidgetColors(ColorScheme s) => {
  'surfaceContainer': s.surfaceContainer.toARGB32(),
  'surfaceContainerHighest': s.surfaceContainerHighest.toARGB32(),
  'onSurface': s.onSurface.toARGB32(),
  'onSurfaceVariant': s.onSurfaceVariant.toARGB32(),
  'primary': s.primary.toARGB32(),
  'onPrimary': s.onPrimary.toARGB32(),
  'primaryContainer': s.primaryContainer.toARGB32(),
  'onPrimaryContainer': s.onPrimaryContainer.toARGB32(),
  'secondaryContainer': s.secondaryContainer.toARGB32(),
  'onSecondaryContainer': s.onSecondaryContainer.toARGB32(),
  'error': s.error.toARGB32(),
  'errorContainer': s.errorContainer.toARGB32(),
  'onErrorContainer': s.onErrorContainer.toARGB32(),
};

({ColorScheme light, ColorScheme dark}) homeWidgetSchemePair({
  required ThemeMode mode,
  required ColorScheme light,
  required ColorScheme dark,
}) => switch (mode) {
  ThemeMode.light => (light: light, dark: light),
  ThemeMode.dark => (light: dark, dark: dark),
  ThemeMode.system => (light: light, dark: dark),
};

// в key лежит сырое имя, по нему нативная часть узнаёт сервер последней сессии
typedef HomeWidgetServer = ({
  String id,
  String? subscriptionId,
  bool allowPing,
  bool refreshing,
  String key,
  String name,
  String? countryCode,
  String? ping,
});

HomeWidgetServer? homeWidgetServer(
  ServerItem? server,
  AppSettings settings, {
  bool pinging = false,
  bool refreshing = false,
  bool refreshable = true,
}) {
  if (server == null) return null;
  final type = PingService.pingColorTypeForServer(server, settings);
  final ping = server.pingMs;
  return (
    id: server.id,
    subscriptionId: refreshable ? server.subscriptionId : null,
    allowPing: settings.pingType != 'speed',
    refreshing: refreshing,
    key: server.displayName,
    name: server.cleanName,
    countryCode: server.countryCode,
    // у замера скорости в pingMs килобиты, это не пинг
    ping: pinging
        ? '…'
        : ping != null && type != PingType.speed
        ? PingService.formatPingValue(ping, type)
        : null,
  );
}

final homeWidgetServerProvider = Provider<HomeWidgetServer?>((ref) {
  final server = ref.watch(serversProvider.select((s) => s.activeServer));
  final settings =
      ref.watch(settingsNotifierProvider).value ?? const AppSettings();
  if (server == null) return null;
  return homeWidgetServer(
    server,
    settings,
    pinging: ref.watch(
      pingingServerIdsProvider.select((ids) => ids.contains(server.id)),
    ),
    refreshing: ref.watch(
      subscriptionRefreshingIdsProvider.select(
        (ids) => ids.contains(server.subscriptionId),
      ),
    ),
    // профилю из файла обновляться неоткуда, без id стрелка на виджете не рисуется
    refreshable: ref.watch(
      subscriptionsProvider.select(
        (subs) => !(subs.value ?? const []).any(
          (s) => s.id == server.subscriptionId && s.isLocal,
        ),
      ),
    ),
  );
});

final homeWidgetSyncProvider = Provider<void>((ref) {
  if (!VpnNativeBridge.isAndroid) return;
  ref.listen(homeWidgetServerProvider, (_, next) {
    if (next == null) return;
    unawaited(
      VpnNativeBridge.updateHomeWidget(
        server: {
          'id': next.id,
          'subscriptionId': next.subscriptionId,
          'allowPing': next.allowPing,
          'refreshing': next.refreshing,
          'key': next.key,
          'name': next.name,
          'flag': next.countryCode,
          'ping': next.ping,
        },
      ),
    );
  }, fireImmediately: true);
});

@visibleForTesting
Duration androidSnapshotSyncDebounce = const Duration(milliseconds: 150);

// пока VPN выключен, выбор сервера и правил в приложении сразу обновляет снимок для плитки и виджета
final androidSnapshotSyncProvider = Provider<void>((ref) {
  if (!VpnNativeBridge.isAndroid) return;

  Timer? debounce;
  var generation = 0;

  bool isSessionIdle(VpnStatus? status) =>
      status == null ||
      status == VpnStatus.disconnected ||
      status == VpnStatus.error;

  void scheduleSync() {
    debounce?.cancel();
    debounce = null;
    final status = ref.read(vpnStateProvider).value?.status;
    if (!isSessionIdle(status)) return;

    final servers = ref.read(serversProvider);
    // список ещё читается с диска: пустой выбор здесь стирал снимок плитки при каждом запуске
    if (servers.isLoading) return;
    if (servers.activeServer == null) {
      generation++;
      unawaited(VpnNativeBridge.clearSessionSnapshot());
      return;
    }

    final seq = ++generation;
    debounce = Timer(androidSnapshotSyncDebounce, () async {
      debounce = null;
      if (!ref.mounted || seq != generation) return;
      if (!isSessionIdle(ref.read(vpnStateProvider).value?.status)) return;
      final built = await ref
          .read(vpnStateProvider.notifier)
          .buildIdleAndroidSnapshot();
      if (!ref.mounted || seq != generation || built == null) return;
      if (!isSessionIdle(ref.read(vpnStateProvider).value?.status)) return;
      final req = built.request;
      await VpnNativeBridge.syncSessionSnapshot({
        'socksUsername': built.socksUsername,
        'socksPassword': built.socksPassword,
        'vpnBackend': req.vpnBackend.wireValue,
        'xrayConfig': req.xrayConfig,
        if (req.mihomoConfig != null && req.mihomoConfig!.isNotEmpty)
          'mihomoConfig': req.mihomoConfig,
        'tunnelMode': req.mode.storageValue,
        'socksPort': req.socksPort,
        'excludePackages': req.excludePackages,
        'includePackages': req.includePackages,
        if (req.serverName != null && req.serverName!.isNotEmpty)
          'serverName': req.serverName,
        if (req.serverId != null && req.serverId!.isNotEmpty)
          'serverId': req.serverId,
      });
    });
  }

  ref.listen(
    serversProvider.select(
      (s) => (
        s.activeServer?.id,
        s.activeServer?.config,
        s.activeServer?.displayName,
        s.activeServer?.subscriptionId,
        s.activeServer?.pinnedExitTag,
        s.isLoading,
      ),
    ),
    (_, _) => scheduleSync(),
  );
  ref.listen(settingsNotifierProvider, (_, _) => scheduleSync());
  ref.listen(splitTunnelingProvider, (_, _) => scheduleSync());
  ref.listen(routesProvider, (_, _) => scheduleSync());
  ref.listen(routingProfilesProvider, (_, _) => scheduleSync());
  ref.listen(
    subscriptionsProvider.select(
      (a) => [
        for (final s in a.value ?? const [])
          (s.id, s.groupChoices, s.lastUpdatedAt),
      ],
    ),
    (_, _) => scheduleSync(),
  );
  ref.listen(vpnStateProvider.select((a) => a.value?.status), (prev, next) {
    if (!isSessionIdle(next)) {
      debounce?.cancel();
      debounce = null;
      generation++;
    } else if (prev != null && !isSessionIdle(prev)) {
      scheduleSync();
    }
  });

  ref.onDispose(() {
    debounce?.cancel();
    debounce = null;
    generation++;
  });

  scheduleSync();
});

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Rect, Size;

import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../core/app_logger.dart';
import '../tunnel/tunnel_state.dart';
import 'linux_autostart.dart';
import 'linux_deep_links.dart';
import 'linux_desktop_entry.dart';
import 'linux_single_instance_socket.dart';
import 'storage_service.dart';
import 'windows_prefs_store.dart';

class LinuxBackgroundService with WindowListener, TrayListener {
  LinuxBackgroundService._();
  static final LinuxBackgroundService instance = LinuxBackgroundService._();

  @visibleForTesting
  LinuxBackgroundService.forTesting();

  static const _trayId = 'keqdroid';
  static const _trayIcon = 'assets/icon.png';
  static const _trayIconConnected = 'assets/icon_connected.png';

  @visibleForTesting
  static Duration quitSettleDelay = const Duration(milliseconds: 300);

  bool _quitting = false;
  bool _signalsBound = false;

  // на Wayland GTK3 композитор не сообщает о сворачивании, видимость ведём сами
  final ValueNotifier<bool> uiVisible = ValueNotifier(true);

  @visibleForTesting
  static String? desktopOverride;

  String _showLabel = 'Show keqdroid';
  String _quitLabel = 'Quit';
  String _connectLabel = 'Connect';
  String _disconnectLabel = 'Disconnect';

  ({bool connected, bool enabled, String? serverName})? _vpnItem;
  bool _togglingVpn = false;

  Future<void> Function()? onToggleVpn;

  ServerSocket? _lock;
  String? _socketPath;

  Future<void> Function()? onQuit;

  Future<bool> ensureSingleInstance() async {
    final link = LinuxDeepLinks.launchLink();
    try {
      final acquired = await LinuxSingleInstanceSocket.acquireOrNotifyPrimary(
        launchLink: link,
        startedInTray: LinuxAutostart.startedInTray(),
        peerMessage: peerMessage(link),
        onPeer: _readPeer,
      );
      if (acquired.isPrimary) {
        _lock = acquired.server;
        _socketPath = acquired.socketPath;
        return true;
      }
      return false;
    } catch (e) {
      AppLogger.instance.warn(
        'Single-instance lock unavailable, starting without it',
        error: e,
      );
      return true;
    }
  }

  Future<void> _closeSingleInstanceLock() async {
    final lock = _lock;
    final sockPath = _socketPath;
    _lock = null;
    _socketPath = null;
    try {
      await lock?.close();
    } catch (_) {}
    LinuxSingleInstanceSocket.cleanupSocketFile(sockPath);
  }

  static Future<void> flushPersistenceBeforeExit() async {
    try {
      await StorageService.flushInstance();
    } catch (_) {}
    try {
      await WindowsPrefsStore.flushInstance();
    } catch (_) {}
    try {
      await AppLogger.instance.flush();
    } catch (_) {}
  }

  @visibleForTesting
  static String peerMessage(String? link) =>
      link == null ? 'show' : 'link $link';

  void _readPeer(Socket socket) {
    final bytes = <int>[];
    var handled = false;
    void finish() {
      if (handled) return;
      handled = true;
      socket.destroy();
      handlePeerMessage(utf8.decode(bytes, allowMalformed: true));
    }

    // 0.37.4 и раньше второй запуск слал show и рвал сокет, конец потока приходит и тогда
    final guard = Timer(const Duration(seconds: 2), finish);
    socket.listen(
      (chunk) {
        if (bytes.length < 16 * 1024) bytes.addAll(chunk);
      },
      onDone: () {
        guard.cancel();
        finish();
      },
      onError: (_) {
        guard.cancel();
        finish();
      },
      cancelOnError: true,
    );
  }

  @visibleForTesting
  void handlePeerMessage(String message) {
    if (message.trim().isEmpty) return;
    unawaitedShow();
    if (!message.startsWith('link ')) return;
    final link = LinuxDeepLinks.fromCommandLine(['', message.substring(5)]);
    if (link != null) LinuxDeepLinks.deliver(link);
  }

  Future<void> initWindowAndTray() async {
    _bindSignalsOnce();
    final storage = await StorageService.init();
    final hidden = await LinuxAutostart.prepareTrayLaunch(
      storage.getSettingsSync().autostartInTray,
    );
    if (hidden) uiVisible.value = false;
    unawaited(LinuxDesktopEntry.sync());
    await windowManager.ensureInitialized();
    windowManager.addListener(this);
    await windowManager.setPreventClose(true);
    await _restoreWindowBounds(storage);

    trayManager.addListener(this);
    try {
      await trayManager.setIcon(_trayIcon, id: _trayId, title: 'keqdroid');
      // без setToolTip: на Linux tray_manager кидает MissingPluginException, и меню остаётся пустым
      await _applyTrayMenu();
    } catch (e, st) {
      AppLogger.instance.warn(
        'Tray init failed (no AppIndicator host?). Background mode still works; '
        'relaunch the app to restore the window.',
        error: e,
        stackTrace: st,
      );
    }
  }

  Future<void> _applyTrayMenu() {
    final vpn = _vpnItem;
    return trayManager.setContextMenu(
      Menu(
        items: [
          if (vpn != null) ...[
            if (vpn.serverName != null) ...[
              MenuItem(key: 'server', label: vpn.serverName!, disabled: true),
              MenuItem.separator(),
            ],
            MenuItem(
              key: 'vpn',
              label: vpn.connected ? _disconnectLabel : _connectLabel,
              disabled: !vpn.enabled,
            ),
            MenuItem.separator(),
          ],
          MenuItem(key: 'show', label: _showLabel),
          MenuItem.separator(),
          MenuItem(key: 'quit', label: _quitLabel),
        ],
      ),
    );
  }

  Future<void> _refreshTrayMenu() async {
    try {
      await _applyTrayMenu();
    } catch (e) {
      AppLogger.instance.debug('Tray menu not updated', error: e);
    }
  }

  // меню AppIndicator живёт в хосте трея и по клику не пересобирается, как на Windows,
  // поэтому подпись и доступность обновляем на каждую смену состояния VPN
  Future<void> setTrayVpn({
    required VpnStatus status,
    required bool hasServer,
    String? serverName,
  }) async {
    final connected =
        status == VpnStatus.connected || status == VpnStatus.connecting;
    final trimmed = serverName?.trim();
    final item = (
      connected: connected,
      enabled: connected || (hasServer && status != VpnStatus.disconnecting),
      serverName: (trimmed != null && trimmed.isNotEmpty) ? trimmed : null,
    );
    if (item == _vpnItem) return;
    _vpnItem = item;
    await _refreshTrayMenu();
  }

  Future<void> showConnected(bool connected) async {
    try {
      await trayManager.setIcon(
        connected ? _trayIconConnected : _trayIcon,
        id: _trayId,
        title: 'keqdroid',
      );
    } catch (e) {
      AppLogger.instance.debug('Tray icon not updated', error: e);
    }
  }

  Future<void> setTrayLabels({
    required String show,
    required String quit,
    required String connect,
    required String disconnect,
  }) async {
    if (show == _showLabel &&
        quit == _quitLabel &&
        connect == _connectLabel &&
        disconnect == _disconnectLabel) {
      return;
    }
    _showLabel = show;
    _quitLabel = quit;
    _connectLabel = connect;
    _disconnectLabel = disconnect;
    await _refreshTrayMenu();
  }

  void unawaitedShow() {
    _showWindow();
  }

  Future<void> toggleWindowVisibility() async {
    if (await windowManager.isVisible() && !await windowManager.isMinimized()) {
      _boundsSaveDebounce?.cancel();
      await _saveWindowBounds();
      await _sendToBackground();
    } else {
      await _showWindow();
    }
  }

  Future<void> _sendToBackground() async {
    uiVisible.value = false;
    if (await _trayAvailable() || isTilingDesktop(desktopOverride)) {
      await windowManager.hide();
    } else {
      await windowManager.minimize();
    }
  }

  static const _tilingDesktops = {'hyprland', 'sway', 'niri', 'river'};

  static bool isTilingDesktop([String? desktop]) =>
      (desktop ?? Platform.environment['XDG_CURRENT_DESKTOP'] ?? '')
          .toLowerCase()
          .split(':')
          .any(_tilingDesktops.contains);

  // в момент закрытия: панель с треем часто поднимается позже автозапуска
  Future<bool> _trayAvailable() async {
    try {
      return await trayManager.isAvailable();
    } catch (_) {
      return true;
    }
  }

  Future<void> _showWindow() async {
    uiVisible.value = true;
    await windowManager.show();
    await windowManager.focus();
  }

  Timer? _boundsSaveDebounce;

  Future<void> _restoreWindowBounds(StorageService storage) async {
    try {
      final raw = storage.getWindowBoundsJson();
      if (raw == null) return;
      final data = jsonDecode(raw);
      if (data is! Map) return;
      final w = (data['w'] as num?)?.toDouble();
      final h = (data['h'] as num?)?.toDouble();
      final x = (data['x'] as num?)?.toDouble();
      final y = (data['y'] as num?)?.toDouble();
      final maximized = data['maximized'] as bool? ?? false;
      if (w == null || h == null || w < 480 || h < 320) return;
      if (x != null && y != null && x > -10000 && y > -10000) {
        await windowManager.setBounds(Rect.fromLTWH(x, y, w, h));
      } else {
        await windowManager.setSize(Size(w, h));
      }
      if (maximized) {
        await windowManager.maximize();
      }
    } catch (e, st) {
      AppLogger.instance.warn(
        'Failed to restore window bounds',
        error: e,
        stackTrace: st,
      );
    }
  }

  void _scheduleBoundsSave() {
    _boundsSaveDebounce?.cancel();
    _boundsSaveDebounce = Timer(
      const Duration(milliseconds: 600),
      () => _saveWindowBounds(),
    );
  }

  Future<void> _saveWindowBounds() async {
    try {
      final storage = await StorageService.init();
      final maximized = await windowManager.isMaximized();
      Map<String, dynamic> data;
      if (maximized) {
        final raw = storage.getWindowBoundsJson();
        final prev = raw != null ? jsonDecode(raw) : null;
        data = prev is Map
            ? {...prev.map((k, v) => MapEntry(k.toString(), v))}
            : <String, dynamic>{};
        data['maximized'] = true;
      } else {
        final bounds = await windowManager.getBounds();
        data = {
          'x': bounds.left,
          'y': bounds.top,
          'w': bounds.width,
          'h': bounds.height,
          'maximized': false,
        };
      }
      await storage.setWindowBoundsJson(jsonEncode(data));
    } catch (e, st) {
      AppLogger.instance.warn(
        'Failed to save window bounds',
        error: e,
        stackTrace: st,
      );
    }
  }

  @override
  void onWindowClose() {
    if (_quitting) return;
    _boundsSaveDebounce?.cancel();
    _saveWindowBounds();
    unawaited(_onCloseButton());
  }

  Future<void> _onCloseButton() async {
    if (await closeToBackground()) {
      await _sendToBackground();
    } else {
      await quit();
    }
  }

  @visibleForTesting
  static Future<bool> Function() closeToBackground = () async {
    try {
      final storage = await StorageService.init();
      return (await storage.getSettings()).minimizeToTray;
    } catch (_) {
      return true;
    }
  };

  // на Wayland другого сигнала о возврате из панели задач нет
  @override
  void onWindowFocus() => uiVisible.value = true;

  @override
  void onWindowResize() => _scheduleBoundsSave();

  @override
  void onWindowMove() => _scheduleBoundsSave();

  @override
  void onWindowMaximize() => _scheduleBoundsSave();

  @override
  void onWindowUnmaximize() => _scheduleBoundsSave();

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'vpn':
        _toggleVpn();
      case 'show':
        _showWindow();
      case 'quit':
        quit();
    }
  }

  Future<void> _toggleVpn() async {
    final toggle = onToggleVpn;
    if (toggle == null || _togglingVpn) return;
    _togglingVpn = true;
    try {
      await toggle();
    } catch (e, st) {
      AppLogger.instance.warn(
        'Tray VPN toggle failed',
        error: e,
        stackTrace: st,
      );
    } finally {
      _togglingVpn = false;
    }
  }

  void _bindSignalsOnce() {
    if (_signalsBound || !Platform.isLinux) return;
    _signalsBound = true;
    Future<void> handleSignal(ProcessSignal _) async {
      if (_quitting) return;
      _quitting = true;
      try {
        await onQuit?.call();
      } catch (e) {
        AppLogger.instance.warn('Signal quit hook failed', error: e);
      }
      await _closeSingleInstanceLock();
      await flushPersistenceBeforeExit();
      exit(0);
    }

    for (final signal in [ProcessSignal.sigterm, ProcessSignal.sigint]) {
      try {
        signal.watch().listen(handleSignal, onError: (Object _) {});
      } catch (_) {}
    }
  }

  Future<void> quit() async {
    if (_quitting) return;
    _quitting = true;
    try {
      await onQuit?.call();
    } catch (e) {
      AppLogger.instance.warn('Quit hook failed', error: e);
    }
    _boundsSaveDebounce?.cancel();
    await _saveWindowBounds();
    await _closeSingleInstanceLock();
    await flushPersistenceBeforeExit();
    try {
      await trayManager.destroy();
    } catch (_) {}
    // окно, уничтоженное посреди кадра, роняет движок (abort в g_mutex_clear), поэтому сначала прячем
    await windowManager.hide();
    await Future<void>.delayed(quitSettleDelay);
    await windowManager.setPreventClose(false);
    await windowManager.destroy();
  }
}

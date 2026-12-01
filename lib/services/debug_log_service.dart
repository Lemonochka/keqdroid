import 'dart:io';

import 'package:flutter/services.dart';

import '../tunnel/linux_tunnel_backend.dart';
import '../tunnel/macos_tunnel_backend.dart';
import '../tunnel/windows_tunnel_backend.dart';

class DebugLogService {
  DebugLogService._();

  static const MethodChannel _channel = MethodChannel('keqdroid_vpn_channel');

  static Future<String> getXrayLogs({int maxLines = 300}) async {
    if (Platform.isWindows) {
      final backend = WindowsTunnelBackend.activeInstance;
      if (backend != null) {
        final text = backend.exportSessionLogs(maxLines: maxLines);
        if (text.trim().isNotEmpty) return text;
      }
      final last = WindowsTunnelBackend.lastSessionLogs;
      if (last.trim().isNotEmpty) {
        return '--- Last session (core no longer running) ---\n$last';
      }
      return 'No Xray session logs yet. Connect VPN first.';
    }
    if (Platform.isLinux) {
      final backend = LinuxTunnelBackend.activeInstance;
      if (backend != null) {
        final text = backend.exportSessionLogs(maxLines: maxLines);
        if (text.trim().isNotEmpty) return text;
      }
      final last = LinuxTunnelBackend.lastSessionLogs;
      if (last.trim().isNotEmpty) {
        return '--- Last session (core no longer running) ---\n$last';
      }
      return 'No core session logs yet. Connect first. '
          '(Also dumped to \$XDG_RUNTIME_DIR/'
          '${LinuxTunnelBackend.coresLogName} on disconnect.)';
    }
    if (Platform.isMacOS) {
      final backend = MacosTunnelBackend.activeInstance;
      if (backend != null) {
        final text = backend.exportSessionLogs(maxLines: maxLines);
        if (text.trim().isNotEmpty) return text;
      }
      final last = MacosTunnelBackend.lastSessionLogs;
      if (last.trim().isNotEmpty) {
        return '--- Last session (core no longer running) ---\n$last';
      }
      return 'No core session logs yet. Connect first. '
          '(Also dumped to Application Support/'
          '${MacosTunnelBackend.coresLogName} on disconnect.)';
    }
    final text = await _channel.invokeMethod<String>('getXrayLogs', {
      'maxLines': maxLines,
    });
    return text ?? '';
  }

  static Future<String> getProxyDebugLogs({int maxLines = 400}) async {
    if (!Platform.isWindows) {
      return 'Proxy debug logs are only available on Windows.';
    }
    final text = await _channel.invokeMethod<String>('getProxyDebugLogs', {
      'maxLines': maxLines,
    });
    return text ?? '';
  }

  static Future<String> getProxyDebugLogPath() async {
    if (!Platform.isWindows) {
      return '';
    }
    final path = await _channel.invokeMethod<String>('getProxyDebugLogPath');
    return path ?? '';
  }

  static Future<void> clearProxyDebugLogs() async {
    if (!Platform.isWindows) return;
    await _channel.invokeMethod<void>('clearProxyDebugLogs');
  }
}

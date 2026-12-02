import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../platform/vpn_native_bridge.dart';
import '../tunnel/connection_mode.dart';
import '../tunnel/windows_tunnel_backend.dart';

abstract final class NetworkTagService {
  static const _cacheTtl = Duration(seconds: 2);
  static const _queryTimeout = Duration(milliseconds: 250);
  static const _linuxRtfUp = 0x1;

  @visibleForTesting
  static String? debugOverride;

  @visibleForTesting
  static Future<String?> Function()? debugProvider;

  static final bool _inFlutterTest = Platform.environment.containsKey(
    'FLUTTER_TEST',
  );

  static int _epoch = 0;
  static String? _cachedTag;
  static bool _cachedPreferWifi = false;
  static bool _hasCached = false;
  static final Stopwatch _cacheAge = Stopwatch();
  static Future<String?>? _inFlight;

  static void invalidate() {
    _epoch++;
    _inFlight = null;
    _hasCached = false;
    _cachedTag = null;
    _cacheAge.reset();
  }

  static Future<String?> current({bool forceRefresh = false}) async {
    if (_inFlutterTest) {
      final provider = debugProvider;
      final raw = provider != null ? await provider() : debugOverride;
      return (raw != null && raw.isNotEmpty) ? raw : null;
    }
    final preferWifi = _windowsXrayTunActive();
    if (forceRefresh || (_hasCached && _cachedPreferWifi != preferWifi)) {
      _epoch++;
      _inFlight = null;
    } else if (_hasCached &&
        _cacheAge.isRunning &&
        _cacheAge.elapsed < _cacheTtl) {
      return _cachedTag;
    }
    final active = _inFlight;
    if (active != null) return active;

    final myEpoch = _epoch;
    final future = _resolve(preferWifi: preferWifi);
    _inFlight = future;
    try {
      final tag = await future;
      if (myEpoch == _epoch && tag != null) {
        _cachedTag = tag;
        _cachedPreferWifi = preferWifi;
        _hasCached = true;
        _cacheAge
          ..reset()
          ..start();
      }
      return tag;
    } finally {
      if (identical(_inFlight, future)) {
        _inFlight = null;
      }
    }
  }

  static bool _windowsXrayTunActive() {
    if (!Platform.isWindows) return false;
    final backend = WindowsTunnelBackend.activeInstance;
    if (backend == null || backend.activeMode != ConnectionMode.tun) {
      return false;
    }
    final cores = backend.activeCorePids;
    return cores.isNotEmpty && !cores.containsKey('mihomo');
  }

  static Future<String?> _resolve({required bool preferWifi}) async {
    try {
      if (Platform.isAndroid || Platform.isWindows) {
        final raw = await VpnNativeBridge.physicalNetworkTag(
          preferWifi: preferWifi,
        ).timeout(_queryTimeout, onTimeout: () => null);
        return normalizeNativeTag(raw);
      }
      if (Platform.isLinux) {
        return await _readLinuxTag().timeout(
          _queryTimeout,
          onTimeout: () => null,
        );
      }
      if (Platform.isMacOS) {
        return await _readMacosTag().timeout(
          _queryTimeout,
          onTimeout: () => null,
        );
      }
    } catch (_) {}
    return null;
  }

  @visibleForTesting
  static String? normalizeNativeTag(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed == 'cell') return 'cell';
    // Android уже отдаёт готовый kind:hash, Windows присылает kind|поля для хэширования в Dart
    final pipe = trimmed.indexOf('|');
    if (pipe <= 0) return trimmed;
    final kind = trimmed.substring(0, pipe);
    return '$kind:${_shortSha256(trimmed)}';
  }

  static Future<String?> _readLinuxTag() async {
    final routeFile = File('/proc/net/route');
    if (!await routeFile.exists()) return null;
    final routeText = await routeFile.readAsString();
    return parseLinuxProcNet(
      routeText,
      isWireless: (iface) =>
          Directory('/sys/class/net/$iface/wireless').existsSync(),
      isVirtual: (iface) =>
          File('/sys/class/net/$iface/tun_flags').existsSync(),
    );
  }

  @visibleForTesting
  static String? parseLinuxProcNet(
    String routeText, {
    bool Function(String iface)? isWireless,
    bool Function(String iface)? isVirtual,
  }) {
    String? bestIface;
    String? bestGwHex;
    var bestMetric = 1 << 30;
    final subnetsByIface = <String, Set<String>>{};

    final lines = routeText.split('\n');
    for (var i = 1; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;
      final cols = line.split(RegExp(r'\s+'));
      if (cols.length < 8) continue;
      final iface = cols[0];
      if (_isVirtualLinuxIface(iface) ||
          (isVirtual != null && isVirtual(iface))) {
        continue;
      }
      final dest = cols[1].toUpperCase();
      final gw = cols[2].toUpperCase();
      final flags = int.tryParse(cols[3], radix: 16) ?? 0;
      if ((flags & _linuxRtfUp) == 0) continue;
      final metric = int.tryParse(cols[6]) ?? 0;
      final mask = cols[7].toUpperCase();
      if (dest == '00000000' && mask == '00000000') {
        if (metric < bestMetric) {
          bestMetric = metric;
          bestIface = iface;
          bestGwHex = gw;
        }
      } else if (gw == '00000000' && dest != '00000000') {
        final subIp = _hexLeToIpv4(dest);
        if (subIp == null ||
            subIp.startsWith('127.') ||
            subIp.startsWith('169.254.')) {
          continue;
        }
        (subnetsByIface[iface] ??= <String>{}).add('$subIp/$mask');
      }
    }

    final iface = bestIface;
    if (iface == null) return null;
    if (_isCellularIface(iface)) return 'cell';

    final wireless =
        iface.startsWith('wl') || (isWireless != null && isWireless(iface));
    final kind = wireless ? 'wifi' : 'eth';
    final gwIp = bestGwHex != null ? _hexLeToIpv4(bestGwHex) : null;
    final subnets = [...?subnetsByIface[iface]]..sort();
    final fingerprint =
        '$kind|if=$iface|gw=${gwIp ?? bestGwHex ?? ''}|sub=${subnets.join(',')}';
    return '$kind:${_shortSha256(fingerprint)}';
  }

  static String? _hexLeToIpv4(String hex) {
    if (hex.length != 8) return null;
    final v = int.tryParse(hex, radix: 16);
    if (v == null || v == 0) return null;
    final b0 = v & 0xff;
    final b1 = (v >> 8) & 0xff;
    final b2 = (v >> 16) & 0xff;
    final b3 = (v >> 24) & 0xff;
    return '$b0.$b1.$b2.$b3';
  }

  static Future<String?> _readMacosTag() async {
    final list = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    return tagFromInterfaces([
      for (final nic in list)
        (name: nic.name, ipv4: [for (final a in nic.addresses) a.address]),
    ]);
  }

  @visibleForTesting
  static String? tagFromInterfaces(
    List<({String name, List<String> ipv4})> interfaces,
  ) {
    final parts = <String>[];
    for (final nic in interfaces) {
      if (_isVirtualDarwinIface(nic.name)) continue;
      final prefixes = <String>{};
      for (final ip in nic.ipv4) {
        final octets = ip.split('.');
        if (octets.length != 4) continue;
        final a = int.tryParse(octets[0]);
        final b = int.tryParse(octets[1]);
        final c = int.tryParse(octets[2]);
        if (a == null || b == null || c == null) continue;
        // link-local 169.254/16 и подсети TUN-адаптеров (198.18/15, 172.19/16) пропускаем
        if (a == 127) continue;
        if (a == 169 && b == 254) continue;
        if (a == 198 && (b == 18 || b == 19)) continue;
        if (a == 172 && b == 19) continue;
        prefixes.add('$a.$b.$c');
      }
      if (prefixes.isEmpty) continue;
      final sorted = prefixes.toList()..sort();
      parts.add('${nic.name}:${sorted.join(',')}');
    }
    if (parts.isEmpty) return null;
    parts.sort();
    return 'net:${_shortSha256(parts.join(';'))}';
  }

  static bool _isCellularIface(String name) {
    final lower = name.toLowerCase();
    return lower.startsWith('wwan') ||
        lower.startsWith('rmnet') ||
        lower.startsWith('ccmni') ||
        lower.startsWith('pdp_ip') ||
        lower.startsWith('ppp');
  }

  static bool _isVirtualLinuxIface(String name) {
    final lower = name.toLowerCase();
    return lower == 'lo' ||
        lower == 'meta' ||
        lower.contains('tun') ||
        lower.startsWith('tap') ||
        lower.startsWith('wg') ||
        lower.startsWith('tailscale') ||
        lower.startsWith('docker') ||
        lower.startsWith('br-') ||
        lower.startsWith('virbr') ||
        lower.startsWith('veth') ||
        lower.contains('keqdis');
  }

  static bool _isVirtualDarwinIface(String name) {
    final lower = name.toLowerCase();
    return lower.startsWith('lo') ||
        lower == 'meta' ||
        lower.contains('tun') ||
        lower.startsWith('tap') ||
        lower.startsWith('wg') ||
        lower.startsWith('bridge') ||
        lower.startsWith('awdl') ||
        lower.startsWith('llw') ||
        lower.startsWith('anpi') ||
        lower.startsWith('gif') ||
        lower.startsWith('stf') ||
        lower.startsWith('pktap') ||
        lower.startsWith('ipsec') ||
        lower.startsWith('ppp');
  }

  static String _shortSha256(String input) =>
      sha256.convert(utf8.encode(input)).toString().substring(0, 10);
}

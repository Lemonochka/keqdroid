import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../models/app_settings.dart';
import '../models/tun_settings.dart';
import '../models/xray_core_settings.dart';
import 'config_gen.dart';
import 'local_vpn_proxy.dart';
import 'rule_lists.dart';

// домен VPN-сервера резолвим сперва по DoH мимо провайдера, а к системному DNS уходим только при глушении DoH
class DohLookup {
  DohLookup._();

  static const _defaultEndpoints = [
    'https://1.1.1.1/dns-query',
    'https://8.8.8.8/dns-query',
  ];

  static const _proxyGuardEndpoints = [
    'https://1.1.1.1/dns-query',
    'https://8.8.8.8/dns-query',
    'https://9.9.9.9/dns-query',
  ];

  static const _timeout = Duration(milliseconds: 1200);
  static const _proxyGuardTimeout = Duration(seconds: 4);
  static const _deadCooldown = Duration(seconds: 20);

  static DateTime? _dohDeadUntil;

  @visibleForTesting
  static Future<String?> Function(String host)? debugDohQuery;

  @visibleForTesting
  static Future<String?> Function(
    String host, {
    required List<String> endpoints,
    required int? localHttpProxyPort,
  })? debugDohTransport;

  @visibleForTesting
  static void resetCooldownForTesting() => _dohDeadUntil = null;

  static Future<String?> resolveServerAddress(
    String host, {
    AppSettings? settings,
    int? localHttpProxyPort,
    bool allowDirectFallback = true,
    Future<List<InternetAddress>> Function(String)? systemLookup,
  }) async {
    final trimmed = host.trim();
    if (trimmed.isEmpty || trimmed == '0.0.0.0' || trimmed == '::') return null;
    if (InternetAddress.tryParse(trimmed) != null) {
      return ConfigGeneratorV2.isUsableResolvedServerIp(trimmed)
          ? trimmed
          : null;
    }

    final fromHosts = _lookupStaticHost(trimmed, settings);
    if (fromHosts != null) return fromHosts;

    final plan = _planForHost(trimmed, settings);
    if (plan.letCoreResolve) return null;

    final allowIpv6 =
        settings == null ||
        settings.tun.ipv6 != TunSettings.ipv6Close ||
        settings.xrayCore.dnsQueryStrategy != 'UseIPv4';

    if (plan.endpoints.isNotEmpty) {
      var proxyTransportFailed = false;
      final viaDoh = await _tryDoh(
        trimmed,
        endpoints: plan.endpoints,
        localHttpProxyPort: localHttpProxyPort,
        useSharedCooldown: plan.isDefaultPublic && localHttpProxyPort == null,
        allowIpv6: allowIpv6,
        onAllTransportFailed: localHttpProxyPort != null
            ? () => proxyTransportFailed = true
            : null,
      );
      if (viaDoh != null) return viaDoh;
      // при смене упавшего сервера на ходу прокси старого туннеля мёртв: пробуем прямой DoH мимо TUN
      if (localHttpProxyPort != null &&
          proxyTransportFailed &&
          allowDirectFallback) {
        final directDoh = await _tryDoh(
          trimmed,
          endpoints: plan.endpoints,
          localHttpProxyPort: null,
          useSharedCooldown: plan.isDefaultPublic,
          allowIpv6: allowIpv6,
        );
        if (directDoh != null) return directDoh;
      }
      if (localHttpProxyPort != null &&
          (!allowDirectFallback || !proxyTransportFailed)) {
        return null;
      }
    }

    if (localHttpProxyPort != null && !allowDirectFallback) {
      return null;
    }

    // на Android пакет приложения исключён из TUN: при живом VPN системный getaddrinfo ушёл бы мимо туннеля
    if (Platform.isAndroid &&
        localHttpProxyPort != null &&
        systemLookup == null) {
      return null;
    }

    try {
      final addresses = await (systemLookup != null
          ? systemLookup(trimmed)
          : InternetAddress.lookup(trimmed).timeout(const Duration(seconds: 3)));
      for (final item in addresses) {
        if (ConfigGeneratorV2.isUsableResolvedServerIpv4(item.address)) {
          return item.address;
        }
      }
      for (final item in addresses) {
        if (ConfigGeneratorV2.isUsableResolvedServerIp(item.address)) {
          return item.address;
        }
      }
    } catch (_) {}
    return null;
  }

  static Future<bool> hostResolvesToDisallowedViaProxy(
    String host, {
    required int proxyPort,
    required bool Function(InternetAddress) isDisallowed,
    Iterable<String> extraDohServers = const [],
    AppSettings? settings,
  }) async {
    if (host.contains('%')) return true;
    var clean =
        (host.startsWith('[') && host.endsWith(']')
                ? host.substring(1, host.length - 1)
                : host)
            .trim();
    while (clean.endsWith('.')) {
      clean = clean.substring(0, clean.length - 1);
    }
    if (clean.isEmpty) return true;
    final literal = InternetAddress.tryParse(clean);
    if (literal != null) return isDisallowed(literal);

    final wireA = encodeQuery(clean, qtype: 1);
    final wireAAAA = encodeQuery(clean, qtype: 28);
    if (wireA == null || wireAAAA == null) return true;

    final customForHost = settings != null
        ? _planForHost(clean, settings)
        : null;
    final endpoints = <String>{
      if (customForHost != null && !customForHost.isDefaultPublic)
        ...customForHost.endpoints,
      ..._ipLiteralDohUrls(extraDohServers),
      ..._proxyGuardEndpoints,
    }.toList();

    final responses = await Future.wait([
      _postWireToFirstReachable(
        wireA,
        endpoints: endpoints,
        localHttpProxyPort: proxyPort,
        allowNxdomain: true,
        timeout: _proxyGuardTimeout,
      ),
      _postWireToFirstReachable(
        wireAAAA,
        endpoints: endpoints,
        localHttpProxyPort: proxyPort,
        allowNxdomain: true,
        timeout: _proxyGuardTimeout,
      ),
    ]);

    var resolvedCount = 0;
    for (final bytes in responses) {
      // обычный IPv4-only домен отдаёт пустой NOERROR, а null озн. отказ всех резолверов (окно для AAAA SSRF)
      if (bytes == null) return true;
      final addrs = decodeAddresses(bytes);
      if (addrs.any(isDisallowed)) return true;
      resolvedCount += addrs.length;
    }
    return resolvedCount == 0;
  }

  static String? _lookupStaticHost(String host, AppSettings? settings) {
    if (settings == null) return null;
    final rawHosts = settings.xrayCore.dnsHosts.trim();
    if (rawHosts.isEmpty) return null;
    final entries = XrayCoreSettings.parseDnsHosts(rawHosts).entries;
    if (entries.isEmpty) return null;

    final lower = host.toLowerCase();
    List<String>? matched = entries[lower];
    if (matched == null) {
      var bestLen = -1;
      for (final entry in entries.entries) {
        final key = entry.key;
        if (!key.startsWith('*.')) continue;
        final suffix = key.substring(2);
        if (suffix.isEmpty) continue;
        if ((lower == suffix || lower.endsWith('.$suffix')) &&
            suffix.length > bestLen) {
          bestLen = suffix.length;
          matched = entry.value;
        }
      }
    }
    if (matched == null) return null;
    for (final ip in matched) {
      if (ConfigGeneratorV2.isUsableResolvedServerIpv4(ip)) return ip;
    }
    for (final ip in matched) {
      if (ConfigGeneratorV2.isUsableResolvedServerIp(ip)) return ip;
    }
    return null;
  }

  static ({
    List<String> endpoints,
    bool isDefaultPublic,
    bool letCoreResolve,
  })
  _planForHost(String host, AppSettings? settings) {
    if (settings == null) {
      return (
        endpoints: _defaultEndpoints,
        isDefaultPublic: true,
        letCoreResolve: false,
      );
    }
    final core = settings.xrayCore;
    final lower = host.toLowerCase();

    if (core.dnsPolicy.trim().isNotEmpty) {
      final policies = XrayCoreSettings.parseDnsPolicy(core.dnsPolicy).entries;
      List<String>? matched = policies[lower];
      if (matched == null) {
        var bestLen = -1;
        for (final entry in policies.entries) {
          final key = entry.key;
          if (!key.startsWith('*.')) continue;
          final suffix = key.substring(2);
          if (suffix.isEmpty) continue;
          if ((lower == suffix || lower.endsWith('.$suffix')) &&
              suffix.length > bestLen) {
            bestLen = suffix.length;
            matched = entry.value;
          }
        }
      }
      if (matched != null && matched.isNotEmpty) {
        final doh = _ipLiteralDohUrls(matched);
        if (doh.isNotEmpty) {
          return (
            endpoints: doh,
            isDefaultPublic: false,
            letCoreResolve: false,
          );
        }
        final wantsSystem = matched.any((s) {
          final v = s.trim().toLowerCase();
          return v == 'localhost' || v == 'system';
        });
        return (
          endpoints: const [],
          isDefaultPublic: false,
          letCoreResolve: !wantsSystem,
        );
      }
    }

    if (core.dnsSplitDirectDomains &&
        _matchesDirectDomainRule(lower, settings.directRules)) {
      return (
        endpoints: const [],
        isDefaultPublic: false,
        letCoreResolve: false,
      );
    }

    if (core.dnsUseCustom) {
      final doh = _ipLiteralDohUrls(
        core.dnsServers.split(RegExp(r'[\r\n,;]+')),
      );
      return (
        endpoints: doh,
        isDefaultPublic: false,
        letCoreResolve: false,
      );
    }

    return (
      endpoints: _defaultEndpoints,
      isDefaultPublic: true,
      letCoreResolve: false,
    );
  }

  static bool _matchesDirectDomainRule(String lowerHost, String rawRules) {
    if (rawRules.trim().isEmpty) return false;
    for (final raw in routingEntries(rawRules)) {
      if (isRuleListUrl(raw)) continue;
      var token = raw.trim().toLowerCase();
      if (token.isEmpty ||
          token.startsWith('geosite:') ||
          token.startsWith('geoip:') ||
          token.startsWith('ext:') ||
          token.startsWith('regexp:')) {
        continue;
      }
      if (token.startsWith('full:')) {
        if (lowerHost == token.substring(5).trim()) return true;
        continue;
      }
      if (token.startsWith('domain:')) {
        token = token.substring(7).trim();
      } else if (token.startsWith('*.')) {
        token = token.substring(2).trim();
      } else if (token.startsWith('.')) {
        token = token.substring(1).trim();
      }
      if (token.isEmpty ||
          token.contains('/') ||
          InternetAddress.tryParse(token) != null) {
        continue;
      }
      if (lowerHost == token || lowerHost.endsWith('.$token')) return true;
    }
    return false;
  }

  static List<String> _ipLiteralDohUrls(Iterable<String> rawServers) {
    final out = <String>{};
    for (final item in rawServers) {
      var s = item.trim();
      if (s.isEmpty) continue;
      if (s.toLowerCase().startsWith('https+local://')) {
        s = 'https://${s.substring('https+local://'.length)}';
      }
      if (!s.toLowerCase().startsWith('https://')) continue;
      final uri = Uri.tryParse(s);
      if (uri == null || uri.host.isEmpty) continue;
      final cleanHost =
          uri.host.startsWith('[') && uri.host.endsWith(']')
          ? uri.host.substring(1, uri.host.length - 1)
          : uri.host;
      // dart:_http снимает скобки с IPv6 в CONNECT host:port, поэтому оставляем только публичный IPv4
      if (!ConfigGeneratorV2.isUsableResolvedServerIpv4(cleanHost)) continue;
      final normalized = uri.path.isEmpty || uri.path == '/'
          ? uri.replace(path: '/dns-query').toString()
          : uri.toString();
      out.add(normalized);
    }
    return out.toList();
  }

  static Future<String?> _tryDoh(
    String host, {
    required List<String> endpoints,
    required int? localHttpProxyPort,
    required bool useSharedCooldown,
    bool allowIpv6 = false,
    void Function()? onAllTransportFailed,
  }) async {
    final transportOverride = debugDohTransport;
    if (transportOverride != null) {
      final now = DateTime.now();
      if (useSharedCooldown &&
          _dohDeadUntil != null &&
          now.isBefore(_dohDeadUntil!)) {
        return null;
      }
      try {
        final ip = await transportOverride(
          host,
          endpoints: endpoints,
          localHttpProxyPort: localHttpProxyPort,
        );
        final usable = allowIpv6
            ? ConfigGeneratorV2.isUsableResolvedServerIp(ip)
            : ConfigGeneratorV2.isUsableResolvedServerIpv4(ip);
        if (ip != null && usable) {
          if (useSharedCooldown) _dohDeadUntil = null;
          return ip;
        }
        return null;
      } catch (_) {
        onAllTransportFailed?.call();
        if (useSharedCooldown) {
          _dohDeadUntil = DateTime.now().add(_deadCooldown);
        }
        return null;
      }
    }

    final override = debugDohQuery;
    if (override != null) {
      final now = DateTime.now();
      if (useSharedCooldown &&
          _dohDeadUntil != null &&
          now.isBefore(_dohDeadUntil!)) {
        return null;
      }
      try {
        final ip = await override(host);
        final usable = allowIpv6
            ? ConfigGeneratorV2.isUsableResolvedServerIp(ip)
            : ConfigGeneratorV2.isUsableResolvedServerIpv4(ip);
        if (ip != null && usable) {
          if (useSharedCooldown) _dohDeadUntil = null;
          return ip;
        }
        return null;
      } catch (_) {
        onAllTransportFailed?.call();
        if (useSharedCooldown) {
          _dohDeadUntil = DateTime.now().add(_deadCooldown);
        }
        return null;
      }
    }
    if (Platform.environment.containsKey('FLUTTER_TEST')) return null;

    final now = DateTime.now();
    if (useSharedCooldown &&
        _dohDeadUntil != null &&
        now.isBefore(_dohDeadUntil!)) {
      return null;
    }

    final wire = encodeAQuery(host);
    if (wire == null) return null;

    final bytes = await _postWireToFirstReachable(
      wire,
      endpoints: endpoints,
      localHttpProxyPort: localHttpProxyPort,
      onAllTransportFailed: () {
        onAllTransportFailed?.call();
        if (useSharedCooldown) {
          _dohDeadUntil = DateTime.now().add(_deadCooldown);
        }
      },
    );
    if (bytes == null) return null;
    if (useSharedCooldown) _dohDeadUntil = null;
    final v4 = decodeAResponse(bytes);
    if (v4 != null || !allowIpv6) return v4;

    final wire6 = encodeQuery(host, qtype: 28);
    if (wire6 == null) return null;
    final bytes6 = await _postWireToFirstReachable(
      wire6,
      endpoints: endpoints,
      localHttpProxyPort: localHttpProxyPort,
    );
    if (bytes6 == null) return null;
    for (final addr in decodeAddresses(bytes6)) {
      if (ConfigGeneratorV2.isUsableResolvedServerIp(addr.address)) {
        return addr.address;
      }
    }
    return null;
  }

  static bool _isUsableDnsResponse(Uint8List b, {bool allowNxdomain = false}) {
    if (b.length < 12) return false;
    // RFC 8484 / RFC 1035: QR=1 (ответ) и TC=0 (по HTTPS усечённый пакет битый)
    if ((b[2] & 0x80) == 0 || (b[2] & 0x02) != 0) return false;
    final rcode = b[3] & 0x0f;
    return rcode == 0 || (allowNxdomain && rcode == 3);
  }

  static Future<Uint8List?> _postWireToFirstReachable(
    Uint8List wire, {
    required List<String> endpoints,
    required int? localHttpProxyPort,
    bool allowNxdomain = false,
    Duration timeout = _timeout,
    void Function()? onAllTransportFailed,
  }) async {
    var transportFailed = 0;
    for (final endpoint in endpoints) {
      final res = await _postSingleEndpoint(
        endpoint,
        wire,
        localHttpProxyPort: localHttpProxyPort,
        allowAuthRetry: true,
        timeout: timeout,
      );
      if (res.transportFailed) {
        transportFailed++;
        continue;
      }
      final respBytes = res.bytes;
      if (respBytes != null &&
          _isUsableDnsResponse(respBytes, allowNxdomain: allowNxdomain)) {
        return respBytes;
      }
    }
    if (endpoints.isNotEmpty && transportFailed == endpoints.length) {
      onAllTransportFailed?.call();
    }
    return null;
  }

  static Future<({Uint8List? bytes, bool transportFailed})> _postSingleEndpoint(
    String endpoint,
    Uint8List wire, {
    required int? localHttpProxyPort,
    required bool allowAuthRetry,
    Duration timeout = _timeout,
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    if (localHttpProxyPort != null) {
      configureHttpClientForLocalVpnProxy(client, () => localHttpProxyPort);
    } else {
      client.findProxy = (_) => 'DIRECT';
    }
    try {
      final req = await client.postUrl(Uri.parse(endpoint)).timeout(timeout);
      req.headers
        ..set(HttpHeaders.contentTypeHeader, 'application/dns-message')
        ..set(HttpHeaders.acceptHeader, 'application/dns-message');
      req.contentLength = wire.length;
      req.add(wire);
      final resp = await req.close().timeout(timeout);
      final mime = resp.headers.contentType?.mimeType.toLowerCase() ?? '';
      if (resp.statusCode != 200 || mime != 'application/dns-message') {
        await resp.drain<void>().timeout(timeout).catchError((_) {});
        return (bytes: null, transportFailed: false);
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in resp.timeout(timeout)) {
        builder.add(chunk);
        if (builder.length > 65535) {
          return (bytes: null, transportFailed: false);
        }
      }
      return (bytes: builder.takeBytes(), transportFailed: false);
    } catch (e) {
      if (allowAuthRetry &&
          localHttpProxyPort != null &&
          isLocalProxyAuthRefusal(e) &&
          localProxyCredentialsSync != null) {
        client.close(force: true);
        try {
          await localProxyCredentialsSync!();
        } catch (_) {
          return (bytes: null, transportFailed: true);
        }
        return _postSingleEndpoint(
          endpoint,
          wire,
          localHttpProxyPort: localHttpProxyPort,
          allowAuthRetry: false,
          timeout: timeout,
        );
      }
      return (bytes: null, transportFailed: true);
    } finally {
      client.close(force: true);
    }
  }

  @visibleForTesting
  static Future<Uint8List?> postWireForTest(
    Uint8List wire, {
    required List<String> endpoints,
    required int? localHttpProxyPort,
    void Function()? onAllTransportFailed,
  }) => _postWireToFirstReachable(
    wire,
    endpoints: endpoints,
    localHttpProxyPort: localHttpProxyPort,
    onAllTransportFailed: onAllTransportFailed,
  );

  @visibleForTesting
  static Uint8List? encodeAQuery(String host) => encodeQuery(host, qtype: 1);

  @visibleForTesting
  static Uint8List? encodeQuery(String host, {required int qtype}) {
    var clean = host.trim();
    if (clean.endsWith('.')) clean = clean.substring(0, clean.length - 1);
    if (clean.isEmpty || clean.length > 253) return null;
    final labels = clean.split('.');
    final out = BytesBuilder(copy: false)
      // ID=0 (RFC 8484), RD=1, QDCOUNT=1
      ..add(const [0, 0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
    for (final label in labels) {
      if (label.isEmpty || label.length > 63) return null;
      final units = label.codeUnits;
      for (final c in units) {
        if (c <= 0x20 || c >= 0x7f) return null;
      }
      out
        ..addByte(units.length)
        ..add(units);
    }
    out.add([0, (qtype >> 8) & 0xff, qtype & 0xff, 0, 1]);
    return out.takeBytes();
  }

  @visibleForTesting
  static String? decodeAResponse(Uint8List b) {
    for (final addr in decodeAddresses(b)) {
      if (addr.type == InternetAddressType.IPv4 &&
          ConfigGeneratorV2.isUsableResolvedServerIpv4(addr.address)) {
        return addr.address;
      }
    }
    return null;
  }

  @visibleForTesting
  static List<InternetAddress> decodeAddresses(Uint8List b) {
    if (!_isUsableDnsResponse(b)) return const [];
    final qdCount = (b[4] << 8) | b[5];
    final anCount = (b[6] << 8) | b[7];
    var offset = 12;
    for (var i = 0; i < qdCount; i++) {
      offset = _skipName(b, offset);
      if (offset < 0 || offset + 4 > b.length) return const [];
      offset += 4;
    }
    final out = <InternetAddress>[];
    for (var i = 0; i < anCount; i++) {
      offset = _skipName(b, offset);
      if (offset < 0 || offset + 10 > b.length) break;
      final type = (b[offset] << 8) | b[offset + 1];
      final cls = (b[offset + 2] << 8) | b[offset + 3];
      final rdLen = (b[offset + 8] << 8) | b[offset + 9];
      offset += 10;
      if (offset + rdLen > b.length) break;
      if (type == 1 && cls == 1 && rdLen == 4) {
        final raw = Uint8List.sublistView(b, offset, offset + 4);
        out.add(InternetAddress.fromRawAddress(raw));
      } else if (type == 28 && cls == 1 && rdLen == 16) {
        final raw = Uint8List.sublistView(b, offset, offset + 16);
        out.add(InternetAddress.fromRawAddress(raw));
      }
      offset += rdLen;
    }
    return out;
  }

  static int _skipName(Uint8List b, int start) {
    var o = start;
    for (var hops = 0; hops < 128; hops++) {
      if (o >= b.length) return -1;
      final len = b[o];
      if (len == 0) return o + 1;
      if ((len & 0xc0) == 0xc0) {
        return o + 2 <= b.length ? o + 2 : -1;
      }
      if ((len & 0xc0) != 0) return -1;
      o += 1 + len;
    }
    return -1;
  }
}

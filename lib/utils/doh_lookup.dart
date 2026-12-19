import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../models/app_settings.dart';
import '../models/tun_settings.dart';
import '../models/xray_core_settings.dart';
import '../platform/windows_cert_trust.dart';
import '../services/tunnel_session_builder.dart';
import '../tunnel/connection_mode.dart';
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
  static const _proxyFastBudget = Duration(milliseconds: 800);
  static const _proxyStagger = Duration(milliseconds: 200);
  static const _proxyGuardTimeout = Duration(seconds: 4);
  static const _deadCooldown = Duration(seconds: 20);
  static const _maxResolvedTtlSeconds = 60;
  static const _maxCachedResolved = 256;

  static DateTime? _dohDeadUntil;
  static final Stopwatch _cacheClock = Stopwatch()..start();
  static final _resolvedCache = <String, ({String ip, int untilMs})>{};

  @visibleForTesting
  static Future<String?> Function(String host)? debugDohQuery;

  @visibleForTesting
  static Future<String?> Function(
    String host, {
    required List<String> endpoints,
    required int? localHttpProxyPort,
  })?
  debugDohTransport;

  @visibleForTesting
  static Future<({Uint8List? bytes, bool transportFailed})> Function(
    String endpoint,
    Uint8List wire,
  )?
  debugWireTransport;

  @visibleForTesting
  static bool debugAllowHttpInTest = false;

  @visibleForTesting
  static List<String>? debugEndpointsOverride;

  static final _digitsOnly = RegExp(r'^\d+$');

  @visibleForTesting
  static void resetCooldownForTesting() {
    _dohDeadUntil = null;
    _resolvedCache.clear();
  }

  static String _trimTrailingDots(String host) {
    var clean = host.trim();
    while (clean.endsWith('.')) {
      clean = clean.substring(0, clean.length - 1);
    }
    return clean;
  }

  @visibleForTesting
  static bool allowsIpv6(AppSettings? settings, {bool? isAndroid}) {
    if (settings == null) return true;
    final android = isAndroid ?? Platform.isAndroid;
    final mode = TunnelSessionBuilder.resolveMode(
      settings,
      isAndroid: android,
    );
    if (mode == ConnectionMode.tun) {
      if (settings.tun.ipv6 == TunSettings.ipv6Close ||
          (android && settings.tun.ipv6 == TunSettings.ipv6Bypass)) {
        return false;
      }
      if (settings.tun.ipv6 == TunSettings.ipv6Vpn) return true;
    }
    return settings.xrayCore.dnsQueryStrategy != 'UseIPv4';
  }

  static bool _allowsIpv6(AppSettings? settings) => allowsIpv6(settings);

  static Future<String?> resolveServerAddress(
    String host, {
    AppSettings? settings,
    int? localHttpProxyPort,
    bool allowDirectFallback = true,
    Future<List<InternetAddress>> Function(String)? systemLookup,
  }) async {
    final trimmed = _trimTrailingDots(host);
    if (trimmed.isEmpty || trimmed == '0.0.0.0' || trimmed == '::') return null;
    final allowIpv6 = _allowsIpv6(settings);
    if (InternetAddress.tryParse(trimmed) != null) {
      final ok = allowIpv6
          ? ConfigGeneratorV2.isUsableResolvedServerIp(trimmed)
          : ConfigGeneratorV2.isUsableResolvedServerIpv4(trimmed);
      return ok ? trimmed : null;
    }

    final fromHosts = _lookupStaticHost(
      trimmed,
      settings,
      allowIpv6: allowIpv6,
    );
    if (fromHosts != null) return fromHosts;
    // без локального порта и с запретом прямого отката даже первый DoH напрямую слать нельзя
    if (localHttpProxyPort == null && !allowDirectFallback) return null;

    final plan = _planForHost(trimmed, settings);
    if (plan.letCoreResolve) return null;

    final canCache =
        debugDohTransport == null &&
        debugDohQuery == null &&
        systemLookup == null;
    final cacheKey = canCache
        ? '${trimmed.toLowerCase()}|$allowIpv6|${localHttpProxyPort ?? 'direct'}|${plan.endpoints.join(',')}'
        : null;
    if (cacheKey != null) {
      final hit = _resolvedCache[cacheKey];
      if (hit != null) {
        if (_cacheClock.elapsedMilliseconds < hit.untilMs) return hit.ip;
        _resolvedCache.remove(cacheKey);
      }
    }

    String? remember(({String ip, int? ttlSeconds})? hit) {
      if (hit == null) return null;
      final ttl = hit.ttlSeconds;
      if (cacheKey != null && ttl != null && ttl > 0) {
        final nowMs = _cacheClock.elapsedMilliseconds;
        final cappedSeconds = ttl < _maxResolvedTtlSeconds
            ? ttl
            : _maxResolvedTtlSeconds;
        if (!_resolvedCache.containsKey(cacheKey) &&
            _resolvedCache.length >= _maxCachedResolved) {
          _resolvedCache.removeWhere((_, v) => nowMs >= v.untilMs);
          if (_resolvedCache.length >= _maxCachedResolved) {
            _resolvedCache.remove(_resolvedCache.keys.first);
          }
        }
        _resolvedCache[cacheKey] = (
          ip: hit.ip,
          untilMs: nowMs + cappedSeconds * 1000,
        );
      }
      return hit.ip;
    }

    if (plan.endpoints.isNotEmpty) {
      var proxyTransportFailed = false;
      final viaDoh = await _tryDoh(
        trimmed,
        endpoints: plan.endpoints,
        localHttpProxyPort: localHttpProxyPort,
        useSharedCooldown: plan.isDefaultPublic && localHttpProxyPort == null,
        allowIpv6: allowIpv6,
        fastProxyFallback: localHttpProxyPort != null && allowDirectFallback,
        onAllTransportFailed: localHttpProxyPort != null
            ? () => proxyTransportFailed = true
            : null,
      );
      if (viaDoh != null) return remember(viaDoh);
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
        if (directDoh != null) return remember(directDoh);
      }
      if (localHttpProxyPort != null &&
          (!allowDirectFallback || !proxyTransportFailed)) {
        return null;
      }
    }

    if (localHttpProxyPort != null) {
      return null;
    }

    try {
      final addresses = await (systemLookup != null
          ? systemLookup(trimmed)
          : InternetAddress.lookup(
              trimmed,
              type: allowIpv6
                  ? InternetAddressType.any
                  : InternetAddressType.IPv4,
            ).timeout(const Duration(seconds: 3)));
      for (final item in addresses) {
        if (ConfigGeneratorV2.isUsableResolvedServerIpv4(item.address)) {
          return item.address;
        }
      }
      if (allowIpv6) {
        for (final item in addresses) {
          if (ConfigGeneratorV2.isUsableResolvedServerIp(item.address)) {
            return item.address;
          }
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
    final clean = _trimTrailingDots(
      host.startsWith('[') && host.endsWith(']')
          ? host.substring(1, host.length - 1)
          : host,
    );
    if (clean.isEmpty) return true;
    final literal = InternetAddress.tryParse(clean);
    if (literal != null) return isDisallowed(literal);

    // ядро проверяет все совпавшие правила hosts раньше DNS (app/dns/hosts.go:79-90)
    final staticEntries = _allMatchingStaticHostIps(clean, settings);
    if (staticEntries.isNotEmpty) {
      var usableCount = 0;
      for (final rawIp in staticEntries) {
        final parsed = InternetAddress.tryParse(rawIp.trim());
        if (parsed == null) continue;
        if (isDisallowed(parsed)) return true;
        usableCount++;
      }
      if (usableCount > 0) return false;
    }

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
    for (final reply in responses) {
      // обычный IPv4-only домен отдаёт пустой NOERROR, а null озн. отказ всех резолверов (окно для AAAA SSRF)
      if (reply == null) return true;
      final addrs = decodeAddresses(reply.bytes);
      if (addrs.any(isDisallowed)) return true;
      resolvedCount += addrs.length;
    }
    return resolvedCount == 0;
  }

  static List<String> _allMatchingStaticHostIps(
    String host,
    AppSettings? settings,
  ) {
    if (settings == null) return const [];
    final rawHosts = settings.xrayCore.dnsHosts.trim();
    if (rawHosts.isEmpty) return const [];
    final entries = XrayCoreSettings.parseDnsHosts(rawHosts).entries;
    if (entries.isEmpty) return const [];

    final lower = host.toLowerCase();
    final out = <String>[];
    final exact = entries[lower];
    if (exact != null) out.addAll(exact);
    for (final entry in entries.entries) {
      final key = entry.key;
      if (!key.startsWith('*.')) continue;
      final suffix = key.substring(2);
      if (suffix.isEmpty) continue;
      if (lower == suffix || lower.endsWith('.$suffix')) {
        out.addAll(entry.value);
      }
    }
    return out;
  }

  static List<String>? _matchStaticHostIps(String host, AppSettings? settings) {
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
    return matched;
  }

  static String? _lookupStaticHost(
    String host,
    AppSettings? settings, {
    required bool allowIpv6,
  }) {
    final matched = _matchStaticHostIps(host, settings);
    if (matched == null) return null;
    for (final ip in matched) {
      if (ConfigGeneratorV2.isUsableResolvedServerIpv4(ip)) return ip;
    }
    if (allowIpv6) {
      for (final ip in matched) {
        if (ConfigGeneratorV2.isUsableResolvedServerIp(ip)) return ip;
      }
    }
    return null;
  }

  static ({List<String> endpoints, bool isDefaultPublic, bool letCoreResolve})
  _planForHost(String host, AppSettings? settings) {
    final overrideEndpoints = debugEndpointsOverride;
    if (overrideEndpoints != null) {
      return (
        endpoints: overrideEndpoints,
        isDefaultPublic: false,
        letCoreResolve: false,
      );
    }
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
        core.dnsSplitApplies &&
        _matchesDirectDomainRule(lower, settings.directRules)) {
      if (!core.dnsUseCustom) {
        return (
          endpoints: const [],
          isDefaultPublic: false,
          letCoreResolve: false,
        );
      }
      final customLines = [
        for (final line in core.dnsServers.split(RegExp(r'[\r\n,;]+')))
          if (line.trim().isNotEmpty &&
              XrayCoreSettings.xrayDnsEntry(line) != null)
            line.trim(),
      ];
      if (customLines.isNotEmpty) {
        final first = customLines.first;
        final firstDoh = _ipLiteralDohUrls([first]);
        if (firstDoh.isNotEmpty) {
          return (
            endpoints: firstDoh,
            isDefaultPublic: false,
            letCoreResolve: false,
          );
        }
        final lowerFirst = first.toLowerCase();
        final wantsSystem =
            lowerFirst == 'localhost' || lowerFirst == 'system';
        return (
          endpoints: const [],
          isDefaultPublic: false,
          letCoreResolve: !wantsSystem,
        );
      }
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
      return (endpoints: doh, isDefaultPublic: false, letCoreResolve: false);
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
      final cleanHost = uri.host.startsWith('[') && uri.host.endsWith(']')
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

  static Future<({String ip, int? ttlSeconds})?> _tryDoh(
    String host, {
    required List<String> endpoints,
    required int? localHttpProxyPort,
    required bool useSharedCooldown,
    bool allowIpv6 = false,
    bool fastProxyFallback = false,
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
          return (ip: ip, ttlSeconds: null);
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
          return (ip: ip, ttlSeconds: null);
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
    if (Platform.environment.containsKey('FLUTTER_TEST') &&
        debugWireTransport == null &&
        !debugAllowHttpInTest) {
      return null;
    }

    final now = DateTime.now();
    if (useSharedCooldown &&
        _dohDeadUntil != null &&
        now.isBefore(_dohDeadUntil!)) {
      return null;
    }

    void handleTransportFailed() {
      onAllTransportFailed?.call();
      if (useSharedCooldown) {
        _dohDeadUntil = DateTime.now().add(_deadCooldown);
      }
    }

    final wire = encodeAQuery(host);
    if (wire == null) return null;

    final reply = await _postWireToFirstReachable(
      wire,
      endpoints: endpoints,
      localHttpProxyPort: localHttpProxyPort,
      staggerProxy: fastProxyFallback,
      onAllTransportFailed: handleTransportFailed,
    );
    if (reply == null) return null;
    if (useSharedCooldown) _dohDeadUntil = null;
    final v4 = decodeAResponseWithTtl(reply.bytes);
    if (v4 != null) {
      return (
        ip: v4.ip,
        ttlSeconds: adjustTtlForHttpHeaders(
          v4.ttlSeconds,
          ageValues: reply.ageValues,
          cacheControlValues: reply.cacheControlValues,
        ),
      );
    }
    if (!allowIpv6) return null;

    final wire6 = encodeQuery(host, qtype: 28);
    if (wire6 == null) return null;
    final reply6 = await _postWireToFirstReachable(
      wire6,
      endpoints: endpoints,
      localHttpProxyPort: localHttpProxyPort,
      staggerProxy: fastProxyFallback,
      onAllTransportFailed: handleTransportFailed,
    );
    if (reply6 == null) return null;
    final v6 = decodeUsableResponseWithTtl(reply6.bytes);
    if (v6 == null) return null;
    return (
      ip: v6.ip,
      ttlSeconds: adjustTtlForHttpHeaders(
        v6.ttlSeconds,
        ageValues: reply6.ageValues,
        cacheControlValues: reply6.cacheControlValues,
      ),
    );
  }

  static bool _isUsableDnsResponse(Uint8List b, {bool allowNxdomain = false}) {
    if (b.length < 12) return false;
    // RFC 8484 / RFC 1035: QR=1 (ответ), TC=0 (по HTTPS усечённый пакет битый) и хотя бы один вопрос
    if ((b[2] & 0x80) == 0 || (b[2] & 0x02) != 0) return false;
    if (((b[4] << 8) | b[5]) < 1) return false;
    final rcode = b[3] & 0x0f;
    return rcode == 0 || (allowNxdomain && rcode == 3);
  }

  static bool _responseMatchesQuery(Uint8List query, Uint8List resp) {
    if (query.length < 16 || resp.length < 16) return false;
    if (((resp[4] << 8) | resp[5]) != 1) return false;
    final q1 = _readName(query, 12);
    final q2 = _readName(resp, 12);
    if (q1 == null || q2 == null || q1.name.isEmpty || q1.name != q2.name) {
      return false;
    }
    if (q1.nextOffset + 4 > query.length || q2.nextOffset + 4 > resp.length) {
      return false;
    }
    for (var i = 0; i < 4; i++) {
      if (query[q1.nextOffset + i] != resp[q2.nextOffset + i]) return false;
    }
    return true;
  }

  // RFC 8484 § 5.1 и RFC 9111 § 5.1, § 5.2.2: вычитаем HTTP Age и ограничиваем время жизни по Cache-Control
  @visibleForTesting
  static int adjustTtlForHttpHeaders(
    int dnsTtlSeconds, {
    List<String>? ageValues,
    List<String>? cacheControlValues,
  }) {
    if (dnsTtlSeconds <= 0) return 0;
    var ageSeconds = 0;
    if (ageValues != null && ageValues.isNotEmpty) {
      final firstMember = ageValues.first.split(',').first.trim();
      if (_digitsOnly.hasMatch(firstMember)) {
        final parsed = int.tryParse(firstMember);
        ageSeconds = (parsed == null || parsed > 0x7fffffff)
            ? 0x7fffffff
            : parsed;
      }
    }

    int? maxAgeSeconds;
    if (cacheControlValues != null) {
      for (final header in cacheControlValues) {
        for (final rawDirective in header.split(',')) {
          final directive = rawDirective.trim();
          if (directive.isEmpty) continue;
          final eq = directive.indexOf('=');
          final name = (eq < 0 ? directive : directive.substring(0, eq))
              .trim()
              .toLowerCase();
          if (name == 'no-store' || name == 'no-cache') return 0;
          if (name == 'max-age' && eq >= 0) {
            var val = directive.substring(eq + 1).trim();
            if (val.length >= 2 && val.startsWith('"') && val.endsWith('"')) {
              val = val.substring(1, val.length - 1).trim();
            }
            if (_digitsOnly.hasMatch(val)) {
              final parsed = int.tryParse(val);
              final clamped = (parsed == null || parsed > 0x7fffffff)
                  ? 0x7fffffff
                  : parsed;
              if (maxAgeSeconds == null || clamped < maxAgeSeconds) {
                maxAgeSeconds = clamped;
              }
            }
          }
        }
      }
    }

    var remaining = dnsTtlSeconds - ageSeconds;
    if (maxAgeSeconds != null) {
      final httpRemaining = maxAgeSeconds - ageSeconds;
      if (httpRemaining < remaining) remaining = httpRemaining;
    }
    return remaining > 0 ? remaining : 0;
  }

  static Future<
    ({
      Uint8List bytes,
      List<String>? ageValues,
      List<String>? cacheControlValues,
    })?
  >
  _postWireToFirstReachable(
    Uint8List wire, {
    required List<String> endpoints,
    required int? localHttpProxyPort,
    bool allowNxdomain = false,
    bool staggerProxy = false,
    Duration timeout = _timeout,
    void Function()? onAllTransportFailed,
  }) async {
    if (staggerProxy &&
        localHttpProxyPort != null &&
        debugWireTransport == null &&
        endpoints.isNotEmpty) {
      return _postWireStaggered(
        wire,
        endpoints: endpoints,
        localHttpProxyPort: localHttpProxyPort,
        allowNxdomain: allowNxdomain,
        budget: _proxyFastBudget,
        onAllTransportFailed: onAllTransportFailed,
      );
    }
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
          _isUsableDnsResponse(respBytes, allowNxdomain: allowNxdomain) &&
          _responseMatchesQuery(wire, respBytes)) {
        return (
          bytes: respBytes,
          ageValues: res.ageValues,
          cacheControlValues: res.cacheControlValues,
        );
      }
    }
    if (endpoints.isNotEmpty && transportFailed == endpoints.length) {
      onAllTransportFailed?.call();
    }
    return null;
  }

  // При смене упавшего сервера последовательный перебор двух DoH по 1,2 с держал переключение 2,4 с;
  // второй резолвер запускается с небольшим сдвигом в общем бюджете 800 мс.
  static Future<
    ({
      Uint8List bytes,
      List<String>? ageValues,
      List<String>? cacheControlValues,
    })?
  >
  _postWireStaggered(
    Uint8List wire, {
    required List<String> endpoints,
    required int localHttpProxyPort,
    required bool allowNxdomain,
    required Duration budget,
    void Function()? onAllTransportFailed,
  }) async {
    final sw = Stopwatch()..start();
    final winner = Completer<
      ({
        Uint8List bytes,
        List<String>? ageValues,
        List<String>? cacheControlValues,
      })?
    >();
    final timers = <Timer>[];

    Future<({bool launched, bool transportFailed})> worker(int index) async {
      if (_proxyStagger * index >= budget) {
        return (launched: false, transportFailed: false);
      }
      if (index > 0) {
        final gate = Completer<void>();
        final timer = Timer(_proxyStagger * index, () {
          if (!gate.isCompleted) gate.complete();
        });
        timers.add(timer);
        await Future.any([gate.future, winner.future]);
        timer.cancel();
      }
      if (winner.isCompleted) {
        return (launched: false, transportFailed: false);
      }
      final left = budget - sw.elapsed;
      if (left <= Duration.zero) {
        return (launched: true, transportFailed: true);
      }
      final res = await _postSingleEndpoint(
        endpoints[index],
        wire,
        localHttpProxyPort: localHttpProxyPort,
        allowAuthRetry: true,
        timeout: left,
      );
      final respBytes = res.bytes;
      if (!winner.isCompleted &&
          !res.transportFailed &&
          respBytes != null &&
          _isUsableDnsResponse(respBytes, allowNxdomain: allowNxdomain) &&
          _responseMatchesQuery(wire, respBytes)) {
        winner.complete((
          bytes: respBytes,
          ageValues: res.ageValues,
          cacheControlValues: res.cacheControlValues,
        ));
      }
      return (launched: true, transportFailed: res.transportFailed);
    }

    final allDone = Future.wait([
      for (var i = 0; i < endpoints.length; i++) worker(i),
    ]).then((results) {
      if (!winner.isCompleted) {
        final ran = results.where((r) => r.launched).toList();
        if (ran.isNotEmpty && ran.every((r) => r.transportFailed)) {
          onAllTransportFailed?.call();
        }
        winner.complete(null);
      }
    });
    unawaited(allDone);
    try {
      return await winner.future;
    } finally {
      for (final t in timers) {
        t.cancel();
      }
    }
  }

  static Future<
    ({
      Uint8List? bytes,
      List<String>? ageValues,
      List<String>? cacheControlValues,
      bool transportFailed,
    })
  >
  _postSingleEndpoint(
    String endpoint,
    Uint8List wire, {
    required int? localHttpProxyPort,
    required bool allowAuthRetry,
    Duration timeout = _timeout,
  }) async {
    final wireOverride = debugWireTransport;
    if (wireOverride != null) {
      final r = await wireOverride(endpoint, wire);
      return (
        bytes: r.bytes,
        ageValues: null,
        cacheControlValues: null,
        transportFailed: r.transportFailed,
      );
    }
    final sw = Stopwatch()..start();
    Duration remainingTimeout() {
      final left = timeout - sw.elapsed;
      return left > Duration.zero ? left : Duration.zero;
    }

    final client = HttpClient()..connectionTimeout = timeout;
    if (Platform.isWindows) {
      client.badCertificateCallback = (cert, host, _) =>
          windowsTrustsCertificate(cert.der, host);
    }
    if (localHttpProxyPort != null) {
      configureHttpClientForLocalVpnProxy(client, () => localHttpProxyPort);
    } else {
      client.findProxy = (_) => 'DIRECT';
    }
    try {
      final req = await client
          .postUrl(Uri.parse(endpoint))
          .timeout(remainingTimeout());
      req.headers
        ..set(HttpHeaders.contentTypeHeader, 'application/dns-message')
        ..set(HttpHeaders.acceptHeader, 'application/dns-message');
      req.contentLength = wire.length;
      req.add(wire);
      final resp = await req.close().timeout(remainingTimeout());
      final mime = resp.headers.contentType?.mimeType.toLowerCase() ?? '';
      if (resp.statusCode != 200 || mime != 'application/dns-message') {
        await resp.drain<void>().timeout(remainingTimeout()).catchError((_) {});
        return (
          bytes: null,
          ageValues: null,
          cacheControlValues: null,
          transportFailed: false,
        );
      }
      final ageValues = resp.headers[HttpHeaders.ageHeader];
      final cacheControlValues = resp.headers[HttpHeaders.cacheControlHeader];
      // Stream.timeout сбрасывает таймер на каждом чанке, ждём всё тело в остатке бюджета
      Future<Uint8List?> readBody() async {
        final builder = BytesBuilder(copy: false);
        await for (final chunk in resp) {
          if (builder.length + chunk.length > 65535) return null;
          builder.add(chunk);
        }
        return builder.takeBytes();
      }

      return (
        bytes: await readBody().timeout(remainingTimeout()),
        ageValues: ageValues == null ? null : List<String>.of(ageValues),
        cacheControlValues: cacheControlValues == null
            ? null
            : List<String>.of(cacheControlValues),
        transportFailed: false,
      );
    } catch (e) {
      if (allowAuthRetry &&
          localHttpProxyPort != null &&
          isLocalProxyAuthRefusal(e) &&
          localProxyCredentialsSync != null) {
        client.close(force: true);
        try {
          await localProxyCredentialsSync!().timeout(remainingTimeout());
          if (remainingTimeout() == Duration.zero) {
            throw TimeoutException('DoH authentication timed out', timeout);
          }
        } catch (_) {
          return (
            bytes: null,
            ageValues: null,
            cacheControlValues: null,
            transportFailed: true,
          );
        }
        return _postSingleEndpoint(
          endpoint,
          wire,
          localHttpProxyPort: localHttpProxyPort,
          allowAuthRetry: false,
          timeout: remainingTimeout(),
        );
      }
      return (
        bytes: null,
        ageValues: null,
        cacheControlValues: null,
        transportFailed: true,
      );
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
  }) async =>
      (await _postWireToFirstReachable(
        wire,
        endpoints: endpoints,
        localHttpProxyPort: localHttpProxyPort,
        onAllTransportFailed: onAllTransportFailed,
      ))?.bytes;

  @visibleForTesting
  static Uint8List? encodeAQuery(String host) => encodeQuery(host, qtype: 1);

  @visibleForTesting
  static Uint8List? encodeQuery(String host, {required int qtype}) {
    final clean = _trimTrailingDots(host);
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
  static String? decodeAResponse(Uint8List b) => decodeAResponseWithTtl(b)?.ip;

  @visibleForTesting
  static ({String ip, int ttlSeconds})? decodeAResponseWithTtl(Uint8List b) {
    for (final rec in _decodeAnswerRecords(b)) {
      if (rec.addr.type == InternetAddressType.IPv4 &&
          ConfigGeneratorV2.isUsableResolvedServerIpv4(rec.addr.address)) {
        return (ip: rec.addr.address, ttlSeconds: rec.ttlSeconds);
      }
    }
    return null;
  }

  @visibleForTesting
  static ({String ip, int ttlSeconds})? decodeUsableResponseWithTtl(
    Uint8List b,
  ) {
    for (final rec in _decodeAnswerRecords(b)) {
      if (ConfigGeneratorV2.isUsableResolvedServerIp(rec.addr.address)) {
        return (ip: rec.addr.address, ttlSeconds: rec.ttlSeconds);
      }
    }
    return null;
  }

  @visibleForTesting
  static List<InternetAddress> decodeAddresses(Uint8List b) => [
    for (final rec in _decodeAnswerRecords(b)) rec.addr,
  ];

  // RFC 1035 § 3.2.1 и RFC 2181 § 5.2, § 8: знаковый бит в TTL трактуется как 0,
  // а время жизни записей в RRset и цепочке CNAME зажимается общим минимумом
  static List<({InternetAddress addr, int ttlSeconds})> _decodeAnswerRecords(
    Uint8List b,
  ) {
    if (!_isUsableDnsResponse(b)) return const [];
    final qdCount = (b[4] << 8) | b[5];
    final anCount = (b[6] << 8) | b[7];
    final allowedOwners = <String>{};
    var offset = 12;
    for (var i = 0; i < qdCount; i++) {
      final qname = _readName(b, offset);
      if (qname == null || qname.nextOffset + 4 > b.length) return const [];
      if (qname.name.isNotEmpty) allowedOwners.add(qname.name);
      offset = qname.nextOffset + 4;
    }
    if (allowedOwners.isEmpty) return const [];

    final parsedAnswers =
        <
          ({
            String owner,
            int type,
            int ttlSeconds,
            InternetAddress? addr,
            String? cnameTarget,
          })
        >[];

    for (var i = 0; i < anCount; i++) {
      final ownerRes = _readName(b, offset);
      if (ownerRes == null || ownerRes.nextOffset + 10 > b.length) {
        return const [];
      }
      offset = ownerRes.nextOffset;
      final type = (b[offset] << 8) | b[offset + 1];
      final cls = (b[offset + 2] << 8) | b[offset + 3];
      final rawTtl = (b[offset + 4] & 0x80) != 0
          ? 0
          : ((b[offset + 4] << 24) |
                (b[offset + 5] << 16) |
                (b[offset + 6] << 8) |
                b[offset + 7]);
      final rdLen = (b[offset + 8] << 8) | b[offset + 9];
      offset += 10;
      if (offset + rdLen > b.length) return const [];
      if (cls == 1 && type == 5) {
        final target = _readName(b, offset);
        if (target != null && target.nextOffset == offset + rdLen) {
          parsedAnswers.add((
            owner: ownerRes.name,
            type: 5,
            ttlSeconds: rawTtl,
            addr: null,
            cnameTarget: target.name,
          ));
        }
      } else if (type == 1 && cls == 1 && rdLen == 4) {
        final raw = Uint8List.sublistView(b, offset, offset + 4);
        parsedAnswers.add((
          owner: ownerRes.name,
          type: 1,
          ttlSeconds: rawTtl,
          addr: InternetAddress.fromRawAddress(raw),
          cnameTarget: null,
        ));
      } else if (type == 28 && cls == 1 && rdLen == 16) {
        final raw = Uint8List.sublistView(b, offset, offset + 16);
        parsedAnswers.add((
          owner: ownerRes.name,
          type: 28,
          ttlSeconds: rawTtl,
          addr: InternetAddress.fromRawAddress(raw),
          cnameTarget: null,
        ));
      }
      offset += rdLen;
    }

    if (allowedOwners.isNotEmpty) {
      var progressed = true;
      while (progressed) {
        progressed = false;
        for (final ans in parsedAnswers) {
          if (ans.type == 5 &&
              ans.cnameTarget != null &&
              ans.cnameTarget!.isNotEmpty &&
              allowedOwners.contains(ans.owner) &&
              allowedOwners.add(ans.cnameTarget!)) {
            progressed = true;
          }
        }
      }
    }

    int? minCnameTtl;
    int? minATtl;
    int? minAAAATtl;
    final matched = <({InternetAddress addr, int type, int ttlSeconds})>[];
    for (final ans in parsedAnswers) {
      if (!allowedOwners.contains(ans.owner)) {
        continue;
      }
      if (ans.type == 5) {
        minCnameTtl = minCnameTtl == null || ans.ttlSeconds < minCnameTtl
            ? ans.ttlSeconds
            : minCnameTtl;
      } else if (ans.type == 1 && ans.addr != null) {
        minATtl = minATtl == null || ans.ttlSeconds < minATtl
            ? ans.ttlSeconds
            : minATtl;
        matched.add((addr: ans.addr!, type: 1, ttlSeconds: ans.ttlSeconds));
      } else if (ans.type == 28 && ans.addr != null) {
        minAAAATtl = minAAAATtl == null || ans.ttlSeconds < minAAAATtl
            ? ans.ttlSeconds
            : minAAAATtl;
        matched.add((addr: ans.addr!, type: 28, ttlSeconds: ans.ttlSeconds));
      }
    }

    return [
      for (final m in matched)
        (
          addr: m.addr,
          ttlSeconds: _minTtl(
            m.type == 1
                ? (minATtl ?? m.ttlSeconds)
                : (minAAAATtl ?? m.ttlSeconds),
            minCnameTtl,
          ),
        ),
    ];
  }

  static int _minTtl(int rrsetTtl, int? cnameTtl) =>
      cnameTtl != null && cnameTtl < rrsetTtl ? cnameTtl : rrsetTtl;

  static ({String name, int nextOffset})? _readName(Uint8List b, int start) {
    final labels = <String>[];
    var o = start;
    var jumpLimit = start;
    var jumps = 0;
    var wireLen = 1;
    var nextAfterHeader = -1;
    for (var hops = 0; hops < 128; hops++) {
      if (o >= b.length) return null;
      final len = b[o];
      if (len == 0) {
        if (nextAfterHeader < 0) nextAfterHeader = o + 1;
        return (
          name: labels.join('.').toLowerCase(),
          nextOffset: nextAfterHeader,
        );
      }
      if ((len & 0xc0) == 0xc0) {
        if (o + 2 > b.length) return null;
        final ptr = ((len & 0x3f) << 8) | b[o + 1];
        if (ptr < 12 || ptr >= jumpLimit || ++jumps > 16) return null;
        if (nextAfterHeader < 0) nextAfterHeader = o + 2;
        jumpLimit = ptr;
        o = ptr;
        continue;
      }
      if ((len & 0xc0) != 0 || o + 1 + len > b.length) return null;
      wireLen += 1 + len;
      if (wireLen > 255) return null;
      labels.add(String.fromCharCodes(b, o + 1, o + 1 + len));
      o += 1 + len;
    }
    return null;
  }
}

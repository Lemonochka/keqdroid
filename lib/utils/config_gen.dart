import 'dart:convert';
import 'dart:io' show InternetAddress, Platform;

import '../models/app_settings.dart';
import '../models/traffic_route.dart';
import '../models/tun_settings.dart';
import '../models/xray_core_settings.dart';
import '../tunnel/app_routing_mode.dart';
import '../utils/core_geodata_token.dart';
import '../utils/core_config_guard.dart';
import '../utils/custom_xray_config.dart';
import '../utils/deprecated_xray_fields.dart';
import '../utils/desktop_tun.dart';
import '../utils/exit_ip_probe.dart';
import '../utils/fake_ip.dart';
import '../utils/geo_asset_index.dart';
import '../utils/hysteria_uri.dart';
import '../utils/idn_punycode.dart';
import '../utils/owner_guard.dart';
import '../utils/proxy_chain.dart';
import '../utils/proxy_link.dart';
import '../utils/app_routes.dart';
import '../utils/route_servers.dart';
import '../utils/routing_entry.dart';
import '../utils/rule_lists.dart';
import '../utils/socks5_credentials.dart';
import '../utils/socks_uri.dart';
import '../utils/tls_fingerprint.dart';

// причуды xray 26: пустой fingerprint ядро читает как chrome, allowInsecure не пишем вовсе,
// echConfigList строкой, у hysteria2 network hysteria, а не quic
class ConfigGeneratorV2 {
  static String generateConfig(
    String input,
    AppSettings settings, {
    String? resolvedServerIp,
    bool localInboundsNoAuth = false,
    bool nativeTunInbound = false,
    bool nativeTunIpv6 = false,
    DesktopTunOptions? desktopTun,
    bool? macos,
    GeoAssetIndex? geoIndex,
    List<RouteServerOutbound> routeServers = const [],
    List<RouteAppRules> appRoutes = const [],
    OwnerGuard ownerGuard = OwnerGuard.off,
    bool resolveTargets = false,
    List<int>? releaseKey,
    String? pinnedExitTag,
  }) {
    final tunPassesIpv6 =
        (nativeTunInbound && desktopTun == null && nativeTunIpv6) ||
        (desktopTun != null && desktopTun.captureIpv6 && desktopTun.passIpv6);
    final tunClosesIpv6 =
        (nativeTunInbound && desktopTun == null && !nativeTunIpv6) ||
        (desktopTun != null &&
            !tunPassesIpv6 &&
            (desktopTun.captureIpv6 ||
                settings.tun.ipv6 == TunSettings.ipv6Close));
    final config = _buildXrayConfig(
      input,
      settings,
      resolvedServerIp: resolvedServerIp,
      localInboundsNoAuth: localInboundsNoAuth,
      nativeTunInbound: nativeTunInbound,
      tunPassesIpv6: tunPassesIpv6,
      desktopTun: desktopTun,
      macos: macos,
      geoIndex: geoIndex,
      routeServers: routeServers,
      appRoutes: appRoutes,
      ownerGuard: ownerGuard,
      pinnedExitTag: pinnedExitTag,
    );
    if (nativeTunInbound && desktopTun == null && nativeTunIpv6) {
      _markNativeTunIpv6(config);
    }
    if (resolveTargets) {
      _resolveTargetsAtExits(
        config,
        ipv6: desktopTun?.passIpv6 == true || nativeTunIpv6,
        strictIpv4: tunClosesIpv6,
      );
    }
    CoreGeodataToken.attachToXrayConfig(
      config,
      settings,
      appRoutes: appRoutes,
      releaseKey: releaseKey,
    );
    return const JsonEncoder.withIndent('  ').convert(config);
  }

  static String? extractMacosAppBundleRoot(String raw) {
    final trimmed = raw.trim();
    if (!trimmed.contains('/') || trimmed.contains(r'\')) return null;
    final segments = trimmed.split('/');
    final out = <String>[];
    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      if (seg.isEmpty) {
        if (i == 0) out.add('');
        continue;
      }
      out.add(seg);
      if (seg.length > 4 && seg.toLowerCase().endsWith('.app')) {
        return out.join('/');
      }
    }
    return null;
  }

  static List<String> expandProcessEntries(
    Iterable<String> entries, {
    bool macos = false,
  }) {
    final out = <String>[];
    void addUnique(String value) {
      if (value.isNotEmpty && !out.contains(value)) out.add(value);
    }

    for (final raw in entries) {
      final entry = raw.trim();
      if (entry.isEmpty) continue;
      final appRoot = extractMacosAppBundleRoot(entry);
      if (appRoot != null) {
        addUnique('$appRoot/');
        if (appRoot.toLowerCase().endsWith('/safari.app')) {
          addUnique('com.apple.WebKit.Networking');
        }
        continue;
      }
      addUnique(entry);
      if (macos &&
          !entry.contains('/') &&
          !entry.contains(r'\') &&
          !entry.toLowerCase().endsWith('.exe')) {
        final lower = entry.toLowerCase();
        if (lower == 'safari') {
          addUnique('com.apple.WebKit.Networking');
        } else if (lower != 'com.apple.webkit.networking') {
          addUnique('$entry Helper');
          addUnique('$entry Helper (Renderer)');
          addUnique('$entry Helper (GPU)');
          addUnique('$entry Helper (Plugin)');
          addUnique('$entry Helper (Network)');
        }
      }
    }
    return out;
  }

  // узел не обслуживает имена (NamesFallback): адрес ищет само ядро своим DNS, а не нашедши, шлёт имя как раньше.
  // звенья под dialerProxy не трогаем, им адрес следующего узла резолвит предыдущее
  static void _resolveTargetsAtExits(
    Map<String, dynamic> config, {
    required bool ipv6,
    bool strictIpv4 = false,
  }) {
    final outbounds = config['outbounds'];
    if (outbounds is! List) return;
    final hops = <String>{
      for (final o in outbounds)
        if (o is Map) ...[
          ?((o['streamSettings'] as Map?)?['sockopt'] as Map?)?['dialerProxy']
              ?.toString(),
          ?(o['proxySettings'] as Map?)?['tag']?.toString(),
        ],
    };
    for (final o in outbounds) {
      if (o is! Map) continue;
      final tag = o['tag']?.toString() ?? '';
      final protocol = o['protocol']?.toString().toLowerCase() ?? '';
      if (_localProtocols.contains(protocol) ||
          hops.contains(tag) ||
          tag.startsWith('keq-')) {
        continue;
      }
      final own = o['targetStrategy'];
      if (own is String && own.isNotEmpty) continue;
      o['targetStrategy'] = ipv6
          ? 'UseIP'
          : (strictIpv4 ? 'ForceIPv4' : 'UseIPv4');
    }
  }

  static const _localProtocols = {'freedom', 'blackhole', 'dns', 'loopback'};

  static String generatePingConfig(
    String input,
    AppSettings settings, {
    required int socksPort,
    String? resolvedServerIp,
    bool httpInbound = false,
    String? outboundInterface,
    String? customOutboundTag,
  }) {
    final config = _buildXrayConfig(
      input,
      settings,
      resolvedServerIp: resolvedServerIp,
      pingSocksPort: socksPort,
      pingHttpInbound: httpInbound,
      customPingExitTag: customOutboundTag,
    );
    if (outboundInterface != null) {
      _bindToInterface(config, outboundInterface);
    }
    return jsonEncode(config);
  }

  // копии, а не правка на месте: свой direct готового JSON собран как Map<String, String>
  static void _bindToInterface(Map<String, dynamic> config, String name) {
    final outbounds = config['outbounds'];
    if (outbounds is! List) return;
    config['outbounds'] = [
      for (final outbound in outbounds) _boundOutbound(outbound, name),
    ];
  }

  // сокет наружу открывает аутбаунд без dialerProxy и proxySettings, остальные едут через него
  static Object? _boundOutbound(Object? outbound, String name) {
    if (outbound is! Map) return outbound;
    final protocol = outbound['protocol'];
    if (protocol == 'blackhole' ||
        protocol == 'loopback' ||
        protocol == 'dns') {
      return outbound;
    }
    if (outbound['proxySettings'] != null) return outbound;
    final stream = Map<String, dynamic>.from(
      outbound['streamSettings'] as Map? ?? const <String, dynamic>{},
    );
    final sockopt = Map<String, dynamic>.from(
      stream['sockopt'] as Map? ?? const <String, dynamic>{},
    );
    if ((sockopt['dialerProxy']?.toString() ?? '').isNotEmpty) return outbound;
    sockopt.putIfAbsent('interface', () => name);
    // без своего TUN ядро спросило бы резолвер Windows, а тот в TUN ходит только в DNS туннеля:
    // с Fake IP домен сервера получал 198.18.x.x, и замер мимо туннеля уходил в никуда
    final strategy = sockopt['domainStrategy']?.toString().trim() ?? '';
    if (strategy.isEmpty || strategy.toLowerCase() == 'asis') {
      sockopt['domainStrategy'] = 'UseIPv4';
    }
    return <String, dynamic>{
      ...Map<String, dynamic>.from(outbound),
      'streamSettings': {...stream, 'sockopt': sockopt},
    };
  }

  // тот же DoH, что в боевом конфиге: UDP-53 к 8.8.8.8 у части провайдеров подменяют, и пинг краснел бы на живом;
  // localhost закрыт от общего перебора, иначе при Fake IP мёртвый домен получал бы 198.18.x.x из системного DNS
  static Map<String, dynamic> _pingDns({
    List<String> bootstrapDomains = const [],
    Map<String, String> hosts = const {},
  }) {
    final domains = bootstrapDomains.toSet().toList();
    return {
      if (hosts.isNotEmpty) 'hosts': hosts,
      'servers': [
        if (domains.isNotEmpty) ...[
          {
            'address': 'https+local://1.1.1.1/dns-query',
            'domains': domains,
            'skipFallback': true,
            'timeoutMs': 1200,
          },
          {
            'address': 'https+local://8.8.8.8/dns-query',
            'domains': domains,
            'skipFallback': true,
            'timeoutMs': 1200,
          },
          {
            'address': 'localhost',
            'domains': domains,
            'skipFallback': true,
            'finalQuery': true,
            'tag': 'bootstrap-local',
            'unexpectedIPs': const [
              '198.18.0.0/15',
              '2001:2::/48',
              'fc00::/18',
            ],
          },
        ],
        'https+local://1.1.1.1/dns-query',
        'https+local://8.8.8.8/dns-query',
        {
          'address': 'localhost',
          'domains': const [
            'domain:local',
            'domain:lan',
            'domain:home.arpa',
            r'regexp:^[^.]+$',
          ],
          'skipFallback': true,
          'finalQuery': true,
        },
      ],
      'queryStrategy': 'UseIPv4',
    };
  }

  static bool isUsableResolvedServerIp(String? raw) =>
      usableResolvedServerIp(raw);

  static bool isUsableResolvedServerIpv4(String? raw) =>
      usableResolvedServerIpv4(raw);

  static const int ephemeralPingPort = 28150;

  // IPv6 тоже: regex только под IPv4 делал direct-правило для сервера доменным, и трафик к нему мог закольцеваться
  static bool _isIpLiteral(String value) =>
      InternetAddress.tryParse(ProxyLink.unbracketHost(value.trim())) != null;

  // держать в паре с KeqdisVpnService.TUN_DNS_ADDRESS. слушать на нём некому, запрос обязан попасть в перехват
  static const String _androidTunDns = '172.19.0.2';

  // настоящее значение ставит нативная часть через setMtu, числа обязаны совпасть
  static const int _defaultTunMtu = 1400;

  // имя обязательно: пустое ядро ищет само через net.Interfaces(), а netlink на Android
  // для приложения закрыт (netlinkrib: permission denied), и падает весь конфиг
  static const String _tunInterfaceName = 'keqtun0';

  static bool _lanAuthEnabled(AppSettings settings) =>
      settings.lanUsername.trim().isNotEmpty && settings.lanPassword.isNotEmpty;

  static List<String>? _splitAlpn(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final list = raw
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    return list.isEmpty ? null : list;
  }

  // ws и httpupgrade поднимаются апгрейдом по HTTP/1.1, и если сервер выберет h2, апгрейда не будет;
  // одиночный alpn=h2 не трогаем, его могли поставить осознанно
  static List<String> _alpnForNetwork(String network, List<String> alpn) =>
      (network == 'ws' || network == 'httpupgrade') &&
          alpn.length == 2 &&
          alpn[0] == 'h2' &&
          alpn[1] == 'http/1.1'
      ? const ['http/1.1']
      : alpn;

  // allowInsecure не пишем никогда: ядро поле снесло, и один сервер с insecure=1 ронял всю подписку.
  // pcs и vcn читаем: сертификат сверяется с настоящим именем, а в ClientHello уходит маскировочное
  static Map<String, dynamic> _tlsClientSettings({
    required String serverName,
    required String network,
    String fingerprint = '',
    String? alpnQuery,
    String? echConfigList,
    String? pinnedPeerCertSha256,
    String? verifyPeerCertByName,
  }) {
    final tls = <String, dynamic>{'serverName': serverName};
    final fp = fingerprint.trim();
    if (fp.isNotEmpty) {
      tls['fingerprint'] = fp;
    } else if (network != 'hysteria') {
      tls['fingerprint'] = defaultTlsFingerprint;
    }
    final alpn = _splitAlpn(alpnQuery);
    if (alpn != null) tls['alpn'] = _alpnForNetwork(network, alpn);
    final ech = _normalizeEchValue(echConfigList ?? '');
    if (ech.isNotEmpty) tls['echConfigList'] = ech;
    final pin = ProxyLink.normalizeCertSha256PinsCsv(
      pinnedPeerCertSha256 ?? '',
    );
    if (pin.isNotEmpty) tls['pinnedPeerCertSha256'] = pin;
    final verifyName = verifyPeerCertByName?.trim() ?? '';
    if (verifyName.isNotEmpty) tls['verifyPeerCertByName'] = verifyName;
    return tls;
  }

  static String _normalizeRealityBase64(String raw) => raw
      .trim()
      .replaceAll('+', '-')
      .replaceAll('/', '_')
      .replaceFirst(RegExp(r'=+$'), '');

  static String _normalizeEchValue(String raw) {
    final value = raw.trim();
    if (value.isEmpty ||
        value.contains('://') ||
        value.startsWith('-----BEGIN')) {
      return value;
    }
    final std = value
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll('-', '+')
        .replaceAll('_', '/');
    try {
      return base64.normalize(std);
    } on FormatException {
      return value;
    }
  }

  // + не трогаем: запрос по RFC 3986, а не по правилам формы
  static String _rawQueryParam(Uri uri, String key, String def) {
    for (final pair in uri.query.split('&')) {
      final eq = pair.indexOf('=');
      if (eq < 0) continue;
      try {
        if (Uri.decodeComponent(pair.substring(0, eq)) != key) continue;
        final value = Uri.decodeComponent(pair.substring(eq + 1));
        if (value.isNotEmpty) return value;
      } on Object {
        continue;
      }
    }
    return def;
  }

  static String? _queryParamFirst(Uri uri, String key) {
    if (uri.query.isEmpty) return null;
    try {
      final vals = uri.queryParametersAll[key];
      return (vals == null || vals.isEmpty) ? null : vals.first;
    } on Object {
      for (final pair in uri.query.split('&')) {
        if (pair.isEmpty) continue;
        final eq = pair.indexOf('=');
        try {
          final k = Uri.decodeQueryComponent(
            eq < 0 ? pair : pair.substring(0, eq),
          );
          if (k != key) continue;
          return eq < 0 ? '' : Uri.decodeQueryComponent(pair.substring(eq + 1));
        } on Object {
          continue;
        }
      }
      return null;
    }
  }

  static String _decodeBase64UrlCompat(String input) {
    var normalized = input.trim().replaceAll('-', '+').replaceAll('_', '/');
    while (normalized.length % 4 != 0) {
      normalized += '=';
    }
    return utf8.decode(base64.decode(normalized));
  }

  // у vmess два формата, base64 от json и AEAD (#716); различаем как mihomo: что не base64, то ссылка
  static Map<String, dynamic>? _parseVmessPayload(String input) {
    final payload = input.substring('vmess://'.length).trim();
    if (payload.isEmpty) {
      throw ArgumentError('VMess payload is empty');
    }
    try {
      final parsed = jsonDecode(_decodeBase64UrlCompat(payload));
      if (parsed is Map<String, dynamic>) return parsed;
    } catch (_) {}
    // @ в base64 не бывает, у AEAD перед адресом UUID
    if (payload.contains('@')) return null;
    throw ArgumentError('Invalid VMess payload format');
  }

  static Map<String, dynamic> _buildXrayConfig(
    String input,
    AppSettings settings, {
    String? resolvedServerIp,
    int? pingSocksPort,
    bool pingHttpInbound = false,
    String? customPingExitTag,
    bool localInboundsNoAuth = false,
    bool nativeTunInbound = false,
    bool tunPassesIpv6 = false,
    DesktopTunOptions? desktopTun,
    bool? macos,
    GeoAssetIndex? geoIndex,
    List<RouteServerOutbound> routeServers = const [],
    List<RouteAppRules> appRoutes = const [],
    OwnerGuard ownerGuard = OwnerGuard.off,
    String? pinnedExitTag,
  }) {
    final trimmed = input.trim();
    final pc = pingSocksPort == null ? desktopTun : null;
    final isMacos =
        macos ??
        (pc != null ? pc.macos : (Platform.isMacOS && !nativeTunInbound));
    final tunInbound = nativeTunInbound || pc != null;
    final passesIpv6 = pingSocksPort == null && tunPassesIpv6;
    final closesIpv6 =
        pingSocksPort == null &&
        tunInbound &&
        !passesIpv6 &&
        (pc == null ||
            pc.captureIpv6 ||
            settings.tun.ipv6 == TunSettings.ipv6Close);
    final guard = pingSocksPort == null && nativeTunInbound && pc == null
        ? ownerGuard
        : OwnerGuard.off;

    final chain = ProxyChainConfig.tryParse(trimmed);
    final parsedCustom = chain == null
        ? CustomXrayConfig.tryParse(trimmed)
        : null;
    final rawPinned = pinnedExitTag?.trim() ?? '';
    final activePinned =
        pingSocksPort == null &&
            rawPinned.isNotEmpty &&
            parsedCustom != null &&
            parsedCustom.proxyOutboundTags.contains(rawPinned)
        ? rawPinned
        : null;
    final baseCustom = pingSocksPort == null && settings.ignoreProviderRules
        ? parsedCustom?.withoutProviderRules()
        : parsedCustom;
    final custom = activePinned != null
        ? baseCustom?.withPinnedExit(activePinned, addCatchAll: false)
        : baseCustom;
    final Map<String, dynamic> config;
    if (chain != null) {
      config = _buildChainConfig(
        chain,
        settings,
        resolvedServerIp: resolvedServerIp,
        pingSocksPort: pingSocksPort,
        pingHttpInbound: pingHttpInbound,
        localInboundsNoAuth: localInboundsNoAuth,
        nativeTunInbound: tunInbound,
        tunPassesIpv6: passesIpv6,
        tunClosesIpv6: closesIpv6,
        desktopTun: pc,
        macos: isMacos,
        routeServers: routeServers,
        appRoutes: appRoutes,
        ownerGuard: guard,
      );
    } else if (custom != null) {
      config = _buildCustomConfig(
        custom,
        settings,
        providerExit: activePinned != null
            ? {'outboundTag': activePinned}
            : (pingSocksPort == null && settings.ignoreProviderRules
                  ? parsedCustom?.providerExit
                  : null),
        pingExitTag:
            customPingExitTag ??
            parsedCustom
                ?.pingExitTags(maxCandidates: settings.pingBalancerDepth)
                .firstOrNull,
        allServerAddresses:
            parsedCustom?.allServerAddresses ?? custom.allServerAddresses,
        authorPingDnsServers: settings.ignoreProviderDns
            ? const []
            : (parsedCustom?.authorPingDnsServers ?? const []),
        resolvedServerIp: resolvedServerIp,
        pingSocksPort: pingSocksPort,
        pingHttpInbound: pingHttpInbound,
        localInboundsNoAuth: localInboundsNoAuth,
        nativeTunInbound: tunInbound,
        tunPassesIpv6: passesIpv6,
        tunClosesIpv6: closesIpv6,
        desktopTun: pc,
        macos: isMacos,
        geoIndex: geoIndex,
        routeServers: routeServers,
        appRoutes: appRoutes,
        ownerGuard: guard,
      );
    } else {
      final link = _buildLinkOutbound(trimmed, settings);
      _applyMux(link.outbound, settings.xrayCore);

      config = _wrapConfig(
        [link.outbound],
        settings,
        isUsableResolvedServerIp(resolvedServerIp)
            ? resolvedServerIp!.trim()
            : link.address,
        link.port,
        originalServerAddress: link.address,
        pingSocksPort: pingSocksPort,
        pingHttpInbound: pingHttpInbound,
        localInboundsNoAuth: localInboundsNoAuth,
        nativeTunInbound: tunInbound,
        tunPassesIpv6: passesIpv6,
        tunClosesIpv6: closesIpv6,
        desktopTun: pc,
        macos: isMacos,
        routeServers: routeServers,
        appRoutes: appRoutes,
        ownerGuard: guard,
      );
    }
    if (pc != null) _applyDesktopTunPolicy(config, pc);
    return config;
  }

  static ({Map<String, dynamic> outbound, String address, int port})
  _buildLinkOutbound(String rawTrimmed, AppSettings settings) {
    final trimmed = ProxyLink.tryNormalizeShadowsocks(rawTrimmed);
    final bool isVmess = trimmed.toLowerCase().startsWith('vmess://');
    final lowerTrimmed = trimmed.toLowerCase();
    final bool isHysteria =
        lowerTrimmed.startsWith('hysteria://') ||
        lowerTrimmed.startsWith('hysteria2://') ||
        lowerTrimmed.startsWith('hy2://');

    if (SocksLink.isSocks(trimmed)) {
      final socks = SocksLink.tryParse(trimmed);
      if (socks == null) throw ArgumentError('Invalid SOCKS link');
      final outbound = <String, dynamic>{
        'tag': 'proxy',
        'protocol': 'socks',
        'settings': {
          'address': socks.host,
          'port': socks.port,
          if (socks.username.isNotEmpty) 'user': socks.username,
          if (socks.username.isNotEmpty) 'pass': socks.password,
        },
        'streamSettings': <String, dynamic>{'network': 'tcp'},
      };
      _applyXrayStreamExtras(outbound, settings.xrayCore);
      _applyServerDomainStrategy(outbound, socks.host, settings.xrayCore);
      return (outbound: outbound, address: socks.host, port: socks.port);
    }

    Uri uri;
    Map<String, dynamic>? vmessConfig;

    try {
      if (isVmess) {
        vmessConfig = _parseVmessPayload(trimmed);
        uri = vmessConfig != null
            ? Uri.parse('vmess://proxy')
            : Uri.parse(trimmed);
      } else if (isHysteria) {
        // Uri.parse не берёт порт вида host:20000-20050
        uri = Uri.parse(HysteriaLinkParams.splitPorts(trimmed).$1);
      } else {
        uri = Uri.parse(trimmed);
      }
    } catch (e) {
      // без самого конфига: в нём UUID и пароль, а ошибки уходят в журнал
      final scheme = RegExp(
        r'^([a-zA-Z][a-zA-Z0-9+.-]*):',
      ).firstMatch(trimmed)?.group(1);
      throw ArgumentError(
        'Invalid URI format in server config'
        '${scheme != null ? ' (scheme: $scheme)' : ''}',
      );
    }

    final scheme = isVmess ? 'vmess' : uri.scheme.toLowerCase();
    final address = vmessConfig != null
        ? ProxyLink.unbracketHost(vmessConfig['add']?.toString().trim() ?? '')
        : uri.host;
    final port = vmessConfig != null
        ? int.tryParse(vmessConfig['port']?.toString() ?? '') ?? 0
        : isHysteria
        ? HysteriaLinkParams.port(trimmed)
        : uri.port;

    String getParam(String key, [String def = '']) {
      if (vmessConfig != null) {
        if (key == 'type' && vmessConfig.containsKey('net')) {
          final value = vmessConfig['net']?.toString().trim() ?? '';
          return value.isEmpty ? def : value;
        }
        final value = vmessConfig[key]?.toString().trim() ?? '';
        return value.isEmpty ? def : value;
      }
      // base64 в запросе: queryParameters превращает + в пробел, а панели + не кодируют. fm и extra тоже json с base64
      if (key == 'ech' ||
          key == 'pcs' ||
          key == 'fm' ||
          key == 'pinSHA256' ||
          key == 'pbk' ||
          key == 'pqv' ||
          key == 'extra' ||
          key == 'password' ||
          key == 'auth' ||
          key == 'obfs-password' ||
          key == 'obfs_password' ||
          key == 'obfspassword' ||
          key == 'seed') {
        final raw = _rawQueryParam(uri, key, '');
        return raw.isNotEmpty ? raw : def;
      }
      final val = _queryParamFirst(uri, key);
      if (val == null || val.isEmpty) return def;
      return val;
    }

    final networkType = getParam(
      'type',
      isHysteria ? 'hysteria' : 'tcp',
    ).trim().toLowerCase();

    final Map<String, dynamic> outbound;
    Map<String, dynamic> streamSettings = {'network': networkType};

    if (scheme == 'vless') {
      outbound = _buildVlessOutbound(
        uri,
        getParam,
        address,
        port,
        streamSettings,
      );
    } else if (scheme == 'trojan') {
      outbound = _buildTrojanOutbound(
        uri,
        getParam,
        vmessConfig,
        address,
        port,
        streamSettings,
      );
    } else if (scheme == 'ss') {
      outbound = _buildShadowsocksOutbound(uri, getParam, address, port);
    } else if (scheme == 'vmess') {
      outbound = _buildVmessOutbound(
        uri,
        vmessConfig,
        getParam,
        address,
        port,
        streamSettings,
      );
    } else if (isHysteria) {
      outbound = _buildHysteriaOutbound(
        uri,
        trimmed,
        getParam,
        address,
        port,
        streamSettings,
      );
    } else {
      throw ArgumentError('Unsupported protocol: $scheme');
    }

    _applyXrayStreamExtras(outbound, settings.xrayCore);
    _applyServerDomainStrategy(outbound, address, settings.xrayCore);

    return (outbound: outbound, address: address, port: port);
  }

  // оба числа больше нуля, иначе ядро молча возвращается к перебору по очереди (dialer.go)
  static Map<String, dynamic>? _happyEyeballs(XrayCoreSettings core) =>
      core.concurrentDial
      ? const <String, dynamic>{'tryDelayMs': 250, 'maxConcurrentTry': 4}
      : null;

  static void _applyHappyEyeballs(
    Map<String, dynamic> outbound,
    XrayCoreSettings core,
  ) {
    final happy = _happyEyeballs(core);
    if (happy == null) return;
    final stream = Map<String, dynamic>.from(
      (outbound['streamSettings'] as Map<String, dynamic>?) ??
          const <String, dynamic>{},
    );
    final sockopt = Map<String, dynamic>.from(
      (stream['sockopt'] as Map<String, dynamic>?) ?? const <String, dynamic>{},
    );
    sockopt['happyEyeballs'] = happy;
    stream['sockopt'] = sockopt;
    outbound['streamSettings'] = stream;
  }

  static void _applyServerDomainStrategy(
    Map<String, dynamic> outbound,
    String address,
    XrayCoreSettings core,
  ) {
    if (address.isEmpty || _isIpLiteral(address)) return;
    final stream = Map<String, dynamic>.from(
      (outbound['streamSettings'] as Map<String, dynamic>?) ??
          const <String, dynamic>{},
    );
    final sockopt = Map<String, dynamic>.from(
      (stream['sockopt'] as Map<String, dynamic>?) ?? const <String, dynamic>{},
    );
    sockopt['domainStrategy'] = _dialStrategy(core);
    final happy = _happyEyeballs(core);
    if (happy != null) sockopt['happyEyeballs'] = happy;
    stream['sockopt'] = sockopt;
    outbound['streamSettings'] = stream;
  }

  // выходной узел остаётся proxy: на этот тег смотрят все правила роутинга
  static const String _chainHopTagPrefix = 'chain-';

  static Map<String, dynamic> _buildChainConfig(
    ProxyChainConfig chain,
    AppSettings settings, {
    String? resolvedServerIp,
    int? pingSocksPort,
    bool pingHttpInbound = false,
    bool localInboundsNoAuth = false,
    bool nativeTunInbound = false,
    bool tunPassesIpv6 = false,
    bool tunClosesIpv6 = false,
    DesktopTunOptions? desktopTun,
    bool macos = false,
    List<RouteServerOutbound> routeServers = const [],
    List<RouteAppRules> appRoutes = const [],
    OwnerGuard ownerGuard = OwnerGuard.off,
  }) {
    if (chain.hops.isEmpty) {
      throw ArgumentError('Proxy chain has no nodes');
    }

    final built = [
      for (final hop in chain.hops) _buildLinkOutbound(hop.config, settings),
    ];

    final outbounds = <Map<String, dynamic>>[];
    for (var i = 0; i < built.length; i++) {
      final isExit = i == built.length - 1;
      final outbound = built[i].outbound;
      outbound['tag'] = isExit ? 'proxy' : '$_chainHopTagPrefix$i';
      if (i > 0) {
        _applyDialerProxy(outbound, '$_chainHopTagPrefix${i - 1}');
      }
      outbounds.add(outbound);
    }

    // выходной узел первым: в xray первый аутбаунд основной, туда уходит всё без правила
    final exit = outbounds.removeLast();

    // mux только на выходном узле: на звеньях он мультиплексировал бы одно соединение
    _applyMux(exit, settings.xrayCore);

    return _wrapConfig(
      [exit, ...outbounds],
      settings,
      isUsableResolvedServerIp(resolvedServerIp)
          ? resolvedServerIp!.trim()
          : built.first.address,
      built.first.port,
      originalServerAddress: built.first.address,
      // обход туннеля нужен адресам всех узлов, иначе обращение к промежуточному закольцуется через цепочку
      extraServerAddresses: [
        for (var i = 1; i < built.length; i++) built[i].address,
      ],
      pingSocksPort: pingSocksPort,
      pingHttpInbound: pingHttpInbound,
      localInboundsNoAuth: localInboundsNoAuth,
      nativeTunInbound: nativeTunInbound,
      tunPassesIpv6: tunPassesIpv6,
      tunClosesIpv6: tunClosesIpv6,
      desktopTun: pcOrNull(desktopTun, pingSocksPort),
      macos: macos,
      routeServers: routeServers,
      appRoutes: appRoutes,
      ownerGuard: ownerGuard,
    );
  }

  static DesktopTunOptions? pcOrNull(
    DesktopTunOptions? desktopTun,
    int? pingSocksPort,
  ) => pingSocksPort == null ? desktopTun : null;

  static void _applyDialerProxy(Map<String, dynamic> outbound, String tag) {
    final stream = Map<String, dynamic>.from(
      (outbound['streamSettings'] as Map<String, dynamic>?) ??
          const <String, dynamic>{},
    );
    final sockopt = Map<String, dynamic>.from(
      (stream['sockopt'] as Map<String, dynamic>?) ?? const <String, dynamic>{},
    );
    sockopt['dialerProxy'] = tag;
    // адрес узла резолвит предыдущее звено, а гонку адресов за dialerProxy ядро игнорирует
    sockopt.remove('domainStrategy');
    sockopt.remove('happyEyeballs');
    stream['sockopt'] = sockopt;

    // перебор портов только у внешнего узла: за dialerProxy он не проверен, базовый порт рабочий
    final rawMask = stream['finalmask'];
    if (rawMask is Map) {
      final finalmask = Map<String, dynamic>.from(rawMask);
      final udp = finalmask['udp'];
      if (udp is List) {
        final kept = [
          for (final item in udp)
            if (item is! Map || item['type'] != 'udphop') item,
        ];
        if (kept.isEmpty) {
          finalmask.remove('udp');
        } else {
          finalmask['udp'] = kept;
        }
      }
      if (finalmask.isEmpty) {
        stream.remove('finalmask');
      } else {
        stream['finalmask'] = finalmask;
      }
    }

    outbound['streamSettings'] = stream;
  }

  static const String _fragmentTag = 'fragment';

  // только внешний аутбаунд, тот, что открывает сокет наружу: в цепочке у остальных свой dialerProxy,
  // и вторая подмена порвала бы её; пакеты внутренних звеньев DPI и так не разберёт
  static Map<String, dynamic>? _applyFragment(
    List<Map<String, dynamic>> proxyOutbounds,
    XrayCoreSettings core,
  ) {
    final fragment = core.buildFragmentMap();
    if (fragment == null) return null;

    Map<String, dynamic>? fragmentOutbound;
    for (final outbound in proxyOutbounds) {
      final stream = outbound['streamSettings'] as Map<String, dynamic>?;
      final sockopt = stream?['sockopt'] as Map<String, dynamic>?;
      final dialer = sockopt?['dialerProxy']?.toString() ?? '';
      if (dialer.isNotEmpty) continue;
      if (_isDatagramOutbound(outbound)) continue;

      final newStream = Map<String, dynamic>.from(
        stream ?? const <String, dynamic>{},
      );
      final newSockopt = Map<String, dynamic>.from(
        sockopt ?? const <String, dynamic>{},
      );
      newSockopt['dialerProxy'] = _fragmentTag;
      newSockopt.remove('happyEyeballs');
      // domainStrategy тут остаётся: дозвон локальный, просто уходит на аутбаунд ниже
      newStream['sockopt'] = newSockopt;
      outbound['streamSettings'] = newStream;

      if (fragmentOutbound != null) continue;
      fragmentOutbound = <String, dynamic>{
        'protocol': 'freedom',
        'tag': _fragmentTag,
        'settings': {'fragment': fragment},
        // домен сервера через DNS-блок конфига: системного резолвера Go на Android нет (нет /etc/resolv.conf);
        // место sockopt, из настроек freedom ядро поле переносит сюда же
        'streamSettings': {
          'sockopt': {'domainStrategy': _freedomDomainStrategy(core)},
        },
      };
      // наружу звонит этот аутбаунд, поэтому гонка адресов здесь, иначе с фрагментацией её нет
      _applyHappyEyeballs(fragmentOutbound, core);
    }
    return fragmentOutbound;
  }

  // какие серверы попадают сюда, решает routeServerSupported до генерации
  static List<Map<String, dynamic>> _buildRouteServerOutbounds(
    List<RouteServerOutbound> servers,
    AppSettings settings,
  ) {
    final out = <Map<String, dynamic>>[];
    for (final server in servers) {
      final custom = CustomXrayConfig.tryParse(server.config.trim());
      if (custom != null) {
        final outbounds = custom.routeOutbounds(server.tag);
        if (outbounds == null) {
          throw ArgumentError(
            'Route server ${server.tag}: its dialerProxy '
            'points outside the config',
          );
        }
        out.addAll(outbounds);
        continue;
      }
      final outbound = _buildLinkOutbound(
        server.config.trim(),
        settings,
      ).outbound;
      outbound['tag'] = server.tag;
      _applyMux(outbound, settings.xrayCore);
      out.add(outbound);
    }
    return out;
  }

  static ({List<String> domains, List<String> geoip, List<String> ips})
  _routeServerMatch(RouteServerOutbound server) =>
      _entriesMatch(server.entries, server.listDomains);

  static ({List<String> domains, List<String> geoip, List<String> ips})
  _entriesMatch(String entries, List<String> listDomains) {
    final split = splitDomainsAndIps(_parseRuleList(entries));
    final geo = splitGeoipTokens(split.ips);
    return (
      domains: [
        ..._normalizeDomains(split.domains),
        for (final d in listDomains)
          if (d.trim() case final t
              when t.isNotEmpty &&
                  !t.contains('[') &&
                  !t.contains(']') &&
                  !t.contains('/') &&
                  t.replaceAll('*', '').replaceAll('.', '').isNotEmpty)
            'domain:$t',
      ],
      geoip: geo.geoipCodes,
      ips: geo.plainIps
          .where((e) => !e.trim().toLowerCase().startsWith('geoip:'))
          .toList(),
    );
  }

  static List<Map<String, dynamic>> _routeServerRules(
    List<RouteServerOutbound> servers,
    Map<String, dynamic> Function(String tag, Map<String, dynamic> fields) rule,
  ) => [
    for (final server in servers)
      ...() {
        final match = _routeServerMatch(server);
        return [
          if (match.domains.isNotEmpty)
            rule('${server.tag}-domains', {
              'domain': match.domains,
              'outboundTag': server.tag,
            }),
          if (match.geoip.isNotEmpty)
            rule('${server.tag}-geoip', {
              'ip': [for (final c in match.geoip) 'geoip:$c'],
              'outboundTag': server.tag,
            }),
          if (match.ips.isNotEmpty)
            rule('${server.tag}-ips', {
              'ip': match.ips,
              'outboundTag': server.tag,
            }),
        ];
      }(),
  ];

  static List<Map<String, dynamic>> _lanRules(
    List<RouteAppRules> routes,
    String Function(RouteAppRules) target,
    Map<String, dynamic> Function(String, Map<String, dynamic>) rule, {
    required bool macos,
    String? rejectQuicTo,
  }) => [
    for (final r in _appRouteRules(
      routes,
      target,
      (tag, fields) => rule('lan-$tag', fields),
      macos: macos,
    )) ...[
      if (rejectQuicTo != null && r['outboundTag'] == rejectQuicTo)
        ?_quicBlock(r),
      r,
    ],
  ];

  // процесс в правиле xray проверяет последним и только у совпавших по сайту,
  // поэтому владельца спрашивают не у каждого соединения
  static List<Map<String, dynamic>> _appRouteRules(
    List<RouteAppRules> routes,
    String Function(RouteAppRules route) target,
    Map<String, dynamic> Function(String tag, Map<String, dynamic> fields)
    rule, {
    bool macos = false,
  }) => [
    for (final route in routes)
      ...() {
        Map<String, dynamic> fields([Map<String, dynamic> what = const {}]) => {
          if (!route.forAllApps) 'inboundTag': [_tunInboundTag],
          ...what,
          if (route.network != RouteNetwork.any) 'network': route.network.name,
          if (route.ports.isNotEmpty)
            'port': [
              for (final (from, to) in route.ports)
                from == to ? '$from' : '$from-$to',
            ].join(','),
          if (!route.forAllApps)
            'process': expandProcessEntries(route.apps, macos: macos),
          'outboundTag': target(route),
        };
        if (route.allTraffic) return [rule(route.tag, fields())];
        final match = _entriesMatch(route.entries, route.listDomains);
        return [
          if (match.domains.isNotEmpty)
            rule('${route.tag}-domains', fields({'domain': match.domains})),
          if (match.geoip.isNotEmpty)
            rule(
              '${route.tag}-geoip',
              fields({
                'ip': [for (final c in match.geoip) 'geoip:$c'],
              }),
            ),
          if (match.ips.isNotEmpty)
            rule('${route.tag}-ips', fields({'ip': match.ips})),
        ];
      }(),
  ];

  // перетащенные на экране маршруты всех приложений: в правила встают по месту в списке, а не по цели
  static List<RouteAppRules> _placedRoutes(List<RouteAppRules> routes) => [
    for (final r in routes)
      if (r.forAllApps && r.ownOrder) r,
  ];

  // сохраняем порядок соседних групп: VPN между двумя Direct стоит выше второго, но не первого;
  // правило с портом или протоколом не разрешает раскрывать домен в открытый DNS
  static List<XrayDnsRoute> _dnsRoutes(
    List<String> direct,
    List<RouteAppRules> placed, {
    List<RouteAppRules> apps = const [],
  }) {
    final appLifted = <String>[
      for (final r in apps)
        if (!r.forAllApps &&
            !r.allTraffic &&
            (r.target == RouteTarget.vpn || r.target == RouteTarget.server))
          ..._entriesMatch(r.entries, r.listDomains).domains,
    ];
    final out = <XrayDnsRoute>[
      if (appLifted.isNotEmpty) (direct: false, domains: [...appLifted]),
      if (direct.isNotEmpty) (direct: true, domains: [...direct]),
    ];
    for (final route in placed) {
      final isDirect = route.target == RouteTarget.direct;
      if (route.hasProtocol && isDirect) continue;
      if (!isDirect && route.allTraffic && !route.hasProtocol) break;
      if (route.allTraffic) continue;
      final domains = _entriesMatch(route.entries, route.listDomains).domains;
      if (domains.isEmpty) continue;
      if (out.isNotEmpty && out.last.direct == isDirect) {
        out.last.domains.addAll(domains);
      } else {
        out.add((direct: isDirect, domains: domains));
      }
    }
    if (out.isNotEmpty && !out.last.direct) out.removeLast();
    // при пустом Direct общий резолвер может быть +local
    if (out.isEmpty && appLifted.isNotEmpty) {
      out.add((direct: false, domains: appLifted));
    }
    return out;
  }

  static String _freeDnsTag(Map<String, dynamic>? author, String tag) {
    if (author == null) return tag;
    final used = <String>{};
    void collect(Map<dynamic, dynamic> entry) {
      for (final e in entry.entries) {
        if (CoreConfigGuard.foldGoAsciiKey(e.key.toString()) == 'tag') {
          used.add(e.value.toString());
        }
      }
    }

    collect(author);
    final servers = author['servers'];
    if (servers is List) {
      for (final server in servers.whereType<Map<dynamic, dynamic>>()) {
        collect(server);
      }
    }
    while (used.contains(tag)) {
      tag = '${tag}_';
    }
    return tag;
  }

  // приватные сети в обходе своими IP-правилами не считаем и у маршрута со своим местом
  static bool _presetPrivate(RouteAppRules route, String ip) =>
      route.forAllApps &&
      !route.hasProtocol &&
      route.target == RouteTarget.direct &&
      kBasePrivateRanges.contains(ip.trim());

  // то же правило, но только QUIC и в блок. null, если правило UDP на 443 и так не ловит
  static Map<String, dynamic>? _quicBlock(Map<String, dynamic> rule) {
    final network = rule['network'];
    if (network is String && !network.split(',').contains('udp')) return null;
    final port = rule['port'];
    if (port is String &&
        !port.split(',').any((part) {
          final range = part.split('-');
          return int.parse(range.first) <= 443 && 443 <= int.parse(range.last);
        })) {
      return null;
    }
    return {
      ...rule,
      'network': 'udp',
      'port': '443',
      'outboundTag': 'block',
      if (rule['ruleTag'] != null) 'ruleTag': '${rule['ruleTag']}-quic',
    };
  }

  // владельца xray узнаёт только на туннеле из VpnService, маршруту с протоколом для всех приложений он не нужен
  static List<RouteAppRules> _appRoutesForInbound(
    List<RouteAppRules> routes, {
    required bool nativeTunInbound,
  }) => nativeTunInbound
      ? routes
      : [
          for (final r in routes)
            if (r.forAllApps) r,
        ];

  static String Function(RouteAppRules route) _appRouteTarget({
    required String proxyTag,
    required String directTag,
    required String blockTag,
  }) =>
      (route) => switch (route.target) {
        RouteTarget.block => blockTag,
        RouteTarget.direct => directTag,
        RouteTarget.vpn => proxyTag,
        RouteTarget.server =>
          route.serverTag.isEmpty ? proxyTag : route.serverTag,
      };

  // к самим серверам маршрутов мимо туннеля, как к активному, иначе круг
  static List<Map<String, dynamic>> _routeServerDirectRules(
    List<RouteServerOutbound> servers,
    String directTag,
    Map<String, dynamic> Function(String tag, Map<String, dynamic> fields) rule,
  ) => [
    for (var i = 0; i < servers.length; i++)
      if (servers[i].address.trim().isNotEmpty)
        rule(
          'route-server-$i',
          _isIpLiteral(servers[i].address.trim())
              ? {
                  'ip': [servers[i].address.trim()],
                  'outboundTag': directTag,
                }
              : {
                  'domain': ['full:${servers[i].address.trim()}'],
                  'outboundTag': directTag,
                },
        ),
  ];

  static String _freedomDomainStrategy(XrayCoreSettings core) =>
      _dialStrategy(core);

  // Prefer* xray в DNS не знает, а при дозвоне это UseIPv4v6 и UseIPv6v4 (infra/conf/transport_sockopt.go, freedom.go)
  static String _dialStrategy(XrayCoreSettings core) =>
      switch (core.dnsQueryStrategy) {
        'UseIPv4' => 'UseIPv4',
        'UseIPv6' => 'UseIPv6',
        'PreferIPv4' => 'UseIPv4v6',
        'PreferIPv6' => 'UseIPv6v4',
        _ => 'UseIP',
      };

  // список udp ядро оборачивает с конца (slices.Backward), шум последним ближе всего к проводу
  static void _applyUdpNoise(
    List<Map<String, dynamic>> proxyOutbounds,
    XrayCoreSettings core,
  ) {
    final noise = core.buildNoiseItem();
    if (noise == null) return;

    for (final outbound in proxyOutbounds) {
      final stream = outbound['streamSettings'];
      if (stream is! Map<String, dynamic>) continue;
      final dialer =
          (stream['sockopt'] as Map<String, dynamic>?)?['dialerProxy']
              ?.toString() ??
          '';
      if (dialer.isNotEmpty) continue;
      if (!_isDatagramOutbound(outbound)) continue;

      final finalmask = Map<String, dynamic>.from(
        (stream['finalmask'] as Map<String, dynamic>?) ?? {},
      );
      final udp = [...((finalmask['udp'] as List?) ?? const [])];
      // udphop с HandleDial обязан стоять последним: после slices.Reverse ядро требует его на индексе 0
      final hopAt = udp.indexWhere((m) => m is Map && m['type'] == 'udphop');
      if (hopAt >= 0) {
        udp.insert(hopAt, noise);
      } else {
        udp.add(noise);
      }
      finalmask['udp'] = udp;
      stream['finalmask'] = finalmask;
    }
  }

  static bool _isDatagramOutbound(Map<String, dynamic> outbound) {
    if (outbound['protocol'] == 'hysteria') return true;
    final network =
        (outbound['streamSettings'] as Map<String, dynamic>?)?['network']
            ?.toString()
            .toLowerCase() ??
        '';
    return const {'hysteria', 'kcp', 'mkcp', 'quic'}.contains(network);
  }

  static List<String> _parseRuleList(String s) =>
      routingEntries(s).where((e) => !isRuleListUrl(e)).toList();

  // цена правила без условия на вход: для этого хоста правила пользователя в xray не действуют
  static Map<String, dynamic> _exitIpProbeFields(Map<String, String> exit) => {
    'domain': ['full:$kExitIpProbeHost'],
    ...exit,
  };

  static List<String> _normalizeDomains(List<String> domains) {
    final out = <String>[];
    for (final d in domains) {
      final trimmed = d.trim();
      if (trimmed.isEmpty) continue;
      final c = trimmed.toLowerCase();
      if (c.startsWith('regexp:')) {
        final pattern = trimmed.substring('regexp:'.length).trim();
        if (pattern.isNotEmpty) out.add('regexp:$pattern');
        continue;
      }
      if (c.startsWith('keyword:')) {
        final body = c.substring('keyword:'.length).trim();
        if (body.isNotEmpty && !body.contains('[') && !body.contains(']')) {
          out.add('keyword:$body');
        }
        continue;
      }
      if (c.startsWith('domain:') ||
          c.startsWith('full:') ||
          c.startsWith('geosite:')) {
        final colon = c.indexOf(':');
        final rawBody = c.substring(colon + 1).trim();
        final body = c.startsWith('geosite:')
            ? rawBody
            : encodeDomainToAscii(rawBody);
        if (body.isNotEmpty &&
            !body.contains('[') &&
            !body.contains(']') &&
            body.replaceAll('*', '').replaceAll('.', '').isNotEmpty) {
          out.add('${c.substring(0, colon + 1)}$body');
        }
        continue;
      }
      if (c.contains('[') || c.contains(']') || c.contains('/')) continue;
      // звёздочку xray сравнивает буквально (strmatcher), *.vk.com не совпадало ни с чем
      var body = c;
      while (body.startsWith('*.') || body.startsWith('.')) {
        body = body.startsWith('*.') ? body.substring(2) : body.substring(1);
      }
      body = encodeDomainToAscii(body);
      if (body.isEmpty ||
          body.replaceAll('*', '').replaceAll('.', '').isEmpty) {
        continue;
      }
      if (!body.contains('.')) {
        out.add('regexp:.*\\.${RegExp.escape(body)}\$');
      } else {
        out.add('domain:$body');
      }
    }
    return out;
  }

  static const _pingDirectTag = 'keq-ping-direct';

  static const _customDirectTag = 'keq-direct';

  static const _customBlockTag = 'keq-block';

  static const _customDnsTag = 'keq-dns-out';

  // xray включает UDP по маршрутам каждого адреса, увидев этот выход: tool/patches/xray-android-udp-per-exit.patch
  static const udpPerExitTag = 'keq-udp-per-exit';

  static Map<String, dynamic> _udpPerExitMark() => {
    'protocol': 'blackhole',
    'tag': udpPerExitTag,
  };

  // nonIPQuery ядро объявило к удалению, а удалённые поля роняют конфиг; без правил вышел бы пустой ответ вместо REFUSED
  static Map<String, dynamic> _dnsOutboundSettings({bool blockIpv6 = false}) =>
      {
        'rules': [
          if (blockIpv6) {'action': 'return', 'qType': '28', 'rCode': 0},
          {'action': 'hijack', 'qType': blockIpv6 ? '1' : '1,28'},
          {'action': 'return', 'rCode': 5},
        ],
      };

  static bool _fakeDnsApplies(
    AppSettings settings, {
    required bool nativeTunInbound,
    required bool isPingMode,
  }) => settings.fakeIp && nativeTunInbound && !isPingMode;

  static List<Map<String, dynamic>> _fakeDnsPool(
    Map<String, dynamic> dns, {
    required bool allowIpv6,
  }) {
    if (!allowIpv6) {
      return [
        {'ipPool': kFakeIpRange, 'poolSize': 65535},
      ];
    }
    return switch (dns['queryStrategy']?.toString().toLowerCase()) {
      'useipv4' => [
        {'ipPool': kFakeIpRange, 'poolSize': 65535},
      ],
      'useipv6' => [
        {'ipPool': kFakeIpv6Range, 'poolSize': 65535},
      ],
      _ => [
        {'ipPool': kFakeIpRange, 'poolSize': 32768},
        {'ipPool': kFakeIpv6Range, 'poolSize': 32768},
      ],
    };
  }

  static void _stripIpv6FakeDnsPools(Map<String, dynamic> config) {
    bool hasIpv6Pool(Object? entry) {
      if (entry is! Map) return false;
      for (final kv in entry.entries) {
        if (CoreConfigGuard.foldGoAsciiKey('${kv.key}') == 'ippool' &&
            (kv.value?.toString() ?? '').contains(':')) {
          return true;
        }
      }
      return false;
    }

    for (final key in const ['fakedns', 'fakeDns']) {
      final raw = config[key];
      if (raw is Map) {
        if (hasIpv6Pool(raw)) {
          config[key] = [
            {'ipPool': kFakeIpRange, 'poolSize': 65535},
          ];
        }
      } else if (raw is List) {
        final kept = <Object?>[
          for (final entry in raw)
            if (!hasIpv6Pool(entry)) entry,
        ];
        config[key] = kept.isEmpty
            ? [
                {'ipPool': kFakeIpRange, 'poolSize': 65535},
              ]
            : kept;
      }
    }
  }

  static Map<String, dynamic> _mergeDnsOutboundBlockIpv6(Object? existing) {
    if (existing is! Map) return _dnsOutboundSettings(blockIpv6: true);
    final merged = <String, dynamic>{
      for (final kv in existing.entries) kv.key.toString(): kv.value,
    };
    final rulesKey = CoreConfigGuard.foldedKeyOf(merged, 'rules') ?? 'rules';
    final rawRules = merged[rulesKey];
    if (rawRules is! List || rawRules.isEmpty) {
      final fallbackRules = _dnsOutboundSettings(blockIpv6: true)['rules'];
      return {...merged, rulesKey: fallbackRules};
    }
    final first = rawRules.first;
    bool isUnconditionalAaaaBlock(Object? raw) {
      if (raw is! Map) return false;
      final r = <String, dynamic>{
        for (final kv in raw.entries) kv.key.toString(): kv.value,
      };
      final actionKey = CoreConfigGuard.foldedKeyOf(r, 'action');
      final qTypeKey = CoreConfigGuard.foldedKeyOf(r, 'qtype');
      final rCodeKey = CoreConfigGuard.foldedKeyOf(r, 'rcode');
      if (actionKey == null || qTypeKey == null || rCodeKey == null) {
        return false;
      }
      return r[actionKey]?.toString().toLowerCase() == 'return' &&
          r[qTypeKey]?.toString().trim() == '28' &&
          r[rCodeKey] == 0 &&
          r.keys.every((k) {
            final folded = CoreConfigGuard.foldGoAsciiKey(k);
            return folded == 'action' || folded == 'qtype' || folded == 'rcode';
          });
    }

    final hasLeadingBlock = isUnconditionalAaaaBlock(first);
    final nextRules = <Object?>[
      if (!hasLeadingBlock) {'action': 'return', 'qType': '28', 'rCode': 0},
    ];
    for (final rule in rawRules) {
      if (rule is! Map) {
        nextRules.add(rule);
        continue;
      }
      final r = <String, dynamic>{
        for (final kv in rule.entries) kv.key.toString(): kv.value,
      };
      final actionKey = CoreConfigGuard.foldedKeyOf(r, 'action');
      final qTypeKey = CoreConfigGuard.foldedKeyOf(r, 'qtype');
      final qTypeRaw = qTypeKey == null ? null : r[qTypeKey]?.toString();
      if (actionKey != null &&
          qTypeKey != null &&
          r[actionKey]?.toString().toLowerCase() == 'hijack' &&
          qTypeRaw != null &&
          qTypeRaw.isNotEmpty) {
        final types = qTypeRaw
            .split(',')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty && s != '28')
            .toList();
        if (types.isEmpty) continue;
        r[qTypeKey] = types.join(',');
      }
      nextRules.add(r);
    }
    merged[rulesKey] = nextRules;
    return merged;
  }

  // без снифера подменный адрес так и уехал бы на сервер, поэтому тут он включён и при выключенном в настройках
  static Map<String, dynamic> _fakeDnsSniffing(XrayCoreSettings core) {
    final base = core.buildSniffing();
    if (base['enabled'] != true) {
      return {
        'enabled': true,
        'destOverride': ['fakedns'],
        'metadataOnly': true,
      };
    }
    return {
      ...base,
      'destOverride': [...(base['destOverride'] as List), 'fakedns'],
    };
  }

  // fakedns первым в общем переборе: всё, что разложено по domains, получает настоящий адрес через все общие резолверы,
  // а disableFallbackIfMatch не пускает промах или пустой AAAA в пул подменных IP
  static Map<String, dynamic> _withFakeDns(
    Map<String, dynamic> dns, {
    bool preserveAuthorOrder = false,
  }) {
    final servers = [...((dns['servers'] as List?) ?? const [])];
    bool inFallback(Object? s) =>
        s is String || (s is Map && s['skipFallback'] != true);
    final at = servers.indexWhere(inFallback);
    final head = servers.take(at < 0 ? servers.length : at).toList();
    final tail = at < 0 ? const <Object?>[] : servers.skip(at).toList();
    final generals = tail.where(inFallback).toList();
    final filterRules = fakeIpFilterAsRules();
    return {
      ...dns,
      'disableFallbackIfMatch': dns['disableFallbackIfMatch'] ?? true,
      'servers': [
        ...head,
        // geosite:private выше фильтра FakeDNS на *.lan и *.home.arpa
        if (!preserveAuthorOrder) ...tail.where((s) => !inFallback(s)),
        for (var i = 0; i < generals.length; i++)
          {
            ...(generals[i] is Map
                ? (generals[i] as Map).cast<String, dynamic>()
                : {'address': generals[i]}),
            'domains': filterRules,
            'skipFallback': true,
            if (i == generals.length - 1) 'finalQuery': true,
          },
        {'address': 'fakedns'},
        ...(preserveAuthorOrder ? tail : generals),
      ],
    };
  }

  static Map<String, dynamic> _buildCustomConfig(
    CustomXrayConfig custom,
    AppSettings settings, {
    Map<String, String>? providerExit,
    String? pingExitTag,
    List<String> allServerAddresses = const [],
    List<Map<String, dynamic>> authorPingDnsServers = const [],
    String? resolvedServerIp,
    int? pingSocksPort,
    bool pingHttpInbound = false,
    bool localInboundsNoAuth = false,
    bool nativeTunInbound = false,
    bool tunPassesIpv6 = false,
    bool tunClosesIpv6 = false,
    DesktopTunOptions? desktopTun,
    bool macos = false,
    GeoAssetIndex? geoIndex,
    List<RouteServerOutbound> routeServers = const [],
    List<RouteAppRules> appRoutes = const [],
    OwnerGuard ownerGuard = OwnerGuard.off,
  }) {
    if (pingSocksPort != null) {
      final pingInbounds = _buildInbounds(
        settings,
        pingSocksPort: pingSocksPort,
        pingHttpInbound: pingHttpInbound,
        localInboundsNoAuth: localInboundsNoAuth,
        nativeTunInbound: nativeTunInbound,
        desktopTun: desktopTun,
      );
      final serverAddress = isUsableResolvedServerIp(resolvedServerIp)
          ? resolvedServerIp!.trim()
          : custom.address;
      final customDomains = <String>[
        for (final addr in [custom.address, ...allServerAddresses])
          if (addr.trim().isNotEmpty && !_isIpLiteral(addr))
            'full:${addr.trim()}',
      ];
      final customHosts =
          custom.address.trim().isNotEmpty &&
              !_isIpLiteral(custom.address) &&
              isUsableResolvedServerIpv4(resolvedServerIp)
          ? <String, String>{custom.address.trim(): resolvedServerIp!.trim()}
          : const <String, String>{};
      final baseDns = _pingDns(
        bootstrapDomains: customDomains,
        hosts: customHosts,
      );
      final pingDns = authorPingDnsServers.isEmpty
          ? baseDns
          : <String, dynamic>{
              ...baseDns,
              'servers': [
                ...authorPingDnsServers,
                ...(baseDns['servers'] as List),
              ],
            };
      final config = custom.buildPingConfig(
        inbounds: pingInbounds,
        dns: pingDns,
        rules: _customPingRules(
          serverAddress: serverAddress,
          originalAddress: custom.address,
          extraAddresses: allServerAddresses,
          proxyTag: pingExitTag ?? custom.primaryOutboundTag,
        ),
      );
      config['outbounds'] = [
        ...(config['outbounds'] as List),
        {'protocol': 'freedom', 'tag': _pingDirectTag},
      ];
      return config;
    }

    final lanRules = <Map<String, dynamic>>[];
    var blockTag = _existingOutboundTag(custom, 'blackhole');
    if (settings.lanSharing || ownerGuard != OwnerGuard.off) {
      blockTag ??= _customBlockTag;
    }
    final outsideVpn = _outsideVpnRule(ownerGuard, blockTag ?? _customBlockTag);
    if (settings.lanSharing) {
      lanRules.addAll([
        {
          'type': 'field',
          'ruleTag': 'lan-allow',
          'inboundTag': ['socks-lan', 'http-lan'],
          'source': [
            '10.0.0.0/8',
            '172.16.0.0/12',
            '192.168.0.0/16',
            '169.254.0.0/16',
            '127.0.0.0/8',
          ],
          'outboundTag': custom.primaryOutboundTag,
        },
        {
          'type': 'field',
          'ruleTag': 'lan-deny',
          'inboundTag': ['socks-lan', 'http-lan'],
          'network': 'tcp,udp',
          'outboundTag': blockTag,
        },
      ]);
    }

    // наши списки после авторских правил: готовый конфиг берут ради его раскладки
    final directTag =
        _existingOutboundTag(custom, 'freedom') ?? _customDirectTag;
    final userRules = _customUserRules(
      settings,
      directTag: directTag,
      proxyTag: custom.primaryOutboundTag,
      blockTag: blockTag ?? _customBlockTag,
      routeServers: routeServers,
      appRoutes: _appRoutesForInbound(
        appRoutes,
        nativeTunInbound: nativeTunInbound,
      ),
      macos: macos,
    );
    final author = settings.ignoreProviderDns ? null : custom.authorDns;
    final directDnsTag = _freeDnsTag(author, XrayCoreSettings.bootstrapDnsTag);
    final liftedDnsTag = _freeDnsTag(author, XrayCoreSettings.liftedDnsTag);

    // перехват DNS автора висел на его dns-in, который мы заменили, без этого правила DNS падает в final.
    // inboundTag обязателен: иначе dns-аутбаунд поймает запросы самого ядра и отправит их мимо туннеля
    final dnsCore =
        tunPassesIpv6 && settings.xrayCore.dnsQueryStrategy == 'UseIPv4'
        ? settings.xrayCore.copyWith(dnsQueryStrategy: 'UseIP')
        : (tunClosesIpv6 && settings.xrayCore.dnsQueryStrategy != 'UseIPv4'
              ? settings.xrayCore.copyWith(dnsQueryStrategy: 'UseIPv4')
              : settings.xrayCore);
    final bootstrapDomains = <String>{
      for (final addr in [
        custom.address,
        ...allServerAddresses,
        for (final r in routeServers) r.address,
      ])
        if (addr.trim().replaceAll(RegExp(r'\.+$'), '') case final host
            when host.isNotEmpty &&
                host.toLowerCase() != 'localhost' &&
                !host.contains('%') &&
                !_isIpLiteral(host))
          'full:$host',
    }.toList();
    final baseFallbackDns = dnsCore.buildDnsBlock(
      directDomains: const [],
      orderedRoutes: _dnsRoutes(
        _normalizeDomains(
          splitDomainsAndIps(_parseRuleList(settings.directRules)).domains,
        ),
        _placedRoutes(appRoutes),
        apps: appRoutes,
      ),
      directTag: directDnsTag,
      liftedTag: liftedDnsTag,
      bootstrapDomains: bootstrapDomains,
      proxiedDoh: settings.finalOutbound == AppSettings.finalOutboundProxy,
    );
    final customSessionHosts =
        custom.address.trim().isNotEmpty &&
            !_isIpLiteral(custom.address) &&
            ((tunPassesIpv6 || dnsCore.dnsQueryStrategy != 'UseIPv4')
                ? isUsableResolvedServerIp(resolvedServerIp)
                : isUsableResolvedServerIpv4(resolvedServerIp))
        ? <String, String>{custom.address.trim(): resolvedServerIp!.trim()}
        : const <String, String>{};
    final fallbackDns = customSessionHosts.isEmpty
        ? baseFallbackDns
        : <String, dynamic>{
            ...baseFallbackDns,
            'hosts': {
              ...customSessionHosts,
              ...?(baseFallbackDns['hosts'] as Map?)?.cast<String, dynamic>(),
            },
          };
    final ownDns = settings.ignoreProviderDns;
    final effectiveDns = ownDns
        ? fallbackDns
        : CustomXrayConfig.mergeDns(custom.authorDns, fallbackDns) ??
              fallbackDns;

    final sessionFakeDns = _fakeDnsApplies(
      settings,
      nativeTunInbound: nativeTunInbound,
      isPingMode: false,
    );
    final authorHasFakeDns =
        (!ownDns &&
            CoreConfigGuard.foldedKeyOf(custom.json, 'fakedns') != null) ||
        _dnsUsesFakeIp(effectiveDns);
    final usesFakeDns = sessionFakeDns || authorHasFakeDns;

    final inbounds = _buildInbounds(
      settings,
      localInboundsNoAuth: localInboundsNoAuth,
      nativeTunInbound: nativeTunInbound,
      desktopTun: desktopTun,
      forceFakeDnsSniffing: usesFakeDns,
    );

    final dnsOutTag = _existingOutboundTag(custom, 'dns') ?? _customDnsTag;
    final inboundTags = <String>[
      for (final inbound in inbounds)
        if (inbound['tag'] is String) inbound['tag'] as String,
    ];
    // снифер с fakedns включён только на tun-in: в http-in его нет, поэтому с fakedns автора ловим только TUN
    final dnsInboundTags = usesFakeDns
        ? <String>[if (inboundTags.contains(_tunInboundTag)) _tunInboundTag]
        : inboundTags;
    final interceptDns = dnsInboundTags.isNotEmpty;
    final dnsRules = <Map<String, dynamic>>[
      if (interceptDns)
        {
          'type': 'field',
          'ruleTag': 'dns-out',
          'inboundTag': dnsInboundTags,
          'port': '53',
          'network': 'tcp,udp',
          'outboundTag': dnsOutTag,
        },
    ];
    final bootstrapDnsRules = <Map<String, dynamic>>[
      if (_dnsHasServerTag(effectiveDns, directDnsTag))
        {
          'type': 'field',
          'ruleTag': 'dns-bootstrap',
          'inboundTag': [directDnsTag],
          'outboundTag': directTag,
        },
      if (_dnsHasServerTag(effectiveDns, liftedDnsTag))
        {
          'type': 'field',
          'ruleTag': 'dns-lifted',
          'inboundTag': [liftedDnsTag],
          'outboundTag': custom.primaryOutboundTag,
        },
    ];

    // раньше авторских правил: geoip:private -> direct забирал запрос на 172.19.0.2:53, а там никто не слушает
    final tunDnsRules = <Map<String, dynamic>>[
      if (interceptDns)
        {
          'type': 'field',
          'ruleTag': 'dns-out-tun',
          'inboundTag': dnsInboundTags,
          'ip': ['$_androidTunDns/32'],
          'port': '53',
          'network': 'tcp,udp',
          'outboundTag': dnsOutTag,
        },
    ];

    // final в самый конец: авторский catch-all должен побеждать
    final finalTag = switch (settings.finalOutbound) {
      AppSettings.finalOutboundDirect => directTag,
      AppSettings.finalOutboundBlock => blockTag ?? _customBlockTag,
      _ => custom.primaryOutboundTag,
    };

    // запросы ядра к своему резолверу идут через роутинг, и с final=block ядро блокировало бы само себя
    final resolverNeedsRouting = _dnsGoesThroughRouting(effectiveDns);
    final resolverRules = <Map<String, dynamic>>[
      if ((resolverNeedsRouting || !interceptDns) &&
          settings.finalOutbound == AppSettings.finalOutboundBlock)
        {
          'type': 'field',
          'ruleTag': 'dns-resolver',
          'port': '53',
          'network': 'tcp,udp',
          'outboundTag': directTag,
        },
    ];

    List<String> userPlainIps(String raw) =>
        splitGeoipTokens(splitDomainsAndIps(_parseRuleList(raw)).ips).plainIps;
    final hasUserIpRules =
        userPlainIps(
          settings.directRules,
        ).any((ip) => !kBasePrivateRanges.contains(ip.trim())) ||
        userPlainIps(settings.proxyRules).isNotEmpty ||
        userPlainIps(settings.blockedRules).isNotEmpty ||
        routeServers.any((r) => _routeServerMatch(r).ips.isNotEmpty) ||
        appRoutes.any(
          (r) => _entriesMatch(
            r.entries,
            const [],
          ).ips.any((ip) => !_presetPrivate(r, ip)),
        );

    // при IPIfNonMatch ловушка любая сеть отменила бы правила по адресу для соединений по домену, см. _wrapConfig
    final authorRoutingKey = CoreConfigGuard.foldedKeyOf(custom.json, 'routing');
    final authorRouting = authorRoutingKey != null
        ? custom.json[authorRoutingKey]
        : null;
    final authorStrategyKey = authorRouting is Map
        ? CoreConfigGuard.foldedKeyOf(
            authorRouting.cast<String, dynamic>(),
            'domainstrategy',
          )
        : null;
    final authorStrategy = authorRouting is Map && authorStrategyKey != null
        ? authorRouting[authorStrategyKey]?.toString().trim() ?? ''
        : '';
    final authorStrategyLower = authorStrategy.toLowerCase();
    final userStrategy = settings.xrayCore.routingDomainStrategy;
    final String? routingDomainStrategyOverride;
    if (userStrategy != 'AsIs') {
      routingDomainStrategyOverride = userStrategy;
    } else if (hasUserIpRules &&
        (authorStrategyLower.isEmpty || authorStrategyLower == 'asis')) {
      routingDomainStrategyOverride = 'IPIfNonMatch';
    } else {
      routingDomainStrategyOverride = null;
    }
    final effectiveRoutingStrategy =
        (routingDomainStrategyOverride ?? authorStrategy).toLowerCase();
    final resolvesForIpRules = effectiveRoutingStrategy == 'ipifnonmatch';
    Map<String, dynamic> customRule(String tag, Map<String, dynamic> fields) =>
        {'type': 'field', 'ruleTag': tag, ...fields};
    final desktopHead = desktopTun == null
        ? const <Map<String, dynamic>>[]
        : _desktopTunHeadRules(
            desktopTun,
            dnsOutTag: interceptDns ? dnsOutTag : null,
            directTag: directTag,
            blockTag: blockTag ?? _customBlockTag,
            rule: customRule,
          );
    final desktopTail = desktopTun == null
        ? const <Map<String, dynamic>>[]
        : _desktopTunTailRules(
            desktopTun,
            directTag: directTag,
            blockTag: blockTag ?? _customBlockTag,
            rule: customRule,
          );
    // при выключенных правилах провайдера личные маршруты и DNS идут раньше оставшихся правил провайдера;
    // при своём DNS dns-out тоже идёт выше правил провайдера на порт 53
    final userBeforeAuthor = settings.ignoreProviderRules;
    final dnsBeforeAuthor = userBeforeAuthor || settings.ignoreProviderDns;
    final appendRules = <Map<String, dynamic>>[
      if (!dnsBeforeAuthor) ...dnsRules,
      if (!userBeforeAuthor) ...userRules,
      // как у ссылок; если провайдер прислал своё правило на локалку, оно стоит раньше и решает само
      customRule('direct-private', {
        'ip': [...kBasePrivateRanges],
        'outboundTag': directTag,
      }),
      ...resolverRules,
      if (!userBeforeAuthor) ...desktopTail,
      {
        'type': 'field',
        'ruleTag': 'final',
        if (resolvesForIpRules)
          'ip': ['0.0.0.0/0', '::/0']
        else
          'network': 'tcp,udp',
        'outboundTag': finalTag,
      },
    ];

    final usedTags = <String>{
      for (final rule in [
        ...desktopHead,
        ...desktopTail,
        ...bootstrapDnsRules,
        ...dnsRules,
        ...userRules,
        ...appendRules,
      ])
        rule['outboundTag'] as String,
      if (settings.lanSharing) blockTag ?? _customBlockTag,
      if (outsideVpn != null) outsideVpn['outboundTag'] as String,
      if (routeServers.any((r) => r.address.trim().isNotEmpty)) directTag,
    };

    // его правила выброшены, а балансировщик нет: ради него конфиг часто и собран
    List<Map<String, dynamic>> viaProviderExit(
      List<Map<String, dynamic>> rules,
    ) => providerExit == null
        ? rules
        : [
            for (final rule in rules)
              rule['outboundTag'] == custom.primaryOutboundTag
                  ? ({...rule}
                      ..remove('outboundTag')
                      ..addAll(providerExit))
                  : rule,
          ];

    final probeFollowsLocalCatchAll =
        !settings.ignoreProviderRules && custom.hasLocalCatchAll;
    // через главный выход страна не совпала бы с трафиком, который общее правило ведёт в балансировщик
    final probeExit =
        providerExit ??
        (settings.ignoreProviderRules ? null : custom.providerExit) ??
        {'outboundTag': custom.primaryOutboundTag};
    final hasBootstrapDns =
        bootstrapDomains.isNotEmpty && (ownDns || custom.authorDns == null);
    final config = custom.buildSessionConfig(
      inbounds: inbounds,
      logLevel: settings.xrayCore.logLevel,
      // адрес по умолчанию у dns-аутбаунда, localhost, на Android не резолвит ничего
      dns: fallbackDns,
      ownDns: ownDns,
      // LAN-правила раньше авторских: иначе запрос снаружи уехал бы в туннель до запрета, и прокси стал бы открытым
      prependRules: viaProviderExit([
        ...desktopHead,
        if (outsideVpn != null) customRule('outside-vpn', outsideVpn),
        ...lanRules,
        ...tunDnsRules,
        ...bootstrapDnsRules,
        if (!probeFollowsLocalCatchAll)
          {
            'type': 'field',
            'ruleTag': 'exit-ip-probe',
            ..._exitIpProbeFields(probeExit),
          },
        ..._routeServerDirectRules(
          routeServers,
          directTag,
          (tag, fields) => {'type': 'field', 'ruleTag': tag, ...fields},
        ),
        if (dnsBeforeAuthor) ...dnsRules,
        if (userBeforeAuthor) ...userRules,
        // без единого выбранного приложения в onlySelected ставим после userRules, чтобы они не глушились
        if (userBeforeAuthor) ...desktopTail,
      ]),
      appendRules: viaProviderExit(appendRules),
      routingDomainStrategy: routingDomainStrategyOverride,
      geoIndex: geoIndex,
      domainStrategy: (hasBootstrapDns || customSessionHosts.isNotEmpty)
          ? _dialStrategy(dnsCore)
          : null,
      domainStrategyHosts: hasBootstrapDns
          ? null
          : {for (final k in customSessionHosts.keys) k.toLowerCase()},
    );

    if (sessionFakeDns && !authorHasFakeDns) {
      final dns = config['dns'];
      if (dns is Map) {
        final fakeDnsMap = _withFakeDns(
          dns.cast<String, dynamic>(),
          preserveAuthorOrder: author != null,
        );
        config['dns'] = fakeDnsMap;
        config['fakedns'] = _fakeDnsPool(fakeDnsMap, allowIpv6: tunPassesIpv6);
      }
    }
    if (tunClosesIpv6) {
      final dns = config['dns'];
      if (dns is Map) {
        final updatedDns = <String, dynamic>{
          ...dns.cast<String, dynamic>(),
          'queryStrategy': 'UseIPv4',
        };
        final servers = updatedDns['servers'];
        if (servers is List) {
          updatedDns['servers'] = [
            for (final s in servers)
              if (s is Map &&
                  s.keys.any(
                    (k) =>
                        CoreConfigGuard.foldGoAsciiKey('$k') == 'querystrategy',
                  ))
                <String, dynamic>{
                  for (final kv in s.entries)
                    '${kv.key}':
                        CoreConfigGuard.foldGoAsciiKey('${kv.key}') ==
                            'querystrategy'
                        ? 'UseIPv4'
                        : kv.value,
                }
              else
                s,
          ];
        }
        config['dns'] = updatedDns;
      }
      _stripIpv6FakeDnsPools(config);
    }

    // только аутбаунды, на которые ссылаются правила: несуществующий тег роняет весь конфиг
    final extraOutbounds = <Map<String, dynamic>>[
      ..._buildRouteServerOutbounds(routeServers, settings),
      if (usedTags.contains(_customBlockTag))
        {'protocol': 'blackhole', 'tag': _customBlockTag},
      if (usedTags.contains(_customDirectTag))
        {
          'protocol': 'freedom',
          'tag': _customDirectTag,
          if (tunClosesIpv6)
            'streamSettings': {
              'sockopt': {'domainStrategy': 'ForceIPv4'},
            },
        },
      if (usedTags.contains(_customDnsTag))
        {
          'protocol': 'dns',
          'tag': _customDnsTag,
          'settings': _dnsOutboundSettings(blockIpv6: tunClosesIpv6),
        },
      if (settings.xrayCore.udpPerAddress) _udpPerExitMark(),
    ];
    if (extraOutbounds.isNotEmpty) {
      config['outbounds'] = [
        ...(config['outbounds'] as List),
        ...extraOutbounds,
      ];
    }
    if (tunClosesIpv6 &&
        directTag != _customDirectTag &&
        directTag != custom.primaryOutboundTag) {
      final outbounds = config['outbounds'] as List;
      for (var i = 0; i < outbounds.length; i++) {
        final o = outbounds[i];
        if (o is Map) {
          final map = o.cast<String, dynamic>();
          final tagKey = CoreConfigGuard.foldedKeyOf(map, 'tag');
          final protoKey = CoreConfigGuard.foldedKeyOf(map, 'protocol');
          final oTag = tagKey != null ? map[tagKey]?.toString().trim() : null;
          final oProto = protoKey != null
              ? map[protoKey]?.toString().toLowerCase()
              : null;
          if (oTag != directTag ||
              (oProto != 'freedom' && oProto != 'direct')) {
            continue;
          }
          final outbound = <String, dynamic>{...map};
          final targetStreamKey =
              CoreConfigGuard.foldedKeyOf(outbound, 'streamsettings') ??
              'streamSettings';
          final rawStream = outbound[targetStreamKey];
          final stream = rawStream is Map
              ? Map<String, dynamic>.from(rawStream)
              : <String, dynamic>{};
          final targetSockoptKey =
              CoreConfigGuard.foldedKeyOf(stream, 'sockopt') ?? 'sockopt';
          final rawSockopt = stream[targetSockoptKey];
          final sockopt = rawSockopt is Map
              ? Map<String, dynamic>.from(rawSockopt)
              : <String, dynamic>{};
          final strategyKey = CoreConfigGuard.foldedKeyOf(
            sockopt,
            'domainstrategy',
          );
          final existingStrategy = strategyKey == null
              ? ''
              : (sockopt[strategyKey]?.toString().trim() ?? '');
          if (existingStrategy.isEmpty) {
            sockopt[strategyKey ?? 'domainStrategy'] = 'ForceIPv4';
            stream[targetSockoptKey] = sockopt;
            outbound[targetStreamKey] = stream;
            outbounds[i] = outbound;
          }
        }
      }
    }
    if (tunClosesIpv6 && interceptDns) {
      final outbounds = config['outbounds'] as List;
      for (var i = 0; i < outbounds.length; i++) {
        final o = outbounds[i];
        if (o is Map) {
          final map = o.cast<String, dynamic>();
          final tagKey = CoreConfigGuard.foldedKeyOf(map, 'tag');
          final protoKey = CoreConfigGuard.foldedKeyOf(map, 'protocol');
          final oTag = tagKey != null ? map[tagKey]?.toString().trim() : null;
          final oProto = protoKey != null
              ? map[protoKey]?.toString().toLowerCase()
              : null;
          if (oTag != dnsOutTag || oTag == _customDnsTag || oProto != 'dns') {
            continue;
          }
          final outbound = <String, dynamic>{
            for (final kv in map.entries) kv.key.toString(): kv.value,
          };
          final settingsKey =
              CoreConfigGuard.foldedKeyOf(outbound, 'settings') ?? 'settings';
          outbound[settingsKey] = _mergeDnsOutboundBlockIpv6(
            outbound[settingsKey],
          );
          outbounds[i] = outbound;
        }
      }
    }
    if (resolvesForIpRules) {
      final defaultTag =
          finalTag == custom.primaryOutboundTag &&
              providerExit?['outboundTag'] != null
          ? providerExit!['outboundTag']!
          : finalTag;
      final outbounds = [...config['outbounds'] as List];
      final index = outbounds.indexWhere(
        (o) =>
            o is Map &&
            CoreConfigGuard.foldedKeyOf(
                  o.cast<String, dynamic>(),
                  'tag',
                ) !=
                null &&
            o[CoreConfigGuard.foldedKeyOf(
                  o.cast<String, dynamic>(),
                  'tag',
                )!] ==
                defaultTag,
      );
      if (index > 0) outbounds.insert(0, outbounds.removeAt(index));
      config['outbounds'] = outbounds;
    }
    return config;
  }

  static bool _dnsHasServerTag(Map<String, dynamic> dns, String tag) {
    final servers = dns['servers'];
    if (servers is! List) return false;
    return servers.any((s) => s is Map && s['tag'] == tag);
  }

  static bool _dnsUsesFakeIp(Map<String, dynamic> dns) {
    final servers = dns['servers'];
    if (servers is! List) return false;
    return servers.any((server) {
      final address = switch (server) {
        String s => s,
        Map<Object?, Object?> m => m['address']?.toString() ?? '',
        _ => '',
      };
      return address.trim().toLowerCase() == 'fakedns';
    });
  }

  // localhost, fakedns и +local идут мимо роутинга, всё остальное через него
  static bool _dnsGoesThroughRouting(Map<String, dynamic> dns) {
    final servers = dns['servers'];
    if (servers is! List) return false;
    for (final server in servers) {
      final address = switch (server) {
        String s => s,
        Map<Object?, Object?> m => m['address']?.toString() ?? '',
        _ => '',
      }.trim().toLowerCase();
      if (address.isEmpty) continue;
      if (address == 'localhost' || address == 'fakedns') continue;
      final scheme = RegExp(r'^([a-z][a-z0-9.+-]*)://').firstMatch(address);
      if (scheme != null) {
        final name = scheme.group(1)!;
        if (name.endsWith('+local') || name == 'dhcp') continue;
      }
      return true;
    }
    return false;
  }

  // тот же порядок, что в _wrapConfig, иначе правило вело бы себя по-разному в зависимости от типа сервера
  static List<Map<String, dynamic>> _customUserRules(
    AppSettings settings, {
    required String directTag,
    required String proxyTag,
    required String blockTag,
    List<RouteServerOutbound> routeServers = const [],
    List<RouteAppRules> appRoutes = const [],
    bool macos = false,
  }) {
    final rules = <Map<String, dynamic>>[];
    Map<String, dynamic> rule(String tag, Map<String, dynamic> fields) => {
      'type': 'field',
      'ruleTag': tag,
      ...fields,
    };
    final appTarget = _appRouteTarget(
      proxyTag: proxyTag,
      directTag: directTag,
      blockTag: blockTag,
    );
    final appBlock = [
      for (final r in appRoutes)
        if (!r.forAllApps && r.target == RouteTarget.block) r,
    ];
    final appOther = [
      for (final r in appRoutes)
        if (!r.forAllApps && r.target != RouteTarget.block) r,
    ];
    List<Map<String, dynamic>> protocol(RouteTarget target) => _appRouteRules(
      [
        for (final r in appRoutes)
          if (r.forAllApps && !r.ownOrder && r.target == target) r,
      ],
      appTarget,
      rule,
      macos: macos,
    );

    void addGroup(String source, String outboundTag, String tagPrefix) {
      final split = splitDomainsAndIps(_parseRuleList(source));
      final geo = splitGeoipTokens(split.ips);
      final domains = _normalizeDomains(split.domains);
      final ips = geo.plainIps
          .where((e) => !e.trim().toLowerCase().startsWith('geoip:'))
          .toList();

      if (domains.isNotEmpty) {
        rules.add({
          'type': 'field',
          'ruleTag': '$tagPrefix-domains',
          'domain': domains,
          'outboundTag': outboundTag,
        });
      }
      if (geo.geoipCodes.isNotEmpty) {
        rules.add({
          'type': 'field',
          'ruleTag': '$tagPrefix-geoip',
          'ip': geo.geoipCodes.map((c) => 'geoip:$c').toList(),
          'outboundTag': outboundTag,
        });
      }
      if (ips.isNotEmpty) {
        rules.add({
          'type': 'field',
          'ruleTag': '$tagPrefix-ips',
          'ip': ips,
          'outboundTag': outboundTag,
        });
      }
    }

    addGroup(settings.blockedRules, blockTag, 'user-block');
    rules
      ..addAll(_appRouteRules(appBlock, appTarget, rule, macos: macos))
      ..addAll(protocol(RouteTarget.block));
    rules.addAll(
      _lanRules(
        explicitLanRoutes(
          apps: appRoutes,
          servers: routeServers,
          direct: settings.directRules,
          proxy: settings.proxyRules,
          parse: _parseRuleList,
        ),
        appTarget,
        rule,
        macos: macos,
      ),
    );
    if (appOther.isNotEmpty) {
      rules.add(
        rule('app-private', {
          'ip': [...kBasePrivateRanges],
          'outboundTag': directTag,
        }),
      );
      rules.addAll(_appRouteRules(appOther, appTarget, rule, macos: macos));
    }
    rules.addAll(protocol(RouteTarget.direct));
    addGroup(settings.directRules, directTag, 'user-direct');
    rules.add(
      rule('user-direct-private', {
        'ip': [...kBasePrivateRanges],
        'outboundTag': directTag,
      }),
    );
    rules
      ..addAll(
        _appRouteRules(_placedRoutes(appRoutes), appTarget, rule, macos: macos),
      )
      ..addAll(protocol(RouteTarget.server))
      ..addAll(_routeServerRules(routeServers, rule))
      ..addAll(protocol(RouteTarget.vpn));
    addGroup(settings.proxyRules, proxyTag, 'user-proxy');
    return rules;
  }

  static String? _existingOutboundTag(
    CustomXrayConfig custom,
    String protocol,
  ) {
    final outboundsKey = CoreConfigGuard.foldedKeyOf(custom.json, 'outbounds');
    final outbounds = outboundsKey != null ? custom.json[outboundsKey] : null;
    if (outbounds is! List) return null;
    final aliases = switch (protocol) {
      'freedom' => const {'freedom', 'direct'},
      'blackhole' => const {'blackhole', 'block'},
      _ => {protocol},
    };
    for (final item in outbounds) {
      if (item is! Map) continue;
      final map = item.cast<String, dynamic>();
      final protoKey = CoreConfigGuard.foldedKeyOf(map, 'protocol');
      final itemProto = protoKey != null
          ? map[protoKey]?.toString().toLowerCase()
          : null;
      if (!aliases.contains(itemProto)) continue;
      final tagKey = CoreConfigGuard.foldedKeyOf(map, 'tag');
      final tag = tagKey != null ? map[tagKey]?.toString().trim() ?? '' : '';
      if (tag.isEmpty) continue;
      if (protocol == 'freedom' && _hasCustomFreedomBehavior(map)) {
        continue;
      }
      if (protocol == 'dns' && _hasCustomDnsOutboundBehavior(map)) {
        continue;
      }
      return tag;
    }
    return null;
  }

  static bool _hasCustomFreedomBehavior(Map<String, dynamic> outbound) {
    for (final key in const ['sendthrough', 'proxysettings']) {
      if (CoreConfigGuard.foldedKeyOf(outbound, key) != null) return true;
    }
    if (CustomXrayConfig.hasDialerProxy(outbound)) return true;
    final streamKey = CoreConfigGuard.foldedKeyOf(outbound, 'streamsettings');
    final stream = streamKey != null ? outbound[streamKey] : null;
    if (stream is Map) {
      final fmKey = CoreConfigGuard.foldedKeyOf(
        stream.cast<String, dynamic>(),
        'finalmask',
      );
      if (fmKey != null && stream[fmKey] != null) return true;
    }
    final settingsKey = CoreConfigGuard.foldedKeyOf(outbound, 'settings');
    final settings = settingsKey != null ? outbound[settingsKey] : null;
    if (settings is Map) {
      for (final key in const [
        'fragment',
        'redirect',
        'noises',
        'noise',
        'proxyprotocol',
        'firewall',
        'finalrules',
        'ipsblocked',
      ]) {
        final found = CoreConfigGuard.foldedKeyOf(
          settings.cast<String, dynamic>(),
          key,
        );
        if (found != null && settings[found] != null) return true;
      }
    }
    return false;
  }

  static bool _hasCustomDnsOutboundBehavior(Map<String, dynamic> outbound) {
    final settingsKey = CoreConfigGuard.foldedKeyOf(outbound, 'settings');
    final settings = settingsKey != null ? outbound[settingsKey] : null;
    if (settings is! Map) return false;
    final map = settings.cast<String, dynamic>();
    for (final key in const [
      'address',
      'port',
      'rewriteaddress',
      'rewriteport',
      'rewritenetwork',
      'nonipquery',
      'blocktypes',
    ]) {
      final found = CoreConfigGuard.foldedKeyOf(map, key);
      if (found != null && map[found] != null) return true;
    }
    // direct в proxy/dns шлёт запрос на адрес из пакета, а 172.19.0.2 живёт только внутри TUN
    final rulesKey = CoreConfigGuard.foldedKeyOf(map, 'rules');
    final rules = rulesKey != null ? map[rulesKey] : null;
    if (rules is! List) return false;
    return rules.whereType<Map<dynamic, dynamic>>().any((raw) {
      final rule = raw.cast<String, dynamic>();
      final actionKey = CoreConfigGuard.foldedKeyOf(rule, 'action');
      return actionKey != null &&
          rule[actionKey]?.toString().toLowerCase() == 'direct';
    });
  }

  // иначе авторское правило могло увести пробу напрямую, и пинг мерил бы не сервер
  static List<Map<String, dynamic>> _customPingRules({
    required String serverAddress,
    required String originalAddress,
    List<String> extraAddresses = const [],
    required String proxyTag,
  }) {
    final rules = <Map<String, dynamic>>[];
    final addedIps = <String>{};
    final addedDomains = <String>{};
    final isServerIp = serverAddress.isNotEmpty && _isIpLiteral(serverAddress);
    if (isServerIp && addedIps.add(serverAddress)) {
      rules.add({
        'type': 'field',
        'ip': [serverAddress],
        'outboundTag': _pingDirectTag,
      });
    }
    if (originalAddress.isNotEmpty) {
      if (!_isIpLiteral(originalAddress)) {
        if (addedDomains.add(originalAddress)) {
          rules.add({
            'type': 'field',
            'domain': ['full:$originalAddress'],
            'outboundTag': _pingDirectTag,
          });
        }
      } else if (!isServerIp && addedIps.add(originalAddress)) {
        rules.add({
          'type': 'field',
          'ip': [originalAddress],
          'outboundTag': _pingDirectTag,
        });
      }
    }
    for (final raw in extraAddresses) {
      final addr = raw.trim();
      if (addr.isEmpty) continue;
      if (_isIpLiteral(addr)) {
        if (addedIps.add(addr)) {
          rules.add({
            'type': 'field',
            'ip': [addr],
            'outboundTag': _pingDirectTag,
          });
        }
      } else if (addedDomains.add(addr)) {
        rules.add({
          'type': 'field',
          'domain': ['full:$addr'],
          'outboundTag': _pingDirectTag,
        });
      }
    }
    rules.add({
      'type': 'field',
      'ip': [
        '0.0.0.0/8',
        '10.0.0.0/8',
        '127.0.0.0/8',
        '172.16.0.0/12',
        '192.168.0.0/16',
        '::1/128',
        'fc00::/7',
        'fe80::/10',
      ],
      'outboundTag': _pingDirectTag,
    });
    rules.add({'type': 'field', 'outboundTag': proxyTag, 'network': 'tcp,udp'});
    return rules;
  }

  // extra у xray замещает весь блок XHTTP, от внешнего остаются host, path и mode
  static ({
    Map<String, dynamic>? extra,
    String extractedHost,
    String extractedPath,
    String extractedMode,
  })
  _xhttpExtra(String raw, String paddingBytes) {
    Map<String, dynamic>? extra;
    var extractedHost = '';
    var extractedPath = '';
    var extractedMode = '';
    var headerHost = '';
    final trimmed = raw.trim();
    if (trimmed.isNotEmpty) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          extra = Map<String, dynamic>.from(decoded);
          CoreConfigGuard.stripXrayDeniedKeys(extra, asciiKeysOnly: true);
          final rawHost = extra['host'];
          if (rawHost is String) {
            extractedHost = rawHost.trim();
            extra.remove('host');
          }
          final rawPath = extra['path'];
          if (rawPath is String) {
            extractedPath = rawPath.trim();
            extra.remove('path');
          }
          final rawMode = extra['mode'];
          if (rawMode is String) {
            extractedMode = rawMode.trim();
            extra.remove('mode');
          }
          final headers = extra['headers'];
          if (headers is Map) {
            final hostKeys = [
              for (final k in headers.keys)
                if (k.toString().toLowerCase() == 'host') k,
            ];
            if (hostKeys.isNotEmpty &&
                hostKeys.every((k) => headers[k] is String)) {
              headerHost = (headers[hostKeys.first] as String).trim();
              final copyHeaders = Map<String, dynamic>.from(headers);
              for (final k in hostKeys) {
                copyHeaders.remove(k.toString());
              }
              if (copyHeaders.isEmpty) {
                extra.remove('headers');
              } else {
                extra['headers'] = copyHeaders;
              }
            }
          }
          if (extractedHost.isEmpty && headerHost.isNotEmpty) {
            extractedHost = headerHost;
          }
        }
      } on FormatException {
        // битый extra: сервер без паддинга лучше, чем не добавившийся
      }
    }
    final padding = paddingBytes.trim();
    if (padding.isNotEmpty) {
      extra ??= <String, dynamic>{};
      extra.putIfAbsent('xPaddingBytes', () => padding);
    }
    final download = extra?['downloadSettings'];
    if (download is Map) {
      final dlMap = Map<String, dynamic>.from(download);
      _fillDownloadFingerprint(dlMap);
      migrateDeprecatedStreamFields(dlMap);
      extra!['downloadSettings'] = dlMap;
    }
    return (
      extra: (extra == null || extra.isEmpty) ? null : extra,
      extractedHost: extractedHost,
      extractedPath: extractedPath,
      extractedMode: extractedMode,
    );
  }

  // у downloadSettings своё TLS-соединение, без отпечатка ядро представилось бы Chrome
  static void _fillDownloadFingerprint(Map<String, dynamic> download) {
    final key = switch (download['security']?.toString().trim().toLowerCase()) {
      'tls' => 'tlsSettings',
      'reality' => 'realitySettings',
      _ => null,
    };
    if (key == null) return;
    download['security'] = key == 'tlsSettings' ? 'tls' : 'reality';
    final settings = download[key] is Map
        ? Map<String, dynamic>.from(download[key] as Map)
        : <String, dynamic>{};
    if ((settings['fingerprint']?.toString().trim() ?? '').isEmpty) {
      settings['fingerprint'] = defaultTlsFingerprint;
    }
    if (key == 'tlsSettings') {
      final dlPin = settings['pinnedPeerCertSha256']?.toString() ?? '';
      if (dlPin.trim().isNotEmpty) {
        settings['pinnedPeerCertSha256'] = ProxyLink.normalizeCertSha256PinsCsv(
          dlPin,
        );
      }
      final dlEch = settings['echConfigList']?.toString() ?? '';
      if (dlEch.trim().isNotEmpty) {
        settings['echConfigList'] = _normalizeEchValue(dlEch);
      }
    } else {
      for (final rKey in const ['publicKey', 'password', 'mldsa65Verify']) {
        final rv = settings[rKey];
        if (rv is String && rv.trim().isNotEmpty) {
          settings[rKey] = _normalizeRealityBase64(rv);
        }
      }
    }
    download[key] = settings;
  }

  // ed ядро читает только из пути (WebSocketConfig.Build), ссылки несут его и так, и так
  static String _pathWithEarlyData(String path, String ed) {
    final size = int.tryParse(ed.trim());
    if (size == null || size <= 0) return path;
    if (path.contains('ed=')) return path;
    return path.contains('?') ? '$path&ed=$size' : '$path?ed=$size';
  }

  // с xray 26.12 mux живёт в settings.multiplex и есть только у vless и vmess;
  // XHTTP мультиплексирует сам через xmux
  static void _applyMux(Map<String, dynamic> outbound, XrayCoreSettings core) {
    final mux = core.buildMuxMap();
    if (mux == null) return;
    const muxable = {'vless', 'vmess'};
    if (!muxable.contains(outbound['protocol']?.toString())) return;
    final stream = outbound['streamSettings'];
    final network = stream is Map<String, dynamic>
        ? stream['network']?.toString()
        : null;
    if (network == 'xhttp' || network == 'splithttp') return;

    // vision-сервер пускает в mux только UDP и рвёт пачку с TCP (proxy/vless/inbound/inbound.go)
    if (_hasVisionFlow(outbound)) mux['maxInnerConns'] = 0;
    final settings = outbound['settings'] is Map
        ? Map<String, dynamic>.from(outbound['settings'] as Map)
        : <String, dynamic>{};
    settings['multiplex'] = mux;
    outbound['settings'] = settings;
  }

  static bool _hasVisionFlow(Map<String, dynamic> outbound) {
    final settings = outbound['settings'];
    if (settings is! Map) return false;
    return (settings['flow']?.toString().trim() ?? '').startsWith(
      'xtls-rprx-vision',
    );
  }

  static void _applyXrayStreamExtras(
    Map<String, dynamic> outbound,
    XrayCoreSettings core,
  ) {
    final stream = outbound['streamSettings'];
    if (stream is! Map<String, dynamic>) return;
    final network = stream['network']?.toString() ?? '';
    if (network != 'xhttp' && network != 'splithttp') return;

    final xmux = core.buildXmuxMap();
    if (xmux == null) return;

    final xhttp = Map<String, dynamic>.from(
      (stream['xhttpSettings'] as Map<String, dynamic>?) ?? {},
    );
    final extra = Map<String, dynamic>.from(
      (xhttp['extra'] as Map<String, dynamic>?) ?? {},
    );
    extra['xmux'] = xmux;
    xhttp['extra'] = extra;
    stream['xhttpSettings'] = xhttp;
  }

  static Map<String, dynamic> _buildVlessOutbound(
    Uri uri,
    String Function(String, [String]) getParam,
    String address,
    int port,
    Map<String, dynamic> streamSettings,
  ) {
    final uuid = _decodedUserInfo(uri);
    if (uuid.isEmpty) {
      throw ArgumentError('VLESS requires UUID in userInfo');
    }

    final flow = getParam('flow');
    final encryption = getParam('encryption', 'none').trim().isEmpty
        ? 'none'
        : getParam('encryption', 'none').trim();

    return {
      'tag': 'proxy',
      'protocol': 'vless',
      'settings': {
        'address': address,
        'port': port,
        'id': uuid,
        'encryption': encryption,
        if (flow.isNotEmpty) 'flow': flow,
        'level': 0,
      },
      'streamSettings': _buildStreamSettings(getParam, address, streamSettings),
    };
  }

  static Map<String, dynamic> _buildVmessOutbound(
    Uri uri,
    Map<String, dynamic>? vmessConfig,
    String Function(String, [String]) getParam,
    String address,
    int port,
    Map<String, dynamic> streamSettings,
  ) {
    final uuid = (vmessConfig?['id']?.toString() ?? _decodedUserInfo(uri))
        .trim();
    if (uuid.isEmpty) {
      throw ArgumentError('VMess requires id in payload');
    }

    String nonEmptyField(Object? v) => v?.toString().trim() ?? '';
    final cfgSecurity = nonEmptyField(vmessConfig?['security']);
    final cfgScy = nonEmptyField(vmessConfig?['scy']);
    // у AEAD-ссылки шифр в encryption, так его читает и mihomo
    final vmessSecurity = cfgSecurity.isNotEmpty
        ? cfgSecurity
        : (cfgScy.isNotEmpty
              ? cfgScy
              : (vmessConfig == null
                    ? getParam('encryption', 'auto')
                    : 'auto'));
    final cfgFlow = nonEmptyField(vmessConfig?['flow']);
    final flow = cfgFlow.isNotEmpty ? cfgFlow : getParam('flow');

    return {
      'tag': 'proxy',
      'protocol': 'vmess',
      'settings': {
        'address': address,
        'port': port,
        'id': uuid,
        'security': vmessSecurity,
        'level': 0,
        if (flow.isNotEmpty) 'flow': flow,
      },
      'streamSettings': _buildStreamSettings(
        vmessConfig != null ? _vmessStreamParams(vmessConfig) : getParam,
        address,
        streamSettings,
      ),
    };
  }

  // type в json задаёт заголовок маскировки, транспорт лежит в net, а security бывает шифром;
  // имя gRPC-сервиса и seed mKCP v2rayN кладёт в path
  static String Function(String, [String]) _vmessStreamParams(
    Map<String, dynamic>? cfg,
  ) {
    String raw(String key) {
      final value = cfg?[key];
      if (value == null) return '';
      // extra приезжает вложенным объектом, а дальше его ждёт jsonDecode
      return (value is Map || value is List)
          ? jsonEncode(value)
          : value.toString().trim();
    }

    return (String key, [String def = '']) {
      final value = switch (key) {
        'type' => raw('net').trim().toLowerCase(),
        'headerType' => raw('type').trim().toLowerCase(),
        'security' => raw('tls').trim().toLowerCase() == 'tls' ? 'tls' : '',
        'serviceName' => raw('path'),
        'seed' =>
          const {'kcp', 'mkcp'}.contains(raw('net').trim().toLowerCase())
              ? raw('path')
              : raw('seed'),
        _ => raw(key),
      };
      return value.isEmpty ? def : value;
    };
  }

  // пароль в ссылке закодирован (p%40ss), без декода в ядро уехал бы как есть
  static String _decodedUserInfo(Uri uri) => _unescaped(uri.userInfo);

  static String _unescaped(String raw) {
    try {
      return Uri.decodeComponent(raw);
    } catch (_) {
      return raw;
    }
  }

  static Map<String, dynamic> _buildTrojanOutbound(
    Uri uri,
    String Function(String, [String]) getParam,
    Map<String, dynamic>? vmessConfig,
    String address,
    int port,
    Map<String, dynamic> streamSettings,
  ) {
    final password = vmessConfig != null
        ? (vmessConfig['id']?.toString() ?? '')
        : _decodedUserInfo(uri);
    if (password.isEmpty) {
      throw ArgumentError('Trojan requires password in userInfo');
    }

    final email = getParam('email');

    // trojan без TLS не бывает, а security=none ссылки пишут копипастой, поэтому слушаем только reality
    String stream(String key, [String def = '']) {
      if (key != 'security') return getParam(key, def);
      return getParam('security').trim().toLowerCase() == 'reality'
          ? 'reality'
          : 'tls';
    }

    _buildStreamSettings(
      stream,
      address,
      streamSettings,
      defaultSecurity: 'tls',
      sniFallback: getParam('peer', getParam('host', address)),
    );

    return {
      'tag': 'proxy',
      'protocol': 'trojan',
      'settings': {
        'address': address,
        'port': port,
        'password': password,
        if (email.isNotEmpty) 'email': email,
        'level': 0,
      },
      'streamSettings': streamSettings,
    };
  }

  static Map<String, dynamic> _buildShadowsocksOutbound(
    Uri uri,
    String Function(String, [String]) getParam,
    String address,
    int port,
  ) {
    // sip002: ss://base64(method:password@host:port) или ss://method:password@host:port
    // также бывает ss://base64(method:password)@host:port
    final withoutScheme = uri.toString().replaceFirst('ss://', '').trim();
    final hashIdx = withoutScheme.indexOf('#');
    final beforeHash = hashIdx >= 0
        ? withoutScheme.substring(0, hashIdx)
        : withoutScheme;
    final queryIdx = beforeHash.indexOf('?');
    final core = queryIdx >= 0 ? beforeHash.substring(0, queryIdx) : beforeHash;
    final atIdx = core.lastIndexOf('@');

    String method;
    String password;

    if (atIdx < 0) {
      throw ArgumentError('Shadowsocks requires userInfo with method:password');
    }

    final userInfo = core.substring(0, atIdx);

    // без base64 метод и пароль по SIP002 обязаны быть в percent-кодировке, у ключей 2022 там + / =
    if (userInfo.contains(':')) {
      final splitIdx = userInfo.indexOf(':');
      method = _unescaped(userInfo.substring(0, splitIdx));
      password = _unescaped(userInfo.substring(splitIdx + 1));
    } else {
      final decoded = _decodeBase64UrlCompat(_unescaped(userInfo));
      final splitIdx = decoded.indexOf(':');
      if (splitIdx <= 0 || splitIdx >= decoded.length - 1) {
        throw ArgumentError('Invalid Shadowsocks userInfo format');
      }
      method = decoded.substring(0, splitIdx);
      password = decoded.substring(splitIdx + 1);
    }

    final email = getParam('email');
    final finalmask = _finalmaskFromLink(getParam('fm'));

    // uot и UoTVersion у shadowsocks в xray 26 нет, ядро их выбрасывало. UDP внутри TCP умеет только mihomo
    return {
      'tag': 'proxy',
      'protocol': 'shadowsocks',
      'settings': {
        'address': address,
        'port': port,
        'method': method,
        'password': password,
        if (email.isNotEmpty) 'email': email,
        'level': 0,
      },
      'streamSettings': <String, dynamic>{
        'network': 'tcp',
        'finalmask': ?finalmask,
      },
    };
  }

  static Map<String, dynamic> _buildHysteriaOutbound(
    Uri uri,
    String rawLink,
    String Function(String, [String]) getParam,
    String address,
    int port,
    Map<String, dynamic> streamSettings,
  ) {
    var auth = getParam('auth', getParam('password', '')).trim();
    if (auth.isEmpty && uri.userInfo.isNotEmpty) {
      auth = _decodedUserInfo(uri).trim();
    }
    if (auth.isEmpty) {
      throw ArgumentError(
        'Hysteria requires auth/password in URI (query or userInfo)',
      );
    }

    final udpIdleTimeout = int.tryParse(getParam('udpIdleTimeout', '60')) ?? 60;

    // из исходной ссылки: список портов из адреса при разборе уже вынули
    final hyParams = HysteriaLinkParams.fromConfig(rawLink);
    final sni = getParam(
      'sni',
      hyParams.sni.isNotEmpty ? hyParams.sni : address,
    );
    // схема hysteria:// одна на обе версии, первая собиралась бы как вторая
    final version = int.tryParse(getParam('version', '2')) ?? 2;
    if (version != 2 || HysteriaLinkParams.isV1(uri.toString())) {
      throw ArgumentError(
        'Hysteria v1 is not supported. Use a hysteria2:// or hy2:// link.',
      );
    }

    final alpnRaw = getParam('alpn', hyParams.alpn);
    final alpnForTls = alpnRaw.isNotEmpty ? alpnRaw : 'h3';

    // в xray 26 нет отдельного quic, у hysteria свой network
    streamSettings['network'] = 'hysteria';
    streamSettings['security'] = 'tls';
    streamSettings['tlsSettings'] = _tlsClientSettings(
      serverName: sni,
      network: 'hysteria',
      fingerprint: getParam('fp', ''),
      alpnQuery: alpnForTls,
      echConfigList: getParam('ech'),
      pinnedPeerCertSha256: hyParams.pinSha256.isNotEmpty
          ? hyParams.pinSha256
          : getParam('pinSHA256', getParam('pcs')),
      verifyPeerCertByName: getParam('vcn'),
    );

    streamSettings['hysteriaSettings'] = <String, dynamic>{
      'version': version,
      'auth': auth,
      'udpIdleTimeout': udpIdleTimeout,
    };

    // полоса в xray 26 живёт в finalmask.quicParams, а перебор портов стал маской udphop в finalmask.udp
    final quicParams = <String, dynamic>{};
    final up = HysteriaLinkParams.formatBandwidth(getParam('up', hyParams.up));
    final down = HysteriaLinkParams.formatBandwidth(
      getParam('down', hyParams.down),
    );
    if (up != null) quicParams['brutalUp'] = up;
    if (down != null) quicParams['brutalDown'] = down;

    final finalmask =
        _finalmaskFromLink(getParam('fm')) ??
        hyParams.buildFinalmask() ??
        <String, dynamic>{};
    final mport = getParam('mport', hyParams.mport);
    if (mport.isNotEmpty) {
      finalmask['udp'] = [
        ...((finalmask['udp'] as List?) ?? const []),
        {
          'type': 'udphop',
          'settings': <String, dynamic>{
            'mode': 'intervallocal,intervalremote',
            'remotePorts': mport,
            'interval': ?_hopInterval(
              getParam('hop-interval', hyParams.hopInterval),
            ),
          },
        },
      ];
    }
    if (quicParams.isNotEmpty) finalmask['quicParams'] = quicParams;
    if (finalmask.isNotEmpty) streamSettings['finalmask'] = finalmask;

    return {
      'tag': 'proxy',
      'protocol': 'hysteria',
      'settings': {'address': address, 'port': port, 'version': version},
      'streamSettings': streamSettings,
    };
  }

  // меньше 5 с xray не принимает и роняет конфиг, mihomo поднимает до 5, делаем так же
  static String? _hopInterval(String raw) {
    final match = RegExp(
      r'^\s*(\d+)\s*[sS]?\s*(?:-\s*(\d+)\s*[sS]?\s*)?$',
    ).firstMatch(raw);
    if (match == null) return null;
    int? atLeast5(String? value) {
      final seconds = int.tryParse(value ?? '');
      if (seconds == null) return null;
      return seconds < 5 ? 5 : seconds;
    }

    final from = atLeast5(match.group(1));
    if (from == null) return null;
    final to = atLeast5(match.group(2)) ?? from;
    return to > from ? '$from-$to' : '$from';
  }

  // у trojan TLS подразумевается, а имя от адреса, а не от host, как и в mihomo-генераторе
  static Map<String, dynamic> _buildStreamSettings(
    String Function(String, [String]) getParam,
    String address,
    Map<String, dynamic> existing, {
    String defaultSecurity = 'none',
    String? sniFallback,
  }) {
    final type = getParam('type', 'tcp').trim().toLowerCase();
    final security = getParam('security', defaultSecurity).trim().toLowerCase();
    final sni = getParam('sni', sniFallback ?? getParam('host', address));

    final stream = existing;
    stream['network'] = type;
    stream['security'] = security;

    if (security == 'tls') {
      stream['tlsSettings'] = _tlsClientSettings(
        serverName: sni,
        network: type,
        fingerprint: getParam('fp', ''),
        alpnQuery: getParam('alpn'),
        echConfigList: getParam('ech'),
        pinnedPeerCertSha256: getParam('pcs'),
        verifyPeerCertByName: getParam('vcn'),
      );
    } else if (security == 'reality') {
      final rfp = getParam('fp', '').trim();
      final pqv = _normalizeRealityBase64(getParam('pqv'));
      stream['realitySettings'] = {
        'show': false,
        'fingerprint': rfp.isNotEmpty ? rfp : defaultTlsFingerprint,
        'serverName': sni,
        'publicKey': _normalizeRealityBase64(getParam('pbk')),
        'shortId': getParam('sid'),
        'spiderX': getParam('spx'),
        if (pqv.isNotEmpty) 'mldsa65Verify': pqv,
      };
    }

    // порядок масок xray перевернул между 26.3 и 26.7, две маски сервера на 26.3 прочтутся наоборот
    final finalmask = _finalmaskFromLink(getParam('fm'));
    if (finalmask != null) stream['finalmask'] = finalmask;

    switch (type) {
      case 'ws':
        // host полем: заголовок Host ядро объявило к удалению и само переносит его сюда
        stream['wsSettings'] = {
          'path': _pathWithEarlyData(getParam('path', '/'), getParam('ed')),
          'host': getParam('host', sni),
        };
      case 'grpc':
        // без authority ядро подставит адрес узла, и сервер за общим фронтом ответит 404
        final authority = getParam('authority');
        stream['grpcSettings'] = {
          'serviceName': getParam('serviceName'),
          'multiMode': getParam('mode').trim().toLowerCase() == 'multi',
          if (authority.isNotEmpty) 'authority': authority,
        };
      case 'xhttp':
      case 'splithttp':
        final extraResult = _xhttpExtra(
          getParam('extra'),
          getParam('x_padding_bytes', getParam('xPaddingBytes')),
        );
        final host = getParam('host');
        final effectiveHost = host.isNotEmpty
            ? host
            : (extraResult.extractedHost.isNotEmpty
                  ? extraResult.extractedHost
                  : sni);
        final queryPath = getParam('path');
        final effectivePath = queryPath.isNotEmpty
            ? queryPath
            : (extraResult.extractedPath.isNotEmpty
                  ? extraResult.extractedPath
                  : '/');
        final queryMode = getParam('mode');
        final effectiveMode = queryMode.isNotEmpty
            ? queryMode
            : extraResult.extractedMode;
        stream['xhttpSettings'] = {
          'path': effectivePath,
          'host': effectiveHost,
          if (effectiveMode.isNotEmpty) 'mode': effectiveMode,
          'extra': ?extraResult.extra,
        };
      case 'httpupgrade':
        stream['httpupgradeSettings'] = {
          'path': _pathWithEarlyData(getParam('path', '/'), getParam('ed')),
          'host': getParam('host', sni),
        };
      case 'kcp' || 'mkcp':
        final kcp = <String, dynamic>{
          'mtu': ?_intInRange(getParam('mtu'), 21, 65535),
          'tti': ?_intInRange(getParam('tti'), 10, 1000),
        };
        if (kcp.isNotEmpty) stream['kcpSettings'] = kcp;
        if (finalmask == null) {
          final masks = _legacyKcpMasks(
            getParam('headerType'),
            getParam('seed'),
          );
          if (masks != null) stream['finalmask'] = {'udp': masks};
        }
      case 'tcp' || 'raw':
        if (getParam('headerType').trim().toLowerCase() == 'http') {
          // пустой список путей ядро поймёт как запрос без пути, а по умолчанию у него /
          final path = getParam('path');
          final method = getParam('method');
          stream['tcpSettings'] = {
            'header': {
              'type': 'http',
              'request': {
                if (method.isNotEmpty) 'method': method,
                if (path.isNotEmpty) 'path': [path],
                'headers': {
                  'Host': [getParam('host', address)],
                },
              },
            },
          };
        }
    }
    return stream;
  }

  static Map<String, dynamic>? _finalmaskFromLink(String raw) {
    if (raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> && decoded.isNotEmpty
          ? decoded
          : null;
    } on FormatException {
      return null;
    }
  }

  // xray 26 снял headerType и seed из kcpSettings, и прежний протокол на проводе описывает маска mkcp-legacy;
  // заголовок последним, ближе к сети, сочетание проверено трафиком против xray 25.12.8
  static List<Map<String, dynamic>>? _legacyKcpMasks(
    String header,
    String seed,
  ) {
    var h = header.trim().toLowerCase();
    final s = seed.trim();
    if (h.isEmpty && s.isEmpty) return null;
    // у старых ядер этот заголовок звался wechat-video
    if (h == 'wechat-video') h = 'wechat';
    final withHeader = h.isNotEmpty && h != 'none';
    if (withHeader && !_mkcpHeaders.contains(h)) {
      throw ArgumentError('mKCP header "$header" is not known to the core');
    }
    return [
      {
        'type': 'mkcp-legacy',
        if (s.isNotEmpty) 'settings': {'value': s},
      },
      if (withHeader)
        {
          'type': 'mkcp-legacy',
          'settings': {'header': h},
        },
    ];
  }

  // с другими именами ядро роняет конфиг
  static const _mkcpHeaders = {
    'dns',
    'dtls',
    'srtp',
    'utp',
    'wechat',
    'wireguard',
  };

  // вне границ mtu и tti xray роняет весь конфиг
  static int? _intInRange(String raw, int min, int max) {
    final value = int.tryParse(raw.trim());
    return value != null && value >= min && value <= max ? value : null;
  }

  static Map<String, dynamic> _wrapConfig(
    List<Map<String, dynamic>> proxyOutbounds,
    AppSettings settings,
    String serverAddress,
    int serverPort, {
    String? originalServerAddress,
    List<String> extraServerAddresses = const [],
    int? pingSocksPort,
    bool pingHttpInbound = false,
    bool localInboundsNoAuth = false,
    bool nativeTunInbound = false,
    bool tunPassesIpv6 = false,
    bool tunClosesIpv6 = false,
    DesktopTunOptions? desktopTun,
    bool macos = false,
    List<RouteServerOutbound> routeServers = const [],
    List<RouteAppRules> appRoutes = const [],
    OwnerGuard ownerGuard = OwnerGuard.off,
  }) {
    originalServerAddress ??= serverAddress;
    final isPingMode = pingSocksPort != null;
    // пинг меряет один сервер, маршрутам там места нет
    final routes = isPingMode ? const <RouteServerOutbound>[] : routeServers;
    final apps = isPingMode
        ? const <RouteAppRules>[]
        : _appRoutesForInbound(appRoutes, nativeTunInbound: nativeTunInbound);
    final appBlock = [
      for (final r in apps)
        if (!r.forAllApps && r.target == RouteTarget.block) r,
    ];
    final appOther = [
      for (final r in apps)
        if (!r.forAllApps && r.target != RouteTarget.block) r,
    ];
    final appTarget = _appRouteTarget(
      proxyTag: 'proxy',
      directTag: 'direct',
      blockTag: 'block',
    );
    final routeOutbounds = _buildRouteServerOutbounds(routes, settings);

    final directSplit = splitDomainsAndIps(
      _parseRuleList(settings.directRules),
    );
    final proxySplit = splitDomainsAndIps(_parseRuleList(settings.proxyRules));
    final blockedSplit = splitDomainsAndIps(
      _parseRuleList(settings.blockedRules),
    );

    final directGeo = splitGeoipTokens(directSplit.ips);
    final proxyGeo = splitGeoipTokens(proxySplit.ips);
    final blockedGeo = splitGeoipTokens(blockedSplit.ips);

    final directDomains = _normalizeDomains(directSplit.domains);
    final blockedDomains = _normalizeDomains(blockedSplit.domains);
    final proxyDomains = _normalizeDomains(proxySplit.domains);
    final directIps = directGeo.plainIps
        .where((e) => !e.trim().toLowerCase().startsWith('geoip:'))
        .toList();
    final proxyIps = proxyGeo.plainIps
        .where((e) => !e.trim().toLowerCase().startsWith('geoip:'))
        .toList();
    final blockedIps = blockedGeo.plainIps
        .where((e) => !e.trim().toLowerCase().startsWith('geoip:'))
        .toList();
    final directGeoip = directGeo.geoipCodes;
    final proxyGeoip = proxyGeo.geoipCodes;
    final blockedGeoip = blockedGeo.geoipCodes;

    // приватные диапазоны не считаем пользовательскими IP-правилами, иначе стратегию поднимало бы всегда
    final extraDirectIps = directIps
        .where((ip) => !kBasePrivateRanges.contains(ip.trim()))
        .toList();

    final core = settings.xrayCore;

    // с AsIs xray не резолвит домен из CONNECT, и пользовательское IP-правило (корп. 10.x в Direct) молчит.
    // IPIfNonMatch только при своих IP-правилах: проксируемые домены без них не резолвим, так приватнее
    final hasUserIpRules =
        extraDirectIps.isNotEmpty ||
        proxyIps.isNotEmpty ||
        blockedIps.isNotEmpty ||
        routes.any((r) => _routeServerMatch(r).ips.isNotEmpty) ||
        apps.any(
          (r) => _entriesMatch(
            r.entries,
            const [],
          ).ips.any((ip) => !_presetPrivate(r, ip)),
        );
    final placed = _placedRoutes(apps);
    final effectiveDomainStrategy =
        (!isPingMode && hasUserIpRules && core.routingDomainStrategy == 'AsIs')
        ? 'IPIfNonMatch'
        : core.routingDomainStrategy;
    final bootstrapDomains = <String>[
      for (final addr in [
        originalServerAddress,
        ...extraServerAddresses,
        for (final r in routes) r.address,
      ])
        if (addr.trim().isNotEmpty && !_isIpLiteral(addr))
          'full:${addr.trim()}',
    ];

    final globalProxy =
        settings.finalOutbound == AppSettings.finalOutboundProxy;

    final dnsCore = tunPassesIpv6 && core.dnsQueryStrategy == 'UseIPv4'
        ? core.copyWith(dnsQueryStrategy: 'UseIP')
        : (tunClosesIpv6 && core.dnsQueryStrategy != 'UseIPv4'
              ? core.copyWith(dnsQueryStrategy: 'UseIPv4')
              : core);
    final resolvedHosts =
        originalServerAddress.trim().isNotEmpty &&
            !_isIpLiteral(originalServerAddress) &&
            ((!isPingMode &&
                    (tunPassesIpv6 || dnsCore.dnsQueryStrategy != 'UseIPv4'))
                ? isUsableResolvedServerIp(serverAddress)
                : isUsableResolvedServerIpv4(serverAddress))
        ? <String, String>{originalServerAddress.trim(): serverAddress.trim()}
        : const <String, String>{};
    final dns = isPingMode
        ? _pingDns(bootstrapDomains: bootstrapDomains, hosts: resolvedHosts)
        : (() {
            final built = dnsCore.buildDnsBlock(
              directDomains: const [],
              orderedRoutes: _dnsRoutes(directDomains, placed, apps: apps),
              bootstrapDomains: bootstrapDomains,
              proxiedDoh: globalProxy,
            );
            if (resolvedHosts.isEmpty) return built;
            return <String, dynamic>{
              ...built,
              'hosts': {
                ...resolvedHosts,
                ...?(built['hosts'] as Map?)?.cast<String, dynamic>(),
              },
            };
          })();

    final inbounds = _buildInbounds(
      settings,
      pingSocksPort: pingSocksPort,
      pingHttpInbound: pingHttpInbound,
      localInboundsNoAuth: localInboundsNoAuth,
      nativeTunInbound: nativeTunInbound,
      desktopTun: desktopTun,
    );
    final inboundTags = <String>[
      for (final inbound in inbounds)
        if (inbound['tag'] is String) inbound['tag'] as String,
    ];

    // ruleTag печатается в логе на Info, по нему экран Соединения показывает правило
    final rules = <Map<String, dynamic>>[];
    Map<String, dynamic> rule(String tag, Map<String, dynamic> fields) => {
      'type': 'field',
      ...fields,
      if (!isPingMode) 'ruleTag': tag,
    };
    // маршрут с протоколом стоит на ступени своей цели, как такой же без протокола (routesIn)
    List<Map<String, dynamic>> protocol(RouteTarget target) => _appRouteRules(
      [
        for (final r in apps)
          if (r.forAllApps && !r.ownOrder && r.target == target) r,
      ],
      appTarget,
      rule,
      macos: macos,
    );

    if (desktopTun != null) {
      rules.addAll(
        _desktopTunHeadRules(
          desktopTun,
          dnsOutTag: 'dns-out',
          directTag: 'direct',
          blockTag: 'block',
          rule: rule,
        ),
      );
    }

    final outsideVpn = _outsideVpnRule(ownerGuard, 'block');
    if (outsideVpn != null) rules.add(rule('outside-vpn', outsideVpn));

    rules.add(
      rule('block-special', {
        'ip': ['169.254.0.0/16', '224.0.0.0/4', '255.255.255.255/32'],
        'outboundTag': 'block',
      }),
    );

    void addChainHopDirectRules() {
      for (var i = 0; i < extraServerAddresses.length; i++) {
        final addr = extraServerAddresses[i].trim();
        if (addr.isEmpty) continue;
        rules.add(
          rule(
            'chain-hop-$i',
            _isIpLiteral(addr)
                ? {
                    'ip': [addr],
                    'outboundTag': 'direct',
                  }
                : {
                    'domain': ['full:$addr'],
                    'outboundTag': 'direct',
                  },
          ),
        );
      }
    }

    if (isPingMode) {
      final isServerIp = _isIpLiteral(serverAddress);
      if (isServerIp) {
        rules.add({
          'type': 'field',
          'ip': [serverAddress],
          'outboundTag': 'direct',
        });
      }
      if (!_isIpLiteral(originalServerAddress)) {
        rules.add({
          'type': 'field',
          'domain': ['full:$originalServerAddress'],
          'outboundTag': 'direct',
        });
      } else if (!isServerIp) {
        rules.add({
          'type': 'field',
          'ip': [originalServerAddress],
          'outboundTag': 'direct',
        });
      }
      addChainHopDirectRules();
      rules.add({
        'type': 'field',
        'ip': [
          '0.0.0.0/8',
          '10.0.0.0/8',
          '127.0.0.0/8',
          '172.16.0.0/12',
          '192.168.0.0/16',
          '::1/128',
          'fc00::/7',
          'fe80::/10',
        ],
        'outboundTag': 'direct',
      });
    } else {
      if (!isPingMode && settings.lanSharing) {
        rules.add(
          rule('lan-allow', {
            'inboundTag': ['socks-lan', 'http-lan'],
            'source': [
              '10.0.0.0/8',
              '172.16.0.0/12',
              '192.168.0.0/16',
              '169.254.0.0/16',
              '127.0.0.0/8',
            ],
            'outboundTag': 'proxy',
          }),
        );
        rules.add(
          rule('lan-deny', {
            'inboundTag': ['socks-lan', 'http-lan'],
            'network': 'tcp,udp',
            'outboundTag': 'block',
          }),
        );
      }
      // DNS устройства отвечает ядро, а его собственные запросы на 53 порт не должны попадать в dns-out:
      // там isOwnLink отправляет их напрямую мимо туннеля и WFP (proxy/dns/dns.go)
      final fakeDnsInSession = _fakeDnsApplies(
        settings,
        nativeTunInbound: nativeTunInbound,
        isPingMode: false,
      );
      final dnsInboundTags = fakeDnsInSession
          ? <String>[if (inboundTags.contains(_tunInboundTag)) _tunInboundTag]
          : inboundTags;
      if (dnsInboundTags.isNotEmpty) {
        rules.add(
          rule('dns-out', {
            'inboundTag': dnsInboundTags,
            'port': '53',
            'network': 'tcp,udp',
            'outboundTag': 'dns-out',
          }),
        );
      }
      if (_dnsHasServerTag(dns, XrayCoreSettings.bootstrapDnsTag)) {
        rules.add(
          rule('dns-bootstrap', {
            'inboundTag': [XrayCoreSettings.bootstrapDnsTag],
            'outboundTag': 'direct',
          }),
        );
      }
      if (_dnsHasServerTag(dns, XrayCoreSettings.liftedDnsTag)) {
        rules.add(
          rule('dns-lifted', {
            'inboundTag': [XrayCoreSettings.liftedDnsTag],
            'outboundTag': 'proxy',
          }),
        );
      }
      rules.add(
        rule('exit-ip-probe', _exitIpProbeFields(const {'outboundTag': 'proxy'})),
      );
      if (blockedDomains.isNotEmpty) {
        rules.add(
          rule('block-domains', {
            'domain': blockedDomains,
            'outboundTag': 'block',
          }),
        );
      }
      if (blockedGeoip.isNotEmpty) {
        // отдельного поля geoip у xray нет: голый ключ выбрасывается, и ядро падает на this rule has no effective fields
        rules.add(
          rule('block-geoip', {
            'ip': blockedGeoip.map((c) => 'geoip:$c').toList(),
            'outboundTag': 'block',
          }),
        );
      }
      if (blockedIps.isNotEmpty) {
        rules.add(
          rule('block-ips', {'ip': blockedIps, 'outboundTag': 'block'}),
        );
      }
      rules
        ..addAll(_appRouteRules(appBlock, appTarget, rule, macos: macos))
        ..addAll(protocol(RouteTarget.block));
      final isServerIp = _isIpLiteral(serverAddress);
      if (isServerIp) {
        rules.add(
          rule('server-ip', {
            'ip': [serverAddress],
            'outboundTag': 'direct',
          }),
        );
      }
      if (!_isIpLiteral(originalServerAddress)) {
        rules.add(
          rule('server-domain', {
            'domain': ['full:$originalServerAddress'],
            'outboundTag': 'direct',
          }),
        );
      } else if (!isServerIp) {
        rules.add(
          rule('server-address', {
            'ip': [originalServerAddress],
            'outboundTag': 'direct',
          }),
        );
      }
      addChainHopDirectRules();
      rules.addAll(_routeServerDirectRules(routes, 'direct', rule));
      final quicBlocked =
          settings.finalOutbound == AppSettings.finalOutboundProxy &&
          _visionRejectsQuic(proxyOutbounds);
      rules.addAll(
        _lanRules(
          explicitLanRoutes(
            apps: apps,
            servers: routes,
            direct: settings.directRules,
            proxy: settings.proxyRules,
            parse: _parseRuleList,
          ),
          appTarget,
          rule,
          macos: macos,
          rejectQuicTo: quicBlocked ? 'proxy' : null,
        ),
      );
      // весь трафик на сервер не должен увозить туда роутер и принтер
      if (appOther.isNotEmpty) {
        rules.add(
          rule('app-private', {
            'ip': [...kBasePrivateRanges],
            'outboundTag': 'direct',
          }),
        );
        rules.addAll(_appRouteRules(appOther, appTarget, rule, macos: macos));
      }
      rules.addAll(protocol(RouteTarget.direct));
      if (directDomains.isNotEmpty) {
        rules.add(
          rule('direct-domains', {
            'domain': directDomains,
            'outboundTag': 'direct',
          }),
        );
      }
      if (directGeoip.isNotEmpty) {
        rules.add(
          rule('direct-geoip', {
            'ip': directGeoip.map((c) => 'geoip:$c').toList(),
            'outboundTag': 'direct',
          }),
        );
      }
      rules.add(
        rule('direct-private', {
          'ip': [...extraDirectIps, ...kBasePrivateRanges],
          'outboundTag': 'direct',
        }),
      );
      // общий block-quic стоит ниже и этих правил уже не увидит, поэтому QUIC режется у каждого, что ведёт в proxy
      for (final route in placed) {
        final own = _appRouteRules([route], appTarget, rule, macos: macos);
        if (quicBlocked && appTarget(route) == 'proxy') {
          rules.addAll([for (final r in own) ?_quicBlock(r)]);
        }
        rules.addAll(own);
      }
      // между обходом и через VPN, как в разделе всех приложений (routesIn)
      rules
        ..addAll(protocol(RouteTarget.server))
        ..addAll(_routeServerRules(routes, rule));
      // vision отвергает UDP/443 только после полного TCP+TLS до сервера, и каждый повтор QUIC стоил рукопожатия;
      // только при глобальном прокси, вариант -udp443 не трогаем
      final resolveFirst =
          quicBlocked && effectiveDomainStrategy == 'IPIfNonMatch';
      if (quicBlocked && !resolveFirst) {
        rules.add(
          rule('block-quic', {
            'network': 'udp',
            'port': '443',
            'outboundTag': 'block',
          }),
        );
      }
      for (final r in [
        ...protocol(RouteTarget.vpn),
        if (proxyDomains.isNotEmpty)
          rule('proxy-domains', {
            'domain': proxyDomains,
            'outboundTag': 'proxy',
          }),
      ]) {
        if (resolveFirst) {
          if (_quicBlock(r) case final q?) rules.add(q);
        }
        rules.add(r);
      }
      // без ip блокировка срабатывает до второго прохода и режет прямой QUIC по адресу
      if (resolveFirst) {
        rules.add(
          rule('block-quic', {
            'network': 'udp',
            'port': '443',
            'ip': ['0.0.0.0/0', '::/0'],
            'outboundTag': 'block',
          }),
        );
      }
      if (proxyGeoip.isNotEmpty) {
        rules.add(
          rule('proxy-geoip', {
            'ip': proxyGeoip.map((c) => 'geoip:$c').toList(),
            'outboundTag': 'proxy',
          }),
        );
      }
      if (proxyIps.isNotEmpty) {
        rules.add(rule('proxy-ips', {'ip': proxyIps, 'outboundTag': 'proxy'}));
      }
    }

    final finalTag = isPingMode
        ? 'proxy'
        : switch (settings.finalOutbound) {
            AppSettings.finalOutboundDirect => 'direct',
            AppSettings.finalOutboundBlock => 'block',
            _ => 'proxy',
          };
    // второй проход с резолвом для правил по адресу xray делает, только если в первом не совпало ничего
    // (pickRouteInternal), и ловушка на любую сеть его отменяла; домен, который не отрезолвился, уходит в первый выход
    final resolvesForIpRules =
        !isPingMode && effectiveDomainStrategy == 'IPIfNonMatch';
    if (!isPingMode &&
        _dnsGoesThroughRouting(dns) &&
        settings.finalOutbound == AppSettings.finalOutboundBlock) {
      rules.add(
        rule('dns-resolver', {
          'port': '53',
          'network': 'tcp,udp',
          'outboundTag': 'direct',
        }),
      );
    }
    if (desktopTun != null) {
      rules.addAll(
        _desktopTunTailRules(
          desktopTun,
          directTag: 'direct',
          blockTag: 'block',
          rule: rule,
        ),
      );
    }
    rules.add(
      rule(
        'final',
        resolvesForIpRules
            ? {
                'ip': ['0.0.0.0/0', '::/0'],
                'outboundTag': finalTag,
              }
            : {'outboundTag': finalTag, 'network': 'tcp,udp'},
      ),
    );

    // и в пробе: она обязана дозваниваться так же, как потом боевое соединение
    final fragmentOutbound = _applyFragment([
      ...proxyOutbounds,
      ...routeOutbounds,
    ], core);

    _applyUdpNoise([...proxyOutbounds, ...routeOutbounds], core);

    final fakeDns = _fakeDnsApplies(
      settings,
      nativeTunInbound: nativeTunInbound,
      isPingMode: isPingMode,
    );

    final outbounds = <Map<String, dynamic>>[
      ...proxyOutbounds,
      ...routeOutbounds,
      {
        'protocol': 'freedom',
        'tag': 'direct',
        if (core.concurrentDial || (tunClosesIpv6 && !isPingMode))
          'streamSettings': {
            'sockopt': {
              if (tunClosesIpv6 && !isPingMode) 'domainStrategy': 'ForceIPv4',
              if (core.concurrentDial) 'happyEyeballs': _happyEyeballs(core),
            },
          },
      },
      {'protocol': 'blackhole', 'tag': 'block'},
      // не раньше прокси-аутбаунда: первый у xray основной
      ?fragmentOutbound,
      if (!isPingMode)
        {
          'protocol': 'dns',
          'tag': 'dns-out',
          'settings': _dnsOutboundSettings(blockIpv6: tunClosesIpv6),
        },
      if (!isPingMode && core.udpPerAddress) _udpPerExitMark(),
    ];
    if (resolvesForIpRules && finalTag != 'proxy') {
      final index = outbounds.indexWhere((o) => o['tag'] == finalTag);
      outbounds.insert(0, outbounds.removeAt(index));
    }

    return {
      'log': {'loglevel': isPingMode ? 'none' : core.logLevel},
      'dns': fakeDns ? _withFakeDns(dns) : dns,
      if (fakeDns) 'fakedns': _fakeDnsPool(dns, allowIpv6: tunPassesIpv6),
      'inbounds': inbounds,
      'outbounds': outbounds,
      'routing': {
        'domainStrategy': isPingMode ? 'AsIs' : effectiveDomainStrategy,
        'rules': rules,
      },
    };
  }

  static bool _visionRejectsQuic(List<Map<String, dynamic>> proxyOutbounds) {
    if (proxyOutbounds.isEmpty) return false;
    final first = proxyOutbounds.first;
    if (first['protocol'] != 'vless') return false;
    final settings = first['settings'];
    if (settings is! Map) return false;
    final flow = settings['flow']?.toString().trim() ?? '';
    return flow.startsWith('xtls-rprx-vision') && !flow.endsWith('-udp443');
  }

  // на Linux /0 держится на патче xray-desktop-linux-rules, своей таблице за правилами;
  // без него маршрут ляжет в main с метрикой 1 и проиграет default с метрикой 0
  static Map<String, dynamic> _desktopTunSettings(DesktopTunOptions tun) {
    final v6 = tun.captureIpv6;
    return {
      'name': tun.macos ? kMacosTunInterfaceName : kTunInterfaceName,
      'mtu': tun.mtu,
      'gateway': [kTunInterfacePrefix, if (v6) kTunInterfaceIpv6Prefix],
      if (tun.windows) 'dns': [kTunDnsAddress],
      // у utun на Darwin свой 172.19.0.2 уходит в lo0, в туннель попадает только peer 172.19.0.1
      if (tun.macos && tun.autoRoute) 'dns': [kTunInterfaceAddress],
      if (tun.autoRoute)
        'autoSystemRoutingTable': ['0.0.0.0/0', if (v6) '::/0'],
      'autoOutboundsInterface': 'auto',
      // как strict_route у sing-box на Windows: DNS и семейство без маршрута в TUN мимо него не выходят
      if (tun.windows && tun.strictRoute && tun.autoRoute)
        'autoSystemWfpBlockLeak': ['dns', 'misconfigtun'],
    };
  }

  // на Android интерфейс строит VpnService, а xray адреса не читает: по этой записи сервис даёт интерфейсу IPv6
  // и маршрут ::/0, и плитка с перезапуском берут её из того же конфига на диске
  static void _markNativeTunIpv6(Map<String, dynamic> config) {
    for (final inbound in (config['inbounds'] as List? ?? const [])) {
      if (inbound is! Map<String, dynamic> ||
          inbound['tag'] != _tunInboundTag) {
        continue;
      }
      final settings = inbound['settings'];
      if (settings is Map<String, dynamic>) {
        settings['gateway'] = [kTunInterfaceIpv6Prefix];
      }
    }
  }

  // системный DNS на адресе TUN нужен и исключённым программам
  static List<Map<String, dynamic>> _desktopTunHeadRules(
    DesktopTunOptions tun, {
    required String? dnsOutTag,
    required String directTag,
    required String blockTag,
    required Map<String, dynamic> Function(
      String tag,
      Map<String, dynamic> fields,
    )
    rule,
  }) {
    Map<String, dynamic> fromTun(String tag, Map<String, dynamic> fields) =>
        rule(tag, {
          'inboundTag': [_tunInboundTag],
          ...fields,
        });
    final app = tun.appProcessName.trim();
    final selected = expandProcessEntries(
      tun.managedProcessNames,
      macos: tun.macos,
    );
    final splitDns =
        selected.isNotEmpty &&
        tun.routingMode == AppRoutingMode.allExceptSelected;
    return [
      if (dnsOutTag != null)
        fromTun('tun-dns', {
          if (splitDns)
            'ip': const ['$kTunInterfaceAddress/32', '$kTunDnsAddress/32'],
          'port': '53',
          'network': 'tcp,udp',
          'outboundTag': dnsOutTag,
        }),
      // временное ядро замера отдельным процессом: туннель забирал его соединение, и пинг мерил локальный конец
      fromTun('tun-own', {
        'process': [if (app.isNotEmpty) app, 'xray', 'mihomo'],
        'outboundTag': directTag,
      }),
      if (tun.routingMode == AppRoutingMode.allProxy)
        fromTun('tun-other-vpn', {
          'process': [
            'tailscaled',
            'wireguard',
            'openvpn',
            if (tun.windows) 'openvpn-gui',
          ],
          'outboundTag': directTag,
        }),
      // !имя работает по патчу tool/patches/xray-desktop-process.patch: невыбранные идут мимо туннеля целиком, как на Android
      if (selected.isNotEmpty)
        ?switch (tun.routingMode) {
          AppRoutingMode.onlySelected => fromTun('tun-unselected', {
            'process': [for (final name in selected) '!$name'],
            'outboundTag': directTag,
          }),
          AppRoutingMode.allExceptSelected => fromTun('tun-excluded', {
            'process': selected,
            'outboundTag': directTag,
          }),
          AppRoutingMode.allProxy => null,
        },
      if (splitDns && dnsOutTag != null)
        fromTun('tun-dns-any', {
          'port': '53',
          'network': 'tcp,udp',
          'outboundTag': dnsOutTag,
        }),
      // ставим сразу после DNS, своих и исключённых процессов, но выше direct/private/авторских правил:
      // TCP режет патч до рукопожатия, а UDP IPv6 иначе ушёл бы по более раннему правилу
      if (tun.captureIpv6 && !tun.passIpv6)
        rule('tun-ipv6', {
          'inboundTag': [_tunInboundTag],
          'ip': ['::/0'],
          'outboundTag': blockTag,
        }),
    ];
  }

  static List<Map<String, dynamic>> _desktopTunTailRules(
    DesktopTunOptions tun, {
    required String directTag,
    required String blockTag,
    required Map<String, dynamic> Function(
      String tag,
      Map<String, dynamic> fields,
    )
    rule,
  }) {
    final unnamedSelection =
        tun.routingMode == AppRoutingMode.onlySelected &&
        tun.managedProcessNames.every((name) => name.trim().isEmpty);
    return [
      // только выбранные без единого имени: всё без правила напрямую, как у mihomo
      if (unnamedSelection)
        rule('tun-unselected', {
          'inboundTag': [_tunInboundTag],
          'network': 'tcp,udp',
          'outboundTag': directTag,
        }),
    ];
  }

  // UDP из TUN идёт уровнем 1 (tool/patches/xray-desktop-tun-udp-level.patch); уровень с одним connIdle обнулил бы
  // остальные таймауты (ToCorePolicy), поэтому заданы все четыре, прочие как в SessionDefault
  static void _applyDesktopTunPolicy(
    Map<String, dynamic> config,
    DesktopTunOptions tun,
  ) {
    if (tun.udpTimeoutSec == TunSettings.defaultUdpTimeoutSec) return;
    final policy = {...?(config['policy'] as Map?)?.cast<String, dynamic>()};
    final levels = {...?(policy['levels'] as Map?)?.cast<String, dynamic>()};
    if (tun.udpTimeoutSec > TunSettings.defaultUdpTimeoutSec) {
      final level0 = {...?(levels['0'] as Map?)?.cast<String, dynamic>()};
      final existingIdle = level0['connIdle'];
      if (existingIdle is! num || existingIdle < tun.udpTimeoutSec) {
        level0['connIdle'] = tun.udpTimeoutSec;
      }
      levels['0'] = level0;
    }
    levels['1'] = {
      'handshake': 60,
      'connIdle': tun.udpTimeoutSec,
      'uplinkOnly': 1,
      'downlinkOnly': 1,
    };
    policy['levels'] = levels;
    config['policy'] = policy;
  }

  static const _tunInboundTag = 'tun-in';

  // первым правилом: и DNS-перехват, и exit-ip-probe ответили бы приложению вне VPN через сервер
  static Map<String, dynamic>? _outsideVpnRule(
    OwnerGuard guard,
    String blockTag,
  ) {
    if (guard == OwnerGuard.off) return null;
    return {
      'inboundTag': [_tunInboundTag],
      'process': [kOutsideVpnOwner],
      'outboundTag': blockTag,
    };
  }

  static const appInboundTags = [
    'socks-in',
    'http-in',
    'socks-lan',
    'http-lan',
    'tun-in',
  ];

  // у готового конфига авторские инбаунды заменяются этими, их порты и логин с паролем ждёт нативная часть
  static List<Map<String, dynamic>> _buildInbounds(
    AppSettings settings, {
    int? pingSocksPort,
    bool pingHttpInbound = false,
    bool localInboundsNoAuth = false,
    bool nativeTunInbound = false,
    DesktopTunOptions? desktopTun,
    bool forceFakeDnsSniffing = false,
  }) {
    final core = settings.xrayCore;
    final isPingMode = pingSocksPort != null;
    final socksPort = pingSocksPort ?? settings.localPort;
    final useNoAuthInbound = isPingMode || localInboundsNoAuth;
    return <Map<String, dynamic>>[
      // Дескриптор ядро берёт из XRAY_TUN_FD, mtu обязан совпасть с интерфейсом. Порт ядро не спрашивает,
      // но без ключа падает на Listen on AnyIP but no Port(s) set. Без снифера доменные правила не работают
      if (nativeTunInbound && !isPingMode)
        {
          'tag': 'tun-in',
          'port': 0,
          'protocol': 'tun',
          'settings': desktopTun == null
              ? {'name': _tunInterfaceName, 'mtu': _defaultTunMtu}
              : _desktopTunSettings(desktopTun),
          'sniffing':
              (forceFakeDnsSniffing ||
                  _fakeDnsApplies(
                    settings,
                    nativeTunInbound: nativeTunInbound,
                    isPingMode: isPingMode,
                  ))
              ? _fakeDnsSniffing(core)
              : core.buildSniffing(),
        },
      if (isPingMode && pingHttpInbound)
        // на десктопе HTTP: проба на dart:io, а HttpClient умеет только PROXY. на Android Java-проба ходит по SOCKS
        {
          'tag': 'http-in',
          'port': socksPort,
          'listen': '127.0.0.1',
          'protocol': 'http',
          'settings': {'allowTransparent': false},
        }
      else if (isPingMode)
        {
          'tag': 'socks-in',
          'port': socksPort,
          'listen': '127.0.0.1',
          'protocol': 'socks',
          'settings': {'auth': 'noauth', 'udp': true},
        }
      else ...[
        {
          'tag': 'socks-in',
          'port': socksPort,
          'listen': '127.0.0.1',
          'protocol': 'socks',
          'settings': useNoAuthInbound
              ? {'auth': 'noauth', 'udp': true}
              : {
                  'auth': 'password',
                  'udp': true,
                  'accounts': [
                    {
                      'user': Socks5Credentials().username,
                      'pass': Socks5Credentials().password,
                    },
                  ],
                },
          'sniffing': core.buildSniffing(),
        },
        {
          'tag': 'http-in',
          'port': settings.httpPort,
          'listen': '127.0.0.1',
          'protocol': 'http',
          'settings': useNoAuthInbound
              ? {'allowTransparent': false}
              : {
                  'allowTransparent': false,
                  'accounts': [
                    {
                      'user': Socks5Credentials().username,
                      'pass': Socks5Credentials().password,
                    },
                  ],
                },
          'sniffing': core.buildSniffing(),
        },
        if (settings.lanSharing) ...[
          {
            'tag': 'socks-lan',
            'port': settings.lanSocksPort,
            'listen': '0.0.0.0',
            'protocol': 'socks',
            'settings': _lanAuthEnabled(settings)
                ? {
                    'auth': 'password',
                    'udp': true,
                    'accounts': [
                      {
                        'user': settings.lanUsername.trim(),
                        'pass': settings.lanPassword,
                      },
                    ],
                  }
                : {'auth': 'noauth', 'udp': true},
            'sniffing': core.buildSniffing(),
          },
          {
            'tag': 'http-lan',
            'port': settings.lanHttpPort,
            'listen': '0.0.0.0',
            'protocol': 'http',
            'settings': _lanAuthEnabled(settings)
                ? {
                    'allowTransparent': false,
                    'accounts': [
                      {
                        'user': settings.lanUsername.trim(),
                        'pass': settings.lanPassword,
                      },
                    ],
                  }
                : {'allowTransparent': false},
            'sniffing': core.buildSniffing(),
          },
        ],
      ],
    ];
  }
}

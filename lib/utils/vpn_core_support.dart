import 'dart:convert';
import 'dart:io';

import '../tunnel/vpn_backend.dart';
import 'awg_profile.dart';
import 'custom_clash_config.dart';
import 'custom_xray_config.dart';
import 'hysteria_uri.dart';
import 'proxy_chain.dart';
import 'proxy_link.dart';

enum ServerFormat { link, xrayJson, clashYaml, chain, amneziaWg, unknown }

// молчаливого отката на xray больше нет: раньше в настройках стоял mihomo, а в сессии шёл libxray, и почему, узнать было неоткуда
enum VpnCoreSkip {
  customConfig,

  chainXrayOnly,

  chainMihomoOnly,

  amneziaWg,

  clashConfig,

  clashTemplate,

  linkXrayOnly,

  linkMihomoOnly,

  // сейчас недостижимо, mihomo есть везде; оставлено для новой платформы, откатываться молча нельзя
  platform,
}

// одно место вместо трёх: раньше только Android было записано в трёх файлах подряд
bool get mihomoShipsHere =>
    Platform.isAndroid ||
    Platform.isWindows ||
    Platform.isLinux ||
    Platform.isMacOS;

ServerFormat detectServerFormat(String config) {
  final trimmed = config.trim();
  if (trimmed.isEmpty) return ServerFormat.unknown;
  if (ProxyChainConfig.looksLikeChain(trimmed)) return ServerFormat.chain;
  if (AwgProfile.isAwgConfig(trimmed)) return ServerFormat.amneziaWg;
  if (_linkScheme.hasMatch(trimmed)) return ServerFormat.link;
  // clash раньше xray: json clash тоже начинается с {
  if (CustomClashConfig.looksLikeClash(trimmed) &&
      CustomClashConfig.tryParse(trimmed) != null) {
    return ServerFormat.clashYaml;
  }
  if (CustomXrayConfig.looksLikeJson(trimmed) &&
      CustomXrayConfig.tryParse(trimmed) != null) {
    return ServerFormat.xrayJson;
  }
  return ServerFormat.unknown;
}

final _linkScheme = RegExp(
  r'^(vless|vmess|trojan|ss|ssr|hysteria|hysteria2|hy2|tuic|anytls|mierus|socks|socks5|socks5h)://',
  caseSensitive: false,
);

Set<VpnBackend> backendsForFormat(ServerFormat format) => switch (format) {
  ServerFormat.link => const {VpnBackend.xray, VpnBackend.mihomo},
  ServerFormat.xrayJson || ServerFormat.chain => const {VpnBackend.xray},
  ServerFormat.clashYaml => const {VpnBackend.mihomo},
  ServerFormat.amneziaWg => const {VpnBackend.mihomo},
  ServerFormat.unknown => const {VpnBackend.xray},
};

const _bothCores = {VpnBackend.xray, VpnBackend.mihomo};

const _mihomoOnlySchemes = {'tuic', 'anytls', 'ssr', 'mierus'};

// оба ядра молча пропускают незнакомый ключ: конфиг собирается, ядро поднимается, а трафик идёт не тем транспортом;
// непрочитанную ссылку считаем за оба, ошибку скажет генератор
Set<VpnBackend> backendsForLink(String link) {
  final trimmed = link.trim();
  final scheme = _schemeOf(trimmed);
  if (scheme == null) return _bothCores;

  if (_mihomoOnlySchemes.contains(scheme)) return const {VpnBackend.mihomo};

  if (scheme == 'vmess') return _vmessBackends(trimmed);

  final uri = ProxyLink.parseStandardUri(trimmed)?.uri;
  if (uri == null) return _bothCores;
  String param(String key) =>
      (uri.queryParameters[key] ?? '').trim().toLowerCase();

  // у xray в shadowsocks под плагин нет даже поля (infra/conf/shadowsocks.go)
  if (scheme == 'ss' && param('plugin').isNotEmpty) {
    return const {VpnBackend.mihomo};
  }

  if (scheme == 'ss' &&
      (param('uot') == '1' ||
          param('uot') == 'true' ||
          param('udp-over-tcp') == 'true' ||
          param('udp-over-tcp') == '1')) {
    return const {VpnBackend.mihomo};
  }

  // finalmask (fm) и постквантовая подпись REALITY (pqv) у mihomo отсутствуют
  if (param('fm').isNotEmpty) {
    return const {VpnBackend.xray};
  }
  if ((scheme == 'vless' || scheme == 'trojan') && param('pqv').isNotEmpty) {
    return const {VpnBackend.xray};
  }
  if (scheme == 'vless' &&
      (param('packetEncoding') == 'none' || _hasXrayOnlyDownloadSettings(uri))) {
    return const {VpnBackend.xray};
  }

  final type = param('type');
  if (type == 'grpc' && _hasXrayOnlyGrpcOptions(uri)) {
    return const {VpnBackend.xray};
  }

  final transport = _transportBackends(
    scheme,
    type,
    param('headerType'),
  );
  if (transport.contains(VpnBackend.xray) &&
      (_hasMultipleCertPins(scheme, trimmed, uri) ||
          _hasMultipleVerifyCertNames(scheme, uri))) {
    return const {VpnBackend.xray};
  }
  if (transport.contains(VpnBackend.mihomo) &&
      _xrayProhibitsPlaintextOutbound(scheme, uri, param)) {
    return const {VpnBackend.mihomo};
  }
  return transport;
}

Set<VpnBackend> _vmessBackends(String link) {
  final decoded = ProxyLink.tryDecodeVmessJson(link);
  if (decoded != null) {
    final scy = decoded['scy']?.toString().trim() ?? '';
    final cipher =
        (scy.isNotEmpty ? scy : (decoded['security']?.toString() ?? ''))
            .trim()
            .toLowerCase();
    final aid =
        int.tryParse(
          (decoded['aid'] ?? decoded['alterId'] ?? '0').toString().trim(),
        ) ??
        0;
    if (cipher == 'none' ||
        cipher == 'zero' ||
        cipher == 'aes-128-cfb' ||
        aid > 0) {
      return const {VpnBackend.mihomo};
    }
    if ((decoded['fm']?.toString() ?? '').trim().isNotEmpty) {
      return const {VpnBackend.xray};
    }
    final net = decoded['net']?.toString().trim().toLowerCase() ?? '';
    final vmessType = decoded['type']?.toString().trim().toLowerCase() ?? '';
    final tls = decoded['tls']?.toString().trim().toLowerCase() ?? '';
    if (net == 'grpc') {
      final authority = (decoded['authority']?.toString() ?? '').trim();
      final sni = (decoded['sni']?.toString() ?? '').trim();
      final add = (decoded['add']?.toString() ?? '').trim();
      final defaultAuthority = tls == 'tls' && sni.isNotEmpty ? sni : add;
      if (vmessType == 'multi' ||
          (authority.isNotEmpty &&
              authority.toLowerCase() != defaultAuthority.toLowerCase())) {
        return const {VpnBackend.xray};
      }
    }
    final transport = _transportBackends(
      'vmess',
      net,
      // type в json vmess задаёт заголовок маскировки, а не транспорт
      vmessType,
    );
    if (tls == 'tls' &&
        transport.contains(VpnBackend.xray) &&
        (ProxyLink.normalizedCertSha256Pins(
                  decoded['pcs']?.toString() ?? '',
                ).length >
                1 ||
            _distinctCsvCount(decoded['vcn']?.toString() ?? '') > 1)) {
      return const {VpnBackend.xray};
    }
    return transport;
  }
  final aead = ProxyLink.tryParseVmessAead(link);
  if (aead != null) {
    String param(String key) =>
        (aead.uri.queryParameters[key] ?? '').trim().toLowerCase();
    final enc = param('encryption');
    final aid = int.tryParse(param('aid')) ?? 0;
    if (enc == 'none' ||
        enc == 'zero' ||
        enc == 'aes-128-cfb' ||
        aid > 0) {
      return const {VpnBackend.mihomo};
    }
    if (param('fm').isNotEmpty) return const {VpnBackend.xray};
    if (param('type') == 'grpc' && _hasXrayOnlyGrpcOptions(aead.uri)) {
      return const {VpnBackend.xray};
    }
    final transport = _transportBackends(
      'vmess',
      param('type'),
      param('headerType'),
    );
    if (transport.contains(VpnBackend.xray) &&
        (_hasMultipleCertPins('vmess', link, aead.uri) ||
            _hasMultipleVerifyCertNames('vmess', aead.uri))) {
      return const {VpnBackend.xray};
    }
    return transport;
  }
  return _bothCores;
}

String _rawQueryParam(Uri uri, String key) {
  for (final pair in uri.query.split('&')) {
    final eq = pair.indexOf('=');
    if (eq <= 0) continue;
    try {
      if (Uri.decodeComponent(pair.substring(0, eq)) != key) continue;
      final value = Uri.decodeComponent(pair.substring(eq + 1)).trim();
      if (value.isNotEmpty) return value;
    } catch (_) {}
  }
  return '';
}

int _distinctCsvCount(String raw) => {
  for (final s in raw.split(','))
    if (s.trim().isNotEmpty) s.trim().toLowerCase(),
}.length;

bool _hasMultipleVerifyCertNames(String scheme, Uri uri) {
  if (_distinctCsvCount(_rawQueryParam(uri, 'vcn')) > 1) return true;
  if (scheme == 'vless' || scheme == 'vmess' || scheme == 'trojan') {
    final extraRaw = _rawQueryParam(uri, 'extra');
    if (extraRaw.isNotEmpty) {
      try {
        final extra = jsonDecode(extraRaw);
        final ds = extra is Map ? extra['downloadSettings'] : null;
        final tls = ds is Map ? ds['tlsSettings'] : null;
        final vcn = tls is Map
            ? tls['verifyPeerCertByName']?.toString() ?? ''
            : '';
        if (_distinctCsvCount(vcn) > 1) return true;
      } catch (_) {}
    }
  }
  return false;
}

bool _hasXrayOnlyDownloadSettings(Uri uri) {
  final extraRaw = _rawQueryParam(uri, 'extra');
  if (extraRaw.isEmpty) return false;
  try {
    final extra = jsonDecode(extraRaw);
    final ds = extra is Map ? extra['downloadSettings'] : null;
    if (ds is! Map) return false;
    final net = ds['network']?.toString().trim().toLowerCase() ?? '';
    if (net.isNotEmpty && net != 'xhttp' && net != 'splithttp') return true;
    final reality = ds['realitySettings'];
    if (reality is Map &&
        (reality['mldsa65Verify']?.toString().trim().isNotEmpty ?? false)) {
      return true;
    }
    if (ds['finalmask'] != null ||
        ds['sockopt'] != null ||
        ds['quicParams'] != null) {
      return true;
    }
  } catch (_) {}
  return false;
}

bool _hasMultipleCertPins(String scheme, String rawLink, Uri uri) {
  final security = (uri.queryParameters['security'] ?? '').trim().toLowerCase();
  if (security == 'reality') return false;
  if (scheme == 'hysteria' && HysteriaLinkParams.isV1(rawLink)) return false;

  final pins = <String>{};
  if (scheme == 'hysteria' || scheme == 'hysteria2' || scheme == 'hy2') {
    final hy = HysteriaLinkParams.fromConfig(rawLink);
    pins.addAll(ProxyLink.normalizedCertSha256Pins(hy.pinSha256));
    pins.addAll(ProxyLink.normalizedCertSha256Pins(_rawQueryParam(uri, 'pcs')));
    return pins.length > 1;
  }
  if (scheme == 'vless' || scheme == 'vmess' || scheme == 'trojan') {
    if (scheme != 'trojan' && security != 'tls') return false;
    pins.addAll(ProxyLink.normalizedCertSha256Pins(_rawQueryParam(uri, 'pcs')));
    if (pins.length > 1) return true;
    final extraRaw = _rawQueryParam(uri, 'extra');
    if (extraRaw.isNotEmpty) {
      try {
        final extra = jsonDecode(extraRaw);
        final ds = extra is Map ? extra['downloadSettings'] : null;
        final dsSec = ds is Map
            ? ds['security']?.toString().trim().toLowerCase() ?? ''
            : '';
        final tls = ds is Map && dsSec == 'tls' ? ds['tlsSettings'] : null;
        final dlPins = tls is Map
            ? tls['pinnedPeerCertSha256']?.toString() ?? ''
            : '';
        if (ProxyLink.normalizedCertSha256Pins(dlPins).length > 1) return true;
      } catch (_) {}
    }
  }
  return false;
}

// mihomo шлёт одиночный Tun и берёт :authority из sni/host: multiMode и отдельный authority есть только у xray
bool _hasXrayOnlyGrpcOptions(Uri uri) {
  final mode = (uri.queryParameters['mode'] ?? '').trim().toLowerCase();
  if (mode == 'multi') return true;
  final authority = (uri.queryParameters['authority'] ?? '').trim();
  if (authority.isEmpty) return false;
  final security = (uri.queryParameters['security'] ?? '').trim().toLowerCase();
  final sni = (uri.queryParameters['sni'] ??
          uri.queryParameters['peer'] ??
          uri.queryParameters['servername'] ??
          '')
      .trim();
  final defaultAuthority =
      (security == 'tls' || security == 'reality') && sni.isNotEmpty
      ? sni
      : uri.host;
  return authority.toLowerCase() != defaultAuthority.toLowerCase();
}

const _xrayPrivateDomainSuffixes = [
  'lan',
  'localdomain',
  'example',
  'invalid',
  'localhost',
  'test',
  'local',
  'home.arpa',
  'internal',
];

final _dotlessDomainRe = RegExp(r'^[a-z]([a-z0-9-]{0,61}[a-z0-9])?$');

// xray 26.11+ запрещает открытый vless без TLS/шифрования на публичных адресах (infra/conf/xray.go:250);
// trojan-ссылки оба генератора всегда оборачивают в TLS или REALITY
bool _xrayProhibitsPlaintextOutbound(
  String scheme,
  Uri uri,
  String Function(String) param,
) {
  if (scheme != 'vless') return false;
  final security = param('security');
  if (security.isNotEmpty && security != 'none') return false;
  final encryption = param('encryption');
  if (encryption.isNotEmpty && encryption != 'none') return false;
  return _xrayRequiresTransportSecurity(uri.host);
}

bool _xrayRequiresTransportSecurity(String rawHost) {
  var host = rawHost.trim();
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  if (host.isEmpty) return true;
  final ip = InternetAddress.tryParse(host);
  if (ip != null) {
    if (ip.isLoopback || ip.isLinkLocal) return false;
    final b = ip.rawAddress;
    if (b.length == 4) {
      final isPrivate =
          b[0] == 10 ||
          (b[0] == 172 && (b[1] & 0xf0) == 16) ||
          (b[0] == 192 && b[1] == 168);
      return !isPrivate;
    }
    if (b.length == 16) {
      final isPrivate = (b[0] & 0xfe) == 0xfc;
      return !isPrivate;
    }
    return true;
  }
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  final lower = host.toLowerCase();
  if (_dotlessDomainRe.hasMatch(lower)) return false;
  for (final suffix in _xrayPrivateDomainSuffixes) {
    if (lower == suffix || lower.endsWith('.$suffix')) return false;
  }
  return true;
}

// сверено по adapter/outbound/*.go mihomo 1.19.30 и infra/conf xray 26.7.28; если поля под транспорт нет,
// ядро молча пойдёт голым TCP
Set<VpnBackend> _transportBackends(
  String scheme,
  String type,
  String headerType,
) {
  // http-opts у TrojanOption нет
  if (scheme == 'trojan' &&
      headerType == 'http' &&
      (type.isEmpty || type == 'tcp' || type == 'raw')) {
    return const {VpnBackend.xray};
  }
  return switch ((scheme, type)) {
    // h2 xray 26 снёс, конфиг падает целиком (снаружи SOCKS port not ready).
    // trojan с h2 не берёт никто, его не трогаем
    ('vless' || 'vmess', 'http' || 'h2') => const {VpnBackend.mihomo},
    // mkcp-opts у VlessOption и TrojanOption нет, у VmessOption есть, но генератор его не собирает
    (_, 'kcp' || 'mkcp') => const {VpnBackend.xray},
    // xhttp у mihomo только у VLESS
    ('vmess' || 'trojan', 'xhttp' || 'splithttp') => const {VpnBackend.xray},
    _ => _bothCores,
  };
}

String? _schemeOf(String link) => RegExp(
  r'^([a-zA-Z][a-zA-Z0-9+.-]*)://',
).firstMatch(link)?.group(1)?.toLowerCase();

// mihomo связывает узлы через dialer-proxy (adapter/outbound/base.go), так умеет любой его исходящий, AmneziaWG тоже.
// hysteria v1 он не берёт вовсе (buildProxy)
Set<VpnBackend> chainHopBackends(String config) {
  final trimmed = config.trim();
  switch (detectServerFormat(trimmed)) {
    case ServerFormat.amneziaWg:
      return const {VpnBackend.mihomo};
    case ServerFormat.link:
      final scheme = _schemeOf(trimmed);
      final link = backendsForLink(trimmed);
      return {
        if (link.contains(VpnBackend.xray) &&
            ProxyChainConfig.xrayHopProtocols.contains(scheme))
          VpnBackend.xray,
        if (link.contains(VpnBackend.mihomo) &&
            !(scheme == 'hysteria' && HysteriaLinkParams.isV1(trimmed)))
          VpnBackend.mihomo,
      };
    default:
      return const {};
  }
}

Set<VpnBackend> chainBackends(ProxyChainConfig chain) {
  var common = _bothCores;
  for (final hop in chain.hops) {
    common = common.intersection(chainHopBackends(hop.config));
  }
  return common;
}

// узлы без общего ядра раньше собирал xray, ошибку назовёт генератор
Set<VpnBackend> _chainConfigBackends(String config) {
  final chain = ProxyChainConfig.tryParse(config);
  if (chain == null) return const {VpnBackend.xray};
  final common = chainBackends(chain);
  return common.isEmpty ? const {VpnBackend.xray} : common;
}

VpnBackend preferredBackend(String preference) =>
    preference == 'mihomo' && mihomoShipsHere
    ? VpnBackend.mihomo
    : VpnBackend.xray;

typedef VpnBackendChoice = ({
  VpnBackend backend,
  ServerFormat format,
  VpnCoreSkip? skip,
});

VpnBackendChoice resolveVpnBackend({
  required String config,
  required String preference,
  required bool mihomoAvailable,
}) {
  final format = detectServerFormat(config);
  final capable = switch (format) {
    ServerFormat.link => backendsForLink(config),
    ServerFormat.chain => _chainConfigBackends(config),
    _ => backendsForFormat(format),
  };

  if (capable.length == 1) {
    final only = capable.single;
    if (only == VpnBackend.mihomo && !mihomoAvailable) {
      return (backend: only, format: format, skip: VpnCoreSkip.platform);
    }
    final skip = switch (preference) {
      'mihomo' when only != VpnBackend.mihomo => _skipFor(format, only),
      'xray' when only != VpnBackend.xray => _skipFor(format, only),
      _ => null,
    };
    return (backend: only, format: format, skip: skip);
  }

  // всё, кроме mihomo, это xray: он исполняет любой формат, на нём отлажен путь по умолчанию
  final wantsMihomo = preference == 'mihomo';
  if (wantsMihomo && !mihomoAvailable) {
    return (
      backend: VpnBackend.xray,
      format: format,
      skip: VpnCoreSkip.platform,
    );
  }
  return (
    backend: wantsMihomo ? VpnBackend.mihomo : VpnBackend.xray,
    format: format,
    skip: null,
  );
}

VpnCoreSkip _skipFor(ServerFormat format, VpnBackend only) => switch (format) {
  ServerFormat.link =>
    only == VpnBackend.xray
        ? VpnCoreSkip.linkXrayOnly
        : VpnCoreSkip.linkMihomoOnly,
  ServerFormat.xrayJson => VpnCoreSkip.customConfig,
  ServerFormat.chain =>
    only == VpnBackend.xray
        ? VpnCoreSkip.chainXrayOnly
        : VpnCoreSkip.chainMihomoOnly,
  ServerFormat.clashYaml => VpnCoreSkip.clashConfig,
  ServerFormat.amneziaWg => VpnCoreSkip.amneziaWg,
  _ => VpnCoreSkip.customConfig,
};

// для лога, в UI локализованный текст
String vpnCoreSkipLogReason(VpnCoreSkip skip) => switch (skip) {
  VpnCoreSkip.customConfig => 'the server is a ready-made Xray JSON config',
  VpnCoreSkip.chainXrayOnly =>
    'mihomo cannot link some nodes of this proxy chain',
  VpnCoreSkip.chainMihomoOnly =>
    'this proxy chain has a node only mihomo can link',
  VpnCoreSkip.amneziaWg => 'the server is an AmneziaWG profile',
  VpnCoreSkip.clashConfig => 'the server is a ready-made Clash config',
  VpnCoreSkip.clashTemplate =>
    'its subscription brought a mihomo template with groups',
  VpnCoreSkip.linkXrayOnly =>
    'mihomo has no such transport for this '
        'protocol',
  VpnCoreSkip.linkMihomoOnly => 'Xray 26 does not support this link',
  VpnCoreSkip.platform => 'that core does not ship on this platform',
};

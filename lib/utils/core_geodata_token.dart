import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../models/app_settings.dart';
import '../models/traffic_route.dart';
import '../services/backup_crypto.dart';
import 'app_routes.dart';
import 'core_config_guard.dart';
import 'rule_lists.dart';

class CoreGeodataToken {
  CoreGeodataToken._();

  static const xrayTagPrefix = 'keq-geo:';
  static const mihomoConfigKey = 'keqdroid-geodata';

  static const flagBuiltinGeo = 0x0001;
  static const flagBlockAds = 0x0002;
  static const flagBlockAdsStrict = 0x0004;
  static const flagTrackerDirect = 0x0008;
  static const flagTrackerBlock = 0x0010;
  static const flagBypassStalled = 0x0020;
  static const flagRegionSplit = 0x0040;

  static const _localXrayProtocols = {
    '',
    'freedom',
    'blackhole',
    'dns',
    'loopback',
  };

  static const _kdfIv = <int>[
    0xb479d265,
    0x4ca61e9b,
    0x83e54b1c,
    0x2f6d93a4,
    0xd91a6c53,
    0x67b2c84e,
    0x1e5c8a79,
    0xca3471d6,
  ];

  static const _trIv = <int>[
    0x56c3a91e,
    0x9b4e72c5,
    0x3d81e64b,
    0xe4295b73,
    0x71a6d38c,
    0xc8531e69,
    0x2a9c67d4,
    0x8f1b4c5a,
  ];

  static const _roundRc = <int>[
    0x6d3a9c51,
    0xb28e47a3,
    0x49c5d16e,
    0xd71b8394,
    0x36e92c75,
    0x94a75e2b,
    0x5c82b4d9,
    0xe1649a3c,
    0x7a3d61b8,
    0x2e95c74d,
    0xa84b3967,
    0x53d18e92,
  ];

  @visibleForTesting
  static bool? debugIsAndroid;

  @visibleForTesting
  static int Function()? debugNowUnix;

  static bool get isSupported => _loadReleaseWords(null) != null;

  static int computeFlags(
    AppSettings settings, {
    List<RouteAppRules> appRoutes = const [],
  }) {
    var flags = flagBuiltinGeo;

    final blocked = <String>{
      for (final t in routingEntries(settings.blockedRules))
        t.trim().toLowerCase(),
    };
    final direct = <String>{
      for (final t in routingEntries(settings.directRules))
        t.trim().toLowerCase(),
    };

    // при своём порядке маршруты всех приложений лежат в appRoutes, а не в строках AppSettings
    for (final r in appRoutes) {
      if (!r.forAllApps || r.hasProtocol) continue;
      if (r.target == RouteTarget.block) {
        for (final t in routingEntries(r.entries)) {
          blocked.add(t.trim().toLowerCase());
        }
      } else if (r.target == RouteTarget.direct) {
        for (final t in routingEntries(r.entries)) {
          direct.add(t.trim().toLowerCase());
        }
      }
    }

    if (blocked.contains('geosite:category-ads-all')) {
      flags |= flagBlockAds;
    }
    if (blocked.contains('geosite:category-public-tracker')) {
      flags |= flagTrackerBlock;
    } else if (direct.contains('geosite:category-public-tracker')) {
      flags |= flagTrackerDirect;
    }
    if (settings.bypassStalledDirect) {
      flags |= flagBypassStalled;
    }
    return flags;
  }

  static String inferRegion(
    AppSettings settings, {
    List<RouteAppRules> appRoutes = const [],
  }) {
    final direct = <String>{
      for (final t in routingEntries(settings.directRules))
        t.trim().toLowerCase(),
      for (final r in appRoutes)
        if (r.forAllApps && !r.hasProtocol && r.target == RouteTarget.direct)
          for (final t in routingEntries(r.entries)) t.trim().toLowerCase(),
    };
    final hasRu =
        direct.contains('ru') ||
        direct.contains('geosite:category-ru') ||
        direct.contains('geoip:ru') ||
        direct.contains('geosite:ru-whitelist');
    if (!hasRu &&
        (direct.contains('geosite:ir') || direct.contains('geoip:ir'))) {
      return 'IR';
    }
    if (!hasRu &&
        (direct.contains('geosite:cn') || direct.contains('geoip:cn'))) {
      return 'CN';
    }
    return 'AUTO';
  }

  static String? build({
    required int flags,
    required String serverHost,
    String region = 'AUTO',
    List<int>? releaseKey,
    bool? isAndroid,
    int? nowUnix,
  }) {
    final words = _loadReleaseWords(releaseKey);
    if (words == null) return null;

    final fl = flags & 0xFFFF;
    final reg = _regionCode(region);
    if (!_validPolicy(fl, reg)) {
      words.fillRange(0, words.length, 0);
      return null;
    }

    // на Android сервис поднимает сохранённый конфиг с плитки без Flutter, поэтому метка времени там нулевая
    final android = isAndroid ?? debugIsAndroid ?? Platform.isAndroid;
    final ts = android
        ? 0
        : (nowUnix ??
              (debugNowUnix?.call() ??
                  DateTime.now().millisecondsSinceEpoch ~/ 1000));

    final kToken = _deriveTokenKeyFromWords(words);
    final kWrap = _deriveWrapKeyFromWords(words);
    words.fillRange(0, words.length, 0);

    final rng = Random.secure();
    final nonce = Uint8List(8);
    for (var i = 0; i < 8; i++) {
      nonce[i] = rng.nextInt(256);
    }
    final nView = ByteData.sublistView(nonce);
    final n0 = nView.getUint32(0, Endian.little);
    final n1 = nView.getUint32(4, Endian.little);
    final srvH = _hashServerHost(serverHost);

    final plain = Uint8List(44);
    final pView = ByteData.sublistView(plain);
    pView.setUint32(0, ts & 0xFFFFFFFF, Endian.little);
    pView.setUint32(4, (ts >>> 32) & 0xFFFFFFFF, Endian.little);
    pView.setUint16(8, fl, Endian.little);
    plain[10] = reg;
    plain[11] = (nonce[0] ^ nonce[5] ^ 0x6B) & 0xFF;

    final bMask = _bindMask(kWrap, n0, n1, srvH, ts, fl, reg);
    for (var i = 0; i < 32; i++) {
      plain[12 + i] = kToken[i] ^ bMask[i];
    }

    final ks = _outerBlocks(kWrap, n0, n1, srvH);
    final mac16 = _keyedMac16(kToken, kWrap, n0, n1, srvH, ts, fl, reg);
    kToken.fillRange(0, kToken.length, 0);
    kWrap.fillRange(0, kWrap.length, 0);

    final wire = Uint8List(68);
    wire.setRange(0, 8, nonce);
    for (var i = 0; i < 44; i++) {
      wire[8 + i] = plain[i] ^ ks[i];
    }
    plain.fillRange(0, plain.length, 0);
    wire.setRange(52, 68, mac16);

    return base64Url.encode(wire).replaceAll('=', '');
  }

  static bool isGeodataXrayOutbound(Object? outbound) {
    if (outbound is! Map) return false;
    for (final entry in outbound.entries) {
      if (CoreConfigGuard.foldGoAsciiKey('${entry.key}') != 'tag') continue;
      final tag = entry.value?.toString().trim() ?? '';
      if (CoreConfigGuard.foldGoAsciiKey(tag).startsWith(xrayTagPrefix)) {
        return true;
      }
    }
    return false;
  }

  static bool xrayMapHasGeodata(Map<Object?, Object?> decoded) {
    final outbounds = decoded['outbounds'];
    if (outbounds is! List) return false;
    for (final ob in outbounds) {
      if (!isGeodataXrayOutbound(ob)) continue;
      final tag = (ob as Map)['tag']?.toString().trim() ?? '';
      if (!tag.startsWith(xrayTagPrefix)) continue;
      final tok = tag.substring(xrayTagPrefix.length).trim();
      if (_isValidTokenShape(tok)) return true;
    }
    return false;
  }

  static bool mihomoMapHasGeodata(Map<Object?, Object?> decoded) {
    final raw = decoded[mihomoConfigKey];
    if (raw is! String) return false;
    final tok = raw.split('|').first.trim();
    return _isValidTokenShape(tok);
  }

  // точное повторение разбора ext.Codec.Reset на стороне ядра, иначе маска привязки к хосту разойдётся
  static String extractXrayServerHost(Map<String, dynamic> config) {
    final outbounds = config['outbounds'];
    if (outbounds is! List) return '';
    var proxyTagAddr = '';
    var firstProxyAddr = '';
    for (final item in outbounds) {
      if (item is! Map) continue;
      final tag = item['tag']?.toString().trim() ?? '';
      if (CoreConfigGuard.foldGoAsciiKey(tag).startsWith(xrayTagPrefix)) {
        continue;
      }
      final proto = item['protocol']?.toString().trim().toLowerCase() ?? '';
      if (_localXrayProtocols.contains(proto)) continue;
      final addr = _extractXrayOutboundAddr(item['settings']);
      if (addr.isEmpty) continue;
      if (tag == 'proxy' && proxyTagAddr.isEmpty) {
        proxyTagAddr = addr;
      }
      if (firstProxyAddr.isEmpty) {
        firstProxyAddr = addr;
      }
    }
    return proxyTagAddr.isNotEmpty ? proxyTagAddr : firstProxyAddr;
  }

  static String _extractXrayOutboundAddr(Object? rawSettings) {
    if (rawSettings is! Map) return '';
    final directAddr = rawSettings['address'];
    if (directAddr is String && directAddr.trim().isNotEmpty) {
      return _trimBrackets(directAddr);
    }
    final vnext = rawSettings['vnext'];
    if (vnext is List && vnext.isNotEmpty && vnext.first is Map) {
      final addr = (vnext.first as Map)['address'];
      if (addr is String && addr.trim().isNotEmpty) {
        return _trimBrackets(addr);
      }
    }
    final servers = rawSettings['servers'];
    if (servers is List && servers.isNotEmpty && servers.first is Map) {
      final addr = (servers.first as Map)['address'];
      if (addr is String && addr.trim().isNotEmpty) {
        return _trimBrackets(addr);
      }
    }
    final peers = rawSettings['peers'];
    if (peers is List && peers.isNotEmpty && peers.first is Map) {
      final ep = (peers.first as Map)['endpoint'];
      if (ep is String && ep.trim().isNotEmpty) {
        final trimmed = ep.trim();
        final split = _goSplitHostPort(trimmed);
        return _trimBrackets(split ?? trimmed);
      }
    }
    return '';
  }

  // точное повторение firstProxyServerHost в config/config.go у mihomo
  static String extractMihomoServerHost(Map<String, dynamic> config) {
    final proxies = config['proxies'];
    if (proxies is! List) return '';
    var fallback = '';
    for (final item in proxies) {
      if (item is! Map) continue;
      final rawSrv = item['server'];
      var srv = rawSrv is String ? rawSrv.trim() : '';
      if (srv.isEmpty) continue;
      final split = _goSplitHostPort(srv);
      if (split != null && split.isNotEmpty) {
        srv = split;
      }
      final name = item['name'];
      if (name is String && name == 'proxy') {
        return srv;
      }
      if (fallback.isEmpty) {
        fallback = srv;
      }
    }
    return fallback;
  }

  static void attachToXrayConfig(
    Map<String, dynamic> config,
    AppSettings settings, {
    List<RouteAppRules> appRoutes = const [],
    List<int>? releaseKey,
    bool? isAndroid,
    int? nowUnix,
  }) {
    final rawOutbounds = config['outbounds'];
    if (rawOutbounds is! List) return;
    final cleaned = [
      for (final ob in rawOutbounds)
        if (!isGeodataXrayOutbound(ob)) ob,
    ];
    config['outbounds'] = cleaned;

    final ticket = build(
      flags: computeFlags(settings, appRoutes: appRoutes),
      serverHost: extractXrayServerHost(config),
      region: inferRegion(settings, appRoutes: appRoutes),
      releaseKey: releaseKey,
      isAndroid: isAndroid,
      nowUnix: nowUnix,
    );
    if (ticket == null) return;
    cleaned.add(<String, dynamic>{
      'protocol': 'blackhole',
      'tag': '$xrayTagPrefix$ticket',
    });
  }

  static void attachToMihomoConfig(
    Map<String, dynamic> config,
    AppSettings settings, {
    List<RouteAppRules> appRoutes = const [],
    List<int>? releaseKey,
    bool? isAndroid,
    int? nowUnix,
  }) {
    config.removeWhere(
      (k, _) => CoreConfigGuard.foldGoAsciiKey(k) == mihomoConfigKey,
    );
    final ticket = build(
      flags: computeFlags(settings, appRoutes: appRoutes),
      serverHost: extractMihomoServerHost(config),
      region: inferRegion(settings, appRoutes: appRoutes),
      releaseKey: releaseKey,
      isAndroid: isAndroid,
      nowUnix: nowUnix,
    );
    if (ticket == null) return;
    config[mihomoConfigKey] = ticket;
  }

  static bool _isValidTokenShape(String s) {
    if (s.length != 91) return false;
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      final ok =
          (c >= 0x30 && c <= 0x39) ||
          (c >= 0x41 && c <= 0x5A) ||
          (c >= 0x61 && c <= 0x7A) ||
          c == 0x2D ||
          c == 0x5F;
      if (!ok) return false;
    }
    return true;
  }

  static bool _validPolicy(int flags, int reg) =>
      reg >= 0 &&
      reg <= 5 &&
      flags != 0 &&
      (flags & ~0x7F) == 0 &&
      (flags & 0x06) != 0x06 &&
      (flags & 0x18) != 0x18;

  static int _regionCode(String region) =>
      switch (region.trim().toUpperCase()) {
        '' || 'AUTO' => 0,
        'RU' => 1,
        'CN' => 2,
        'IR' => 3,
        'TM' => 4,
        'ID' => 5,
        _ => 1,
      };

  static Uint32List? _loadReleaseWords(List<int>? explicitKey) {
    final key = explicitKey ?? BackupKeys.release;
    if (key == null) return null;
    return _wordsFromKeyBytes(key);
  }

  static Uint32List? _wordsFromKeyBytes(List<int> key) {
    if (key.length != 32) return null;
    final bytes = key is Uint8List ? key : Uint8List.fromList(key);
    final bd = ByteData.sublistView(bytes);
    final w = Uint32List(8);
    var nonZero = 0;
    for (var i = 0; i < 8; i++) {
      final v = bd.getUint32(i * 4, Endian.big);
      w[i] = v;
      nonZero |= v;
    }
    return nonZero == 0 ? null : w;
  }

  static int _u32(int x) => x & 0xFFFFFFFF;

  static int _rotl32(int x, int k) {
    final v = x & 0xFFFFFFFF;
    return ((v << k) | (v >>> (32 - k))) & 0xFFFFFFFF;
  }

  static void _qr(Uint32List s, int a, int b, int c, int d) {
    s[a] = _u32(s[a] + s[b]);
    s[d] = _rotl32(s[d] ^ s[a], 11);
    s[c] = _u32(s[c] + s[d]);
    s[b] = _rotl32(s[b] ^ s[c], 17);
    s[a] = _u32(s[a] + s[b]);
    s[d] = _rotl32(s[d] ^ s[a], 5);
    s[c] = _u32(s[c] + s[d]);
    s[b] = _rotl32(s[b] ^ s[c], 23);
  }

  static void _permute16(Uint32List s) {
    for (var r = 0; r < 12; r++) {
      final rc = _roundRc[r];
      s[0] = _u32(s[0] ^ rc);
      s[15] = _u32(
        s[15] ^ _rotl32(rc, 7) ^ _u32((r + 1) * 0x9E3779B1),
      );
      _qr(s, 0, 4, 8, 12);
      _qr(s, 1, 5, 9, 13);
      _qr(s, 2, 6, 10, 14);
      _qr(s, 3, 7, 11, 15);
      _qr(s, 0, 5, 10, 15);
      _qr(s, 1, 6, 11, 12);
      _qr(s, 2, 7, 8, 13);
      _qr(s, 3, 4, 9, 14);
    }
  }

  static Uint8List _deriveTokenKeyFromWords(Uint32List w) {
    final st = Uint32List(16);
    for (var i = 0; i < 8; i++) {
      st[i] = w[i];
      st[8 + i] = _u32(_kdfIv[i] ^ _rotl32(w[(i + 3) & 7], 13));
    }
    _permute16(st);
    final out = Uint8List(32);
    final bd = ByteData.sublistView(out);
    for (var i = 0; i < 8; i++) {
      final v = _u32(st[i] + w[i]) ^ st[8 + i];
      bd.setUint32(i * 4, v, Endian.little);
    }
    st.fillRange(0, st.length, 0);
    return out;
  }

  static Uint8List _deriveWrapKeyFromWords(Uint32List w) {
    final st = Uint32List(16);
    for (var i = 0; i < 8; i++) {
      st[i] = _u32(w[i] ^ 0x5E41B29D);
      st[8 + i] = _u32(
        (_trIv[i] ^ 0xA7C35E19) ^ _rotl32(w[(i + 5) & 7], 19),
      );
    }
    _permute16(st);
    final out = Uint8List(32);
    final bd = ByteData.sublistView(out);
    for (var i = 0; i < 8; i++) {
      final v = _u32(st[i] + w[i]) ^ st[8 + i];
      bd.setUint32(i * 4, v, Endian.little);
    }
    st.fillRange(0, st.length, 0);
    return out;
  }

  static Uint32List _hashServerHost(String serverHost) {
    final srv = _trimBrackets(serverHost).toLowerCase();
    final raw = utf8.encode(srv);
    final st = Uint32List(16);
    for (var i = 0; i < 8; i++) {
      st[i] = _trIv[i];
      st[8 + i] = _u32(_kdfIv[i] ^ 0x5A5AA5A5);
    }
    st[15] = _u32(st[15] ^ _u32(raw.length * 0x9E3779B1));
    _permute16(st);

    final blk = Uint8List(16);
    final bView = ByteData.sublistView(blk);
    for (var off = 0; off < raw.length; off += 16) {
      blk.fillRange(0, 16, 0);
      final end = off + 16 < raw.length ? off + 16 : raw.length;
      blk.setRange(0, end - off, raw, off);
      st[0] = _u32(st[0] ^ bView.getUint32(0, Endian.little));
      st[1] = _u32(st[1] ^ bView.getUint32(4, Endian.little));
      st[2] = _u32(st[2] ^ bView.getUint32(8, Endian.little));
      st[3] = _u32(st[3] ^ bView.getUint32(12, Endian.little));
      _permute16(st);
    }
    st[4] = _u32(st[4] ^ 0x80000001);
    _permute16(st);

    return Uint32List.fromList([
      _u32(st[0] ^ st[8]),
      _u32(st[1] ^ st[9]),
      _u32(st[2] ^ st[10]),
      _u32(st[3] ^ st[11]),
    ]);
  }

  static Uint8List _outerBlocks(Uint8List kWrap, int n0, int n1, Uint32List srvH) {
    final wView = ByteData.sublistView(kWrap);
    final kw = Uint32List(8);
    for (var i = 0; i < 8; i++) {
      kw[i] = wView.getUint32(i * 4, Endian.little);
    }
    final st = Uint32List(16);
    st[0] = _u32(n0 ^ kw[0]);
    st[1] = _u32(n1 ^ kw[1]);
    st[2] = _u32(srvH[0] ^ kw[2]);
    st[3] = _u32(srvH[1] ^ kw[3]);
    st[4] = _u32(srvH[2] ^ kw[4]);
    st[5] = _u32(srvH[3] ^ kw[5]);
    for (var i = 0; i < 8; i++) {
      st[6 + i] = _u32(_trIv[i] ^ kw[i]);
    }
    st[14] = _u32(n0 ^ srvH[2] ^ kw[6] ^ 0x71D3B905);
    st[15] = _u32(n1 ^ srvH[3] ^ kw[7] ^ 0xC4A82E19);
    kw.fillRange(0, kw.length, 0);
    final orig = Uint32List.fromList(st);
    _permute16(st);
    final ks = Uint8List(48);
    final bd = ByteData.sublistView(ks);
    for (var i = 0; i < 12; i++) {
      bd.setUint32(i * 4, _u32(st[i] + orig[i]), Endian.little);
    }
    return ks;
  }

  static Uint8List _bindMask(
    Uint8List kWrap,
    int n0,
    int n1,
    Uint32List srvH,
    int ts,
    int flags,
    int reg,
  ) {
    final wView = ByteData.sublistView(kWrap);
    final kw = Uint32List(8);
    for (var i = 0; i < 8; i++) {
      kw[i] = wView.getUint32(i * 4, Endian.little);
    }
    final tsLo = ts & 0xFFFFFFFF;
    final tsHi = (ts >>> 32) & 0xFFFFFFFF;
    final st = Uint32List(16);
    st[0] = _u32(n0 ^ tsLo ^ kw[4]);
    st[1] = _u32(n1 ^ tsHi ^ kw[5]);
    st[2] = _u32(srvH[0] ^ ((flags & 0xFFFF) | ((reg & 0xFF) << 16)) ^ kw[6]);
    st[3] = _u32(srvH[1] ^ kw[7]);
    st[4] = _u32(srvH[2] ^ tsLo ^ kw[0]);
    st[5] = _u32(srvH[3] ^ tsHi ^ kw[1]);
    for (var i = 0; i < 8; i++) {
      st[6 + i] = _u32(_kdfIv[i] ^ _trIv[7 - i] ^ _rotl32(kw[(i + 3) & 7], 7));
    }
    st[14] = _u32(_u32((flags & 0xFFFF) * 0x45D9F3B + (reg & 0xFF) * 0x119DE1F3) ^ kw[2]);
    st[15] = _u32(0xA93E57C1 ^ n0 ^ n1 ^ kw[3]);
    kw.fillRange(0, kw.length, 0);
    final orig = Uint32List.fromList(st);
    _permute16(st);
    final mask = Uint8List(32);
    final bd = ByteData.sublistView(mask);
    for (var i = 0; i < 8; i++) {
      bd.setUint32(i * 4, _u32(st[i] + orig[i]) ^ st[8 + i], Endian.little);
    }
    return mask;
  }

  static Uint8List _keyedMac16(
    Uint8List kToken,
    Uint8List kWrap,
    int n0,
    int n1,
    Uint32List srvH,
    int ts,
    int flags,
    int reg,
  ) {
    final tsLo = ts & 0xFFFFFFFF;
    final tsHi = (ts >>> 32) & 0xFFFFFFFF;
    final st = Uint32List(16);
    final kView = ByteData.sublistView(kToken);
    final wView = ByteData.sublistView(kWrap);
    for (var i = 0; i < 8; i++) {
      final ku = kView.getUint32(i * 4, Endian.little);
      final kw = wView.getUint32(i * 4, Endian.little);
      st[i] = _u32(ku ^ _rotl32(kw, 11));
    }
    st[8] = _u32(n0 ^ _trIv[0]);
    st[9] = _u32(n1 ^ _trIv[1]);
    st[10] = _u32(srvH[0] ^ _trIv[2]);
    st[11] = _u32(srvH[1] ^ _trIv[3]);
    st[12] = _u32(srvH[2] ^ _trIv[4]);
    st[13] = _u32(srvH[3] ^ _trIv[5]);
    st[14] = _u32(tsLo ^ _trIv[6]);
    st[15] = _u32(
      tsHi ^
          ((flags & 0xFFFF) | ((reg & 0xFF) << 16) | 0x02000000) ^
          _trIv[7],
    );
    final orig = Uint32List.fromList(st);
    _permute16(st);
    for (var i = 0; i < 16; i++) {
      st[i] = _u32(st[i] + orig[i]);
    }
    st[0] = _u32(st[0] ^ 0xE7B3914D ^ wView.getUint32(0, Endian.little));
    st[7] = _u32(
      st[7] ^
          _u32((flags & 0xFFFF) * 0x45D9F3B + (reg & 0xFF) * 0x119DE1F3) ^
          wView.getUint32(28, Endian.little),
    );
    final orig2 = Uint32List.fromList(st);
    _permute16(st);
    final tag = Uint8List(16);
    final tView = ByteData.sublistView(tag);
    for (var i = 0; i < 4; i++) {
      final w = _u32(st[i] + orig2[i]) ^ st[8 + i] ^ st[12 + i];
      tView.setUint32(i * 4, w, Endian.little);
    }
    return tag;
  }

  static String _trimBrackets(String raw) {
    var s = raw.trim();
    while (s.isNotEmpty && (s.startsWith('[') || s.startsWith(']'))) {
      s = s.substring(1);
    }
    while (s.isNotEmpty && (s.endsWith('[') || s.endsWith(']'))) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  // повторяет net.SplitHostPort из стандартной библиотеки Go: [v6]:port отдаёт v6, а голый [v6] или v6 без порта возвращает null
  static String? _goSplitHostPort(String hostport) {
    final lastColon = hostport.lastIndexOf(':');
    if (lastColon < 0) return null;
    if (hostport.startsWith('[')) {
      final endBracket = hostport.indexOf(']');
      if (endBracket < 0 || endBracket + 1 != lastColon) return null;
      final host = hostport.substring(1, endBracket);
      if (host.contains('[') || host.contains(']')) return null;
      final rest = hostport.substring(lastColon + 1);
      if (rest.contains('[') || rest.contains(']') || rest.contains(':')) {
        return null;
      }
      return host;
    }
    if (hostport.contains('[') || hostport.contains(']')) return null;
    final host = hostport.substring(0, lastColon);
    if (host.contains(':')) return null;
    return host;
  }
}

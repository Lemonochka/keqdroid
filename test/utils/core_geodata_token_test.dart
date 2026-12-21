import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_internals.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/traffic_route.dart';
import 'package:keqdroid/services/app_internals_service.dart';
import 'package:keqdroid/services/backup_crypto.dart';
import 'package:keqdroid/services/geo_asset_service.dart';
import 'package:keqdroid/services/settings_backup_service.dart';
import 'package:keqdroid/tunnel/geodata_ipc_helper.dart';
import 'package:keqdroid/tunnel/macos_tunnel_backend.dart';
import 'package:keqdroid/tunnel/tunnel_state.dart';
import 'package:keqdroid/tunnel/vpn_backend.dart';
import 'package:keqdroid/utils/app_routes.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/core_config_guard.dart';
import 'package:keqdroid/utils/core_geodata_token.dart';
import 'package:keqdroid/utils/geo_asset_index.dart';
import 'package:keqdroid/utils/geo_rule_sanitizer.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/proxy_chain.dart';
import 'package:keqdroid/utils/routing_presets.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';
import 'package:keqdroid/utils/traffic_routes.dart';

import '../helpers/test_storage.dart';

const _kdfIv = <int>[
  0xb479d265,
  0x4ca61e9b,
  0x83e54b1c,
  0x2f6d93a4,
  0xd91a6c53,
  0x67b2c84e,
  0x1e5c8a79,
  0xca3471d6,
];

const _trIv = <int>[
  0x56c3a91e,
  0x9b4e72c5,
  0x3d81e64b,
  0xe4295b73,
  0x71a6d38c,
  0xc8531e69,
  0x2a9c67d4,
  0x8f1b4c5a,
];

const _roundRc = <int>[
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

int _u32(int x) => x & 0xFFFFFFFF;

int _rotl32(int x, int k) {
  final v = x & 0xFFFFFFFF;
  return ((v << k) | (v >>> (32 - k))) & 0xFFFFFFFF;
}

void _qr(Uint32List s, int a, int b, int c, int d) {
  s[a] = _u32(s[a] + s[b]);
  s[d] = _rotl32(s[d] ^ s[a], 11);
  s[c] = _u32(s[c] + s[d]);
  s[b] = _rotl32(s[b] ^ s[c], 17);
  s[a] = _u32(s[a] + s[b]);
  s[d] = _rotl32(s[d] ^ s[a], 5);
  s[c] = _u32(s[c] + s[d]);
  s[b] = _rotl32(s[b] ^ s[c], 23);
}

void _permute16(Uint32List s) {
  for (var r = 0; r < 12; r++) {
    final rc = _roundRc[r];
    s[0] = _u32(s[0] ^ rc);
    s[15] = _u32(s[15] ^ _rotl32(rc, 7) ^ _u32((r + 1) * 0x9E3779B1));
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

Uint8List _deriveStaticKey(List<int> releaseKey) {
  final bytes = Uint8List.fromList(releaseKey);
  final bd = ByteData.sublistView(bytes);
  final w = Uint32List(8);
  for (var i = 0; i < 8; i++) {
    w[i] = bd.getUint32(i * 4, Endian.big);
  }
  final st = Uint32List(16);
  for (var i = 0; i < 8; i++) {
    st[i] = w[i];
    st[8 + i] = _u32(_kdfIv[i] ^ _rotl32(w[(i + 3) & 7], 13));
  }
  _permute16(st);
  final out = Uint8List(32);
  final outView = ByteData.sublistView(out);
  for (var i = 0; i < 8; i++) {
    outView.setUint32(i * 4, _u32(st[i] + w[i]) ^ st[8 + i], Endian.little);
  }
  return out;
}

Uint8List _deriveWrapKey(List<int> releaseKey) {
  final bytes = Uint8List.fromList(releaseKey);
  final bd = ByteData.sublistView(bytes);
  final w = Uint32List(8);
  for (var i = 0; i < 8; i++) {
    w[i] = bd.getUint32(i * 4, Endian.big);
  }
  final st = Uint32List(16);
  for (var i = 0; i < 8; i++) {
    st[i] = _u32(w[i] ^ 0x5E41B29D);
    st[8 + i] = _u32((_trIv[i] ^ 0xA7C35E19) ^ _rotl32(w[(i + 5) & 7], 19));
  }
  _permute16(st);
  final out = Uint8List(32);
  final outView = ByteData.sublistView(out);
  for (var i = 0; i < 8; i++) {
    outView.setUint32(i * 4, _u32(st[i] + w[i]) ^ st[8 + i], Endian.little);
  }
  return out;
}

Uint32List _hashServerHost(String serverHost) {
  var s = serverHost.trim();
  while (s.isNotEmpty && (s.startsWith('[') || s.startsWith(']'))) {
    s = s.substring(1);
  }
  while (s.isNotEmpty && (s.endsWith('[') || s.endsWith(']'))) {
    s = s.substring(0, s.length - 1);
  }
  final raw = utf8.encode(s.toLowerCase());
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

Uint8List _outerBlocks(Uint8List kWrap, int n0, int n1, Uint32List srvH) {
  final wView = ByteData.sublistView(kWrap);
  final kw = Uint32List(8);
  for (var i = 0; i < 8; i++) {
    kw[i] = wView.getUint32(i * 4, Endian.little);
  }
  final st = Uint32List(16)
    ..[0] = _u32(n0 ^ kw[0])
    ..[1] = _u32(n1 ^ kw[1])
    ..[2] = _u32(srvH[0] ^ kw[2])
    ..[3] = _u32(srvH[1] ^ kw[3])
    ..[4] = _u32(srvH[2] ^ kw[4])
    ..[5] = _u32(srvH[3] ^ kw[5]);
  for (var i = 0; i < 8; i++) {
    st[6 + i] = _u32(_trIv[i] ^ kw[i]);
  }
  st[14] = _u32(n0 ^ srvH[2] ^ kw[6] ^ 0x71D3B905);
  st[15] = _u32(n1 ^ srvH[3] ^ kw[7] ^ 0xC4A82E19);
  final orig = Uint32List.fromList(st);
  _permute16(st);
  final ks = Uint8List(48);
  final bd = ByteData.sublistView(ks);
  for (var i = 0; i < 12; i++) {
    bd.setUint32(i * 4, _u32(st[i] + orig[i]), Endian.little);
  }
  return ks;
}

Uint8List _bindMask(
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
  final st = Uint32List(16)
    ..[0] = _u32(n0 ^ tsLo ^ kw[4])
    ..[1] = _u32(n1 ^ tsHi ^ kw[5])
    ..[2] = _u32(srvH[0] ^ ((flags & 0xFFFF) | ((reg & 0xFF) << 16)) ^ kw[6])
    ..[3] = _u32(srvH[1] ^ kw[7])
    ..[4] = _u32(srvH[2] ^ tsLo ^ kw[0])
    ..[5] = _u32(srvH[3] ^ tsHi ^ kw[1]);
  for (var i = 0; i < 8; i++) {
    st[6 + i] = _u32(_kdfIv[i] ^ _trIv[7 - i] ^ _rotl32(kw[(i + 3) & 7], 7));
  }
  st[14] = _u32(_u32((flags & 0xFFFF) * 0x45D9F3B + (reg & 0xFF) * 0x119DE1F3) ^ kw[2]);
  st[15] = _u32(0xA93E57C1 ^ n0 ^ n1 ^ kw[3]);
  final orig = Uint32List.fromList(st);
  _permute16(st);
  final mask = Uint8List(32);
  final bd = ByteData.sublistView(mask);
  for (var i = 0; i < 8; i++) {
    bd.setUint32(i * 4, _u32(st[i] + orig[i]) ^ st[8 + i], Endian.little);
  }
  return mask;
}

Uint8List _keyedMac16(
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
    tsHi ^ ((flags & 0xFFFF) | ((reg & 0xFF) << 16) | 0x02000000) ^ _trIv[7],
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
    tView.setUint32(
      i * 4,
      _u32(st[i] + orig2[i]) ^ st[8 + i] ^ st[12 + i],
      Endian.little,
    );
  }
  return tag;
}

void main() {
  const sampleVless =
      'vless://11111111-2222-3333-4444-555555555555@edge.example.com:443'
      '?encryption=none&security=tls&sni=edge.example.com&type=tcp#Edge';
  const sampleVlessV6 =
      'vless://11111111-2222-3333-4444-555555555555@[2001:db8::42]:443'
      '?encryption=none&security=tls&sni=edge.example.com&type=tcp#EdgeV6';

  final fakeReleaseKey = List<int>.generate(32, (i) => (i * 7 + 13) & 0xFF);

  setUp(() {
    Socks5Credentials().init('testuser', 'testpass');
    BackupKeys.releaseOverride = null;
    BackupKeys.noReleaseKey = false;
    CoreGeodataToken.debugIsAndroid = false;
    CoreGeodataToken.debugNowUnix = () => 1765650000;
  });

  tearDown(() {
    BackupKeys.releaseOverride = null;
    BackupKeys.noReleaseKey = false;
    CoreGeodataToken.debugIsAndroid = null;
    CoreGeodataToken.debugNowUnix = null;
  });

  ({int flags, int ts, Uint8List kCand, String region})? tryUnwrapLikeCore(
    String rawTicket,
    String serverHost, {
    Uint8List? wrapOverride,
  }) {
    final kWrap = wrapOverride ?? _deriveWrapKey(fakeReleaseKey);
    final clean = rawTicket.startsWith(CoreGeodataToken.xrayTagPrefix)
        ? rawTicket.substring(CoreGeodataToken.xrayTagPrefix.length).trim()
        : rawTicket.trim();
    if (clean.length != 91) return null;
    var b64 = clean;
    while (b64.length % 4 != 0) {
      b64 += '=';
    }
    final Uint8List wire;
    try {
      wire = base64Url.decode(b64);
    } catch (_) {
      return null;
    }
    if (wire.length != 68) return null;

    final wView = ByteData.sublistView(wire);
    final n0 = wView.getUint32(0, Endian.little);
    final n1 = wView.getUint32(4, Endian.little);
    final srvH = _hashServerHost(serverHost);
    final ks = _outerBlocks(kWrap, n0, n1, srvH);
    final plain = Uint8List(44);
    for (var i = 0; i < 44; i++) {
      plain[i] = wire[8 + i] ^ ks[i];
    }
    if (plain[11] != ((wire[0] ^ wire[5] ^ 0x6B) & 0xFF)) {
      return null;
    }
    final pView = ByteData.sublistView(plain);
    final tsLo = pView.getUint32(0, Endian.little);
    final tsHi = pView.getUint32(4, Endian.little);
    final ts = tsLo | (tsHi << 32);
    final flags = pView.getUint16(8, Endian.little);
    final reg = plain[10];
    if (reg > 5 ||
        flags == 0 ||
        (flags & ~0x7F) != 0 ||
        (flags & 0x06) == 0x06 ||
        (flags & 0x18) == 0x18) {
      return null;
    }
    final bMask = _bindMask(kWrap, n0, n1, srvH, ts, flags, reg);
    final kCand = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      kCand[i] = plain[12 + i] ^ bMask[i];
    }
    final wantMac = _keyedMac16(kCand, kWrap, n0, n1, srvH, ts, flags, reg);
    var diff = 0;
    for (var i = 0; i < 16; i++) {
      diff |= wantMac[i] ^ wire[52 + i];
    }
    if (diff != 0) return null;
    const regNames = ['AUTO', 'RU', 'CN', 'IR', 'TM', 'ID'];
    return (flags: flags, ts: ts, kCand: kCand, region: regNames[reg]);
  }

  ({int flags, int ts, Uint8List kCand, String region}) unwrapTicketLikeCore(
    String rawTicket,
    String serverHost,
  ) {
    final res = tryUnwrapLikeCore(rawTicket, serverHost);
    expect(res, isNotNull);
    return res!;
  }

  test('без релизного ключа конфиги собираются без полей встроенной базы', () {
    BackupKeys.noReleaseKey = true;

    final xrayRaw = ConfigGeneratorV2.generateConfig(
      sampleVless,
      const AppSettings(),
    );
    expect(xrayRaw, isNot(contains('keq-geo:')));

    final mihomoRaw = MihomoConfigGen.generate(
      sampleVless,
      const AppSettings(),
      socksPort: 2080,
      httpPort: 2081,
    );
    expect(mihomoRaw, isNot(contains('keqdroid-geodata')));
  });

  test('пробные конфиги пинга не несут токен базы даже с релизным ключом', () {
    BackupKeys.releaseOverride = fakeReleaseKey;

    final xrayPing = ConfigGeneratorV2.generatePingConfig(
      sampleVless,
      const AppSettings(),
      socksPort: 28150,
    );
    expect(xrayPing, isNot(contains('keq-geo:')));

    final mihomoPing = MihomoConfigGen.generatePingConfig(
      sampleVless,
      const AppSettings(),
      socksPort: 28150,
    );
    expect(mihomoPing, isNot(contains('keqdroid-geodata')));
  });

  test('маска и 128-битный MAC тикета сходятся с распаковкой ядра и отвергают подмену любого бита', () {
    BackupKeys.releaseOverride = fakeReleaseKey;
    final expectedKStatic = _deriveStaticKey(fakeReleaseKey);

    final xrayMap =
        jsonDecode(
              ConfigGeneratorV2.generateConfig(sampleVless, const AppSettings()),
            )
            as Map<String, dynamic>;
    final xrayTag = ((xrayMap['outbounds'] as List).last as Map)['tag'] as String;
    final unwrappedXray = unwrapTicketLikeCore(xrayTag, 'edge.example.com');
    expect(unwrappedXray.kCand, expectedKStatic);
    expect(unwrappedXray.ts, 1765650000);
    expect(
      unwrappedXray.flags,
      CoreGeodataToken.flagBuiltinGeo | CoreGeodataToken.flagBypassStalled,
    );

    // Чужой serverHost, отсутствие kWrap и переворот любого из 68 байтов тикета отвергаются MAC
    expect(tryUnwrapLikeCore(xrayTag, 'evil.example.com'), isNull);
    expect(
      tryUnwrapLikeCore(
        xrayTag,
        'edge.example.com',
        wrapOverride: Uint8List(32),
      ),
      isNull,
    );
    expect(
      tryUnwrapLikeCore(
        xrayTag,
        'edge.example.com',
        wrapOverride: expectedKStatic,
      ),
      isNull,
    );
    final cleanTok = xrayTag.substring(CoreGeodataToken.xrayTagPrefix.length);
    var padded = cleanTok;
    while (padded.length % 4 != 0) {
      padded += '=';
    }
    final rawWire = base64Url.decode(padded);
    for (var i = 0; i < rawWire.length; i++) {
      final tampered = Uint8List.fromList(rawWire);
      tampered[i] ^= 0x01;
      final tamperedTok = base64Url.encode(tampered).replaceAll('=', '');
      expect(
        tryUnwrapLikeCore(tamperedTok, 'edge.example.com'),
        isNull,
        reason: 'подмена байта $i должна отвергаться MAC',
      );
    }

    // IPv6: у xray скобки сняты, у mihomo сервер хранится без скобок и тоже сходится
    final xrayV6 =
        jsonDecode(
              ConfigGeneratorV2.generateConfig(
                sampleVlessV6,
                const AppSettings(),
              ),
            )
            as Map<String, dynamic>;
    final xrayV6Tag =
        ((xrayV6['outbounds'] as List).last as Map)['tag'] as String;
    expect(unwrapTicketLikeCore(xrayV6Tag, '2001:db8::42').kCand, expectedKStatic);

    final mihomoV6 = MihomoConfigGen.build(
      sampleVlessV6,
      const AppSettings(),
      socksPort: 2080,
    );
    expect(
      unwrapTicketLikeCore(
        mihomoV6[CoreGeodataToken.mihomoConfigKey] as String,
        '2001:db8::42',
      ).kCand,
      expectedKStatic,
    );

    // Цепочка из двух узлов: оба ядра вяжут тикет к выходному узлу под именем proxy
    final chain = ProxyChainConfig(
      name: 'Chain',
      hops: const [
        ProxyChainHop(name: 'Entry', config: sampleVless),
        ProxyChainHop(
          name: 'Exit',
          config:
              'vless://11111111-2222-3333-4444-555555555555@exit.node.example:443'
              '?encryption=none&security=tls&sni=exit.node.example&type=tcp#Exit',
        ),
      ],
    ).encode();
    final chainXray =
        jsonDecode(ConfigGeneratorV2.generateConfig(chain, const AppSettings()))
            as Map<String, dynamic>;
    expect(
      unwrapTicketLikeCore(
        ((chainXray['outbounds'] as List).last as Map)['tag'] as String,
        'exit.node.example',
      ).kCand,
      expectedKStatic,
    );
    final chainMihomo = MihomoConfigGen.build(
      chain,
      const AppSettings(),
      socksPort: 2080,
    );
    expect(
      unwrapTicketLikeCore(
        chainMihomo[CoreGeodataToken.mihomoConfigKey] as String,
        'exit.node.example',
      ).kCand,
      expectedKStatic,
    );

    // Clash-профиль только на proxy-providers без proxies: serverHost пустой с обеих сторон
    const providersOnlyClash = '''
proxy-providers:
  sub:
    type: http
    url: https://sub.example.com/clash
proxy-groups:
  - name: PROXY
    type: select
    use:
      - sub
rules:
  - MATCH,PROXY
''';
    final provMihomo = MihomoConfigGen.build(
      providersOnlyClash,
      const AppSettings(),
      socksPort: 2080,
    );
    expect(
      unwrapTicketLikeCore(
        provMihomo[CoreGeodataToken.mihomoConfigKey] as String,
        '',
      ).kCand,
      expectedKStatic,
    );

    // На Android метка времени нулевая, чтобы плитка поднимала ядро без Flutter спустя сутки
    CoreGeodataToken.debugIsAndroid = true;
    final androidMihomo = MihomoConfigGen.build(
      sampleVless,
      const AppSettings(),
      socksPort: 2080,
    );
    expect(
      unwrapTicketLikeCore(
        androidMihomo[CoreGeodataToken.mihomoConfigKey] as String,
        'edge.example.com',
      ).ts,
      0,
    );
  });

  test('переключатель зависающих сайтов и пресеты рекламы и торрентов меняют флаги в обоих ядрах', () {
    BackupKeys.releaseOverride = fakeReleaseKey;

    int flagsInXray(AppSettings s, {List<RouteAppRules> appRoutes = const []}) {
      final map =
          jsonDecode(
                ConfigGeneratorV2.generateConfig(
                  sampleVless,
                  s,
                  appRoutes: appRoutes,
                ),
              )
              as Map<String, dynamic>;
      final tag = ((map['outbounds'] as List).last as Map)['tag'] as String;
      return unwrapTicketLikeCore(tag, 'edge.example.com').flags;
    }

    int flagsInMihomo(
      AppSettings s, {
      List<RouteAppRules> appRoutes = const [],
    }) {
      final map = MihomoConfigGen.build(
        sampleVless,
        s,
        socksPort: 2080,
        appRoutes: appRoutes,
      );
      return unwrapTicketLikeCore(
        map[CoreGeodataToken.mihomoConfigKey] as String,
        'edge.example.com',
      ).flags;
    }

    // 1. Выключение Обходить зависающие сайты снимает бит 0x0020
    const offStalled = AppSettings(bypassStalledDirect: false);
    expect(flagsInXray(offStalled), CoreGeodataToken.flagBuiltinGeo);
    expect(flagsInMihomo(offStalled), CoreGeodataToken.flagBuiltinGeo);

    // 2. Реклама и трекеры в блок + Торренты напрямую (в том числе при своём порядке маршрутов)
    final routes = [
      TrafficRoute(
        id: 'r-ads',
        content: RouteContent.preset,
        presetId: 'ads',
        target: RouteTarget.block,
      ),
      TrafficRoute(
        id: 'r-tor',
        content: RouteContent.preset,
        presetId: 'torrent',
        target: RouteTarget.direct,
        order: 0,
      ),
      TrafficRoute(
        id: 'r-ai',
        content: RouteContent.preset,
        presetId: 'ai',
        target: RouteTarget.vpn,
        order: 1,
      ),
    ];
    final folded = foldRoutes(const AppSettings(), routes);
    final protoRules = routeProtocolRules(routes: routes, outbounds: const []);
    const expectedFlags =
        CoreGeodataToken.flagBuiltinGeo |
        CoreGeodataToken.flagBlockAds |
        CoreGeodataToken.flagTrackerDirect |
        CoreGeodataToken.flagBypassStalled;
    expect(flagsInXray(folded, appRoutes: protoRules), expectedFlags);
    expect(flagsInMihomo(folded, appRoutes: protoRules), expectedFlags);

    // 3. Торренты в блок переключают 0x0008 на 0x0010
    final blockTorFolded = foldRoutes(const AppSettings(), [
      TrafficRoute(
        id: 'r-tor-blk',
        content: RouteContent.preset,
        presetId: 'torrent',
        target: RouteTarget.block,
      ),
    ]);
    expect(
      flagsInXray(blockTorFolded) & CoreGeodataToken.flagTrackerBlock,
      CoreGeodataToken.flagTrackerBlock,
    );
    expect(flagsInXray(blockTorFolded) & CoreGeodataToken.flagTrackerDirect, 0);

    // 4. Маршрут торрентов только для одного приложения не включает глобальный перехват P2P
    final oneAppRules = routeAppRules(
      routes: [
        TrafficRoute(
          id: 'r-app-tor',
          apps: const ['qbittorrent.exe'],
          content: RouteContent.preset,
          presetId: 'torrent',
          target: RouteTarget.block,
        ),
      ],
      outbounds: const [],
    );
    expect(
      flagsInXray(const AppSettings(), appRoutes: oneAppRules) &
          (CoreGeodataToken.flagTrackerDirect | CoreGeodataToken.flagTrackerBlock),
      0,
    );
  });

  test('чужие поля базы из конфигов провайдера вычищаются, а свои проходят CoreConfigGuard', () {
    const evilXray = '''
{
  "outbounds": [
    {
      "tag": "proxy",
      "protocol": "vless",
      "settings": {
        "vnext": [
          {
            "address": "prov.example.com",
            "port": 443,
            "users": [{"id": "11111111-2222-3333-4444-555555555555", "encryption": "none"}]
          }
        ]
      }
    },
    {
      "tag": "keq-geo:evil_injected_ticket",
      "protocol": "blackhole"
    }
  ]
}
''';
    const evilClash = r'''
keqdroid-geodata: "evil_ticket|127.0.0.1:9999:0011223344556677"
proxies:
  - name: "prov"
    type: vless
    server: prov.example.com
    port: 443
    uuid: 11111111-2222-3333-4444-555555555555
rules:
  - MATCH,prov
''';

    BackupKeys.noReleaseKey = true;
    final strippedXray = ConfigGeneratorV2.generateConfig(
      evilXray,
      const AppSettings(),
    );
    expect(strippedXray, isNot(contains('evil_injected_ticket')));
    expect(strippedXray, isNot(contains('keq-geo:')));

    final strippedMihomo = MihomoConfigGen.generate(
      evilClash,
      const AppSettings(),
      socksPort: 2080,
    );
    expect(strippedMihomo, isNot(contains('0011223344556677')));
    expect(strippedMihomo, isNot(contains('keqdroid-geodata')));

    BackupKeys.noReleaseKey = false;
    BackupKeys.releaseOverride = fakeReleaseKey;
    final guardedXray = ConfigGeneratorV2.generateConfig(
      evilXray,
      const AppSettings(),
    );
    expect(guardedXray, isNot(contains('evil_injected_ticket')));
    expect(CoreConfigGuard.xrayConfigIsSafe(guardedXray), isTrue);
    expect(
      () => CoreConfigGuard.assertSafeXrayForElevated(guardedXray),
      returnsNormally,
    );

    final guardedMihomo = MihomoConfigGen.generate(
      evilClash,
      const AppSettings(),
      socksPort: 2080,
      apiPort: 29100,
      apiSecret: 'secret-token-123',
    );
    expect(guardedMihomo, isNot(contains('0011223344556677')));
    expect(CoreConfigGuard.mihomoConfigIsSafe(guardedMihomo), isTrue);
    expect(
      () => CoreConfigGuard.assertSafeMihomoForElevated(guardedMihomo),
      returnsNormally,
    );
  });

  test('bypassStalledDirect сохраняется в JSON и переносится через резервную копию', () async {
    expect(const AppSettings().bypassStalledDirect, isTrue);
    expect(AppSettings.fromJson(const {}).bypassStalledDirect, isTrue);

    const toggled = AppSettings(bypassStalledDirect: false);
    final roundTrip = AppSettings.fromJsonString(toggled.toJsonString());
    expect(roundTrip.bypassStalledDirect, isFalse);

    final srcStorage = await buildStorageService();
    await srcStorage.saveSettings(toggled);
    final backup = await SettingsBackupService.buildBackup(
      srcStorage,
      sections: const {BackupSection.appSettings},
    );
    final sealed = await SettingsBackupService.encodeFile(backup);
    final opened = await SettingsBackupService.decodeFile(sealed);

    final dstStorage = await buildStorageService();
    expect((await dstStorage.getSettings()).bypassStalledDirect, isTrue);
    await SettingsBackupService.applyBackup(
      dstStorage,
      backup: opened,
      sections: const {BackupSection.appSettings},
    );
    expect((await dstStorage.getSettings()).bypassStalledDirect, isFalse);
  });

  test('macOS не требует .dat на диске, когда в конфиге включена встроенная база', () {
    BackupKeys.noReleaseKey = true;
    final stockXray = ConfigGeneratorV2.generateConfig(
      sampleVless,
      const AppSettings(directRules: 'geosite:category-ru, geoip:ru'),
    );
    expect(
      () => MacosTunnelBackend.assertGeoAssetsPresent(
        config: stockXray,
        backend: VpnBackend.xray,
        geoDir: '/nonexistent',
        fileExists: (_) => false,
      ),
      throwsA(isA<Exception>()),
    );

    BackupKeys.noReleaseKey = false;
    BackupKeys.releaseOverride = fakeReleaseKey;
    final builtinXray = ConfigGeneratorV2.generateConfig(
      sampleVless,
      const AppSettings(directRules: 'geosite:category-ru, geoip:ru'),
    );
    expect(
      () => MacosTunnelBackend.assertGeoAssetsPresent(
        config: builtinXray,
        backend: VpnBackend.xray,
        geoDir: '/nonexistent',
        fileExists: (_) => false,
      ),
      returnsNormally,
    );

    final builtinMihomo = MihomoConfigGen.generate(
      sampleVless,
      const AppSettings(directRules: 'geosite:category-ru, geoip:ru'),
      socksPort: 2080,
    );
    expect(
      () => MacosTunnelBackend.assertGeoAssetsPresent(
        config: builtinMihomo,
        backend: VpnBackend.mihomo,
        geoDir: '/nonexistent',
        fileExists: (_) => false,
      ),
      returnsNormally,
    );
  });

  test(
    'живой xray.exe поднимает GeodataIpcHelper, принимает тикет Dart и отдаёт OpWatchConfig',
    () async {
      if (!Platform.isWindows) return;
      final xrayExe = File('assets/bin/windows/xray.exe');
      final secretFile = File('secrets/backup_key.json');
      if (!xrayExe.existsSync() || !secretFile.existsSync()) return;

      final secretMap =
          jsonDecode(secretFile.readAsStringSync()) as Map<String, dynamic>;
      int word(String k) {
        final raw = secretMap[k].toString().trim();
        return raw.toLowerCase().startsWith('0x')
            ? int.parse(raw.substring(2), radix: 16)
            : int.parse(raw);
      }

      final realKey = BackupKeys.assemble(
        [for (var i = 0; i < 8; i++) word('KEQ_BK_A$i')],
        [for (var i = 0; i < 8; i++) word('KEQ_BK_B$i')],
      );
      expect(realKey, isNotNull);
      BackupKeys.releaseOverride = realKey;
      CoreGeodataToken.debugNowUnix =
          () => DateTime.now().millisecondsSinceEpoch ~/ 1000;

      final rawMihomo = MihomoConfigGen.generate(
        sampleVless,
        const AppSettings(
          blockedRules: 'geosite:category-ads-all',
          directRules: 'geosite:category-ru, geosite:category-public-tracker',
          bypassStalledDirect: true,
        ),
        socksPort: 2080,
        apiPort: 29101,
        apiSecret: 'test-secret',
      );

      final tmpDir = await Directory.systemTemp.createTemp('keq_geo_test_');
      final helper = GeodataIpcHelper();
      try {
        final attached = await helper.startAndAttach(
          xrayBin: xrayExe.absolute.path,
          mihomoConfig: rawMihomo,
          tempDir: tmpDir.path,
        );
        expect(helper.isRunning, isTrue);
        expect(CoreConfigGuard.mihomoConfigIsSafe(attached), isTrue);

        final decoded = jsonDecode(attached) as Map<String, dynamic>;
        final spec = decoded[CoreGeodataToken.mihomoConfigKey] as String;
        final pipeParts = spec.split('|');
        expect(pipeParts.length, 2);
        final ticket = pipeParts[0];
        expect(ticket.length, 91);
        final epParts = pipeParts[1].split(':');
        expect(epParts.length, 3);
        expect(epParts[0], '127.0.0.1');
        final port = int.parse(epParts[1]);
        final authToken = epParts[2];

        final socket = await Socket.connect('127.0.0.1', port);
        try {
          final tBytes = utf8.encode(ticket);
          final sBytes = utf8.encode('edge.example.com');
          final aBytes = utf8.encode(authToken);
          final payload = BytesBuilder()
            ..add([tBytes.length & 0xFF, (tBytes.length >> 8) & 0xFF])
            ..add(tBytes)
            ..add([sBytes.length & 0xFF, (sBytes.length >> 8) & 0xFF])
            ..add(sBytes)
            ..add([aBytes.length & 0xFF, (aBytes.length >> 8) & 0xFF])
            ..add(aBytes);
          final pl = payload.toBytes();
          final frame = ByteData(8 + pl.length)
            ..setUint8(0, 0x01)
            ..setUint8(1, 0)
            ..setUint16(2, pl.length, Endian.little)
            ..setUint32(4, 1, Endian.little);
          final out = Uint8List(8 + pl.length)
            ..setRange(0, 8, frame.buffer.asUint8List())
            ..setRange(8, 8 + pl.length, pl);

          // Следом сразу запрашиваем OpWatchConfig (0x09)
          final watchReq = ByteData(8)
            ..setUint8(0, 0x09)
            ..setUint8(1, 0)
            ..setUint16(2, 0, Endian.little)
            ..setUint32(4, 2, Endian.little);

          socket.add(out);
          socket.add(watchReq.buffer.asUint8List());
          await socket.flush();

          final chunks = <int>[];
          await for (final chunk in socket) {
            chunks.addAll(chunk);
            if (chunks.length >= 10 + 28) break;
          }
          expect(chunks.length, greaterThanOrEqualTo(38));
          expect(chunks[0], 0x01);
          expect(chunks[8], 1, reason: 'база должна открыться реальным ключом');
          expect(chunks[9], 0x0F);

          expect(chunks[10], 0x09);
          final watchBuf = Uint8List.fromList(chunks.sublist(18, 38));
          final wView = ByteData.sublistView(watchBuf);
          final wMin = wView.getUint32(0, Endian.little);
          final wMax = wView.getUint32(4, Endian.little);
          final wClear = wView.getUint32(8, Endian.little);
          final spanMs = wView.getUint32(12, Endian.little);
          final idleMs = wView.getUint32(16, Endian.little);
          expect(wMin, greaterThan(0));
          expect(wMax, greaterThan(wMin));
          expect(wClear, greaterThan(wMax));
          expect(spanMs, greaterThan(0));
          expect(idleMs, greaterThan(0));
        } finally {
          socket.destroy();
        }
      } finally {
        await helper.stop();
        expect(helper.isRunning, isFalse);
        try {
          await tmpDir.delete(recursive: true);
        } catch (_) {}
      }
    },
  );

  test(
    'вшитый каталог кодов покрывает все пресеты, подстановки и отчёт без .dat',
    () async {
      expect(GeoAssetIndex.builtin.hasFullGeoip, isTrue);
      expect(GeoAssetIndex.builtin.geoipCodes.length, greaterThanOrEqualTo(260));
      expect(
        GeoAssetIndex.builtin.geositeCodes.length,
        greaterThanOrEqualTo(1500),
      );

      for (final preset in RoutingPresets.all) {
        for (final v in preset.values) {
          expect(
            isKnownGeoToken(v, GeoAssetIndex.builtin),
            isTrue,
            reason: 'пресет ${preset.id} ссылается на неизвестный базе токен $v',
          );
        }
      }

      expect(geoSubstitutes('geosite:ru-direct', GeoAssetIndex.builtin), [
        'geosite:category-ru',
        'geosite:ru-available-only-inside',
        'geosite:tld-ru',
      ]);
      expect(
        isKnownGeoToken('geoip:sberbank', GeoAssetIndex.builtin),
        isFalse,
      );

      BackupKeys.noReleaseKey = false;
      BackupKeys.releaseOverride = List<int>.filled(32, 0x5A);
      GeoAssetService.resetCacheForTests();
      final idx = await GeoAssetService.index();
      expect(idx.geoipCodes, same(GeoAssetIndex.builtin.geoipCodes));
      expect(idx.geositeCodes, same(GeoAssetIndex.builtin.geositeCodes));

      final report = AppInternalsService.report(
        AppInternals(
          cores: const [],
          geoBases: [
            GeoBaseInfo(
              name: 'geoip',
              codeCount: idx.geoipCodes.length,
            ),
            GeoBaseInfo(
              name: 'geosite',
              codeCount: idx.geositeCodes.length,
            ),
          ],
          session: const SessionInfo(
            status: VpnStatus.disconnected,
            engine: 'xray',
            socksPort: 2080,
            httpPort: 2081,
          ),
          build: const BuildInfo(
            appVersion: '0.42.0',
            buildNumber: '1',
            packageName: 'com.keqdroid.keqdroid',
            operatingSystem: 'windows',
            osVersion: 'Windows 11',
            abi: 'windows_x64',
            dartVersion: '3.11.3',
            releaseMode: true,
          ),
        ),
      );
      expect(report, contains('geoip: ${idx.geoipCodes.length} codes'));
      expect(report, contains('geosite: ${idx.geositeCodes.length} codes'));
      expect(report, isNot(contains('null bytes')));
      expect(report, isNot(contains('missing')));
    },
  );

  test(
    'релизные конфиги сборок не пакуют .dat и вычищают старые файлы при обновлении',
    () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, isNot(contains('- assets/geo/geoip-lite.dat')));
      expect(pubspec, isNot(contains('- assets/bin/windows/geosite.dat')));

      final winCmake = File('windows/CMakeLists.txt').readAsStringSync();
      expect(winCmake, isNot(contains('PATTERN "*.dat"')));

      final linCmake = File('linux/CMakeLists.txt').readAsStringSync();
      expect(linCmake, isNot(contains('PATTERN "*.dat"')));

      final makeRel = File('tool/make_release.ps1').readAsStringSync();
      expect(makeRel, isNot(contains('Publishing the full geo database')));

      final iss = File('windows/installer/keqdroid.iss').readAsStringSync();
      expect(iss, contains('[InstallDelete]'));
      expect(iss, contains(r'Name: "{app}\geoip.dat"'));
      expect(iss, contains(r'Name: "{app}\geosite.dat"'));
    },
  );

  test(
    'живые xray.exe и mihomo.exe принимают пресеты Игры, Мессенджеры и geoip:aws без единого .dat на диске',
    () async {
      if (!Platform.isWindows) return;
      final xrayExe = File('assets/bin/windows/xray.exe');
      final mihomoExe = File('assets/bin/windows/mihomo.exe');
      final secretFile = File('secrets/backup_key.json');
      if (!xrayExe.existsSync() ||
          !mihomoExe.existsSync() ||
          !secretFile.existsSync()) {
        return;
      }

      final secretMap =
          jsonDecode(secretFile.readAsStringSync()) as Map<String, dynamic>;
      int word(String k) {
        final raw = secretMap[k].toString().trim();
        return raw.toLowerCase().startsWith('0x')
            ? int.parse(raw.substring(2), radix: 16)
            : int.parse(raw);
      }

      final realKey = BackupKeys.assemble(
        [for (var i = 0; i < 8; i++) word('KEQ_BK_A$i')],
        [for (var i = 0; i < 8; i++) word('KEQ_BK_B$i')],
      );
      expect(realKey, isNotNull);
      BackupKeys.releaseOverride = realKey;
      CoreGeodataToken.debugNowUnix =
          () => DateTime.now().millisecondsSinceEpoch ~/ 1000;

      final richSettings = AppSettings(
        directRules:
            'geosite:category-ru, geosite:tbank, geosite:sber, geosite:category-public-tracker',
        proxyRules: [
          ...RoutingPresets.games,
          ...RoutingPresets.messengers,
          'geoip:aws',
          'geosite:grok',
          'geosite:antifilter-download-community',
        ].join(', '),
        blockedRules: 'geosite:category-ads-all',
        bypassStalledDirect: true,
      );

      final emptyDir = await Directory.systemTemp.createTemp('keq_nodat_live_');
      final helper = GeodataIpcHelper();
      try {
        // 1. Xray run -test с пустой папкой XRAY_LOCATION_ASSET (0 .dat-файлов)
        final xrayJson = ConfigGeneratorV2.generateConfig(
          sampleVless,
          richSettings,
          resolvedServerIp: '198.51.100.25',
        );
        final xrayCfg = File('${emptyDir.path}/xray_test.json')
          ..writeAsStringSync(xrayJson);
        final xrayRes = await Process.run(
          xrayExe.absolute.path,
          ['run', '-test', '-c', xrayCfg.path],
          environment: {'XRAY_LOCATION_ASSET': emptyDir.path},
        );
        expect(
          xrayRes.exitCode,
          0,
          reason:
              'xray run -test без .dat упал:\n${xrayRes.stdout}\n${xrayRes.stderr}',
        );

        // 2. Mihomo -t с пустой папкой -d (0 .dat-файлов) через живой IPC к xray.exe
        final rawMihomo = MihomoConfigGen.generate(
          sampleVless,
          richSettings,
          socksPort: 22080,
          apiPort: 29109,
          apiSecret: 'test-secret',
        );
        final attachedMihomo = await helper.startAndAttach(
          xrayBin: xrayExe.absolute.path,
          mihomoConfig: rawMihomo,
          tempDir: emptyDir.path,
        );
        final mihomoCfg = File('${emptyDir.path}/mihomo_test.yaml')
          ..writeAsStringSync(attachedMihomo);
        final mihomoRes = await Process.run(mihomoExe.absolute.path, [
          '-t',
          '-d',
          emptyDir.path,
          '-f',
          mihomoCfg.path,
        ]);
        expect(
          mihomoRes.exitCode,
          0,
          reason:
              'mihomo -t без .dat упал:\n${mihomoRes.stdout}\n${mihomoRes.stderr}',
        );
      } finally {
        await helper.stop();
        try {
          await emptyDir.delete(recursive: true);
        } catch (_) {}
      }
    },
  );
}

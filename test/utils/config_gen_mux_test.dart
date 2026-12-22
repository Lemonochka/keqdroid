import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/xray_core_settings.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/proxy_chain.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';

// С xray 26.12 mux задаётся только через settings.multiplex у vless и vmess,
// а верхнеуровневый ключ mux ядро пишет в warning и не включает. На XHTTP
// свой мультиплексор xmux, а у Trojan поддержки mux в ядре больше нет.
const _mux = AppSettings(xrayCore: XrayCoreSettings(muxEnabled: true));

const _uuid = '00000000-0000-4000-8000-000000000000';

List<Map<String, dynamic>> _outbounds(
  String uri, {
  AppSettings settings = _mux,
}) {
  Socks5Credentials().init('u', 'p');
  final config =
      jsonDecode(ConfigGeneratorV2.generateConfig(uri, settings))
          as Map<String, dynamic>;
  final outbounds = (config['outbounds'] as List).cast<Map<String, dynamic>>();
  for (final o in outbounds) {
    expect(
      o.containsKey('mux'),
      isFalse,
      reason: 'старый ключ mux: ${o['tag']}',
    );
  }
  return outbounds;
}

Map<String, dynamic>? _muxOf(String uri, {AppSettings settings = _mux}) {
  final settingsMap = _outbounds(uri, settings: settings).first['settings'];
  if (settingsMap is! Map) return null;
  return settingsMap['multiplex'] as Map<String, dynamic>?;
}

void main() {
  group('куда mux попадает', () {
    test(
      'vless: оба числа и режим QUIC — в settings.multiplex как ждёт ядро',
      () {
        expect(
          _muxOf(
            'vless://$_uuid@host.example:443?type=ws&security=tls&sni=x.example',
          ),
          {
            'maxInnerConns': XrayCoreSettings.defaultMuxConcurrency,
            'xudpMaxInnerConns': XrayCoreSettings.defaultMuxXudpConcurrency,
            'xudpProxyUDP443': XrayCoreSettings.muxUdp443Reject,
          },
        );
      },
    );

    test('vmess тоже: сервер разбирает multiplex и у него', () {
      final vmess = base64.encode(
        utf8.encode(
          jsonEncode({
            'v': '2',
            'add': 'host.example',
            'port': '443',
            'id': _uuid,
            'net': 'ws',
            'path': '/p',
            'tls': 'tls',
            'sni': 'x.example',
          }),
        ),
      );
      expect(_muxOf('vmess://$vmess'), isNotNull);
    });

    test('trojan: ядро 26.12.22 больше не умеет mux у этого протокола', () {
      expect(
        _muxOf(
          'trojan://pass@host.example:443?type=tcp&security=tls&sni=x.example',
        ),
        isNull,
      );
    });

    test('выключен — ключа multiplex нет вовсе', () {
      expect(
        _muxOf(
          'vless://$_uuid@host.example:443?type=ws&security=tls&sni=x.example',
          settings: const AppSettings(),
        ),
        isNull,
      );
    });
  });

  group('куда mux не попадает', () {
    test('shadowsocks: чужой сервер про mux не знает', () {
      final userInfo = base64Url.encode(utf8.encode('aes-256-gcm:password'));
      expect(_muxOf('ss://$userInfo@host.example:8388'), isNull);
    });

    test('hysteria2: свой датаграммный транспорт, mux ему не нужен', () {
      expect(_muxOf('hysteria2://pass@host.example:443?sni=x.example'), isNull);
    });

    test('xhttp: у него свой мультиплексор внутри транспорта', () {
      expect(
        _muxOf(
          'vless://$_uuid@host.example:443?type=xhttp&security=reality'
          '&sni=decoy.example&pbk=k&sid=aa&fp=chrome&path=%2F',
        ),
        isNull,
      );
      expect(
        _muxOf(
          'vless://$_uuid@host.example:443?type=splithttp&security=tls'
          '&sni=x.example&path=%2F',
        ),
        isNull,
      );
    });

    test('в цепочке mux только на выходном узле', () {
      final outbounds = _outbounds(
        const ProxyChainConfig(
          name: 'hop1 to hop2',
          hops: [
            ProxyChainHop(
              config:
                  'vless://$_uuid@hop1.example:443'
                  '?type=tcp&security=tls&sni=hop1.example',
            ),
            ProxyChainHop(
              config:
                  'vless://$_uuid@hop2.example:443'
                  '?type=tcp&security=tls&sni=hop2.example',
            ),
          ],
        ).encode(),
      );
      final proxy = outbounds.firstWhere((o) => o['tag'] == 'proxy');
      expect((proxy['settings'] as Map)['multiplex'], isNotNull);
      for (final o in outbounds.where((o) => o['tag'] != 'proxy')) {
        final s = o['settings'];
        expect(
          s is Map ? s['multiplex'] : null,
          isNull,
          reason: 'узел ${o['tag']}',
        );
      }
    });
  });

  group('vision', () {
    test('с vision TCP из пачки исключается: сервер рвёт всё соединение', () {
      final mux = _muxOf(
        'vless://$_uuid@host.example:443?type=tcp&security=reality'
        '&sni=decoy.example&pbk=k&sid=aa&fp=chrome&flow=xtls-rprx-vision',
      );
      expect(mux?['maxInnerConns'], 0);
      // XUDP при этом остаётся: ради него всё и включают.
      expect(
        mux?['xudpMaxInnerConns'],
        XrayCoreSettings.defaultMuxXudpConcurrency,
      );
    });

    test('вариант -udp443 тот же: сервер смотрит на укороченное имя флоу', () {
      expect(
        _muxOf(
          'vless://$_uuid@host.example:443?type=tcp&security=reality'
          '&sni=decoy.example&pbk=k&sid=aa&fp=chrome'
          '&flow=xtls-rprx-vision-udp443',
        )?['maxInnerConns'],
        0,
      );
    });

    test('без vision число берётся из настроек как есть', () {
      expect(
        _muxOf(
          'vless://$_uuid@host.example:443?type=tcp&security=tls&sni=x.example',
          settings: const AppSettings(
            xrayCore: XrayCoreSettings(muxEnabled: true, muxConcurrency: 4),
          ),
        )?['maxInnerConns'],
        4,
      );
    });
  });

  group('значения подрезаются по границам ядра', () {
    Map<String, dynamic>? withNumbers(int c, int x) => _muxOf(
      'vless://$_uuid@host.example:443?type=tcp&security=tls&sni=x.example',
      settings: AppSettings(
        xrayCore: XrayCoreSettings(
          muxEnabled: true,
          muxConcurrency: c,
          muxXudpConcurrency: x,
        ),
      ),
    );

    test('сверху — 128 и 1024', () {
      final mux = withNumbers(999, 9999);
      expect(mux?['maxInnerConns'], 128);
      expect(mux?['xudpMaxInnerConns'], 1024);
    });

    test(
      'снизу — 0 вместо отрицательных: минусы роняют разбор нового ядра',
      () {
        final mux = withNumbers(-50, -50);
        expect(mux?['maxInnerConns'], 0);
        expect(mux?['xudpMaxInnerConns'], 0);
        expect(mux, isNotNull);
      },
    );

    test('concurrency 0 не выключает mux, как и раньше', () {
      expect(withNumbers(0, 0)?['maxInnerConns'], 128);
    });

    test('незнакомый режим QUIC откатывается на reject, а не роняет конфиг', () {
      expect(
        _muxOf(
          'vless://$_uuid@host.example:443?type=tcp&security=tls&sni=x.example',
          settings: const AppSettings(
            xrayCore: XrayCoreSettings(
              muxEnabled: true,
              muxXudpProxyUDP443: 'nonsense',
            ),
          ),
        )?['xudpProxyUDP443'],
        XrayCoreSettings.muxUdp443Reject,
      );
    });
  });
}

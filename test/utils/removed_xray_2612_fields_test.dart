import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/utils/custom_xray_config.dart';
import 'package:keqdroid/utils/deprecated_xray_fields.dart';

// В xray 26.12.22 удалены settings.vnext, settings.servers и верхнеуровневый
// outbound.mux (infra/conf/vless.go, vmess.go, trojan.go, shadowsocks.go,
// socks.go, http.go, xray.go). Переводим их так, как их понимал xray 26.11.9.
const _uuid = '00000000-0000-4000-8000-000000000000';

Map<String, dynamic> _migratedOutbound(Map<String, dynamic> outbound) {
  final config = <String, dynamic>{
    'outbounds': [jsonDecode(jsonEncode(outbound))],
  };
  migrateDeprecatedXrayFields(config);
  return (config['outbounds'] as List).first as Map<String, dynamic>;
}

Map<String, dynamic> _settingsOf(Map<String, dynamic> outbound) =>
    (outbound['settings'] as Map).cast<String, dynamic>();

void main() {
  group('vnext и servers в плоские settings', () {
    test('vless: адрес, порт и поля единственного пользователя', () {
      final o = _migratedOutbound({
        'protocol': 'vless',
        'tag': 'p',
        'settings': {
          'level': 99,
          'vnext': [
            {
              'address': 'v.example',
              'port': 443,
              'users': [
                {
                  'id': _uuid,
                  'encryption': 'none',
                  'flow': 'xtls-rprx-vision',
                  'level': 3,
                  'email': 'u@example',
                },
              ],
            },
          ],
        },
      });
      expect(o.containsKey('mux'), isFalse);
      expect(_settingsOf(o), {
        'id': _uuid,
        'encryption': 'none',
        'flow': 'xtls-rprx-vision',
        'level': 3,
        'email': 'u@example',
        'address': 'v.example',
        'port': 443,
      });
    });

    test(
      'vless: пустой encryption не выдумываем, его и старое ядро отвергало',
      () {
        final s = _settingsOf(
          _migratedOutbound({
            'protocol': 'vless',
            'settings': {
              'vnext': [
                {
                  'address': 'v.example',
                  'port': 443,
                  'users': [
                    {'id': _uuid},
                  ],
                },
              ],
            },
          }),
        );
        expect(s.containsKey('encryption'), isFalse);
      },
    );

    test(
      'несколько vnext или несколько users не трогаем: серверы терять нельзя',
      () {
        final twoServers = {
          'protocol': 'vless',
          'settings': {
            'vnext': [
              {
                'address': 'a.example',
                'port': 443,
                'users': [
                  {'id': _uuid, 'encryption': 'none'},
                ],
              },
              {
                'address': 'b.example',
                'port': 443,
                'users': [
                  {'id': _uuid, 'encryption': 'none'},
                ],
              },
            ],
          },
        };
        expect(_migratedOutbound(twoServers), twoServers);

        final twoUsers = {
          'protocol': 'vless',
          'settings': {
            'vnext': [
              {
                'address': 'a.example',
                'port': 443,
                'users': [
                  {'id': _uuid, 'encryption': 'none'},
                  {'id': _uuid, 'encryption': 'none'},
                ],
              },
            ],
          },
        };
        expect(_migratedOutbound(twoUsers), twoUsers);
      },
    );

    test('плоский address вместе с vnext: старое ядро игнорировало vnext', () {
      final o = _migratedOutbound({
        'protocol': 'vless',
        'settings': {
          'address': 'flat.example',
          'port': 8443,
          'id': _uuid,
          'encryption': 'none',
          'vnext': [
            {'address': 'ignored1.example', 'port': 443},
            {'address': 'ignored2.example', 'port': 443},
          ],
        },
      });
      expect(_settingsOf(o), {
        'address': 'flat.example',
        'port': 8443,
        'id': _uuid,
        'encryption': 'none',
      });
    });

    test('vmess: id, security, experiments и level/email из users', () {
      final o = _migratedOutbound({
        'protocol': 'vmess',
        'settings': {
          'vnext': [
            {
              'address': 'm.example',
              'port': 8443,
              'users': [
                {
                  'id': _uuid,
                  'security': 'aes-128-gcm',
                  'level': 2,
                  'email': 'vm@example',
                },
              ],
            },
          ],
        },
      });
      expect(_settingsOf(o), {
        'id': _uuid,
        'security': 'aes-128-gcm',
        'level': 2,
        'email': 'vm@example',
        'address': 'm.example',
        'port': 8443,
      });
    });

    test('trojan: password, level и email из элемента servers, не верхние', () {
      final o = _migratedOutbound({
        'protocol': 'trojan',
        'settings': {
          'password': 'outer',
          'level': 9,
          'servers': [
            {
              'address': 't.example',
              'port': 443,
              'password': 'inner',
              'level': 1,
              'email': 't@example',
            },
          ],
        },
      });
      expect(_settingsOf(o), {
        'password': 'inner',
        'level': 1,
        'email': 't@example',
        'address': 't.example',
        'port': 443,
      });
    });

    test('shadowsocks: ключ method из элемента servers', () {
      final o = _migratedOutbound({
        'protocol': 'shadowsocks',
        'settings': {
          'method': 'outer-cipher',
          'servers': [
            {
              'address': 'ss.example',
              'port': 8388,
              'method': 'aes-256-gcm',
              'password': 'pw',
            },
          ],
        },
      });
      expect(_settingsOf(o), {
        'method': 'aes-256-gcm',
        'password': 'pw',
        'address': 'ss.example',
        'port': 8388,
      });
    });

    test(
      'socks и http: 0 или 1 пользователь, у socks без users нет логина',
      () {
        final socks = _migratedOutbound({
          'protocol': 'socks',
          'settings': {
            'user': 'outerUser',
            'pass': 'outerPass',
            'servers': [
              {
                'address': 's.example',
                'port': 1080,
                'users': [
                  {'user': 'u', 'pass': 'p', 'level': 4},
                ],
              },
            ],
          },
        });
        expect(_settingsOf(socks), {
          'user': 'u',
          'pass': 'p',
          'level': 4,
          'address': 's.example',
          'port': 1080,
        });

        final noAuth = _migratedOutbound({
          'protocol': 'socks',
          'settings': {
            'user': 'outerUser',
            'pass': 'outerPass',
            'servers': [
              {'address': 's.example', 'port': 1080, 'users': <String>[]},
            ],
          },
        });
        expect(_settingsOf(noAuth), {'address': 's.example', 'port': 1080});

        final http = _migratedOutbound({
          'protocol': 'http',
          'settings': {
            'headers': {'X-Test': '1'},
            'servers': [
              {'address': 'h.example', 'port': 8080},
            ],
          },
        });
        expect(_settingsOf(http), {
          'headers': {'X-Test': '1'},
          'address': 'h.example',
          'port': 8080,
        });
      },
    );
  });

  group('старый outbound.mux в settings.multiplex', () {
    test('включённый mux у vless переводится без старого ключа mux', () {
      final o = _migratedOutbound({
        'protocol': 'vless',
        'settings': {'address': 'v.example', 'port': 443, 'id': _uuid},
        'mux': {
          'enabled': true,
          'concurrency': 8,
          'xudpConcurrency': 16,
          'xudpProxyUDP443': 'skip',
        },
      });
      expect(o.containsKey('mux'), isFalse);
      expect(_settingsOf(o)['multiplex'], {
        'maxInnerConns': 8,
        'xudpMaxInnerConns': 16,
        'xudpProxyUDP443': 'skip',
      });
    });

    test('mux.enabled=false удаляется и mux не включает', () {
      final o = _migratedOutbound({
        'protocol': 'vless',
        'settings': {'address': 'v.example', 'port': 443, 'id': _uuid},
        'mux': {'enabled': false, 'concurrency': 8},
      });
      expect(o.containsKey('mux'), isFalse);
      expect(_settingsOf(o).containsKey('multiplex'), isFalse);
    });

    test(
      'пустой concurrency у старого ядра значил включённый mux на 128 потоков',
      () {
        final o = _migratedOutbound({
          'protocol': 'vmess',
          'settings': {'address': 'm.example', 'port': 443, 'id': _uuid},
          'mux': {'enabled': true},
        });
        expect(_settingsOf(o)['multiplex'], {
          'maxInnerConns': 128,
          'xudpMaxInnerConns': 0,
          'xudpProxyUDP443': 'reject',
        });
      },
    );

    test('уже написанный автором settings.multiplex важнее старого mux', () {
      final o = _migratedOutbound({
        'protocol': 'vless',
        'settings': {
          'address': 'v.example',
          'port': 443,
          'multiplex': {'maxInnerConns': 2, 'xudpMaxInnerConns': 3},
        },
        'mux': {'enabled': true, 'concurrency': 50},
      });
      expect(o.containsKey('mux'), isFalse);
      expect(_settingsOf(o)['multiplex'], {
        'maxInnerConns': 2,
        'xudpMaxInnerConns': 3,
      });
    });

    test(
      'у trojan и ss старый mux убирается без переноса, чтобы не было warning',
      () {
        for (final proto in ['trojan', 'shadowsocks']) {
          final o = _migratedOutbound({
            'protocol': proto,
            'settings': {'address': 'x.example', 'port': 443},
            'mux': {'enabled': true, 'concurrency': 8},
          });
          expect(o.containsKey('mux'), isFalse);
          expect(_settingsOf(o).containsKey('multiplex'), isFalse);
        }
      },
    );
  });

  group('все боевые пути чужого JSON получают переведённые аутбаунды', () {
    final raw = jsonEncode({
      'outbounds': [
        {
          'tag': 'proxy',
          'protocol': 'vless',
          'settings': {
            'vnext': [
              {
                'address': 'v.example',
                'port': 443,
                'users': [
                  {'id': _uuid, 'encryption': 'none'},
                ],
              },
            ],
          },
          'mux': {'enabled': true, 'concurrency': 4},
        },
      ],
    });

    void expectClean(Map<String, dynamic> config) {
      final text = jsonEncode(config);
      expect(text, isNot(contains('vnext')));
      expect(text, isNot(contains('"mux"')));
      final o = (config['outbounds'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((e) => e['protocol'] == 'vless');
      final s = (o['settings'] as Map).cast<String, dynamic>();
      expect(s['address'], 'v.example');
      expect(s['id'], _uuid);
      expect((s['multiplex'] as Map)['maxInnerConns'], 4);
    }

    test('buildSessionConfig, buildPingConfig и routeOutbounds', () {
      final custom = CustomXrayConfig.tryParse(raw)!;
      expectClean(
        custom.buildSessionConfig(inbounds: const [], logLevel: 'warning'),
      );
      expectClean(custom.buildPingConfig(inbounds: const [], rules: const []));
      final routed = custom.routeOutbounds('route0');
      expect(routed, isNotNull);
      expectClean({'outbounds': routed});
    });
  });

  group('карточки маршрутов читают и новый формат', () {
    test('hasMux и hasVision по settings.multiplex и плоскому flow', () {
      final custom = CustomXrayConfig.tryParse(
        jsonEncode({
          'outbounds': [
            {
              'tag': 'mux-vision',
              'protocol': 'vless',
              'settings': {
                'address': 'a.example',
                'port': 443,
                'flow': 'xtls-rprx-vision',
                'multiplex': {'maxInnerConns': 0, 'xudpMaxInnerConns': 16},
              },
            },
            {
              'tag': 'plain-mux-off',
              'protocol': 'vless',
              'settings': {
                'address': 'b.example',
                'port': 443,
                // чужой JSON: число строкой не должно ронять список маршрутов
                'multiplex': {'maxInnerConns': '8', 'xudpMaxInnerConns': 0},
              },
            },
          ],
        }),
      )!;
      final balancers = custom.inspectBalancers();
      final routes = balancers.expand((b) => b.routes).toList();
      final first = routes.firstWhere((r) => r.tag == 'mux-vision');
      expect(first.hasMux, isTrue);
      expect(first.hasVision, isTrue);
      final second = routes.firstWhere((r) => r.tag == 'plain-mux-off');
      expect(second.hasMux, isFalse);
      expect(second.hasVision, isFalse);
    });
  });
}

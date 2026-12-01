import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/tun_settings.dart';
import 'package:keqdroid/tunnel/app_routing_mode.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/custom_clash_config.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/utils/proxy_chain.dart';
import 'package:path/path.dart' as p;

// живая проверка собранных генераторами конфигов через настоящие бинарники xray и mihomo на Windows и Linux:
// ловит несовместимые поля ядра, снятые опции TLS/транспорта и ошибки синтаксиса правил прямо в flutter test
void main() {
  final binDir = Platform.isWindows
      ? 'assets/bin/windows'
      : (Platform.isLinux ? 'assets/bin/linux' : null);

  // валидный 32-байтный X25519 ключ в base64url без паддинга
  const validRealityPbk = 'j8v4mX9nK2pL5qR8tW1yZ4bC7dF0gH3jK6mN9pQ2sU4';
  const uuid = '11111111-1111-4111-8111-111111111111';

  final sampleLinks = <String, String>{
    'vless-reality-tcp':
        'vless://$uuid@198.51.100.10:443?encryption=none&security=reality&sni=www.microsoft.com&fp=chrome&pbk=$validRealityPbk&sid=a1b2&type=tcp&flow=xtls-rprx-vision#Reality',
    'vless-tls-xhttp':
        'vless://$uuid@edge.example.com:443?encryption=none&security=tls&sni=edge.example.com&type=xhttp&path=%2Fapi#XHTTP',
    'vmess-aead-tls-ws':
        'vmess://$uuid@vmess.example.com:443?encryption=auto&security=tls&sni=vmess.example.com&type=ws&path=%2Fws#VMessAEAD',
    'trojan-tls-grpc':
        'trojan://s3cr3tPass@trojan.example.com:443?security=tls&sni=trojan.example.com&type=grpc&serviceName=gun#Trojan',
    'ss-2022-ipv6':
        'ss://MjAyMi1ibGFrZTMtYWVzLTEyOC1nY206QUFBQUFBQUFBQUFBQUFBQUFBQUFBQT09@[2001:db8::1]:8388#SS2022',
    'hysteria2-hopping-pinned':
        'hysteria2://hyPass@hy.example.com:20000-20050,443?sni=hy.example.com&obfs=salamander&obfs-password=obfs1&pinSHA256=sha256/AbCdEf+GhIjKlMnOpQrStUvWxYz0123456789+AbCdE=#Hy2',
    'hysteria2-ipv6-gecko':
        'hy2://hyPass@[2001:db8::1]:20000-20050?sni=hy.example.com&obfs=gecko&obfs-password=gpass&obfs-min-packet-size=64&obfs-max-packet-size=1200#Gecko',
  };

  test(
    'ConfigGeneratorV2 (сессия, пинг и цепочка) проходит живой xray run -test',
    () async {
      if (binDir == null) return;
      final xrayBin = File(
        p.join(binDir, Platform.isWindows ? 'xray.exe' : 'xray'),
      );
      if (!xrayBin.existsSync()) return;
      if (Platform.isLinux) {
        await Process.run('chmod', ['+x', xrayBin.path]);
      }

      final geoDir = Directory(p.normalize(xrayBin.parent.absolute.path));
      final work = await Directory.systemTemp.createTemp('live_xray_suite');
      addTearDown(() => work.delete(recursive: true));

      Future<void> checkXray(String label, String jsonConfig) async {
        final cfgFile = File(p.join(work.path, '$label.json'))
          ..writeAsStringSync(jsonConfig);
        final res = await Process.run(
          xrayBin.path,
          ['run', '-test', '-c', cfgFile.path],
          environment: {'XRAY_LOCATION_ASSET': geoDir.path},
        );
        expect(
          res.exitCode,
          0,
          reason: '$label failed xray -test:\n${res.stdout}\n${res.stderr}',
        );
      }

      const settings = AppSettings(
        directRules: 'example.ru, 77.88.8.8/32',
        blockedRules: 'ads.example.com',
      );

      for (final entry in sampleLinks.entries) {
        await checkXray(
          'session-${entry.key}',
          ConfigGeneratorV2.generateConfig(
            entry.value,
            settings,
            resolvedServerIp: '198.51.100.25',
          ),
        );
        await checkXray(
          'ping-${entry.key}',
          ConfigGeneratorV2.generatePingConfig(
            entry.value,
            settings,
            socksPort: 21808,
            resolvedServerIp: '198.51.100.25',
          ),
        );
      }

      final chain = ProxyChainConfig(
        name: 'TwoHop',
        hops: [
          ProxyChainHop(
            name: 'Entry',
            config: sampleLinks['vless-reality-tcp']!,
          ),
          ProxyChainHop(name: 'Exit', config: sampleLinks['trojan-tls-grpc']!),
        ],
      ).encode();
      await checkXray(
        'chain-session',
        ConfigGeneratorV2.generateConfig(chain, settings),
      );
      await checkXray(
        'fakeip-tun-session',
        ConfigGeneratorV2.generateConfig(
          sampleLinks['vless-reality-tcp']!,
          settings.copyWith(fakeIp: true),
          nativeTunInbound: true,
        ),
      );
    },
  );

  test(
    'MihomoConfigGen (сессия, пинг и готовый Clash YAML) проходит живой mihomo -t',
    () async {
      if (binDir == null) return;
      final mihomoBin = File(
        p.join(binDir, Platform.isWindows ? 'mihomo.exe' : 'mihomo'),
      );
      if (!mihomoBin.existsSync()) return;
      if (Platform.isLinux) {
        await Process.run('chmod', ['+x', mihomoBin.path]);
      }

      final home = await Directory.systemTemp.createTemp('live_mihomo_suite');
      addTearDown(() => home.delete(recursive: true));
      for (final dat in ['geoip.dat', 'geosite.dat']) {
        final src = File(p.join(binDir, dat));
        if (src.existsSync()) {
          src.copySync(p.join(home.path, dat));
        }
      }

      Future<void> checkMihomo(String label, String configText) async {
        final cfgFile = File(p.join(home.path, '$label.yaml'))
          ..writeAsStringSync(configText);
        final res = await Process.run(mihomoBin.path, [
          '-t',
          '-d',
          home.path,
          '-f',
          cfgFile.path,
        ]);
        expect(
          res.exitCode,
          0,
          reason: '$label failed mihomo -t:\n${res.stdout}\n${res.stderr}',
        );
      }

      const settings = AppSettings(
        directRules: 'example.ru, 77.88.8.8/32',
        blockedRules: 'ads.example.com',
      );

      for (final entry in sampleLinks.entries) {
        await checkMihomo(
          'session-${entry.key}',
          MihomoConfigGen.generate(
            entry.value,
            settings,
            socksPort: 22808,
            httpPort: 22809,
            resolvedServerIp: '198.51.100.25',
            routingMode: AppRoutingMode.allProxy,
          ),
        );
        await checkMihomo(
          'ping-${entry.key}',
          MihomoConfigGen.generatePingConfig(
            entry.value,
            settings,
            socksPort: 23808,
            resolvedServerIp: '198.51.100.25',
          ),
        );
      }

      const clashYaml = '''
proxies:
  - name: "Node, One"
    type: ss
    server: edge.example.com
    port: 8388
    cipher: aes-128-gcm
    password: secret
proxy-groups:
  - name: Proxy
    type: select
    proxies:
      - "Node, One"
rules:
  - MATCH,Proxy
''';
      expect(CustomClashConfig.tryParse(clashYaml), isNotNull);
      await checkMihomo(
        'custom-clash-session',
        MihomoConfigGen.generate(
          clashYaml,
          settings,
          socksPort: 22818,
          httpPort: 22819,
          resolvedServerIp: '198.51.100.25',
        ),
      );
      await checkMihomo(
        'custom-clash-ping',
        MihomoConfigGen.generatePingConfig(
          clashYaml,
          settings,
          socksPort: 23818,
          resolvedServerIp: '198.51.100.25',
        ),
      );
      await checkMihomo(
        'fakeip-tun-v6close-session',
        MihomoConfigGen.generate(
          sampleLinks['vless-reality-tcp']!,
          settings.copyWith(fakeIp: true),
          socksPort: 22828,
          httpPort: 22829,
          resolvedServerIp: '198.51.100.25',
          systemDirectFallback: true,
          tun: const MihomoTunOptions(
            device: 'tun-keqdis',
            stack: TunSettings.stackGvisor,
            mtu: 9000,
            ipv6: TunSettings.ipv6Close,
          ),
        ),
      );
    },
  );
}

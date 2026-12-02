import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/tun_settings.dart';
import 'package:keqdroid/tunnel/app_routing_mode.dart';
import 'package:keqdroid/tunnel/xray_desktop_config.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/core_config_guard.dart';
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
      await checkXray(
        'elevated-desktop-tun-metrics-session',
        CoreConfigGuard.assertSafeXrayForElevated(
          withXrayDesktopSession(
            ConfigGeneratorV2.generateConfig(
              sampleLinks['vless-reality-tcp']!,
              settings,
              nativeTunInbound: true,
            ),
            metricsPort: 29191,
          ),
        ),
      );

      for (final dlSecurity in ['tls', 'reality', 'none']) {
        final dlExtra = jsonEncode({
          'headers': {'X-Uplink': '1'},
          'downloadSettings': {
            'address': '198.51.100.40',
            'port': dlSecurity == 'none' ? 80 : 443,
            'network': 'xhttp',
            'security': dlSecurity,
            if (dlSecurity == 'tls')
              'tlsSettings': {'serverName': 'dl.example.com'},
            if (dlSecurity == 'reality')
              'realitySettings': {
                'serverName': 'dl.example.com',
                'publicKey': validRealityPbk,
                'shortId': 'a1b2',
              },
            'xhttpSettings': {'path': '/dl'},
          },
        });
        final link =
            'vless://$uuid@198.51.100.10:443?encryption=none&security=tls&sni=up.example.com'
            '&alpn=h3&type=xhttp&path=%2Fup&extra=${Uri.encodeComponent(dlExtra)}';
        await checkXray(
          'xhttp-dl-$dlSecurity',
          ConfigGeneratorV2.generateConfig(link, settings),
        );
      }

      await checkXray(
        'trojan-special-pass-xhttp',
        ConfigGeneratorV2.generateConfig(
          'trojan://p%40ss%231%2F2%3F3@198.51.100.50:443?security=tls&sni=tr.example.com&type=xhttp&path=%2Fx#Tr',
          settings,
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

      final elevatedMihomo = MihomoConfigGen.generate(
        sampleLinks['vless-reality-tcp']!,
        settings.copyWith(lanSharing: true),
        socksPort: 22838,
        httpPort: 22839,
        tun: const MihomoTunOptions(
          device: 'tun-keqdis',
          stack: TunSettings.stackSystem,
          mtu: 1500,
          ipv6: TunSettings.ipv6Close,
        ),
      );
      CoreConfigGuard.assertSafeMihomoForElevated(elevatedMihomo);
      await checkMihomo('elevated-lan-tun-session', elevatedMihomo);

      for (final dlSecurity in ['tls', 'reality', 'none']) {
        final dlExtra = jsonEncode({
          'headers': {'X-Uplink': '1'},
          'downloadSettings': {
            'address': '198.51.100.40',
            'port': dlSecurity == 'none' ? 80 : 443,
            'network': 'xhttp',
            'security': dlSecurity,
            if (dlSecurity == 'tls')
              'tlsSettings': {'serverName': 'dl.example.com'},
            if (dlSecurity == 'reality')
              'realitySettings': {
                'serverName': 'dl.example.com',
                'publicKey': validRealityPbk,
                'shortId': 'a1b2',
              },
            'xhttpSettings': {'path': '/dl'},
          },
        });
        final link =
            'vless://$uuid@198.51.100.10:443?encryption=none&security=tls&sni=up.example.com'
            '&alpn=h3&type=xhttp&path=%2Fup&extra=${Uri.encodeComponent(dlExtra)}';
        await checkMihomo(
          'xhttp-dl-$dlSecurity',
          MihomoConfigGen.generate(link, settings, socksPort: 22848),
        );
      }

      for (final extraEntry in <String, String>{
        'anytls-colon': 'anytls://user%3Ap%40ss@198.51.100.60:443?sni=any.example.com#Any',
        'vmess-none': 'vmess://$uuid@198.51.100.61:443?encryption=none&security=tls&sni=vm.example.com#VmNone',
        'trojan-special-ws': 'trojan://p%40ss%231%2F2%3F3@198.51.100.50:443?security=tls&sni=tr.example.com&type=ws&path=%2Fx#Tr',
        'mieru-plus': 'mierus://alice:s3cr3t@198.51.100.62?port=8443-8450&protocol=TCP#Mieru',
      }.entries) {
        await checkMihomo(
          'extra-${extraEntry.key}',
          MihomoConfigGen.generate(extraEntry.value, settings, socksPort: 22858),
        );
      }
    },
  );
}

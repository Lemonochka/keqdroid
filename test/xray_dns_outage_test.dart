import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:keqdroid/models/xray_core_settings.dart';
import 'package:keqdroid/utils/custom_xray_config.dart';

void main() {
  const defaults = XrayCoreSettings();
  const direct = ['domain:example.org'];
  const lifted = ['full:remote.example.org'];

  List<Map<dynamic, dynamic>> group(Map<dynamic, dynamic> dns, String rule) => [
    for (final s in dns['servers'] as List)
      if (s is Map && (s['domains'] as List?)?.contains(rule) == true) s,
  ];

  void closed(List<Map<dynamic, dynamic>> g, int n) {
    expect(g.length, n);
    for (var i = 0; i < g.length; i++) {
      expect(g[i]['skipFallback'], true);
      expect(g[i]['finalQuery'] == true, i == n - 1);
    }
  }

  test('direct NODATA cannot enter default resolver; lifted keeps backup', () {
    final dns = defaults.buildDnsBlock(
      directDomains: direct,
      liftedDomains: lifted,
      bootstrapDomains: const ['full:bootstrap.example.org'],
      proxiedDoh: true,
    );
    closed(group(dns, direct.single), 1);
    closed(group(dns, lifted.single), 2);
    closed(group(dns, 'full:bootstrap.example.org'), 2);
    expect(group(dns, direct.single).single['address'], 'localhost');
    expect(
      group(dns, lifted.single).last['tag'],
      XrayCoreSettings.liftedDnsTag,
    );
    expect((dns['servers'] as List).last['finalQuery'], true);
  });

  test('policy boundary is on last Xray-supported server only', () {
    const core = XrayCoreSettings(
      dnsPolicy:
          'a.example.org 9.9.9.9,8.8.8.8,tls://1.1.1.1\n'
          '*.example.org 1.0.0.1',
    );
    final dns = core.buildDnsBlock(directDomains: const []);
    closed(group(dns, 'full:a.example.org'), 2);
    closed(group(dns, 'domain:example.org'), 1);
    expect((dns['servers'] as List).first['address'], '9.9.9.9');
  });

  test('three custom resolvers: UDP direct tag + two for VPN', () {
    const core = XrayCoreSettings(
      dnsUseCustom: true,
      dnsServers: '192.168.1.1:5053\nhttps://1.1.1.1/dns-query\n8.8.8.8',
    );
    final dns = core.buildDnsBlock(
      directDomains: direct,
      liftedDomains: lifted,
    );
    final local = group(dns, direct.single);
    closed(local, 1);
    expect(local.single['port'], 5053);
    expect(local.single['tag'], XrayCoreSettings.bootstrapDnsTag);
    closed(group(dns, lifted.single), 2);
    expect((dns['servers'] as List).length, 5);
  });

  test('Android shared VPN suppresses auto Direct, not explicit policy', () {
    const core = XrayCoreSettings(
      dnsUseCustom: true,
      dnsPolicy: 'special.example.org localhost',
      dnsServers: '192.168.1.1\nhttps://1.1.1.1/dns-query',
    );
    final dns = core.buildDnsBlock(
      directDomains: direct,
      suppressDirect: true,
      proxiedDoh: true,
    );
    closed(group(dns, 'full:special.example.org'), 1);
    expect(jsonEncode(dns).contains('192.168.1.1'), false);
    expect(group(dns, direct.single).isEmpty, true);
  });

  test('one custom resolver remains global with its existing retry', () {
    const core = XrayCoreSettings(dnsUseCustom: true, dnsServers: '9.9.9.9');
    final dns = core.buildDnsBlock(
      directDomains: direct,
      liftedDomains: lifted,
    );
    expect(group(dns, direct.single).isEmpty, true);
    expect((dns['servers'] as List).length, 2);
  });

  test('direct, VPN, direct are not flattened into two sets', () {
    final dns = defaults.buildDnsBlock(
      directDomains: const [],
      orderedRoutes: const [
        (direct: true, domains: ['full:safe.remote.example.org']),
        (direct: false, domains: ['domain:remote.example.org']),
        (direct: true, domains: direct),
      ],
    );
    final all = dns['servers'] as List;
    expect(all.first['address'], 'localhost');
    expect(all[1]['tag'], XrayCoreSettings.liftedDnsTag);
    expect(all[2]['finalQuery'], true);
    expect(all[3]['domains'], direct);
  });

  test('provider servers stay first and unscoped fallback appends; author hosts win', () {
    const auth = {
      'servers': [
        {
          'address': 'tcp://9.9.9.9',
          'domains': ['full:intranet.example.org'],
          'skipFallback': true,
        },
        'https://1.1.1.1/dns-query',
      ],
      'hosts': {'HOST.EXAMPLE.ORG': '10.0.0.1'},
      'enableParallelQuery': true,
    };
    final fallback = defaults.buildDnsBlock(
      directDomains: direct,
      liftedDomains: lifted,
      proxiedDoh: true,
    );
    fallback['hosts'] = {'host.example.org': '10.0.0.2', 'extra.example.org': '10.0.0.3'};
    final merged = CustomXrayConfig.mergeDns(auth, fallback)!;
    final all = merged['servers'] as List;
    expect(all.first, (auth['servers'] as List).first);
    expect(all[1], 'https://1.1.1.1/dns-query');
    expect(group(merged, direct.single).isEmpty, true);
    expect(group(merged, lifted.single).isEmpty, true);
    expect(merged['hosts'], {'extra.example.org': '10.0.0.3', 'HOST.EXAMPLE.ORG': '10.0.0.1'});
    expect(merged['enableParallelQuery'], true);
    expect((auth['servers'] as List).length, 2);
  });

  test('provider disableFallback keeps author first server untouched', () {
    for (final first in [
      'https://9.9.9.9/dns-query',
      {
        'address': 'https://9.9.9.9/dns-query',
        'domains': ['full:a.example.org'],
      },
    ]) {
      final merged = CustomXrayConfig.mergeDns({
        'disableFallback': true,
        'servers': [first],
      }, defaults.buildDnsBlock(directDomains: direct))!;
      final seed = (merged['servers'] as List).first;
      expect(seed, first);
      expect(merged['disableFallback'], true);
    }
  });

  test('explicit local UDP policy stays bound to direct DNS rule', () {
    const core = XrayCoreSettings(
      dnsPolicy: 'a.example.org udp+local://192.168.10.1:5353',
    );
    final dns = core.buildDnsBlock(directDomains: direct, proxiedDoh: true);
    final server = group(dns, 'full:a.example.org').single;
    expect(server['port'], 5353);
    expect(server['tag'], XrayCoreSettings.bootstrapDnsTag);
    expect(server['finalQuery'], true);
  });

  test('provider default does not inherit automatic localhost', () {
    const auth = {
      'servers': ['https://9.9.9.9/dns-query'],
    };
    final merged = CustomXrayConfig.mergeDns(
      auth,
      defaults.buildDnsBlock(directDomains: const [], proxiedDoh: true),
    )!;
    expect(jsonEncode(merged).contains('localhost'), false);
  });

  test('local-only transports cannot form a lifted VPN group', () {
    for (final local in [
      'localhost',
      'quic+local://1.1.1.1',
      'https+local://9.9.9.9/dns-query',
      'fakedns',
    ]) {
      final core = XrayCoreSettings(
        dnsUseCustom: true,
        dnsServers: '192.168.1.1\n$local',
      );
      final dns = core.buildDnsBlock(
        directDomains: direct,
        liftedDomains: lifted,
      );
      expect(group(dns, lifted.single).isEmpty, true);
      expect(jsonEncode(dns).contains('192.168.1.1'), false);
      expect((dns['servers'] as List).single['address'], local);
    }
  });
  test('mixed custom group closes at the last routable NS', () {
    const core = XrayCoreSettings(
      dnsUseCustom: true,
      dnsServers:
          '192.168.1.1\nlocalhost\n8.8.8.8\nhttps+local://9.9.9.9/dns-query',
    );
    final dns = core.buildDnsBlock(
      directDomains: direct,
      liftedDomains: lifted,
    );
    final safe = group(dns, lifted.single);
    closed(safe, 1);
    expect(safe.single['address'], '8.8.8.8');
    closed(group(dns, direct.single), 1);
  });
}

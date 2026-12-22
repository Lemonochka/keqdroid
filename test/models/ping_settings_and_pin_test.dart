import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/probe_results.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/services/ping_service.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:keqdroid/tunnel/vpn_backend.dart';

import '../helpers/fake_tunnel_backend.dart';

class _RecordingPingBackend extends FakeTunnelBackend {
  final seenConfigs = <String>[];
  final seenTimeouts = <int>[];
  final seenConcurrencies = <int>[];
  final seenProbeCounts = <int>[];

  @override
  Future<List<ServerUrlTestResult>> xrayUrlTestBatch({
    required List<(String id, String xrayConfig)> items,
    required int socksPort,
    VpnBackend core = VpnBackend.xray,
    String testUrl = 'https://connectivitycheck.gstatic.com/generate_204',
    int timeoutMs = 15000,
    bool keepAlive = true,
  }) async {
    seenConfigs.addAll(items.map((e) => e.$2));
    seenTimeouts.add(timeoutMs);
    return [
      for (final item in items)
        (id: item.$1, success: true, latencyMs: 77, error: '', httpStatus: 204),
    ];
  }

  @override
  Future<List<ServerUrlTestResult>?> xrayUrlTestMulti({
    required String config,
    required List<(String id, int port)> probes,
    VpnBackend core = VpnBackend.xray,
    String testUrl = 'https://connectivitycheck.gstatic.com/generate_204',
    int timeoutMs = 15000,
    bool keepAlive = true,
    int concurrency = 16,
    void Function(ServerUrlTestResult item)? onEach,
  }) async {
    seenConfigs.add(config);
    seenTimeouts.add(timeoutMs);
    seenConcurrencies.add(concurrency);
    seenProbeCounts.add(probes.length);
    final out = <ServerUrlTestResult>[];
    for (var i = 0; i < probes.length; i++) {
      final item = (
        id: probes[i].$1,
        success: i != 1,
        latencyMs: i != 1 ? 50 + i * 10 : null,
        error: i != 1 ? '' : 'Timeout',
        httpStatus: i != 1 ? 204 : null,
      );
      onEach?.call(item);
      out.add(item);
    }
    return out;
  }
}

ServerItem _multiExitServer({String? pinnedExitTag}) => ServerItem(
  id: 'srv-1',
  config: jsonEncode({
    'remarks': 'UK',
    'outbounds': [
      for (final tag in ['proxy', 'res-1', 'res-2', 'res-3'])
        {
          'tag': tag,
          'protocol': 'vless',
          'settings': {
            'vnext': [
              {
                'address': '198.51.100.1',
                'port': 443,
                'users': [
                  {'id': '00000000-0000-0000-0000-000000000001'},
                ],
              },
            ],
          },
          'streamSettings': {'network': 'tcp', 'security': 'reality'},
        },
      {'tag': 'direct', 'protocol': 'freedom'},
    ],
    'routing': {
      'rules': [
        {'type': 'field', 'network': 'tcp,udp', 'balancerTag': 'bal'},
      ],
      'balancers': [
        {
          'tag': 'bal',
          'selector': ['proxy', 'res-'],
          'strategy': {'type': 'leastPing'},
        },
      ],
    },
  }),
  type: ServerItemType.manual,
  pinnedExitTag: pinnedExitTag,
);

void main() {
  test('AppSettings normalizes and round-trips new ping settings', () {
    const defaults = AppSettings();
    expect(defaults.pingTimeoutSeconds, 8);
    expect(defaults.pingConcurrency, 0);
    expect(defaults.pingBalancerDepth, 6);

    final clamped = defaults.copyWith(
      pingTimeoutSeconds: 999,
      pingConcurrency: 100,
      pingBalancerDepth: 0,
    );
    expect(clamped.pingTimeoutSeconds, 30);
    expect(clamped.pingConcurrency, 32);
    expect(clamped.pingBalancerDepth, 0);

    final low = AppSettings.fromJson({
      'pingTimeoutSeconds': 1,
      'pingConcurrency': -5,
      'pingBalancerDepth': 42,
    });
    expect(low.pingTimeoutSeconds, 3);
    expect(low.pingConcurrency, 0);
    expect(low.pingBalancerDepth, 12);

    final decoded = AppSettings.fromJsonString(clamped.toJsonString());
    expect(decoded, clamped);
    expect(decoded.hashCode, clamped.hashCode);
  });

  test('ServerItem.pinnedExitTag trims, clears to null, omits when empty', () {
    final s = _multiExitServer(pinnedExitTag: '  res-2  ');
    expect(s.pinnedExitTag, 'res-2');
    expect(s.toJson()['pinnedExitTag'], 'res-2');
    expect(ServerItem.fromJson(s.toJson()).pinnedExitTag, 'res-2');

    final cleared = s.copyWith(pinnedExitTag: null);
    expect(cleared.pinnedExitTag, isNull);
    expect(cleared.toJson().containsKey('pinnedExitTag'), isFalse);

    final blank = s.copyWith(pinnedExitTag: '   ');
    expect(blank.pinnedExitTag, isNull);
  });

  test(
    'PingService pins exit tag when valid and probes all exits with streaming',
    () async {
      final backend = _RecordingPingBackend();
      PingService.debugEngine = VpnEngine.withBackend(backend);
      PingService.debugMultiPingSupported = true;
      addTearDown(() {
        PingService.debugEngine = null;
        PingService.debugMultiPingSupported = null;
      });

      final pinned = await PingService.pingUrl(
        _multiExitServer(pinnedExitTag: 'res-2'),
        const AppSettings(pingTimeoutSeconds: 12),
        resolvedServerIp: '198.51.100.1',
      );
      expect(pinned.success, isTrue);
      expect(backend.seenTimeouts.single, 12000);
      final cfg =
          jsonDecode(backend.seenConfigs.single) as Map<String, dynamic>;
      final rules = ((cfg['routing'] as Map)['rules'] as List)
          .cast<Map<String, dynamic>>();
      expect(rules.any((r) => r['outboundTag'] == 'res-2'), isTrue);

      backend.seenConfigs.clear();
      backend.seenTimeouts.clear();

      final streamed = <String, PingResult>{};
      final out = await PingService.probeCustomXrayExits(
        _multiExitServer(),
        const ['proxy', 'res-1', 'res-2'],
        const AppSettings(pingTimeoutSeconds: 11, pingConcurrency: 2),
        onEach: (tag, res) => streamed[tag] = res,
      );
      expect(out.keys, containsAll(['proxy', 'res-1', 'res-2']));
      expect(streamed.length, 3);
      expect(out['res-1']!.success, isFalse);
      expect(backend.seenConcurrencies.every((c) => c <= 2), isTrue);
      expect(backend.seenTimeouts.every((t) => t == 11000), isTrue);

      var cancelled = false;
      final afterCancel = await PingService.probeCustomXrayExits(
        _multiExitServer(),
        const ['proxy', 'res-1', 'res-2'],
        const AppSettings(pingConcurrency: 1),
        isCancelled: () => cancelled,
        onEach: (tag, _) {
          cancelled = true;
        },
      );
      expect(afterCancel.length, lessThan(3));
    },
  );
}

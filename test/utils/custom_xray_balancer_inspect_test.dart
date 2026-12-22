import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/utils/config_gen.dart';
import 'package:keqdroid/utils/custom_xray_config.dart';

Map<String, dynamic> _vlessOutbound(
  String tag,
  String address,
  int port, {
  bool mux = false,
  String flow = '',
  String security = 'reality',
  String network = 'tcp',
  String? dialerProxy,
  Map<String, dynamic>? finalmask,
}) => {
  'tag': tag,
  'protocol': 'vless',
  'settings': {
    'vnext': [
      {
        'address': address,
        'port': port,
        'users': [
          {
            'id': '00000000-0000-0000-0000-000000000001',
            if (flow.isNotEmpty) 'flow': flow,
          },
        ],
      },
    ],
  },
  if (mux) 'mux': {'enabled': true, 'concurrency': 3},
  'streamSettings': {
    'network': network,
    'security': security,
    'sockopt': {'dialerProxy': ?dialerProxy},
    'finalmask': ?finalmask,
  },
};

String _balancerConfig({
  String? fallbackTag = 'reserve-bal',
  bool includeDirectFallback = false,
  bool includeLoopbackDirect = false,
  bool includeExtraOutbound = false,
}) {
  final outbounds = <Map<String, dynamic>>[
    _vlessOutbound('proxy', 'uk.example.com', 443, mux: true),
    for (var i = 1; i <= 7; i++)
      _vlessOutbound('reserve-$i', 'r$i.example.com', 443),
    _vlessOutbound(
      'bridge-1',
      'msk.example.com',
      20001,
      dialerProxy: 'hy2-relay',
      flow: 'xtls-rprx-vision',
    ),
    _vlessOutbound(
      'frag-1',
      'f.example.com',
      443,
      finalmask: {'tcp': <Object?>[]},
    ),
    if (includeExtraOutbound)
      _vlessOutbound('extra-out', 'extra.example.com', 8443),
    if (includeLoopbackDirect)
      {
        'tag': 'loop-direct',
        'protocol': 'loopback',
        'settings': {'inboundTag': 'loop-in'},
      },
    if (!includeDirectFallback &&
        !includeLoopbackDirect &&
        fallbackTag == 'reserve-bal')
      {
        'tag': 'loop-reserve',
        'protocol': 'loopback',
        'settings': {'inboundTag': 'reserve-in'},
      },
    {'tag': 'direct', 'protocol': 'freedom'},
    {'tag': 'block', 'protocol': 'blackhole'},
  ];

  final rules = <Map<String, dynamic>>[
    if (includeLoopbackDirect)
      {
        'type': 'field',
        'inboundTag': ['loop-in'],
        'outboundTag': 'direct',
      },
    if (!includeDirectFallback &&
        !includeLoopbackDirect &&
        fallbackTag == 'reserve-bal')
      {
        'type': 'field',
        'inboundTag': ['reserve-in'],
        'balancerTag': 'reserve-bal',
      },
    {
      'type': 'field',
      'domain': ['geosite:category-ru'],
      'outboundTag': 'direct',
    },
    {
      'type': 'field',
      'domain': ['geosite:category-ads-all'],
      'outboundTag': 'block',
    },
    {'type': 'field', 'network': 'tcp,udp', 'balancerTag': 'main-bal'},
  ];

  final balancers = <Map<String, dynamic>>[
    {
      'tag': 'main-bal',
      'selector': ['proxy', 'reserve-'],
      'strategy': {
        'type': 'leastLoad',
        'settings': {
          'costs': [
            {'match': 'reserve-', 'value': 1e16},
          ],
        },
      },
      'fallbackTag': includeDirectFallback
          ? 'direct'
          : (includeLoopbackDirect
                ? 'loop-direct'
                : (fallbackTag == 'reserve-bal'
                      ? 'loop-reserve'
                      : fallbackTag)),
    },
    if (!includeDirectFallback && !includeLoopbackDirect)
      {
        'tag': 'reserve-bal',
        'selector': ['bridge-', 'frag-'],
        'strategy': {'type': 'leastPing'},
      },
  ];

  return jsonEncode({
    'log': {'loglevel': 'warning'},
    'observatory': {
      'subjectSelector': ['proxy', 'reserve-'],
      'probeInterval': '30s',
    },
    'burstObservatory': {
      'subjectSelector': ['proxy', 'reserve-'],
    },
    'outbounds': outbounds,
    'routing': {
      'domainStrategy': 'IPIfNonMatch',
      'rules': rules,
      'balancers': balancers,
    },
  });
}

void main() {
  test('pingExitGroups returns all routes when maxCandidates <= 0 or null', () {
    final cfg = CustomXrayConfig.tryParse(_balancerConfig())!;
    final limited = cfg.pingExitTags(maxCandidates: 6);
    final allZero = cfg.pingExitTags(maxCandidates: 0);
    final allNull = cfg.pingExitTags(maxCandidates: null);

    expect(limited.length, 6);
    expect(allZero.length, 10);
    expect(allNull, allZero);
    expect(allZero.first, 'proxy');
    expect(allZero, containsAll(['reserve-7', 'bridge-1', 'frag-1']));
  });

  test('hasBalancerOrMultipleExits distinguishes single vs multi configs', () {
    final single = CustomXrayConfig.tryParse(
      jsonEncode({
        'outbounds': [
          _vlessOutbound('proxy', 'one.example.com', 443),
          {'tag': 'direct', 'protocol': 'freedom'},
        ],
      }),
    )!;
    final deadBalancer = CustomXrayConfig.tryParse(
      jsonEncode({
        'outbounds': [_vlessOutbound('proxy', 'one.example.com', 443)],
        'routing': {
          'balancers': [
            {
              'tag': 'b',
              'selector': ['missing-'],
            },
          ],
        },
      }),
    )!;
    final multi = CustomXrayConfig.tryParse(
      jsonEncode({
        'outbounds': [
          _vlessOutbound('proxy', 'one.example.com', 443),
          _vlessOutbound('backup', 'two.example.com', 443),
        ],
      }),
    )!;

    expect(single.hasBalancerOrMultipleExits, isFalse);
    expect(deadBalancer.hasBalancerOrMultipleExits, isFalse);
    expect(multi.hasBalancerOrMultipleExits, isTrue);
    expect(
      CustomXrayConfig.tryParse(_balancerConfig())!.hasBalancerOrMultipleExits,
      isTrue,
    );
  });

  test(
    'inspectBalancers reads weights, metadata, synthetic group, and direct fallback',
    () {
      final cfg = CustomXrayConfig.tryParse(
        _balancerConfig(includeExtraOutbound: true),
      )!;
      final balancers = cfg.inspectBalancers();

      expect(balancers.length, 3);
      expect(balancers[0].tag, 'main-bal');
      expect(balancers[0].strategy, 'leastLoad');
      expect(balancers[0].fallbackIsDirect, isFalse);
      expect(balancers[0].routes.first.tag, 'proxy');
      expect(balancers[0].routes.first.hasMux, isTrue);
      expect(balancers[0].routes[1].tag, 'reserve-1');

      expect(balancers[1].tag, 'reserve-bal');
      expect(balancers[1].strategy, 'leastPing');
      final bridge = balancers[1].routes.firstWhere((r) => r.tag == 'bridge-1');
      expect(bridge.dialerProxies, ['hy2-relay']);
      expect(bridge.hasVision, isTrue);
      final frag = balancers[1].routes.firstWhere((r) => r.tag == 'frag-1');
      expect(frag.hasFragment, isTrue);

      expect(balancers[2].isSynthetic, isTrue);
      expect(balancers[2].routes.map((r) => r.tag), ['extra-out']);

      final directFb = CustomXrayConfig.tryParse(
        _balancerConfig(includeDirectFallback: true),
      )!;
      expect(directFb.inspectBalancers().first.fallbackIsDirect, isTrue);

      final loopFb = CustomXrayConfig.tryParse(
        _balancerConfig(includeLoopbackDirect: true),
      )!;
      expect(loopFb.inspectBalancers().first.fallbackIsDirect, isTrue);
    },
  );

  test('inspectBalancers follows loopback into another balancer fallback', () {
    final decoded = jsonDecode(_balancerConfig()) as Map<String, dynamic>;
    final routing = decoded['routing'] as Map<String, dynamic>;
    final balancers = (routing['balancers'] as List)
        .cast<Map<String, dynamic>>();
    balancers[1]['fallbackTag'] = 'direct';

    final cfg = CustomXrayConfig.tryParse(jsonEncode(decoded))!;
    expect(cfg.inspectBalancers().first.fallbackIsDirect, isTrue);
  });

  test(
    'withPinnedExit rewrites balancer rules, keeps direct/block, drops observatory',
    () {
      final cfg = CustomXrayConfig.tryParse(_balancerConfig())!;
      final pinned = cfg.withPinnedExit('reserve-6');

      expect(pinned.json.containsKey('observatory'), isFalse);
      expect(pinned.json.containsKey('burstObservatory'), isFalse);
      final routing = pinned.json['routing'] as Map<String, dynamic>;
      expect(routing.containsKey('balancers'), isFalse);
      final rules = (routing['rules'] as List).cast<Map<String, dynamic>>();
      expect(
        rules.any((r) => r['outboundTag'] == 'direct' && r['domain'] != null),
        isTrue,
      );
      expect(
        rules.any((r) => r['outboundTag'] == 'block' && r['domain'] != null),
        isTrue,
      );
      final catchAll = rules.where((r) => r['network'] == 'tcp,udp').single;
      expect(catchAll['outboundTag'], 'reserve-6');
      expect(catchAll.containsKey('balancerTag'), isFalse);

      final unknown = cfg.withPinnedExit('does-not-exist');
      expect(
        (unknown.json['routing'] as Map<String, dynamic>).containsKey(
          'balancers',
        ),
        isTrue,
      );
    },
  );

  test(
    'ConfigGeneratorV2 applies valid pinnedExitTag and ignores missing tag',
    () {
      final raw = _balancerConfig();
      final generated =
          jsonDecode(
                ConfigGeneratorV2.generateConfig(
                  raw,
                  const AppSettings(),
                  pinnedExitTag: 'reserve-6',
                ),
              )
              as Map<String, dynamic>;
      expect(generated.containsKey('observatory'), isFalse);
      expect(generated.containsKey('burstObservatory'), isFalse);
      final routing = generated['routing'] as Map<String, dynamic>;
      expect(routing.containsKey('balancers'), isFalse);
      final rules = (routing['rules'] as List).cast<Map<String, dynamic>>();
      expect(
        rules.any(
          (r) =>
              r['ruleTag'] == 'exit-ip-probe' &&
              r['outboundTag'] == 'reserve-6',
        ),
        isTrue,
      );

      final fallback =
          jsonDecode(
                ConfigGeneratorV2.generateConfig(
                  raw,
                  const AppSettings(),
                  pinnedExitTag: 'removed-after-update',
                ),
              )
              as Map<String, dynamic>;
      final fbRouting = fallback['routing'] as Map<String, dynamic>;
      expect(fbRouting.containsKey('balancers'), isTrue);
    },
  );
}

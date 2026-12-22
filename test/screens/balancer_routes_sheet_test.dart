import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/probe_results.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/screens/servers/balancer_routes_sheet.dart';
import 'package:keqdroid/services/ping_service.dart';
import 'package:keqdroid/services/storage_service.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:keqdroid/tunnel/vpn_backend.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_tunnel_backend.dart';

class _DelayedPingBackend extends FakeTunnelBackend {
  final completer = Completer<List<ServerUrlTestResult>?>();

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
  }) => completer.future;

  @override
  Future<List<ServerUrlTestResult>> xrayUrlTestBatch({
    required List<(String id, String xrayConfig)> items,
    required int socksPort,
    VpnBackend core = VpnBackend.xray,
    String testUrl = 'https://connectivitycheck.gstatic.com/generate_204',
    int timeoutMs = 15000,
    bool keepAlive = true,
  }) async => [
    for (final item in items)
      (id: item.$1, success: true, latencyMs: 88, error: '', httpStatus: 204),
  ];
}

ServerItem _serverWithTwoBalancers() => ServerItem(
  id: 's1',
  config: jsonEncode({
    'remarks': 'UK',
    'outbounds': [
      for (final tag in ['proxy', 'res-1', 'bridge-1'])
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
        {'type': 'field', 'network': 'tcp,udp', 'balancerTag': 'main-bal'},
      ],
      'balancers': [
        {
          'tag': 'main-bal',
          'selector': ['proxy', 'res-'],
          'strategy': {'type': 'leastLoad'},
        },
        {
          'tag': 'backup-bal',
          'selector': ['bridge-'],
          'strategy': {'type': 'leastPing'},
          'fallbackTag': 'direct',
        },
      ],
    },
  }),
  type: ServerItemType.manual,
);

ServerItem _singleBalancerServer() => ServerItem(
  id: 's2',
  config: jsonEncode({
    'remarks': 'Auto',
    'outbounds': [
      for (final tag in ['de-1', 'nl-1'])
        {
          'tag': tag,
          'protocol': 'vless',
          'settings': {
            'vnext': [
              {
                'address': '198.51.100.2',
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
        {'type': 'field', 'network': 'tcp,udp', 'balancerTag': 'only-bal'},
      ],
      'balancers': [
        {
          'tag': 'only-bal',
          'selector': ['de-', 'nl-'],
          'fallbackTag': 'direct',
        },
      ],
    },
  }),
  type: ServerItemType.manual,
);

void main() {
  late StorageService storage;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    storage = StorageService(prefs);
    await storage.saveSettings(const AppSettings());
  });

  tearDown(() {
    PingService.debugEngine = null;
    PingService.debugMultiPingSupported = null;
  });

  testWidgets(
    'two-step sheet auto-probes, expands one row, selects and resets',
    (tester) async {
      final server = _serverWithTwoBalancers();
      await tester.runAsync(() => storage.saveServers([server]));
      final backend = _DelayedPingBackend();
      PingService.debugEngine = VpnEngine.withBackend(backend);
      PingService.debugMultiPingSupported = true;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageProvider.overrideWithValue(storage),
            vpnEngineProvider.overrideWithValue(VpnEngine.withBackend(backend)),
          ],
          child: MaterialApp(
            locale: const Locale('ru'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => ElevatedButton(
                  onPressed: () =>
                      showBalancerRoutesSheet(context, ref, server),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.text('main-bal'), findsOneWidget);
      expect(find.text('backup-bal'), findsOneWidget);
      expect(find.text('Остановить'), findsOneWidget);
      expect(
        find.text(
          'Если все маршруты недоступны, трафик пойдёт напрямую без VPN.',
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('Остановить'));
      await tester.pump();
      expect(find.text('Проверить'), findsOneWidget);

      await tester.tap(find.text('main-bal'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.text('proxy'), findsOneWidget);
      expect(find.text('res-1'), findsOneWidget);
      expect(find.text('Выбрать'), findsNothing);

      await tester.tap(find.text('res-1'));
      await tester.pump();
      expect(find.text('Выбрать'), findsOneWidget);
      expect(find.text('Проверить'), findsNWidgets(3));

      await tester.tap(find.text('Выбрать'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      expect(find.text('Сбросить'), findsOneWidget);
      final stored = await tester.runAsync(() => storage.getServers());
      expect(stored!.single.pinnedExitTag, 'res-1');

      await tester.tap(find.text('proxy'));
      await tester.pump();
      expect(find.text('Выбрать'), findsOneWidget);
      expect(find.text('Сбросить'), findsNothing);

      await tester.tap(find.text('res-1'));
      await tester.pump();
      await tester.tap(find.text('Сбросить'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      final afterReset = await tester.runAsync(() => storage.getServers());
      expect(afterReset!.single.pinnedExitTag, isNull);

      backend.completer.complete(const []);
      backend.dispose();
    },
  );

  testWidgets('single balancer skips step 1 and opens routes directly', (
    tester,
  ) async {
    final server = _singleBalancerServer();
    await tester.runAsync(() => storage.saveServers([server]));
    final backend = _DelayedPingBackend();
    PingService.debugEngine = VpnEngine.withBackend(backend);
    PingService.debugMultiPingSupported = true;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageProvider.overrideWithValue(storage),
          vpnEngineProvider.overrideWithValue(VpnEngine.withBackend(backend)),
        ],
        child: MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => ElevatedButton(
                onPressed: () => showBalancerRoutesSheet(context, ref, server),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text('only-bal'), findsOneWidget);
    expect(find.text('de-1'), findsOneWidget);
    expect(find.text('nl-1'), findsOneWidget);

    backend.completer.complete(const []);
    backend.dispose();
  });

  testWidgets('stale pinned exit tag is hidden from balancer list subtitle', (
    tester,
  ) async {
    final server = _serverWithTwoBalancers().copyWith(
      pinnedExitTag: 'gone-tag',
    );
    await tester.runAsync(() => storage.saveServers([server]));
    final backend = _DelayedPingBackend();
    PingService.debugEngine = VpnEngine.withBackend(backend);
    PingService.debugMultiPingSupported = true;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageProvider.overrideWithValue(storage),
          vpnEngineProvider.overrideWithValue(VpnEngine.withBackend(backend)),
        ],
        child: MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => ElevatedButton(
                onPressed: () => showBalancerRoutesSheet(context, ref, server),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    await tester.tap(find.text('Остановить'));
    await tester.pump();

    expect(find.textContaining('gone-tag'), findsNothing);
    expect(find.text('3'), findsOneWidget);

    backend.completer.complete(const []);
    backend.dispose();
  });
}

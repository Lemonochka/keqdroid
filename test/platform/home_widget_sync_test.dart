import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/platform/home_widget_sync.dart';
import 'package:keqdroid/providers/providers.dart';

class _Servers extends ServersNotifier {
  final calls = <String>[];

  @override
  ServersState build() => ServersState(
    activeServerId: 'current',
    servers: [
      for (final id in ['current', 'other'])
        ServerItem(
          id: id,
          config: 'vless://uuid@host.example:443#Finland',
          type: ServerItemType.subscription,
          subscriptionId: 'sub-$id',
        ),
    ],
  );

  @override
  Future<void> pingSingle(String serverId) async => calls.add(serverId);
}

class _Subscriptions extends SubscriptionsNotifier {
  _Subscriptions({this.local = false});

  final bool local;
  final calls = <String>[];

  @override
  Future<List<Subscription>> build() async => [
    for (final id in ['sub-current', 'sub-other'])
      Subscription(
        id: id,
        name: id,
        url: local ? '' : 'https://example.com/$id',
      ),
  ];

  @override
  Future<void> refreshTracked(Subscription sub) async => calls.add(sub.id);
}

class _Settings extends SettingsNotifier {
  @override
  Future<AppSettings> build() async => const AppSettings();
}

void main() {
  test(
    'widget actions target only the active server and its subscription',
    () async {
      final servers = _Servers();
      final subs = _Subscriptions();
      final container = ProviderContainer.test(
        overrides: [
          serversProvider.overrideWith(() => servers),
          subscriptionsProvider.overrideWith(() => subs),
          settingsNotifierProvider.overrideWith(_Settings.new),
        ],
      );
      final action = container
          .read(serversProvider.notifier)
          .handleWidgetAction;
      await action('widget_ping:other');
      await action('widget_refresh:sub-other');
      await action('widget_ping:');
      await action('unknown:current');
      expect(servers.calls, isEmpty);
      expect(subs.calls, isEmpty);
      await action('widget_ping:current');
      await action('widget_refresh:sub-current');
      container
          .read(pingingServerIdsProvider.notifier)
          .update((_) => {'current'});
      container
          .read(subscriptionRefreshingIdsProvider.notifier)
          .update((_) => {'sub-current'});
      final widget = container.read(homeWidgetServerProvider)!;
      expect(widget.id, 'current');
      expect(widget.subscriptionId, 'sub-current');
      expect(widget.refreshing, isTrue);
      expect(widget.ping, '…');
      await action('widget_ping:current');
      await action('widget_refresh:sub-current');
      expect(servers.calls, ['current']);
      expect(subs.calls, ['sub-current']);
    },
  );

  test('a profile from a file gets no refresh arrow', () async {
    final container = ProviderContainer.test(
      overrides: [
        serversProvider.overrideWith(_Servers.new),
        subscriptionsProvider.overrideWith(() => _Subscriptions(local: true)),
        settingsNotifierProvider.overrideWith(_Settings.new),
      ],
    );
    await container.read(subscriptionsProvider.future);
    final widget = container.read(homeWidgetServerProvider)!;
    expect(widget.id, 'current');
    expect(widget.subscriptionId, isNull);
  });

  ServerItem server({int? pingMs, String? pingType}) => ServerItem(
    id: 'id-1',
    config:
        'vless://uuid-1@1.2.3.4:443?security=tls&sni=x.com#🇵🇱 Poland Fast',
    type: ServerItemType.manual,
    pingMs: pingMs,
    lastTestedAt: pingMs == null ? null : DateTime(2026, 11, 1),
    lastPingType: pingType,
  );

  test('the widget gets the name without the flag and the country apart', () {
    final s = homeWidgetServer(server(), const AppSettings())!;
    expect(s.key, '🇵🇱 Poland Fast');
    expect(s.name, 'Poland Fast');
    expect(s.countryCode, 'PL');
    expect(s.ping, isNull);
  });

  test('the ping goes as the app shows it', () {
    final s = homeWidgetServer(
      server(pingMs: 38, pingType: 'tcp'),
      const AppSettings(),
    )!;
    expect(s.ping, '38 ms');
  });

  // в pingMs у замера скорости килобиты в секунду
  test('a speed test is not sent as a ping', () {
    final s = homeWidgetServer(
      server(pingMs: 42000, pingType: 'speed'),
      const AppSettings(),
    )!;
    expect(s.ping, isNull);
  });

  test('no active server sends nothing', () {
    expect(homeWidgetServer(null, const AppSettings()), isNull);
    final manual = homeWidgetServer(
      server(),
      const AppSettings(pingType: 'speed'),
    )!;
    expect(manual.allowPing, isFalse);
    expect(manual.subscriptionId, isNull);
  });

  test('widget scheme pair follows system or pins forced app brightness', () {
    final light = ColorScheme.fromSeed(
      seedColor: const Color(0xFF3A86FF),
      brightness: Brightness.light,
    );
    final dark = ColorScheme.fromSeed(
      seedColor: const Color(0xFF3A86FF),
      brightness: Brightness.dark,
    );

    final systemPair = homeWidgetSchemePair(
      mode: ThemeMode.system,
      light: light,
      dark: dark,
    );
    expect(systemPair.light, same(light));
    expect(systemPair.dark, same(dark));

    final forcedDark = homeWidgetSchemePair(
      mode: ThemeMode.dark,
      light: light,
      dark: dark,
    );
    expect(forcedDark.light, same(dark));
    expect(forcedDark.dark, same(dark));

    final forcedLight = homeWidgetSchemePair(
      mode: ThemeMode.light,
      light: light,
      dark: dark,
    );
    expect(forcedLight.light, same(light));
    expect(forcedLight.dark, same(light));
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/providers/halloween_provider.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/screens/servers_tab.dart';
import 'package:keqdroid/services/storage_service.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_tunnel_backend.dart';

class _NoHalloween extends HalloweenActiveNotifier {
  @override
  bool build() => false;
}

class _TwoSubs extends SubscriptionsNotifier {
  @override
  Future<List<Subscription>> build() async => const [
    Subscription(
      id: 'sub-hidden',
      name: 'Hidden Provider',
      url: 'https://example.com/sub1',
      serverCount: 3,
    ),
    Subscription(
      id: 'sub-open',
      name: 'Open Provider',
      url: 'https://example.com/sub2',
      serverCount: 2,
    ),
  ];
}

class _TwoGroupServers extends ServersNotifier {
  @override
  ServersState build() => ServersState(
    servers: [
      for (var i = 0; i < 3; i++)
        ServerItem(
          id: 'h$i',
          config:
              'vless://00000000-0000-0000-0000-000000000000@h$i.example.com:443?security=reality&type=tcp#HiddenNode$i',
          type: ServerItemType.subscription,
          subscriptionId: 'sub-hidden',
        ),
      for (var i = 0; i < 2; i++)
        ServerItem(
          id: 'o$i',
          config:
              'vless://00000000-0000-0000-0000-000000000000@o$i.example.com:443?security=reality&type=tcp#OpenNode$i',
          type: ServerItemType.subscription,
          subscriptionId: 'sub-open',
        ),
    ],
  );
}

void main() {
  test(
    'свёрнутые группы серверов и карточки подписок переживают перезапуск контейнера и очищают разворачивание',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      // Первый запуск приложения.
      final firstStorage = StorageService(prefs);
      final firstContainer = ProviderContainer(
        overrides: [storageProvider.overrideWithValue(firstStorage)],
      );
      addTearDown(firstContainer.dispose);

      expect(firstContainer.read(collapsedServerGroupsProvider), isEmpty);
      expect(firstContainer.read(collapsedSubscriptionCardsProvider), isEmpty);

      firstContainer
          .read(collapsedServerGroupsProvider.notifier)
          .update((m) => {...m, 'sub-hidden': true, '__manual__': true});
      firstContainer
          .read(collapsedSubscriptionCardsProvider.notifier)
          .update((m) => {...m, 'sub-hidden': true});

      // Разворачиваем обратно __manual__, оставляя sub-hidden скрытым.
      firstContainer
          .read(collapsedServerGroupsProvider.notifier)
          .update((m) => {...m, '__manual__': false});

      await Future<void>.delayed(Duration.zero);

      // Закрыли и заново открыли приложение: новый StorageService + новый ProviderContainer поверх тех же prefs.
      final secondStorage = StorageService(prefs);
      final secondContainer = ProviderContainer(
        overrides: [storageProvider.overrideWithValue(secondStorage)],
      );
      addTearDown(secondContainer.dispose);

      expect(
        secondContainer.read(collapsedServerGroupsProvider)['sub-hidden'],
        isTrue,
      );
      expect(
        secondContainer.read(collapsedServerGroupsProvider)['__manual__'] ??
            false,
        isFalse,
      );
      expect(
        secondContainer.read(collapsedSubscriptionCardsProvider)['sub-hidden'],
        isTrue,
      );

      // Удаление подписки вычищает её ключ из сохранённых свёрнутых групп и карточек.
      await secondStorage.deleteSubscription('sub-hidden');
      final thirdStorage = StorageService(prefs);
      expect(thirdStorage.getCollapsedServerGroups(), isEmpty);
      expect(thirdStorage.getCollapsedSubscriptionCards(), isEmpty);

      // Замена списка подписок (восстановление бэкапа) вычищает осиротевшие ID подписок, но сохраняет __manual__ и __chains__.
      await thirdStorage.setCollapsedServerGroups({
        'orphan-sub': true,
        'kept-sub': true,
        '__manual__': true,
        '__chains__': true,
      });
      await thirdStorage.setCollapsedSubscriptionCards({
        'orphan-sub': true,
        'kept-sub': true,
      });
      await thirdStorage.saveSubscriptions(const [
        Subscription(
          id: 'kept-sub',
          name: 'Kept',
          url: 'https://example.com/kept',
        ),
      ]);
      final fourthStorage = StorageService(prefs);
      expect(fourthStorage.getCollapsedServerGroups(), {
        'kept-sub': true,
        '__manual__': true,
        '__chains__': true,
      });
      expect(fourthStorage.getCollapsedSubscriptionCards(), {'kept-sub': true});
    },
  );

  testWidgets(
    'скрытые серверы провайдера остаются скрытыми на экране Серверы после закрытия и повторного открытия приложения',
    (tester) async {
      tester.view.physicalSize = const Size(412, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      Widget buildApp(StorageService storage, Key scopeKey) => ProviderScope(
        key: scopeKey,
        overrides: [
          storageProvider.overrideWithValue(storage),
          subscriptionsProvider.overrideWith(_TwoSubs.new),
          serversProvider.overrideWith(_TwoGroupServers.new),
          halloweenActiveProvider.overrideWith(_NoHalloween.new),
          vpnEngineProvider.overrideWithValue(
            VpnEngine.withBackend(FakeTunnelBackend()),
          ),
        ],
        child: MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(body: ServersTab()),
        ),
      );

      Future<void> settleFrames(int ms) async {
        for (var i = 0; i < ms ~/ 100; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      // Первый запуск: оба провайдера раскрыты.
      final storage1 = StorageService(prefs);
      await tester.pumpWidget(buildApp(storage1, const ValueKey('run-1')));
      await settleFrames(800);
      expect(find.textContaining('HiddenNode'), findsWidgets);
      expect(find.textContaining('OpenNode'), findsWidgets);

      // Нажимаем на шапку первого провайдера, скрывая его серверы.
      await tester.tap(find.textContaining('Hidden Provider'));
      await settleFrames(1000);
      expect(find.textContaining('HiddenNode'), findsNothing);
      expect(find.textContaining('OpenNode'), findsWidgets);

      // Полный перезапуск дерева и провайдеров поверх сохранённых SharedPreferences.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      final storage2 = StorageService(prefs);
      await tester.pumpWidget(buildApp(storage2, const ValueKey('run-2')));
      await settleFrames(800);

      // Скрытый провайдер обязан сразу открыться свёрнутым без единой карточки HiddenNode.
      expect(find.textContaining('Hidden Provider'), findsOneWidget);
      expect(find.textContaining('HiddenNode'), findsNothing);
      expect(find.textContaining('OpenNode'), findsWidgets);
    },
  );
}

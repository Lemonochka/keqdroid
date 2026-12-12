import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/server_group.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/platform/platform_bootstrap.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/screens/subscriptions_tab.dart';
import 'package:keqdroid/services/rule_list_service.dart';
import 'package:keqdroid/services/storage_service.dart';
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:keqdroid/shared/ui/server_group_anchors.dart';
import 'package:keqdroid/ui/desktop/desktop_tab_switcher.dart';
import 'package:keqdroid/ui/desktop/sidebar_group_nav.dart';

import '../../helpers/fake_tunnel_backend.dart';
import '../../helpers/test_storage.dart';

class _TestServers extends ServersNotifier {
  _TestServers(this._servers);
  final List<ServerItem> _servers;

  @override
  ServersState build() => ServersState(servers: _servers);
}

class _TestVpn extends VpnStateNotifier {
  @override
  Future<VpnState> build() async =>
      const VpnState(status: VpnStatus.disconnected);
}

class _NoRuleLists extends RuleListsNotifier {
  @override
  Map<String, RuleListStatus> build() => const {};
}

ServerItem _srv(String id, {String? subId}) => ServerItem(
  id: id,
  config:
      'vless://00000000-0000-0000-0000-000000000000@$id.example.com:443?security=reality&type=tcp#$id',
  type: subId == null ? ServerItemType.manual : ServerItemType.subscription,
  subscriptionId: subId,
);

Finder _cover(String groupKey) => find.byWidgetPredicate(
  (w) =>
      w.runtimeType.toString() == '_GroupCover' &&
      (w as dynamic).group.key == groupKey,
);

Future<void> _rightClick(WidgetTester tester, Offset pos) async {
  final gesture = await tester.startGesture(
    pos,
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await tester.pump(const Duration(milliseconds: 20));
  await gesture.up();
  await tester.pump();
}

Future<StorageService> _pumpDesktopNav(
  WidgetTester tester, {
  required List<Subscription> subs,
  required List<ServerItem> servers,
  Locale locale = const Locale('ru'),
  double textScale = 1.0,
  Size windowSize = const Size(1040, 680),
  AppSettings initialSettings = const AppSettings(),
  Widget? rightPane,
}) async {
  tester.view.physicalSize = windowSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  addTearDown(() => ServerGroupAnchors.instance.currentGroup.value = null);

  final storage = await buildStorageService();
  await storage.saveSettings(initialSettings);
  await storage.saveSubscriptions(subs);
  await storage.saveServers(servers);

  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        storageProvider.overrideWithValue(storage),
        serversProvider.overrideWith(() => _TestServers(servers)),
        vpnStateProvider.overrideWith(_TestVpn.new),
        ruleListsProvider.overrideWith(_NoRuleLists.new),
        vpnEngineProvider.overrideWithValue(
          VpnEngine.withBackend(FakeTunnelBackend()),
        ),
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: Row(
            children: [
              SizedBox(
                width: 248,
                height: 360,
                child: SidebarGroupNav(labels: 1, onOpenServers: () {}),
              ),
              Expanded(child: rightPane ?? const SizedBox()),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return storage;
}

class _AnchoredGroupsHarness extends ConsumerStatefulWidget {
  const _AnchoredGroupsHarness();

  @override
  ConsumerState<_AnchoredGroupsHarness> createState() =>
      _AnchoredGroupsHarnessState();
}

class _AnchoredGroupsHarnessState
    extends ConsumerState<_AnchoredGroupsHarness> {
  int tab = 0;

  @override
  Widget build(BuildContext context) {
    final subs = ref.watch(subscriptionsProvider).value ?? const [];
    final servers = ref.watch(serversProvider).servers;
    final groups = buildServerGroups(servers: servers, subscriptions: subs);
    return Row(
      children: [
        Column(
          children: [
            TextButton(
              key: const ValueKey('tab-servers'),
              onPressed: () => setState(() => tab = 0),
              child: const Text('Servers'),
            ),
            TextButton(
              key: const ValueKey('tab-subs'),
              onPressed: () => setState(() => tab = 1),
              child: const Text('Subs'),
            ),
            SizedBox(
              width: 248,
              height: 360,
              child: SidebarGroupNav(
                labels: 1,
                onOpenServers: () => setState(() => tab = 0),
              ),
            ),
          ],
        ),
        Expanded(
          child: DesktopTabSwitcher(
            index: tab,
            children: [
              Builder(
                builder: (tabCtx) {
                  if (TickerMode.valuesOf(tabCtx).enabled) {
                    ServerGroupAnchors.instance.requestUpdate();
                  }
                  return ServerGroupAnchorScope(
                    leadingInset: 12,
                    child: CustomScrollView(
                      slivers: [
                        for (final g in groups)
                          SliverToBoxAdapter(
                            child: ServerGroupAnchor(
                              key: ValueKey('anchor-${g.key}'),
                              groupKey: g.key,
                              child: SizedBox(height: 260, child: Text(g.key)),
                            ),
                          ),
                      ],
                    ),
                  );
                },
              ),
              const SubscriptionsTab(),
            ],
          ),
        ),
      ],
    );
  }
}

void main() {
  const menuKey = ValueKey('quick-jump-context-menu');
  const lookKey = ValueKey('quick-jump-menu-look');
  const editKey = ValueKey('quick-jump-menu-edit');
  const upKey = ValueKey('quick-jump-menu-up');
  const downKey = ValueKey('quick-jump-menu-down');
  const lockKey = ValueKey('quick-jump-menu-lock');

  testWidgets(
    'ПКМ открывает пружинное меню только у подписок, а Переместить ниже и выше плавно меняют обложки без скачка Y и не сдвигают пустые подписки',
    (tester) async {
      final subs = const [
        Subscription(
          id: 'sub-a',
          name: 'Alpha',
          url: 'https://example.com/a',
          serverCount: 2,
        ),
        Subscription(
          id: 'sub-empty-1',
          name: 'Empty 1',
          url: 'https://example.com/e1',
          serverCount: 0,
        ),
        Subscription(
          id: 'sub-empty-2',
          name: 'Empty 2',
          url: 'https://example.com/e2',
          serverCount: 0,
        ),
        Subscription(
          id: 'sub-b',
          name: 'Bravo',
          url: 'https://example.com/b',
          serverCount: 2,
        ),
      ];
      final servers = [
        _srv('a1', subId: 'sub-a'),
        _srv('b1', subId: 'sub-b'),
        _srv('m1'),
      ];

      await _pumpDesktopNav(tester, subs: subs, servers: servers);

      // Долистываем до sub-b, чтобы обложка «Ручные серверы» попала в окно карусели, и проверяем ПКМ по ней.
      ServerGroupAnchors.instance.currentGroup.value = 'sub-b';
      await tester.pumpAndSettle();
      await _rightClick(
        tester,
        tester.getCenter(_cover(kManualServerGroupKey)),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(menuKey), findsNothing);

      ServerGroupAnchors.instance.currentGroup.value = 'sub-a';
      await tester.pumpAndSettle();

      final beforeHeaderTop = tester
          .getRect(find.text('Быстрый переход'))
          .top;
      final beforeAlphaRect = tester.getRect(_cover('sub-a'));
      final beforeBravoRect = tester.getRect(_cover('sub-b'));
      expect(beforeAlphaRect.height, greaterThan(180));
      expect(beforeBravoRect.height, lessThan(60));
      expect(beforeBravoRect.top, greaterThan(beforeAlphaRect.bottom - 2));

      // ПКМ по первой подписке Alpha: раскрывается с пружинным перелётом масштаба > 1.0.
      await _rightClick(tester, tester.getCenter(_cover('sub-a')));
      var maxScale = 0.0;
      for (var ms = 0; ms < 360; ms += 12) {
        await tester.pump(const Duration(milliseconds: 12));
        final transforms = tester.widgetList<Transform>(
          find.ancestor(
            of: find.byKey(menuKey),
            matching: find.byType(Transform),
          ),
        );
        if (transforms.isNotEmpty) {
          final s = transforms.first.transform.storage[0];
          if (s > maxScale) maxScale = s;
        }
      }
      await tester.pumpAndSettle();
      expect(find.byKey(menuKey), findsOneWidget);
      expect(maxScale, greaterThan(1.001));

      expect(tester.widget<InkWell>(find.byKey(upKey)).onTap, isNull);
      expect(tester.widget<InkWell>(find.byKey(downKey)).onTap, isNotNull);

      await tester.tap(find.byKey(downKey));

      // Первый же кадр после перестановки не телепортирует ни top, ни height, ни заголовок «Быстрый переход».
      await tester.pump();
      final frame1HeaderTop = tester
          .getRect(find.text('Быстрый переход'))
          .top;
      final frame1AlphaRect = tester.getRect(_cover('sub-a'));
      final frame1BravoRect = tester.getRect(_cover('sub-b'));
      expect(frame1HeaderTop, closeTo(beforeHeaderTop, 0.5));
      expect(frame1AlphaRect.top, closeTo(beforeAlphaRect.top, 1.0));
      expect(frame1AlphaRect.height, closeTo(beforeAlphaRect.height, 1.0));
      expect(frame1BravoRect.top, closeTo(beforeBravoRect.top, 1.0));
      expect(frame1BravoRect.height, closeTo(beforeBravoRect.height, 1.0));

      // На промежуточном кадре Bravo плавно едет снизу вверх и растёт, а заголовок стоит на месте.
      await tester.pump(const Duration(milliseconds: 110));
      final midHeaderTop = tester.getRect(find.text('Быстрый переход')).top;
      final midBravoRect = tester.getRect(_cover('sub-b'));
      expect(midHeaderTop, closeTo(beforeHeaderTop, 0.5));
      expect(midBravoRect.top, lessThan(beforeBravoRect.top - 30));
      expect(midBravoRect.top, greaterThan(beforeAlphaRect.top));
      expect(midBravoRect.height, greaterThan(beforeBravoRect.height + 30));

      await tester.pumpAndSettle();
      expect(find.byKey(menuKey), findsNothing);
      expect(
        tester.getRect(_cover('sub-b')).top,
        closeTo(beforeAlphaRect.top, 1.0),
      );
      expect(
        tester.getRect(_cover('sub-b')).height,
        closeTo(beforeAlphaRect.height, 1.0),
      );
      expect(
        tester.getRect(_cover('sub-a')).top,
        closeTo(beforeBravoRect.top, 1.0),
      );

      final container = ProviderScope.containerOf(
        tester.element(find.byType(SidebarGroupNav)),
      );
      expect(
        [for (final s in container.read(subscriptionsProvider).value!) s.id],
        ['sub-b', 'sub-empty-1', 'sub-empty-2', 'sub-a'],
      );

      // Обратный шаг «Переместить выше» возвращает список в исходный порядок, не сдвигая пустые подписки.
      await _rightClick(tester, tester.getCenter(_cover('sub-a')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(upKey));
      await tester.pumpAndSettle();
      expect(
        [for (final s in container.read(subscriptionsProvider).value!) s.id],
        ['sub-a', 'sub-empty-1', 'sub-empty-2', 'sub-b'],
      );
    },
  );

  testWidgets(
    'перестановка из боковой панели на вкладке Подписки под выключенным TickerMode не сбивает карусель при возврате на Серверы',
    (tester) async {
      PlatformBootstrap.debugIsDesktopOverride = true;
      addTearDown(() => PlatformBootstrap.debugIsDesktopOverride = null);
      tester.view.physicalSize = const Size(1040, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      addTearDown(() => ServerGroupAnchors.instance.currentGroup.value = null);

      final subs = const [
        Subscription(id: 'sub-a', name: 'Alpha', url: 'https://example.com/a'),
        Subscription(id: 'sub-b', name: 'Bravo', url: 'https://example.com/b'),
      ];
      final servers = [_srv('a1', subId: 'sub-a'), _srv('b1', subId: 'sub-b')];
      final storage = await buildStorageService();
      await storage.saveSubscriptions(subs);
      await storage.saveServers(servers);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageProvider.overrideWithValue(storage),
            serversProvider.overrideWith(() => _TestServers(servers)),
            vpnStateProvider.overrideWith(_TestVpn.new),
            ruleListsProvider.overrideWith(_NoRuleLists.new),
            vpnEngineProvider.overrideWithValue(
              VpnEngine.withBackend(FakeTunnelBackend()),
            ),
          ],
          child: const MaterialApp(
            locale: Locale('ru'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: _AnchoredGroupsHarness()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(ServerGroupAnchors.instance.isEmpty, isFalse);
      expect(ServerGroupAnchors.instance.currentGroup.value, 'sub-a');

      // Уходим на вкладку «Подписки»: вкладка «Серверы» встаёт под Offstage + TickerMode(enabled: false).
      await tester.tap(find.byKey(const ValueKey('tab-subs')));
      await tester.pumpAndSettle();

      await _rightClick(tester, tester.getCenter(_cover('sub-a')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(downKey));
      await tester.pumpAndSettle();

      // Главной обложкой на слоте 0 стала Bravo, карусель не уехала за Alpha на слот 1.
      expect(tester.getRect(_cover('sub-b')).height, greaterThan(180));
      expect(tester.getRect(_cover('sub-a')).height, lessThan(60));

      // Возвращаемся на вкладку «Серверы»: карусель остаётся на Bravo без отката.
      await tester.tap(find.byKey(const ValueKey('tab-servers')));
      await tester.pumpAndSettle();
      expect(ServerGroupAnchors.instance.currentGroup.value, 'sub-b');
      expect(tester.getRect(_cover('sub-b')).height, greaterThan(180));
    },
  );

  testWidgets(
    'Закрепить порядок убирает ручки на ПК, снимается через меню карточки при скрытой карусели и не парализует перетаскивание на телефоне',
    (tester) async {
      PlatformBootstrap.debugIsDesktopOverride = true;
      addTearDown(() => PlatformBootstrap.debugIsDesktopOverride = null);

      final subs = const [
        Subscription(id: 'sub-a', name: 'Alpha', url: 'https://example.com/a'),
        Subscription(id: 'sub-b', name: 'Bravo', url: 'https://example.com/b'),
      ];
      final servers = [_srv('a1', subId: 'sub-a'), _srv('b1', subId: 'sub-b')];

      final storage = await _pumpDesktopNav(
        tester,
        subs: subs,
        servers: servers,
        rightPane: const SubscriptionsTab(),
      );

      expect(find.byIcon(Icons.drag_handle_rounded), findsNWidgets(2));
      expect(find.byType(ReorderableListView), findsOneWidget);

      await _rightClick(tester, tester.getCenter(_cover('sub-a')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(lockKey));
      await tester.pumpAndSettle();

      expect(find.byKey(menuKey), findsOneWidget);
      expect(find.byKey(const ValueKey('locked-check')), findsOneWidget);
      expect(tester.widget<InkWell>(find.byKey(upKey)).onTap, isNull);
      expect(tester.widget<InkWell>(find.byKey(downKey)).onTap, isNull);
      expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
      expect(find.byType(ReorderableListView), findsNothing);

      final persisted = await storage.getSettings();
      expect(persisted.subscriptionsOrderLocked, isTrue);

      // Закрываем контекстное меню и эмулируем пустые подписки без серверов (карусель скрыта):
      // пользователь всё равно может снять замок через кнопку «⋮» карточки подписки.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await _pumpDesktopNav(
        tester,
        subs: subs,
        servers: const [],
        initialSettings: const AppSettings(subscriptionsOrderLocked: true),
        rightPane: const SubscriptionsTab(),
      );
      expect(find.byType(CarouselView), findsNothing);
      expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);

      await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
      await tester.pumpAndSettle();
      expect(find.text('Закрепить порядок'), findsOneWidget);
      await tester.tap(find.text('Закрепить порядок'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.drag_handle_rounded), findsNWidgets(2));

      // На телефоне (Android) флаг из десктопного бэкапа не отключает перетаскивание долгим нажатием.
      PlatformBootstrap.debugIsDesktopOverride = false;
      await _pumpDesktopNav(
        tester,
        subs: subs,
        servers: servers,
        initialSettings: const AppSettings(subscriptionsOrderLocked: true),
        rightPane: const SubscriptionsTab(),
      );
      expect(find.byType(ReorderableListView), findsOneWidget);
      expect(
        find.byType(ReorderableDelayedDragStartListener),
        findsNWidgets(2),
      );
    },
  );

  testWidgets(
    'закрытое кольцо фокуса Tab/стрелок, автозакрытие при удалении подписки и отсутствие обрезки на немецком/русском и RTL при 140%',
    (tester) async {
      final subs = const [
        Subscription(id: 'sub-a', name: 'Alpha', url: 'https://example.com/a'),
        Subscription(id: 'sub-b', name: 'Bravo', url: 'https://example.com/b'),
      ];
      final servers = [_srv('a1', subId: 'sub-a'), _srv('b1', subId: 'sub-b')];

      for (final locale in const [Locale('de'), Locale('ru')]) {
        await _pumpDesktopNav(
          tester,
          subs: subs,
          servers: servers,
          locale: locale,
          textScale: 1.4,
        );
        await _rightClick(tester, tester.getCenter(_cover('sub-a')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(menuKey), findsOneWidget);

        // Ни одна подпись пункта меню не режется многоточием при масштабе 140%.
        final richTexts = tester.renderObjectList<RenderParagraph>(
          find.descendant(
            of: find.byKey(menuKey),
            matching: find.byType(RichText),
          ),
        );
        expect(richTexts, isNotEmpty);
        for (final p in richTexts) {
          expect(
            p.didExceedMaxLines,
            isFalse,
            reason:
                'строка "${p.text.toPlainText()}" обрезана в локали $locale',
          );
        }
      }

      // Нажат Shift+Tab на первом пункте: фокус зацикливается на последнем пункте «Закрепить порядок», а не уходит из меню.
      expect(Focus.of(tester.element(find.byKey(lookKey))).hasFocus, isTrue);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(Focus.of(tester.element(find.byKey(lockKey))).hasFocus, isTrue);

      // Стрелка вниз с последнего пункта возвращает фокус на первый.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(Focus.of(tester.element(find.byKey(lookKey))).hasFocus, isTrue);

      // Удаление подписки в фоне автоматически закрывает открытое контекстное меню.
      final container = ProviderScope.containerOf(
        tester.element(find.byType(SidebarGroupNav)),
      );
      await container.read(subscriptionsProvider.notifier).remove('sub-a');
      await tester.pumpAndSettle();
      expect(find.byKey(menuKey), findsNothing);

      // Персидский RTL на минимальном окне ПК 480x580 при масштабе 140% не перекрывает правую панель и открывает шторки.
      await _pumpDesktopNav(
        tester,
        subs: subs,
        servers: servers,
        locale: const Locale('fa'),
        textScale: 1.4,
        windowSize: const Size(480, 580),
      );
      await _rightClick(tester, tester.getCenter(_cover('sub-a')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final menuRect = tester.getRect(find.byKey(menuKey));
      expect(menuRect.left, greaterThanOrEqualTo(8.0));

      await tester.tap(find.byKey(lookKey));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      Navigator.of(tester.element(find.byType(BottomSheet))).pop();
      await tester.pumpAndSettle();

      await _rightClick(tester, tester.getCenter(_cover('sub-a')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(editKey));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
    },
  );
}

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/providers/halloween_provider.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/screens/servers_tab.dart';
import 'package:keqdroid/services/vpn_engine.dart';

import '../helpers/fake_tunnel_backend.dart';
import '../helpers/test_storage.dart';

// долгое нажатие на Авто: отмеченные серверы автовыбор не берёт
var _skipped = <String>{};
var _auto = true;
var _recentManualPing = false;

ServerItem _node(int i, int ping) => ServerItem(
  id: 'n$i',
  config:
      'vless://00000000-0000-0000-0000-000000000000@n$i'
      '.example.com:443?security=reality&type=tcp#Node%20$i',
  type: ServerItemType.subscription,
  subscriptionId: 's1',
  pingMs: ping,
  lastTestedAt: _recentManualPing ? DateTime.now() : DateTime(2026, 11, 2),
  lastPingType: _recentManualPing ? 'url' : null,
  autoSkip: _skipped.contains('n$i'),
);

class _FakeServers extends ServersNotifier {
  @override
  ServersState build() => ServersState(
    servers: [_node(0, 40), _node(1, 90), _node(2, 60)],
    activeServerId: _recentManualPing ? 'n1' : 'n0',
  );
}

class _FakeSubs extends SubscriptionsNotifier {
  @override
  Future<List<Subscription>> build() async => [
    Subscription(
      id: 's1',
      name: 'Group',
      url: 'https://example.com/s1',
      serverCount: 3,
      autoSelectVisible: true,
      autoSelect: _auto,
    ),
  ];
}

class _NoHalloween extends HalloweenActiveNotifier {
  @override
  bool build() => false;
}

late ProviderContainer _container;

Future<void> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(412, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final storage = await tester.runAsync(buildStorageService);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageProvider.overrideWithValue(storage!),
        serversProvider.overrideWith(_FakeServers.new),
        subscriptionsProvider.overrideWith(_FakeSubs.new),
        halloweenActiveProvider.overrideWith(_NoHalloween.new),
        vpnEngineProvider.overrideWithValue(
          VpnEngine.withBackend(FakeTunnelBackend()),
        ),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(body: ServersTab()),
      ),
    ),
  );
  await _settle(tester);
  _container = ProviderScope.containerOf(
    tester.element(find.byType(ServersTab)),
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 15; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tapAndSettle(WidgetTester tester, Finder f) async {
  await tester.tap(f);
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await _settle(tester);
}

bool _isSkipped(String id) => _container
    .read(serversProvider)
    .servers
    .firstWhere((s) => s.id == id)
    .autoSkip;

final _badges = find.byIcon(Icons.remove_rounded);

Finder _tile(String name) => find.descendant(
  of: find.byType(CustomScrollView),
  matching: find.text(name),
);

void main() {
  setUp(() {
    _skipped = {};
    _auto = true;
    _recentManualPing = false;
  });

  testWidgets('включение Авто сохраняет недавно проверенный ручной выбор', (
    tester,
  ) async {
    _auto = false;
    _recentManualPing = true;
    await _pump(tester);

    await _tapAndSettle(tester, find.text('Auto'));

    expect(
      _container.read(subscriptionsProvider).value!.single.autoSelect,
      true,
    );
    expect(_container.read(serversProvider).activeServerId, 'n1');
  });

  testWidgets('обычное нажатие на Авто выделение не включает', (tester) async {
    _auto = false;
    await _pump(tester);

    await _tapAndSettle(tester, find.text('Auto'));

    expect(_container.read(autoSkipPickingProvider), isNull);
    expect(find.text('Auto skips the marked ones'), findsNothing);
  });

  group('пульт ТВ и мышь', () {
    Future<void> focusAuto(WidgetTester tester) async {
      Focus.of(tester.element(find.text('Auto'))).requestFocus();
      await tester.pump();
    }

    bool autoOn() =>
        _container.read(subscriptionsProvider).value!.single.autoSelect;

    testWidgets(
      'удержанный OK включает выделение по отпусканию, Авто не щёлкает',
      (tester) async {
        _auto = false;
        await _pump(tester);
        await focusAuto(tester);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
        }
        expect(
          _container.read(autoSkipPickingProvider),
          isNull,
          reason:
              'посреди удержания повторы нажали бы то, что встанет на место Авто',
        );
        await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
        await _settle(tester);

        expect(_container.read(autoSkipPickingProvider), 's1');
        expect(autoOn(), isFalse);
      },
    );

    testWidgets('короткий OK с повторами клавиши щёлкает Авто один раз', (
      tester,
    ) async {
      _auto = false;
      await _pump(tester);
      await focusAuto(tester);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await _settle(tester);

      expect(autoOn(), isTrue);
      expect(_container.read(autoSkipPickingProvider), isNull);
    });

    testWidgets('OK посреди перехода в выделение не щёлкает спрятанное Авто', (
      tester,
    ) async {
      _auto = false;
      await _pump(tester);
      await focusAuto(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
      await tester.pump(const Duration(milliseconds: 100));
      expect(_container.read(autoSkipPickingProvider), 's1');

      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await _settle(tester);

      expect(autoOn(), isFalse);
      expect(_container.read(autoSkipPickingProvider), 's1');
    });

    testWidgets('правая кнопка мыши на Авто включает выделение', (
      tester,
    ) async {
      _auto = false;
      await _pump(tester);

      await tester.tap(find.text('Auto'), buttons: kSecondaryMouseButton);
      await _settle(tester);

      expect(_container.read(autoSkipPickingProvider), 's1');
      expect(autoOn(), isFalse);
    });
  });

  testWidgets('долгое нажатие на Авто включает выделение: нажатие на сервер '
      'отмечает его и не подключает, повторное снимает', (tester) async {
    await _pump(tester);

    await tester.longPress(find.text('Auto'));
    await _settle(tester);
    expect(_container.read(autoSkipPickingProvider), 's1');
    expect(find.text('Auto skips the marked ones'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);

    await _tapAndSettle(tester, _tile('Node 2'));
    expect(_isSkipped('n2'), isTrue);
    expect(_container.read(serversProvider).activeServerId, 'n0');
    expect(_badges, findsOneWidget);

    await _tapAndSettle(tester, _tile('Node 2'));
    expect(_isSkipped('n2'), isFalse);
    expect(_badges, findsNothing);
  });

  testWidgets('зажатая шапка подписки открывает оформление карточки', (
    tester,
  ) async {
    await _pump(tester);
    await tester.longPress(find.textContaining('  |  '));
    await _settle(tester);
    expect(find.text('Card look'), findsOneWidget);
    expect(find.text('Sort servers'), findsNothing);
  });

  testWidgets('последний неотмеченный отметить нельзя', (tester) async {
    _skipped = {'n1', 'n2'};
    await _pump(tester);
    await tester.longPress(find.text('Auto'));
    await _settle(tester);

    await _tapAndSettle(tester, _tile('Node 0'));

    expect(_isSkipped('n0'), isFalse);
    expect(find.text('Auto needs at least one server'), findsOneWidget);
  });

  testWidgets(
    'Готово выходит из выделения, и Авто уходит с отмеченного текущего '
    'на лучший из оставшихся',
    (tester) async {
      await _pump(tester);
      await tester.longPress(find.text('Auto'));
      await _settle(tester);
      await _tapAndSettle(tester, _tile('Node 0'));

      await _tapAndSettle(tester, find.text('Done'));

      expect(_container.read(autoSkipPickingProvider), isNull);
      expect(find.text('Auto skips the marked ones'), findsNothing);
      expect(_container.read(serversProvider).activeServerId, 'n2');
    },
  );

  testWidgets('при выключенном Авто отмеченный текущий остаётся выбранным', (
    tester,
  ) async {
    _auto = false;
    await _pump(tester);
    await tester.longPress(find.text('Auto'));
    await _settle(tester);
    await _tapAndSettle(tester, _tile('Node 0'));

    await _tapAndSettle(tester, find.text('Done'));

    expect(_container.read(serversProvider).activeServerId, 'n0');
  });

  testWidgets('кнопка Назад выходит из выделения', (tester) async {
    await _pump(tester);
    await tester.longPress(find.text('Auto'));
    await _settle(tester);

    await tester.binding.handlePopRoute();
    await _settle(tester);

    expect(_container.read(autoSkipPickingProvider), isNull);
  });

  group('Назад, пока Авто перетекает в Готово и обратно', () {
    RoutePopDisposition disposition(WidgetTester tester) =>
        ModalRoute.of(tester.element(find.byType(ServersTab)))!.popDisposition;

    testWidgets('на пути в выделение выходит из него', (tester) async {
      await _pump(tester);
      await tester.longPress(find.text('Auto'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(_container.read(autoSkipPickingProvider), 's1');
      expect(disposition(tester), RoutePopDisposition.doNotPop);

      await tester.binding.handlePopRoute();
      await _settle(tester);

      expect(_container.read(autoSkipPickingProvider), isNull);
      expect(find.text('Auto skips the marked ones'), findsNothing);
      expect(find.text('Auto'), findsOneWidget);
    });

    testWidgets('на обратном пути уже не держит', (tester) async {
      await _pump(tester);
      expect(disposition(tester), RoutePopDisposition.bubble);
      await tester.longPress(find.text('Auto'));
      await _settle(tester);
      expect(disposition(tester), RoutePopDisposition.doNotPop);

      await tester.tap(find.text('Done'));
      for (
        var i = 0;
        i < 10 && _container.read(autoSkipPickingProvider) != null;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pump(const Duration(milliseconds: 100));

      expect(_container.read(autoSkipPickingProvider), isNull);
      expect(
        find.text('Auto skips the marked ones'),
        findsOneWidget,
        reason: 'строка выбора ещё уезжает',
      );
      expect(disposition(tester), RoutePopDisposition.bubble);
    });
  });

  // подсказка выбора начинается там же, где Авто, и торчала буквой из-под её скругления
  testWidgets(
    'в начале и в конце перехода подсказка не выглядывает из-под Авто',
    (tester) async {
      await _pump(tester);
      final autoLeft = tester.getRect(find.text('Auto')).left;

      double? hintClipRight() {
        for (final element in find.byType(ClipPath).evaluate()) {
          final clipper = (element.widget as ClipPath).clipper;
          if (clipper == null || '${clipper.runtimeType}' != '_MorphSideClip') {
            continue;
          }
          final box = element.renderObject! as RenderBox;
          final bounds = clipper.getClip(box.size).getBounds();
          if (bounds.width > 0 && bounds.right < box.size.width) {
            return box.localToGlobal(Offset(bounds.right, 0)).dx;
          }
        }
        return null;
      }

      final rest = tester.getRect(
        find
            .ancestor(of: find.text('Auto'), matching: find.byType(InkWell))
            .first,
      );
      await tester.longPress(find.text('Auto'));
      await tester.pump(const Duration(milliseconds: 16));
      expect(hintClipRight(), isNotNull, reason: 'переход идёт');
      expect(hintClipRight()!, lessThanOrEqualTo(rest.left));
      expect(autoLeft, greaterThan(rest.left));

      await _settle(tester);
      await tester.tap(find.text('Done'));
      double? last;
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 10));
        final right = hintClipRight();
        if (right == null) break;
        last = right;
      }
      expect(last, isNotNull, reason: 'возврат шёл с переходом');
      expect(last!, lessThanOrEqualTo(rest.left + 0.01));
    },
  );

  testWidgets('вне выделения пометку видно, только пока Авто включено', (
    tester,
  ) async {
    _skipped = {'n2'};
    _auto = false;
    await _pump(tester);
    expect(_badges, findsNothing);
  });

  testWidgets('вне выделения при включённом Авто отмеченный помечен', (
    tester,
  ) async {
    _skipped = {'n2'};
    await _pump(tester);
    expect(_badges, findsOneWidget);
  });
}

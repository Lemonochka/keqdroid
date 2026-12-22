import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/server_group.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/models/subscription_card_theme.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/shared/ui/server_group_anchors.dart';
import 'package:keqdroid/tunnel/tunnel_state.dart';
import 'package:keqdroid/ui/desktop/sidebar_group_nav.dart';

import '../helpers/desktop_skia_frame.dart';

// Быстрый переход в боковой панели ПК: карусель обложек групп. Большая обложка у группы,
// на которой стоит список, клик по обложке ведёт к группе.
class _FakeServers extends ServersNotifier {
  _FakeServers(this._state);

  final ServersState _state;

  @override
  ServersState build() => _state;
}

class _FakeSubs extends SubscriptionsNotifier {
  _FakeSubs(this._subs);

  final List<Subscription> _subs;

  @override
  Future<List<Subscription>> build() async => _subs;
}

class _FakeSettings extends SettingsNotifier {
  @override
  Future<AppSettings> build() async => const AppSettings();
}

class _FakeVpn extends VpnStateNotifier {
  _FakeVpn(this._status);

  final VpnStatus _status;

  @override
  Future<VpnState> build() async => VpnState(status: _status);
}

ServerItem _server(String id, {String? subscriptionId}) => ServerItem(
  id: id,
  config: 'vless://uuid@$id.example:443?type=tcp&security=none',
  type: subscriptionId == null
      ? ServerItemType.manual
      : ServerItemType.subscription,
  subscriptionId: subscriptionId,
);

Subscription _sub(String id, String name) =>
    Subscription(id: id, name: name, url: 'https://example.com/$id');

final _threeGroups = [
  _server('a1', subscriptionId: 'sub-a'),
  _server('b1', subscriptionId: 'sub-b'),
  _server('b2', subscriptionId: 'sub-b'),
  _server('m1'),
];
final _subs = [_sub('sub-a', 'Alpha'), _sub('sub-b', 'Bravo')];

Future<List<int>> _pumpNav(
  WidgetTester tester, {
  List<ServerItem>? servers,
  List<Subscription>? subs,
  String? activeServerId,
  double labels = 1,
  VpnStatus status = VpnStatus.disconnected,
  bool withList = false,
}) async {
  final opened = <int>[];
  tester.view.physicalSize = const Size(800, 600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final actualServers = servers ?? _threeGroups;
  final actualSubs = subs ?? _subs;
  final groups = buildServerGroups(
    servers: actualServers,
    subscriptions: actualSubs,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        serversProvider.overrideWith(
          () => _FakeServers(
            ServersState(
              servers: actualServers,
              activeServerId: activeServerId,
            ),
          ),
        ),
        subscriptionsProvider.overrideWith(() => _FakeSubs(actualSubs)),
        settingsNotifierProvider.overrideWith(_FakeSettings.new),
        vpnStateProvider.overrideWith(() => _FakeVpn(status)),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Row(
            children: [
              SizedBox(
                width: 248,
                height: 500,
                child: SidebarGroupNav(
                  labels: labels,
                  onOpenServers: () => opened.add(1),
                ),
              ),
              Expanded(
                child: withList
                    ? ServerGroupAnchorScope(
                        leadingInset: 0,
                        child: CustomScrollView(
                          key: const Key('list'),
                          slivers: [
                            for (final g in groups)
                              SliverToBoxAdapter(
                                child: ServerGroupAnchor(
                                  groupKey: g.key,
                                  child: const SizedBox(height: 600),
                                ),
                              ),
                          ],
                        ),
                      )
                    : const SizedBox(),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return opened;
}

ScrollPosition _carouselPosition(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(
        of: find.byType(CarouselView),
        matching: find.byType(Scrollable),
      ),
    )
    .position;

final _covers = find.byWidgetPredicate(
  (w) => w.runtimeType.toString() == '_GroupCover',
);

Finder _cover(String groupKey) => find.byWidgetPredicate(
  (w) =>
      w.runtimeType.toString() == '_GroupCover' &&
      (w as dynamic).group.key == groupKey,
);

double _coverTop(WidgetTester tester, String groupKey) =>
    tester.getRect(_cover(groupKey)).top;

// по подписи большую обложку не узнать: названия на всех
String _big(WidgetTester tester) {
  final tallest = _covers.evaluate().reduce(
    (a, b) => a.size!.height >= b.size!.height ? a : b,
  );
  return (tallest.widget as dynamic).group.key as String;
}

// панель пересобирается на каждом кадре, как от анимации вкладок
Future<void> _expectNoRollback(
  WidgetTester tester,
  ScrollPosition position,
) async {
  var peak = position.pixels;
  for (var i = 0; i < 90; i++) {
    tester.element(find.byType(SidebarGroupNav)).markNeedsBuild();
    await tester.pump(const Duration(milliseconds: 16));
    expect(
      position.pixels,
      greaterThanOrEqualTo(peak - 0.5),
      reason: 'кадр ${i * 16} мс',
    );
    peak = math.max(peak, position.pixels);
  }
  await tester.pumpAndSettle();
}

// обложки красные, формы на них синие, подписи зелёные: каждое мерится своим каналом
const _coverColor = Color(0xFFFF0000);
const _shapeColor = Color(0xFF0000FF);
const _captionColor = Color(0xFF00FF00);

Future<ScrollPosition> _pumpOnScreen(WidgetTester tester, double dpr) async {
  tester.view.physicalSize = Size(248 * dpr, 500 * dpr);
  tester.view.devicePixelRatio = dpr;
  addTearDown(tester.view.reset);
  final scheme = ColorScheme.fromSeed(seedColor: _coverColor).copyWith(
    primaryContainer: _coverColor,
    tertiaryContainer: _coverColor,
    secondaryContainer: _coverColor,
    primary: _shapeColor,
    tertiary: _shapeColor,
    secondary: _shapeColor,
    onPrimaryContainer: _captionColor,
    onTertiaryContainer: _captionColor,
    onSecondaryContainer: _captionColor,
    surfaceContainerHigh: Colors.black,
    surface: Colors.black,
    onSurfaceVariant: Colors.black,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        serversProvider.overrideWith(
          () => _FakeServers(
            ServersState(
              servers: [
                _server('a1', subscriptionId: 'sub-a'),
                _server('b1', subscriptionId: 'sub-b'),
                _server('m1'),
              ],
            ),
          ),
        ),
        subscriptionsProvider.overrideWith(() => _FakeSubs(_subs)),
        settingsNotifierProvider.overrideWith(_FakeSettings.new),
        vpnStateProvider.overrideWith(() => _FakeVpn(VpnStatus.disconnected)),
      ],
      child: MaterialApp(
        theme: ThemeData(
          colorScheme: scheme,
          scaffoldBackgroundColor: Colors.black,
        ),
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: 248,
            height: 500,
            child: SidebarGroupNav(labels: 1, onOpenServers: () {}),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return _carouselPosition(tester);
}

class _Scrolling extends ScrollActivity {
  _Scrolling(super.delegate);

  @override
  bool get shouldIgnorePointer => false;

  @override
  bool get isScrolling => true;

  @override
  double get velocity => 0;
}

typedef _CoverFrame = ({Rect cover, DesktopSkiaFrame frame, double dpr});

// по 0,37 px за кадр: медленнее колеса, видно каждый пиксель
Stream<_CoverFrame> _slowScroll(
  WidgetTester tester,
  ScrollPosition position,
  double from,
  double to,
  String groupKey,
) async* {
  final dpr = tester.view.devicePixelRatio;
  final single = position as ScrollPositionWithSingleContext;
  for (var pixels = from; pixels <= to; pixels += 0.37) {
    single.beginActivity(_Scrolling(single));
    single.setPixels(pixels);
    await tester.pump();
    if (_cover(groupKey).evaluate().isEmpty) continue;
    final cover = tester.getRect(_cover(groupKey));
    if (cover.height < 40) continue;
    yield (
      cover: cover,
      frame: await DesktopSkiaFrame.capture(tester),
      dpr: dpr,
    );
  }
}

double _captionTop(_CoverFrame f) {
  final x = ((f.cover.left + 16 + 7) * f.dpr).floor();
  return f.frame
      .edges(
        x,
        (c) => c.g,
        from: (f.cover.top * f.dpr).floor() - 3,
        to: (f.cover.bottom * f.dpr).ceil() + 3,
      )!
      .top;
}

void main() {
  setUp(() => ServerGroupAnchors.instance.currentGroup.value = null);

  testWidgets(
    'большая обложка у группы, на которой стоит список, и едет за ним',
    (tester) async {
      await _pumpNav(tester);
      expect(_big(tester), 'sub-a');

      ServerGroupAnchors.instance.currentGroup.value = 'sub-b';
      await tester.pumpAndSettle();
      expect(_big(tester), 'sub-b');
      // число серверов группы рядом с названием
      expect(find.text('2'), findsOneWidget);

      ServerGroupAnchors.instance.currentGroup.value = kManualServerGroupKey;
      await tester.pumpAndSettle();
      expect(_big(tester), kManualServerGroupKey);
      // ручная группа берёт название из локализации
      expect(find.text('Manual servers'), findsOneWidget);
    },
  );

  testWidgets(
    'названия и на маленьких обложках: там посередине, на большой у нижнего края',
    (tester) async {
      await _pumpNav(tester);
      final small = tester.getRect(_cover('sub-b'));
      final smallTitle = tester.getRect(find.text('Bravo'));
      expect((smallTitle.center.dy - small.center.dy).abs(), lessThan(3));
      final big = tester.getRect(_cover('sub-a'));
      final bigTitle = tester.getRect(find.text('Alpha'));
      expect(big.bottom - bigTitle.bottom, moreOrLessEquals(14, epsilon: 0.5));
    },
  );

  // картинка, затемнение и фон сглаживались по краю каждое само, и по краю светилась полоска
  testWidgets('обложка скругляется одним слоем, а её фон шире её на 1 dp', (
    tester,
  ) async {
    await _pumpNav(tester);
    expect(
      tester.widget<CarouselView>(find.byType(CarouselView)).itemClipBehavior,
      Clip.antiAliasWithSaveLayer,
    );
    final background = find.descendant(
      of: _cover('sub-a'),
      matching: find.byWidgetPredicate(
        (w) =>
            w is CustomPaint &&
            w.painter.runtimeType.toString() == '_DefaultCoverPainter',
      ),
    );
    expect(
      tester.getRect(background),
      rectMoreOrLessEquals(tester.getRect(_cover('sub-a')).inflate(1)),
    );
  });

  testWidgets(
    'надпись над первой обложкой с запуска и после пересборки панели',
    (tester) async {
      await _pumpNav(tester);
      double gap() =>
          _coverTop(tester, 'sub-a') -
          tester.getRect(find.text('Jump to')).bottom;
      final atStart = gap();
      expect(
        atStart,
        inInclusiveRange(0, 40),
        reason: 'надпись висит над пустым местом',
      );
      // так панель пересобирается от каждой анимации вкладок
      tester.element(find.byType(SidebarGroupNav)).markNeedsBuild();
      await tester.pump();
      expect(
        gap(),
        moreOrLessEquals(atStart, epsilon: 0.5),
        reason: 'обложка заехала на надпись',
      );
    },
  );

  testWidgets('у последней группы под большой обложкой нет пустого места', (
    tester,
  ) async {
    await _pumpNav(tester);
    ServerGroupAnchors.instance.currentGroup.value = kManualServerGroupKey;
    await tester.pumpAndSettle();
    expect(_big(tester), kManualServerGroupKey);
    final panel = tester.getRect(find.byType(SidebarGroupNav));
    final big = tester.getRect(_cover(kManualServerGroupKey));
    expect(
      panel.bottom - big.bottom,
      lessThan(12),
      reason: 'снизу пустая доля',
    );
    // надпись едет вместе со стопкой и не наезжает на верхнюю обложку
    final label = tester.getRect(find.text('Jump to'));
    expect(label.bottom, lessThanOrEqualTo(_coverTop(tester, 'sub-b') + 0.5));
    expect(label.top, greaterThanOrEqualTo(panel.top));
  });

  testWidgets('к верхней группе карусель едет назад, а не крутит круг вперёд', (
    tester,
  ) async {
    await _pumpNav(tester);
    ServerGroupAnchors.instance.currentGroup.value = kManualServerGroupKey;
    await tester.pumpAndSettle();
    final position = tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byType(CarouselView),
            matching: find.byType(Scrollable),
          ),
        )
        .position;
    var last = position.pixels;
    ServerGroupAnchors.instance.currentGroup.value = 'sub-a';
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        position.pixels,
        lessThanOrEqualTo(last + 0.5),
        reason: 'кадр ${i * 16} мс',
      );
      last = position.pixels;
    }
    await tester.pumpAndSettle();
    expect(_big(tester), 'sub-a');
  });

  testWidgets(
    'каждый щелчок колеса сразу шаг, список догоняет один раз, когда колесо встало',
    (tester) async {
      final opened = await _pumpNav(tester);
      final center = tester.getCenter(find.byType(CarouselView));
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(center));
      Future<void> notch(double dy) =>
          tester.sendEventToBinding(mouse.scroll(Offset(0, dy)));

      await notch(100);
      await tester.pump(const Duration(milliseconds: 60));
      // второй щелчок посреди анимации первого: не ждёт её, а добавляет шаг
      await notch(100);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(_big(tester), kManualServerGroupKey);
      expect(opened, [1]);

      await notch(-100);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(_big(tester), 'sub-b');
      expect(opened, [1, 1]);
    },
  );

  // список едет к группе анимацией через промежуточные группы, и карусель шла за ним назад:
  // пролистанная обложка вспухала и сжималась
  testWidgets(
    'колесом через группу: пока список догоняет, карусель не откатывается',
    (tester) async {
      await _pumpNav(tester, withList: true);
      final position = _carouselPosition(tester);
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        mouse.hover(tester.getCenter(find.byType(CarouselView))),
      );
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
      await tester.pump(const Duration(milliseconds: 40));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
      await _expectNoRollback(tester, position);
      expect(_big(tester), kManualServerGroupKey);
      expect(
        ServerGroupAnchors.instance.currentGroup.value,
        kManualServerGroupKey,
      );
    },
  );

  testWidgets(
    'мышкой через группу: пока список догоняет, карусель не откатывается',
    (tester) async {
      await _pumpNav(tester, withList: true);
      final position = _carouselPosition(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(CarouselView)),
        kind: PointerDeviceKind.mouse,
      );
      for (var i = 0; i < 13; i++) {
        await gesture.moveBy(const Offset(0, -50));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pump(const Duration(milliseconds: 300));
      tester.element(find.byType(SidebarGroupNav)).markNeedsBuild();
      await gesture.up();
      await _expectNoRollback(tester, position);
      expect(_big(tester), kManualServerGroupKey);
      expect(
        ServerGroupAnchors.instance.currentGroup.value,
        kManualServerGroupKey,
      );
    },
  );

  testWidgets(
    'прыжок списка перебили прокруткой: карусель встаёт туда, где список остановился',
    (tester) async {
      await _pumpNav(tester, withList: true);
      final list = tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byKey(const Key('list')),
              matching: find.byType(Scrollable),
            ),
          )
          .position;
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        mouse.hover(tester.getCenter(find.byType(CarouselView))),
      );
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
      await tester.pump(const Duration(milliseconds: 40));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
      for (var i = 0; i < 60 && list.pixels <= 600; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(ServerGroupAnchors.instance.currentGroup.value, 'sub-b');
      list.jumpTo(600);
      await tester.pumpAndSettle();
      expect(_big(tester), 'sub-b');
    },
  );

  testWidgets('на ПК у карусели нет полосы прокрутки сбоку', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await _pumpNav(tester);
    expect(
      find.descendant(
        of: find.byType(SidebarGroupNav),
        matching: find.byType(Scrollbar),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(SidebarGroupNav),
        matching: find.byType(RawScrollbar),
      ),
      findsNothing,
    );
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('граница обложек идёт за мышью один к одному', (tester) async {
    await _pumpNav(tester);
    double bravoTop() => _coverTop(tester, 'sub-b');
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(CarouselView)),
      kind: PointerDeviceKind.mouse,
    );
    // первый сдвиг съедает порог начала тяги
    await gesture.moveBy(const Offset(0, -20));
    await tester.pump(const Duration(milliseconds: 50));
    final before = bravoTop();
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(0, -10));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(before - bravoTop(), moreOrLessEquals(100, epsilon: 2));
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('бросок мышью ведёт к соседней обложке и не проскакивает её', (
    tester,
  ) async {
    for (final step in [25.0, 50.0]) {
      await _pumpNav(tester);
      final position = _carouselPosition(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(CarouselView)),
        kind: PointerDeviceKind.mouse,
      );
      // 1500 и 3000 пикселей в секунду
      for (var i = 0; i < 6; i++) {
        await gesture.moveBy(
          Offset(0, -step),
          timeStamp: Duration(milliseconds: 16 * (i + 1)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up(timeStamp: const Duration(milliseconds: 100));
      var peak = position.pixels;
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        peak = math.max(peak, position.pixels);
      }
      await tester.pumpAndSettle();
      expect(_big(tester), 'sub-b', reason: 'шаг $step');
      // пиксель-другой перелетает сама пружина доводки Flutter, и без мыши тоже
      expect(peak, lessThanOrEqualTo(position.pixels + 3), reason: 'шаг $step');
      await tester.pumpWidget(const SizedBox());
      ServerGroupAnchors.instance.currentGroup.value = null;
    }
  });

  testWidgets(
    'тяга мышкой не в шесть раз резвее: 60 пикселей мало, 300 хватает',
    (tester) async {
      Future<void> slowDrag(double dy) async {
        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(CarouselView)),
          kind: PointerDeviceKind.mouse,
        );
        for (var i = 0; i < 10; i++) {
          await gesture.moveBy(Offset(0, dy / 10));
          await tester.pump(const Duration(milliseconds: 50));
        }
        // замираем перед отпусканием: без скорости броска решает только пройденное
        await tester.pump(const Duration(milliseconds: 300));
        await gesture.up();
        await tester.pumpAndSettle();
      }

      final opened = await _pumpNav(tester);
      await slowDrag(-60);
      expect(_big(tester), 'sub-a');
      expect(opened, isEmpty);
      await slowDrag(-300);
      expect(_big(tester), 'sub-b');
      expect(opened, [1]);
    },
  );

  testWidgets('карусель тянется мышкой, и список идёт туда, где она осела', (
    tester,
  ) async {
    final opened = await _pumpNav(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(CarouselView)),
      kind: PointerDeviceKind.mouse,
    );
    // мышь не бросает: решает пройденное, больше половины обложки
    for (var i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(0, -40));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(_big(tester), 'sub-b');
    expect(opened, [1]);
  });

  testWidgets(
    'щелчок колеса и сразу тяга назад: список там, где осела карусель, и следующий щелчок от неё',
    (tester) async {
      final opened = await _pumpNav(tester, withList: true);
      final center = tester.getCenter(find.byType(CarouselView));
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(center));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
      await tester.pump(const Duration(milliseconds: 16));
      // тяга упирается в первую обложку и кончается раньше, чем колесо отправило бы список (260 мс)
      final gesture = await tester.startGesture(
        center,
        kind: PointerDeviceKind.mouse,
      );
      for (var i = 0; i < 6; i++) {
        await gesture.moveBy(const Offset(0, 80));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(_big(tester), 'sub-a');
      expect(ServerGroupAnchors.instance.currentGroup.value, 'sub-a');
      expect(opened, isEmpty);

      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(_big(tester), 'sub-b');
      expect(ServerGroupAnchors.instance.currentGroup.value, 'sub-b');
    },
  );

  testWidgets(
    'с последней группы к первой назад по одной, через край не перескакивает',
    (tester) async {
      await _pumpNav(tester);
      ServerGroupAnchors.instance.currentGroup.value = kManualServerGroupKey;
      await tester.pumpAndSettle();
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        mouse.hover(tester.getCenter(find.byType(CarouselView))),
      );
      Future<void> wheel(double dy, int ms) async {
        await tester.sendEventToBinding(
          mouse.scroll(Offset(0, dy), timeStamp: Duration(milliseconds: ms)),
        );
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
      }

      // у последней группы вниз листать некуда: первая под ней не выглядывает
      await wheel(100, 1000);
      expect(_big(tester), kManualServerGroupKey);
      await wheel(-100, 2000);
      expect(_big(tester), 'sub-b');
      await wheel(-100, 3000);
      expect(_big(tester), 'sub-a');
      await wheel(-100, 4000);
      expect(_big(tester), 'sub-a');
    },
  );

  testWidgets(
    'двойной щелчок сворачивает и раскрывает только выбранную подписку',
    (tester) async {
      final opened = await _pumpNav(tester, labels: 0);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(SidebarGroupNav)),
      );
      final folds = collapsedServerGroupsProvider;
      container.read(folds.notifier).update((_) => {'sub-b': true});
      final point = tester.getCenter(_cover('sub-a'));
      for (final collapsed in [true, false]) {
        opened.clear();
        await tester.tapAt(point, kind: PointerDeviceKind.mouse);
        expect(opened, [1]);
        expect(container.read(folds)['sub-a'] ?? false, !collapsed);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tapAt(point, kind: PointerDeviceKind.mouse);
        expect(container.read(folds), {'sub-b': true, 'sub-a': collapsed});
        expect(opened, [1]);
        await tester.pumpAndSettle();
      }
    },
  );

  testWidgets('раздельные щелчки по обложке не сворачивают подписку', (
    tester,
  ) async {
    final opened = await _pumpNav(tester);
    final point = tester.getCenter(_cover('sub-a'));
    await tester.tapAt(point);
    await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 10));
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 90));
    await tester.tapAt(point + const Offset(0, 130));
    await tester.pumpAndSettle();
    expect(opened, [1, 1, 1]);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SidebarGroupNav)),
    );
    expect(container.read(collapsedServerGroupsProvider), isEmpty);
  });

  testWidgets('клик по краю следующей обложки открывает вкладку серверов', (
    tester,
  ) async {
    final opened = await _pumpNav(tester);
    final nav = tester.getRect(find.byType(SidebarGroupNav));
    await tester.tapAt(Offset(nav.center.dx, nav.bottom - 20));
    await tester.pumpAndSettle();
    expect(opened, [1]);
    // списка серверов в этом дереве нет: прыжок обязан промолчать, а не упасть
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'у групп без картинки обложка из форм, а не значок на пустой плашке',
    (tester) async {
      await _pumpNav(tester);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is CustomPaint &&
              w.painter.runtimeType.toString() == '_DefaultCoverPainter',
        ),
        findsWidgets,
      );
      expect(find.byIcon(Icons.edit_rounded), findsNothing);
      expect(find.byIcon(Icons.cloud_rounded), findsNothing);
    },
  );

  testWidgets(
    'большая обложка с картинкой выше 320 dp раскладывается без ошибок',
    (tester) async {
      SubscriptionCardTheme.customDirectory = '/data/app/card_themes';
      addTearDown(() => SubscriptionCardTheme.customDirectory = null);
      await _pumpNav(
        tester,
        subs: [
          Subscription(
            id: 'sub-a',
            name: 'Alpha',
            url: 'https://example.com/sub-a',
            cardThemeId: '${SubscriptionCardTheme.filePrefix}pic.png',
          ),
          _sub('sub-b', 'Bravo'),
        ],
      );
      expect(tester.getSize(_cover('sub-a')).height, greaterThan(320));
      expect(tester.takeException(), isNull);
      final picture = find.descendant(
        of: _cover('sub-a'),
        matching: find.byType(OverflowBox),
      );
      expect(
        tester.getSize(picture).width,
        tester.getSize(_cover('sub-a')).width + 2,
      );
    },
  );

  testWidgets('одна группа: переходить некуда, карусели нет', (tester) async {
    await _pumpNav(
      tester,
      servers: [_server('a1', subscriptionId: 'sub-a')],
      subs: [_sub('sub-a', 'Alpha')],
    );
    expect(find.byType(CarouselView), findsNothing);
  });

  testWidgets('в свёрнутой панели обложки без подписей', (tester) async {
    await _pumpNav(tester, labels: 0);
    expect(find.byType(CarouselView), findsOneWidget);
    expect(find.text('Alpha'), findsNothing);
    expect(find.text('Jump to'), findsNothing);
  });

  testWidgets('без подключения точки нет', (tester) async {
    await _pumpNav(tester, activeServerId: 'a1');
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            (w.decoration! as BoxDecoration).shape == BoxShape.circle,
      ),
      findsNothing,
    );
  });

  testWidgets('у группы, через которую подключено, точка у названия', (
    tester,
  ) async {
    Finder dot() => find.byWidgetPredicate(
      (w) =>
          w is Container &&
          w.decoration is BoxDecoration &&
          (w.decoration! as BoxDecoration).shape == BoxShape.circle,
    );
    await _pumpNav(tester, activeServerId: 'a1', status: VpnStatus.connected);
    expect(dot(), findsOneWidget);
  });

  // её экран: 100 %, 144 Гц
  const frame144 = Duration(microseconds: 6944);

  testWidgets(
    'на ПК второй щелчок колеса не останавливает карусель ни на кадр',
    (tester) async {
      final position = await _pumpOnScreen(tester, 1);
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        mouse.hover(tester.getCenter(find.byType(CarouselView))),
      );
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
      final steps = <double>[];
      for (var i = 0; i < 30; i++) {
        if (i == 12) {
          await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
        }
        final before = position.pixels;
        await tester.pump(frame144);
        steps.add(position.pixels - before);
      }
      // первый кадр после щелчка пружина только трогается
      expect(steps.skip(1).every((s) => s > 0.1), isTrue, reason: '$steps');
    },
  );

  testWidgets(
    'на ПК подпись доезжает до остановки вместе с обложкой, без прыжков на пиксель',
    (tester) async {
      await _pumpOnScreen(tester, 1);
      Future<double> captionNow(String key) async {
        final cover = tester.getRect(_cover(key));
        return _captionTop((
          cover: cover,
          frame: await DesktopSkiaFrame.capture(tester),
          dpr: 1.0,
        ));
      }

      final atStart = await captionNow('sub-a');
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        mouse.hover(tester.getCenter(find.byType(CarouselView))),
      );
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
      _CoverFrame? last;
      var slow = 0;
      for (var i = 0; i < 160; i++) {
        await tester.pump(frame144);
        final cover = tester.getRect(_cover('sub-a'));
        final f = (
          cover: cover,
          frame: await DesktopSkiaFrame.capture(tester),
          dpr: 1.0,
        );
        final prev = last;
        last = f;
        if (prev == null || cover.height < 40) continue;
        // пока обложка почти стоит, подпись не может прыгать на целый пиксель
        final coverMoved = math.max(
          (cover.top - prev.cover.top).abs(),
          (cover.bottom - prev.cover.bottom).abs(),
        );
        if (coverMoved > 0.3) continue;
        slow++;
        expect(
          (_captionTop(f) - _captionTop(prev)).abs(),
          lessThan(0.6),
          reason: 'кадр $i',
        );
      }
      expect(slow, greaterThan(40));
      // туда и обратно: встав, подпись стоит в том же целом пикселе, что до прокрутки, текст чёткий
      await tester.pumpAndSettle();
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, -100)));
      // подсветка наведения тонирует обложку и сбивает замер по яркости
      await tester.sendEventToBinding(mouse.hover(const Offset(124, 2)));
      await tester.pumpAndSettle();
      expect(await captionNow('sub-a'), closeTo(atStart, 0.02));
    },
  );

  for (final dpr in [1.25, 1.5]) {
    testWidgets(
      'на ПК подпись растущей обложки едет за ней и не отскакивает назад, масштаб $dpr',
      (tester) async {
        final position = await _pumpOnScreen(tester, dpr);
        final unit = position.viewportDimension / 8;
        final tops = [
          await for (final f in _slowScroll(tester, position, 0, unit, 'sub-b'))
            _captionTop(f),
        ];
        expect(tops.length, greaterThan(100));
        // На Linux FreeType сглаживает строку на ходу чуть иначе, чем в покое: верх буквы меряется
        // на десятую пикселя ниже. Отскок, который ловим, был на целый пиксель
        for (var i = 1; i < tops.length; i++) {
          expect(
            tops[i],
            lessThanOrEqualTo(tops[i - 1] + 0.25),
            reason: 'кадр $i',
          );
        }
      },
    );

    testWidgets(
      'на ПК подпись нижней обложки стоит, пока стопка садится на дно, масштаб $dpr',
      (tester) async {
        final position = await _pumpOnScreen(tester, dpr);
        final unit = position.viewportDimension / 8;
        // до первой раскладки у конца карусель знает только оценку своей длины
        ServerGroupAnchors.instance.currentGroup.value = kManualServerGroupKey;
        await tester.pumpAndSettle();
        final end = position.maxScrollExtent;
        final rows = {
          await for (final f in _slowScroll(
            tester,
            position,
            end - unit,
            end,
            kManualServerGroupKey,
          ))
            _captionTop(f).round(),
        };
        expect(rows, hasLength(1));
      },
    );

    testWidgets(
      'на ПК рисунок обложки едет вместе с её краем, а не прилипает к пикселям, масштаб $dpr',
      (tester) async {
        final position = await _pumpOnScreen(tester, dpr);
        final unit = position.viewportDimension / 8;
        final gaps = <double>[];
        await for (final f in _slowScroll(tester, position, 0, unit, 'sub-a')) {
          // пока обложка выше своей ширины, формы стоят на одном месте от её верха
          if (f.cover.height < f.cover.width + 8) break;
          final from = (f.cover.top * f.dpr).floor() - 3;
          final top = f.frame
              .edges(
                ((f.cover.left + f.cover.width * 0.6) * f.dpr).floor(),
                (c) => c.r + c.b,
                from: from,
                to: (f.cover.bottom * f.dpr).ceil(),
              )!
              .top;
          for (final side in [0.15, 0.85]) {
            final shape = f.frame.edges(
              ((f.cover.left + f.cover.width * side) * f.dpr).floor(),
              (c) => c.g < 0.03 && c.b < 0.6 ? c.b / 0.3 : 0,
              from: from,
              to: ((f.cover.top + f.cover.width * 0.6) * f.dpr).ceil(),
            );
            if (shape != null) {
              gaps.add(shape.bottom - top);
              break;
            }
          }
        }
        expect(gaps.length, greaterThan(20));
        // край формы косой, и по одному столбцу его место мерится с ошибкой до четверти пикселя;
        // прилипшая к пикселям форма отходит от края на целый
        expect(gaps.reduce(math.max) - gaps.reduce(math.min), lessThan(0.5));
      },
    );
  }

  final sixSubs = [for (var i = 1; i <= 5; i++) _sub('sub-$i', 'Sub $i')];
  final sixGroups = [
    for (var i = 1; i <= 5; i++) _server('s$i', subscriptionId: 'sub-$i'),
    _server('m1'),
  ];

  testWidgets(
    'листание вверх-вниз на середине и прокрутка до конца делают главной последнюю обложку',
    (tester) async {
      await _pumpNav(tester, servers: sixGroups, subs: sixSubs, withList: true);
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        mouse.hover(tester.getCenter(find.byType(CarouselView))),
      );
      Future<void> notch(double dy) =>
          tester.sendEventToBinding(mouse.scroll(Offset(0, dy)));

      await notch(100);
      await tester.pump(const Duration(milliseconds: 40));
      await notch(100);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(_big(tester), 'sub-3');

      await notch(100);
      await tester.pump(const Duration(milliseconds: 35));
      await notch(-100);
      await tester.pump(const Duration(milliseconds: 35));
      await notch(100);
      await tester.pump(const Duration(milliseconds: 30));
      await notch(100);
      await tester.pump(const Duration(milliseconds: 30));
      await notch(100);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(
        ServerGroupAnchors.instance.currentGroup.value,
        kManualServerGroupKey,
      );
      expect(_big(tester), kManualServerGroupKey);
      final panel = tester.getRect(find.byType(SidebarGroupNav));
      final big = tester.getRect(_cover(kManualServerGroupKey));
      expect(panel.bottom - big.bottom, lessThan(12));
    },
  );

  testWidgets(
    'после тяги мышью быстрые щелчки колеса шагают дальше по одному без сброса назад',
    (tester) async {
      await _pumpNav(tester, servers: sixGroups, subs: sixSubs, withList: true);
      final center = tester.getCenter(find.byType(CarouselView));
      final gesture = await tester.startGesture(
        center,
        kind: PointerDeviceKind.mouse,
      );
      for (var i = 0; i < 6; i++) {
        await gesture.moveBy(const Offset(0, -40));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 16));

      final mouse = TestPointer(2, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(center));
      for (var i = 0; i < 3; i++) {
        await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(_big(tester), 'sub-5');
      expect(ServerGroupAnchors.instance.currentGroup.value, 'sub-5');
    },
  );

  testWidgets(
    'на доводке после тяги и колеса обложка не скачет в размере в последнем кадре и не отскакивает',
    (tester) async {
      await _pumpNav(tester, servers: sixGroups, subs: sixSubs);
      final position = _carouselPosition(tester);
      final center = tester.getCenter(find.byType(CarouselView));

      // 1. Доводка после медленной тяги: без скачка высоты в последнем кадре
      final drag = await tester.startGesture(
        center,
        kind: PointerDeviceKind.mouse,
      );
      for (var i = 0; i < 6; i++) {
        await drag.moveBy(const Offset(0, -40));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pump(const Duration(milliseconds: 300));
      await drag.up();

      final dragHeights = <double>[tester.getRect(_cover('sub-2')).height];
      for (var i = 0; i < 400 && position.isScrollingNotifier.value; i++) {
        await tester.pump(frame144);
        dragHeights.add(tester.getRect(_cover('sub-2')).height);
      }
      expect(position.isScrollingNotifier.value, isFalse);
      await tester.pump(frame144);
      dragHeights.add(tester.getRect(_cover('sub-2')).height);
      expect(_big(tester), 'sub-2');
      for (var i = 1; i < dragHeights.length; i++) {
        expect(
          dragHeights[i],
          greaterThanOrEqualTo(dragHeights[i - 1] - 0.05),
          reason: 'кадр доводки $i: $dragHeights',
        );
      }
      final tailStart = math.max(1, dragHeights.length - 5);
      for (var i = tailStart; i < dragHeights.length; i++) {
        expect(
          (dragHeights[i] - dragHeights[i - 1]).abs(),
          lessThan(0.8),
          reason: 'скачок в конце доводки на кадре $i: $dragHeights',
        );
      }

      // 2. Бросок у конца списка: обложка не раздувается выше своей итоговой высоты
      ServerGroupAnchors.instance.currentGroup.value = 'sub-4';
      await tester.pumpAndSettle();
      final fling = await tester.startGesture(
        center,
        kind: PointerDeviceKind.mouse,
      );
      for (var i = 0; i < 6; i++) {
        await fling.moveBy(
          const Offset(0, -35),
          timeStamp: Duration(milliseconds: 16 * (i + 1)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      await fling.up(timeStamp: const Duration(milliseconds: 100));
      final flingHeights = <double>[];
      for (var i = 0; i < 180 && position.isScrollingNotifier.value; i++) {
        await tester.pump(frame144);
        if (_cover('sub-5').evaluate().isNotEmpty) {
          flingHeights.add(tester.getRect(_cover('sub-5')).height);
        }
      }
      await tester.pumpAndSettle();
      expect(_big(tester), 'sub-5');
      expect(
        flingHeights.reduce(math.max),
        lessThanOrEqualTo(flingHeights.last + 0.5),
        reason: 'перелёт высоты при броске: $flingHeights',
      );

      // 3. Колесо с середины до последней обложки: без двухступенчатой доводки
      ServerGroupAnchors.instance.currentGroup.value = 'sub-3';
      await tester.pumpAndSettle();
      final mouse = TestPointer(3, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(center));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
      await tester.pump(const Duration(milliseconds: 20));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 100)));

      final wheelHeights = <double>[];
      for (var i = 0; i < 180 && position.isScrollingNotifier.value; i++) {
        await tester.pump(frame144);
        if (_cover(kManualServerGroupKey).evaluate().isNotEmpty) {
          wheelHeights.add(
            tester.getRect(_cover(kManualServerGroupKey)).height,
          );
        }
      }
      await tester.pumpAndSettle();
      expect(_big(tester), kManualServerGroupKey);
      final wheelTail = math.max(1, wheelHeights.length - 5);
      for (var i = wheelTail; i < wheelHeights.length; i++) {
        expect(
          (wheelHeights[i] - wheelHeights[i - 1]).abs(),
          lessThan(0.8),
          reason: 'рывок колеса в конце на кадре $i: $wheelHeights',
        );
      }
    },
  );

  testWidgets(
    'короткий сдвиг карусели мышью и сразу прокрутка списка ведут карусель за списком',
    (tester) async {
      await _pumpNav(tester, servers: sixGroups, subs: sixSubs, withList: true);
      final center = tester.getCenter(find.byType(CarouselView));
      final g = await tester.startGesture(
        center,
        kind: PointerDeviceKind.mouse,
      );
      await g.moveBy(const Offset(0, -4));
      await tester.pump(const Duration(milliseconds: 24));
      await g.up();
      await tester.pump(const Duration(milliseconds: 6));

      final list = tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byKey(const Key('list')),
              matching: find.byType(Scrollable),
            ),
          )
          .position;
      list.jumpTo(list.maxScrollExtent);
      await tester.pumpAndSettle();

      expect(
        ServerGroupAnchors.instance.currentGroup.value,
        kManualServerGroupKey,
      );
      expect(_big(tester), kManualServerGroupKey);
    },
  );

  testWidgets(
    'при клике по узкой обложке волна доходит до углов раскрытой карточки, а не кругом посередине',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await _pumpOnScreen(tester, 1);

      await tester.tapAt(tester.getCenter(_cover('sub-b')));
      for (var ms = 0; ms < 225; ms += 15) {
        await tester.pump(const Duration(milliseconds: 15));
      }

      final cover = tester.getRect(_cover('sub-b'));
      expect(cover.height, greaterThan(240));
      final frame = await DesktopSkiaFrame.capture(tester);
      ({int r, int b}) rgbAt(double dx, double dy) {
        final i = (dy.floor() * frame.width + dx.floor()) * 4;
        return (r: frame.rgba[i], b: frame.rgba[i + 2]);
      }

      // с одной из сторон верхний угол свободен от синей фигуры: там чистый красный фон обложки,
      // который волна приглушает точно так же, как и в середине карточки
      final center = rgbAt(cover.center.dx, cover.center.dy);
      final leftCorner = rgbAt(cover.left + 28, cover.top + 28);
      final rightCorner = rgbAt(cover.right - 28, cover.top + 28);
      final redCorner = leftCorner.b < rightCorner.b ? leftCorner : rightCorner;
      expect(redCorner.b, lessThan(10));
      expect(center.r, lessThan(245));
      expect(redCorner.r, closeTo(center.r, 3));

      await tester.pumpAndSettle();
      debugDefaultTargetPlatformOverride = null;
    },
  );
}

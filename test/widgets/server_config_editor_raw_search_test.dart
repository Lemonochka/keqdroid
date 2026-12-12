import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/platform/platform_bootstrap.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/screens/servers/server_config_editor.dart';
import 'package:keqdroid/utils/bidi.dart';

String _buildLongXrayConfig() {
  final pad = [
    for (var i = 1; i <= 55; i++) '      "host-$i.example.net": "10.0.0.${i % 250}"',
  ].join(',\n');
  return '''
{
  "dns": {
    "hosts": {
      "lkfl2.nalog.ru": "213.24.64.175",
      "lknpd.nalog.ru": "213.24.64.181",
$pad,
      "deep.nalog.ru": "213.24.64.199"
    },
    "servers": ["1.1.1.1"]
  },
  "outbounds": [
    {
      "tag": "proxy",
      "protocol": "vless",
      "settings": {
        "vnext": [
          {
            "address": "185.22.235.13",
            "port": 443,
            "users": [{"id": "716e3485-d4f9-4471-9660-fb4b0b838100", "encryption": "none"}]
          }
        ]
      }
    }
  ],
  "remarks": "⚡ Швеция"
}''';
}

class _FakeServers extends ServersNotifier {
  _FakeServers(this._state);
  final ServersState _state;

  @override
  ServersState build() => _state;
}

class _FakeSettings extends SettingsNotifier {
  @override
  Future<AppSettings> build() async => const AppSettings();
}

Future<void> _pumpRawEditor(
  WidgetTester tester,
  ServerItem server, {
  Locale locale = const Locale('ru'),
  double textScale = 1.0,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        serversProvider.overrideWith(
          () => _FakeServers(ServersState(servers: [server])),
        ),
        settingsNotifierProvider.overrideWith(_FakeSettings.new),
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
        home: ServerConfigEditorScreen(serverId: server.id),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  const searchKey = ValueKey('raw-config-search');
  const countKey = ValueKey('raw-config-search-count');
  const prevKey = ValueKey('raw-config-search-prev');
  const nextKey = ValueKey('raw-config-search-next');
  const clearKey = ValueKey('raw-config-search-clear');
  const inputKey = ValueKey('raw-config-input');

  testWidgets(
    'карточка сырого конфига растягивается на всю высоту высокого экрана и всегда показывает поиск',
    (tester) async {
      tester.view.physicalSize = const Size(393, 873);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final server = ServerItem.fromRaw(
        _buildLongXrayConfig(),
        subscriptionId: 'sub-1',
      );
      await _pumpRawEditor(tester, server);
      expect(tester.takeException(), isNull);

      expect(find.byKey(searchKey), findsOneWidget);
      final inputRect = tester.getRect(find.byKey(inputKey));
      expect(inputRect.height, greaterThan(420));

      final saveRect = tester.getRect(find.text('Сохранить'));
      expect(saveRect.bottom, greaterThan(873 - 56));
      expect(saveRect.bottom, lessThanOrEqualTo(873));
    },
  );

  testWidgets(
    'поиск по сырому конфигу считает совпадения, листает к дальним строкам и очищается',
    (tester) async {
      tester.view.physicalSize = const Size(393, 873);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final server = ServerItem.fromRaw(_buildLongXrayConfig());
      await _pumpRawEditor(tester, server);

      final rawTextField = tester.widget<TextField>(find.byKey(inputKey));
      final scrollCtrl = rawTextField.scrollController!;
      expect(scrollCtrl.offset, 0);

      await tester.enterText(find.byKey(searchKey), 'NALOG.RU');
      await tester.pumpAndSettle();

      expect(
        tester.widget<Text>(
          find.descendant(of: find.byKey(countKey), matching: find.byType(Text)),
        ).data,
        '1 / 3',
      );

      // Третье совпадение лежит после 55 строк отступа: переход обязан докрутить поле кода.
      await tester.tap(find.byKey(nextKey));
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);

      await tester.tap(find.byKey(nextKey));
      await tester.pumpAndSettle();
      expect(find.text('3 / 3'), findsOneWidget);
      expect(scrollCtrl.offset, greaterThan(100));

      // Переход по кругу вперёд и назад.
      await tester.tap(find.byKey(nextKey));
      await tester.pumpAndSettle();
      expect(find.text('1 / 3'), findsOneWidget);

      await tester.tap(find.byKey(prevKey));
      await tester.pumpAndSettle();
      expect(find.text('3 / 3'), findsOneWidget);

      // Отсутствующая строка показывает 0 / 0 и выключает стрелки.
      await tester.enterText(find.byKey(searchKey), 'absent-host.invalid');
      await tester.pumpAndSettle();
      expect(find.text('0 / 0'), findsOneWidget);
      expect(tester.widget<IconButton>(find.byKey(prevKey)).onPressed, isNull);
      expect(tester.widget<IconButton>(find.byKey(nextKey)).onPressed, isNull);

      await tester.tap(find.byKey(clearKey));
      await tester.pumpAndSettle();
      expect(find.byKey(countKey), findsNothing);
    },
  );

  testWidgets(
    'Ctrl+F переводит фокус в поиск, а подсветка не сдвигает индексы на Unicode и IME composing',
    (tester) async {
      tester.view.physicalSize = const Size(800, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const tricky = '{\n  "remarks": "İSTANBUL ⚡ Швеция",\n  "outbounds": [{"protocol": "freedom"}]\n}';
      final server = ServerItem.fromRaw(tricky);
      await _pumpRawEditor(tester, server);

      await tester.tap(find.byKey(inputKey));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      final searchField = tester.widget<TextField>(find.byKey(searchKey));
      expect(searchField.focusNode!.hasFocus, isTrue);

      await tester.enterText(find.byKey(searchKey), 'швеция');
      await tester.pumpAndSettle();
      expect(find.text('1 / 1'), findsOneWidget);

      // Активный IME composing поверх найденного слова не должен терять символы или бросать RangeError.
      final rawCtrl = tester.widget<TextField>(find.byKey(inputKey)).controller!;
      final idx = rawCtrl.text.indexOf('Швеция');
      rawCtrl.value = rawCtrl.value.copyWith(
        composing: TextRange(start: idx, end: idx + 6),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      final ctx = tester.element(find.byKey(inputKey));
      final span = rawCtrl.buildTextSpan(
        context: ctx,
        style: const TextStyle(),
        withComposing: true,
      );
      expect(span.toPlainText(), rawCtrl.text);
    },
  );

  testWidgets(
    'под открытой клавиатурой переход к дальней строке не уводит саму строку поиска за верх экрана',
    (tester) async {
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1.0;
      tester.view.viewInsets = FakeViewPadding(bottom: 320);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);

      final server = ServerItem.fromRaw(_buildLongXrayConfig());
      await _pumpRawEditor(tester, server);

      await tester.enterText(find.byKey(searchKey), 'deep.nalog.ru');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final rawScroll = tester
          .widget<TextField>(find.byKey(inputKey))
          .scrollController!;
      expect(rawScroll.offset, greaterThan(100));

      final searchRect = tester.getRect(find.byKey(searchKey));
      expect(searchRect.top, greaterThanOrEqualTo(56));
      expect(searchRect.bottom, lessThanOrEqualTo(720 - 320));
    },
  );

  testWidgets(
    'узкий экран 320 dp с масштабом 140% и битым JSON под клавиатурой не даёт overflow',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      tester.view.viewInsets = FakeViewPadding(bottom: 260);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);

      final bigBrokenJson =
          '{\n${List.filled(200, '  "entry": "alpha",').join('\n')}\n  "broken": [1, 2\n}';
      final server = ServerItem.fromRaw(bigBrokenJson);
      await _pumpRawEditor(
        tester,
        server,
        locale: const Locale('de'),
        textScale: 1.4,
      );
      expect(tester.takeException(), isNull);

      await tester.enterText(find.byKey(searchKey), 'a');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getRect(find.byKey(searchKey)).width, greaterThan(36));
      expect(tester.getRect(find.byKey(inputKey)).height, greaterThan(60));
    },
  );

  testWidgets(
    'фарси (RTL) держит счётчик в LtrBlock и выравнивает пустую подсказку по RTL, а запрос по тексту',
    (tester) async {
      tester.view.physicalSize = const Size(393, 873);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final server = ServerItem.fromRaw(_buildLongXrayConfig());
      await _pumpRawEditor(tester, server, locale: const Locale('fa'));

      expect(
        tester.widget<TextField>(find.byKey(searchKey)).textDirection,
        TextDirection.rtl,
      );

      await tester.enterText(find.byKey(searchKey), 'nalog.ru');
      await tester.pumpAndSettle();

      expect(
        tester.widget<TextField>(find.byKey(searchKey)).textDirection,
        TextDirection.ltr,
      );
      expect(
        find.ancestor(
          of: find.text('1 / 3'),
          matching: find.byType(LtrBlock),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'на Android TV Ctrl+F включает ввод в строке поиска, а кнопки поиска используют TvFocus стиль',
    (tester) async {
      PlatformBootstrap.debugIsTelevisionOverride = true;
      addTearDown(() => PlatformBootstrap.debugIsTelevisionOverride = null);
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final server = ServerItem.fromRaw(_buildLongXrayConfig());
      await _pumpRawEditor(tester, server);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(
        tester.widget<TextField>(find.byKey(searchKey)).focusNode!.hasFocus,
        isTrue,
      );

      await tester.enterText(find.byKey(searchKey), 'nalog.ru');
      await tester.pumpAndSettle();

      final nextBtn = tester.widget<IconButton>(find.byKey(nextKey));
      final scheme = Theme.of(tester.element(find.byKey(nextKey))).colorScheme;
      expect(
        nextBtn.style?.iconColor?.resolve({WidgetState.focused}),
        scheme.onInverseSurface,
      );
    },
  );

  testWidgets(
    'Ctrl+А на русской раскладке ЙЦУКЕН (PhysicalKeyboardKey.keyF) тоже переводит фокус в поиск',
    (tester) async {
      tester.view.physicalSize = const Size(800, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final server = ServerItem.fromRaw(_buildLongXrayConfig());
      await _pumpRawEditor(tester, server);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.keyA,
        physicalKey: PhysicalKeyboardKey.keyF,
        character: 'а',
      );
      await tester.sendKeyUpEvent(
        LogicalKeyboardKey.keyA,
        physicalKey: PhysicalKeyboardKey.keyF,
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(
        tester.widget<TextField>(find.byKey(searchKey)).focusNode!.hasFocus,
        isTrue,
      );
    },
  );
}

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/models/subscription_card_layout.dart';
import 'package:keqdroid/models/subscription_card_theme.dart';
import 'package:keqdroid/platform/platform_bootstrap.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/screens/subscriptions_tab.dart';
import 'package:keqdroid/shared/ui/card_art.dart';
import 'package:keqdroid/shared/ui/expressive_button_group.dart';

import '../helpers/test_storage.dart';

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

final _details = find.byWidgetPredicate(
  (w) => w.runtimeType.toString() == '_SubCardDetails',
);

Future<void> _pumpTab(WidgetTester tester, Subscription sub) async {
  final storage = await buildStorageService();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageProvider.overrideWithValue(storage),
        subscriptionsProvider.overrideWith(() => _FakeSubs([sub])),
        settingsNotifierProvider.overrideWith(_FakeSettings.new),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const SubscriptionsTab(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Subscription _sub({
  String cardThemeId = '',
  Set<SubscriptionCardElement> hidden = const {},
  CardVeil veil = CardVeil.medium,
  String? announce,
}) => Subscription(
  id: 'a',
  name: 'Sub',
  url: 'https://example/sub',
  cardThemeId: cardThemeId,
  hiddenCardElements: hidden,
  cardVeil: veil,
  announce: announce,
);

// Доводит до открытого редактора оформления карточки.
//
// Через меню карточки, а не напрямую: половина смысла редактора в том, что до
// него можно дойти, не открывая форму с адресом подписки.
Future<void> _openCardLookSheet(
  WidgetTester tester, {
  required String cardThemeId,
  Set<SubscriptionCardElement> hidden = const {},
  CardVeil veil = CardVeil.medium,
  String? announce,
}) async {
  await _pumpTab(
    tester,
    _sub(
      cardThemeId: cardThemeId,
      hidden: hidden,
      veil: veil,
      announce: announce,
    ),
  );

  await tester.tap(find.byIcon(Icons.more_vert_rounded));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Card look'));
  await tester.pumpAndSettle();
}

void main() {
  group('каталог', () {
    test('первая тема — «без темы», её и получают по умолчанию', () {
      expect(kSubscriptionCardThemes.first.isPlain, isTrue);
      expect(const Subscription(id: 'a', name: 'n', url: 'u').cardThemeId, '');
      expect(resolveCardTheme('').isPlain, isTrue);
      expect(resolveCardTheme(null).isPlain, isTrue);
    });

    test('id уникальны — иначе выбор не отличить', () {
      final ids = kSubscriptionCardThemes.map((t) => t.id).toList();
      expect(ids.toSet().length, ids.length);
    });

    // набор утверждён 19.11.2026 по доске; id лежат в настройках подписок
    test('набор заготовок и их id', () {
      expect(kSubscriptionCardThemes.map((t) => t.id), [
        '',
        'halftone',
        'depth',
        'cookieLayers',
        'cookieShift',
        'shapePattern',
        'shapeEdge',
        'shapeAccent',
      ]);
    });

    test('старые заготовки переезжают на новые рисунки, а не пропадают', () {
      for (final old in ['sunset', 'aurora', 'dusk', 'mint', 'ember']) {
        final sub = Subscription.fromJson({
          'id': 'a',
          'name': 'n',
          'url': 'u',
          'cardThemeId': old,
        });
        final theme = resolveCardTheme(sub.cardThemeId);
        expect(theme.art, isNotNull, reason: old);
        // иначе в окошках выбора не горит ни одно
        expect(
          kSubscriptionCardThemes.map((t) => t.id),
          contains(sub.cardThemeId),
          reason: old,
        );
      }
    });

    test('своя картинка собирается из каталога приложения', () {
      SubscriptionCardTheme.customDirectory = '/data/app/card_themes';
      addTearDown(() => SubscriptionCardTheme.customDirectory = null);

      final theme = resolveCardTheme('file:sub-17.jpg');
      // Главная поломка: id в настройках был, а карточка оставалась пустой,
      // потому что тему по нему никто не собирал, и выбор картинки ничего не делал.
      expect(theme.isPlain, isFalse);
      expect(theme.asset, contains('sub-17.jpg'));
      expect(theme.id, 'file:sub-17.jpg');
    });

    test('своя картинка без известного каталога — обычная карточка', () {
      SubscriptionCardTheme.customDirectory = null;
      expect(resolveCardTheme('file:sub-17.jpg').isPlain, isTrue);
    });

    test('картинки нет на диске — тема обычная, а не «с картинкой»', () {
      // Так приезжает подписка из бэкапа, в который сама картинка не попала:
      // cardThemeId есть, файла нет. Считать такую тему картинкой нельзя:
      // шапка группы вырастала на полосу растворения, а показывать было нечего.
      SubscriptionCardTheme.customDirectory = '/data/app/card_themes';
      SubscriptionCardTheme.customFiles = {'sub-17.jpg'};
      addTearDown(() {
        SubscriptionCardTheme.customDirectory = null;
        SubscriptionCardTheme.customFiles = null;
      });

      expect(resolveCardTheme('file:sub-17.jpg').hasImage, isTrue);

      final missing = resolveCardTheme('file:sub-99.jpg');
      expect(missing.isPlain, isTrue);
      expect(missing.hasImage, isFalse);
    });

    test('каталог ещё не читали — картинка считается живой', () {
      // null у customFiles говорит, что мы не знаем, и это не повод прятать оформление:
      // список каталога мог не удаться, а карточка обязана остаться прежней.
      SubscriptionCardTheme.customDirectory = '/data/app/card_themes';
      SubscriptionCardTheme.customFiles = null;
      addTearDown(() => SubscriptionCardTheme.customDirectory = null);

      expect(resolveCardTheme('file:sub-17.jpg').hasImage, isTrue);
    });

    test('удалённая тема откатывается к обычной карточке, а не падает', () {
      // Так себя ведёт подписка, которой выбрали картинку, а картинку потом
      // выкинули из сборки.
      expect(resolveCardTheme('картинки-больше-нет').isPlain, isTrue);
    });

    test('картинка есть только у картиночных тем', () {
      SubscriptionCardTheme.customDirectory = '/data/app/card_themes';
      addTearDown(() => SubscriptionCardTheme.customDirectory = null);

      // Рисунок не пустая тема, но и не картинка: его рисуют цветами схемы на
      // месте. Пока эти два вопроса отвечались одним isPlain, шапка группы
      // серверов вырастала на полосу под картинку, которой нет.
      for (final theme in kSubscriptionCardThemes.where((t) => !t.isPlain)) {
        expect(theme.hasImage, theme.asset != null, reason: 'тема ${theme.id}');
      }
      expect(resolveCardTheme('depth').isPlain, isFalse);
      expect(resolveCardTheme('depth').hasImage, isFalse);
      expect(resolveCardTheme('').hasImage, isFalse);
      expect(resolveCardTheme('file:sub-17.jpg').hasImage, isTrue);
    });

    // подложка меняет размер с каждым кадром, пока карточка сворачивается
    test('рисунки рисуются в обеих темах, в RTL и на любом размере', () {
      for (final brightness in Brightness.values) {
        final scheme = ColorScheme.fromSeed(
          seedColor: const Color(0xFF4358E5),
          brightness: brightness,
        );
        for (final art in CardArt.values) {
          for (final size in const [
            Size(332, 188),
            Size(200, 88),
            Size(920, 60),
            Size(1, 1),
            Size.zero,
          ]) {
            for (final rtl in [false, true]) {
              final recorder = ui.PictureRecorder();
              CardArtPainter(
                art,
                scheme,
                rtl: rtl,
              ).paint(Canvas(recorder), size);
              recorder.endRecording().dispose();
            }
          }
        }
      }
    });
  });

  group('модель подписки', () {
    test('тема переживает сериализацию', () {
      const sub = Subscription(
        id: 'a',
        name: 'n',
        url: 'https://example/sub',
        cardThemeId: 'depth',
      );
      expect(Subscription.fromJson(sub.toJson()).cardThemeId, 'depth');
    });

    test('пустая тема не занимает места в хранилище', () {
      const sub = Subscription(id: 'a', name: 'n', url: 'u');
      expect(sub.toJson().containsKey('cardThemeId'), isFalse);
      expect(Subscription.fromJson(sub.toJson()).cardThemeId, '');
    });

    test('старая подписка без поля читается', () {
      final json = {'id': 'a', 'name': 'n', 'url': 'u'};
      expect(Subscription.fromJson(json).cardThemeId, '');
    });
  });

  group('подложка в списке серверов', () {
    // Смысл затеи в связи карточки с её серверами, поэтому связь включена
    // сразу, а выключают её по желанию.
    test('новая подписка показывает подложку и в группе серверов', () {
      expect(
        const Subscription(id: 'a', name: 'n', url: 'u').cardThemeInServers,
        isTrue,
      );
    });

    test('выключение переживает сериализацию', () {
      const sub = Subscription(
        id: 'a',
        name: 'n',
        url: 'u',
        cardThemeId: 'depth',
        cardThemeInServers: false,
      );
      final restored = Subscription.fromJson(sub.toJson());
      expect(restored.cardThemeInServers, isFalse);
      // Выключили картинку в списке, а сама тема карточки остаётся выбранной.
      expect(restored.cardThemeId, 'depth');
    });

    test('включённое состояние не занимает места в хранилище', () {
      const sub = Subscription(id: 'a', name: 'n', url: 'u');
      expect(sub.toJson().containsKey('cardThemeInServers'), isFalse);
    });

    // Подписки, заведённые до появления флага, должны получить новое
    // поведение, а не остаться с невидимой настройкой выключено.
    test('подписка без поля считается включённой', () {
      final json = {'id': 'a', 'name': 'n', 'url': 'u', 'cardThemeId': 'mint'};
      expect(Subscription.fromJson(json).cardThemeInServers, isTrue);
    });

    // Рисунок тоже идёт в шапку группы, поэтому и выключать его там должно
    // быть чем.
    testWidgets('у рисованной темы тумблер тоже есть', (tester) async {
      await _openCardLookSheet(tester, cardThemeId: 'depth');

      expect(find.text('Backdrop'), findsOneWidget);
      expect(find.text('Show in server list'), findsOneWidget);
    });

    testWidgets('у своей картинки тумблер на месте', (tester) async {
      SubscriptionCardTheme.customDirectory = '/data/app/card_themes';
      addTearDown(() => SubscriptionCardTheme.customDirectory = null);

      await _openCardLookSheet(tester, cardThemeId: 'file:sub-a.jpg');

      expect(find.text('Show in server list'), findsOneWidget);
    });

    testWidgets('без темы тумблера тоже нет', (tester) async {
      await _openCardLookSheet(tester, cardThemeId: '');

      expect(find.text('Show in server list'), findsNothing);
    });
  });

  Future<int> pumpBackground(
    WidgetTester tester,
    String id, {
    CardVeil veil = CardVeil.medium,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 300,
            height: 120,
            child: Builder(
              builder: (context) =>
                  resolveCardTheme(id).background(context, veil: veil),
            ),
          ),
        ),
      ),
    );
    return tester
        .widgetList(
          find.descendant(
            of: find.byType(Scaffold),
            matching: find.byType(CustomPaint),
          ),
        )
        .length;
  }

  testWidgets('рисованная тема рисует подложку', (tester) async {
    final withTheme = await pumpBackground(tester, 'halftone');
    final plain = await pumpBackground(tester, '');
    // Scaffold сам по себе тащит служебные CustomPaint, поэтому сравниваем с
    // тем же деревом без темы, а не с нулём.
    expect(withTheme, greaterThan(plain));
  });

  testWidgets('все темы каталога строятся без исключений', (tester) async {
    for (final theme in kSubscriptionCardThemes) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 300,
              height: 120,
              child: Builder(
                builder: (context) =>
                    theme.background(context, veil: CardVeil.medium),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull, reason: 'тема ${theme.id}');
    }
  });

  // текст карточки с начала строки, рисунок с другой стороны: в фарси текст справа
  testWidgets('рисунок с края без текста, в RTL с другой стороны', (
    tester,
  ) async {
    Future<(double, double)> ink(TextDirection direction) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF4358E5),
              brightness: Brightness.dark,
            ),
          ),
          home: Directionality(
            textDirection: direction,
            child: Center(
              child: RepaintBoundary(
                key: key,
                child: SizedBox(
                  width: 300,
                  height: 120,
                  child: ColoredBox(
                    color: Colors.black,
                    child: Builder(
                      builder: (context) => resolveCardTheme(
                        'cookieLayers',
                      ).background(context, veil: CardVeil.medium),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final bytes = await tester.runAsync(() async {
        final image = await boundary.toImage();
        final data = await image.toByteData();
        image.dispose();
        return data!.buffer.asUint8List();
      });
      var left = 0.0, right = 0.0;
      for (var y = 0; y < 120; y++) {
        for (var x = 0; x < 300; x++) {
          final i = (y * 300 + x) * 4;
          final v = (bytes![i] + bytes[i + 1] + bytes[i + 2]).toDouble();
          if (x < 150) {
            left += v;
          } else {
            right += v;
          }
        }
      }
      return (left, right);
    }

    final (ltrLeft, ltrRight) = await ink(TextDirection.ltr);
    expect(ltrRight, greaterThan(ltrLeft * 2));
    final (rtlLeft, rtlRight) = await ink(TextDirection.rtl);
    expect(rtlLeft, greaterThan(rtlRight * 2));
  });

  // Состав карточки и затемнение картинки настраивает редактор оформления.
  //
  // С этого началась жалоба: объявление провайдера в чужой карточке читается
  // как реклама в приложении, а убрать его было нечем.
  group('состав карточки', () {
    test('новая подписка показывает всё', () {
      const sub = Subscription(id: 'a', name: 'n', url: 'u');
      expect(sub.hiddenCardElements, isEmpty);
      expect(sub.cardPreset, SubscriptionCardPreset.full);
      for (final element in SubscriptionCardElement.values) {
        expect(sub.showsCard(element), isTrue, reason: element.name);
      }
    });

    test('состав и затемнение переживают сериализацию', () {
      final sub = _sub(
        hidden: {SubscriptionCardElement.announce},
        veil: CardVeil.none,
      );
      final restored = Subscription.fromJson(sub.toJson());
      expect(restored.hiddenCardElements, {SubscriptionCardElement.announce});
      expect(restored.cardVeil, CardVeil.none);
      expect(restored.showsCard(SubscriptionCardElement.announce), isFalse);
      expect(restored.showsCard(SubscriptionCardElement.usage), isTrue);
    });

    test('умолчания не занимают места в хранилище', () {
      const sub = Subscription(id: 'a', name: 'n', url: 'u');
      expect(sub.toJson().containsKey('cardHidden'), isFalse);
      expect(sub.toJson().containsKey('cardVeil'), isFalse);
    });

    test('настройка из версии новее не ломает разбор', () {
      // Ключ, которого в этой сборке нет, отбрасывается: иначе на нём упал бы весь
      // список подписок, и все подписки пропали бы ради одного поля оформления.
      final json = {
        'id': 'a',
        'name': 'n',
        'url': 'u',
        'cardHidden': ['announce', 'нового-такого-нет', 42],
        'cardVeil': 'ультра',
      };
      final sub = Subscription.fromJson(json);
      expect(sub.hiddenCardElements, {SubscriptionCardElement.announce});
      expect(sub.cardVeil, CardVeil.medium);
    });

    test('пресет вычисляется из состава, а не хранится рядом', () {
      expect(SubscriptionCardPreset.of(const {}), SubscriptionCardPreset.full);
      expect(
        SubscriptionCardPreset.of(SubscriptionCardPreset.compact.hidden!),
        SubscriptionCardPreset.compact,
      );
      expect(
        SubscriptionCardPreset.of(SubscriptionCardPreset.minimal.hidden!),
        SubscriptionCardPreset.minimal,
      );
      // Собранное вручную не совпадает ни с одним набором.
      expect(
        SubscriptionCardPreset.of(const {SubscriptionCardElement.usage}),
        SubscriptionCardPreset.custom,
      );
      // Выбрать свою нельзя: в неё попадают.
      expect(
        SubscriptionCardPreset.selectable,
        isNot(contains(SubscriptionCardPreset.custom)),
      );
    });

    testWidgets('объявление провайдера показывается, пока не убрано', (
      tester,
    ) async {
      await _pumpTab(tester, _sub(announce: 'Реклама бота'));

      expect(find.text('Реклама бота'), findsOneWidget);
    });

    testWidgets('скрытое объявление не рисуется на карточке', (tester) async {
      await _pumpTab(
        tester,
        _sub(
          announce: 'Реклама бота',
          hidden: {SubscriptionCardElement.announce},
        ),
      );

      expect(find.text('Реклама бота'), findsNothing);
    });

    testWidgets('у рисунка затемнять нечего', (tester) async {
      await _openCardLookSheet(tester, cardThemeId: 'depth');

      expect(find.text('Image dimming'), findsNothing);
    });

    testWidgets('у картинки затемнение выбирается шагами', (tester) async {
      SubscriptionCardTheme.customDirectory = '/data/app/card_themes';
      addTearDown(() => SubscriptionCardTheme.customDirectory = null);

      await _openCardLookSheet(tester, cardThemeId: 'file:sub-a.jpg');

      expect(find.text('Image dimming'), findsOneWidget);
      // Вариант нет тоже считается шагом: именно его и просили.
      expect(find.text('Off'), findsOneWidget);
      expect(find.text('Heavy'), findsOneWidget);
    });

    // Образец наверху шторки показывает настоящую карточку, а не картинку с двумя
    // строчками: на вопрос, что изменится, если убрать трафик, нарисованный
    // отдельно образец не отвечал никак.
    testWidgets('образец в шторке — та же карточка со всем содержимым', (
      tester,
    ) async {
      await _openCardLookSheet(
        tester,
        cardThemeId: '',
        announce: 'Реклама бота',
      );

      // Две: одна в списке под шторкой, вторая в образце.
      expect(find.text('Реклама бота'), findsNWidgets(2));
    });

    testWidgets('длинное объявление в образце не съедает место под настройки', (
      tester,
    ) async {
      final long = List.filled(40, 'Длинное объявление провайдера.').join(' ');
      await _openCardLookSheet(tester, cardThemeId: '', announce: long);

      final texts = tester.widgetList<Text>(find.text(long)).toList();
      expect(texts, hasLength(2), reason: 'карточка в списке и образец');
      final inSheet = tester.widget<Text>(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text(long),
        ),
      );
      expect(inSheet.maxLines, 2);
      final inList = texts.firstWhere((t) => !identical(t, inSheet));
      expect(inList.maxLines, isNull, reason: 'в списке целиком, как было');

      final sheet = tester.getSize(find.byType(BottomSheet)).height;
      final settings = tester
          .getSize(
            find
                .descendant(
                  of: find.byType(BottomSheet),
                  matching: find.byType(SingleChildScrollView),
                )
                .first,
          )
          .height;
      expect(settings, greaterThan(sheet / 3));
    });

    testWidgets('переключатель убирает часть и из образца тоже', (
      tester,
    ) async {
      await _openCardLookSheet(
        tester,
        cardThemeId: '',
        announce: 'Реклама бота',
      );

      final tile = find.ancestor(
        of: find.text('Provider announcement'),
        matching: find.byType(SwitchListTile),
      );
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();

      // Ни в образце, ни на самой карточке: правка применяется сразу.
      expect(find.text('Реклама бота'), findsNothing);
    });

    testWidgets('свёрнутая карточка в образце всё равно раскрыта', (
      tester,
    ) async {
      // от свёрнутой части остаётся полоска в 10 dp
      int expandedCards() =>
          _details.evaluate().where((e) => e.size!.height > 10.5).length;

      await _pumpTab(tester, _sub());
      await tester.tap(find.byIcon(Icons.expand_more_rounded));
      await tester.pumpAndSettle();
      expect(expandedCards(), 0, reason: 'карточку в списке свернули');

      await tester.tap(find.byIcon(Icons.more_vert_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Card look'));
      await tester.pumpAndSettle();

      // Свёрнутый образец прятал бы ровно то, что в этой шторке переключают,
      // поэтому у него своя ProviderScope.
      expect(expandedCards(), 1, reason: 'образец развёрнут');
    });

    // картинка и затемнение сглаживались по краю каждое само, и край светился полоской
    testWidgets(
      'подложка карточки шире неё на 1 dp и на ПК скругляется одним слоем',
      (tester) async {
        PlatformBootstrap.debugIsDesktopOverride = true;
        addTearDown(() => PlatformBootstrap.debugIsDesktopOverride = null);
        await _pumpTab(tester, _sub(cardThemeId: 'depth'));
        final art = find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is CardArtPainter,
        );
        final clip = find
            .ancestor(of: art, matching: find.byType(ClipRRect))
            .first;
        expect(
          tester.widget<ClipRRect>(clip).clipBehavior,
          Clip.antiAliasWithSaveLayer,
        );
        expect(
          tester.getRect(art),
          rectMoreOrLessEquals(tester.getRect(clip).inflate(1)),
        );
      },
    );

    testWidgets(
      'сложный рисунок на ПК заменяется изображением после стабилизации размера',
      (tester) async {
        PlatformBootstrap.debugIsDesktopOverride = true;
        addTearDown(() => PlatformBootstrap.debugIsDesktopOverride = null);
        await _pumpTab(tester, _sub(cardThemeId: 'halftone'));
        await tester.pump(const Duration(milliseconds: 150));

        final image = find.byWidgetPredicate(
          (w) => w is Image && w.excludeFromSemantics && w.fit == BoxFit.fill,
        );
        expect(image, findsOneWidget);

        await tester.tap(find.byIcon(Icons.expand_more_rounded));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        expect(image, findsNothing);
        expect(
          find.byWidgetPredicate(
            (w) => w is CustomPaint && w.painter is CardArtPainter,
          ),
          findsOneWidget,
        );

        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 150));
        expect(image, findsOneWidget);

        tester.view.devicePixelRatio = 1.25;
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 150));
        expect(image, findsNothing);
      },
    );

    testWidgets(
      'новая карточка сразу берёт живое изображение после сброса imageCache',
      (tester) async {
        final scheme = ColorScheme.fromSeed(seedColor: Colors.teal);
        final painter = CardArtPainter(CardArt.halftone, scheme);
        Widget host({required bool showSecond}) => MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                SizedBox(
                  key: const ValueKey(1),
                  width: 300,
                  height: 120,
                  child: CachedCardArt(painter: painter, bottomBleed: 12),
                ),
                if (showSecond)
                  SizedBox(
                    key: const ValueKey(2),
                    width: 300,
                    height: 120,
                    child: CachedCardArt(painter: painter, bottomBleed: 12),
                  ),
              ],
            ),
          ),
        );

        await tester.pumpWidget(host(showSecond: false));
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.byType(Image), findsOneWidget);

        // В трее через 2 минуты вызывается imageCache.clear(): keepAlive уходит,
        // а смонтированная карточка остаётся в liveImages.
        PaintingBinding.instance.imageCache.clear();

        await tester.pumpWidget(host(showSecond: true));
        await tester.pump();
        expect(find.byType(Image), findsNWidgets(2));
      },
    );

    testWidgets(
      'карточка сворачивается пружиной, как группа серверов: край пружинит, '
      'а свёрнутое обратно не выглядывает',
      (tester) async {
        await _pumpTab(tester, _sub());
        final open = tester.getSize(_details).height;
        await tester.tap(find.byIcon(Icons.expand_more_rounded));
        await tester.pump();
        final heights = <double>[];
        for (var i = 0; i < 60; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          heights.add(tester.getSize(_details).height);
        }
        expect(heights.first, inExclusiveRange(10, open), reason: 'не разом');
        expect(heights.reduce(math.min), lessThan(9), reason: 'край пружинит');
        final shut = heights.indexWhere((h) => h <= 10);
        expect(heights.skip(shut).every((h) => h <= 10.01), isTrue);
        expect(heights.last, 10);

        await tester.tap(find.byIcon(Icons.expand_more_rounded));
        await tester.pumpAndSettle();
        expect(
          tester.getSize(_details).height,
          moreOrLessEquals(open, epsilon: 0.01),
        );
      },
    );

    testWidgets('редактор показывает состав и текущий пресет', (tester) async {
      await _openCardLookSheet(
        tester,
        cardThemeId: '',
        hidden: SubscriptionCardPreset.compact.hidden!,
      );

      expect(find.text('What to show'), findsOneWidget);
      expect(find.text('Provider announcement'), findsOneWidget);

      final announce = tester.widget<SwitchListTile>(
        find.ancestor(
          of: find.text('Provider announcement'),
          matching: find.byType(SwitchListTile),
        ),
      );
      final usage = tester.widget<SwitchListTile>(
        find.ancestor(
          of: find.text('Traffic'),
          matching: find.byType(SwitchListTile),
        ),
      );
      expect(announce.value, isFalse, reason: 'компактная прячет объявление');
      expect(usage.value, isTrue, reason: 'трафик компактная оставляет');

      // Пресет выбирается связанной группой кнопок, а не чипами: у чипа в M3
      // роль фильтра (выбранных может быть несколько), а пресет задаёт набор целиком.
      final presets = tester
          .widget<ExpressiveConnectedButtons<SubscriptionCardPreset>>(
            find.byType(ExpressiveConnectedButtons<SubscriptionCardPreset>),
          );
      expect(presets.selected, SubscriptionCardPreset.compact);
    });
  });
}

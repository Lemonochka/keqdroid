import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/app/app.dart';
import 'package:keqdroid/platform/platform_bootstrap.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/services/hotkey_service.dart';

import '../helpers/test_storage.dart';

Future<void> _pumpHome(WidgetTester tester, Widget home) async {
  PlatformBootstrap.debugIsDesktopOverride = true;
  final storage = await tester.runAsync(() => buildStorageService());
  await tester.pumpWidget(
    ProviderScope(
      overrides: [storageProvider.overrideWithValue(storage!)],
      child: KeqdroidApp(home: home),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pushPage(WidgetTester tester, Widget page) async {
  unawaited(
    rootNavigatorKey.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => page),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pressEsc(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await tester.pumpAndSettle();
}

void main() {
  tearDown(() {
    HotkeyService.resetForTesting();
    PlatformBootstrap.debugIsDesktopOverride = null;
  });

  testWidgets('на главном экране Esc ничего не закрывает', (tester) async {
    await _pumpHome(tester, const Scaffold(body: Center(child: Text('home'))));

    await _pressEsc(tester);
    await tester.tap(find.text('home'));
    await tester.pump();
    await _pressEsc(tester);

    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('одно нажатие снимает один экран и не больше', (tester) async {
    await _pumpHome(tester, const Scaffold(body: Center(child: Text('home'))));
    await _pushPage(tester, const Scaffold(body: Text('one')));
    await _pushPage(tester, const Scaffold(body: Text('two')));

    await _pressEsc(tester);
    expect(find.text('two'), findsNothing);
    expect(find.text('one'), findsOneWidget);

    await _pressEsc(tester);
    expect(find.text('one'), findsNothing);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('Esc закрывает сначала диалог, потом страницу', (tester) async {
    await _pumpHome(tester, const Scaffold(body: Center(child: Text('home'))));
    await _pushPage(tester, const Scaffold(body: Text('page')));

    unawaited(
      showDialog<void>(
        context: rootNavigatorKey.currentContext!,
        builder: (_) => const AlertDialog(content: Text('dialog')),
      ),
    );
    await tester.pumpAndSettle();

    await _pressEsc(tester);
    expect(find.text('dialog'), findsNothing);
    expect(find.text('page'), findsOneWidget);

    await _pressEsc(tester);
    expect(find.text('page'), findsNothing);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('Esc закрывает нижнюю шторку, оставляя страницу', (tester) async {
    await _pumpHome(tester, const Scaffold(body: Center(child: Text('home'))));
    await _pushPage(tester, const Scaffold(body: Text('page')));

    unawaited(
      showModalBottomSheet<void>(
        context: rootNavigatorKey.currentContext!,
        builder: (_) => const SizedBox(height: 100, child: Text('sheet')),
      ),
    );
    await tester.pumpAndSettle();

    await _pressEsc(tester);
    expect(find.text('sheet'), findsNothing);
    expect(find.text('page'), findsOneWidget);
  });

  testWidgets('Esc соблюдает PopScope вроде режима выбора серверов', (
    tester,
  ) async {
    var popCalls = 0;
    var picking = true;
    await _pumpHome(tester, const Scaffold(body: Center(child: Text('home'))));
    await _pushPage(
      tester,
      StatefulBuilder(
        builder: (context, setState) => PopScope(
          canPop: !picking,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) {
              popCalls++;
              setState(() => picking = false);
            }
          },
          child: Scaffold(body: Text(picking ? 'picking' : 'browsing')),
        ),
      ),
    );

    await _pressEsc(tester);
    expect(popCalls, 1);
    expect(find.text('browsing'), findsOneWidget);

    await _pressEsc(tester);
    expect(find.text('browsing'), findsNothing);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('запрет закрытия диалога не пропускает Esc на страницу под ним', (
    tester,
  ) async {
    await _pumpHome(tester, const Scaffold(body: Center(child: Text('home'))));
    await _pushPage(tester, const Scaffold(body: Text('page')));

    unawaited(
      showDialog<void>(
        context: rootNavigatorKey.currentContext!,
        builder: (_) => PopScope(
          canPop: false,
          child: const AlertDialog(content: Text('locked dialog')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _pressEsc(tester);
    expect(find.text('locked dialog'), findsOneWidget);
    expect(find.text('page'), findsOneWidget);
  });

  testWidgets('во время записи горячей клавиши Esc страницу не закрывает', (
    tester,
  ) async {
    await _pumpHome(tester, const Scaffold(body: Center(child: Text('home'))));
    await _pushPage(tester, const Scaffold(body: Text('page')));

    HotkeyService.captureMode = true;
    await _pressEsc(tester);
    expect(find.text('page'), findsOneWidget);
  });

  testWidgets('открытый попап закрывается Esc без возврата страницы', (
    tester,
  ) async {
    await _pumpHome(tester, const Scaffold(body: Center(child: Text('home'))));
    await _pushPage(
      tester,
      Scaffold(
        body: PopupMenuButton<String>(
          itemBuilder: (_) => const [
            PopupMenuItem<String>(value: 'a', child: Text('popup item')),
          ],
        ),
      ),
    );

    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    expect(find.text('popup item'), findsOneWidget);

    await _pressEsc(tester);
    expect(find.text('popup item'), findsNothing);
    expect(find.byType(PopupMenuButton<String>), findsOneWidget);
  });

  testWidgets('выпадающий список закрывается Esc без возврата страницы', (
    tester,
  ) async {
    await _pumpHome(tester, const Scaffold(body: Center(child: Text('home'))));
    await _pushPage(
      tester,
      Scaffold(
        body: DropdownButtonFormField<String>(
          initialValue: 'one',
          items: const [
            DropdownMenuItem(value: 'one', child: Text('one')),
            DropdownMenuItem(value: 'two', child: Text('two')),
          ],
          onChanged: (_) {},
        ),
      ),
    );

    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    expect(find.text('two'), findsOneWidget);

    await _pressEsc(tester);
    expect(find.text('two'), findsNothing);
    expect(find.byType(DropdownButtonFormField<String>), findsOneWidget);
  });

  testWidgets('Esc с модификатором не работает как назад', (tester) async {
    await _pumpHome(tester, const Scaffold(body: Center(child: Text('home'))));
    await _pushPage(tester, const Scaffold(body: Text('page')));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(find.text('page'), findsOneWidget);
  });
}

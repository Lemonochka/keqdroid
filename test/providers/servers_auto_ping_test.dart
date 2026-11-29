import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/providers/providers.dart';

import '../helpers/test_storage.dart';

class _SpyServers extends ServersNotifier {
  final calls = <String>[];
  final gates = <String, Completer<void>>{};

  @override
  Future<void> pingAll() => _record('all');

  @override
  Future<void> pingSubscription(String? subscriptionId) =>
      _record('sub:$subscriptionId');

  Future<void> _record(String call) async {
    calls.add(call);
    await gates[call]?.future;
  }
}

Future<_SpyServers> _seed({required bool autoPing}) async {
  final storage = await buildStorageService();
  await storage.saveSettings(const AppSettings().copyWith(autoPing: autoPing));
  await storage.saveServers([
    ServerItem.fromRaw(
      'vless://11111111-1111-1111-1111-111111111111@1.1.1.1:443'
      '?security=reality&type=tcp#A',
      subscriptionId: 's1',
    ),
  ]);
  final spy = _SpyServers();
  final container = ProviderContainer(
    overrides: [
      storageProvider.overrideWithValue(storage),
      serversProvider.overrideWith(() => spy),
    ],
  );
  addTearDown(container.dispose);
  container.read(serversProvider);
  return spy;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('выключенный автопинг ничего не пингует сам', () async {
    final spy = await _seed(autoPing: false);
    await spy.autoPingAll();
    await spy.autoPingSubscription('s1');
    expect(spy.calls, isEmpty);
  });

  test(
    'включённый пингует всё при открытии и подписку после обновления',
    () async {
      final spy = await _seed(autoPing: true);
      await spy.autoPingAll();
      await spy.autoPingSubscription('s1');
      expect(spy.calls, ['all', 'sub:s1']);
    },
  );

  test('возврат в приложение пингует не чаще раза в 15 минут', () async {
    final spy = await _seed(autoPing: true);
    await spy.autoPingAll();
    await spy.autoPingAll();
    expect(spy.calls, ['all']);
  });

  test('сводит автопинг после обновлений в одну очередь', () async {
    final spy = await _seed(autoPing: true);
    final startupGate = spy.gates['all'] = Completer<void>();
    final subscriptionGate = spy.gates['sub:s1'] = Completer<void>();
    final startup = spy.autoPingAll();
    await Future<void>.delayed(Duration.zero);
    final first = spy.autoPingSubscription('s1');
    final duplicate = spy.autoPingSubscription('s1');
    final second = spy.autoPingSubscription('s2');

    try {
      await Future<void>.delayed(Duration.zero);
      expect(spy.calls, ['all']);
      startupGate.complete();
      await Future<void>.delayed(Duration.zero);
      expect(spy.calls, ['all', 'sub:s1']);
    } finally {
      if (!startupGate.isCompleted) startupGate.complete();
      subscriptionGate.complete();
      await Future.wait([startup, first, duplicate, second]);
    }

    expect(spy.calls, ['all', 'sub:s1', 'sub:s2']);
  });

  test('очередь автопинга продолжает работу после ошибки', () async {
    final spy = await _seed(autoPing: true);
    final gate = spy.gates['sub:s1'] = Completer<void>();
    final first = spy.autoPingSubscription('s1');
    final second = spy.autoPingSubscription('s2');
    await Future<void>.delayed(Duration.zero);
    gate.completeError(StateError('ping failed'));
    await Future.wait([first, second]);

    expect(spy.calls, ['sub:s1', 'sub:s2']);
  });

  test('настройка переживает сохранение и по умолчанию выключена', () {
    final saved = const AppSettings().copyWith(autoPing: true).toJsonString();
    expect(AppSettings.fromJsonString(saved).autoPing, isTrue);
    expect(const AppSettings().autoPing, isFalse);
  });
}

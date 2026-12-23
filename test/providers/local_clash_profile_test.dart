import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/services/settings_backup_service.dart';
import 'package:keqdroid/services/storage_service.dart';
import 'package:keqdroid/services/subscription_service.dart';
import 'package:keqdroid/utils/clash_template.dart';

import '../helpers/test_storage.dart';

final _yaml = File(
  'test/fixtures/subscription_payloads/clash-template-groups.txt',
).readAsStringSync();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StorageService storage;
  late ProviderContainer container;

  setUp(() async {
    storage = await buildStorageService();
    container = ProviderContainer(
      overrides: [storageProvider.overrideWithValue(storage)],
    );
    addTearDown(container.dispose);
    await container.read(subscriptionsProvider.future);
  });

  SubscriptionsNotifier subs() =>
      container.read(subscriptionsProvider.notifier);

  Future<Subscription> import([String? body]) async {
    expect(await subs().importProfile(body ?? _yaml, name: 'home'), 'home');
    return container.read(subscriptionsProvider).value!.single;
  }

  test('a file with groups becomes a folder with its own template', () async {
    final sub = await import();

    expect(sub.name, 'home');
    expect(sub.isLocal, isTrue);
    expect(sub.serverCount, 3);
    final servers = await storage.getServers();
    expect(servers, hasLength(3));
    expect(servers.map((s) => s.subscriptionId).toSet(), {sub.id});
    expect(
      container.read(serversProvider).servers.map((s) => s.id),
      servers.map((s) => s.id),
    );
    final template = ClashTemplate.fromBody(storage.getClashTemplate(sub.id)!)!;
    expect(
      [for (final g in template.groups) g.name],
      ['Недоступные сайты', 'YouTube'],
    );
    for (final s in servers) {
      expect(template.nodeFor(s), isNotNull);
    }
  });

  test('metadata in comments names the folder like a subscription', () async {
    await subs().importProfile('#profile-title: Moon\n$_yaml', name: 'home');
    final sub = container.read(subscriptionsProvider).value!.single;
    expect(sub.name, 'Moon');
  });

  test('a file without groups stays with the ordinary import', () async {
    const plain = '''
proxies:
  - {name: A, type: trojan, server: a.example.com, port: 443, password: p}
''';
    expect(await subs().importProfile(plain, name: 'x'), isNull);
    expect(
      await subs().importProfile('trojan://p@a.example.com:443#A', name: 'x'),
      isNull,
    );
    expect(container.read(subscriptionsProvider).value, isEmpty);
    expect(await storage.getServers(), isEmpty);
  });

  test('the same file twice is refused and changes nothing', () async {
    final sub = await import();
    await expectLater(
      subs().importProfile(_yaml, name: 'again'),
      throwsA(isA<Exception>()),
    );
    expect(container.read(subscriptionsProvider).value!.single.id, sub.id);
    expect(await storage.getSubscriptions(), hasLength(1));
    expect(await storage.getServers(), hasLength(3));
  });

  test('the folder is never due for a network update', () async {
    final sub = await import();
    final old = sub.copyWith(
      autoUpdate: true,
      lastUpdatedAt: DateTime(2020),
    );
    await storage.upsertSubscription(old);
    final service = SubscriptionService(storage);
    expect(await service.getDueForUpdate(), isEmpty);
    expect(await service.updateAll(), isEmpty);
  });

  test('an edited server returns to what the file had', () async {
    await import();
    final notifier = container.read(serversProvider.notifier);
    final server = (await storage.getServers()).first;
    await notifier.updateConfig(server.id, 'trojan://q@b.example.com:443#Mine');
    final edited = (await storage.getServers()).firstWhere(
      (s) => s.id == server.id,
    );
    expect(edited.configOverridden, isTrue);

    await notifier.revertConfigOverride(edited);
    final back = await storage.getServers();
    expect(back, hasLength(3));
    expect(back.map((s) => s.config), contains(server.config));
  });

  test('the protocol filter works without an address', () async {
    final sub = await import(
      _yaml.replaceFirst(
        '    type: trojan',
        '    type: ss\n    cipher: aes-128-gcm',
      ),
    );
    Future<Set<String>> filtered(Set<String> excluded) async {
      final edited = sub.copyWith(excludedProtocols: excluded);
      await storage.upsertSubscription(edited);
      await subs().refresh(edited);
      return {for (final s in await storage.getServers()) s.protocol};
    }

    final full = {for (final s in await storage.getServers()) s.config};
    expect(await filtered({'clash'}), {'trojan'});
    expect(await filtered(const {}), {'clash', 'trojan'});
    expect({for (final s in await storage.getServers()) s.config}, full);
  });

  test('clearing the name keeps the previous one', () async {
    final sub = await import();
    await subs().editMeta(sub.id, resetName: true);
    expect(container.read(subscriptionsProvider).value!.single.name, 'home');
  });

  test('a backup brings the folder back with its groups', () async {
    final sub = await import();
    const sections = {BackupSection.subscriptions, BackupSection.servers};
    final backup = await SettingsBackupService.buildBackup(
      storage,
      sections: sections,
    );
    final other = await buildStorageService();
    await SettingsBackupService.applyBackup(
      other,
      backup: backup,
      sections: sections,
    );
    expect((await other.getSubscriptions()).single.isLocal, isTrue);
    expect(await other.getServers(), hasLength(3));
    expect(other.getClashTemplate(sub.id), storage.getClashTemplate(sub.id));
  });

  test('a router gets the servers without the folder', () async {
    await import();
    final backup = await SettingsBackupService.buildBackup(
      storage,
      sections: {BackupSection.subscriptions, BackupSection.servers},
    );
    final data =
        (jsonDecode(SettingsBackupService.routerPayload(backup)) as Map)['data']
            as Map;
    expect(data['subscriptions'], isEmpty);
    final items = (data['servers'] as Map)['items'] as List;
    expect(items, hasLength(3));
    for (final item in items.cast<Map<String, dynamic>>()) {
      expect(item.containsKey('subscriptionId'), isFalse);
      expect(item['type'], ServerItemType.manual.name);
    }
  });
}

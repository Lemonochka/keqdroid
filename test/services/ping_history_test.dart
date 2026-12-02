import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/ping_sample.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/services/network_tag_service.dart';
import 'package:keqdroid/services/settings_backup_service.dart';

import '../helpers/test_storage.dart';

// История замеров копится там же, куда пишется каждый пинг: по кнопке, от
// судьи автовыбора и плановой проверки.
void main() {
  ServerItem server(String id) => ServerItem(
    id: id,
    config: 'vless://uuid@$id.example.com:443?type=tcp&security=none#$id',
    type: ServerItemType.manual,
    addedAt: DateTime(2026),
  );

  test('каждый замер ложится в историю, провал — тоже', () async {
    final storage = await buildStorageService();
    await storage.saveServers([server('a')]);

    await storage.applyPingUpdates({
      'a': (pingMs: 80, lastPingType: 'url'),
    }, DateTime(2026, 10, 6, 12));
    final out = await storage.applyPingUpdates({
      'a': (pingMs: null, lastPingType: 'url'),
    }, DateTime(2026, 10, 6, 12, 5));

    final samples = out.single.pingSamples;
    expect(samples.map((s) => s.ms), [80, null]);
    expect(samples.every((s) => s.type == 'url'), isTrue);
  });

  test('помнит только последние пять', () async {
    final storage = await buildStorageService();
    await storage.saveServers([server('a')]);

    var out = <ServerItem>[];
    for (var i = 0; i < 7; i++) {
      out = await storage.applyPingUpdates({
        'a': (pingMs: 100 + i, lastPingType: 'url'),
      }, DateTime(2026, 10, 6, 12, i));
    }

    expect(out.single.pingSamples.map((s) => s.ms), [102, 103, 104, 105, 106]);
  });

  test('тест скорости в историю задержек не пишется', () async {
    final storage = await buildStorageService();
    await storage.saveServers([server('a')]);

    final out = await storage.applyPingUpdates({
      'a': (pingMs: 90000, lastPingType: 'speed'),
    }, DateTime(2026, 10, 6, 12));

    expect(out.single.pingSamples, isEmpty);
  });

  test('история переживает запись и чтение', () async {
    final storage = await buildStorageService();
    await storage.saveServers([server('a')]);
    await storage.applyPingUpdates({
      'a': (pingMs: 42, lastPingType: 'tcp'),
    }, DateTime(2026, 10, 6, 12));

    final read = (await storage.getServers()).single.pingSamples.single;
    expect(read.ms, 42);
    expect(read.type, 'tcp');
    expect(read.at, DateTime(2026, 10, 6, 12));
  });

  test(
    'целый день под БС не вытесняет утреннюю историю домашнего Wi-Fi',
    () async {
      final storage = await buildStorageService();
      await storage.saveServers([server('de')]);

      for (var i = 0; i < 5; i++) {
        await storage.applyPingUpdates(
          {'de': (pingMs: 60 + i, lastPingType: 'url')},
          DateTime(2026, 10, 6, 9, i),
          network: 'wifi:home',
        );
      }
      var out = <ServerItem>[];
      for (var i = 0; i < 8; i++) {
        out = await storage.applyPingUpdates(
          {'de': (pingMs: null, lastPingType: 'url')},
          DateTime(2026, 10, 6, 14, i),
          network: 'cell',
        );
      }

      final saved = (await storage.getServers()).single.pingSamples;
      expect(out.single.pingSamples.length, saved.length);
      final homeMs = [
        for (final s in saved)
          if (s.network == 'wifi:home') s.ms,
      ];
      final cellMs = [
        for (final s in saved)
          if (s.network == 'cell') s.ms,
      ];
      expect(homeMs, [60, 61, 62, 63, 64]);
      expect(cellMs, [null, null, null, null, null]);
    },
  );

  test(
    'старый формат из 3 элементов читается, а бэкап счищает локальную метку сети',
    () async {
      final legacy = PingSample.fromJson([1700000000, 85, 'url']);
      expect(legacy, isNotNull);
      expect(legacy!.ms, 85);
      expect(legacy.network, isNull);
      expect(legacy.toJson(), [1700000000, 85, 'url']);

      final tagged = PingSample.fromJson([1700000000, 85, 'url', 'wifi:home']);
      expect(tagged, isNotNull);
      expect(tagged!.network, 'wifi:home');
      expect(tagged.toJson(), [1700000000, 85, 'url', 'wifi:home']);

      expect(PingSample.fromJson([-10, 85, 'url']), isNull);
      expect(PingSample.fromJson([9999999999999, 85, 'url']), isNull);

      final storage = await buildStorageService();
      await storage.saveServers([server('a')]);
      for (var i = 0; i < 4; i++) {
        await storage.applyPingUpdates(
          {'a': (pingMs: 50 + i, lastPingType: 'url')},
          DateTime(2026, 10, 6, 11, i),
          network: 'wifi:secretrouter',
        );
        await storage.applyPingUpdates(
          {'a': (pingMs: 120 + i, lastPingType: 'url')},
          DateTime(2026, 10, 6, 12, i),
          network: 'cell',
        );
      }

      final backup = await SettingsBackupService.buildBackup(
        storage,
        sections: {BackupSection.servers},
      );
      final items = (backup.data['servers'] as Map)['items'] as List;
      final rawSamples = (items.single as Map)['pingSamples'] as List;
      expect(rawSamples.length, PingSample.keep);
      expect(rawSamples.every((e) => (e as List).length == 3), isTrue);
    },
  );

  test('разбор маршрутов Linux и интерфейсов различает две сети Wi-Fi и сотовую', () {
    const homeRoute =
        'Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\tMTU\tWindow\tIRTT\n'
        'tun-keqdis\t00000000\t00000000\t0001\t0\t0\t50\t00000000\t1500\t0\t0\n'
        'Meta\t00000000\t00000000\t0001\t0\t0\t10\t00000000\t1500\t0\t0\n'
        'wlan0\t00000000\t0101A8C0\t0003\t0\t0\t600\t00000000\t1500\t0\t0\n'
        'wlan0\t0001A8C0\t00000000\t0001\t0\t0\t600\t00FFFFFF\t1500\t0\t0\n';
    const homeRouteDupAndLinkLocal =
        'Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\tMTU\tWindow\tIRTT\n'
        'wlan0\t00000000\t0101A8C0\t0003\t0\t0\t600\t00000000\t1500\t0\t0\n'
        'wlan0\t0001A8C0\t00000000\t0001\t0\t0\t600\t00FFFFFF\t1500\t0\t0\n'
        'wlan0\t0001A8C0\t00000000\t0001\t0\t0\t100\t00FFFFFF\t1500\t0\t0\n'
        'wlan0\t0000FEA9\t00000000\t0001\t0\t0\t1000\t0000FFFF\t1500\t0\t0\n';

    const hotspotRoute =
        'Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\tMTU\tWindow\tIRTT\n'
        'wlan0\t00000000\t012BA8C0\t0003\t0\t0\t600\t00000000\t1500\t0\t0\n'
        'wlan0\t002BA8C0\t00000000\t0001\t0\t0\t600\t00FFFFFF\t1500\t0\t0\n';

    const cellRoute =
        'Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\tMTU\tWindow\tIRTT\n'
        'wwan0\t00000000\t00000000\t0001\t0\t0\t700\t00000000\t1500\t0\t0\n';

    final homeTag = NetworkTagService.parseLinuxProcNet(homeRoute);
    final homeTagDup = NetworkTagService.parseLinuxProcNet(
      homeRouteDupAndLinkLocal,
    );
    final hotspotTag = NetworkTagService.parseLinuxProcNet(hotspotRoute);
    final cellTag = NetworkTagService.parseLinuxProcNet(cellRoute);

    expect(homeTag, startsWith('wifi:'));
    expect(homeTag, equals(homeTagDup));
    expect(hotspotTag, startsWith('wifi:'));
    expect(homeTag, isNot(equals(hotspotTag)));
    expect(cellTag, 'cell');

    final macHome = NetworkTagService.tagFromInterfaces([
      (name: 'utun4', ipv4: ['198.18.0.1']),
      (name: 'en0', ipv4: ['192.168.1.42']),
    ]);
    final macSameSubnetNewHost = NetworkTagService.tagFromInterfaces([
      (name: 'en0', ipv4: ['192.168.1.99']),
    ]);
    final macHotspot = NetworkTagService.tagFromInterfaces([
      (name: 'en0', ipv4: ['172.20.10.2']),
    ]);
    expect(macHome, equals(macSameSubnetNewHost));
    expect(macHome, isNot(equals(macHotspot)));
  });
}

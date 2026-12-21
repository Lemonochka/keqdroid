import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/providers/providers.dart';
import 'package:keqdroid/services/settings_backup_service.dart';
import 'package:keqdroid/services/storage_service.dart';
import 'package:keqdroid/utils/split_tunnel_routing.dart';
import 'package:mocktail/mocktail.dart';

class _Storage extends Mock implements StorageService {}

void main() {
  late _Storage storage;
  late List<String> included;
  late List<String> excluded;

  setUp(() {
    storage = _Storage();
    included = ['firefox'];
    excluded = ['steam'];
    when(storage.getIncludePackages).thenAnswer((_) => included);
    when(storage.getExcludePackages).thenAnswer((_) => excluded);
    when(() => storage.setIncludePackages(any())).thenAnswer((call) async {
      included = call.positionalArguments.single as List<String>;
    });
    when(() => storage.setExcludePackages(any())).thenAnswer((call) async {
      excluded = call.positionalArguments.single as List<String>;
    });
  });

  ProviderContainer open() {
    final container = ProviderContainer(
      overrides: [storageProvider.overrideWithValue(storage)],
    );
    addTearDown(container.dispose);
    return container;
  }

  test(
    'старые исключения не активируются при очистке выбранных и перезапуске',
    () async {
      final app = open();
      final split = app.read(splitTunnelingProvider);
      expect(split.includePackages, {'firefox'});
      expect(split.excludePackages, isEmpty);
      await app.read(splitTunnelingProvider.notifier).clearIncludes();
      final restored = open().read(splitTunnelingProvider);
      expect(restored.includePackages, isEmpty);
      expect(restored.excludePackages, isEmpty);
    },
  );

  test('на Windows выбранный путь не объединяется с исключённым процессом', () {
    expect(
      processNamesForSplit(
        includePackages: {r'C:\Apps\Firefox.exe'},
        excludePackages: {'steam'},
        windows: true,
      ),
      [r'C:\Apps\Firefox.exe'],
    );
  });

  test('копия старых настроек содержит только активный список', () async {
    final backup = await SettingsBackupService.buildBackup(
      storage,
      sections: {BackupSection.splitTunneling},
    );
    expect(backup.data['splitTunneling'], {
      'includePackages': ['firefox'],
      'excludePackages': <String>[],
    });
    expect(excluded, ['steam']);
  });

  test('очистка пустого выбора сохраняет активные исключения', () async {
    included = [];
    final app = open();
    await app.read(splitTunnelingProvider.notifier).clearIncludes();
    expect(app.read(splitTunnelingProvider).excludePackages, {'steam'});
    expect(excluded, ['steam']);
  });

  for (final (include, exclude) in [
    (true, true),
    (false, true),
    (true, false),
    (false, false),
  ]) {
    test(
      'импорт списков приложений include=$include exclude=$exclude',
      () async {
        await SettingsBackupService.applyBackup(
          storage,
          backup: KeqdroidBackup(
            version: 1,
            exportedAt: DateTime.utc(2026),
            data: {
              'splitTunneling': {
                if (include) 'includePackages': ['browser'],
                if (exclude) 'excludePackages': ['player'],
              },
            },
          ),
          sections: {BackupSection.splitTunneling},
        );
        expect(included, include ? ['browser'] : isEmpty);
        expect(excluded, exclude && !include ? ['player'] : isEmpty);
      },
    );
  }
}

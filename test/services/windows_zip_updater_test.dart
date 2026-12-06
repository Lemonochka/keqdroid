import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/services/windows_zip_updater.dart';
import 'package:path/path.dart' as p;

import '../helpers/zip_fixture.dart';

void main() {
  group('WindowsZipUpdater.findPayloadRoot', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('keqdroid_zip_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('finds exe at archive root', () async {
      await File(p.join(tempDir.path, WindowsZipUpdater.exeName)).create();

      expect(WindowsZipUpdater.findPayloadRoot(tempDir), tempDir.path);
    });

    test('finds exe inside a single nested folder', () async {
      final nested = Directory(p.join(tempDir.path, 'keqdroid'));
      await nested.create();
      await File(p.join(nested.path, WindowsZipUpdater.exeName)).create();

      expect(WindowsZipUpdater.findPayloadRoot(tempDir), nested.path);
    });

    test('returns null when exe is missing', () async {
      await Directory(p.join(tempDir.path, 'data')).create();

      expect(WindowsZipUpdater.findPayloadRoot(tempDir), isNull);
    });
  });

  group(
    'WindowsZipUpdater.applyPortableZipUpdate',
    skip: !Platform.isWindows,
    () {
      late Directory tempDir;
      final realExtract = WindowsZipUpdater.extractZip;
      final realLaunch = WindowsZipUpdater.launchUpdater;
      final realClearCores = WindowsZipUpdater.clearCoreProcesses;
      final realExit = WindowsZipUpdater.exitAppProcess;

      setUp(() async {
        tempDir = await Directory.systemTemp.createTemp('keqdroid_zip_apply_');
      });

      tearDown(() async {
        WindowsZipUpdater.extractZip = realExtract;
        WindowsZipUpdater.launchUpdater = realLaunch;
        WindowsZipUpdater.clearCoreProcesses = realClearCores;
        WindowsZipUpdater.exitAppProcess = realExit;
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      test('отключает VPN и гасит ядра до запуска apply_update.ps1', () async {
        final zip = File(p.join(tempDir.path, 'update.zip'));
        await zip.writeAsBytes(const [1, 2, 3]);
        final calls = <String>[];
        var scriptReadyAtLaunch = false;

        WindowsZipUpdater.extractZip = (_, destination) async {
          calls.add('extractZip');
          await File(
            p.join(destination, WindowsZipUpdater.exeName),
          ).writeAsString('bin');
        };
        WindowsZipUpdater.clearCoreProcesses = () async {
          calls.add('clearCoreProcesses');
        };
        WindowsZipUpdater.launchUpdater = (args) async {
          calls.add('launchUpdater');
          final scriptPath = args[args.indexOf('-File') + 1];
          scriptReadyAtLaunch = File(scriptPath).existsSync();
        };
        WindowsZipUpdater.exitAppProcess = () async {
          calls.add('exitAppProcess');
        };

        final applied = await WindowsZipUpdater.applyPortableZipUpdate(
          zipPath: zip.path,
          beforeRestart: () async => calls.add('beforeRestart'),
        );

        expect(applied, isTrue);
        expect(scriptReadyAtLaunch, isTrue);
        expect(calls, [
          'extractZip',
          'beforeRestart',
          'clearCoreProcesses',
          'launchUpdater',
          'exitAppProcess',
        ]);
      });

      test(
        'ошибка в beforeRestart не запускает внешний скрипт и убирает временную папку',
        () async {
          final zip = File(p.join(tempDir.path, 'update.zip'));
          await zip.writeAsBytes(const [1, 2, 3]);
          var launched = false;

          WindowsZipUpdater.extractZip = (_, destination) async {
            await File(
              p.join(destination, WindowsZipUpdater.exeName),
            ).writeAsString('bin');
          };
          WindowsZipUpdater.clearCoreProcesses = () async {};
          WindowsZipUpdater.launchUpdater = (_) async => launched = true;
          WindowsZipUpdater.exitAppProcess = () async {};

          await expectLater(
            WindowsZipUpdater.applyPortableZipUpdate(
              zipPath: zip.path,
              beforeRestart: () async => throw StateError('disconnect failed'),
            ),
            throwsA(isA<StateError>()),
          );

          expect(launched, isFalse);
          expect(tempDir.listSync().whereType<Directory>(), isEmpty);
        },
      );

      test('распаковывает ZIP без индикатора прогресса даже при апострофе в пути', () async {
        final sub = await Directory(
          p.join(tempDir.path, "user's dir"),
        ).create();
        final zip = File(p.join(sub.path, "it's_update.zip"));
        await zip.writeAsBytes(
          buildZip([
            FixtureEntry(
              WindowsZipUpdater.exeName,
              Uint8List.fromList(const [0x4D, 0x5A]),
            ),
          ]),
        );
        final out = await Directory(p.join(sub.path, 'out')).create();

        await realExtract(zip.path, out.path);

        expect(
          await File(p.join(out.path, WindowsZipUpdater.exeName)).readAsBytes(),
          const [0x4D, 0x5A],
        );
      });
    },
  );
}

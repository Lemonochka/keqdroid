import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/services/windows_setup_updater.dart';
import 'package:path/path.dart' as p;

void main() {
  test('PowerShell script contains only ASCII characters', () {
    for (final unit in WindowsSetupUpdater.script.codeUnits) {
      expect(
        unit <= 0x7F,
        isTrue,
        reason: 'Non-ASCII code unit 0x${unit.toRadixString(16)} in .ps1',
      );
    }
  });

  test(
    'runSilentSetup invokes powershell.exe directly after beforeRestart and clearCoreProcesses and preserves cmd metacharacters',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('keq_setup_unit_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final trickyDir = Directory(p.join(tempDir.path, 'R&D(1)^user%TEMP%'));
      await trickyDir.create(recursive: true);
      final setupPath = p.join(trickyDir.path, 'keqdroid-setup.exe');
      await File(setupPath).writeAsString('stub');

      final prevIsWin = WindowsSetupUpdater.debugIsWindowsOverride;
      final prevLaunch = WindowsSetupUpdater.launchUpdater;
      final prevClear = WindowsSetupUpdater.clearCoreProcesses;
      final prevExit = WindowsSetupUpdater.exitAppProcess;
      addTearDown(() {
        WindowsSetupUpdater.debugIsWindowsOverride = prevIsWin;
        WindowsSetupUpdater.launchUpdater = prevLaunch;
        WindowsSetupUpdater.clearCoreProcesses = prevClear;
        WindowsSetupUpdater.exitAppProcess = prevExit;
      });

      final events = <String>[];
      List<String>? capturedArgs;

      WindowsSetupUpdater.debugIsWindowsOverride = true;
      WindowsSetupUpdater.clearCoreProcesses = () async {
        events.add('clearCoreProcesses');
      };
      WindowsSetupUpdater.launchUpdater = (args) async {
        events.add('launchUpdater');
        capturedArgs = args;
      };
      WindowsSetupUpdater.exitAppProcess = () async {
        events.add('exitAppProcess');
      };

      final ok = await WindowsSetupUpdater.runSilentSetup(
        setupPath: setupPath,
        beforeRestart: () async {
          events.add('beforeRestart');
        },
      );

      expect(ok, isTrue);
      expect(events, [
        'beforeRestart',
        'clearCoreProcesses',
        'launchUpdater',
        'exitAppProcess',
      ]);
      expect(capturedArgs, isNotNull);
      expect(capturedArgs, isNot(contains('cmd.exe')));
      expect(capturedArgs, isNot(contains('/c')));
      expect(
        capturedArgs!.sublist(0, 6),
        [
          '-NoProfile',
          '-ExecutionPolicy',
          'Bypass',
          '-WindowStyle',
          'Hidden',
          '-File',
        ],
      );
      final scriptPath = capturedArgs![6];
      final scriptBytes = await File(scriptPath).readAsBytes();
      expect(scriptBytes.take(3).toList(), [0xEF, 0xBB, 0xBF]);

      final setupIdx = capturedArgs!.indexOf('-Setup');
      expect(setupIdx, greaterThan(0));
      expect(capturedArgs![setupIdx + 1], setupPath);
    },
  );

  test(
    'direct powershell.exe ProcessStartMode.normal receives paths with &, ^, () without spaces intact',
    () async {
      if (!Platform.isWindows) return;

      final base = await Directory.systemTemp.createTemp('keq_ps_');
      addTearDown(() async {
        if (await base.exists()) {
          await base.delete(recursive: true);
        }
      });

      final specialDir = Directory(p.join(base.path, 'A&B(1)^C'));
      await specialDir.create(recursive: true);
      final echoScript = File(p.join(specialDir.path, 'probe.ps1'));
      final outFile = File(p.join(specialDir.path, 'out.json'));
      final expectedSetup = p.join(specialDir.path, 'keqdroid-setup.exe');
      final expectedExe = p.join(specialDir.path, 'keqdroid.exe');

      await echoScript.writeAsString(
        '\u{FEFF}'
        r'''
param(
  [Parameter(Mandatory = $true)][string]$Setup,
  [Parameter(Mandatory = $true)][string]$ExePath,
  [Parameter(Mandatory = $true)][string]$OutFile
)
@{ setup = $Setup; exe = $ExePath } | ConvertTo-Json -Compress | Set-Content -LiteralPath $OutFile -Encoding utf8
''',
        flush: true,
      );

      final proc = await Process.start(
        'powershell.exe',
        [
          '-NoProfile',
          '-ExecutionPolicy',
          'Bypass',
          '-WindowStyle',
          'Hidden',
          '-File',
          echoScript.path,
          '-Setup',
          expectedSetup,
          '-ExePath',
          expectedExe,
          '-OutFile',
          outFile.path,
        ],
        mode: ProcessStartMode.normal,
      );
      await proc.stdout.drain<void>();
      await proc.stderr.drain<void>();
      expect(await proc.exitCode, 0);

      final raw = (await outFile.readAsString()).replaceFirst('\u{FEFF}', '');
      final decoded = jsonDecode(raw.trim()) as Map<String, dynamic>;
      expect(decoded['setup'], expectedSetup);
      expect(decoded['exe'], expectedExe);
    },
  );
}

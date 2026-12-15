import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/tunnel/geodata_ipc_helper.dart';
import 'package:path/path.dart' as p;

String _resolveDartExecutable() {
  final exeDir = p.dirname(Platform.resolvedExecutable);
  final cacheDir = p.normalize(p.join(exeDir, '..', '..', '..'));
  final bundled = p.join(
    cacheDir,
    'dart-sdk',
    'bin',
    Platform.isWindows ? 'dart.exe' : 'dart',
  );
  if (File(bundled).existsSync()) return bundled;
  return Platform.isWindows ? 'dart.exe' : 'dart';
}

const _windowsStubSource = r'''
import 'dart:io';

Future<void> main() async {
  final name = Platform.resolvedExecutable
      .split(RegExp(r'[\\/]'))
      .last
      .toLowerCase();
  if (name.startsWith('pending')) {
    File('started').writeAsStringSync('$pid\n');
    await stdin.drain<void>().catchError((Object _) {});
    stdout.writeln('KEQ_GEO_PORT=1111');
    await stdout.flush();
    return;
  }
  stdout.writeln('KEQ_GEO_PORT=3456');
  await stdout.flush();
  await stdin.drain<void>().catchError((Object _) {});
}
''';

void main() {
  const config = '{"keqdroid-geodata":"fixture"}';
  Directory? buildDir;
  String? windowsStubBin;
  late Directory dir;
  late GeodataIpcHelper helper;

  setUpAll(() async {
    if (!Platform.isWindows) return;
    final tmp = await Directory.systemTemp.createTemp('keq-ipc-stub-');
    buildDir = tmp;
    final src = File(p.join(tmp.path, 'stub.dart'));
    final out = p.join(tmp.path, 'stub.exe');
    await src.writeAsString(_windowsStubSource);
    final result = await Process.run(_resolveDartExecutable(), [
      'compile',
      'exe',
      src.path,
      '-o',
      out,
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    windowsStubBin = out;
  });

  tearDownAll(() async {
    final tmp = buildDir;
    if (tmp == null) return;
    for (var i = 0; i < 10; i++) {
      try {
        if (tmp.existsSync()) await tmp.delete(recursive: true);
        break;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('keq-ipc-');
    helper = GeodataIpcHelper();
  });

  tearDown(() async {
    await helper.stop();
    for (var i = 0; i < 10; i++) {
      try {
        if (dir.existsSync()) await dir.delete(recursive: true);
        break;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  Future<String> makeHelper(String name, String posixScript) async {
    if (Platform.isWindows) {
      final dst = p.join(dir.path, '$name.exe');
      await File(windowsStubBin!).copy(dst);
      return dst;
    }
    final bin = File(p.join(dir.path, name));
    await bin.writeAsString('#!/bin/sh\n$posixScript\n');
    final result = await Process.run('chmod', ['+x', bin.path]);
    expect(result.exitCode, 0);
    return bin.path;
  }

  Future<String> start(String bin) => helper.startAndAttach(
    xrayBin: bin,
    mihomoConfig: config,
    tempDir: dir.path,
  );

  Future<void> waitUntil(bool Function() ready) async {
    final clock = Stopwatch()..start();
    while (!ready() && clock.elapsed < const Duration(seconds: 3)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ready(), isTrue);
  }

  test(
    'unexpected exit invalidates the loopback endpoint for reload',
    () async {
      final bin = await makeHelper(
        'ready',
        'echo KEQ_GEO_PORT=3456; read line',
      );
      final attached = await start(bin);
      expect(attached, contains('127.0.0.1:3456:'));
      expect(helper.attachToReloadConfig(config), attached);
      expect(
        Process.killPid(
          helper.pid!,
          Platform.isWindows ? ProcessSignal.sigterm : ProcessSignal.sigkill,
        ),
        isTrue,
      );
      await waitUntil(() => !helper.isRunning);
      expect(helper.pid, isNull);
      expect(helper.attachToReloadConfig(config), config);
    },
  );

  test('stop during port discovery cannot erase a newer endpoint', () async {
    final pending = await makeHelper(
      'pending',
      r'echo $$ > started; read line; echo KEQ_GEO_PORT=1111',
    );
    final ready = await makeHelper(
      'ready',
      'echo KEQ_GEO_PORT=3456; read line',
    );
    final old = start(pending);
    final marker = File(p.join(dir.path, 'started'));
    await waitUntil(() => marker.existsSync() && marker.lengthSync() > 0);
    await helper.stop();
    final attached = await start(ready);
    expect(attached, contains('127.0.0.1:3456:'));
    expect(
      await old.timeout(
        const Duration(seconds: 3),
        onTimeout: () {
          Process.killPid(
            int.parse(marker.readAsStringSync().trim()),
            Platform.isWindows ? ProcessSignal.sigterm : ProcessSignal.sigkill,
          );
          throw StateError('pending helper survived stop');
        },
      ),
      config,
    );
    expect(helper.attachToReloadConfig(config), attached);
  });
}

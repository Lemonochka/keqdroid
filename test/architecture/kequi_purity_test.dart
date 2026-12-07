import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('kequi package stays isolated from keqdroid and domain packages', () {
    final kequiDir = Directory('packages/kequi');
    expect(kequiDir.existsSync(), isTrue);

    final pubspec = File('packages/kequi/pubspec.yaml').readAsStringSync();
    final forbiddenPubDeps = <String>[
      'flutter_riverpod',
      'riverpod',
      'http:',
      'shared_preferences',
      'sqlite3',
      'ffi:',
      'keqdroid',
    ];
    for (final dep in forbiddenPubDeps) {
      expect(pubspec, isNot(contains(dep)));
    }

    const expectedShaders = [
      'packages/kequi/shaders/edge_fade.frag',
      'packages/kequi/shaders/liquid_bar.frag',
      'packages/kequi/shaders/liquid_bud.frag',
      'packages/kequi/shaders/liquid_drop.frag',
      'packages/kequi/shaders/reflection.frag',
      'packages/kequi/shaders/smooth_fade.frag',
    ];
    for (final shader in expectedShaders) {
      expect(File(shader).existsSync(), isTrue, reason: 'Missing $shader');
    }

    final forbiddenImportPatterns = [
      RegExp(r'''^\s*(?:import|export)\s+['"][^'"]*package:keqdroid/'''),
      RegExp(r'''^\s*(?:import|export)\s+['"][^'"]*riverpod'''),
      RegExp(r'''^\s*(?:import|export)\s+['"]\.\./\.\.'''),
    ];
    final forbiddenSymbols = [
      'PlatformBootstrap',
      'AppLogger',
      'AppLocalizations',
    ];

    final dartFiles = Directory('packages/kequi/lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'));
    expect(dartFiles, isNotEmpty);

    for (final file in dartFiles) {
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        for (final pat in forbiddenImportPatterns) {
          expect(
            pat.hasMatch(line),
            isFalse,
            reason: '${file.path}:${i + 1} has forbidden directive: $line',
          );
        }
        for (final sym in forbiddenSymbols) {
          expect(
            line.contains(sym),
            isFalse,
            reason: '${file.path}:${i + 1} references forbidden $sym',
          );
        }
      }
    }
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// точная копия @mdit-vue/shared slugify из VitePress 1.6.4 (NFKD снимает краткость с й и точки с ё, а елочки не трогает)
final _rControl = RegExp(r'[\u0000-\u001f]');
final _rSpecial = RegExp("[\\s~`!@#\\\$%^&*()\\-_+=\\[\\]{}|\\\\;:\"'“”‘’<>,.?/]+");

String _vitepressSlugify(String rawHeading) {
  var text = rawHeading
      .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]*\)'), (m) => m.group(1)!)
      .replaceAll('`', '')
      .replaceAll('**', '')
      .replaceAll('*', '');
  text = text
      .replaceAll('й', 'и')
      .replaceAll('Й', 'И')
      .replaceAll('ё', 'е')
      .replaceAll('Ё', 'Е');
  return text
      .replaceAll(_rControl, '')
      .replaceAll(_rSpecial, '-')
      .replaceAll(RegExp(r'-{2,}'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '')
      .replaceFirstMapped(RegExp(r'^(\d)'), (m) => '_${m.group(1)}')
      .toLowerCase();
}

Set<String> _extractHeadingSlugs(String markdown) {
  final slugs = <String>{};
  final counts = <String, int>{};
  var inFence = false;
  for (final rawLine in const LineSplitter().convert(markdown)) {
    final trimmed = rawLine.trimLeft();
    if (trimmed.startsWith('```') || trimmed.startsWith('~~~')) {
      inFence = !inFence;
      continue;
    }
    if (inFence) continue;
    final match = RegExp(r'^(#{1,6})\s+(.+?)\s*$').firstMatch(rawLine);
    if (match == null) continue;
    final base = _vitepressSlugify(match.group(2)!);
    if (base.isEmpty) continue;
    final seen = counts[base] ?? 0;
    counts[base] = seen + 1;
    slugs.add(seen == 0 ? base : '$base-$seen');
  }
  return slugs;
}

List<String> _stripCodeFencesAndInlineCode(String markdown) {
  final out = <String>[];
  var inFence = false;
  for (final line in const LineSplitter().convert(markdown)) {
    final trimmed = line.trimLeft();
    if (trimmed.startsWith('```') || trimmed.startsWith('~~~')) {
      inFence = !inFence;
      continue;
    }
    if (inFence) continue;
    out.add(line.replaceAll(RegExp(r'`[^`]*`'), ''));
  }
  return out;
}

Map<String, String> _collectWikiRoutes(Directory wikiDir) {
  final routes = <String, String>{};
  for (final entity in wikiDir.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.md')) continue;
    final rel = entity.path
        .substring(wikiDir.path.length + 1)
        .replaceAll('\\', '/');
    if (rel.startsWith('node_modules/') || rel.startsWith('.vitepress/')) {
      continue;
    }
    var route = '/${rel.substring(0, rel.length - 3)}';
    if (route.endsWith('/index')) {
      route = route.substring(0, route.length - 'index'.length);
    }
    routes[route] = entity.readAsStringSync();
  }
  return routes;
}

Set<String> _arbValues(File file) {
  final decoded = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  return {
    for (final entry in decoded.entries)
      if (!entry.key.startsWith('@') && entry.value is String)
        (entry.value as String).trim(),
  };
}

void main() {
  final wikiDir = Directory('wiki');
  final routes = _collectWikiRoutes(wikiDir);
  final slugsByRoute = {
    for (final entry in routes.entries)
      entry.key: _extractHeadingSlugs(entry.value),
  };

  test('русские и английские страницы wiki полностью парные', () {
    final ruPaths = <String>{};
    final enPaths = <String>{};
    for (final route in routes.keys) {
      if (route == '/en/' || route.startsWith('/en/')) {
        final tail = route == '/en/' ? '/' : route.substring('/en'.length);
        enPaths.add(tail);
      } else {
        ruPaths.add(route);
      }
    }
    expect(enPaths, equals(ruPaths));
  });

  test('все внутренние ссылки и якоря в wiki указывают на живые разделы', () {
    final linkRe = RegExp(r'\[[^\]]+\]\((/[^)\s]*|#[^)\s]+)\)');
    final broken = <String>[];

    for (final entry in routes.entries) {
      final sourceRoute = entry.key;
      for (final line in _stripCodeFencesAndInlineCode(entry.value)) {
        for (final match in linkRe.allMatches(line)) {
          final target = match.group(1)!;
          final parsedTarget = Uri.parse(target);
          late final String targetRoute;
          if (target.startsWith('#')) {
            targetRoute = sourceRoute;
          } else {
            var rawPath = parsedTarget.path;
            if (rawPath.length > 1 &&
                rawPath.endsWith('/') &&
                rawPath != '/en/') {
              rawPath = rawPath.substring(0, rawPath.length - 1);
            }
            targetRoute = rawPath;
          }
          final fragment = parsedTarget.hasFragment
              ? Uri.decodeComponent(parsedTarget.fragment)
              : null;

          final targetSlugs = slugsByRoute[targetRoute];
          if (targetSlugs == null) {
            broken.add('$sourceRoute -> $target (страница не найдена)');
          } else if (fragment != null &&
              fragment.isNotEmpty &&
              !targetSlugs.contains(fragment)) {
            broken.add(
              '$sourceRoute -> $target (нет якоря #$fragment, есть: ${targetSlugs.join(', ')})',
            );
          }
        }
      }
    }
    expect(broken, isEmpty, reason: broken.join('\n'));
  });

  test('в прозе wiki и docs/BUILD.ru.md нет длинных тире', () {
    final files = <File>[
      File('docs/BUILD.ru.md'),
      for (final entity in wikiDir.listSync(recursive: true))
        if (entity is File &&
            !entity.path.contains('node_modules') &&
            !entity.path.contains('.vitepress${Platform.pathSeparator}dist') &&
            !entity.path.contains('.vitepress${Platform.pathSeparator}cache') &&
            (entity.path.endsWith('.md') || entity.path.endsWith('.vue')))
          entity,
    ];
    final offenders = <String>[];
    for (final file in files) {
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].contains('—')) {
          offenders.add('${file.path}:${i + 1}: ${lines[i].trim()}');
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('версии mihomo и Go в wiki/cores.md совпадают со скриптом сборки', () {
    final ps1 = File('tool/build_mihomo.ps1').readAsStringSync();
    final versionMatch = RegExp(
      r'\$Version\s*=\s*"v([0-9]+\.[0-9]+\.[0-9]+)"',
    ).firstMatch(ps1);
    final goMatch = RegExp(
      r'\$env:GOTOOLCHAIN\s*=\s*"go([0-9]+\.[0-9]+\.[0-9]+)"',
    ).firstMatch(ps1);
    expect(versionMatch, isNotNull);
    expect(goMatch, isNotNull);
    final mihomoVersion = versionMatch!.group(1)!;
    final mihomoGo = goMatch!.group(1)!;

    final ruCores = File('wiki/cores.md').readAsStringSync();
    final enCores = File('wiki/en/cores.md').readAsStringSync();
    expect(ruCores, contains('[mihomo](https://wiki.metacubex.one/) $mihomoVersion'));
    expect(enCores, contains('[mihomo](https://wiki.metacubex.one/) $mihomoVersion'));
    expect(ruCores, contains('Go $mihomoGo'));
    expect(enCores, contains('Go $mihomoGo'));

    final ciYml = File('.github/workflows/ci.yml').readAsStringSync();
    final flutterMatch = RegExp(
      r"FLUTTER_VERSION:\s*'([0-9]+\.[0-9]+\.[0-9]+)'",
    ).firstMatch(ciYml);
    expect(flutterMatch, isNotNull);
    final flutterVersion = flutterMatch!.group(1)!;
    final buildEn = File('docs/BUILD.md').readAsStringSync();
    final buildRu = File('docs/BUILD.ru.md').readAsStringSync();
    expect(buildEn, contains('Flutter $flutterVersion'));
    expect(buildRu, contains('Flutter $flutterVersion'));
    expect(buildEn, contains('full Xcode'));
    expect(buildRu, contains('полный Xcode'));
    expect(buildEn, contains('-SkipMacos'));
    expect(buildRu, contains('-SkipMacos'));
  });

  test('цепочки меню со стрелкой в wiki используют реальные строки из arb', () {
    final ruStrings = _arbValues(File('lib/l10n/app_ru.arb'));
    final enStrings = _arbValues(File('lib/l10n/app_en.arb'));

    final ruChainRe = RegExp(r'«([^»]+)»\s*→\s*«([^»]+)»');
    final enChainRe = RegExp(r'“([^”]+)”\s*→\s*“([^”]+)”');
    final missing = <String>[];

    for (final entry in routes.entries) {
      final isEn = entry.key == '/en/' || entry.key.startsWith('/en/');
      final known = isEn ? enStrings : ruStrings;
      final re = isEn ? enChainRe : ruChainRe;
      for (final line in _stripCodeFencesAndInlineCode(entry.value)) {
        for (final match in re.allMatches(line)) {
          for (final groupIdx in [1, 2]) {
            final label = match.group(groupIdx)!.trim();
            if (!known.contains(label)) {
              missing.add('${entry.key}: "$label" отсутствует в arb');
            }
          }
        }
      }
    }
    expect(missing, isEmpty, reason: missing.join('\n'));
  });
}

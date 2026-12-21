import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

abstract final class MacosAppBundle {
  static final _xmlExecutablePattern = RegExp(
    r'<key>\s*CFBundleExecutable\s*</key>\s*<string>([^<]*)</string>',
  );

  static String? bundleRootPath(String raw) {
    final trimmed = raw.trim().replaceAll('"', '');
    if (trimmed.isEmpty) return null;
    final slashPath = trimmed.replaceAll(r'\', '/');
    final normalized = p.posix.normalize(slashPath);
    final segments = p.posix.split(normalized);
    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      if (seg.length > 4 && seg.toLowerCase().endsWith('.app')) {
        return p.posix.joinAll(segments.sublist(0, i + 1));
      }
    }
    return null;
  }

  static Future<String> resolveProcessPath(
    String raw, {
    bool? isMacOS,
  }) async {
    if (!(isMacOS ?? Platform.isMacOS)) return raw;
    return bundleRootPath(raw) ?? raw;
  }

  @visibleForTesting
  static String? executablePath(String appBundlePath, String executableName) {
    final name = executableName.trim();
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        p.posix.basename(name) != name) {
      return null;
    }
    return p.posix.normalize(
      p.posix.join(appBundlePath, 'Contents', 'MacOS', name),
    );
  }

  @visibleForTesting
  static String? parseXmlExecutable(String xml) {
    final m = _xmlExecutablePattern.firstMatch(xml);
    if (m == null) return null;
    final decoded = m
        .group(1)!
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&amp;', '&')
        .trim();
    return decoded.isEmpty ? null : decoded;
  }

  static Future<String?> executableName(String appBundlePath) async {
    final plistFile = File(p.join(appBundlePath, 'Contents', 'Info.plist'));
    if (!plistFile.existsSync()) return null;
    try {
      final bytes = await plistFile.readAsBytes();
      final isBinary =
          bytes.length >= 6 && ascii.decode(bytes.sublist(0, 6)) == 'bplist';
      if (!isBinary) {
        final parsed = parseXmlExecutable(
          utf8.decode(bytes, allowMalformed: true),
        );
        if (parsed != null) return parsed;
      }
    } catch (_) {}
    try {
      final r = await Process.run('/usr/bin/defaults', [
        'read',
        plistFile.path,
        'CFBundleExecutable',
      ]);
      if (r.exitCode == 0) {
        final name = '${r.stdout}'.trim();
        if (name.isNotEmpty) return name;
      }
    } catch (_) {}
    return null;
  }

  // на macOS процесс иногда идёт по цели симлинка (например Safari в Cryptex)
  static Future<String?> canonicalBundlePath(
    String raw, {
    Future<String?> Function(String)? resolveCanonicalPath,
  }) async {
    final root = bundleRootPath(raw);
    if (root == null || !p.posix.isAbsolute(root)) return null;
    try {
      final resolved = resolveCanonicalPath == null
          ? await Directory(root).resolveSymbolicLinks()
          : await resolveCanonicalPath(root);
      return resolved == null ? null : bundleRootPath(resolved);
    } on FileSystemException {
      return null;
    }
  }

  static Future<List<String>> resolveBundleAliases(
    Iterable<String> entries, {
    bool? isMacOS,
    Future<String?> Function(String)? resolveCanonicalPath,
  }) async {
    if (!(isMacOS ?? Platform.isMacOS)) return entries.toList();
    final result = <String>{};
    for (final entry in entries) {
      if (!result.add(entry)) continue;
      final canonical = await canonicalBundlePath(
        entry,
        resolveCanonicalPath: resolveCanonicalPath,
      );
      if (canonical != null) result.add(canonical);
    }
    return result.toList();
  }
}

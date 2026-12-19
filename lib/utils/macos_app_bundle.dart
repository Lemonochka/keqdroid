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

  static String? _resolveCanonicalPathSync(String path) {
    try {
      if (FileSystemEntity.isLinkSync(path)) {
        return Link(path).resolveSymbolicLinksSync();
      }
      if (Directory(path).existsSync()) {
        return Directory(path).resolveSymbolicLinksSync();
      }
    } catch (_) {}
    return null;
  }

  // Symlinked and Cryptex-mounted bundles (e.g. /Applications/Safari.app ->
  // /System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app,
  // JetBrains Toolbox, Setapp, Nix) report their resolved target path from
  // proc_pidpath(), so process rules must include the canonical .app root too.
  static String? canonicalBundlePathSync(
    String raw, {
    String? Function(String path)? resolveCanonicalPath,
  }) {
    final root = bundleRootPath(raw);
    if (root == null) return null;
    final resolved = (resolveCanonicalPath ?? _resolveCanonicalPathSync)(root);
    if (resolved == null || resolved.isEmpty) return null;
    return bundleRootPath(resolved);
  }

  static List<String> resolveBundleAliases(
    Iterable<String> entries, {
    bool? isMacOS,
    String? Function(String path)? resolveCanonicalPath,
  }) {
    if (!(isMacOS ?? Platform.isMacOS)) return List<String>.of(entries);
    final out = <String>[];
    final seenBundleLower = <String>{};
    final seenExact = <String>{};

    void addEntry(String value) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) return;
      final bundle = bundleRootPath(trimmed);
      if (bundle != null) {
        if (seenBundleLower.add(bundle.toLowerCase())) {
          out.add(trimmed);
        }
      } else if (seenExact.add(trimmed)) {
        out.add(trimmed);
      }
    }

    for (final raw in entries) {
      addEntry(raw);
      final root = bundleRootPath(raw);
      if (root == null) continue;
      final canonical = canonicalBundlePathSync(
        root,
        resolveCanonicalPath: resolveCanonicalPath,
      );
      if (canonical != null && canonical.toLowerCase() != root.toLowerCase()) {
        addEntry(canonical);
      }
    }
    return out;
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
}

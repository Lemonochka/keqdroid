import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart' show immutable;

const int kMaxGtkCssFileBytes = 64 * 1024;
const int kMaxGtkCssImportDepth = 4;
const int kMaxGtkCssFiles = 16;

@immutable
class GtkColorRoles {
  final Color primary;
  final Color? onPrimary;
  final Color? surface;
  final Color? onSurface;
  final Color? surfaceContainer;
  final Color? error;

  const GtkColorRoles({
    required this.primary,
    this.onPrimary,
    this.surface,
    this.onSurface,
    this.surfaceContainer,
    this.error,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GtkColorRoles &&
          primary == other.primary &&
          onPrimary == other.onPrimary &&
          surface == other.surface &&
          onSurface == other.onSurface &&
          surfaceContainer == other.surfaceContainer &&
          error == other.error;

  @override
  int get hashCode => Object.hash(
    primary,
    onPrimary,
    surface,
    onSurface,
    surfaceContainer,
    error,
  );
}

@immutable
class GtkCssPalette {
  final GtkColorRoles? active;
  final GtkColorRoles? light;
  final GtkColorRoles? dark;

  const GtkCssPalette({this.active, this.light, this.dark});

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GtkCssPalette &&
          active == other.active &&
          light == other.light &&
          dark == other.dark;

  @override
  int get hashCode => Object.hash(active, light, dark);
}

typedef GtkCssLoadedFile = ({String canonicalKey, String content});

typedef GtkCssFileLoader = GtkCssLoadedFile? Function(String path);
typedef GtkCssImportResolver =
    String? Function(String currentPath, String target);

GtkCssPalette? parseGtkCssDocument(
  String entryPath, {
  required GtkCssFileLoader loadFile,
  required GtkCssImportResolver resolveImport,
}) {
  final base = <String, String>{};
  final lightOverrides = <String, String>{};
  final darkOverrides = <String, String>{};
  final activeStack = <String>{};
  var filesRead = 0;

  void visit(String path, int depth) {
    if (depth > kMaxGtkCssImportDepth || filesRead >= kMaxGtkCssFiles) return;
    final loaded = loadFile(path);
    if (loaded == null) return;
    if (!activeStack.add(loaded.canonicalKey)) return;
    filesRead++;
    try {
      _scanCss(
        loaded.content,
        base: base,
        lightOverrides: lightOverrides,
        darkOverrides: darkOverrides,
        onImport: (target) {
          final nextPath = resolveImport(path, target);
          if (nextPath != null) {
            visit(nextPath, depth + 1);
          }
        },
      );
    } finally {
      activeStack.remove(loaded.canonicalKey);
    }
  }

  visit(entryPath, 0);
  return _buildPalette(base, lightOverrides, darkOverrides);
}

GtkCssPalette? parseGtkCssString(String css) {
  final base = <String, String>{};
  final lightOverrides = <String, String>{};
  final darkOverrides = <String, String>{};
  _scanCss(
    css,
    base: base,
    lightOverrides: lightOverrides,
    darkOverrides: darkOverrides,
    onImport: (_) {},
  );
  return _buildPalette(base, lightOverrides, darkOverrides);
}

GtkCssPalette? _buildPalette(
  Map<String, String> base,
  Map<String, String> lightOverrides,
  Map<String, String> darkOverrides,
) {
  final hasLight = lightOverrides.isNotEmpty;
  final hasDark = darkOverrides.isNotEmpty;

  if (!hasLight && !hasDark) {
    final roles = extractGtkColorRoles(base);
    return roles == null ? null : GtkCssPalette(active: roles);
  }

  if (hasLight && hasDark) {
    final light = extractGtkColorRoles({...base, ...lightOverrides});
    final dark = extractGtkColorRoles({...base, ...darkOverrides});
    if (light != null && dark != null) {
      return GtkCssPalette(light: light, dark: dark);
    }
    final only = light ?? dark;
    return only == null ? null : GtkCssPalette(active: only);
  }

  final baseRoles = extractGtkColorRoles(base);
  if (hasDark) {
    final dark = extractGtkColorRoles({...base, ...darkOverrides});
    if (baseRoles != null && dark != null) {
      return GtkCssPalette(light: baseRoles, dark: dark);
    }
    final only = dark ?? baseRoles;
    return only == null ? null : GtkCssPalette(active: only);
  }

  final light = extractGtkColorRoles({...base, ...lightOverrides});
  if (baseRoles != null && light != null) {
    return GtkCssPalette(light: light, dark: baseRoles);
  }
  final only = light ?? baseRoles;
  return only == null ? null : GtkCssPalette(active: only);
}

GtkColorRoles? extractGtkColorRoles(Map<String, String> rawDefs) {
  if (rawDefs.isEmpty) return null;

  Color? lookup(List<String> names, {required double minAlpha}) {
    for (final name in names) {
      final resolved = _resolveColorName(name, rawDefs);
      if (resolved != null && resolved.a >= minAlpha) {
        return resolved;
      }
    }
    return null;
  }

  // в Caelestia theme_selected_bg_color полупрозрачный (alpha 0.15)
  final primaryRaw = lookup(const [
    'accent_bg_color',
    'accent_color',
    'theme_selected_bg_color',
  ], minAlpha: 0.8);
  if (primaryRaw == null) return null;
  final primary = primaryRaw.withAlpha(0xFF);

  final surfaceRaw = lookup(const [
    'window_bg_color',
    'theme_bg_color',
  ], minAlpha: 0.5);
  final surface = surfaceRaw?.withAlpha(0xFF);

  Color? blendOver(Color? fg, Color? bg) {
    if (fg == null) return null;
    if (fg.a >= 0.999) return fg.withAlpha(0xFF);
    if (bg != null) return Color.alphaBlend(fg, bg);
    return fg.a >= 0.5 ? fg.withAlpha(0xFF) : null;
  }

  final onPrimaryRaw = lookup(const [
    'accent_fg_color',
    'theme_selected_fg_color',
  ], minAlpha: 0.01);
  final onPrimary = blendOver(onPrimaryRaw, primary);

  final onSurfaceRaw = lookup(const [
    'window_fg_color',
    'theme_fg_color',
  ], minAlpha: 0.01);
  final onSurface = blendOver(onSurfaceRaw, surface);

  // в Adwaita card_bg_color полупрозрачный: без наложения на фон карточка уедет в белый
  Color? surfaceContainer;
  if (surface != null) {
    for (final name in const [
      'card_bg_color',
      'view_bg_color',
      'theme_base_color',
    ]) {
      final raw = _resolveColorName(name, rawDefs);
      if (raw == null || raw.a <= 0.0) continue;
      final composited = raw.a >= 0.999
          ? raw.withAlpha(0xFF)
          : Color.alphaBlend(raw, surface);
      if (composited != surface) {
        surfaceContainer = composited;
        break;
      }
    }
  }

  // destructive_color раньше destructive_bg_color: в end-4 bg это error_container
  final errorRaw = lookup(const [
    'error_color',
    'error_bg_color',
    'destructive_color',
    'destructive_bg_color',
  ], minAlpha: 0.8);
  final error = errorRaw?.withAlpha(0xFF);

  return GtkColorRoles(
    primary: primary,
    onPrimary: onPrimary,
    surface: surface,
    onSurface: onSurface,
    surfaceContainer: surfaceContainer,
    error: error,
  );
}

enum _ScopeKind { topLevel, mediaLight, mediaDark, ignored }

void _scanCss(
  String source, {
  required Map<String, String> base,
  required Map<String, String> lightOverrides,
  required Map<String, String> darkOverrides,
  required void Function(String target) onImport,
}) {
  final css = _stripComments(source);
  final len = css.length;
  final scopes = <_ScopeKind>[_ScopeKind.topLevel];
  var i = 0;

  Map<String, String>? activeMap() {
    switch (scopes.last) {
      case _ScopeKind.topLevel:
        return base;
      case _ScopeKind.mediaLight:
        return lightOverrides;
      case _ScopeKind.mediaDark:
        return darkOverrides;
      case _ScopeKind.ignored:
        return null;
    }
  }

  while (i < len) {
    final ch = css.codeUnitAt(i);
    if (_isSpace(ch)) {
      i++;
      continue;
    }
    if (ch == 0x7D /* } */ ) {
      if (scopes.length > 1) scopes.removeLast();
      i++;
      continue;
    }
    if (ch == 0x7B /* { */ ) {
      scopes.add(_ScopeKind.ignored);
      i++;
      continue;
    }

    final start = i;
    var parenDepth = 0;
    while (i < len) {
      final c = css.codeUnitAt(i);
      if (c == 0x22 /* " */ || c == 0x27 /* ' */ ) {
        i = _skipString(css, i);
        continue;
      }
      if (c == 0x28 /* ( */ ) {
        parenDepth++;
        i++;
        continue;
      }
      if (c == 0x29 /* ) */ ) {
        if (parenDepth > 0) parenDepth--;
        i++;
        continue;
      }
      if (parenDepth == 0 && (c == 0x3B /* ; */ || c == 0x7B || c == 0x7D)) {
        break;
      }
      i++;
    }

    final stmt = css.substring(start, i).trim();
    final delim = i < len ? css.codeUnitAt(i) : 0;

    if (delim == 0x7B /* { */ ) {
      i++;
      if (scopes.last == _ScopeKind.topLevel &&
          _startsWithKeyword(stmt, '@media')) {
        scopes.add(_classifyMediaScope(stmt.substring(6)));
      } else {
        scopes.add(_ScopeKind.ignored);
      }
      continue;
    }

    if (delim == 0x3B /* ; */ ) {
      i++;
    }

    final targetMap = activeMap();
    if (targetMap == null || stmt.isEmpty) continue;

    if (scopes.last == _ScopeKind.topLevel &&
        _startsWithKeyword(stmt, '@import')) {
      final target = _parseImportTarget(stmt.substring(7));
      if (target != null) onImport(target);
    } else if (_startsWithKeyword(stmt, '@define-color')) {
      _parseDefineColor(stmt.substring(13), targetMap);
    }
  }
}

_ScopeKind _classifyMediaScope(String query) {
  final norm = query.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
  if (!norm.contains('prefers-color-scheme')) return _ScopeKind.ignored;
  if (RegExp(r'\bnot\b').hasMatch(norm)) return _ScopeKind.ignored;
  final hasLight = RegExp(r'prefers-color-scheme\s*:\s*light\b').hasMatch(norm);
  final hasDark = RegExp(r'prefers-color-scheme\s*:\s*dark\b').hasMatch(norm);
  if (hasLight && !hasDark) return _ScopeKind.mediaLight;
  if (hasDark && !hasLight) return _ScopeKind.mediaDark;
  return _ScopeKind.ignored;
}

bool _startsWithKeyword(String stmt, String keyword) {
  if (stmt.length < keyword.length) return false;
  if (stmt.substring(0, keyword.length).toLowerCase() != keyword) return false;
  if (stmt.length == keyword.length) return true;
  final next = stmt.codeUnitAt(keyword.length);
  return _isSpace(next) || next == 0x28 /* ( */;
}

void _parseDefineColor(String rest, Map<String, String> out) {
  final trimmed = rest.trim();
  if (trimmed.isEmpty) return;
  var sep = 0;
  while (sep < trimmed.length && !_isSpace(trimmed.codeUnitAt(sep))) {
    sep++;
  }
  if (sep == 0 || sep >= trimmed.length) return;
  final name = trimmed.substring(0, sep);
  final value = trimmed.substring(sep).trim();
  if (value.isEmpty) return;
  out[name] = value;
}

String? _parseImportTarget(String rest) {
  final s = rest.trim();
  if (s.isEmpty) return null;

  String? raw;
  if (s.startsWith('"') || s.startsWith("'")) {
    raw = _readQuoted(s);
  } else if (s.length >= 4 && s.substring(0, 4).toLowerCase() == 'url(') {
    final close = s.indexOf(')');
    if (close < 0) return null;
    final inner = s.substring(4, close).trim();
    if (inner.isEmpty) return null;
    raw = (inner.startsWith('"') || inner.startsWith("'"))
        ? _readQuoted(inner)
        : inner;
  }

  if (raw == null) return null;
  final cleaned = raw.trim();
  if (cleaned.isEmpty) return null;

  // встроенные resource:// и сетевые адреса не читаем
  final schemeMatch = RegExp(
    r'^([a-zA-Z][a-zA-Z0-9+.-]*):',
  ).firstMatch(cleaned);
  if (schemeMatch != null) {
    final scheme = schemeMatch.group(1)!.toLowerCase();
    if (scheme == 'file') {
      try {
        return Uri.parse(cleaned).toFilePath();
      } on Object {
        return null;
      }
    }
    return null;
  }
  return cleaned;
}

String? _readQuoted(String s) {
  final quote = s.codeUnitAt(0);
  final buf = StringBuffer();
  for (var i = 1; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (c == 0x5C /* \ */ && i + 1 < s.length) {
      i++;
      buf.writeCharCode(s.codeUnitAt(i));
      continue;
    }
    if (c == quote) return buf.toString();
    buf.writeCharCode(c);
  }
  return null;
}

String _stripComments(String css) {
  if (!css.contains('/*')) return css;
  final buf = StringBuffer();
  final len = css.length;
  var i = 0;
  while (i < len) {
    final c = css.codeUnitAt(i);
    if (c == 0x22 /* " */ || c == 0x27 /* ' */ ) {
      final end = _skipString(css, i);
      buf.write(css.substring(i, end));
      i = end;
      continue;
    }
    if (c == 0x2F /* / */ && i + 1 < len && css.codeUnitAt(i + 1) == 0x2A) {
      final close = css.indexOf('*/', i + 2);
      if (close < 0) break;
      buf.write(' ');
      i = close + 2;
      continue;
    }
    buf.writeCharCode(c);
    i++;
  }
  return buf.toString();
}

int _skipString(String s, int start) {
  final quote = s.codeUnitAt(start);
  var i = start + 1;
  while (i < s.length) {
    final c = s.codeUnitAt(i);
    if (c == 0x5C /* \ */ && i + 1 < s.length) {
      i += 2;
      continue;
    }
    i++;
    if (c == quote) break;
  }
  return i;
}

bool _isSpace(int codeUnit) =>
    codeUnit == 0x20 ||
    codeUnit == 0x09 ||
    codeUnit == 0x0A ||
    codeUnit == 0x0D ||
    codeUnit == 0x0C;

Color? _resolveColorName(String name, Map<String, String> rawDefs) =>
    _resolveColorExpr('@$name', rawDefs, <String>{}, 0);

Color? parseGtkColorExpression(
  String raw, [
  Map<String, String> rawDefs = const {},
]) => _resolveColorExpr(raw, rawDefs, <String>{}, 0);

Color? _resolveColorExpr(
  String raw,
  Map<String, String> rawDefs,
  Set<String> activeRefs,
  int depth,
) {
  if (depth > 8) return null;
  final s = raw.trim();
  if (s.isEmpty) return null;

  if (s.startsWith('@')) {
    final ref = s.substring(1).trim();
    if (ref.isEmpty ||
        ref.contains(' ') ||
        ref.contains('(') ||
        ref.contains(')') ||
        ref.contains(',')) {
      return null;
    }
    if (!activeRefs.add(ref)) return null;
    try {
      final target = rawDefs[ref];
      if (target == null) return null;
      return _resolveColorExpr(target, rawDefs, activeRefs, depth + 1);
    } finally {
      activeRefs.remove(ref);
    }
  }

  final literal = parseGtkColorLiteral(s);
  if (literal != null) return literal;

  final open = s.indexOf('(');
  if (open <= 0 || !s.endsWith(')')) return null;
  final fn = s.substring(0, open).trim().toLowerCase();
  final inner = s.substring(open + 1, s.length - 1);
  final args = _splitTopLevelArgs(inner);
  if (args == null) return null;

  switch (fn) {
    case 'alpha':
      if (args.length != 2) return null;
      final c = _resolveColorExpr(args[0], rawDefs, activeRefs, depth + 1);
      final f = double.tryParse(args[1].trim());
      if (c == null || f == null || !f.isFinite) return null;
      return _colorFromRgbaUnit(c.r, c.g, c.b, (c.a * f).clamp(0.0, 1.0));
    case 'shade':
      if (args.length != 2) return null;
      final c = _resolveColorExpr(args[0], rawDefs, activeRefs, depth + 1);
      final f = double.tryParse(args[1].trim());
      if (c == null || f == null || !f.isFinite || f < 0.0) return null;
      return _shadeGtkColor(c, f);
    case 'lighter':
      if (args.length != 1) return null;
      final c = _resolveColorExpr(args[0], rawDefs, activeRefs, depth + 1);
      if (c == null) return null;
      return _shadeGtkColor(c, 1.3);
    case 'darker':
      if (args.length != 1) return null;
      final c = _resolveColorExpr(args[0], rawDefs, activeRefs, depth + 1);
      if (c == null) return null;
      return _shadeGtkColor(c, 0.7);
    case 'mix':
      if (args.length != 3) return null;
      final c1 = _resolveColorExpr(args[0], rawDefs, activeRefs, depth + 1);
      final c2 = _resolveColorExpr(args[1], rawDefs, activeRefs, depth + 1);
      final f = double.tryParse(args[2].trim());
      if (c1 == null || c2 == null || f == null || !f.isFinite) return null;
      return _colorFromRgbaUnit(
        (c1.r + (c2.r - c1.r) * f).clamp(0.0, 1.0),
        (c1.g + (c2.g - c1.g) * f).clamp(0.0, 1.0),
        (c1.b + (c2.b - c1.b) * f).clamp(0.0, 1.0),
        (c1.a + (c2.a - c1.a) * f).clamp(0.0, 1.0),
      );
    default:
      return null;
  }
}

List<String>? _splitTopLevelArgs(String inner) {
  final args = <String>[];
  var depth = 0;
  var start = 0;
  for (var i = 0; i < inner.length; i++) {
    final c = inner.codeUnitAt(i);
    if (c == 0x28 /* ( */ ) {
      depth++;
    } else if (c == 0x29 /* ) */ ) {
      depth--;
      if (depth < 0) return null;
    } else if (c == 0x2C /* , */ && depth == 0) {
      final part = inner.substring(start, i).trim();
      if (part.isEmpty) return null;
      args.add(part);
      start = i + 1;
    }
  }
  if (depth != 0) return null;
  final last = inner.substring(start).trim();
  if (last.isEmpty) return null;
  args.add(last);
  return args;
}

int _unitToByte(double v) => (v.clamp(0.0, 1.0) * 255.0).round().clamp(0, 255);

Color _colorFromRgbaUnit(double r, double g, double b, double a) =>
    Color.fromARGB(
      _unitToByte(a),
      _unitToByte(r),
      _unitToByte(g),
      _unitToByte(b),
    );

// по gtkhsla.c: shade масштабирует сразу и светлоту, и насыщенность
Color _shadeGtkColor(Color c, double factor) {
  final min = math.min(c.r, math.min(c.g, c.b));
  final max = math.max(c.r, math.max(c.g, c.b));
  var l = (max + min) / 2.0;
  final delta = max - min;
  var h = 0.0;
  var s = 0.0;
  if (delta > 0.0) {
    s = l <= 0.5 ? delta / (max + min) : delta / (2.0 - max - min);
    h = 60.0 *
        (c.r == max
            ? (c.g - c.b) / delta
            : c.g == max
            ? 2.0 + (c.b - c.r) / delta
            : 4.0 + (c.r - c.g) / delta);
    if (h < 0.0) h += 360.0;
  }

  l = (l * factor).clamp(0.0, 1.0);
  s = (s * factor).clamp(0.0, 1.0);

  if (s == 0.0) {
    return _colorFromRgbaUnit(l, l, l, c.a);
  }
  final m2 = l <= 0.5 ? l * (1.0 + s) : l + s - l * s;
  final m1 = 2.0 * l - m2;

  double hueChannel(double hue) {
    var hh = hue % 360.0;
    if (hh < 0.0) hh += 360.0;
    if (hh < 60.0) return m1 + (m2 - m1) * hh / 60.0;
    if (hh < 180.0) return m2;
    if (hh < 240.0) return m1 + (m2 - m1) * (240.0 - hh) / 60.0;
    return m1;
  }

  return _colorFromRgbaUnit(
    hueChannel(h + 120.0),
    hueChannel(h),
    hueChannel(h - 120.0),
    c.a,
  );
}

Color? parseGtkColorLiteral(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return null;

  if (s.startsWith('#')) {
    return _parseHexColor(s.substring(1));
  }

  final lower = s.toLowerCase();
  if ((lower.startsWith('rgb(') || lower.startsWith('rgba(')) &&
      lower.endsWith(')')) {
    final open = lower.indexOf('(');
    final inner = s.substring(open + 1, s.length - 1).trim();
    return _parseRgbFunction(inner);
  }

  return null;
}

Color? _parseHexColor(String hex) {
  final len = hex.length;
  if (len != 3 && len != 4 && len != 6 && len != 8) return null;
  final parsed = int.tryParse(hex, radix: 16);
  if (parsed == null || parsed < 0) return null;

  if (len == 3) {
    final r = ((parsed >> 8) & 0xF) * 0x11;
    final g = ((parsed >> 4) & 0xF) * 0x11;
    final b = (parsed & 0xF) * 0x11;
    return Color.fromARGB(0xFF, r, g, b);
  }
  if (len == 4) {
    final r = ((parsed >> 12) & 0xF) * 0x11;
    final g = ((parsed >> 8) & 0xF) * 0x11;
    final b = ((parsed >> 4) & 0xF) * 0x11;
    final a = (parsed & 0xF) * 0x11;
    return Color.fromARGB(a, r, g, b);
  }
  if (len == 6) {
    return Color(0xFF000000 | parsed);
  }
  // CSS порядок 8-значного hex это RRGGBBAA, не AARRGGBB
  final r = (parsed >> 24) & 0xFF;
  final g = (parsed >> 16) & 0xFF;
  final b = (parsed >> 8) & 0xFF;
  final a = parsed & 0xFF;
  return Color.fromARGB(a, r, g, b);
}

Color? _parseRgbFunction(String inner) {
  if (inner.isEmpty) return null;

  List<String> channels;
  String? alphaPart;

  if (inner.contains(',')) {
    final parts = inner.split(',').map((e) => e.trim()).toList();
    if (parts.length != 3 && parts.length != 4) return null;
    channels = parts.sublist(0, 3);
    if (parts.length == 4) alphaPart = parts[3];
  } else {
    final slashParts = inner.split('/');
    if (slashParts.length > 2) return null;
    channels = slashParts[0]
        .trim()
        .split(RegExp(r'\s+'))
        .where((e) => e.isNotEmpty)
        .toList();
    if (channels.length != 3) return null;
    if (slashParts.length == 2) alphaPart = slashParts[1].trim();
  }

  final r = _parseRgbChannel(channels[0]);
  final g = _parseRgbChannel(channels[1]);
  final b = _parseRgbChannel(channels[2]);
  if (r == null || g == null || b == null) return null;

  var a = 255;
  if (alphaPart != null) {
    final parsedAlpha = _parseAlpha(alphaPart);
    if (parsedAlpha == null) return null;
    a = parsedAlpha;
  }
  return Color.fromARGB(a, r, g, b);
}

int? _parseRgbChannel(String token) {
  if (token.isEmpty) return null;
  if (token.endsWith('%')) {
    final v = double.tryParse(token.substring(0, token.length - 1));
    if (v == null || !v.isFinite) return null;
    return ((v * 255.0) / 100.0).round().clamp(0, 255);
  }
  final v = double.tryParse(token);
  if (v == null || !v.isFinite) return null;
  return v.round().clamp(0, 255);
}

int? _parseAlpha(String token) {
  if (token.isEmpty) return null;
  if (token.endsWith('%')) {
    final v = double.tryParse(token.substring(0, token.length - 1));
    if (v == null || !v.isFinite) return null;
    return ((v * 255.0) / 100.0).round().clamp(0, 255);
  }
  final v = double.tryParse(token);
  if (v == null || !v.isFinite) return null;
  return (v * 255.0).round().clamp(0, 255);
}

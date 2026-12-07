import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:material_color_utilities/material_color_utilities.dart' as mcu;

import 'on_screen.dart';
import 'paced_clock.dart';

class KawaiiFlavor {
  final Color petalLight;
  final Color petalDark;
  final Color sparkleLight;
  final Color sparkleDark;
  final Color heartLight;
  final Color heartDark;

  final Color accentLight;
  final Color accentDark;
  final Color accentSoftLight;
  final Color accentSoftDark;

  const KawaiiFlavor({
    required this.petalLight,
    required this.petalDark,
    required this.sparkleLight,
    required this.sparkleDark,
    required this.heartLight,
    required this.heartDark,
    required this.accentLight,
    required this.accentDark,
    required this.accentSoftLight,
    required this.accentSoftDark,
  });

  static const sakura = KawaiiFlavor(
    petalLight: Color(0xFFF48FB6),
    petalDark: Color(0xFFFFB2D0),
    sparkleLight: Color(0xFFF3BA58),
    sparkleDark: Color(0xFFFFD88E),
    heartLight: Color(0xFFE974A4),
    heartDark: Color(0xFFFF9CC4),
    accentLight: Color(0xFFE974A4),
    accentDark: Color(0xFFFFA3C7),
    accentSoftLight: Color(0xFFFFD8E7),
    accentSoftDark: Color(0xFFFFC4DC),
  );

  static const lavender = KawaiiFlavor(
    petalLight: Color(0xFFB39DF2),
    petalDark: Color(0xFFCDBBFF),
    sparkleLight: Color(0xFFF3BA58),
    sparkleDark: Color(0xFFFFD88E),
    heartLight: Color(0xFFC48CE8),
    heartDark: Color(0xFFD8B0F8),
    accentLight: Color(0xFFB39DF2),
    accentDark: Color(0xFFC9B4FA),
    accentSoftLight: Color(0xFFE7DDFC),
    accentSoftDark: Color(0xFFDDD0FA),
  );
}

class KawaiiOverlay extends StatefulWidget {
  final Widget child;
  final KawaiiFlavor flavor;
  const KawaiiOverlay({
    super.key,
    this.flavor = KawaiiFlavor.sakura,
    required this.child,
  });

  @override
  State<KawaiiOverlay> createState() => _KawaiiOverlayState();
}

class _KawaiiOverlayState extends State<KawaiiOverlay> {
  static const int _cycleUs = 60 * Duration.microsecondsPerSecond;
  static const double _cellUnits = 3.2;
  static const int _stickerCount = 6;
  static const int _atlasCells = _stickerCount + 3;
  static const int _particleCount = 18;
  static const int _totalSprites = _particleCount + _stickerCount;

  final PacedClock _clock = PacedClock()..repeat();
  final ValueNotifier<double> _minutes = ValueNotifier<double>(0);
  Duration? _lastElapsed;
  late final AppLifecycleListener _lifecycle;
  ValueListenable<TickerModeData>? _ticking;
  bool _calm = false;

  late final List<_Particle> _particles = _spawnParticles();
  late final List<_Sticker> _stickers = _spawnStickers();

  final Float32List _transforms = Float32List(_totalSprites * 4);
  final Float32List _rects = Float32List(_totalSprites * 4);
  final Int32List _colors = Int32List(_totalSprites);

  ui.Image? _atlas;
  (ColorScheme, KawaiiFlavor, int)? _atlasKey;

  @override
  void initState() {
    super.initState();
    _clock.addListener(_onClockTick);
    _lifecycle = AppLifecycleListener(onStateChange: (_) => _syncClock());
  }

  void _onClockTick() {
    final elapsed = _clock.lastElapsedDuration;
    final last = _lastElapsed;
    _lastElapsed = elapsed;
    if (elapsed == null || last == null || elapsed <= last) return;
    _minutes.value += (elapsed - last).inMicroseconds / _cycleUs;
  }

  void _followTickerMode() {
    final next = TickerMode.getValuesNotifier(context);
    if (next != _ticking) {
      _ticking?.removeListener(_syncClock);
      _ticking = next..addListener(_syncClock);
    }
    _calm = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _syncClock();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _followTickerMode();
  }

  @override
  void activate() {
    super.activate();
    _followTickerMode();
  }

  void _syncClock() {
    final muted = _calm || !onScreen(_ticking);
    if (muted) _lastElapsed = null;
    _clock.muted = muted;
  }

  static List<_Particle> _spawnParticles() {
    final rnd = math.Random(20260706);
    return List.generate(_particleCount, (i) {
      final kind = switch (i % 6) {
        0 || 1 || 2 => _Kind.petal,
        3 || 4 => _Kind.sparkle,
        _ => _Kind.heart,
      };
      return _Particle(
        kind: kind,
        x: rnd.nextDouble(),
        yOffset: rnd.nextDouble(),
        fallSpeed: 2 + rnd.nextDouble() * 2,
        size: switch (kind) {
          _Kind.petal => 7 + rnd.nextDouble() * 6,
          _Kind.sparkle => 3 + rnd.nextDouble() * 3.5,
          _Kind.heart => 5 + rnd.nextDouble() * 4,
        },
        swayAmp: 0.015 + rnd.nextDouble() * 0.03,
        swayFreq: 6 + rnd.nextDouble() * 8,
        spinSpeed: (rnd.nextDouble() - 0.5) * 60,
        phase: rnd.nextDouble() * 2 * math.pi,
      );
    });
  }

  static List<_Sticker> _spawnStickers() {
    final rnd = math.Random(20260708);
    const kinds = _StickerKind.values;
    return List.generate(kinds.length, (i) {
      return _Sticker(
        kind: kinds[i],
        x: 0.08 + rnd.nextDouble() * 0.84,
        yOffset: (i + rnd.nextDouble()) / kinds.length,
        fallSpeed: 0.7 + rnd.nextDouble() * 0.7,
        size: 15 + rnd.nextDouble() * 9,
        swayAmp: 0.008 + rnd.nextDouble() * 0.012,
        swayFreq: 3 + rnd.nextDouble() * 4,
        wobbleAmp: 0.10 + rnd.nextDouble() * 0.10,
        wobbleFreq: 2 + rnd.nextDouble() * 3,
        phase: rnd.nextDouble() * 2 * math.pi,
      );
    });
  }

  ui.Image _ensureAtlas(ColorScheme scheme, int cellPx) {
    final key = (scheme, widget.flavor, cellPx);
    final cached = _atlas;
    if (cached != null && _atlasKey == key) return cached;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final colors = _StickerColors.of(scheme, widget.flavor);
    final scale = cellPx / _cellUnits;
    final dark = scheme.brightness == Brightness.dark;
    final rainAlpha = dark ? 0.26 : 0.22;

    void drawCell(int col, void Function() paintFn) {
      final left = col * cellPx.toDouble();
      final side = cellPx.toDouble();
      canvas
        ..save()
        ..clipRect(Rect.fromLTWH(left, 0, side, side))
        ..translate(left + side * 0.5, side * 0.5)
        ..scale(scale);
      paintFn();
      canvas.restore();
    }

    // полупрозрачность стикеров запекается в ячейку атласа, чтобы в каждом кадре обойтись без saveLayer
    final stickerLayerPaint = Paint()
      ..color = const Color.fromRGBO(0, 0, 0, 0.86);
    const layerBounds = Rect.fromLTRB(-1.55, -1.55, 1.55, 1.55);
    for (var i = 0; i < _StickerKind.values.length; i++) {
      drawCell(i, () {
        canvas.saveLayer(layerBounds, stickerLayerPaint);
        _paintSticker(canvas, _StickerKind.values[i], colors);
        canvas.restore();
      });
    }

    drawCell(
      _stickerCount,
      () => canvas.drawPath(
        _ParticleArt.petal,
        Paint()..color = colors.petal.withValues(alpha: rainAlpha),
      ),
    );
    drawCell(
      _stickerCount + 1,
      () => canvas.drawPath(
        _ParticleArt.sparkle,
        Paint()..color = colors.sparkle.withValues(alpha: rainAlpha),
      ),
    );
    drawCell(
      _stickerCount + 2,
      () => canvas.drawPath(
        _ParticleArt.heart,
        Paint()..color = colors.heart.withValues(alpha: rainAlpha * 0.9),
      ),
    );

    final picture = recorder.endRecording();
    final image = picture.toImageSync(cellPx * _atlasCells, cellPx);
    picture.dispose();
    cached?.dispose();
    _atlasKey = key;
    return _atlas = image;
  }

  @override
  void dispose() {
    _ticking?.removeListener(_syncClock);
    _lifecycle.dispose();
    _clock
      ..removeListener(_onClockTick)
      ..dispose();
    _minutes.dispose();
    _atlas?.dispose();
    _atlas = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dpr = (MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0).clamp(
      1.0,
      2.5,
    );
    final cellPx = (48 * dpr).ceil();
    final atlas = _ensureAtlas(scheme, cellPx);
    return Stack(
      textDirection: TextDirection.ltr,
      children: [
        widget.child,
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _KawaiiAtlasPainter(
                  minutes: _minutes,
                  atlas: atlas,
                  cellPx: cellPx,
                  particles: _particles,
                  stickers: _stickers,
                  transforms: _transforms,
                  rects: _rects,
                  colors: _colors,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

enum _Kind { petal, sparkle, heart }

class _Particle {
  final _Kind kind;
  final double x;
  final double yOffset;
  final double fallSpeed;
  final double size;
  final double swayAmp;
  final double swayFreq;
  final double spinSpeed;
  final double phase;

  const _Particle({
    required this.kind,
    required this.x,
    required this.yOffset,
    required this.fallSpeed,
    required this.size,
    required this.swayAmp,
    required this.swayFreq,
    required this.spinSpeed,
    required this.phase,
  });
}

enum _StickerKind { cat, bunny, onigiri, strawberry, blossom, star }

class _Sticker {
  final _StickerKind kind;
  final double x;
  final double yOffset;
  final double fallSpeed;
  final double size;
  final double swayAmp;
  final double swayFreq;
  final double wobbleAmp;
  final double wobbleFreq;
  final double phase;

  const _Sticker({
    required this.kind,
    required this.x,
    required this.yOffset,
    required this.fallSpeed,
    required this.size,
    required this.swayAmp,
    required this.swayFreq,
    required this.wobbleAmp,
    required this.wobbleFreq,
    required this.phase,
  });
}

Color _harmonize(Color design, Color key) =>
    Color(mcu.Blend.harmonize(design.toARGB32(), key.toARGB32()));

class _StickerColors {
  final Color border;
  final Color ring;
  final Color shadow;
  final Color ink;
  final Color blush;
  final Color bodyCream;
  final Color innerEar;
  final Color blossomPetal;
  final Color berry;
  final Color leaf;
  final Color nori;
  final Color star;
  final Color core;
  final Color petal;
  final Color sparkle;
  final Color heart;

  const _StickerColors._({
    required this.border,
    required this.ring,
    required this.shadow,
    required this.ink,
    required this.blush,
    required this.bodyCream,
    required this.innerEar,
    required this.blossomPetal,
    required this.berry,
    required this.leaf,
    required this.nori,
    required this.star,
    required this.core,
    required this.petal,
    required this.sparkle,
    required this.heart,
  });

  factory _StickerColors.of(ColorScheme scheme, KawaiiFlavor f) {
    final dark = scheme.brightness == Brightness.dark;
    final key = scheme.primary;
    final bodyCream = Color.lerp(
      const Color(0xFFFFFBF8),
      scheme.primaryContainer,
      dark ? 0.22 : 0.08,
    )!;
    final border = dark
        ? Color.lerp(bodyCream, const Color(0xFFFFFFFF), 0.35)!
        : scheme.surfaceContainerLowest;
    return _StickerColors._(
      border: border,
      ring: scheme.outlineVariant.withValues(alpha: dark ? 0.40 : 0.60),
      shadow: scheme.shadow.withValues(alpha: dark ? 0.24 : 0.10),
      ink: const Color(0xFF5D3F4B),
      blush: _harmonize(
        dark ? const Color(0xFFFF98B7) : const Color(0xFFF68BB0),
        key,
      ),
      bodyCream: bodyCream,
      innerEar: Color.lerp(scheme.primaryContainer, key, dark ? 0.38 : 0.22)!,
      blossomPetal: Color.lerp(
        key,
        scheme.primaryContainer,
        dark ? 0.42 : 0.45,
      )!,
      berry: _harmonize(
        dark ? const Color(0xFFF794AE) : const Color(0xFFEB6F8F),
        key,
      ),
      leaf: _harmonize(
        dark ? const Color(0xFF9AD9A6) : const Color(0xFF72BA81),
        key,
      ),
      nori: _harmonize(
        dark ? const Color(0xFF475550) : const Color(0xFF3E4D45),
        key,
      ),
      star: _harmonize(
        dark ? const Color(0xFFFEDB8F) : const Color(0xFFF8C663),
        key,
      ),
      core: _harmonize(
        dark ? const Color(0xFFFFEAB5) : const Color(0xFFFFDF94),
        key,
      ),
      petal: Color.lerp(key, dark ? f.petalDark : f.petalLight, 0.35)!,
      sparkle: _harmonize(dark ? f.sparkleDark : f.sparkleLight, key),
      heart: Color.lerp(scheme.tertiary, key, 0.45)!,
    );
  }
}

void _paintSticker(Canvas canvas, _StickerKind kind, _StickerColors k) {
  switch (kind) {
    case _StickerKind.cat:
      _stickerBase(canvas, _StickerArt.catBody, k.bodyCream, k);
      canvas.drawPath(_StickerArt.catInnerEars, Paint()..color = k.innerEar);
      _drawFace(canvas, k, dy: 0.10, catMouth: true);
    case _StickerKind.bunny:
      _stickerBase(canvas, _StickerArt.bunnyBody, k.bodyCream, k);
      canvas.drawPath(_StickerArt.bunnyInnerEars, Paint()..color = k.innerEar);
      _drawFace(canvas, k, dy: 0.24, fs: 0.94);
    case _StickerKind.onigiri:
      _stickerBase(canvas, _StickerArt.onigiriBody, k.bodyCream, k);
      canvas.drawPath(_StickerArt.onigiriNori, Paint()..color = k.nori);
      _drawFace(canvas, k, dy: -0.10, fs: 0.90);
    case _StickerKind.strawberry:
      _stickerBase(canvas, _StickerArt.berrySilhouette, k.berry, k);
      final seeds = Paint()..color = k.bodyCream.withValues(alpha: 0.88);
      for (final seed in _StickerArt.berrySeeds) {
        canvas.drawOval(
          Rect.fromCenter(center: seed, width: 0.085, height: 0.135),
          seeds,
        );
      }
      canvas.drawPath(_StickerArt.berryLeaves, Paint()..color = k.leaf);
      _drawFace(canvas, k, dy: 0.02, fs: 0.85);
    case _StickerKind.blossom:
      _stickerBase(canvas, _StickerArt.blossomPetals, k.blossomPetal, k);
      canvas.drawCircle(Offset.zero, 0.35, Paint()..color = k.core);
      _drawFace(canvas, k, dy: -0.02, fs: 0.48);
    case _StickerKind.star:
      _stickerBase(canvas, _StickerArt.starBody, k.star, k);
      _drawFace(canvas, k, dy: 0.08, fs: 0.58);
  }
}

void _stickerBase(
  Canvas canvas,
  Path silhouette,
  Color fillColor,
  _StickerColors k,
) {
  canvas.save();
  canvas.translate(0.04, 0.08);
  canvas.drawPath(silhouette, Paint()..color = k.shadow);
  canvas.restore();
  canvas.drawPath(
    silhouette,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.22
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..color = k.ring,
  );
  canvas.drawPath(
    silhouette,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.16
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..color = k.border,
  );
  canvas.drawPath(silhouette, Paint()..color = fillColor);
}

void _drawFace(
  Canvas canvas,
  _StickerColors k, {
  double dy = 0,
  double fs = 1.0,
  bool catMouth = false,
}) {
  final stroke = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 0.10 * fs
    ..strokeCap = StrokeCap.round
    ..color = k.ink;
  for (final sx in const [-1.0, 1.0]) {
    canvas.drawArc(
      Rect.fromCircle(center: Offset(sx * 0.34 * fs, dy), radius: 0.13 * fs),
      math.pi + 0.15,
      math.pi - 0.30,
      false,
      stroke,
    );
  }
  if (catMouth) {
    for (final dx in const [-0.07, 0.07]) {
      canvas.drawArc(
        Rect.fromCircle(
          center: Offset(dx * fs, dy + 0.19 * fs),
          radius: 0.068 * fs,
        ),
        0.2,
        math.pi - 0.4,
        false,
        stroke,
      );
    }
  } else {
    canvas.drawArc(
      Rect.fromCircle(center: Offset(0, dy + 0.17 * fs), radius: 0.095 * fs),
      0.35,
      math.pi - 0.7,
      false,
      stroke,
    );
  }
  final blush = Paint()..color = k.blush.withValues(alpha: 0.45);
  for (final dx in const [-0.52, 0.52]) {
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(dx * fs, dy + 0.14 * fs),
        width: 0.26 * fs,
        height: 0.15 * fs,
      ),
      blush,
    );
  }
}

class _KawaiiAtlasPainter extends CustomPainter {
  _KawaiiAtlasPainter({
    required this.minutes,
    required this.atlas,
    required this.cellPx,
    required this.particles,
    required this.stickers,
    required this.transforms,
    required this.rects,
    required this.colors,
  }) : super(repaint: minutes);

  final ValueListenable<double> minutes;
  final ui.Image atlas;
  final int cellPx;
  final List<_Particle> particles;
  final List<_Sticker> stickers;
  final Float32List transforms;
  final Float32List rects;
  final Int32List colors;

  static final Paint _atlasPaint = Paint()..filterQuality = FilterQuality.low;

  static double _angle2Pi(double cycles, double phase) =>
      (cycles % 1.0) * (2 * math.pi) + phase;

  static double _fallY({
    required double t,
    required double yOffset,
    required double fallSpeed,
    required double itemSize,
    required double height,
  }) {
    final margin = itemSize * 1.5;
    final u = (yOffset + t * fallSpeed) % 1.0;
    return -margin + u * (height + 2 * margin);
  }

  static Offset _stickerCenter(_Sticker st, double t, Size size) {
    final x =
        (st.x + math.sin(_angle2Pi(t * st.swayFreq, st.phase)) * st.swayAmp) *
        size.width;
    final y = _fallY(
      t: t,
      yOffset: st.yOffset,
      fallSpeed: st.fallSpeed,
      itemSize: st.size,
      height: size.height,
    );
    return Offset(x, y);
  }

  List<Offset> stickerCenters(Size size) {
    final t = minutes.value;
    return [for (final st in stickers) _stickerCenter(st, t, size)];
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final t = minutes.value;
    final side = cellPx.toDouble();
    final anchor = side * 0.5;
    final unitScaleBase = _KawaiiOverlayState._cellUnits / side;

    var idx = 0;
    void writeSprite({
      required int col,
      required double x,
      required double y,
      required double unitSize,
      required double angle,
      required int color,
    }) {
      final scale = unitSize * unitScaleBase;
      final scos = math.cos(angle) * scale;
      final ssin = math.sin(angle) * scale;
      final o = idx * 4;
      transforms[o] = scos;
      transforms[o + 1] = ssin;
      transforms[o + 2] = x - scos * anchor + ssin * anchor;
      transforms[o + 3] = y - ssin * anchor - scos * anchor;

      final left = col * side;
      rects[o] = left;
      rects[o + 1] = 0;
      rects[o + 2] = left + side;
      rects[o + 3] = side;
      colors[idx] = color;
      idx++;
    }

    for (final p in particles) {
      final y = _fallY(
        t: t,
        yOffset: p.yOffset,
        fallSpeed: p.fallSpeed,
        itemSize: p.size,
        height: size.height,
      );
      final x =
          (p.x + math.sin(_angle2Pi(t * p.swayFreq, p.phase)) * p.swayAmp) *
          size.width;
      final angle = _angle2Pi(t * p.spinSpeed, p.phase);
      switch (p.kind) {
        case _Kind.petal:
          writeSprite(
            col: _KawaiiOverlayState._stickerCount,
            x: x,
            y: y,
            unitSize: p.size,
            angle: angle,
            color: 0xFFFFFFFF,
          );
        case _Kind.sparkle:
          final twinkle = 0.5 + 0.5 * math.sin(_angle2Pi(t * 40, p.phase));
          final alpha = (255 * (0.35 + 0.65 * twinkle)).round().clamp(0, 255);
          writeSprite(
            col: _KawaiiOverlayState._stickerCount + 1,
            x: x,
            y: y,
            unitSize: p.size,
            angle: 0,
            color: (alpha << 24) | 0x00FFFFFF,
          );
        case _Kind.heart:
          writeSprite(
            col: _KawaiiOverlayState._stickerCount + 2,
            x: x,
            y: y,
            unitSize: p.size,
            angle: math.sin(angle) * 0.35,
            color: 0xFFFFFFFF,
          );
      }
    }

    for (final st in stickers) {
      final pos = _stickerCenter(st, t, size);
      final wobble =
          math.sin(_angle2Pi(t * st.wobbleFreq, st.phase)) * st.wobbleAmp;
      writeSprite(
        col: st.kind.index,
        x: pos.dx,
        y: pos.dy,
        unitSize: st.size,
        angle: wobble,
        color: 0xFFFFFFFF,
      );
    }

    canvas.drawRawAtlas(
      atlas,
      transforms,
      rects,
      colors,
      BlendMode.srcIn,
      Offset.zero & size,
      _atlasPaint,
    );
  }

  @override
  bool shouldRepaint(_KawaiiAtlasPainter old) =>
      !identical(old.atlas, atlas) ||
      old.cellPx != cellPx ||
      !identical(old.minutes, minutes) ||
      !identical(old.particles, particles) ||
      !identical(old.stickers, stickers);
}

@visibleForTesting
int get debugKawaiiStickerKindCount => _StickerKind.values.length;

@visibleForTesting
List<Offset> debugKawaiiStickerCenters(CustomPainter painter, Size size) =>
    (painter as _KawaiiAtlasPainter).stickerCenters(size);

@visibleForTesting
void debugPaintKawaiiSticker(
  Canvas canvas, {
  required int kindIndex,
  KawaiiFlavor flavor = KawaiiFlavor.sakura,
  bool dark = false,
  ColorScheme? scheme,
}) {
  final resolved =
      scheme ??
      ColorScheme.fromSeed(
        seedColor: dark ? flavor.accentDark : flavor.accentLight,
        brightness: dark ? Brightness.dark : Brightness.light,
      );
  _paintSticker(
    canvas,
    _StickerKind.values[kindIndex],
    _StickerColors.of(resolved, flavor),
  );
}

abstract final class _ParticleArt {
  static final Path petal = Path()
    ..moveTo(0, -1)
    ..quadraticBezierTo(0.8, -0.3, 0.55, 0.55)
    ..quadraticBezierTo(0.25, 0.95, 0, 0.7)
    ..quadraticBezierTo(-0.25, 0.95, -0.55, 0.55)
    ..quadraticBezierTo(-0.8, -0.3, 0, -1)
    ..close();

  static final Path sparkle = Path()
    ..moveTo(0, -1)
    ..quadraticBezierTo(0, -0.28, 1, 0)
    ..quadraticBezierTo(0, 0.28, 0, 1)
    ..quadraticBezierTo(0, 0.28, -1, 0)
    ..quadraticBezierTo(0, -0.28, 0, -1)
    ..close();

  static final Path heart = Path()
    ..moveTo(0, 0.85)
    ..cubicTo(-1.2, 0.05, -0.7, -0.9, 0, -0.25)
    ..cubicTo(0.7, -0.9, 1.2, 0.05, 0, 0.85)
    ..close();
}

abstract final class _StickerArt {
  static final Path catHead = Path()
    ..addOval(
      Rect.fromCenter(center: const Offset(0, 0.14), width: 1.76, height: 1.48),
    );

  static final Path catBody = () {
    final leftEar = Path()
      ..moveTo(-0.74, -0.18)
      ..quadraticBezierTo(-0.92, -0.96, -0.82, -1.00)
      ..quadraticBezierTo(-0.70, -1.02, -0.22, -0.52)
      ..close();
    final rightEar = Path()
      ..moveTo(0.74, -0.18)
      ..quadraticBezierTo(0.92, -0.96, 0.82, -1.00)
      ..quadraticBezierTo(0.70, -1.02, 0.22, -0.52)
      ..close();
    return Path.combine(
      PathOperation.union,
      catHead,
      Path.combine(PathOperation.union, leftEar, rightEar),
    );
  }();

  static final Path catInnerEars = Path()
    ..moveTo(-0.62, -0.34)
    ..quadraticBezierTo(-0.76, -0.80, -0.70, -0.84)
    ..quadraticBezierTo(-0.62, -0.85, -0.34, -0.52)
    ..close()
    ..moveTo(0.62, -0.34)
    ..quadraticBezierTo(0.76, -0.80, 0.70, -0.84)
    ..quadraticBezierTo(0.62, -0.85, 0.34, -0.52)
    ..close();

  static final Path bunnyBody = () {
    final head = Path()
      ..addOval(
        Rect.fromCenter(center: const Offset(0, 0.28), width: 1.68, height: 1.44),
      );
    final leftEar = (Path()
          ..addRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(
                center: const Offset(-0.36, -0.56),
                width: 0.48,
                height: 1.06,
              ),
              const Radius.circular(0.24),
            ),
          ))
        .transform((Matrix4.identity()..rotateZ(-0.14)).storage);
    final rightEar = (Path()
          ..addRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(
                center: const Offset(0.36, -0.56),
                width: 0.48,
                height: 1.06,
              ),
              const Radius.circular(0.24),
            ),
          ))
        .transform((Matrix4.identity()..rotateZ(0.14)).storage);
    return Path.combine(
      PathOperation.union,
      head,
      Path.combine(PathOperation.union, leftEar, rightEar),
    );
  }();

  static final Path bunnyInnerEars = () {
    final innerL = (Path()
          ..addRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(
                center: const Offset(-0.36, -0.54),
                width: 0.22,
                height: 0.68,
              ),
              const Radius.circular(0.11),
            ),
          ))
        .transform((Matrix4.identity()..rotateZ(-0.14)).storage);
    final innerR = (Path()
          ..addRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(
                center: const Offset(0.36, -0.54),
                width: 0.22,
                height: 0.68,
              ),
              const Radius.circular(0.11),
            ),
          ))
        .transform((Matrix4.identity()..rotateZ(0.14)).storage);
    return Path.combine(PathOperation.union, innerL, innerR);
  }();

  static final Path onigiriBody = Path()
    ..moveTo(0, -0.84)
    ..cubicTo(0.26, -0.84, 0.88, 0.14, 0.88, 0.44)
    ..cubicTo(0.88, 0.72, 0.56, 0.74, 0, 0.74)
    ..cubicTo(-0.56, 0.74, -0.88, 0.72, -0.88, 0.44)
    ..cubicTo(-0.88, 0.14, -0.26, -0.84, 0, -0.84)
    ..close();

  static final Path onigiriNori = Path.combine(
    PathOperation.intersect,
    onigiriBody,
    Path()
      ..addRRect(
        RRect.fromRectAndCorners(
          const Rect.fromLTRB(-0.40, 0.28, 0.40, 0.86),
          topLeft: const Radius.circular(0.14),
          topRight: const Radius.circular(0.14),
        ),
      ),
  );

  static final Path berryFruit = Path()
    ..moveTo(0, -0.54)
    ..cubicTo(0.76, -0.60, 0.90, 0.08, 0.22, 0.82)
    ..quadraticBezierTo(0, 1.00, -0.22, 0.82)
    ..cubicTo(-0.90, 0.08, -0.76, -0.60, 0, -0.54)
    ..close();

  static final Path berryLeaves = () {
    final p = Path()
      ..moveTo(-0.52, -0.46)
      ..quadraticBezierTo(-0.28, -0.84, 0, -0.66)
      ..quadraticBezierTo(0.28, -0.84, 0.52, -0.46)
      ..quadraticBezierTo(0.24, -0.32, 0, -0.42)
      ..quadraticBezierTo(-0.24, -0.32, -0.52, -0.46)
      ..close();
    final stem = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTRB(-0.07, -0.92, 0.07, -0.56),
          const Radius.circular(0.06),
        ),
      );
    return Path.combine(PathOperation.union, p, stem);
  }();

  static final Path berrySilhouette = Path.combine(
    PathOperation.union,
    berryFruit,
    berryLeaves,
  );

  static const berrySeeds = <Offset>[
    Offset(-0.34, 0.40),
    Offset(0.34, 0.40),
    Offset(-0.16, 0.64),
    Offset(0.16, 0.64),
    Offset(0, 0.78),
  ];

  static final Path blossomPetals = () {
    final single = Path()
      ..moveTo(0, -0.06)
      ..cubicTo(0.36, -0.26, 0.46, -0.82, 0.17, -0.94)
      ..quadraticBezierTo(0.07, -0.97, 0, -0.81)
      ..quadraticBezierTo(-0.07, -0.97, -0.17, -0.94)
      ..cubicTo(-0.46, -0.82, -0.36, -0.26, 0, -0.06)
      ..close();
    var all = single;
    for (var i = 1; i < 5; i++) {
      final rotated = single.transform(
        (Matrix4.identity()..rotateZ(i * 2 * math.pi / 5)).storage,
      );
      all = Path.combine(PathOperation.union, all, rotated);
    }
    return all;
  }();

  static final Path starBody = () {
    final pts = <Offset>[];
    for (var i = 0; i < 10; i++) {
      final r = i.isEven ? 0.96 : 0.54;
      final a = -math.pi / 2 + i * math.pi / 5;
      pts.add(Offset(math.cos(a) * r, math.sin(a) * r));
    }
    final p = Path();
    for (var i = 0; i < pts.length; i++) {
      final prev = pts[(i - 1 + pts.length) % pts.length];
      final cur = pts[i];
      final next = pts[(i + 1) % pts.length];
      final entry = Offset.lerp(prev, cur, 0.72)!;
      final exit = Offset.lerp(cur, next, 0.28)!;
      if (i == 0) {
        p.moveTo(entry.dx, entry.dy);
      } else {
        p.lineTo(entry.dx, entry.dy);
      }
      p.quadraticBezierTo(cur.dx, cur.dy, exit.dx, exit.dy);
    }
    return p..close();
  }();
}

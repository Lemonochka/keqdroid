import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'expressive.dart';
import 'floating_bar.dart';

// Уведомление Модерна: капля вытекает из края экрана (в письме справа налево из правого),
// растекается в плитку над лентой и смахивается в любой боковой край окна
class LiquidToast {
  const LiquidToast({
    required this.message,
    this.icon,
    this.color,
    this.ink,
    this.duration = const Duration(seconds: 4),
    this.actionLabel,
    this.onAction,
    this.inPlace = false,
  });

  final Widget message;
  final IconData? icon;
  final Color? color;
  final Color? ink;
  final Duration duration;
  final String? actionLabel;
  final VoidCallback? onAction;

  // сменить текст стоящей капли, а не уводить её в край и выпускать заново
  final bool inPlace;

  static final current = ValueNotifier<LiquidToast?>(null);

  // включает главный экран, когда нижняя панель в Модерне, и всегда на ПК
  static bool enabled = false;

  // на ПК отступ кромки, из которой вытекает капля, от края окна; на телефоне null
  static final source = ValueNotifier<double?>(null);

  // следит за полноэкранными страницами поверх боковой панели с первого кадра перехода
  static final NavigatorObserver navigatorObserver = _ToastRouteObserver();

  static void show(LiquidToast toast) => current.value = toast;

  static void hide() => current.value = null;
}

// уведомления приложения: в Модерне капля из края, иначе прежний SnackBar; берётся до await,
// как ScaffoldMessenger.of, после него context может быть уже не тот
class AppSnack {
  AppSnack._(this._messenger, this._theme);

  factory AppSnack.of(BuildContext context) =>
      AppSnack._(ScaffoldMessenger.of(context), Theme.of(context));

  final ScaffoldMessengerState _messenger;
  final ThemeData _theme;

  // replace: итог сменяет стоящее уведомление (загрузку). SnackBar иначе встал бы в очередь за ним
  void showSnackBar(SnackBar bar, {bool replace = false}) {
    if (!LiquidToast.enabled) {
      if (replace) _messenger.hideCurrentSnackBar();
      _messenger.showSnackBar(bar);
      return;
    }
    final color = bar.backgroundColor;
    final action = bar.action;
    LiquidToast.show(
      LiquidToast(
        message: bar.content,
        color: color,
        // значки в цветных уведомлениях покрашены под яркий фон, текст подстраиваем так же
        ink: color == null
            ? null
            : ThemeData.estimateBrightnessForColor(color) == Brightness.dark
            ? Colors.white
            : _theme.colorScheme.surface,
        duration: bar.duration,
        actionLabel: action?.label,
        onAction: action?.onPressed,
        inPlace: replace,
      ),
    );
  }

  void hideCurrent() {
    if (LiquidToast.enabled) {
      LiquidToast.hide();
    } else {
      _messenger.hideCurrentSnackBar();
    }
  }
}

class LiquidToastHost extends StatefulWidget {
  const LiquidToastHost({super.key, required this.child});

  final Widget child;

  @override
  State<LiquidToastHost> createState() => _LiquidToastHostState();
}

class _LiquidToastHostState extends State<LiquidToastHost>
    with TickerProviderStateMixin {
  // вытекает чуть медленнее spatialSlow: 0,35 с были резковаты, теперь около 0,5 с;
  // уходит мягко, без перелёта, как лента
  static const _riseSpring = SpringDescription(
    mass: 1,
    stiffness: 100,
    damping: 2 * 0.85 * 10,
  );
  static const _sinkSpring = SpringDescription(
    mass: 1,
    stiffness: 60,
    damping: 2 * 7.75,
  );
  static const _radius = 22.0;
  static const _goo = 40.0;
  static const _drop = Size(44, 36);

  late final AnimationController _t;
  // сдвиг плитки пальцем по горизонтали: > 0 к своему краю, < 0 к противоположному
  late final AnimationController _pull;
  late final Listenable _motion;
  final ui.FragmentShader? _shader = FloatingBar.newDropShader();
  LiquidToast? _shown;
  // лента на момент показа: спрячет её прокрутка, уведомление не прыгает
  bool _bar = false;
  bool _sinking = false;
  bool _exitToEnd = false;
  double _height = FloatingBar.height;
  Timer? _timer;
  int _generation = 0;
  // растёт, когда капля выходит из края заново: текст прошлой не проступает сквозь новую
  int _appearance = 0;

  @override
  void initState() {
    super.initState();
    _t = AnimationController(vsync: this);
    _pull = AnimationController.unbounded(vsync: this);
    _motion = Listenable.merge([_t, _pull, LiquidToast.source]);
    LiquidToast.current.addListener(_onToast);
  }

  @override
  void dispose() {
    LiquidToast.current.removeListener(_onToast);
    _timer?.cancel();
    _t.dispose();
    _pull.dispose();
    _shader?.dispose();
    super.dispose();
  }

  Future<void> _onToast() async {
    final next = LiquidToast.current.value;
    final generation = ++_generation;
    _timer?.cancel();
    final inPlace =
        next != null && next.inPlace && _shown != null && _t.value > 0;
    if (!inPlace && _shown != null && _t.value > 0) {
      _sinking = true;
      await _sink();
      if (!mounted || generation != _generation) return;
      _sinking = false;
    }
    setState(() {
      _sinking = false;
      _shown = next;
      if (inPlace) return;
      _appearance++;
      _bar = FloatingBar.barOnScreen.value != null && !FloatingBar.hidden.value;
    });
    if (!inPlace) {
      _pull.value = 0;
      _exitToEnd = false;
    }
    if (next == null) return;
    await ExpressiveMotion.springTo(
      _t,
      1,
      spring: _riseSpring,
    ).orCancel.catchError((_) {});
    if (!mounted || generation != _generation) return;
    _arm(next);
  }

  void _arm(LiquidToast toast) {
    _timer?.cancel();
    _timer = Timer(toast.duration, () {
      if (LiquidToast.current.value == toast) LiquidToast.hide();
    });
  }

  Future<void> _sink() => ExpressiveMotion.springTo(
    _t,
    0,
    spring: _sinkSpring,
  ).orCancel.catchError((_) {});

  static double _width(Size screen, double edge) => math.max(
    0.0,
    math.min(screen.width - edge - 2 * FloatingBar.margin, 560.0),
  );

  void _onDragUpdate(DragUpdateDetails d, bool rtl) {
    if (LiquidToast.current.value == null) return;
    _timer?.cancel();
    _pull.value += rtl ? d.delta.dx : -d.delta.dx;
  }

  void _onDragEnd(DragEndDetails d, bool rtl) {
    final toast = LiquidToast.current.value;
    if (toast == null) return;
    final toStart = (rtl ? 1.0 : -1.0) * (d.primaryVelocity ?? 0);
    final toEnd = -toStart;
    // пороги как у Dismissible: бросок от 700 px/с или сдвиг на 0,4 ширины
    final width = _width(
      MediaQuery.sizeOf(context),
      LiquidToast.source.value ?? 0,
    );
    if (toStart >= 700) {
      _exitToEnd = false;
      LiquidToast.hide();
      return;
    }
    if (toEnd >= 700) {
      _exitToEnd = true;
      LiquidToast.hide();
      return;
    }
    if (width > 0 && _pull.value >= 0.4 * width) {
      _exitToEnd = false;
      LiquidToast.hide();
      return;
    }
    if (width > 0 && -_pull.value >= 0.4 * width) {
      _exitToEnd = true;
      LiquidToast.hide();
      return;
    }
    ExpressiveMotion.springTo(
      _pull,
      0,
      spring: _riseSpring,
    ).orCancel.catchError((_) {});
    _arm(toast);
  }

  void _onSize(Size size) {
    if ((size.height - _height).abs() < 0.5) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _height = size.height);
    });
  }

  @override
  Widget build(BuildContext context) {
    final toast = _shown;
    return _HostTickers(
      enabled: TickerMode.valuesOf(context).enabled,
      child: Stack(
        children: [
          widget.child,
          if (toast != null)
            AnimatedBuilder(
              animation: _motion,
              builder: (context, _) => _layout(context, toast),
            ),
        ],
      ),
    );
  }

  Widget _layout(BuildContext context, LiquidToast toast) {
    final mq = MediaQuery.of(context);
    final cs = Theme.of(context).colorScheme;
    final color = toast.color ?? FloatingBar.tileColor(cs);
    final ink = toast.ink ?? cs.onSurface;
    final source = LiquidToast.source.value;
    final edgeAt = source ?? 0;
    final width = _width(mq.size, edgeAt);
    if (width <= 0) return const SizedBox.shrink();
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final restBottom =
        mq.padding.bottom +
        FloatingBar.bottomMargin +
        (_bar ? FloatingBar.height + 12 : 0);
    final centerY = mq.size.height - restBottom - _height / 2;
    final t = _t.value.clamp(0.0, 1.0);
    // капля выходит из-за края, а растекается в плитку уже на лету
    final grow = ((t - 0.2) / 0.8).clamp(0.0, 1.0);
    final size = Size.lerp(
      _drop,
      Size(width, _height),
      Curves.easeOut.transform(grow),
    )!;
    final toEnd = _sinking ? _exitToEnd : _pull.value < 0;
    // на ПК плитка стоит у своей кромки, на телефоне посередине
    final restStart = source == null
        ? (mq.size.width - width) / 2
        : FloatingBar.margin;
    final double start;
    if (_sinking && _exitToEnd) {
      final restEnd = mq.size.width - edgeAt - restStart - width;
      final end =
          mq.size.width +
          _drop.width +
          _goo -
          (restEnd + _drop.width + _goo) * t -
          _pull.value;
      start = end - size.width;
    } else {
      // начало за краем на всю склейку: бугорок у края тает, а не обрывается
      start =
          edgeAt -
          _drop.width -
          _goo +
          (restStart + _drop.width + _goo) * t -
          _pull.value;
    }
    final rect = Rect.fromLTWH(
      rtl ? mq.size.width - start - size.width : start,
      centerY - size.height / 2,
      size.width,
      size.height,
    );
    final pullToEdge = toEnd ? -_pull.value : _pull.value;
    // склейка с краем только в пути: в покое плитка стоит отдельно, а утянутую край ловит
    final goo = math.max(
      _goo * (t / 0.2).clamp(0.0, 1.0) * ((1 - t) / 0.25).clamp(0.0, 1.0),
      pullToEdge.clamp(0.0, _goo),
    );
    final radius = math.min(_radius, size.height / 2);
    final edge = toEnd
        ? (rtl ? (1.0, 0.0, 0.0) : (-1.0, 0.0, -mq.size.width))
        : (rtl ? (-1.0, 0.0, edgeAt - mq.size.width) : (1.0, 0.0, edgeAt));
    final drop = Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: _DropPainter(
                shader: _shader,
                rect: rect,
                color: color,
                radius: radius,
                goo: goo,
                edge: edge,
                dpr: mq.devicePixelRatio,
              ),
            ),
          ),
        ),
        Positioned.fromRect(
          rect: rect,
          child: GestureDetector(
            onHorizontalDragUpdate: (d) => _onDragUpdate(d, rtl),
            onHorizontalDragEnd: (d) => _onDragEnd(d, rtl),
            onHorizontalDragCancel: () => _onDragEnd(DragEndDetails(), rtl),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(radius),
              child: OverflowBox(
                alignment: AlignmentDirectional.centerStart,
                minWidth: width,
                maxWidth: width,
                minHeight: 0,
                maxHeight: double.infinity,
                child: _SizeReporter(
                  onSize: _onSize,
                  child: Material(
                    type: MaterialType.transparency,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: FloatingBar.height,
                      ),
                      child: Opacity(
                        opacity: ((grow - 0.6) / 0.4).clamp(0.0, 1.0),
                        child: AnimatedSwitcher(
                          key: ValueKey(_appearance),
                          duration: ExpressiveMotion.durationDefault,
                          // старый текст гаснет до того, как проявится новый: внахлёст строки читались кашей
                          transitionBuilder: (child, animation) =>
                              FadeTransition(
                                opacity: CurvedAnimation(
                                  parent: animation,
                                  curve: const Interval(0.5, 1),
                                ),
                                child: child,
                              ),
                          layoutBuilder: (current, previous) => Stack(
                            alignment: AlignmentDirectional.centerStart,
                            children: [...previous, ?current],
                          ),
                          child: KeyedSubtree(
                            key: ObjectKey(toast),
                            child: _content(context, toast, ink),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
    if (edgeAt <= 0) return drop;
    // панель рисует себя сама: капля и текст только снаружи её кромки
    return ClipRect(clipper: _BeyondEdge(edgeAt, rtl), child: drop);
  }

  Widget _content(BuildContext context, LiquidToast toast, Color ink) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      child: Row(
        children: [
          if (toast.icon != null) ...[
            Icon(toast.icon, size: 22, color: ink),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: DefaultTextStyle.merge(
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: ink),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              child: IconTheme.merge(
                data: IconThemeData(color: ink),
                child: toast.message,
              ),
            ),
          ),
          if (toast.actionLabel != null)
            TextButton(
              onPressed: () {
                toast.onAction?.call();
                LiquidToast.hide();
              },
              style: TextButton.styleFrom(foregroundColor: ink),
              child: Text(toast.actionLabel!),
            ),
        ],
      ),
    );
  }
}

class _BeyondEdge extends CustomClipper<Rect> {
  const _BeyondEdge(this.edge, this.rtl);

  final double edge;
  final bool rtl;

  @override
  Rect getClip(Size size) => rtl
      ? Rect.fromLTRB(0, 0, size.width - edge, size.height)
      : Rect.fromLTRB(edge, 0, size.width, size.height);

  @override
  bool shouldReclip(_BeyondEdge old) => old.edge != edge || old.rtl != rtl;
}

class _HostTickers extends InheritedWidget {
  const _HostTickers({required this.enabled, required super.child});

  final bool enabled;

  @override
  bool updateShouldNotify(_HostTickers old) => old.enabled != enabled;
}

class _ToastRouteObserver extends NavigatorObserver {
  final Set<Route<dynamic>> _covering = {};
  final ValueNotifier<int> depth = ValueNotifier<int>(0);

  static bool _coversPanel(Route<dynamic>? route) =>
      route is ModalRoute && route.opaque && !route.isFirst;

  void _sync() {
    _covering.removeWhere((r) => r.navigator == null);
    depth.value = _covering.length;
  }

  void _clear() {
    if (_covering.isEmpty) return;
    _covering.clear();
    depth.value = 0;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_coversPanel(route)) {
      _covering.add(route);
      _sync();
    }
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute != null) _covering.remove(oldRoute);
    if (_coversPanel(newRoute)) _covering.add(newRoute!);
    _sync();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_covering.remove(route)) _sync();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (!_covering.contains(route)) return;
    final anim = route is ModalRoute ? route.animation : null;
    if (anim != null && anim.status != AnimationStatus.dismissed) {
      late final AnimationStatusListener listener;
      void finish() {
        anim.removeStatusListener(listener);
        if (_covering.remove(route)) _sync();
      }

      listener = (status) {
        if (status == AnimationStatus.dismissed) finish();
      };
      anim.addStatusListener(listener);
      unawaited((route as ModalRoute).completed.whenComplete(finish));
      return;
    }
    _covering.remove(route);
    _sync();
  }
}

// Кромка, из которой капля вытекает на ПК, это боковая панель. Полноэкранная страница поверх
// скрывает панель (в том числе fullscreenDialog и страницы над шторками), тогда капля идёт из края окна
class LiquidToastSource extends StatefulWidget {
  const LiquidToastSource({super.key, required this.child});

  final Widget child;

  @override
  State<LiquidToastSource> createState() => _LiquidToastSourceState();
}

class _LiquidToastSourceState extends State<LiquidToastSource> {
  Animation<double>? _cover;
  double _width = 0;
  bool _coveredByOverlay = false;
  bool _scheduled = false;

  _ToastRouteObserver get _observer =>
      LiquidToast.navigatorObserver as _ToastRouteObserver;

  @override
  void initState() {
    super.initState();
    _observer.depth.addListener(_publish);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cover = ModalRoute.of(context)?.secondaryAnimation;
    final hostTickers =
        context.dependOnInheritedWidgetOfExactType<_HostTickers>()?.enabled ??
        true;
    final coveredByOverlay =
        hostTickers && !TickerMode.valuesOf(context).enabled;
    final changed = cover != _cover || coveredByOverlay != _coveredByOverlay;
    if (!changed) return;
    if (cover != _cover) {
      _cover?.removeListener(_publish);
      _cover = cover?..addListener(_publish);
    }
    _coveredByOverlay = coveredByOverlay;
    _publish();
  }

  @override
  void dispose() {
    _observer.depth.removeListener(_publish);
    _observer._clear();
    _cover?.removeListener(_publish);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => LiquidToast.source.value = null,
    );
    super.dispose();
  }

  // из раскладки и сборки уведомление трогать нельзя, только после кадра
  void _publish() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      final covered =
          _coveredByOverlay ||
          _observer.depth.value > 0 ||
          (_cover?.value ?? 0) > 0;
      LiquidToast.source.value = covered ? 0 : _width;
    });
  }

  @override
  Widget build(BuildContext context) => _SizeReporter(
    onSize: (size) {
      if (size.width == _width) return;
      _width = size.width;
      _publish();
    },
    child: widget.child,
  );
}

class _SizeReporter extends SingleChildRenderObjectWidget {
  const _SizeReporter({required this.onSize, required super.child});

  final ValueChanged<Size> onSize;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSizeReporter(onSize);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSizeReporter renderObject,
  ) {
    renderObject.onSize = onSize;
  }
}

class _RenderSizeReporter extends RenderProxyBox {
  _RenderSizeReporter(this.onSize);

  ValueChanged<Size> onSize;

  @override
  void performLayout() {
    super.performLayout();
    onSize(size);
  }
}

class _DropPainter extends CustomPainter {
  _DropPainter({
    required this.shader,
    required this.rect,
    required this.color,
    required this.radius,
    required this.goo,
    required this.edge,
    required this.dpr,
  });

  final ui.FragmentShader? shader;
  final Rect rect;
  final Color color;
  final double radius;
  final double goo;
  final (double, double, double) edge;
  final double dpr;

  @override
  void paint(Canvas canvas, Size size) {
    final shader = this.shader;
    if (shader == null) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(radius)),
        Paint()..color = color,
      );
      return;
    }
    var i = 0;
    for (final v in [
      size.width,
      size.height,
      dpr,
      rect.left,
      rect.top,
      rect.right,
      rect.bottom,
      radius,
      edge.$1,
      edge.$2,
      edge.$3,
      goo,
      color.r,
      color.g,
      color.b,
      color.a,
    ]) {
      shader.setFloat(i++, v);
    }
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(_DropPainter old) =>
      old.rect != rect ||
      old.color != color ||
      old.radius != radius ||
      old.goo != goo ||
      old.edge != edge ||
      old.dpr != dpr ||
      old.shader != shader;
}

import 'dart:async';
import 'dart:math' as math;

import 'package:androidx_graphics_shapes/material_shapes.dart';
import 'package:androidx_graphics_shapes/shapes.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../../models/server_group.dart';
import '../../models/subscription.dart';
import '../../models/subscription_card_theme.dart';
import '../../providers/providers.dart';
import '../../screens/subscriptions_tab.dart'
    show showSubscriptionCardLookSheet, showSubscriptionEditSheet;
import '../../shared/ui/server_group_anchors.dart';
import '../../shared/ui/steady_baseline.dart';
import '../../shared/ui/expressive.dart';
import '../../tunnel/tunnel_state.dart';
import 'quick_jump_context_menu.dart';

// быстрый переход каруселью M3 (hero по центру): большая обложка группы, на которой стоит список,
// и края соседних сверху и снизу; карусель едет за прокруткой списка
class SidebarGroupNav extends ConsumerStatefulWidget {
  const SidebarGroupNav({
    super.key,
    required this.labels,
    required this.onOpenServers,
  });

  // подписи гаснут вместе со сворачиванием панели
  final double labels;

  final VoidCallback onOpenServers;

  @override
  ConsumerState<SidebarGroupNav> createState() => _SidebarGroupNavState();
}

typedef _CoverSwap = ({
  String firstKey,
  Rect firstFrom,
  Rect firstFallbackTo,
  String secondKey,
  Rect secondFrom,
  Rect secondFallbackTo,
  String topKey,
});

class _SidebarGroupNavState extends ConsumerState<SidebarGroupNav>
    with TickerProviderStateMixin {
  static const _weights = [1, 6, 1];
  static final _wheelSpring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 160,
    ratio: 1,
  );
  static final _wheelOmega = math.sqrt(
    _wheelSpring.stiffness / _wheelSpring.mass,
  );

  static double _unitFor(double viewportDimension) =>
      viewportDimension * _weights.first / _weights.reduce((a, b) => a + b);

  late final _carousel = _CoverController(onDragEnd: _onDragEnd);
  AnimationController? _swapCtrl;
  final GlobalKey _carouselStackKey = GlobalKey();
  final Map<String, RenderBox> _slotBoxes = {};
  _CoverSwap? _swap;
  bool _suppressGroupFollow = false;
  List<ServerGroupRef> _groups = const [];
  int? _groupsTopology;
  List<Subscription>? _groupsSubs;
  int _shown = 0;
  TapUpDetails? _release;
  ({String key, TapUpDetails tap})? _firstClick;
  Timer? _clickTimeout;

  @override
  void initState() {
    super.initState();
    ServerGroupAnchors.instance.currentGroup.addListener(_onGroupChanged);
  }

  @override
  void dispose() {
    ServerGroupAnchors.instance.currentGroup.removeListener(_onGroupChanged);
    _settle?.cancel();
    _clickTimeout?.cancel();
    _swapCtrl?.dispose();
    _carousel.dispose();
    super.dispose();
  }

  void _clearSwap() {
    if (_swap == null) return;
    _swapCtrl?.stop();
    setState(() => _swap = null);
  }

  Rect? _liveSlotRect(String key) {
    final stackBox =
        _carouselStackKey.currentContext?.findRenderObject() as RenderBox?;
    final itemBox = _slotBoxes[key];
    if (stackBox == null ||
        itemBox == null ||
        !stackBox.attached ||
        !itemBox.attached ||
        !stackBox.hasSize ||
        !itemBox.hasSize) {
      return null;
    }
    return itemBox.localToGlobal(Offset.zero, ancestor: stackBox) &
        itemBox.size;
  }

  Rect _fallbackSlotRect(int groupIdx) {
    final stackBox =
        _carouselStackKey.currentContext?.findRenderObject() as RenderBox?;
    final w = stackBox?.hasSize == true ? stackBox!.size.width : 220.0;
    final h = stackBox?.hasSize == true ? stackBox!.size.height : 240.0;
    final stripH = math.max(8.0, _unitFor(h) - 8.0);
    final top = groupIdx < _shown ? -stripH - 4.0 : h + 4.0;
    return Rect.fromLTWH(0, top, w, stripH);
  }

  bool get _carouselAtShown {
    if (_target != _shown) return false;
    if (!_carousel.hasClients) return true;
    final position = _carousel.position;
    if (!position.hasPixels || !position.hasViewportDimension) return true;
    if (position.isScrollingNotifier.value) return true;
    return (position.pixels - _unit(position) * _shown).abs() < 0.5;
  }

  void _onGroupChanged() {
    if (_suppressGroupFollow) return;
    if (!_dragging && _jumps == 0 && _settlingDrag) {
      _settlingDrag = false;
      _carousel.snapTarget = null;
    }
    _follow();
  }

  void _follow() {
    final key = ServerGroupAnchors.instance.currentGroup.value;
    final i = _groups.indexWhere((g) => g.key == key);
    // пока колесо крутят или обложки меняются местами, список не тянет карусель назад
    if (i < 0 ||
        _settle != null ||
        _dragging ||
        _settlingDrag ||
        _jumps > 0 ||
        _swap != null) {
      return;
    }
    if (i == _shown && _carouselAtShown) return;
    _go(i);
  }

  // список едет к группе анимацией через промежуточные, и карусель откатывалась за ним:
  // пролистанная обложка вспухала и сжималась
  int _jumps = 0;

  void _go(int i) {
    _shown = i;
    _target = i;
    _springTo(i);
  }

  // onDoubleTap задержал бы одиночный переход до истечения kDoubleTapTimeout
  void _clickCover(int i) {
    final tap = _release;
    _release = null;
    final first = _firstClick;
    _clearClick();
    final sub = _groups[i].subscription;
    if (tap != null && sub != null) {
      if (first != null &&
          first.key == sub.id &&
          first.tap.kind == tap.kind &&
          (first.tap.globalPosition - tap.globalPosition).distance <=
              kDoubleTapTouchSlop) {
        ref
            .read(collapsedServerGroupsProvider.notifier)
            .update((m) => {...m, sub.id: !(m[sub.id] ?? false)});
        return;
      }
      _firstClick = (key: sub.id, tap: tap);
      _clickTimeout = Timer(kDoubleTapTimeout, _clearClick);
    }
    _open(i);
  }

  void _clearClick() {
    _clickTimeout?.cancel();
    _firstClick = null;
  }

  // moveCarousel: false, когда карусель уже едет туда сама (колесо, тяга)
  void _open(int i, {bool moveCarousel = true}) {
    _clearSwap();
    final key = _groups[i].key;
    _settle?.cancel();
    _settle = null;
    _wheel = 0;
    _dragging = false;
    _settlingDrag = false;
    _carousel.fromDrag = false;
    _carousel.snapTarget = null;
    widget.onOpenServers();
    if (moveCarousel) {
      _go(i);
    } else {
      _shown = i;
      _target = i;
    }
    final before = ServerGroupAnchors.instance.currentGroup.value;
    // сразу, а не в кадре прыжка: пересборка до него сверяла карусель со старой группой списка
    _jumps++;
    // список мог ещё ни разу не строиться, прыгаем после кадра, когда якоря на месте
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      var groupMoved = false;
      void markMoved() => groupMoved = true;
      ServerGroupAnchors.instance.currentGroup.addListener(markMoved);

      void finishJump() {
        ServerGroupAnchors.instance.currentGroup.removeListener(markMoved);
        _jumps--;
        // прыжок перебили прокруткой списка: карусель встаёт туда, где он остановился
        if (mounted &&
            (groupMoved ||
                ServerGroupAnchors.instance.currentGroup.value != before ||
                !_carouselAtShown)) {
          _follow();
        }
      }

      try {
        await ServerGroupAnchors.instance.jumpTo(key);
      } finally {
        final phase = SchedulerBinding.instance.schedulerPhase;
        if (phase == SchedulerPhase.transientCallbacks ||
            phase == SchedulerPhase.midFrameMicrotasks ||
            phase == SchedulerPhase.persistentCallbacks) {
          WidgetsBinding.instance.addPostFrameCallback((_) => finishJump());
        } else {
          finishJump();
        }
      }
    });
    // на уже открытой вкладке кадр никто не просит, и после тяги список ждал движения мыши
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  double _wheel = 0;
  int _target = 0;
  Timer? _settle;
  bool _dragging = false;
  bool _settlingDrag = false;

  // Своя прокрутка карусели после каждого щелчка доводилась до ближайшей обложки и дёргалась туда-обратно.
  // Щелчок (в Windows 100 пикселей при трёх строках) делает шаг сразу, без ожидания анимации,
  // а список догоняет один раз, когда колесо остановилось
  void _onWheel(PointerSignalEvent event) {
    _clearClick();
    if (event is! PointerScrollEvent) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (event) {
      final dy = (event as PointerScrollEvent).scrollDelta.dy;
      if (dy == 0) return;
      if (_wheel.sign != dy.sign) _wheel = 0;
      _wheel += dy;
      if (_wheel.abs() < 40) return;
      _clearSwap();
      // после тяги прежняя цель колеса устарела: шаг от той обложки, где карусель сейчас
      if ((_dragging || _settlingDrag) && _carousel.hasClients) {
        final position = _carousel.position;
        final unit = _unit(position);
        _target =
            (_carousel.snapTarget ??
                    (unit > 0 ? (position.pixels / unit).round() : 0))
                .clamp(0, _groups.length - 1);
        _dragging = false;
        _settlingDrag = false;
        _carousel.fromDrag = false;
        _carousel.snapTarget = null;
      }
      final next = (_target + (_wheel > 0 ? 1 : -1)).clamp(
        0,
        _groups.length - 1,
      );
      _wheel = 0;
      if (next == _target) return;
      _target = next;
      _springTo(next);
      _settle?.cancel();
      _settle = Timer(const Duration(milliseconds: 260), () {
        _settle = null;
        if (!mounted || _groups.length < 2) return;
        final target = _target.clamp(0, _groups.length - 1);
        if (target != _shown) {
          _open(target, moveCarousel: false);
        } else if (!_carouselAtShown) {
          _springTo(target);
        }
      });
    });
  }

  _SpringActivity? _spring;

  double _unit(ScrollPosition position) => _unitFor(position.viewportDimension);

  void _onDragEnd(int index, double velocity) {
    _dragging = false;
    _settlingDrag = true;
    _target = index;
    scheduleMicrotask(() {
      if (!mounted || !_settlingDrag || !_carousel.hasClients) return;
      final position = _carousel.position;
      if (!position.hasPixels || !position.hasViewportDimension) return;
      if ((_unit(position) * index - position.pixels).abs() == 0) return;
      _springTo(index, velocity: velocity);
    });
  }

  // с каждым щелчком пружина подхватывает текущую скорость: animateToItem начинал с места,
  // и пролистанная обложка на торможении успевала вспухнуть и сжаться обратно
  void _springTo(int index, {double? velocity}) {
    if (!_carousel.hasClients || _groups.isEmpty) return;
    final position = _carousel.position;
    if (position is! ScrollPositionWithSingleContext) return;
    final clampedIndex = index.clamp(0, _groups.length - 1);
    // пока нижние обложки за кадром, maxScrollExtent у карусели занижен и резал бы шаг к последней
    final target = _unit(position) * clampedIndex;
    final d = target - position.pixels;
    final rawV = velocity ?? _spring?.velocity ?? 0;
    final maxV = _wheelOmega * d;
    final clampedV = d >= 0 ? math.min(rawV, maxV) : math.max(rawV, maxV);
    final activity = _SpringActivity(
      position,
      ScrollSpringSimulation(
        _wheelSpring,
        position.pixels,
        target,
        clampedV,
        tolerance: position.physics.toleranceFor(position),
      ),
      position.context.vsync,
      from: velocity == null ? _spring?.frame : null,
      onDisposed: (a) {
        if (identical(_spring, a)) _spring = null;
      },
    );
    _spring = activity;
    position.beginActivity(activity);
  }

  void _showSubscriptionMenu(int groupIndex, Offset globalPosition) {
    _clearClick();
    if (groupIndex < 0 || groupIndex >= _groups.length) return;
    final sub = _groups[groupIndex].subscription;
    if (sub == null) return;
    unawaited(
      showQuickJumpContextMenu(
        context,
        globalPosition: globalPosition,
        subscriptionId: sub.id,
        fallbackSubscription: sub,
        onOpenLook: (current) {
          if (!mounted) return;
          unawaited(showSubscriptionCardLookSheet(context, current));
        },
        onEditSubscription: (current) {
          if (!mounted) return;
          showSubscriptionEditSheet(context, ref, current);
        },
        onMove: _moveSubscription,
      ),
    );
  }

  void _moveSubscription(Subscription sub, int delta) {
    if (!mounted) return;
    final locked =
        ref.read(settingsNotifierProvider).value?.subscriptionsOrderLocked ??
        false;
    if (locked) return;
    final oldGroupIdx = _groups.indexWhere((g) => g.key == sub.id);
    if (oldGroupIdx < 0) return;
    final neighborGroupIdx = oldGroupIdx + delta;
    if (neighborGroupIdx < 0 || neighborGroupIdx >= _groups.length) return;
    final neighborSub = _groups[neighborGroupIdx].subscription;
    if (neighborSub == null) return;

    _settle?.cancel();
    _settle = null;
    _wheel = 0;
    _dragging = false;
    _settlingDrag = false;
    _carousel.fromDrag = false;
    _carousel.snapTarget = null;
    _target = _shown;

    final firstRect = _liveSlotRect(sub.id) ?? _fallbackSlotRect(oldGroupIdx);
    final secondRect =
        _liveSlotRect(neighborSub.id) ?? _fallbackSlotRect(neighborGroupIdx);
    final animate = !MediaQuery.disableAnimationsOf(context);

    final cur = ServerGroupAnchors.instance.currentGroup.value;
    if (cur == sub.id || cur == neighborSub.id) {
      _suppressGroupFollow = true;
      try {
        ServerGroupAnchors.instance.currentGroup.value = cur == sub.id
            ? neighborSub.id
            : sub.id;
      } finally {
        _suppressGroupFollow = false;
      }
    }

    if (animate) {
      final topKey = secondRect.height <= firstRect.height
          ? neighborSub.id
          : sub.id;
      final ctrl = _swapCtrl ??= AnimationController.unbounded(vsync: this);
      ctrl.stop();
      ctrl.value = 0.0;
      _swap = (
        firstKey: sub.id,
        firstFrom: firstRect,
        firstFallbackTo: secondRect,
        secondKey: neighborSub.id,
        secondFrom: secondRect,
        secondFallbackTo: firstRect,
        topKey: topKey,
      );
      ExpressiveMotion.springTo(
        ctrl,
        1.0,
        spring: ExpressiveMotion.spatialDefault,
        snapToEnd: true,
      ).whenComplete(() {
        if (!mounted) return;
        setState(() => _swap = null);
        _follow();
      });
    } else {
      _swapCtrl?.stop();
      _swap = null;
    }

    unawaited(
      ref.read(subscriptionsProvider.notifier).swap(sub.id, neighborSub.id),
    );
  }

  // высота карусели известна только после раскладки: до неё надпись не знала, куда опуститься
  double? _viewport;

  bool _onMetrics(ScrollMetricsNotification n) {
    if (n.depth == 0 && n.metrics.viewportDimension != _viewport) {
      setState(() => _viewport = n.metrics.viewportDimension);
    }
    return false;
  }

  // мышкой карусель тянут как пальцем: где осела, туда и список
  bool _onCarouselScroll(ScrollNotification n) {
    if (n.depth != 0) return false;
    if ((n is ScrollStartNotification && n.dragDetails != null) ||
        (n is ScrollUpdateNotification &&
            !_dragging &&
            n.dragDetails != null)) {
      _clearSwap();
      _dragging = true;
      _settlingDrag = false;
      _carousel.fromDrag = true;
      _carousel.snapTarget = null;
      // иначе щелчок колеса перед тягой уводил список к своей цели, а карусель оставалась, где её бросили
      _settle?.cancel();
      _settle = null;
      _wheel = 0;
    }
    if (n is ScrollEndNotification &&
        (_dragging || _settlingDrag || _settle != null)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_carousel.hasClients || _groups.length < 2) return;
        final position = _carousel.position;
        if (position.isScrollingNotifier.value) return;
        final unit = _unit(position);
        final i = (unit > 0 ? (position.pixels / unit).round() : 0).clamp(
          0,
          _groups.length - 1,
        );
        if (_dragging || _settlingDrag) {
          _dragging = false;
          _settlingDrag = false;
          _carousel.fromDrag = false;
          _carousel.snapTarget = null;
        } else if (_settle != null && _spring == null) {
          if (i == _target) return;
          _settle?.cancel();
          _settle = null;
          _wheel = 0;
        } else {
          return;
        }
        _target = i;
        if (i != _shown) {
          _open(i, moveCarousel: false);
        } else {
          _follow();
        }
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final topology = ref.watch(serversProvider.select((s) => s.topology));
    final subs = ref.watch(subscriptionsProvider).value ?? const [];
    final connected = ref.watch(
      vpnStateProvider.select((a) => a.value?.status == VpnStatus.connected),
    );
    final activeGroupKey = connected
        ? ref.watch(
            serversProvider.select((s) {
              final active = s.activeServer;
              if (active == null) return null;
              if (active.protocol == 'chain') return kChainsServerGroupKey;
              return active.subscriptionId ?? kManualServerGroupKey;
            }),
          )
        : null;

    if (topology != _groupsTopology || !identical(subs, _groupsSubs)) {
      _groups = buildServerGroups(
        servers: ref.read(serversProvider).servers,
        subscriptions: subs,
      );
      _groupsTopology = topology;
      _groupsSubs = subs;
    }
    _carousel.count = _groups.length;
    if (_groups.length < 2) return const SizedBox.shrink();
    if (_shown >= _groups.length) _shown = _groups.length - 1;
    if (_target >= _groups.length) _target = _groups.length - 1;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _follow();
    });

    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final labels = widget.labels.clamp(0.0, 1.0);

    return LayoutBuilder(
      builder: (context, outer) {
        final column = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (labels > 0.01 && outer.maxHeight >= 40)
              // над первой группой пустой край под предыдущую: надпись опускается к обложке
              AnimatedBuilder(
                animation: _carousel,
                builder: (context, child) {
                  var shift = 0.0;
                  if (_carousel.hasClients &&
                      _carousel.position.hasContentDimensions) {
                    final unit = _unit(_carousel.position);
                    if (unit > 0) {
                      shift =
                          unit *
                          (1 -
                              (_carousel.position.pixels / unit).clamp(
                                0.0,
                                1.0,
                              ));
                    }
                  }
                  return Transform.translate(
                    offset: Offset(0, shift),
                    child: child,
                  );
                },
                child: ClipRect(
                  child: Align(
                    alignment: AlignmentDirectional.topStart,
                    heightFactor: labels,
                    child: Opacity(
                      opacity: labels,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(
                          12,
                          0,
                          12,
                          8,
                        ),
                        child: Text(
                          l10n.sidebarJumpTitle,
                          maxLines: 1,
                          softWrap: false,
                          style: Theme.of(context).textTheme.labelMedium
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final heroWidth = box.maxWidth;
                  final heroHeight = math.max(
                    0.0,
                    box.maxHeight *
                            _weights[1] /
                            _weights.reduce((a, b) => a + b) -
                        8,
                  );
                  // в узкой полоске стандартный InkWell брал радиус волны под её высоту, и на выросшей
                  // обложке волна замирала кругом посередине, не доставая до углов
                  final splashRadius =
                      0.5 *
                      math.sqrt(
                        heroWidth * heroWidth + heroHeight * heroHeight,
                      );
                  final overlayColor = WidgetStateProperty.resolveWith((
                    states,
                  ) {
                    if (states.contains(WidgetState.pressed) ||
                        states.contains(WidgetState.focused)) {
                      return scheme.onSurface.withValues(alpha: 0.1);
                    }
                    if (states.contains(WidgetState.hovered)) {
                      return scheme.onSurface.withValues(alpha: 0.08);
                    }
                    return null;
                  });
                  final activeSwap = _swap;
                  final swappingKeys = activeSwap == null
                      ? const <String>{}
                      : {activeSwap.firstKey, activeSwap.secondKey};
                  return NotificationListener<ScrollMetricsNotification>(
                    onNotification: _onMetrics,
                    child: NotificationListener<ScrollNotification>(
                      onNotification: _onCarouselScroll,
                      child: Stack(
                        key: _carouselStackKey,
                        fit: StackFit.expand,
                        children: [
                          ScrollConfiguration(
                            behavior: ScrollConfiguration.of(context).copyWith(
                              // полоса прокрутки, которую Flutter на ПК ставит сам, у карусели елозила сбоку
                              scrollbars: false,
                              physics: const ClampingScrollPhysics(),
                              dragDevices: const {
                                PointerDeviceKind.touch,
                                PointerDeviceKind.stylus,
                                PointerDeviceKind.invertedStylus,
                                PointerDeviceKind.trackpad,
                                PointerDeviceKind.mouse,
                              },
                            ),
                            child: _RelayoutAfterRebuild(
                              child: CarouselView.weighted(
                                controller: _carousel,
                                scrollDirection: Axis.vertical,
                                // при [6, 1] последняя группа во Flutter 3.44 не становится большой, прокрутка упирается в конец;
                                // по кругу не крутим: список не круговой, и прыжок с последней на первую путал
                                flexWeights: _weights,
                                itemSnapping: true,
                                enableSplash: false,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 4,
                                ),
                                backgroundColor: activeSwap == null
                                    ? scheme.surfaceContainerHigh
                                    : Colors.transparent,
                                // картинка и затемнение сглаживались по краю каждое само, и край светился полоской;
                                // сперва слой, потом скругление, а фон обложки шире её на 1 dp
                                itemClipBehavior: Clip.antiAliasWithSaveLayer,
                                children: [
                                  for (var i = 0; i < _groups.length; i++)
                                    _SlotBoxTracker(
                                      key: ValueKey(_groups[i].key),
                                      groupKey: _groups[i].key,
                                      boxes: _slotBoxes,
                                      child:
                                          swappingKeys.contains(_groups[i].key)
                                          ? const SizedBox.expand()
                                          : Stack(
                                              fit: StackFit.expand,
                                              children: [
                                                _UnsnappedCover(
                                                  motion: _carousel,
                                                  child: _GroupCover(
                                                    group: _groups[i],
                                                    title: _titleFor(
                                                      _groups[i],
                                                      l10n,
                                                    ),
                                                    labels: labels,
                                                    through:
                                                        connected &&
                                                        _groups[i].key ==
                                                            activeGroupKey,
                                                  ),
                                                ),
                                                Material(
                                                  type:
                                                      MaterialType.transparency,
                                                  child: InkWell(
                                                    radius: splashRadius,
                                                    overlayColor: overlayColor,
                                                    onTapUp: (tap) =>
                                                        _release = tap,
                                                    onTap: () => _clickCover(i),
                                                    onTapCancel: _clearClick,
                                                    onSecondaryTapUp:
                                                        _groups[i]
                                                                .subscription ==
                                                            null
                                                        ? null
                                                        : (
                                                            details,
                                                          ) => _showSubscriptionMenu(
                                                            i,
                                                            details
                                                                .globalPosition,
                                                          ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          if (activeSwap != null && _swapCtrl != null)
                            Positioned.fill(
                              child: ClipRect(
                                child: AnimatedBuilder(
                                  animation: _swapCtrl!,
                                  builder: (context, _) => _buildSwapOverlay(
                                    swap: activeSwap,
                                    ctrl: _swapCtrl!,
                                    scheme: scheme,
                                    l10n: l10n,
                                    labels: labels,
                                    connected: connected,
                                    activeGroupKey: activeGroupKey,
                                  ),
                                ),
                              ),
                            ),
                          // колесо забираем поверх карусели, раньше её Scrollable: тянуть и нажимать
                          // сквозь этот слой можно, у Flutter прокрутка колесом и тяга разрешаются вместе
                          Positioned.fill(
                            child: Listener(
                              behavior: HitTestBehavior.translucent,
                              onPointerSignal: _onWheel,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        );

        // под последней группой та же пустая доля, что над первой: там её занимает надпись,
        // здесь вся стопка садится на дно панели
        return ClipRect(
          child: AnimatedBuilder(
            animation: _carousel,
            builder: (context, child) {
              var sink = 0.0;
              if (_carousel.hasClients &&
                  _carousel.position.hasContentDimensions) {
                final position = _carousel.position;
                final unit = _unit(position);
                if (unit > 0) {
                  final end = unit * (_groups.length - 1);
                  final left = (end - position.pixels) / unit;
                  sink = unit * (1 - left.clamp(0.0, 1.0));
                }
              }
              return Transform.translate(offset: Offset(0, sink), child: child);
            },
            child: column,
          ),
        );
      },
    );
  }

  Widget _buildSwapOverlay({
    required _CoverSwap swap,
    required AnimationController ctrl,
    required ColorScheme scheme,
    required AppLocalizations l10n,
    required double labels,
    required bool connected,
    required String? activeGroupKey,
  }) {
    final t = ctrl.value;
    ServerGroupRef? firstGroup;
    ServerGroupRef? secondGroup;
    for (final g in _groups) {
      if (g.key == swap.firstKey) firstGroup = g;
      if (g.key == swap.secondKey) secondGroup = g;
    }
    final firstTo =
        (t == 0 ? null : _liveSlotRect(swap.firstKey)) ?? swap.firstFallbackTo;
    final secondTo =
        (t == 0 ? null : _liveSlotRect(swap.secondKey)) ??
        swap.secondFallbackTo;
    final firstRect = _lerpSafeRect(swap.firstFrom, firstTo, t);
    final secondRect = _lerpSafeRect(swap.secondFrom, secondTo, t);
    final lift = 6.0 * math.sin(math.pi * t.clamp(0.0, 1.0));

    Widget card(ServerGroupRef group, Rect rect, {required bool onTop}) =>
        Positioned(
          key: ValueKey('swap-${group.key}'),
          left: rect.left,
          top: rect.top,
          width: rect.width,
          height: rect.height,
          child: IgnorePointer(
            child: Material(
              clipBehavior: Clip.antiAliasWithSaveLayer,
              color: scheme.surfaceContainerHigh,
              elevation: onTop ? lift : 0,
              shadowColor: Colors.black.withValues(alpha: 0.35),
              shape: const RoundedRectangleBorder(
                borderRadius: BorderRadius.all(Radius.circular(28)),
              ),
              child: _UnsnappedCover(
                motion: ctrl,
                child: _GroupCover(
                  group: group,
                  title: _titleFor(group, l10n),
                  labels: labels,
                  through: connected && group.key == activeGroupKey,
                ),
              ),
            ),
          ),
        );

    final firstOnTop = swap.topKey == swap.firstKey;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (!firstOnTop && firstGroup != null)
          card(firstGroup, firstRect, onTop: false),
        if (firstOnTop && secondGroup != null)
          card(secondGroup, secondRect, onTop: false),
        if (firstOnTop && firstGroup != null)
          card(firstGroup, firstRect, onTop: true),
        if (!firstOnTop && secondGroup != null)
          card(secondGroup, secondRect, onTop: true),
      ],
    );
  }

  static Rect _lerpSafeRect(Rect a, Rect b, double t) {
    final left = a.left + (b.left - a.left) * t;
    final top = a.top + (b.top - a.top) * t;
    final width = math.max(0.0, a.width + (b.width - a.width) * t);
    final height = math.max(0.0, a.height + (b.height - a.height) * t);
    return Rect.fromLTWH(left, top, width, height);
  }

  static String _titleFor(ServerGroupRef group, AppLocalizations l10n) =>
      switch (group.kind) {
        ServerGroupKind.chains => l10n.chainGroupTitle,
        ServerGroupKind.manual => l10n.serversManualGroup,
        ServerGroupKind.subscription =>
          group.subscriptionName.isEmpty
              ? l10n.serversManualGroup
              : group.subscriptionName,
      };
}

class _GroupCover extends StatelessWidget {
  const _GroupCover({
    required this.group,
    required this.title,
    required this.labels,
    required this.through,
  });

  final ServerGroupRef group;
  final String title;
  final double labels;
  // подключено через сервер из этой группы
  final bool through;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final themeId = group.subscription?.cardThemeId ?? '';
    final theme = themeId.isEmpty ? null : resolveCardTheme(themeId);
    final picture = theme != null && !theme.isPlain;
    final colors = _coverColors(scheme, group);
    final onCover = picture ? Colors.white : colors.on;
    final count = group.servers.length;
    final titleStyle = textTheme
        .emphasized(textTheme.titleSmall)
        ?.copyWith(color: onCover);
    final line =
        MediaQuery.textScalerOf(context).scale(titleStyle?.fontSize ?? 14) *
        (titleStyle?.height ?? 20 / 14);

    return Semantics(
      label: '$title, $count',
      child: LayoutBuilder(
        builder: (context, box) {
          // на узкой обложке подпись посередине, на большой у нижнего края
          final bottom = math.min(14.0, (box.maxHeight - line) / 2);
          final text = labels * ((box.maxHeight - line) / 12).clamp(0.0, 1.0);
          return Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                left: -1,
                top: -1,
                right: -1,
                bottom: -1,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (picture) ...[
                      ColoredBox(color: scheme.surfaceContainerHigh),
                      // обложка не сжимается вместе с элементом, а обрезается: так в спеке
                      OverflowBox(
                        maxHeight: math.max(box.maxHeight + 2, 320),
                        child: theme.background(context, veil: CardVeil.medium),
                      ),
                    ] else
                      CustomPaint(
                        painter: _DefaultCoverPainter(
                          seed: _stableHash(group.key),
                          kind: group.kind,
                          colors: colors,
                        ),
                      ),
                    if (picture)
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.center,
                            end: Alignment.bottomCenter,
                            colors: [Color(0x00000000), Color(0x8C000000)],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (text > 0.01)
                PositionedDirectional(
                  start: 16,
                  end: 14,
                  bottom: bottom,
                  // без Opacity: её слой движок ещё раз ставил в целый пиксель, и подпись на середине
                  // пикселя моргала, сколько её ни держи
                  child: Row(
                    children: [
                      if (through) ...[
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: onCover.withValues(alpha: text),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: SteadyBaseline(
                          child: Text(
                            title,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.fade,
                            style: titleStyle?.copyWith(
                              color: onCover.withValues(alpha: text),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SteadyBaseline(
                        child: Text(
                          '$count',
                          style: textTheme.labelMedium?.copyWith(
                            color: onCover.withValues(alpha: 0.8 * text),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _SlotBoxTracker extends SingleChildRenderObjectWidget {
  const _SlotBoxTracker({
    super.key,
    required this.groupKey,
    required this.boxes,
    required super.child,
  });

  final String groupKey;
  final Map<String, RenderBox> boxes;

  @override
  _RenderSlotBoxTracker createRenderObject(BuildContext context) =>
      _RenderSlotBoxTracker(groupKey, boxes);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSlotBoxTracker renderObject,
  ) => renderObject
    ..groupKey = groupKey
    ..boxes = boxes;
}

class _RenderSlotBoxTracker extends RenderProxyBox {
  _RenderSlotBoxTracker(this._groupKey, this._boxes);

  String _groupKey;
  Map<String, RenderBox> _boxes;

  set groupKey(String value) {
    if (value == _groupKey) return;
    if (attached && identical(_boxes[_groupKey], this)) {
      _boxes.remove(_groupKey);
    }
    _groupKey = value;
    if (attached) _boxes[_groupKey] = this;
  }

  set boxes(Map<String, RenderBox> value) {
    if (identical(value, _boxes)) return;
    if (attached && identical(_boxes[_groupKey], this)) {
      _boxes.remove(_groupKey);
    }
    _boxes = value;
    if (attached) _boxes[_groupKey] = this;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _boxes[_groupKey] = this;
  }

  @override
  void detach() {
    if (identical(_boxes[_groupKey], this)) {
      _boxes.remove(_groupKey);
    }
    super.detach();
  }
}

// Skia на ПК ставит начало слоя в целый пиксель (ComputeIntegralTransCTM в flow), а край обложки режет без этого:
// пока обложка растёт, картинка и подпись под краем прыгали на пиксель туда и обратно. Содержимое сдвигается
// на отброшенную долю, а край обложки всегда отдельный слой
class _UnsnappedCover extends SingleChildRenderObjectWidget {
  const _UnsnappedCover({required this.motion, required super.child});

  // сдвиг стопки на дно двигает обложку без новой раскладки
  final Listenable motion;

  @override
  _RenderUnsnappedCover createRenderObject(BuildContext context) =>
      _RenderUnsnappedCover(motion, MediaQuery.devicePixelRatioOf(context));

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderUnsnappedCover renderObject,
  ) => renderObject
    ..motion = motion
    ..devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
}

class _RenderUnsnappedCover extends RenderProxyBox {
  _RenderUnsnappedCover(this._motion, this._devicePixelRatio);

  double _devicePixelRatio;
  set devicePixelRatio(double value) {
    if (value == _devicePixelRatio) return;
    _devicePixelRatio = value;
    markNeedsPaint();
  }

  Listenable _motion;
  set motion(Listenable value) {
    if (identical(value, _motion)) return;
    if (attached) {
      _motion.removeListener(markNeedsPaint);
      value.addListener(markNeedsPaint);
    }
    _motion = value;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _motion.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _motion.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) return;
    RenderObject layerOwner = this;
    while (!layerOwner.isRepaintBoundary && layerOwner.parent != null) {
      layerOwner = layerOwner.parent!;
    }
    final m = layerOwner.getTransformTo(null).storage;
    final scaleTranslate =
        m[1] == 0 &&
        m[2] == 0 &&
        m[3] == 0 &&
        m[4] == 0 &&
        m[6] == 0 &&
        m[7] == 0 &&
        m[8] == 0 &&
        m[9] == 0 &&
        m[11] == 0 &&
        m[15] == 1 &&
        m[0] != 0 &&
        m[5] != 0;
    var shift = Offset.zero;
    if (scaleTranslate) {
      final dpr = _devicePixelRatio;
      // корень может уже умножать на масштаб экрана, может и нет
      final x = m[12] * dpr / m[0], y = m[13] * dpr / m[5];
      shift = Offset(x - x.roundToDouble(), y - y.roundToDouble()) / dpr;
    }
    context.paintChild(child, offset + shift);
  }
}

// String.hashCode между запусками не обещан, а обложка подписки должна быть всегда одной
int _stableHash(String s) {
  var h = 17;
  for (final c in s.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return h;
}

typedef _CoverColors = ({Color background, Color shape, Color on});

_CoverColors _coverColors(ColorScheme cs, ServerGroupRef group) {
  final subscriptions = <_CoverColors>[
    (
      background: cs.primaryContainer,
      shape: cs.primary,
      on: cs.onPrimaryContainer,
    ),
    (
      background: cs.tertiaryContainer,
      shape: cs.tertiary,
      on: cs.onTertiaryContainer,
    ),
  ];
  // свои серверы и цепочки нейтральные, чтобы не путались с подписками
  return switch (group.kind) {
    ServerGroupKind.subscription =>
      subscriptions[_stableHash(group.key) % subscriptions.length],
    _ => (
      background: cs.secondaryContainer,
      shape: cs.secondary,
      on: cs.onSecondaryContainer,
    ),
  };
}

final _softShapes = [
  MaterialShapes.cookie9Sided,
  MaterialShapes.sunny,
  MaterialShapes.clover4Leaf,
  MaterialShapes.flower,
  MaterialShapes.softBurst,
  MaterialShapes.puffy,
  MaterialShapes.cookie12Sided,
];
final _sharpShapes = [
  MaterialShapes.gem,
  MaterialShapes.slanted,
  MaterialShapes.square,
  MaterialShapes.arch,
  MaterialShapes.pentagon,
  MaterialShapes.triangle,
];
final _shapePaths = <RoundedPolygon, Path>{};

// обложка группы без картинки: крупная мягкая форма M3 срезана краем, маленькая острая с другой стороны,
// не касаясь её; по спецификации M3E абстрактные формы уместны в декоративной графике
class _DefaultCoverPainter extends CustomPainter {
  _DefaultCoverPainter({
    required this.seed,
    required this.kind,
    required this.colors,
  });

  final int seed;
  final ServerGroupKind kind;
  final _CoverColors colors;

  void _shape(
    Canvas canvas,
    RoundedPolygon polygon,
    Offset center,
    double side,
    double turns,
    Color color,
  ) {
    final path = _shapePaths.putIfAbsent(polygon, polygon.toPath);
    final bounds = path.getBounds();
    final scale = side / math.max(bounds.width, bounds.height);
    final matrix = Matrix4.identity()
      ..translateByDouble(center.dx, center.dy, 0, 1)
      ..rotateZ(turns * 2 * math.pi)
      ..scaleByDouble(scale, scale, 1, 1)
      ..translateByDouble(-bounds.center.dx, -bounds.center.dy, 0, 1);
    canvas.drawPath(path.transform(matrix.storage), Paint()..color = color);
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = colors.background);
    final w = size.width;
    // от меньшей стороны: большая обложка в карусели почти квадратная, и формы иначе наезжали
    final m = math.min(w, size.height);
    final soft = switch (kind) {
      ServerGroupKind.manual => MaterialShapes.puffy,
      ServerGroupKind.chains => MaterialShapes.clover8Leaf,
      ServerGroupKind.subscription =>
        _softShapes[(seed ~/ 3) % _softShapes.length],
    };
    final sharp = switch (kind) {
      ServerGroupKind.manual => MaterialShapes.slanted,
      ServerGroupKind.chains => MaterialShapes.gem,
      ServerGroupKind.subscription =>
        _sharpShapes[(seed ~/ 21) % _sharpShapes.length],
    };
    final flip = (seed ~/ 7).isOdd;
    _shape(
      canvas,
      soft,
      Offset(flip ? w * 0.15 : w * 0.85, m * 0.1),
      m * 0.9,
      (seed % 12) / 12,
      Color.alphaBlend(colors.shape.withValues(alpha: 0.30), colors.background),
    );
    _shape(
      canvas,
      sharp,
      // выше подписи: светлая форма под светлым текстом его съедала
      Offset(flip ? w * 0.73 : w * 0.27, size.height - 40 - m * 0.2),
      m * 0.32,
      ((seed ~/ 5) % 8) / 8,
      colors.shape.withValues(alpha: 0.85),
    );
  }

  @override
  bool shouldRepaint(_DefaultCoverPainter old) =>
      old.seed != seed || old.kind != kind || old.colors != colors;
}

// Смещение карусели на 1/8 высоты уже меняет большую обложку целиком (6 весов против 1): тягу и скорость
// броска делим на шесть, а доводку перехватывает своя пружина без скачка на последнем пикселе
class _CoverController extends CarouselController {
  _CoverController({this.onDragEnd});

  final void Function(int index, double velocity)? onDragEnd;
  int count = 0;
  bool fromDrag = false;
  int? snapTarget;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => super.createScrollPosition(
    _CoverDragPhysics(controller: this, parent: physics),
    context,
    oldPosition,
  );
}

class _CoverDragPhysics extends ScrollPhysics {
  const _CoverDragPhysics({required this.controller, super.parent});

  final _CoverController controller;

  @override
  _CoverDragPhysics applyTo(ScrollPhysics? ancestor) =>
      _CoverDragPhysics(controller: controller, parent: buildParent(ancestor));

  @override
  Tolerance toleranceFor(ScrollMetrics metrics) {
    final base = super.toleranceFor(metrics);
    return Tolerance(
      distance: base.distance / 32,
      velocity: base.velocity / 6,
      time: base.time,
    );
  }

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) =>
      super.applyPhysicsToUserOffset(position, offset) / 6;

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    if (controller.count <= 0 ||
        !position.hasViewportDimension ||
        position.viewportDimension <= 0) {
      return null;
    }
    final unit = _SidebarGroupNavState._unitFor(position.viewportDimension);
    final tolerance = toleranceFor(position);
    final maxIndex = controller.count - 1;
    var v = velocity;
    int index;
    if (controller.fromDrag) {
      v = velocity / 6;
      controller.fromDrag = false;
      final actual = math.max(0.0, position.pixels) / unit;
      final round = actual.roundToDouble();
      var item = (actual - round).abs() < 1e-10 ? round : actual;
      final flingThreshold = super.toleranceFor(position).velocity;
      if (v < -flingThreshold) {
        item -= 0.5;
      } else if (v > flingThreshold) {
        item += 0.5;
      }
      index = item.round().clamp(0, maxIndex);
      controller.snapTarget = index;
      controller.onDragEnd?.call(index, v);
    } else if (controller.snapTarget != null) {
      index = controller.snapTarget!.clamp(0, maxIndex);
    } else {
      index = (math.max(0.0, position.pixels) / unit).round().clamp(
        0,
        maxIndex,
      );
    }
    final target = index * unit;
    if (target == position.pixels) {
      controller.snapTarget = null;
      return null;
    }
    final d = target - position.pixels;
    final maxV = _SidebarGroupNavState._wheelOmega * d;
    final clampedV = d >= 0 ? math.min(v, maxV) : math.max(v, maxV);
    return ScrollSpringSimulation(
      _SidebarGroupNavState._wheelSpring,
      position.pixels,
      target,
      clampedV,
      tolerance: tolerance,
    );
  }
}

// SliverMultiBoxAdaptorElement на каждой пересборке ставит первому элементу смещение 0, а у карусели над
// первой обложкой пустое место (consumeMaxWeight): без новой раскладки она наезжала на надпись
class _RelayoutAfterRebuild extends SingleChildRenderObjectWidget {
  const _RelayoutAfterRebuild({required super.child});

  @override
  RenderProxyBox createRenderObject(BuildContext context) => RenderProxyBox();

  @override
  void updateRenderObject(BuildContext context, RenderProxyBox renderObject) {
    void visit(RenderObject child) {
      if (child is RenderSliverMultiBoxAdaptor) {
        child.markNeedsLayout();
      } else {
        child.visitChildren(visit);
      }
    }

    renderObject.visitChildren(visit);
  }
}

// своя, а не BallisticScrollActivity: та на каждом пересчёте размеров карусели перезапускала
// доводку, бросала цель и прилипала к ближайшей обложке (второй щелчок колеса терялся)
class _SpringActivity extends ScrollActivity {
  _SpringActivity(
    super.delegate,
    this._simulation,
    TickerProvider vsync, {
    required this.onDisposed,
    Duration? from,
  }) : _from = from {
    _ticker = vsync.createTicker(_tick)..start();
  }

  final Simulation _simulation;
  final void Function(_SpringActivity) onDisposed;
  late final Ticker _ticker;
  double _time = 0;

  // новый щелчок продолжает с кадра прежней пружины: с нуля в следующем кадре карусель стояла кадр
  Duration? _from;
  Duration? frame;

  void _tick(Duration elapsed) {
    final now = SchedulerBinding.instance.currentFrameTimeStamp;
    final from = _from ??= now;
    frame = now;
    _time = (now - from).inMicroseconds / Duration.microsecondsPerSecond;
    final overscroll = delegate.setPixels(_simulation.x(_time));
    if (_simulation.isDone(_time) && overscroll.abs() < 0.5) {
      delegate.goBallistic(0);
    }
  }

  @override
  bool get shouldIgnorePointer => false;

  @override
  bool get isScrolling => true;

  @override
  double get velocity => _simulation.dx(_time);

  @override
  void dispose() {
    onDisposed(this);
    _ticker.dispose();
    super.dispose();
  }
}

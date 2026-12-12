import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show SemanticsRole, lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../../models/app_settings.dart';
import '../../models/server_group.dart';
import '../../models/subscription.dart';
import '../../providers/providers.dart';
import '../../shared/ui/expressive.dart';
import '../../shared/ui/haptics.dart';

const _menuOpenDuration = Duration(milliseconds: 360);
const _menuCloseDuration = Duration(milliseconds: 140);

// пружина с небольшим перелётом для раскрытия из точки клика; сам контроллер маршрута остаётся 0..1 ради барьера ModalRoute
const _menuSpring = SpringDescription(
  mass: 1,
  stiffness: 520,
  damping: 0.66 * 2 * 22.8035,
);

Future<void> showQuickJumpContextMenu(
  BuildContext context, {
  required Offset globalPosition,
  required String subscriptionId,
  required Subscription fallbackSubscription,
  required void Function(Subscription sub) onOpenLook,
  required void Function(Subscription sub) onEditSubscription,
  required void Function(Subscription sub, int delta) onMove,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final overlayBox =
      navigator.overlay?.context.findRenderObject() as RenderBox?;
  final localAnchor = overlayBox != null
      ? overlayBox.globalToLocal(globalPosition)
      : globalPosition;
  final barrierLabel = MaterialLocalizations.of(
    context,
  ).modalBarrierDismissLabel;
  final capturedThemes = InheritedTheme.capture(
    from: context,
    to: navigator.context,
  );

  return navigator.push<void>(
    _QuickJumpMenuRoute(
      anchor: localAnchor,
      barrierLabel: barrierLabel,
      textDirection: Directionality.of(context),
      capturedThemes: capturedThemes,
      child: _QuickJumpMenuContent(
        subscriptionId: subscriptionId,
        fallbackSubscription: fallbackSubscription,
        onOpenLook: onOpenLook,
        onEditSubscription: onEditSubscription,
        onMove: onMove,
      ),
    ),
  );
}

class _QuickJumpMenuRoute extends PopupRoute<void> {
  _QuickJumpMenuRoute({
    required this.anchor,
    required this.barrierLabel,
    required this.textDirection,
    required this.capturedThemes,
    required this.child,
  }) : super(traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop);

  final Offset anchor;
  final TextDirection textDirection;
  final CapturedThemes capturedThemes;
  final Widget child;

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration => _menuOpenDuration;

  @override
  Duration get reverseTransitionDuration => _menuCloseDuration;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final padding = MediaQuery.paddingOf(context);
    return capturedThemes.wrap(
      Shortcuts(
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.arrowDown): NextFocusIntent(),
          SingleActivator(LogicalKeyboardKey.arrowUp): PreviousFocusIntent(),
        },
        child: MediaQuery.removePadding(
          context: context,
          removeTop: true,
          removeBottom: true,
          removeLeft: true,
          removeRight: true,
          child: LayoutBuilder(
            builder: (context, constraints) => CustomSingleChildLayout(
              delegate: _MenuPositionDelegate(
                anchor: anchor,
                padding: padding,
                textDirection: textDirection,
              ),
              child: _AnimatedMenuShell(
                overlaySize: constraints.biggest,
                anchor: anchor,
                padding: padding,
                textDirection: textDirection,
                animation: animation,
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Rect _computeMenuRect({
  required Size overlaySize,
  required Size childSize,
  required Offset anchor,
  required EdgeInsets padding,
  required TextDirection textDirection,
}) {
  const margin = 8.0;
  final minX = padding.left + margin;
  final maxX = math.max(
    minX,
    overlaySize.width - padding.right - margin - childSize.width,
  );
  final minY = padding.top + margin;
  final maxY = math.max(
    minY,
    overlaySize.height - padding.bottom - margin - childSize.height,
  );

  double x;
  if (textDirection == TextDirection.rtl) {
    x = anchor.dx - childSize.width - 4;
    if (x < minX && anchor.dx + 4 <= maxX) {
      x = anchor.dx + 4;
    }
  } else {
    x = anchor.dx + 4;
    if (x > maxX && anchor.dx - childSize.width - 4 >= minX) {
      x = anchor.dx - childSize.width - 4;
    }
  }
  final y = (anchor.dy - 14).clamp(minY, maxY);
  return Offset(x.clamp(minX, maxX), y) & childSize;
}

class _MenuPositionDelegate extends SingleChildLayoutDelegate {
  const _MenuPositionDelegate({
    required this.anchor,
    required this.padding,
    required this.textDirection,
  });

  final Offset anchor;
  final EdgeInsets padding;
  final TextDirection textDirection;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(
        Size(
          math.max(0, constraints.maxWidth - 16 - padding.horizontal),
          math.max(0, constraints.maxHeight - 16 - padding.vertical),
        ),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) => _computeMenuRect(
    overlaySize: size,
    childSize: childSize,
    anchor: anchor,
    padding: padding,
    textDirection: textDirection,
  ).topLeft;

  @override
  bool shouldRelayout(_MenuPositionDelegate oldDelegate) =>
      anchor != oldDelegate.anchor ||
      padding != oldDelegate.padding ||
      textDirection != oldDelegate.textDirection;
}

// точка пружинного раскрытия считается по фактическому размеру меню в момент отрисовки, без зашитых габаритов
class _AnchorPivotAlignment extends Alignment {
  const _AnchorPivotAlignment({
    required this.overlaySize,
    required this.anchor,
    required this.padding,
    required this.textDirection,
  }) : super(0, 0);

  final Size overlaySize;
  final Offset anchor;
  final EdgeInsets padding;
  final TextDirection textDirection;

  @override
  Offset alongSize(Size other) {
    final rect = _computeMenuRect(
      overlaySize: overlaySize,
      childSize: other,
      anchor: anchor,
      padding: padding,
      textDirection: textDirection,
    );
    return Offset(
      (anchor.dx - rect.left).clamp(0.0, other.width),
      (anchor.dy - rect.top).clamp(0.0, other.height),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is _AnchorPivotAlignment &&
      other.overlaySize == overlaySize &&
      other.anchor == anchor &&
      other.padding == padding &&
      other.textDirection == textDirection;

  @override
  int get hashCode => Object.hash(overlaySize, anchor, padding, textDirection);
}

class _AnimatedMenuShell extends StatelessWidget {
  const _AnimatedMenuShell({
    required this.overlaySize,
    required this.anchor,
    required this.padding,
    required this.textDirection,
    required this.animation,
    required this.child,
  });

  final Size overlaySize;
  final Offset anchor;
  final EdgeInsets padding;
  final TextDirection textDirection;
  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (MediaQuery.disableAnimationsOf(context)) {
      return Material(
        key: const ValueKey('quick-jump-context-menu'),
        color: scheme.surfaceContainerHigh,
        elevation: 8,
        shadowColor: Colors.black.withValues(alpha: 0.45),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(ExpressiveShape.large),
          side: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.45),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: child,
      );
    }
    const springCurve = SpringCurve(_menuSpring, _menuOpenDuration);
    final pivot = _AnchorPivotAlignment(
      overlaySize: overlaySize,
      anchor: anchor,
      padding: padding,
      textDirection: textDirection,
    );

    return AnimatedBuilder(
      animation: animation,
      builder: (context, content) {
        final raw = animation.value.clamp(0.0, 1.0);
        final reversing = animation.status == AnimationStatus.reverse;
        final t = reversing
            ? Curves.easeInQuad.transform(raw)
            : springCurve.transform(raw);
        final opacity = reversing
            ? Curves.easeOut.transform(raw)
            : (raw / 0.30).clamp(0.0, 1.0);
        final scale = reversing ? (0.84 + 0.16 * t) : (0.72 + 0.28 * t);
        final corner = lerpDouble(
          ExpressiveShape.extraLarge,
          ExpressiveShape.large,
          t.clamp(0.0, 1.0),
        )!;

        return Opacity(
          opacity: opacity,
          child: Transform.scale(
            scale: math.max(0.0, scale),
            alignment: pivot,
            child: Material(
              key: const ValueKey('quick-jump-context-menu'),
              color: scheme.surfaceContainerHigh,
              elevation: 8 * t.clamp(0.0, 1.0),
              shadowColor: Colors.black.withValues(alpha: 0.45),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(corner),
                side: BorderSide(
                  color: scheme.outlineVariant.withValues(alpha: 0.45),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: _MenuCascadeScope(
                progress: reversing ? 1.0 : raw,
                reversing: reversing,
                child: content!,
              ),
            ),
          ),
        );
      },
      child: child,
    );
  }
}

class _MenuCascadeScope extends InheritedWidget {
  const _MenuCascadeScope({
    required this.progress,
    required this.reversing,
    required super.child,
  });

  final double progress;
  final bool reversing;

  static _MenuCascadeScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_MenuCascadeScope>();

  @override
  bool updateShouldNotify(_MenuCascadeScope oldWidget) =>
      progress != oldWidget.progress || reversing != oldWidget.reversing;
}

class _QuickJumpMenuContent extends ConsumerWidget {
  const _QuickJumpMenuContent({
    required this.subscriptionId,
    required this.fallbackSubscription,
    required this.onOpenLook,
    required this.onEditSubscription,
    required this.onMove,
  });

  final String subscriptionId;
  final Subscription fallbackSubscription;
  final void Function(Subscription sub) onOpenLook;
  final void Function(Subscription sub) onEditSubscription;
  final void Function(Subscription sub, int delta) onMove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final subsAsync = ref.watch(subscriptionsProvider);
    final subs = subsAsync.value ?? const [];
    final servers = ref.watch(serversProvider.select((s) => s.servers));
    final settings =
        ref.watch(settingsNotifierProvider).value ?? const AppSettings();
    final locked = settings.subscriptionsOrderLocked;

    Subscription? matched;
    for (final s in subs) {
      if (s.id == subscriptionId) {
        matched = s;
        break;
      }
    }
    if (subsAsync.hasValue && matched == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) Navigator.of(context).maybePop();
      });
    }
    final current = matched ?? fallbackSubscription;
    final subExists = !subsAsync.hasValue || matched != null;

    final groups = buildServerGroups(servers: servers, subscriptions: subs);
    final groupIdx = groups.indexWhere((g) => g.key == subscriptionId);
    final canMoveUp =
        subExists &&
        !locked &&
        groupIdx > 0 &&
        groups[groupIdx - 1].kind == ServerGroupKind.subscription;
    final canMoveDown =
        subExists &&
        !locked &&
        groupIdx >= 0 &&
        groupIdx + 1 < groups.length &&
        groups[groupIdx + 1].kind == ServerGroupKind.subscription;

    void closeAndRun(VoidCallback action) {
      Navigator.of(context).pop();
      action();
    }

    void toggleLock() {
      AppHaptics.selection();
      unawaited(
        ref
            .read(settingsNotifierProvider.notifier)
            .save(settings.copyWith(subscriptionsOrderLocked: !locked)),
      );
    }

    return Semantics(
      role: SemanticsRole.menu,
      scopesRoute: true,
      explicitChildNodes: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 226),
        child: IntrinsicWidth(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _QuickJumpMenuItem(
                  itemKey: const ValueKey('quick-jump-menu-look'),
                  staggerIndex: 0,
                  autofocus: true,
                  icon: Icons.style_rounded,
                  label: l10n.subscriptionCardLookTitle,
                  enabled: subExists,
                  onTap: subExists
                      ? () => closeAndRun(() => onOpenLook(current))
                      : null,
                ),
                _QuickJumpMenuItem(
                  itemKey: const ValueKey('quick-jump-menu-edit'),
                  staggerIndex: 1,
                  icon: Icons.edit_rounded,
                  label: l10n.subscriptionsEditSubscription,
                  enabled: subExists,
                  onTap: subExists
                      ? () => closeAndRun(() => onEditSubscription(current))
                      : null,
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Divider(
                    height: 1,
                    color: scheme.outlineVariant.withValues(alpha: 0.45),
                  ),
                ),
                _QuickJumpMenuItem(
                  itemKey: const ValueKey('quick-jump-menu-up'),
                  staggerIndex: 2,
                  icon: Icons.arrow_upward_rounded,
                  label: l10n.subscriptionMoveUp,
                  enabled: canMoveUp,
                  onTap: canMoveUp
                      ? () => closeAndRun(() => onMove(current, -1))
                      : null,
                ),
                _QuickJumpMenuItem(
                  itemKey: const ValueKey('quick-jump-menu-down'),
                  staggerIndex: 3,
                  icon: Icons.arrow_downward_rounded,
                  label: l10n.subscriptionMoveDown,
                  enabled: canMoveDown,
                  onTap: canMoveDown
                      ? () => closeAndRun(() => onMove(current, 1))
                      : null,
                ),
                _QuickJumpMenuItem(
                  itemKey: const ValueKey('quick-jump-menu-lock'),
                  staggerIndex: 4,
                  leading: _AnimatedLockIcon(locked: locked),
                  label: l10n.subscriptionLockOrder,
                  trailing: _AnimatedLockCheck(locked: locked),
                  onTap: toggleLock,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _QuickJumpMenuItem extends StatefulWidget {
  const _QuickJumpMenuItem({
    required this.itemKey,
    required this.staggerIndex,
    required this.label,
    required this.onTap,
    this.icon,
    this.leading,
    this.trailing,
    this.enabled = true,
    this.autofocus = false,
  });

  final Key itemKey;
  final int staggerIndex;
  final IconData? icon;
  final Widget? leading;
  final String label;
  final Widget? trailing;
  final bool enabled;
  final bool autofocus;
  final VoidCallback? onTap;

  @override
  State<_QuickJumpMenuItem> createState() => _QuickJumpMenuItemState();
}

class _QuickJumpMenuItemState extends State<_QuickJumpMenuItem>
    with SingleTickerProviderStateMixin {
  late final AnimationController _press = AnimationController.unbounded(
    vsync: this,
  );
  bool _hovered = false;
  bool _focused = false;

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  void _setPressed(bool down) {
    if (!widget.enabled) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _press.value = down ? 1.0 : 0.0;
      return;
    }
    ExpressiveMotion.springTo(
      _press,
      down ? 1.0 : 0.0,
      spring: ExpressiveMotion.spatialFast,
      snapToEnd: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final enabled = widget.enabled && widget.onTap != null;
    final cascade = _MenuCascadeScope.maybeOf(context);
    double slideY = 0;
    if (cascade != null && !cascade.reversing) {
      final delay = widget.staggerIndex * 0.055;
      final local = ((cascade.progress - delay) / (1.0 - delay)).clamp(
        0.0,
        1.0,
      );
      final eased = const SpringCurve(
        ExpressiveMotion.spatialDefault,
        _menuOpenDuration,
      ).transform(local);
      slideY = (1.0 - eased) * 7.0;
    }

    final fg = enabled
        ? scheme.onSurface
        : scheme.onSurfaceVariant.withValues(alpha: 0.38);
    final iconColor = enabled
        ? ((_hovered || _focused) ? scheme.primary : scheme.onSurfaceVariant)
        : scheme.onSurfaceVariant.withValues(alpha: 0.38);
    final highlighted = enabled && (_hovered || _focused);

    return Transform.translate(
      offset: Offset(0, slideY),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        child: AnimatedBuilder(
          animation: _press,
          builder: (context, child) {
            final p = _press.value;
            final corner = lerpDouble(10, 6, p.clamp(0.0, 1.0))!;
            final scale = 1.0 - 0.025 * p;
            return Transform.scale(
              scale: scale,
              child: Material(
                color: highlighted
                    ? scheme.onSurface.withValues(alpha: 0.08)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(corner),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: widget.itemKey,
                  autofocus: widget.autofocus,
                  canRequestFocus: enabled,
                  borderRadius: BorderRadius.circular(corner),
                  overlayColor: const WidgetStatePropertyAll(
                    Colors.transparent,
                  ),
                  onHover: (v) {
                    if (_hovered != v) setState(() => _hovered = v);
                  },
                  onFocusChange: (v) {
                    if (_focused != v) setState(() => _focused = v);
                  },
                  onTapDown: enabled ? (_) => _setPressed(true) : null,
                  onTapUp: enabled ? (_) => _setPressed(false) : null,
                  onTapCancel: enabled ? () => _setPressed(false) : null,
                  onTap: enabled
                      ? () {
                          AppHaptics.selection();
                          widget.onTap!();
                        }
                      : null,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 38),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      child: Row(
                        children: [
                          AnimatedScale(
                            scale: highlighted ? 1.08 : 1.0,
                            duration: const Duration(milliseconds: 140),
                            curve: Curves.easeOutCubic,
                            child:
                                widget.leading ??
                                Icon(widget.icon, size: 18, color: iconColor),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              widget.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.bodyMedium?.copyWith(color: fg),
                            ),
                          ),
                          if (widget.trailing != null) widget.trailing!,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _AnimatedLockIcon extends StatelessWidget {
  const _AnimatedLockIcon({required this.locked});

  final bool locked;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final still = MediaQuery.disableAnimationsOf(context);
    return AnimatedSwitcher(
      duration: still ? Duration.zero : const Duration(milliseconds: 240),
      switchInCurve: const SpringCurve(
        ExpressiveMotion.spatialFast,
        Duration(milliseconds: 240),
      ),
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, anim) =>
          ScaleTransition(scale: anim, child: child),
      child: Icon(
        locked ? Icons.lock_rounded : Icons.lock_open_rounded,
        key: ValueKey(locked),
        size: 18,
        color: locked ? scheme.primary : scheme.onSurfaceVariant,
      ),
    );
  }
}

class _AnimatedLockCheck extends StatelessWidget {
  const _AnimatedLockCheck({required this.locked});

  final bool locked;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final still = MediaQuery.disableAnimationsOf(context);
    return AnimatedSize(
      duration: still ? Duration.zero : const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      alignment: AlignmentDirectional.centerEnd,
      child: AnimatedSwitcher(
        duration: still ? Duration.zero : const Duration(milliseconds: 240),
        switchInCurve: const SpringCurve(
          ExpressiveMotion.spatialFast,
          Duration(milliseconds: 240),
        ),
        switchOutCurve: Curves.easeIn,
        transitionBuilder: (child, anim) =>
            ScaleTransition(scale: anim, child: child),
        child: locked
            ? Padding(
                key: const ValueKey('locked-check'),
                padding: const EdgeInsetsDirectional.only(start: 8),
                child: Icon(
                  Icons.check_rounded,
                  size: 17,
                  color: scheme.primary,
                ),
              )
            : const SizedBox.shrink(key: ValueKey('unlocked-empty')),
      ),
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../../models/app_settings.dart';
import '../../models/ping_test_config.dart';
import '../../models/server_item.dart';
import '../../models/server_name_utils.dart';
import '../../providers/providers.dart';
import '../../services/ping_service.dart';
import '../../shared/ui/app_theme.dart';
import '../../shared/ui/expressive.dart';
import '../../shared/ui/expressive_elements.dart';
import '../../shared/ui/expressive_group.dart';
import '../../shared/ui/haptics.dart';
import '../../shared/ui/server_row.dart';
import '../../shared/ui/shape_loading_indicator.dart';
import '../../shared/ui/smooth_scroll.dart';
import '../../tunnel/local_port_plan.dart';
import '../../tunnel/tunnel_state.dart';
import '../../utils/custom_xray_config.dart';

Future<void> showBalancerRoutesSheet(
  BuildContext context,
  WidgetRef ref,
  ServerItem server,
) async {
  final custom = CustomXrayConfig.tryParse(server.config);
  if (custom == null) return;
  final balancers = custom.inspectBalancers();
  if (balancers.isEmpty) return;

  final settings =
      ref.read(settingsNotifierProvider).value ?? const AppSettings();
  final vpnState = ref.read(vpnStateProvider).value;
  final activeProxyPort = vpnState?.status == VpnStatus.connected
      ? (ActiveLocalPorts().httpPort ?? settings.httpPort)
      : null;
  final disallowSystemDns =
      vpnState?.status == VpnStatus.connected ||
      vpnState?.status == VpnStatus.connecting ||
      activeProxyPort != null;

  final controller = _BalancerProbeController(
    server: server,
    settings: settings,
    localHttpProxyPort: activeProxyPort,
    disallowSystemDns: disallowSystemDns,
  );
  final allTags = [
    for (final b in balancers)
      for (final r in b.routes) r.tag,
  ];
  unawaited(controller.start(allTags));

  try {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => balancers.length == 1
          ? _BalancerRoutesSheet(
              server: server,
              balancer: balancers.single,
              controller: controller,
            )
          : _BalancerListSheet(
              server: server,
              balancers: balancers,
              controller: controller,
            ),
    );
  } finally {
    controller.dispose();
  }
}

class _BalancerProbeController extends ChangeNotifier {
  _BalancerProbeController({
    required this.server,
    required this.settings,
    required this.localHttpProxyPort,
    required this.disallowSystemDns,
  });

  final ServerItem server;
  final AppSettings settings;
  final int? localHttpProxyPort;
  final bool disallowSystemDns;

  final Map<String, PingResult> results = {};
  final Set<String> probingTags = {};
  bool running = false;
  int total = 0;
  int checked = 0;

  int _runId = 0;
  bool _disposed = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void stop() {
    if (!running && probingTags.isEmpty) return;
    _runId++;
    running = false;
    probingTags.clear();
    _notify();
  }

  Future<void> start(List<String> tags) async {
    final unique = <String>[];
    for (final t in tags) {
      if (t.isNotEmpty && !unique.contains(t)) unique.add(t);
    }
    if (unique.isEmpty || _disposed) return;

    final run = ++_runId;
    running = true;
    total = unique.length;
    checked = 0;
    probingTags
      ..clear()
      ..addAll(unique);
    for (final tag in unique) {
      results.remove(tag);
    }
    _notify();

    try {
      await PingService.probeCustomXrayExits(
        server,
        unique,
        settings,
        testUrl: PingTestConfig.resolveTestUrl(settings),
        timeoutSeconds: settings.pingTimeoutSeconds,
        concurrency: PingService.effectivePingConcurrency(settings),
        localHttpProxyPort: localHttpProxyPort,
        disallowSystemDns: disallowSystemDns,
        isCancelled: () => _disposed || _runId != run,
        onEach: (tag, result) {
          if (_disposed || _runId != run) return;
          results[tag] = result;
          probingTags.remove(tag);
          checked++;
          _notify();
        },
      );
    } finally {
      if (!_disposed && _runId == run) {
        running = false;
        probingTags.clear();
        _notify();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _runId++;
    super.dispose();
  }
}

class _BalancerListSheet extends ConsumerWidget {
  const _BalancerListSheet({
    required this.server,
    required this.balancers,
    required this.controller,
  });

  final ServerItem server;
  final List<XrayBalancerInfo> balancers;
  final _BalancerProbeController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final pinned = ref.watch(
      serversProvider.select((s) => s.byId[server.id]?.pinnedExitTag),
    );
    final allTags = [
      for (final b in balancers)
        for (final r in b.routes) r.tag,
    ];
    final hasDirectFallback = balancers.any((b) => b.fallbackIsDirect);
    final displayTitle = ServerNameUtils.formatForDisplay(
      ServerNameUtils.cleanDisplayName(server.displayName),
    );

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final aliveTotal = allTags
            .where((t) => controller.results[t]?.success == true)
            .length;
        final checkedTotal = allTags
            .where((t) => controller.results.containsKey(t))
            .length;
        final activePin =
            pinned != null && pinned.isNotEmpty && allTags.contains(pinned)
            ? pinned
            : null;
        final subtitle = controller.running
            ? '${controller.checked} / ${controller.total}'
            : checkedTotal == 0
            ? (activePin != null
                  ? '${allTags.length} · $activePin'
                  : '${allTags.length}')
            : (activePin != null
                  ? '$aliveTotal / ${allTags.length} · $activePin'
                  : '$aliveTotal / ${allTags.length}');

        return _SheetFrame(
          title: displayTitle,
          subtitle: subtitle,
          warning: hasDirectFallback ? l10n.balancerRoutesDirectWarning : null,
          body: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: ExpressiveGroup(
              children: [
                for (final b in balancers)
                  _balancerTile(context, l10n, b, pinned),
              ],
            ),
          ),
          footer: _BottomActionButton(
            running: controller.running,
            checkLabel: l10n.balancerRoutesCheck,
            stopLabel: l10n.balancerRoutesStop,
            onPressed: () {
              AppHaptics.selection();
              if (controller.running) {
                controller.stop();
              } else {
                unawaited(controller.start(allTags));
              }
            },
          ),
        );
      },
    );
  }

  Widget _balancerTile(
    BuildContext context,
    AppLocalizations l10n,
    XrayBalancerInfo balancer,
    String? pinned,
  ) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final l = AppTheme.textLight(context);
    final tags = [for (final r in balancer.routes) r.tag];
    final hasPinned =
        pinned != null && pinned.isNotEmpty && tags.contains(pinned);
    final fg = hasPinned ? scheme.onSecondaryContainer : AppTheme.text(context);
    final isProbing = tags.any(controller.probingTags.contains);
    final checkedCount = tags
        .where((tag) => controller.results.containsKey(tag))
        .length;
    var aliveCount = 0;
    int? bestMs;
    for (final tag in tags) {
      final res = controller.results[tag];
      if (res != null && res.success) {
        aliveCount++;
        final ms = res.latencyMs;
        if (ms != null && (bestMs == null || ms < bestMs)) {
          bestMs = ms;
        }
      }
    }
    final pinnedMs = hasPinned ? controller.results[pinned]?.latencyMs : null;

    final Widget trailing;
    if (isProbing && checkedCount < tags.length) {
      trailing = SizedBox.square(
        dimension: 18,
        child: ShapeLoadingIndicator(
          size: 18,
          color: hasPinned ? fg : AppTheme.accent(context),
        ),
      );
    } else if (hasPinned) {
      trailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (pinnedMs != null) ...[
            Text(
              PingService.formatPingValue(pinnedMs, PingType.url),
              style: t.labelLarge?.copyWith(color: fg),
            ),
            const SizedBox(width: 8),
          ],
          Icon(Icons.check_rounded, size: 20, color: fg),
        ],
      );
    } else if (checkedCount > 0) {
      trailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$aliveCount / ${tags.length}',
            style: t.labelLarge?.copyWith(color: l),
          ),
          if (bestMs != null) ...[
            const SizedBox(width: 8),
            Text(
              PingService.formatPingValue(bestMs, PingType.url),
              style: t.labelLarge?.copyWith(
                color: pingQualityColor(context, bestMs, PingType.url),
              ),
            ),
          ],
        ],
      );
    } else {
      trailing = Text(
        '${tags.length}',
        style: t.labelLarge?.copyWith(color: l),
      );
    }

    final icon = balancer.isSynthetic
        ? Icons.public_rounded
        : balancer == balancers.first
        ? Icons.bolt_rounded
        : Icons.alt_route_rounded;
    final name = balancer.isSynthetic ? l10n.balancerRoutesOther : balancer.tag;

    return ExpressiveGroupTile(
      onTap: () {
        AppHaptics.selection();
        unawaited(
          showModalBottomSheet<void>(
            context: context,
            showDragHandle: true,
            isScrollControlled: true,
            builder: (_) => _BalancerRoutesSheet(
              server: server,
              balancer: balancer,
              controller: controller,
            ),
          ),
        );
      },
      color: hasPinned
          ? scheme.secondaryContainer
          : scheme.surfaceContainerHigh,
      child: Row(
        children: [
          _CookieBadge(
            icon: icon,
            selected: hasPinned,
            accent: balancer.isSynthetic
                ? ExpressiveAccent.secondary
                : (balancer == balancers.first
                      ? ExpressiveAccent.primary
                      : ExpressiveAccent.tertiary),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.bodyLarge?.copyWith(color: fg),
            ),
          ),
          const SizedBox(width: 12),
          trailing,
          const SizedBox(width: 4),
          Icon(
            Icons.chevron_right_rounded,
            size: 22,
            color: hasPinned ? fg : l,
          ),
        ],
      ),
    );
  }
}

class _BalancerRoutesSheet extends ConsumerStatefulWidget {
  const _BalancerRoutesSheet({
    required this.server,
    required this.balancer,
    required this.controller,
  });

  final ServerItem server;
  final XrayBalancerInfo balancer;
  final _BalancerProbeController controller;

  @override
  ConsumerState<_BalancerRoutesSheet> createState() =>
      _BalancerRoutesSheetState();
}

class _BalancerRoutesSheetState extends ConsumerState<_BalancerRoutesSheet> {
  String? _expandedTag;

  String _routeSubtitle(AppLocalizations l10n, XrayRouteInfo route) {
    final parts = <String>[];
    if (route.protocol.isNotEmpty) {
      parts.add(route.protocol.toUpperCase());
    }
    if (route.dialerProxies.isNotEmpty) {
      parts.add(l10n.balancerRoutesVia(route.dialerProxies.first));
    } else {
      if (route.security.toLowerCase() == 'reality') {
        parts.add('REALITY');
      } else if (route.security.toLowerCase() == 'tls') {
        parts.add('TLS');
      } else if (route.network.toLowerCase() != 'tcp' &&
          route.network.isNotEmpty) {
        parts.add(route.network.toUpperCase());
      }
      if (route.hasVision) {
        parts.add('Vision');
      } else if (route.hasMux) {
        parts.add('Mux');
      }
      if (route.hasFragment) {
        parts.add(l10n.balancerRoutesFragment);
      }
    }
    return parts.join(' · ');
  }

  IconData _routeIcon(XrayRouteInfo route) {
    final proto = route.protocol.toLowerCase();
    if (proto == 'hysteria' ||
        proto == 'hysteria2' ||
        proto == 'hy2' ||
        proto == 'tuic') {
      return Icons.speed_rounded;
    }
    if (route.dialerProxies.isNotEmpty) return Icons.hub_rounded;
    if (route.hasFragment) return Icons.bolt_rounded;
    return Icons.public_rounded;
  }

  String _shortError(AppLocalizations l10n, PingResult result) {
    final err = result.error.trim();
    if (err.isEmpty) return '';
    final lower = err.toLowerCase();
    if (lower.contains('timeout') || lower.contains('timed out')) {
      return l10n.balancerRoutesTimeout(
        widget.controller.settings.pingTimeoutSeconds,
      );
    }
    return err.length > 96 ? '${err.substring(0, 96)}…' : err;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final pinned = ref.watch(
      serversProvider.select((s) => s.byId[widget.server.id]?.pinnedExitTag),
    );
    final tags = [for (final r in widget.balancer.routes) r.tag];
    final title = widget.balancer.isSynthetic
        ? l10n.balancerRoutesOther
        : widget.balancer.tag;

    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final alive = tags
            .where((t) => widget.controller.results[t]?.success == true)
            .length;
        final checked = tags
            .where((t) => widget.controller.results.containsKey(t))
            .length;
        final probingHere = tags.any(widget.controller.probingTags.contains);
        final subtitle = probingHere
            ? '$checked / ${tags.length}'
            : checked > 0
            ? '$alive / ${tags.length}'
            : '${tags.length}';

        return _SheetFrame(
          title: title,
          subtitle: subtitle,
          warning: widget.balancer.fallbackIsDirect
              ? l10n.balancerRoutesDirectWarning
              : null,
          body: SmoothScroll(
            builder: (_, scrollCtrl) => SingleChildScrollView(
              controller: scrollCtrl,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: ExpressiveGroup(
                children: [
                  for (final route in widget.balancer.routes)
                    _routeTile(context, l10n, route, pinned),
                ],
              ),
            ),
          ),
          footer: _BottomActionButton(
            running: widget.controller.running,
            checkLabel: l10n.balancerRoutesCheck,
            stopLabel: l10n.balancerRoutesStop,
            onPressed: () {
              AppHaptics.selection();
              if (widget.controller.running) {
                widget.controller.stop();
              } else {
                unawaited(widget.controller.start(tags));
              }
            },
          ),
        );
      },
    );
  }

  Widget _routeTile(
    BuildContext context,
    AppLocalizations l10n,
    XrayRouteInfo route,
    String? pinned,
  ) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final l = AppTheme.textLight(context);
    final red = AppTheme.red(context);
    final selected = pinned == route.tag;
    final expanded = _expandedTag == route.tag;
    final fg = selected ? scheme.onSecondaryContainer : AppTheme.text(context);
    final subFg = selected
        ? scheme.onSecondaryContainer.withValues(alpha: 0.78)
        : l;
    final res = widget.controller.results[route.tag];
    final probing = widget.controller.probingTags.contains(route.tag);
    final errorText = res != null && !res.success ? _shortError(l10n, res) : '';

    final Widget trailing;
    if (probing) {
      trailing = SizedBox.square(
        dimension: 18,
        child: ShapeLoadingIndicator(
          size: 18,
          color: selected ? fg : AppTheme.accent(context),
        ),
      );
    } else if (res != null && res.success && res.latencyMs != null) {
      trailing = Text(
        PingService.formatPingValue(res.latencyMs!, PingType.url),
        style: t.labelLarge?.copyWith(
          color: selected
              ? fg
              : pingQualityColor(context, res.latencyMs!, PingType.url),
        ),
      );
    } else if (res != null && !res.success) {
      trailing = Text('N/A', style: t.labelLarge?.copyWith(color: subFg));
    } else {
      trailing = Text('- ms', style: t.labelLarge?.copyWith(color: subFg));
    }

    return ExpressiveGroupTile(
      onTap: () {
        AppHaptics.selection();
        setState(() {
          _expandedTag = expanded ? null : route.tag;
        });
      },
      color: selected ? scheme.secondaryContainer : scheme.surfaceContainerHigh,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _CookieBadge(
                icon: _routeIcon(route),
                selected: selected,
                accent: route.dialerProxies.isNotEmpty
                    ? ExpressiveAccent.tertiary
                    : ExpressiveAccent.secondary,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      route.tag,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.bodyLarge?.copyWith(color: fg),
                    ),
                    Text(
                      _routeSubtitle(l10n, route),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.bodySmall?.copyWith(color: subFg),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              trailing,
              if (selected) ...[
                const SizedBox(width: 8),
                Icon(Icons.check_rounded, size: 20, color: fg),
              ],
            ],
          ),
          if (expanded) ...[
            const SizedBox(height: 12),
            if (errorText.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  errorText,
                  style: t.bodySmall?.copyWith(color: red),
                ),
              ),
            ],
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 40,
                    child: TextButton(
                      onPressed: () {
                        AppHaptics.selection();
                        final notifier = ref.read(serversProvider.notifier);
                        unawaited(
                          notifier.setPinnedExitTag(
                            widget.server.id,
                            selected ? null : route.tag,
                          ),
                        );
                      },
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        backgroundColor: selected
                            ? scheme.surface.withValues(alpha: 0.35)
                            : scheme.primaryContainer,
                        foregroundColor: selected
                            ? fg
                            : scheme.onPrimaryContainer,
                      ),
                      child: Text(
                        selected
                            ? l10n.balancerRoutesReset
                            : l10n.balancerRoutesSelect,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SizedBox(
                    height: 40,
                    child: TextButton.icon(
                      onPressed: () {
                        AppHaptics.selection();
                        unawaited(widget.controller.start([route.tag]));
                      },
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        backgroundColor: selected
                            ? scheme.surface.withValues(alpha: 0.2)
                            : scheme.surfaceContainerHighest.withValues(
                                alpha: 0.6,
                              ),
                        foregroundColor: fg,
                      ),
                      icon: const Icon(Icons.network_ping_rounded, size: 18),
                      label: Text(l10n.balancerRoutesCheck),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _CookieBadge extends StatelessWidget {
  const _CookieBadge({
    required this.icon,
    required this.selected,
    required this.accent,
  });

  final IconData icon;
  final bool selected;
  final ExpressiveAccent accent;

  @override
  Widget build(BuildContext context) {
    if (!selected) {
      return ExpressiveIconBadge(icon: icon, accent: accent);
    }
    final scheme = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: 40,
      child: ClipPath(
        clipper: ShapeBorderClipper(
          shape: ExpressiveIconShapeTheme.of(context).border(40),
        ),
        child: ColoredBox(
          color: scheme.primary,
          child: Icon(icon, size: 20, color: scheme.onPrimary),
        ),
      ),
    );
  }
}

class _SheetFrame extends StatelessWidget {
  const _SheetFrame({
    required this.title,
    required this.subtitle,
    this.warning,
    required this.body,
    required this.footer,
  });

  final String title;
  final String subtitle;
  final String? warning;
  final Widget body;
  final Widget footer;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final red = AppTheme.red(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.88,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 14),
              child: Column(
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: t
                        .emphasized(t.titleLarge)
                        ?.copyWith(color: AppTheme.text(context)),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: t.bodyMedium?.copyWith(
                      color: AppTheme.textLight(context),
                    ),
                  ),
                ],
              ),
            ),
            if (warning != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: red.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(ExpressiveShape.large),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.warning_amber_rounded, size: 18, color: red),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          warning!,
                          style: t.bodySmall?.copyWith(color: red),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            Flexible(child: body),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: footer,
            ),
          ],
        ),
      ),
    );
  }
}

class _BottomActionButton extends StatelessWidget {
  const _BottomActionButton({
    required this.running,
    required this.checkLabel,
    required this.stopLabel,
    required this.onPressed,
  });

  final bool running;
  final String checkLabel;
  final String stopLabel;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final red = AppTheme.red(context);
    return SizedBox(
      width: double.infinity,
      height: 48,
      child: FilledButton.tonalIcon(
        onPressed: onPressed,
        style: running
            ? FilledButton.styleFrom(
                backgroundColor: red.withValues(alpha: 0.16),
                foregroundColor: red,
              )
            : FilledButton.styleFrom(
                backgroundColor: scheme.secondaryContainer,
                foregroundColor: scheme.onSecondaryContainer,
              ),
        icon: Icon(
          running ? Icons.stop_rounded : Icons.network_ping_rounded,
          size: 20,
        ),
        label: Text(running ? stopLabel : checkLabel),
      ),
    );
  }
}

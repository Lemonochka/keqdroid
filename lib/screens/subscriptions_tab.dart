import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:keqdroid/shared/ui/app_theme.dart';
import 'package:keqdroid/shared/ui/floating_bar.dart';
import 'package:keqdroid/shared/ui/smooth_fade.dart';
import 'package:keqdroid/shared/ui/reorder_zoom_fix.dart';
import 'package:keqdroid/shared/ui/expressive.dart';
import 'package:keqdroid/shared/ui/expressive_elements.dart';
import 'package:keqdroid/shared/ui/expressive_button_group.dart';
import 'package:keqdroid/shared/ui/expressive_group.dart';
import 'package:keqdroid/shared/ui/tv_focus.dart';
import 'package:keqdroid/shared/ui/update_interval_sheet.dart';
import 'package:keqdroid/shared/ui/horizontal_mouse_scroll.dart';
import 'package:keqdroid/shared/ui/shape_loading_indicator.dart';
import 'package:keqdroid/shared/ui/scrollable_sheet_body.dart';
import 'package:keqdroid/shared/ui/smooth_scroll.dart';
import 'package:keqdroid/shared/ui/server_avatar.dart' show serverProtocolColor;
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../models/subscription.dart';
import '../models/subscription_card_layout.dart';
import '../models/subscription_card_theme.dart';
import '../core/exceptions.dart';
import '../services/card_image_service.dart';
import '../services/file_dialog_service.dart';
import '../platform/platform_bootstrap.dart';
import '../providers/providers.dart';
import 'qr_scan_screen.dart';
import 'settings_tab.dart' show routingScreen;
import 'tv_receive_screen.dart';
import 'tv_send_dialog.dart';
import '../services/tv_handoff.dart';
import '../ui/responsive/desktop_page_layout.dart';
import '../utils/bidi.dart';
import '../utils/error_messages.dart';
import '../utils/external_link.dart';
import '../utils/identity_presets.dart';
import '../utils/import_payload.dart';
import '../utils/protocol_filter.dart';
import '../utils/routing_profiles.dart';
import '../utils/time_ago.dart';
import 'package:keqdroid/shared/ui/liquid_toast.dart';

part 'subscriptions/card_look_sheet.dart';
part 'subscriptions/card_menu.dart';
part 'subscriptions/edit_sheet.dart';
part 'subscriptions/identity_sheet.dart';
part 'subscriptions/protocols_sheet.dart';
part 'subscriptions/share_sheet.dart';

class SubscriptionsTab extends ConsumerWidget {
  const SubscriptionsTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final subsAsync = ref.watch(subscriptionsProvider);
    final orderLocked = ref.watch(
      settingsNotifierProvider.select(
        (a) => a.value?.subscriptionsOrderLocked ?? false,
      ),
    );
    final desktopOrderLocked = PlatformBootstrap.isDesktop && orderLocked;

    final bgColor = AppTheme.bg(context);
    final textColor = AppTheme.text(context);

    // касание карточки зовёт setState у всего списка (startItemDragReorder в reorderable_list.dart), и без
    // тех же экземпляров пять карточек собирались заново: 31-42 мс на Pixel 6a, 18.11.2026
    final items = <int, Widget>{};

    // кнопка действия стоит на линии пилюли, а её отступ панель сообщает после кадра
    return ValueListenableBuilder<double>(
      valueListenable: FloatingBar.bottomInset,
      builder: (context, _, _) => Scaffold(
        backgroundColor: bgColor,
        body: _withFloatingAction(
          context,
          ref,
          SafeArea(
            child: DesktopPageLayout(
              maxWidth: 920,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      tabContentHorizontalInset(),
                      24,
                      tabContentHorizontalInset(),
                      8,
                    ),
                    child: Text(
                      l10n.subscriptionsTitle,
                      style: Theme.of(context).textTheme
                          .emphasized(
                            Theme.of(context).textTheme.headlineMedium,
                          )
                          ?.copyWith(color: textColor),
                    ),
                  ),
                  Expanded(
                    child: subsAsync.when(
                      skipLoadingOnReload: true,
                      loading: () =>
                          const Center(child: ShapeLoadingIndicator()),
                      error: (e, _) => _SubsErrorView(
                        error: e,
                        onRetry: () => ref.invalidate(subscriptionsProvider),
                      ),
                      data: (subs) => subs.isEmpty
                          ? _emptySubsState(context)
                          : SmoothScroll(
                              // низ гаснет под плавающей лентой; системный отступ уже снял SafeArea,
                              // прятать его второй раз значило гасить на 24 dp выше, чем у серверов
                              builder: (context, controller) {
                                final listPadding = EdgeInsets.fromLTRB(
                                  16,
                                  8,
                                  16,
                                  FloatingBar.shown(context)
                                      ? 24 + FloatingBar.clearance(context)
                                      : 100,
                                );
                                return ScrollEdgeFade(
                                  bottom: FloatingBar.shown(context) ? 28 : 0,
                                  child: desktopOrderLocked
                                      ? ListView.builder(
                                          controller: controller,
                                          physics:
                                              const ClampingScrollPhysics(),
                                          padding: listPadding,
                                          itemCount: subs.length,
                                          itemBuilder: (_, i) => items[i] ??=
                                              _listItem(
                                                context,
                                                ref,
                                                subs,
                                                i,
                                                orderLocked: true,
                                              ),
                                        )
                                      : ReorderZoomFix(
                                          builder: (context, fix) =>
                                              ReorderableListView.builder(
                                                scrollController: controller,
                                                physics:
                                                    const ClampingScrollPhysics(),
                                                padding: listPadding,
                                                buildDefaultDragHandles: false,
                                                onReorderStart: (_) {
                                                  ref
                                                      .read(
                                                        subscriptionReorderInProgressProvider
                                                            .notifier,
                                                      )
                                                      .set(true);
                                                },
                                                onReorderEnd: (_) {
                                                  ref
                                                      .read(
                                                        subscriptionReorderInProgressProvider
                                                            .notifier,
                                                      )
                                                      .set(false);
                                                },
                                                // onReorderItem уже поправил newIndex, иначе вычтем единицу дважды
                                                onReorderItem:
                                                    (oldIndex, newIndex) {
                                                      if (desktopOrderLocked) {
                                                        return;
                                                      }
                                                      ref
                                                          .read(
                                                            subscriptionsProvider
                                                                .notifier,
                                                          )
                                                          .reorder(
                                                            oldIndex,
                                                            newIndex,
                                                            fromReorderableList:
                                                                false,
                                                          );
                                                    },
                                                proxyDecorator:
                                                    (child, index, animation) {
                                                      return fix(
                                                        AnimatedBuilder(
                                                          animation: animation,
                                                          builder: (context, child) {
                                                            final scale =
                                                                Tween<double>(
                                                                  begin: 1.0,
                                                                  end: 1.02,
                                                                ).evaluate(
                                                                  CurvedAnimation(
                                                                    parent:
                                                                        animation,
                                                                    curve: Curves
                                                                        .easeOut,
                                                                  ),
                                                                );
                                                            return Transform.scale(
                                                              scale: scale,
                                                              child: Material(
                                                                color: Colors
                                                                    .transparent,
                                                                elevation: 8,
                                                                shadowColor:
                                                                    Colors
                                                                        .black26,
                                                                borderRadius: BorderRadius.circular(
                                                                  ExpressiveShape
                                                                      .largeIncreased,
                                                                ),
                                                                child: child,
                                                              ),
                                                            );
                                                          },
                                                          child: child,
                                                        ),
                                                        animation,
                                                      );
                                                    },
                                                itemCount: subs.length,
                                                itemBuilder: (_, i) =>
                                                    items[i] ??= _listItem(
                                                      context,
                                                      ref,
                                                      subs,
                                                      i,
                                                      orderLocked: false,
                                                    ),
                                              ),
                                        ),
                                );
                              },
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        floatingActionButton: FloatingBar.owns(context)
            ? null
            : TvFocus.fab(
                (fabContext) => FloatingActionButton.extended(
                  heroTag: 'subscriptions_add_fab',
                  backgroundColor: AppTheme.accentContainer(fabContext),
                  foregroundColor: AppTheme.onAccentContainer(fabContext),
                  icon: const Icon(Icons.add_rounded),
                  label: Text(l10n.subscriptionsAddButton),
                  onPressed: () => _showAddSubDialog(context, ref),
                ),
              ),
      ),
    );
  }

  Widget _listItem(
    BuildContext context,
    WidgetRef ref,
    List<Subscription> subs,
    int i, {
    required bool orderLocked,
  }) {
    final sub = subs[i];
    final item = _SubItem(
      sub: sub,
      listIndex: i,
      onDelete: () {
        if (!context.mounted) return;
        unawaited(ref.read(subscriptionsProvider.notifier).remove(sub.id));
      },
      onRefresh: () async {
        if (!context.mounted) return;
        await ref.read(subscriptionsProvider.notifier).refreshTracked(sub);
      },
    );
    return Padding(
      key: ValueKey(sub.id),
      padding: EdgeInsets.only(bottom: i < subs.length - 1 ? 12 : 0),
      child: PlatformBootstrap.isDesktop || orderLocked
          ? item
          : ReorderableDelayedDragStartListener(index: i, child: item),
    );
  }

  // кнопка живёт в панели, страница только отдаёт ей действие
  Widget _withFloatingAction(BuildContext context, WidgetRef ref, Widget body) {
    if (!FloatingBar.owns(context)) return body;
    FloatingBar.actions[1] = () => _showAddSubDialog(context, ref);
    return FloatingBar.shown(context)
        ? FloatingBarHideOnScroll(child: body)
        : body;
  }

  Widget _emptySubsState(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final accentColor = AppTheme.accent(context);
    final textLightColor = AppTheme.textLight(context);

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.subscriptions_rounded,
            size: 48,
            color: accentColor.withValues(alpha: 0.5),
          ),
          const SizedBox(height: 12),
          Text(
            l10n.subscriptionsEmptyTitle,
            style: TextStyle(color: textLightColor),
          ),
          const SizedBox(height: 8),
          Text(
            l10n.subscriptionsEmptyHint,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: textLightColor),
          ),
        ],
      ),
    );
  }

  void _showAddSubDialog(BuildContext context, WidgetRef ref) {
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => _AddSubscriptionSheet(
          onOpenTvReceive: () {
            if (context.mounted) {
              unawaited(TvReceiveScreen.open(context));
            }
          },
          onSendToTv: (tv) async {
            if (context.mounted) {
              await sendSubscriptionToTv(context, ref, tv);
            }
          },
        ),
      ),
    );
  }
}

class _AddSubscriptionSheet extends ConsumerStatefulWidget {
  const _AddSubscriptionSheet({
    required this.onOpenTvReceive,
    required this.onSendToTv,
  });

  final VoidCallback onOpenTvReceive;
  final Future<void> Function(TvPairing tv) onSendToTv;

  @override
  ConsumerState<_AddSubscriptionSheet> createState() =>
      _AddSubscriptionSheetState();
}

class _AddSubscriptionSheetState extends ConsumerState<_AddSubscriptionSheet> {
  final _nameCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();
  // идентичность до первой загрузки: панель с привязкой по HWID считает устройство уже на ней
  var _identity = SubscriptionFetchIdentity.empty;
  bool _loading = false;
  // снек-бар скрыт за модальным барьером, а закрытие шторки потеряло бы URL
  String? _sheetError;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final rawUrl = _urlCtrl.text.trim();
    if (rawUrl.isEmpty) return;
    final normalizedUrl =
        subscriptionUrlFromPastedLine(_urlCtrl.text) ?? rawUrl;
    setState(() {
      _loading = true;
      _sheetError = null;
    });
    try {
      final typedName = _nameCtrl.text.trim();
      final sub = Subscription.create(
        name: typedName.isEmpty ? Uri.parse(normalizedUrl).host : typedName,
        url: normalizedUrl,
        nameIsAuto: typedName.isEmpty,
        fetchIdentity: _identity,
      );
      await ref.read(subscriptionsProvider.notifier).add(sub);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _sheetError = friendlyError(e, context);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final textColor = AppTheme.text(context);
    final accentContainerColor = AppTheme.accentContainer(context);
    final onAccentContainerColor = AppTheme.onAccentContainer(context);

    return ScrollableSheetBody(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: double.infinity,
            child: Text(
              l10n.subscriptionsAddSubscription,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme
                  .emphasized(Theme.of(context).textTheme.titleLarge)
                  ?.copyWith(color: textColor),
            ),
          ),
          const SizedBox(height: 20),
          _subscriptionInputField(
            _nameCtrl,
            l10n.subscriptionNameLabel,
            l10n.subscriptionNameHint,
          ),
          const SizedBox(height: 12),
          _subscriptionInputField(
            _urlCtrl,
            l10n.subscriptionUrlLabel,
            l10n.subscriptionUrlHint,
            technical: true,
            suffix: PlatformBootstrap.isDesktop
                ? null
                : PlatformBootstrap.isTelevision
                ? Builder(
                    builder: (btnCtx) => IconButton(
                      style: TvFocus.iconButtonStyle(
                        btnCtx,
                        color: AppTheme.accent(btnCtx),
                      ),
                      icon: const Icon(Icons.install_mobile_rounded),
                      tooltip: l10n.tvReceiveTitle,
                      onPressed: () {
                        Navigator.pop(context);
                        widget.onOpenTvReceive();
                      },
                    ),
                  )
                : IconButton(
                    icon: Icon(
                      Icons.qr_code_scanner_rounded,
                      color: AppTheme.accent(context),
                    ),
                    tooltip: l10n.qrScanTitle,
                    onPressed: () async {
                      final raw = await QrScanScreen.scan(context);
                      if (raw == null || !context.mounted) return;
                      final tv = TvPairing.parse(raw);
                      if (tv != null) {
                        Navigator.pop(context);
                        await widget.onSendToTv(tv);
                        return;
                      }
                      final uri = Uri.tryParse(raw);
                      if (uri != null &&
                          (uri.scheme == 'http' || uri.scheme == 'https')) {
                        _urlCtrl.text = raw;
                        setState(() => _sheetError = null);
                      } else {
                        setState(
                          () => _sheetError = l10n.qrNotSubscriptionLink,
                        );
                      }
                    },
                  ),
          ),
          const SizedBox(height: 12),
          _IdentityTile(
            identity: _identity,
            onTap: () async {
              final picked = await _showIdentitySheet(
                context,
                initial: _identity,
              );
              if (picked == null || !mounted) return;
              setState(() => _identity = picked);
            },
          ),
          if (_sheetError != null) ...[
            const SizedBox(height: 8),
            Text(
              _sheetError!,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: AppTheme.red(context)),
            ),
          ],
          const SizedBox(height: 24),
          SizedBox(
            width: double.infinity,
            height: 56,
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: accentContainerColor,
                foregroundColor: onAccentContainerColor,
              ),
              onPressed: _loading ? null : _submit,
              child: _loading
                  ? ShapeLoadingIndicator(
                      size: 20,
                      color: onAccentContainerColor,
                    )
                  : Text(
                      l10n.subscriptionsAddAndFetch,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

Widget _subscriptionInputField(
  TextEditingController ctrl,
  String label,
  String hint, {
  Widget? suffix,
  bool technical = false,
}) {
  return TvTextField(
    radius: BorderRadius.circular(ExpressiveShape.large),
    builder: (ctx, canRequestFocus) {
      final textColor = AppTheme.text(ctx);
      final textLightColor = AppTheme.textLight(ctx);
      final cardColor = AppTheme.card(ctx);
      final accentColor = AppTheme.accent(ctx);
      return TextField(
        controller: ctrl,
        canRequestFocus: canRequestFocus,
        textDirection: technical ? technicalInputDirection : null,
        style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(color: textColor),
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          hintTextDirection: technical ? technicalInputDirection : null,
          suffixIcon: suffix,
          labelStyle: TextStyle(color: textLightColor),
          hintStyle: TextStyle(color: textLightColor.withValues(alpha: 0.5)),
          filled: true,
          fillColor: cardColor,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 14,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(ExpressiveShape.large),
            borderSide: BorderSide.none,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(ExpressiveShape.large),
            borderSide: BorderSide.none,
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(ExpressiveShape.large),
            borderSide: BorderSide(color: accentColor, width: 2),
          ),
        ),
      );
    },
  );
}

class _SubsErrorView extends StatelessWidget {
  final Object error;
  final VoidCallback onRetry;
  const _SubsErrorView({required this.error, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final textColor = AppTheme.text(context);
    final textLightColor = AppTheme.textLight(context);
    final redColor = AppTheme.red(context);
    final accentColor = AppTheme.accent(context);

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off_rounded,
              size: 48,
              color: redColor.withValues(alpha: 0.7),
            ),
            const SizedBox(height: 16),
            Text(
              AppLocalizations.of(context)!.errorSubscriptionTitle,
              style: Theme.of(context).textTheme
                  .emphasized(Theme.of(context).textTheme.titleMedium)
                  ?.copyWith(color: textColor),
            ),
            const SizedBox(height: 8),
            Text(
              friendlyError(error, context),
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: textLightColor),
            ),
            const SizedBox(height: 24),
            TextButton.icon(
              onPressed: onRetry,
              icon: Icon(Icons.refresh_rounded, size: 18, color: accentColor),
              label: Text(
                l10n.subscriptionsRetry,
                style: TextStyle(color: accentColor),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _subFormatDate(BuildContext context, DateTime dt) =>
    timeAgo(AppLocalizations.of(context)!, dt);

class _SubAnnounceBanner extends ConsumerWidget {
  const _SubAnnounceBanner({required this.sub});

  final Subscription sub;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final collapsed =
        ref.watch(
          collapsedSubscriptionCardsProvider.select((m) => m[sub.id] ?? false),
        ) ||
        _CardPreviewScope.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.tertiaryContainer,
          borderRadius: ExpressiveShape.radius(ExpressiveShape.medium),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.campaign_rounded,
              size: 18,
              color: Theme.of(context).colorScheme.onTertiaryContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                sub.announce!,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onTertiaryContainer,
                ),
                maxLines: collapsed ? 2 : null,
                overflow: collapsed ? TextOverflow.ellipsis : TextOverflow.clip,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SubExpiredBanner extends StatelessWidget {
  const _SubExpiredBanner({required this.sub});

  final Subscription sub;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return _SubAlertPlate(
      icon: Icons.timer_off_rounded,
      title: sub.expiresAt != null
          ? l10n.subscriptionsExpiredOn(_subFormatDate(context, sub.expiresAt!))
          : l10n.subscriptionsExpired,
      message: l10n.subscriptionsExpiredHint,
    );
  }
}

class _SubRefreshErrorBanner extends ConsumerWidget {
  const _SubRefreshErrorBanner({required this.sub});

  final Subscription sub;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final error = ref.watch(
      subscriptionRefreshErrorsProvider.select((m) => m[sub.id]),
    );
    final collapsed = ref.watch(
      collapsedSubscriptionCardsProvider.select((m) => m[sub.id] ?? false),
    );
    final still = MediaQuery.disableAnimationsOf(context);
    final explained = error == null
        ? null
        : explainErrorLocalized(error, AppLocalizations.of(context)!);
    return AnimatedSwitcher(
      duration: still ? Duration.zero : _subAlertIn,
      reverseDuration: still ? Duration.zero : ExpressiveMotion.durationFast,
      switchInCurve: const SpringCurve(
        ExpressiveMotion.spatialDefault,
        _subAlertIn,
      ),
      switchOutCurve: ExpressiveMotion.emphasizedAccelerate.flipped,
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.topCenter,
        children: [...previous, ?current],
      ),
      // пружина перелетает за 1: высота пусть перелетает, прозрачность нет
      transitionBuilder: (child, animation) => AnimatedBuilder(
        animation: animation,
        builder: (context, child) => ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: math.max(0.0, animation.value),
            child: Opacity(
              opacity: animation.value.clamp(0.0, 1.0),
              child: child,
            ),
          ),
        ),
        child: child,
      ),
      // у истёкшей подписки отказ обновления ожидаем, плашки про срок хватает
      child: explained == null || sub.isExpired
          ? const SizedBox(key: ValueKey(false), width: double.infinity)
          : _SubAlertPlate(
              key: const ValueKey(true),
              icon: Icons.error_rounded,
              title: explained.title,
              message: explained.message,
              messageMaxLines: collapsed ? 2 : null,
            ),
    );
  }
}

const _subAlertIn = Duration(milliseconds: 450);

class _SubAlertPlate extends StatelessWidget {
  const _SubAlertPlate({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.messageMaxLines,
  });

  final IconData icon;
  final String title;
  final String message;
  final int? messageMaxLines;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final ink = scheme.onErrorContainer;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: scheme.errorContainer,
          borderRadius: ExpressiveShape.radius(ExpressiveShape.medium),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: ink),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: textTheme
                        .emphasized(textTheme.bodyMedium)
                        ?.copyWith(color: ink),
                  ),
                  Text(
                    message,
                    style: textTheme.bodyMedium?.copyWith(color: ink),
                    maxLines: messageMaxLines,
                    overflow: messageMaxLines == null
                        ? null
                        : TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

bool _subIsInsecureHttp(Subscription sub) =>
    sub.url.trim().toLowerCase().startsWith('http://');

Future<void> _subOpenProviderLink(BuildContext context, String url) async {
  final messenger = AppSnack.of(context);
  final l10n = AppLocalizations.of(context)!;
  final ok = await openExternalLink(url);
  if (ok) return;
  messenger.showSnackBar(
    SnackBar(content: Text(l10n.subscriptionsLinkOpenFailed)),
  );
}

String _subFormatExpiry(BuildContext context, DateTime dt) {
  final l10n = AppLocalizations.of(context)!;
  final diff = dt.difference(DateTime.now());
  if (diff.isNegative) return l10n.subscriptionsExpired;
  if (diff.inDays >= 1) return l10n.subscriptionsInDays(diff.inDays);
  if (diff.inHours >= 1) return l10n.subscriptionsInHours(diff.inHours);
  return l10n.subscriptionsSoon;
}

class _SubCardDetails extends ConsumerStatefulWidget {
  const _SubCardDetails({required this.sub, required this.onSwitchToHttps});

  final Subscription sub;

  final VoidCallback onSwitchToHttps;

  @override
  ConsumerState<_SubCardDetails> createState() => _SubCardDetailsState();
}

class _SubCardDetailsState extends ConsumerState<_SubCardDetails>
    with SingleTickerProviderStateMixin {
  var _shut = false;
  late final AnimationController _open = AnimationController.unbounded(
    vsync: this,
    value:
        (ref.read(collapsedSubscriptionCardsProvider)[widget.sub.id] ?? false)
        ? 0
        : 1,
  );

  @override
  void dispose() {
    _open.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sub = widget.sub;
    final onSwitchToHttps = widget.onSwitchToHttps;
    final l10n = AppLocalizations.of(context)!;
    final collapsed = ref.watch(
      collapsedSubscriptionCardsProvider.select((m) => m[sub.id] ?? false),
    );
    ref.listen(
      collapsedSubscriptionCardsProvider.select((m) => m[sub.id] ?? false),
      (_, next) {
        _shut = false;
        if (MediaQuery.disableAnimationsOf(context)) {
          _open.value = next ? 0 : 1;
        } else {
          ExpressiveMotion.springTo(
            _open,
            next ? 0 : 1,
            snapToEnd: true,
            spring: next
                ? ExpressiveMotion.fold
                : ExpressiveMotion.spatialDefault,
          );
        }
      },
    );
    final profile = profileForSubscription(
      ref.watch(routingProfilesProvider).value ?? const [],
      sub.id,
    );
    final pct = sub.usagePercent;
    final showsUsage = sub.showsCard(SubscriptionCardElement.usage);
    final textColor = AppTheme.text(context);
    final textLightColor = AppTheme.textLight(context);
    final accentColor = AppTheme.accent(context);
    final redColor = AppTheme.red(context);
    final orangeColor = AppTheme.orange(context);
    return AnimatedBuilder(
      animation: _open,
      builder: (context, details) {
        final v = _open.value;
        // отдача пружины снова приоткрывала бы свёрнутое: дошли до нуля, дальше пружинит один край
        if (collapsed && v <= 0) _shut = true;
        final open = collapsed && (_shut || !_open.isAnimating)
            ? 0.0
            : math.max(0.0, v);
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (open > 0)
              ClipRect(
                child: Align(
                  alignment: Alignment.topCenter,
                  heightFactor: open,
                  child: details,
                ),
              ),
            SizedBox(
              height: math.max(
                0.0,
                10 * (1 - math.min(open, 1.0)) + math.min(0.0, v) * 60,
              ),
            ),
          ],
        );
      },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (sub.usedDisplay != null && showsUsage)
              // LtrBlock: в фарси Row зеркалился и выходило / 100 GiB 621.8 GiB
              LtrBlock(
                // числа не переносим, а в узком окне с крупным шрифтом ужимаем: строка вылезала на 100 px
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        sub.usedDisplay!,
                        style: Theme.of(context).textTheme
                            .emphasized(
                              Theme.of(context).textTheme.headlineSmall,
                            )
                            ?.copyWith(color: textColor),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '/ ${sub.limitDisplay}',
                        style: Theme.of(
                          context,
                        ).textTheme.bodyMedium?.copyWith(color: textLightColor),
                      ),
                    ],
                  ),
                ),
              ),
            if (_subIsInsecureHttp(sub))
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: [
                    Icon(Icons.lock_open_rounded, size: 14, color: orangeColor),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        l10n.subInsecureHttpWarning,
                        style: Theme.of(
                          context,
                        ).textTheme.bodySmall?.copyWith(color: orangeColor),
                      ),
                    ),
                    TextButton(
                      onPressed: onSwitchToHttps,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      child: Text(
                        l10n.subSwitchToHttps,
                        style: Theme.of(
                          context,
                        ).textTheme.bodySmall?.copyWith(color: accentColor),
                      ),
                    ),
                  ],
                ),
              ),
            if (pct != null && showsUsage) ...[
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(ExpressiveShape.extraSmall),
                child: LinearProgressIndicator(
                  value: pct,
                  minHeight: 5,
                  backgroundColor: accentColor.withValues(alpha: 0.2),
                  valueColor: AlwaysStoppedAnimation(
                    pct > 0.9
                        ? redColor
                        : pct > 0.7
                        ? orangeColor
                        : accentColor,
                  ),
                ),
              ),
            ],
            if (sub.showsCard(SubscriptionCardElement.meta)) ...[
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, box) {
                  final expiryRow = Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (sub.expiresAt != null) ...[
                        Icon(
                          Icons.timer_rounded,
                          size: 14,
                          color: sub.isExpired ? redColor : textLightColor,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            sub.isExpired
                                ? l10n.subscriptionsExpired
                                : _subFormatExpiry(context, sub.expiresAt!),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.labelMedium
                                ?.copyWith(
                                  color: sub.isExpired
                                      ? redColor
                                      : textLightColor,
                                ),
                          ),
                        ),
                      ],
                    ],
                  );
                  final updatedText = sub.lastUpdatedAt == null
                      ? null
                      : Text(
                          _subFormatDate(context, sub.lastUpdatedAt!),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelMedium
                              ?.copyWith(color: textLightColor),
                        );
                  if (box.maxWidth < 240 &&
                      sub.expiresAt != null &&
                      updatedText != null) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        expiryRow,
                        const SizedBox(height: 4),
                        updatedText,
                      ],
                    );
                  }
                  return Row(
                    children: [
                      // срок ужимается, а не вылезает за карточку в узком окне с крупным шрифтом
                      Expanded(child: expiryRow),
                      if (updatedText != null) ...[
                        const SizedBox(width: 8),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: box.maxWidth * 0.55,
                          ),
                          child: updatedText,
                        ),
                      ],
                    ],
                  );
                },
              ),
            ],
            if (sub.showsCard(SubscriptionCardElement.actions) &&
                (!sub.isLocal ||
                    profile != null ||
                    sub.webPageUrl != null ||
                    sub.supportUrl != null)) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (!sub.isLocal)
                    _CardChip(
                      icon: Icons.update_rounded,
                      label: sub.autoUpdate
                          ? l10n.subscriptionsIntervalShort(
                              sub.updateIntervalHours,
                            )
                          : l10n.subscriptionsOff,
                      accent: ExpressiveAccent.primary,
                      muted: !sub.autoUpdate,
                      onTap: () => showUpdateIntervalSheet(context, ref, sub),
                    ),
                  if (profile != null)
                    _CardChip(
                      icon: Icons.alt_route_rounded,
                      label: profile.name,
                      onTap: () {
                        ref
                            .read(expandedRoutingProfilesProvider.notifier)
                            .update((m) => {...m, profile.id: true});
                        Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                routingScreen(focusProfileId: profile.id),
                          ),
                        );
                      },
                    ),
                  if (sub.webPageUrl != null)
                    _CardChip(
                      icon: Icons.open_in_new_rounded,
                      label: l10n.subscriptionsProviderPage,
                      accent: ExpressiveAccent.secondary,
                      onTap: () =>
                          _subOpenProviderLink(context, sub.webPageUrl!),
                    ),
                  if (sub.supportUrl != null)
                    _CardChip(
                      icon: Icons.support_agent_rounded,
                      label: l10n.subscriptionsSupport,
                      accent: ExpressiveAccent.tertiary,
                      onTap: () =>
                          _subOpenProviderLink(context, sub.supportUrl!),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

Widget _subHeaderDragTarget({
  required bool isDesktop,
  required int listIndex,
  required Widget child,
}) {
  if (!isDesktop) {
    return Expanded(child: child);
  }
  return Expanded(
    child: ReorderableDelayedDragStartListener(index: listIndex, child: child),
  );
}

class _SubCardHeader extends ConsumerWidget {
  const _SubCardHeader({
    required this.sub,
    required this.listIndex,
    required this.onRefresh,
    required this.onShowMenu,
  });

  final Subscription sub;
  final int listIndex;
  final Future<void> Function() onRefresh;

  final VoidCallback onShowMenu;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final collapsed = ref.watch(
      collapsedSubscriptionCardsProvider.select((m) => m[sub.id] ?? false),
    );
    final isRefreshing = ref.watch(
      subscriptionRefreshingIdsProvider.select((ids) => ids.contains(sub.id)),
    );
    final refreshError = ref.watch(
      subscriptionRefreshErrorsProvider.select((m) => m[sub.id]),
    );
    final hasRefreshError = refreshError != null;
    final textColor = AppTheme.text(context);
    final textLightColor = AppTheme.textLight(context);
    final accentColor = AppTheme.accent(context);
    final redColor = AppTheme.red(context);
    final isDesktop = PlatformBootstrap.isDesktop;
    final orderLocked = ref.watch(
      settingsNotifierProvider.select(
        (a) => a.value?.subscriptionsOrderLocked ?? false,
      ),
    );
    final canDragDesktop = isDesktop && !orderLocked;
    void toggleFold() => ref
        .read(collapsedSubscriptionCardsProvider.notifier)
        .update((m) => {...m, sub.id: !collapsed});
    return LayoutBuilder(
      builder: (context, box) {
        final compact = box.maxWidth < 260;
        final refreshStyle = TvFocus.iconButtonStyle(
          context,
          color: hasRefreshError ? redColor : textLightColor,
        );
        final menuStyle = TvFocus.iconButtonStyle(
          context,
          color: textLightColor,
        );
        const shrink = MaterialTapTargetSize.shrinkWrap;
        return Padding(
          padding: compact
              ? const EdgeInsets.fromLTRB(10, 14, 6, 0)
              : EdgeInsets.fromLTRB(16, 14, isDesktop ? 16 : 8, 0),
          child: Row(
            children: [
              if (canDragDesktop) ...[
                ReorderableDragStartListener(
                  index: listIndex,
                  child: Padding(
                    padding: EdgeInsetsDirectional.only(end: compact ? 2 : 6),
                    child: Icon(
                      Icons.drag_handle_rounded,
                      size: compact ? 18 : 22,
                      color: textLightColor,
                    ),
                  ),
                ),
              ],
              _subHeaderDragTarget(
                isDesktop: canDragDesktop,
                listIndex: listIndex,
                child: Row(
                  children: [
                    TvTappable(
                      onTap: toggleFold,
                      radius: BorderRadius.circular(10),
                      child: GestureDetector(
                        onTap: toggleFold,
                        child: AnimatedRotation(
                          turns: collapsed ? -0.25 : 0,
                          duration: ExpressiveMotion.durationFast,
                          curve: ExpressiveMotion.emphasized,
                          child: Builder(
                            builder: (context) => Icon(
                              Icons.expand_more_rounded,
                              size: 20,
                              color:
                                  TvFocusHighlight.containerOf(context) != null
                                  ? Theme.of(context).colorScheme.onSurface
                                  : textLightColor,
                            ),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(width: compact ? 4 : 8),
                    Expanded(
                      child: GestureDetector(
                        onTap: toggleFold,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              sub.name,
                              style: Theme.of(context).textTheme
                                  .emphasized(
                                    Theme.of(context).textTheme.titleMedium,
                                  )
                                  ?.copyWith(color: textColor),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (sub.providerSubtitle != null)
                              Text(
                                sub.providerSubtitle!,
                                style: Theme.of(context).textTheme.labelMedium
                                    ?.copyWith(color: textLightColor),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(width: compact ? 2 : (isDesktop ? 12 : 4)),
              if (!sub.isLocal)
                IconButton(
                  style: compact
                      ? refreshStyle.copyWith(tapTargetSize: shrink)
                      : refreshStyle,
                  icon: isRefreshing
                      ? ShapeLoadingIndicator(size: 18, color: accentColor)
                      : const Icon(Icons.refresh_rounded, size: 20),
                  onPressed: isRefreshing
                      ? null
                      : () async {
                          try {
                            await onRefresh();
                          } catch (e) {
                            if (!context.mounted) return;
                            AppSnack.of(context).showSnackBar(
                              SnackBar(
                                content: Text(friendlyError(e, context)),
                                backgroundColor: redColor,
                              ),
                            );
                          }
                        },
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: compact
                      ? const BoxConstraints.tightFor(width: 32, height: 32)
                      : const BoxConstraints(minWidth: 36, minHeight: 36),
                ),
              if (!sub.isLocal)
                SizedBox(width: compact ? 0 : (isDesktop ? 10 : 4)),
              IconButton(
                icon: const Icon(Icons.more_vert_rounded, size: 20),
                style: compact
                    ? menuStyle.copyWith(tapTargetSize: shrink)
                    : menuStyle,
                tooltip: l10n.subscriptionsCardMenu,
                onPressed: () => onShowMenu(),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: compact
                    ? const BoxConstraints.tightFor(width: 32, height: 32)
                    : const BoxConstraints(minWidth: 36, minHeight: 36),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SubItem extends ConsumerStatefulWidget {
  final Subscription sub;
  final int listIndex;
  final VoidCallback onDelete;
  final Future<void> Function() onRefresh;

  const _SubItem({
    required this.sub,
    required this.listIndex,
    required this.onDelete,
    required this.onRefresh,
  });

  @override
  ConsumerState<_SubItem> createState() => _SubItemState();
}

class _SubItemState extends ConsumerState<_SubItem> {
  Future<void> _switchToHttps() async {
    final httpsUrl = widget.sub.url.trim().replaceFirst(
      RegExp(r'^http://', caseSensitive: false),
      'https://',
    );
    await ref
        .read(subscriptionsProvider.notifier)
        .editMeta(widget.sub.id, url: httpsUrl);
    if (!mounted) return;
    try {
      await widget.onRefresh();
    } catch (e) {
      if (!mounted) return;
      AppSnack.of(context).showSnackBar(
        SnackBar(
          content: Text(friendlyError(e, context)),
          backgroundColor: AppTheme.red(context),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final sub = widget.sub;
    final cardColor = AppTheme.card(context);
    final cardTheme = resolveCardTheme(sub.cardThemeId);
    final cardRadius = BorderRadius.circular(ExpressiveShape.largeIncreased);

    return RepaintBoundary(
      child: Container(
        decoration: BoxDecoration(
          color: cardColor,
          borderRadius: cardRadius,
          boxShadow: [
            BoxShadow(
              color: Theme.of(
                context,
              ).colorScheme.shadow.withValues(alpha: 0.10),
              blurRadius: 12,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Stack(
          children: [
            if (!cardTheme.isPlain)
              Positioned.fill(
                child: ClipRRect(
                  borderRadius: cardRadius,
                  // как у шапки группы серверов: на ПК без слоя край картинки светился полоской,
                  // заметнее всего пока карточка сворачивается
                  clipBehavior: PlatformBootstrap.isDesktop
                      ? Clip.antiAliasWithSaveLayer
                      : Clip.antiAlias,
                  child: Stack(
                    fit: StackFit.expand,
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        left: -1,
                        top: -1,
                        right: -1,
                        bottom: -1,
                        child: IgnorePointer(
                          child: cardTheme.background(
                            context,
                            veil: sub.cardVeil,
                            cacheArt: PlatformBootstrap.isDesktop,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _SubCardHeader(
                  sub: sub,
                  listIndex: widget.listIndex,
                  onRefresh: widget.onRefresh,
                  onShowMenu: () => _showCardMenu(context),
                ),
                if (sub.announce != null &&
                    sub.showsCard(SubscriptionCardElement.announce))
                  _SubAnnounceBanner(sub: sub),
                if (sub.isExpired) _SubExpiredBanner(sub: sub),
                _SubRefreshErrorBanner(sub: sub),
                _SubCardDetails(sub: sub, onSwitchToHttps: _switchToHttps),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showEditDialog(BuildContext context) =>
      _showSubscriptionEditSheet(context, ref, widget.sub);

  void _showCardMenu(BuildContext context) {
    final settings = ref.read(settingsNotifierProvider).value;
    final showUnlock =
        PlatformBootstrap.isDesktop &&
        (settings?.subscriptionsOrderLocked ?? false);
    _showSubscriptionCardMenu(
      context,
      sub: widget.sub,
      onEdit: () => _showEditDialog(context),
      onShare: () => _showShareSheet(context),
      onDelete: () => _showDeleteConfirmation(context),
      onUnlockOrder: showUnlock
          ? () {
              final cur = ref.read(settingsNotifierProvider).value;
              if (cur == null) return;
              unawaited(
                ref
                    .read(settingsNotifierProvider.notifier)
                    .save(cur.copyWith(subscriptionsOrderLocked: false)),
              );
            }
          : null,
    );
  }

  void _showShareSheet(BuildContext context) => _showSubscriptionShareSheet(
    context,
    sub: widget.sub,
    currentSub: () => widget.sub,
  );

  void _showDeleteConfirmation(BuildContext context) =>
      _showSubscriptionDeleteDialog(
        context,
        sub: widget.sub,
        onConfirmed: () => widget.onDelete(),
      );
}

class _CardThemePicker extends StatefulWidget {
  final String currentId;

  final ValueChanged<String> onSelect;

  final String subscriptionId;

  final bool inServers;
  final ValueChanged<bool> onInServersChanged;

  final CardVeil veil;

  const _CardThemePicker({
    required this.currentId,
    required this.onSelect,
    required this.subscriptionId,
    required this.inServers,
    required this.onInServersChanged,
    required this.veil,
  });

  @override
  State<_CardThemePicker> createState() => _CardThemePickerState();
}

class _CardThemePickerState extends State<_CardThemePicker> {
  String? _error;

  // гифка или видео перекодируются несколько секунд
  var _busy = false;

  final CarouselController _carousel = CarouselController();

  @override
  void dispose() {
    _carousel.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    final l10n = AppLocalizations.of(context)!;
    final CardImageResult result;
    setState(() => _busy = true);
    try {
      result = await CardImageService.pick(
        subscriptionId: widget.subscriptionId,
      );
    } catch (e) {
      if (mounted) setState(() => _error = friendlyErrorDetailed(e, context));
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (result.cancelled || !mounted) return;

    final rejection = result.rejection;
    if (rejection != null) {
      setState(
        () => _error = switch (rejection) {
          CardImageRejection.aspect => l10n.cardImageRejectAspect,
          CardImageRejection.tooSmall => l10n.cardImageRejectSmall(
            CardImageService.minWidth,
          ),
          CardImageRejection.tooLarge => l10n.cardImageRejectLarge(
            CardImageService.maxWidth,
          ),
          CardImageRejection.unreadable => l10n.cardImageRejectUnreadable,
        },
      );
      return;
    }
    setState(() => _error = null);
    widget.onSelect(result.theme!.id);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final currentId = widget.currentId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Text(
            l10n.subscriptionCardThemeTitle,
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: AppTheme.textLight(context),
            ),
          ),
        ),
        SizedBox(
          height: _cardThemeCarouselHeight,
          child: HorizontalMouseScroll(
            controller: _carousel,
            child: CarouselView.weighted(
              controller: _carousel,
              flexWeights: const [3, 2, 1],
              consumeMaxWeight: true,
              itemSnapping: true,
              padding: const EdgeInsets.all(ExpressiveSpacing.extraSmall),
              shape: RoundedRectangleBorder(
                borderRadius: ExpressiveShape.radius(
                  ExpressiveShape.extraLarge,
                ),
              ),
              backgroundColor: AppTheme.card(context),
              onTap: (index) {
                if (index == 0) {
                  if (!_busy) unawaited(_pick());
                  return;
                }
                final theme = kSubscriptionCardThemes[index - 1];
                widget.onSelect(theme.id == currentId ? '' : theme.id);
              },
              children: [
                _CustomImageSlot(themeId: currentId, busy: _busy),
                for (final theme in kSubscriptionCardThemes)
                  _CardThemeSlot(
                    theme: theme,
                    veil: widget.veil,
                    selected: theme.id == currentId,
                  ),
              ],
            ),
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(left: 4, top: 8),
            child: Text(
              _error!,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: AppTheme.red(context)),
            ),
          ),
        if (!resolveCardTheme(currentId).isPlain)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: SwitchListTile(
              contentPadding: const EdgeInsets.only(left: 4, right: 0),
              dense: true,
              value: widget.inServers,
              onChanged: widget.onInServersChanged,
              title: Text(
                l10n.subscriptionCardThemeInServers,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
          ),
      ],
    );
  }
}

const _cardThemeCarouselHeight = 88.0;

class _CarouselLabel extends StatelessWidget {
  const _CarouselLabel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: ExpressiveSpacing.large,
        ),
        child: child,
      ),
    );
  }
}

class _CardThemeRing extends StatelessWidget {
  const _CardThemeRing();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: ExpressiveShape.radius(ExpressiveShape.extraLarge),
        border: Border.all(color: AppTheme.accent(context), width: 3),
      ),
    );
  }
}

class _CardThemeSlot extends StatelessWidget {
  const _CardThemeSlot({
    required this.theme,
    required this.veil,
    required this.selected,
  });

  final SubscriptionCardTheme theme;
  final CardVeil veil;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Stack(
      fit: StackFit.expand,
      children: [
        theme.background(context, veil: veil),
        if (theme.isPlain)
          _CarouselLabel(
            child: Text(
              l10n.subscriptionCardThemeNone,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.clip,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: AppTheme.textLight(context),
              ),
            ),
          ),
        if (selected) const _CardThemeRing(),
      ],
    );
  }
}

class _CustomImageSlot extends StatelessWidget {
  final String themeId;
  final bool busy;

  const _CustomImageSlot({required this.themeId, required this.busy});

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accent(context);
    final selected = themeId.startsWith(SubscriptionCardTheme.filePrefix);

    return Stack(
      fit: StackFit.expand,
      children: [
        FutureBuilder<String?>(
          // ключ по id: иначе после смены картинки FutureBuilder показывал бы старую
          key: ValueKey(themeId),
          future: CardImageService.resolvePath(themeId),
          builder: (context, snapshot) {
            final path = snapshot.data;
            if (path == null) {
              return _CarouselLabel(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      selected
                          ? Icons.image_not_supported_rounded
                          : Icons.add_photo_alternate_rounded,
                      size: ExpressiveIconSize.large,
                      color: accent,
                    ),
                    const SizedBox(height: ExpressiveSpacing.extraSmall),
                    Text(
                      CardImageService.sizeHint,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.clip,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: AppTheme.textLight(context),
                      ),
                    ),
                  ],
                ),
              );
            }
            return Stack(
              fit: StackFit.expand,
              children: [
                Image(
                  image: SubscriptionCardTheme.coverImage(
                    SubscriptionCardTheme.isVideoFile(path)
                        ? SubscriptionCardTheme.posterFor(path)
                        : path,
                  ),
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
                Align(
                  alignment: AlignmentDirectional.bottomStart,
                  child: Padding(
                    padding: const EdgeInsets.all(ExpressiveSpacing.small),
                    child: Icon(
                      selected
                          ? Icons.check_circle_rounded
                          : Icons.edit_rounded,
                      size: ExpressiveIconSize.medium,
                      color: accent,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
        if (selected) const _CardThemeRing(),
        if (busy) const Center(child: ShapeLoadingIndicator(size: 40)),
      ],
    );
  }
}

class _CardChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final ExpressiveAccent accent;

  final bool muted;

  const _CardChip({
    required this.icon,
    required this.label,
    required this.onTap,
    this.accent = ExpressiveAccent.primary,
    this.muted = false,
  });

  @override
  Widget build(BuildContext context) => TvFocusHighlight(
    radius: ExpressiveShape.radius(ExpressiveShape.small),
    child: Builder(builder: _buildChip),
  );

  Widget _buildChip(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = muted
        ? scheme.surfaceContainerHighest
        : accent.container(scheme);
    final fg = muted ? scheme.onSurfaceVariant : accent.onContainer(scheme);
    final shape = ExpressiveShape.radius(ExpressiveShape.small);

    return Material(
      color: bg,
      borderRadius: shape,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: fg),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(
                    context,
                  ).textTheme.labelMedium?.copyWith(color: fg),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

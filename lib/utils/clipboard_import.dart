import 'dart:async';

import 'package:flutter/material.dart';
import 'package:keqdroid/shared/ui/expressive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../models/routing_profile.dart';
import '../models/subscription.dart';
import '../providers/providers.dart';
import 'error_messages.dart';
import 'import_payload.dart';
import 'provider_routing.dart';
import 'package:keqdroid/shared/ui/liquid_toast.dart';
import 'package:keqdroid/shared/ui/shape_loading_indicator.dart';

Future<void> pasteSubscriptionFromClipboard(
  BuildContext context,
  WidgetRef ref,
) async {
  final data = await Clipboard.getData(Clipboard.kTextPlain);
  final text = data?.text?.trim() ?? '';
  if (text.isEmpty || !context.mounted) return;
  final l10n = AppLocalizations.of(context)!;
  final url = subscriptionUrlFromPastedLine(text);
  if (url == null) {
    _toast(context, l10n.clipboardNoSubscriptionLink);
    return;
  }
  final uri = Uri.parse(url);
  final host = uri.host.isNotEmpty ? uri.host : url;
  final busy = _Busy(context);
  String? message;
  try {
    final sub = Subscription.create(
      name: host,
      url: url,
      nameIsAuto: true,
    );
    await ref.read(subscriptionsProvider.notifier).add(sub);
    message = l10n.qrSubscriptionAdded(host);
  } catch (e) {
    if (context.mounted) message = friendlyError(e, context);
  } finally {
    busy.finish(message);
  }
}

Future<List<String>> pasteRoutingFromClipboard(
  BuildContext context,
  WidgetRef ref,
) async {
  final data = await Clipboard.getData(Clipboard.kTextPlain);
  final raw = data?.text?.trim() ?? '';
  if (raw.isEmpty || !context.mounted) return const [];
  final l10n = AppLocalizations.of(context)!;
  final profilesNotifier = ref.read(routingProfilesProvider.notifier);
  final expandedNotifier = ref.read(expandedRoutingProfilesProvider.notifier);
  final links = routingCandidatesFromClipboard(raw);
  if (links.isEmpty) {
    _toast(context, l10n.clipboardNoRoutingLink);
    return const [];
  }
  final created = <RoutingProfile>[];
  var hasBroken = false;
  for (final link in links) {
    final parsed = parseProviderRouting(link);
    if (parsed is ProviderRoutingOff) continue;
    if (parsed is! ProviderRoutingRules) {
      hasBroken = true;
      continue;
    }
    created.add(
      RoutingProfile.create(
        name: parsed.name ?? l10n.routingProfileNew,
        finalOutbound: parsed.finalOutbound,
        routes: parsed.routes,
      ),
    );
  }
  if (created.isEmpty && !hasBroken) {
    _toast(context, l10n.clipboardNoRoutingLink);
    return const [];
  }
  final busy = _Busy(context);
  final addedIds = [for (final p in created) p.id];
  String? message;
  try {
    if (created.isNotEmpty) {
      // отметку ставим до addAll: иначе на кадр сохранения карточка встанет свёрнутой
      expandedNotifier.update(
        (m) => {
          ...m,
          for (final id in addedIds) id: true,
        },
      );
      await profilesNotifier.addAll(created);
    }
    final out = [
      if (created.isNotEmpty)
        l10n.routingProfileImported(created.map((p) => p.name).join(', ')),
      if (hasBroken) l10n.clipboardBrokenRoutingLink,
    ];
    if (out.isNotEmpty) message = out.join('\n');
  } catch (e) {
    if (context.mounted) message = friendlyError(e, context);
  } finally {
    busy.finish(message);
  }
  return addedIds;
}

// false: в буфере не было текста
Future<bool> pasteLinksFromClipboard(
  BuildContext context,
  WidgetRef ref,
) async {
  final data = await Clipboard.getData(Clipboard.kTextPlain);
  final raw = data?.text?.trim() ?? '';
  if (raw.isEmpty) return false;
  if (!context.mounted) return true;
  final l10n = AppLocalizations.of(context)!;
  final busy = _Busy(context);
  String? message;
  try {
    final result = await importPastedLinksInto(
      ref,
      raw,
      routingFallbackName: l10n.routingProfileNew,
    );
    if (context.mounted) {
      final error = result.firstError;
      final lines = [
        ?pastedLinksSummary(l10n, result),
        if (error != null) friendlyError(error, context),
      ];
      if (lines.isNotEmpty) message = lines.join('\n');
    }
  } finally {
    busy.finish(message);
  }
  return true;
}

class PastedLinksResult {
  final List<String> subscriptionHosts;
  final List<String> routingProfiles;
  final int serversAdded;
  final int serversTotal;
  final Object? firstError;

  const PastedLinksResult({
    required this.subscriptionHosts,
    this.routingProfiles = const [],
    required this.serversAdded,
    required this.serversTotal,
    required this.firstError,
  });

  int get added =>
      subscriptionHosts.length + routingProfiles.length + serversAdded;
}

Future<PastedLinksResult> importPastedLinks(
  String raw, {
  required Future<void> Function(String url) addSubscription,
  required Future<void> Function(String config) addServer,
  Future<String?> Function(String link)? addRoutingProfile,
  Future<String?> Function(String raw)? addProfile,
}) async {
  if (addProfile != null) {
    String? profile;
    Object? failed;
    try {
      profile = await addProfile(raw);
    } catch (e) {
      failed = e;
    }
    if (profile != null || failed != null) {
      return PastedLinksResult(
        subscriptionHosts: [?profile],
        serversAdded: 0,
        serversTotal: 0,
        firstError: failed,
      );
    }
  }
  final hosts = <String>[];
  final profiles = <String>[];
  var serversAdded = 0;
  var serversTotal = 0;
  Object? firstError;
  for (final part in splitServerImportPayload(raw)) {
    final url = subscriptionUrlFromPastedLine(part);
    try {
      if (url != null) {
        await addSubscription(url);
        hosts.add(Uri.parse(url).host);
      } else if (addRoutingProfile != null && isRoutingLink(part)) {
        final name = await addRoutingProfile(part);
        if (name != null) profiles.add(name);
      } else {
        serversTotal++;
        await addServer(part);
        serversAdded++;
      }
    } catch (e) {
      firstError ??= e;
    }
  }
  return PastedLinksResult(
    subscriptionHosts: hosts,
    routingProfiles: profiles,
    serversAdded: serversAdded,
    serversTotal: serversTotal,
    firstError: firstError,
  );
}

Future<PastedLinksResult> importPastedLinksInto(
  WidgetRef ref,
  String raw, {
  required String routingFallbackName,
}) {
  return importPastedLinks(
    raw,
    addSubscription: (url) => ref
        .read(subscriptionsProvider.notifier)
        .add(
          Subscription.create(
            name: Uri.parse(url).host,
            url: url,
            nameIsAuto: true,
          ),
        ),
    addServer: (config) => ref.read(serversProvider.notifier).addManual(config),
    addRoutingProfile: (link) =>
        importRoutingLink(ref, link, fallbackName: routingFallbackName),
    addProfile: (text) => ref
        .read(subscriptionsProvider.notifier)
        .importProfile(text, name: 'Clash'),
  );
}

// routing/off во вставке выключать нечего: такую ссылку шлёт подписка, а не пользователь
Future<String?> importRoutingLink(
  WidgetRef ref,
  String link, {
  required String fallbackName,
}) async {
  final profile = await _importRoutingProfile(
    ref.read(routingProfilesProvider.notifier),
    link,
    fallbackName: fallbackName,
  );
  return profile?.name;
}

Future<RoutingProfile?> _importRoutingProfile(
  RoutingProfilesNotifier notifier,
  String link, {
  required String fallbackName,
}) async {
  final parsed = parseProviderRouting(link);
  if (parsed is ProviderRoutingOff) return null;
  if (parsed is! ProviderRoutingRules) {
    throw const FormatException('Routing profile link is broken');
  }
  return notifier.addFromRules(parsed, fallbackName);
}

String? pastedLinksSummary(AppLocalizations l10n, PastedLinksResult result) {
  final lines = [
    if (result.subscriptionHosts.isNotEmpty)
      l10n.qrSubscriptionAdded(result.subscriptionHosts.join(', ')),
    if (result.routingProfiles.isNotEmpty)
      l10n.routingProfileImported(result.routingProfiles.join(', ')),
    if (result.serversTotal > 0)
      l10n.serversImportedSummary(result.serversAdded, result.serversTotal),
  ];
  return lines.isEmpty ? null : lines.join('\n');
}

SnackBar _bar(
  Widget content, {
  Duration duration = const Duration(seconds: 4),
}) => SnackBar(
  content: content,
  duration: duration,
  behavior: SnackBarBehavior.floating,
  shape: RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(ExpressiveShape.medium),
  ),
);

void _toast(BuildContext context, String msg) =>
    AppSnack.of(context).showSnackBar(_bar(Text(msg)));

// подписка добавляется только после скачивания, и несколько секунд не видно ничего;
// сервер добавляется сразу, поэтому загрузка с задержкой, иначе мелькала бы на кадр
class _Busy {
  _Busy(BuildContext context) : _snack = AppSnack.of(context) {
    final label = AppLocalizations.of(context)!.clipboardAdding;
    _delay = Timer(const Duration(milliseconds: 300), () {
      _shown = true;
      _snack.showSnackBar(
        _bar(
          Row(
            children: [
              const ShapeLoadingIndicator(size: 22),
              const SizedBox(width: 12),
              Expanded(child: Text(label)),
            ],
          ),
          duration: const Duration(minutes: 2),
        ),
      );
    });
  }

  final AppSnack _snack;
  late final Timer _delay;
  var _shown = false;

  // итог встаёт на место загрузки: спрятать её и показать итог отдельно значило пустую секунду в Модерне
  void finish(String? message) {
    _delay.cancel();
    if (message != null) {
      _snack.showSnackBar(_bar(Text(message)), replace: _shown);
    } else if (_shown) {
      _snack.hideCurrent();
    }
  }
}

part of '../settings_tab.dart';

Widget _geoBasesTile(BuildContext context) => ExpressiveActionTile(
  icon: Icons.public_rounded,
  title: AppLocalizations.of(context)!.geoBasesTitle,
  onTap: () => Navigator.push(
    context,
    MaterialPageRoute<void>(builder: (_) => const GeoBasesScreen()),
  ),
);

final geoBasesProvider =
    FutureProvider.autoDispose<
      ({List<GeoBaseInfo> bases, Map<GeoDatKind, GeoCustomInfo> custom})
    >((ref) async {
      final service = ref.watch(geoCustomServiceProvider);
      await ref.watch(geoAssetIndexProvider.future);
      return (
        bases: await AppInternalsService.geoBases(),
        custom: await service.metadata(),
      );
    });

class GeoBasesScreen extends ConsumerStatefulWidget {
  const GeoBasesScreen({super.key});

  @override
  ConsumerState<GeoBasesScreen> createState() => _GeoBasesScreenState();
}

class _GeoBasesScreenState extends ConsumerState<GeoBasesScreen> {
  bool _busy = false;
  bool _changed = false;
  GeoDatKind? _downloading;
  double? _progress;
  Object? _error;

  Future<void> _run(
    Future<bool> Function() action, {
    GeoDatKind? downloading,
    bool changesBase = true,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _downloading = downloading;
      _progress = null;
    });
    try {
      if (await action() && mounted && changesBase) {
        _changed = true;
        GeoAssetService.invalidate();
        ref.invalidate(geoAssetIndexProvider);
        ref.invalidate(geoBasesProvider);
        ref.invalidate(_appInternalsProvider);
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _downloading = null;
        });
      }
    }
  }

  Future<void> _import(GeoDatKind kind) => _run(() async {
    final service = ref.read(geoCustomServiceProvider);
    final file = await AppFileDialogs.pickFile(
      dialogTitle: AppLocalizations.of(context)!.geoImport,
      type: FileType.custom,
      allowedExtensions: const ['dat'],
    );
    if (file == null) return false;
    await service.installFile(kind, file.readAsByteStream(), size: file.size);
    return true;
  });

  Future<void> _editUrl(GeoDatKind kind, String url) async {
    final selected = await showDialog<String>(
      context: context,
      builder: (context) => _GeoUrlDialog(kind: kind, url: url),
    );
    if (selected == null || !mounted) return;
    await _run(() async {
      final settings = await ref.read(settingsNotifierProvider.future);
      if (!mounted) return false;
      await ref
          .read(settingsNotifierProvider.notifier)
          .save(
            kind == GeoDatKind.geoip
                ? settings.copyWith(geoipUrl: selected)
                : settings.copyWith(geositeUrl: selected),
          );
      return true;
    }, changesBase: false);
  }

  Future<void> _download(GeoDatKind kind, AppSettings settings) =>
      _run(() async {
        final connected =
            ref.read(vpnStateProvider).value?.status == VpnStatus.connected;
        await ref
            .read(geoCustomServiceProvider)
            .download(
              kind,
              GeoCustomService.urlFor(settings, kind),
              httpPort: connected
                  ? ActiveLocalPorts().httpPortOr(settings.httpPort)
                  : null,
              onProgress: (progress) {
                if (mounted) setState(() => _progress = progress);
              },
            );
        return true;
      }, downloading: kind);

  Future<void> _reset(GeoDatKind kind) => _run(() async {
    await ref.read(geoCustomServiceProvider).reset(kind);
    return true;
  });

  Future<void> _editInterval(int hours) async {
    final l10n = AppLocalizations.of(context)!;
    final selected = await _showChoiceSheet<int>(
      context,
      title: l10n.geoAutoUpdate,
      children: (ctx) => [
        ExpressiveGroup(
          children: [
            for (final option in GeoCustomService.updateHours)
              ExpressiveActionTile(
                title: _interval(l10n, option),
                icon: option == 0
                    ? Icons.timer_off_outlined
                    : Icons.schedule_rounded,
                selected: option == hours,
                onTap: () => Navigator.pop(ctx, option),
              ),
          ],
        ),
      ],
    );
    if (selected == null || !mounted) return;
    await _run(() async {
      final settings = await ref.read(settingsNotifierProvider.future);
      if (!mounted) return false;
      await ref
          .read(settingsNotifierProvider.notifier)
          .save(settings.copyWith(geoAutoUpdateHours: selected));
      return true;
    }, changesBase: false);
  }

  static String _interval(AppLocalizations l10n, int hours) => switch (hours) {
    0 => l10n.geoIntervalOff,
    >= 24 when hours % 24 == 0 => l10n.geoIntervalDays(hours ~/ 24),
    _ => l10n.geoIntervalHours(hours),
  };

  static String _errorText(AppLocalizations l10n, Object? error) =>
      switch (error) {
        GeoCustomError.invalidUrl => l10n.geoInvalidUrl,
        GeoCustomError.tooLarge => l10n.geoTooLarge,
        FormatException() => l10n.geoInvalidFile,
        _ => l10n.geoOperationFailed,
      };

  List<String> _dropped(AppSettings settings, GeoAssetIndex? index) {
    if (index == null) return [];
    final activeSub = ref.watch(
      serversProvider.select((s) => s.activeServer?.subscriptionId),
    );
    final profiles =
        ref.watch(routingProfilesProvider).value ?? const <RoutingProfile>[];
    final routes =
        profileForSubscription(profiles, activeSub)?.routes ??
        ref.watch(routesProvider).value;
    if (routes != null) {
      settings = settings.copyWith(
        directRules: routes
            .where((r) => r.enabled)
            .map(routeEntriesText)
            .join('\n'),
        proxyRules: '',
        blockedRules: '',
      );
    }
    return stripUnknownGeoTokens(settings, index).dropped.toSet().toList();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context).colorScheme;
    final info = ref.watch(geoBasesProvider);
    final settings = ref.watch(settingsNotifierProvider).value;
    final connected =
        ref.watch(vpnStateProvider.select((s) => s.value?.status)) ==
        VpnStatus.connected;
    final index = ref.watch(geoAssetIndexProvider).value;
    final dropped = settings == null ? <String>[] : _dropped(settings, index);

    return ExpressivePage(
      title: l10n.geoBasesTitle,
      children: [
        if (_error != null || info.hasError)
          ExpressiveNotice(
            color: theme.error,
            icon: Icons.error_outline_rounded,
            text: _errorText(l10n, _error ?? info.error),
          ),
        if (_changed && connected)
          ExpressiveNotice(
            color: theme.primary,
            icon: Icons.info_outline_rounded,
            text: l10n.geoReconnect,
          ),
        if (dropped.isNotEmpty)
          ExpressiveNotice(
            color: AppTheme.orange(context),
            icon: Icons.warning_amber_rounded,
            text: l10n.geoMissingCodes(
              dropped.length,
              ltrIsolate(dropped.take(4).join(', ')),
            ),
          ),
        if (info.value case final data? when settings != null) ...[
          for (final kind in GeoDatKind.values)
            ..._baseTiles(
              l10n,
              kind,
              data.bases.firstWhere((base) => base.name == kind.fileName),
              data.custom[kind],
              settings,
            ),
          const SizedBox(height: ExpressiveSpacing.large),
          ExpressiveGroup(
            children: [
              ExpressiveActionTile(
                icon: Icons.schedule_rounded,
                title: l10n.geoAutoUpdate,
                subtitle: _interval(l10n, settings.geoAutoUpdateHours),
                enabled: !_busy,
                onTap: () =>
                    unawaited(_editInterval(settings.geoAutoUpdateHours)),
              ),
            ],
          ),
        ] else if (info.isLoading || settings == null && !info.hasError)
          const Center(child: ShapeLoadingIndicator()),
      ],
    );
  }

  List<Widget> _baseTiles(
    AppLocalizations l10n,
    GeoDatKind kind,
    GeoBaseInfo base,
    GeoCustomInfo? custom,
    AppSettings settings,
  ) {
    final host = GeoCustomService.parseUrl(
      GeoCustomService.urlFor(settings, kind),
    )?.host;
    final installed = custom?.installedAt.toLocal() ?? base.modified?.toLocal();
    final source = switch (custom?.source) {
      null => l10n.geoSourceBundled,
      GeoCustomSource.file => l10n.geoSourceFile,
      GeoCustomSource.url => l10n.geoSourceUrl(
        ltrIsolate(Uri.tryParse(custom!.url ?? '')?.host ?? ''),
      ),
    };
    final date = installed == null
        ? l10n.settingsInternalsUnavailable
        : formatFileDate(installed);
    final detail = [
      if (base.sizeBytes != null) formatBytes(base.sizeBytes!),
      if (!base.missing) l10n.settingsInternalsGeoCodes(base.codeCount),
    ].join(' · ');
    return [
      ExpressiveSectionHeader(kind.fileName),
      ExpressiveGroup(
        children: [
          _InternalsRow(
            label: source,
            value: l10n.geoLastUpdated(ltrIsolate(date)),
            detail: detail,
          ),
          ExpressiveActionTile(
            icon: Icons.file_open_rounded,
            title: l10n.geoImport,
            enabled: !_busy,
            onTap: () => unawaited(_import(kind)),
          ),
          ExpressiveActionTile(
            icon: Icons.link_rounded,
            title: l10n.geoSourceAddress,
            subtitle: host == null ? null : ltrIsolate(host),
            enabled: !_busy,
            onTap: () => unawaited(
              _editUrl(kind, GeoCustomService.urlFor(settings, kind)),
            ),
          ),
          ExpressiveActionTile(
            icon: Icons.refresh_rounded,
            title: _downloading == kind ? l10n.geoUpdating : l10n.geoUpdateNow,
            enabled: !_busy && host != null,
            onTap: () => unawaited(_download(kind, settings)),
          ),
          if (_downloading == kind) LinearProgressIndicator(value: _progress),
          if (custom != null)
            ExpressiveActionTile(
              icon: Icons.restore_rounded,
              title: l10n.geoReset,
              enabled: !_busy,
              onTap: () => unawaited(_reset(kind)),
            ),
        ],
      ),
    ];
  }
}

class _GeoUrlDialog extends StatefulWidget {
  const _GeoUrlDialog({required this.kind, required this.url});

  final GeoDatKind kind;
  final String url;

  @override
  State<_GeoUrlDialog> createState() => _GeoUrlDialogState();
}

class _GeoUrlDialogState extends State<_GeoUrlDialog> {
  late final _url = TextEditingController(text: widget.url);
  bool _invalid = false;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  void _save() {
    final text = _url.text.trim();
    if (text.isNotEmpty && GeoCustomService.parseUrl(text) == null) {
      setState(() => _invalid = true);
      return;
    }
    Navigator.pop(context, text);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return AlertDialog(
      scrollable: true,
      title: Text(l10n.geoSourceAddress),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TvTextField(
            autofocus: true,
            builder: (_, canRequestFocus) => TextField(
              controller: _url,
              canRequestFocus: canRequestFocus,
              keyboardType: TextInputType.url,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                hintText: 'https://',
                errorText: _invalid ? l10n.geoInvalidUrl : null,
              ),
              onChanged: (_) {
                if (_invalid) setState(() => _invalid = false);
              },
              onSubmitted: (_) => _save(),
            ),
          ),
          Wrap(
            children: [
              for (final (label, repo) in const [
                ('Loyalsoldier', 'Loyalsoldier/v2ray-rules-dat'),
                ('runetfreedom', 'runetfreedom/russia-v2ray-rules-dat'),
              ])
                TextButton(
                  onPressed: () => setState(() {
                    _url.text =
                        'https://github.com/$repo/releases/latest/download/${widget.kind.fileName}';
                    _invalid = false;
                  }),
                  child: Text(label),
                ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        FilledButton(onPressed: _save, child: Text(l10n.geoSaveUrl)),
      ],
    );
  }
}

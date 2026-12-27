part of '../settings_tab.dart';

String _pingSettingsSubtitle(AppLocalizations l10n, AppSettings? settings) {
  final s = settings ?? const AppSettings();
  final mode = switch (s.pingType) {
    'url' => l10n.settingsPingMethodUrl,
    'speed' => l10n.settingsPingMethodSpeed,
    'icmp' => l10n.settingsPingMethodIcmp,
    _ => l10n.settingsPingMethodTcp,
  };
  if (s.pingType != 'url') return mode;
  final target = _pingTargetLabel(l10n, s.pingTestTarget);
  return '$mode · $target';
}

String _pingTargetLabel(AppLocalizations l10n, String target) =>
    switch (PingTestConfig.normalizeTarget(target)) {
      PingTestConfig.targetGstatic => l10n.settingsPingTargetGstatic,
      PingTestConfig.targetCloudflare => l10n.settingsPingTargetCloudflare,
      PingTestConfig.targetMicrosoft => l10n.settingsPingTargetMicrosoft,
      PingTestConfig.targetCustom => l10n.settingsPingTargetCustom,
      _ => l10n.settingsPingTargetGstatic,
    };

class _PingSettingsScreen extends ConsumerStatefulWidget {
  const _PingSettingsScreen();

  @override
  ConsumerState<_PingSettingsScreen> createState() =>
      _PingSettingsScreenState();
}

class _PingSettingsScreenState extends ConsumerState<_PingSettingsScreen> {
  final _customUrlCtrl = TextEditingController();

  @override
  void dispose() {
    _customUrlCtrl.dispose();
    super.dispose();
  }

  Future<void> _save(AppSettings settings) async {
    await ref.read(settingsNotifierProvider.notifier).save(settings);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final settings =
        ref.watch(settingsNotifierProvider).value ?? const AppSettings();
    final accent = AppTheme.accent(context);
    final isUrl = settings.pingType == 'url';
    final isSpeed = settings.pingType == 'speed';
    final isCustom = settings.pingTestTarget == PingTestConfig.targetCustom;
    final effectiveConcurrency = PingService.effectivePingConcurrency(settings);
    final depthSliderValue =
        settings.pingBalancerDepth == AppSettings.pingBalancerDepthAll
        ? AppSettings.maxPingBalancerDepth + 1
        : settings.pingBalancerDepth;

    Widget sliderRow({
      required String title,
      required String value,
      required double sliderValue,
      required double min,
      required double max,
      required int divisions,
      required ValueChanged<double> onChanged,
    }) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(title)),
              const SizedBox(width: 12),
              Text(
                value,
                style: Theme.of(context).textTheme
                    .emphasized(Theme.of(context).textTheme.labelLarge)
                    ?.copyWith(color: accent),
              ),
            ],
          ),
          TvFocus.slider(
            Slider(
              value: sliderValue,
              min: min,
              max: max,
              divisions: divisions,
              activeColor: accent,
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );

    if (_customUrlCtrl.text.isEmpty && settings.pingTestUrlCustom.isNotEmpty) {
      _customUrlCtrl.text = settings.pingTestUrlCustom;
    }

    Widget card({required List<Widget> children}) => ExpressiveCard(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: Column(children: children),
    );

    return ExpressivePage(
      title: l10n.settingsPingTitle,
      children: [
        ExpressiveSectionHeader(l10n.settingsPingMethodTitle),
        card(
          children: [
            _SettingsRadioGroup(
              groupValue: settings.pingType,
              onChanged: (v) {
                if (v != null) _save(settings.copyWith(pingType: v));
              },
              child: Column(
                children: [
                  RadioListTile<String>(
                    value: 'tcp',
                    activeColor: accent,
                    title: Text(l10n.settingsPingMethodTcp),
                    subtitle: Text(l10n.settingsPingMethodTcpHint),
                  ),
                  RadioListTile<String>(
                    value: 'icmp',
                    activeColor: accent,
                    title: Text(l10n.settingsPingMethodIcmp),
                    subtitle: Text(l10n.settingsPingMethodIcmpHint),
                  ),
                  RadioListTile<String>(
                    value: 'url',
                    activeColor: accent,
                    title: Text(l10n.settingsPingMethodUrl),
                    subtitle: Text(l10n.settingsPingMethodUrlHint),
                  ),
                  RadioListTile<String>(
                    value: 'speed',
                    activeColor: accent,
                    title: Text(l10n.settingsPingMethodSpeed),
                    subtitle: Text(l10n.settingsPingMethodSpeedHint),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (!isSpeed) ...[
          ExpressiveSectionHeader(l10n.settingsPingParamsTitle),
          card(
            children: [
              sliderRow(
                title: l10n.settingsPingTimeout,
                value: l10n.settingsPingTimeoutValue(
                  settings.pingTimeoutSeconds,
                ),
                sliderValue: settings.pingTimeoutSeconds.toDouble(),
                min: AppSettings.minPingTimeoutSeconds.toDouble(),
                max: AppSettings.maxPingTimeoutSeconds.toDouble(),
                divisions:
                    AppSettings.maxPingTimeoutSeconds -
                    AppSettings.minPingTimeoutSeconds,
                onChanged: (v) =>
                    _save(settings.copyWith(pingTimeoutSeconds: v.round())),
              ),
              Divider(
                height: 1,
                indent: 16,
                endIndent: 16,
                color: AppTheme.divider(context),
              ),
              sliderRow(
                title: l10n.settingsPingConcurrency,
                value: '$effectiveConcurrency',
                sliderValue: effectiveConcurrency.toDouble(),
                min: AppSettings.minPingConcurrency.toDouble(),
                max: AppSettings.maxPingConcurrency.toDouble(),
                divisions:
                    AppSettings.maxPingConcurrency -
                    AppSettings.minPingConcurrency,
                onChanged: (v) =>
                    _save(settings.copyWith(pingConcurrency: v.round())),
              ),
              if (isUrl) ...[
                Divider(
                  height: 1,
                  indent: 16,
                  endIndent: 16,
                  color: AppTheme.divider(context),
                ),
                sliderRow(
                  title: l10n.settingsPingBalancerDepth,
                  value:
                      settings.pingBalancerDepth ==
                          AppSettings.pingBalancerDepthAll
                      ? l10n.settingsPingBalancerDepthAll
                      : '${settings.pingBalancerDepth}',
                  sliderValue: depthSliderValue.toDouble(),
                  min: AppSettings.minPingBalancerDepth.toDouble(),
                  max: (AppSettings.maxPingBalancerDepth + 1).toDouble(),
                  divisions: AppSettings.maxPingBalancerDepth,
                  onChanged: (v) {
                    final n = v.round();
                    _save(
                      settings.copyWith(
                        pingBalancerDepth: n > AppSettings.maxPingBalancerDepth
                            ? AppSettings.pingBalancerDepthAll
                            : n,
                      ),
                    );
                  },
                ),
              ],
            ],
          ),
        ],
        ExpressiveSectionHeader(l10n.settingsPingAutoTitle),
        card(
          children: [
            SwitchListTile(
              value: settings.autoPing,
              activeThumbColor: accent,
              title: Text(l10n.settingsPingAuto),
              subtitle: Text(l10n.settingsPingAutoHint),
              onChanged: (v) => _save(settings.copyWith(autoPing: v)),
            ),
          ],
        ),
        if (isUrl) ...[
          ExpressiveSectionHeader(l10n.settingsPingKeepAliveTitle),
          card(
            children: [
              SwitchListTile(
                value: settings.pingKeepAlive,
                activeThumbColor: accent,
                title: Text(l10n.settingsPingKeepAlive),
                subtitle: Text(l10n.settingsPingKeepAliveHint),
                onChanged: (v) => _save(settings.copyWith(pingKeepAlive: v)),
              ),
            ],
          ),
          ExpressiveSectionHeader(l10n.settingsPingTargetTitle),
          card(
            children: [
              _SettingsRadioGroup(
                groupValue: settings.pingTestTarget,
                onChanged: (v) {
                  if (v != null) {
                    _save(settings.copyWith(pingTestTarget: v));
                  }
                },
                child: Column(
                  children: [
                    for (final target in PingTestConfig.targets)
                      if (target != PingTestConfig.targetCustom)
                        RadioListTile<String>(
                          value: target,
                          activeColor: accent,
                          title: Text(_pingTargetLabel(l10n, target)),
                          subtitle: Text(
                            PingTestConfig.presetUrls[target] ?? '',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: AppTheme.textLight(context)),
                          ),
                        ),
                    RadioListTile<String>(
                      value: PingTestConfig.targetCustom,
                      activeColor: accent,
                      title: Text(l10n.settingsPingTargetCustom),
                      subtitle: Text(l10n.settingsPingCustomUrlHint),
                    ),
                  ],
                ),
              ),
              if (isCustom)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: CommitOnBlur(
                    controller: _customUrlCtrl,
                    onCommit: (v) {
                      final err = PingTestConfig.validateCustomUrl(v);
                      if (err != null) {
                        AppSnack.of(context).showSnackBar(
                          SnackBar(
                            content: Text(l10n.settingsPingCustomUrlInvalid),
                          ),
                        );
                        return;
                      }
                      _save(settings.copyWith(pingTestUrlCustom: v.trim()));
                    },
                    builder: (focus, commit) => TvTextField(
                      builder: (ctx, canRequestFocus) => TextField(
                        controller: _customUrlCtrl,
                        focusNode: focus,
                        canRequestFocus: canRequestFocus,
                        textDirection: technicalInputDirection,
                        style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
                          color: AppTheme.text(ctx),
                        ),
                        decoration: InputDecoration(
                          labelText: l10n.settingsPingCustomUrl,
                          hintText: 'https://example.com/generate_204',
                          hintTextDirection: technicalInputDirection,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(
                              ExpressiveShape.medium,
                            ),
                          ),
                        ),
                        onSubmitted: (_) => commit(),
                        onEditingComplete: commit,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

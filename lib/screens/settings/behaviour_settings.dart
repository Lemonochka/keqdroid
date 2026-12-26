part of '../settings_tab.dart';

Widget behaviourSettingsScreenForTest() => const _BehaviourSettingsScreen();

String _updatePromptLabel(AppLocalizations l10n, int days) => switch (days) {
  1 => l10n.behaviourEveryDay,
  7 => l10n.behaviourEveryWeek,
  _ => l10n.behaviourEvery3Days,
};

String _autoSelectSpeedHint(AppLocalizations l10n, String speed) =>
    switch (speed) {
      AppSettings.autoSelectSpeedCalm => l10n.behaviourAutoSelectCalmHint,
      AppSettings.autoSelectSpeedFast => l10n.behaviourAutoSelectFastHint,
      _ => l10n.behaviourAutoSelectNormalHint,
    };

// в подписи значение стоит посреди фразы: "Обновления: раз в 3 дня"
String _lowerFirst(String s) =>
    s.isEmpty ? s : s[0].toLowerCase() + s.substring(1);

class _BehaviourSettingsCard extends StatelessWidget {
  final AsyncValue<AppSettings> settingsAsync;
  const _BehaviourSettingsCard({required this.settingsAsync});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final settings = settingsAsync.value ?? const AppSettings();
    return _SettingsCard(
      title: l10n.settingsBehaviourTitle,
      subtitle: l10n.settingsBehaviourSubtitle(
        _lowerFirst(_updatePromptLabel(l10n, settings.updatePromptDays)),
      ),
      icon: Icons.notifications_rounded,
      accent: ExpressiveAccent.secondary,
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => const _BehaviourSettingsScreen(),
        ),
      ),
    );
  }
}

class _BehaviourSettingsScreen extends ConsumerWidget {
  const _BehaviourSettingsScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final current =
        ref.watch(settingsNotifierProvider).value ?? const AppSettings();
    final accent = AppTheme.accent(context);
    final textTheme = Theme.of(context).textTheme;

    Future<void> save(AppSettings next) =>
        ref.read(settingsNotifierProvider.notifier).save(next);

    void toggleCustom(bool enabled) {
      if (!enabled) {
        save(current.copyWith(autoSelectCustom: false));
        return;
      }
      final preset = AutoSelectPace.fromSetting(current.autoSelectSpeed);
      save(
        current.copyWith(
          autoSelectCustom: true,
          autoSelectTimeoutSeconds: preset.judgeTimeoutSeconds,
          autoSelectSilenceSeconds: PlatformBootstrap.isDesktop
              ? preset.desktopSilentSecondsBeforeCheck
              : preset.silentSecondsBeforeCheck,
          autoSelectProbeSeconds: preset.probeEvery.inSeconds,
          autoSelectQuietSeconds: preset.quietAfterCheck.inSeconds,
        ),
      );
    }

    Widget sliderRow({
      required String title,
      required int value,
      required int min,
      required int max,
      int step = 1,
      required ValueChanged<int> onChanged,
    }) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: textTheme.bodyMedium?.copyWith(
                    color: AppTheme.text(context),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Text(
                l10n.settingsPingTimeoutValue(value),
                style: textTheme
                    .emphasized(textTheme.labelLarge)
                    ?.copyWith(color: accent),
              ),
            ],
          ),
          TvFocus.slider(
            Slider(
              value: value.toDouble(),
              min: min.toDouble(),
              max: max.toDouble(),
              divisions: (max - min) ~/ step,
              activeColor: accent,
              onChanged: (v) => onChanged(v.round()),
            ),
          ),
        ],
      ),
    );

    return ExpressivePage(
      title: l10n.settingsBehaviourTitle,
      physics: const ClampingScrollPhysics(),
      children: [
        ExpressiveSectionHeader(
          l10n.behaviourUpdatesSection,
          icon: Icons.system_update_rounded,
        ),
        ExpressiveGroup(
          children: [
            ExpressiveGroupTile(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.behaviourUpdatePrompt,
                    style: textTheme.titleMedium?.copyWith(
                      color: AppTheme.text(context),
                    ),
                  ),
                  const SizedBox(height: 12),
                  ExpressiveConnectedButtons<int>(
                    segments: [
                      ExpressiveSegment(
                        value: 1,
                        label: l10n.behaviourEveryDay,
                      ),
                      ExpressiveSegment(
                        value: 3,
                        label: l10n.behaviourEvery3Days,
                      ),
                      ExpressiveSegment(
                        value: 7,
                        label: l10n.behaviourEveryWeek,
                      ),
                    ],
                    selected: current.updatePromptDays,
                    onChanged: (v) =>
                        save(current.copyWith(updatePromptDays: v)),
                    height: 48,
                  ),
                ],
              ),
            ),
          ],
        ),
        ExpressiveSectionHeader(
          l10n.behaviourAutoSelectSection,
          icon: Icons.bolt_rounded,
        ),
        ExpressiveGroup(
          children: [
            ExpressiveGroupTile(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.behaviourAutoSelectSpeed,
                    style: textTheme.titleMedium?.copyWith(
                      color: AppTheme.text(context),
                    ),
                  ),
                  const SizedBox(height: 12),
                  ExpressiveConnectedButtons<String>(
                    segments: [
                      ExpressiveSegment(
                        value: AppSettings.autoSelectSpeedCalm,
                        label: l10n.behaviourAutoSelectCalm,
                      ),
                      ExpressiveSegment(
                        value: AppSettings.autoSelectSpeedNormal,
                        label: l10n.behaviourAutoSelectNormal,
                      ),
                      ExpressiveSegment(
                        value: AppSettings.autoSelectSpeedFast,
                        label: l10n.behaviourAutoSelectFast,
                      ),
                    ],
                    selected: current.autoSelectCustom
                        ? ''
                        : current.autoSelectSpeed,
                    onChanged: (v) => save(
                      current.copyWith(
                        autoSelectSpeed: v,
                        autoSelectCustom: false,
                      ),
                    ),
                    height: 48,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    current.autoSelectCustom
                        ? l10n.behaviourAutoSelectCustomHint
                        : _autoSelectSpeedHint(l10n, current.autoSelectSpeed),
                    style: textTheme.bodySmall?.copyWith(
                      color: AppTheme.textLight(context),
                    ),
                  ),
                ],
              ),
            ),
            ExpressiveGroupTile(
              padding: EdgeInsets.zero,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  InkWell(
                    onTap: () => toggleCustom(!current.autoSelectCustom),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        children: [
                          ExpressiveIconBadge(
                            icon: Icons.tune_rounded,
                            accent: current.autoSelectCustom
                                ? ExpressiveAccent.tertiary
                                : ExpressiveAccent.secondary,
                          ),
                          const SizedBox(width: ExpressiveSpacing.large),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  l10n.behaviourAutoSelectCustom,
                                  style: textTheme.titleMedium?.copyWith(
                                    color: AppTheme.text(context),
                                  ),
                                ),
                                Text(
                                  current.autoSelectCustom
                                      ? l10n.behaviourAutoSelectCustomActive
                                      : l10n.behaviourAutoSelectCustomSubtitle,
                                  style: textTheme.bodySmall?.copyWith(
                                    color: AppTheme.textLight(context),
                                    height: 1.3,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: ExpressiveSpacing.small),
                          Switch(
                            value: current.autoSelectCustom,
                            activeThumbColor: accent,
                            onChanged: toggleCustom,
                          ),
                        ],
                      ),
                    ),
                  ),
                  AnimatedSize(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.topCenter,
                    child: current.autoSelectCustom
                        ? Column(
                            children: [
                              Divider(
                                height: 1,
                                indent: 16,
                                endIndent: 16,
                                color: AppTheme.divider(context),
                              ),
                              const SizedBox(height: 4),
                              sliderRow(
                                title: l10n.behaviourAutoSelectTimeout,
                                value: current.autoSelectTimeoutSeconds,
                                min: AppSettings.minAutoSelectTimeoutSeconds,
                                max: AppSettings.maxAutoSelectTimeoutSeconds,
                                onChanged: (v) => save(
                                  current.copyWith(autoSelectTimeoutSeconds: v),
                                ),
                              ),
                              sliderRow(
                                title: l10n.behaviourAutoSelectSilence,
                                value: current.autoSelectSilenceSeconds,
                                min: AppSettings.minAutoSelectSilenceSeconds,
                                max: AppSettings.maxAutoSelectSilenceSeconds,
                                onChanged: (v) => save(
                                  current.copyWith(autoSelectSilenceSeconds: v),
                                ),
                              ),
                              sliderRow(
                                title: l10n.behaviourAutoSelectProbe,
                                value: current.autoSelectProbeSeconds,
                                min: AppSettings.minAutoSelectProbeSeconds,
                                max: AppSettings.maxAutoSelectProbeSeconds,
                                step: AppSettings.autoSelectProbeStepSeconds,
                                onChanged: (v) => save(
                                  current.copyWith(autoSelectProbeSeconds: v),
                                ),
                              ),
                              sliderRow(
                                title: l10n.behaviourAutoSelectQuiet,
                                value: current.autoSelectQuietSeconds,
                                min: AppSettings.minAutoSelectQuietSeconds,
                                max: AppSettings.maxAutoSelectQuietSeconds,
                                onChanged: (v) => save(
                                  current.copyWith(autoSelectQuietSeconds: v),
                                ),
                              ),
                              const SizedBox(height: 8),
                            ],
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (!PlatformBootstrap.isDesktop) ...[
          ExpressiveSectionHeader(
            l10n.appearanceNotifSectionTitle,
            icon: Icons.notifications_rounded,
          ),
          ExpressiveGroup(
            children: [
              ExpressiveSwitchTile(
                icon: Icons.speed_rounded,
                title: l10n.appearanceNotifSpeedTitle,
                value: current.showSpeedInNotification,
                onChanged: (v) =>
                    save(current.copyWith(showSpeedInNotification: v)),
              ),
              ExpressiveSwitchTile(
                icon: Icons.timer_outlined,
                title: l10n.appearanceNotifUptimeTitle,
                value: current.showUptimeInNotification,
                onChanged: (v) =>
                    save(current.copyWith(showUptimeInNotification: v)),
              ),
              ExpressiveSwitchTile(
                icon: Icons.sync_rounded,
                title: l10n.appearanceNotifSubUpdatesTitle,
                value: current.notifySubscriptionUpdates,
                onChanged: (v) =>
                    save(current.copyWith(notifySubscriptionUpdates: v)),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

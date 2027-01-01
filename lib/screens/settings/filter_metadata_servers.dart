part of '../settings_tab.dart';

class _FilterMetadataServersCard extends ConsumerWidget {
  final AsyncValue<AppSettings> settingsAsync;
  const _FilterMetadataServersCard({required this.settingsAsync});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final settings = settingsAsync.value ?? const AppSettings();
    final enabled = settings.filterMetadataServers;

    Future<void> save(bool value) async {
      await ref
          .read(settingsNotifierProvider.notifier)
          .save(settings.copyWith(filterMetadataServers: value));
    }

    final textTheme = Theme.of(context).textTheme;
    final iconAccent = enabled
        ? ExpressiveAccent.tertiary
        : ExpressiveAccent.secondary;

    return ExpressiveGroupTile(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          ExpressiveIconBadge(
            icon: Icons.filter_alt_outlined,
            accent: iconAccent,
          ),
          const SizedBox(width: ExpressiveSpacing.large),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.settingsFilterMetadataTitle,
                  style: textTheme.titleMedium?.copyWith(
                    color: AppTheme.text(context),
                  ),
                ),
                Text(
                  enabled
                      ? l10n.settingsFilterMetadataOn
                      : l10n.settingsFilterMetadataOff,
                  style: textTheme.bodyMedium?.copyWith(
                    color: enabled
                        ? AppTheme.accent(context)
                        : AppTheme.textLight(context),
                  ),
                ),
              ],
            ),
          ),
          Switch(
            value: enabled,
            activeThumbColor: AppTheme.accent(context),
            onChanged: save,
          ),
        ],
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:kequi/kequi.dart';

export 'package:kequi/kequi.dart'
    show KequiBottomNav, KequiNavDestination, NavIcon;

List<KequiNavDestination> appNavDestinations(
  AppLocalizations l10n, {
  required bool showConnectedBadge,
}) => [
  KequiNavDestination(
    icon: Icons.lan_rounded,
    label: l10n.navServers,
    badge: showConnectedBadge,
  ),
  KequiNavDestination(
    icon: Icons.language_rounded,
    label: l10n.navSubscriptions,
  ),
  KequiNavDestination(icon: Icons.settings_rounded, label: l10n.navSettings),
];

class AppBottomNav extends StatelessWidget {
  final int index;
  final bool showConnectedBadge;
  final void Function(int) onTap;

  const AppBottomNav({
    super.key,
    required this.index,
    required this.onTap,
    required this.showConnectedBadge,
  });

  @override
  Widget build(BuildContext context) => KequiBottomNav(
    index: index,
    destinations: appNavDestinations(
      AppLocalizations.of(context)!,
      showConnectedBadge: showConnectedBadge,
    ),
    onTap: onTap,
  );
}

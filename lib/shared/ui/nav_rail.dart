import 'package:flutter/material.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:keqdroid/shared/ui/bottom_nav.dart';
import 'package:kequi/kequi.dart';

export 'package:kequi/kequi.dart' show KequiNavRail;

class AppNavRail extends StatelessWidget {
  final int index;
  final bool showConnectedBadge;
  final void Function(int) onTap;

  const AppNavRail({
    super.key,
    required this.index,
    required this.showConnectedBadge,
    required this.onTap,
  });

  static const double width = KequiNavRail.width;

  @override
  Widget build(BuildContext context) => KequiNavRail(
    index: index,
    destinations: appNavDestinations(
      AppLocalizations.of(context)!,
      showConnectedBadge: showConnectedBadge,
    ),
    onTap: onTap,
  );
}

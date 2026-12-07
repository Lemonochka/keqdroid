import 'package:flutter/material.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:keqdroid/shared/ui/bottom_nav.dart';
import 'package:kequi/kequi.dart';

export 'package:kequi/kequi.dart'
    show KequiLiquidBottomNav, KequiLiquidSideNav, liquidPoolGoo;

class LiquidBottomNav extends StatelessWidget {
  const LiquidBottomNav({
    super.key,
    required this.index,
    required this.onTap,
    required this.showConnectedBadge,
    required this.style,
    this.pages,
  });

  final int index;
  final bool showConnectedBadge;
  final void Function(int) onTap;
  final LiquidBarStyle style;
  final PageController? pages;

  static double restWidth(BuildContext context, String label) =>
      KequiLiquidBottomNav.restWidth(context, label, tabCount: 3);

  static double sideGap(LiquidBarStyle style) =>
      KequiLiquidBottomNav.sideGap(style);

  @override
  Widget build(BuildContext context) => KequiLiquidBottomNav(
    index: index,
    destinations: appNavDestinations(
      AppLocalizations.of(context)!,
      showConnectedBadge: showConnectedBadge,
    ),
    onTap: onTap,
    style: style,
    pages: pages,
    jumpTabIndex: 0,
    noActionTabIndex: 2,
    sideDockTabIndex: 2,
  );
}

class LiquidSideNav extends StatelessWidget {
  const LiquidSideNav({
    super.key,
    required this.index,
    required this.onTap,
    required this.showConnectedBadge,
    required this.style,
    this.pages,
  });

  final int index;
  final bool showConnectedBadge;
  final void Function(int) onTap;
  final LiquidBarStyle style;
  final PageController? pages;

  static const double width = KequiLiquidSideNav.width;

  @override
  Widget build(BuildContext context) => KequiLiquidSideNav(
    index: index,
    destinations: appNavDestinations(
      AppLocalizations.of(context)!,
      showConnectedBadge: showConnectedBadge,
    ),
    onTap: onTap,
    style: style,
    pages: pages,
    jumpTabIndex: 0,
    noActionTabIndex: 2,
  );
}

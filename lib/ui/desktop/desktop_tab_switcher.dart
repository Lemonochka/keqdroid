import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kequi/kequi.dart';

export 'package:kequi/kequi.dart' show KequiDesktopTabSwitcher;

class DesktopTabSwitcher extends StatelessWidget {
  const DesktopTabSwitcher({
    super.key,
    required this.index,
    required this.children,
    this.warmUpAfter,
    this.windowHidden,
  });

  final int index;
  final List<Widget> children;
  final Duration? warmUpAfter;
  final bool Function()? windowHidden;

  static const double shift = KequiDesktopTabSwitcher.shift;

  @override
  Widget build(BuildContext context) => KequiDesktopTabSwitcher(
    index: index,
    warmUpAfter: warmUpAfter,
    windowHidden: windowHidden,
    shouldRebuildOnWarmUp: (e) => e is WidgetRef,
    children: children,
  );
}

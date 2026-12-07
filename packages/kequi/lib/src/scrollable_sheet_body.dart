import 'dart:math' as math;

import 'package:flutter/widgets.dart';

class ScrollableSheetBody extends StatelessWidget {
  const ScrollableSheetBody({
    super.key,
    required this.padding,
    required this.child,
  });

  final EdgeInsetsGeometry padding;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bottom = math.max(
      MediaQuery.viewPaddingOf(context).bottom,
      MediaQuery.viewInsetsOf(context).bottom,
    );
    return Padding(
      padding: EdgeInsets.only(bottom: bottom),
      child: SingleChildScrollView(padding: padding, child: child),
    );
  }
}

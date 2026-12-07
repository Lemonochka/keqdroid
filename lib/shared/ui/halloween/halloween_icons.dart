import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kequi/kequi.dart';

import '../../../providers/halloween_provider.dart';

export 'package:kequi/kequi.dart' show SeasonalIcon, SeasonalIconScope;

// подмена только внутри этой границы: значки общие на всё приложение, и без неё
// сеть в настройках LAN тоже стала бы амулетом
class HalloweenIconScope extends ConsumerWidget {
  const HalloweenIconScope({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) => SeasonalIconScope(
    enabled: ref.watch(halloweenActiveProvider),
    child: child,
  );
}

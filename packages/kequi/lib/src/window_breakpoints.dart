import 'package:flutter/widgets.dart';

import 'kequi_platform.dart';

abstract final class WindowBreakpoints {
  static const double expanded = 840;

  static bool get isDesktop => KequiPlatform.isDesktop;

  // по ширине окна: разделённый экран и складной телефон меняют класс так же, как поворот
  static bool isExpandedMobile(BuildContext context) =>
      !KequiPlatform.isDesktop &&
      MediaQuery.sizeOf(context).width >= expanded;
}

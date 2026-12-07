import 'dart:io';

abstract final class KequiPlatform {
  static bool? isDesktopOverride;
  static bool? isTelevisionOverride;
  static bool isTelevisionDefault = false;

  static bool get isDesktop =>
      isDesktopOverride ??
      (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  static bool get isTelevision => isTelevisionOverride ?? isTelevisionDefault;
}

abstract final class KequiLog {
  static void Function(String message, {Object? error})? onWarn;

  static void warn(String message, {Object? error}) =>
      onWarn?.call(message, error: error);
}

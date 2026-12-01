import 'dart:io';

enum TargetOs { android, windows, linux, macos }

// подменяемый профиль ОС, чтобы ветки Android и десктопа проверялись в flutter test на любой машине
class HostPlatform {
  const HostPlatform._(this.os);

  final TargetOs os;

  static const android = HostPlatform._(TargetOs.android);
  static const windows = HostPlatform._(TargetOs.windows);
  static const linux = HostPlatform._(TargetOs.linux);
  static const macos = HostPlatform._(TargetOs.macos);

  factory HostPlatform.detect() {
    if (Platform.isAndroid) return android;
    if (Platform.isWindows) return windows;
    if (Platform.isMacOS) return macos;
    return linux;
  }

  bool get isAndroid => os == TargetOs.android;
  bool get isWindows => os == TargetOs.windows;
  bool get isLinux => os == TargetOs.linux;
  bool get isMacOS => os == TargetOs.macos;
  bool get isDesktop => !isAndroid;
}

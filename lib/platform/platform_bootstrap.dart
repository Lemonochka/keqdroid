import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:kequi/kequi.dart';

import '../services/desktop_background_service.dart';
import '../services/windows_desktop_service.dart';

class PlatformBootstrap {
  static Future<void> initialize() async {
    if (Platform.isWindows) {
      await WindowsDesktopService.initCoreProcessGuard();
      await DesktopBackgroundService.init();
    }
    if (Platform.isAndroid) {
      const channel = MethodChannel('keqdroid_vpn_channel');
      try {
        _isTelevision = await channel.invokeMethod<bool>('isTelevision') ?? false;
      } on PlatformException {
        _isTelevision = false;
      }
      try {
        _isWatch = await channel.invokeMethod<bool>('isWatch') ?? false;
      } on PlatformException {
        _isWatch = false;
      }
    }
  }

  @visibleForTesting
  static bool? get debugIsDesktopOverride => KequiPlatform.isDesktopOverride;

  static set debugIsDesktopOverride(bool? value) =>
      KequiPlatform.isDesktopOverride = value;

  static bool get isDesktop => KequiPlatform.isDesktop;

  static set _isTelevision(bool value) =>
      KequiPlatform.isTelevisionDefault = value;

  @visibleForTesting
  static bool? get debugIsTelevisionOverride =>
      KequiPlatform.isTelevisionOverride;

  static set debugIsTelevisionOverride(bool? value) =>
      KequiPlatform.isTelevisionOverride = value;

  static bool get isTelevision => KequiPlatform.isTelevision;

  static set _isWatch(bool value) => KequiPlatform.isWatchDefault = value;

  @visibleForTesting
  static bool? get debugIsWatchOverride => KequiPlatform.isWatchOverride;

  static set debugIsWatchOverride(bool? value) =>
      KequiPlatform.isWatchOverride = value;

  static bool get isWatch => KequiPlatform.isWatch;
}

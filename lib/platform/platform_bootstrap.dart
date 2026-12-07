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
      try {
        _isTelevision =
            await const MethodChannel(
              'keqdroid_vpn_channel',
            ).invokeMethod<bool>('isTelevision') ??
            false;
      } on PlatformException {
        _isTelevision = false;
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
}

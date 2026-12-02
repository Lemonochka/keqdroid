import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show visibleForTesting;

// по dart:isolate (Isolate.run) передаём только статическую функцию и данные без захвата this/Ref
abstract final class OffUiIsolate {
  @visibleForTesting
  static bool forceRealIsolateForTest = false;

  static Future<R> run<M, R>(
    FutureOr<R> Function(M message) fn,
    M message, {
    String? debugName,
  }) {
    if (!forceRealIsolateForTest &&
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return Future<R>.sync(() => fn(message));
    }
    return Isolate.run<R>(() => fn(message), debugName: debugName);
  }
}

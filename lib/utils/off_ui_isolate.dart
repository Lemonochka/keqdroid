import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show visibleForTesting;

// по dart:isolate (Isolate.run) передаём только статическую функцию и данные без захвата this/Ref;
// не больше двух изолятов разом, иначе общая куча IsolateGroup раздувается пиком всех параллельных задач
abstract final class OffUiIsolate {
  static const int maxConcurrent = 2;

  @visibleForTesting
  static bool forceRealIsolateForTest = false;

  static int _active = 0;
  static final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  @visibleForTesting
  static int get activeCountForTest => _active;

  static Future<R> run<M, R>(
    FutureOr<R> Function(M message) fn,
    M message, {
    String? debugName,
  }) async {
    if (!forceRealIsolateForTest &&
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return Future<R>.sync(() => fn(message));
    }
    if (_active >= maxConcurrent) {
      final gate = Completer<void>();
      _waiters.addLast(gate);
      await gate.future;
    } else {
      _active++;
    }
    try {
      return await Isolate.run<R>(() => fn(message), debugName: debugName);
    } finally {
      if (_waiters.isNotEmpty) {
        _waiters.removeFirst().complete();
      } else {
        _active--;
      }
    }
  }
}

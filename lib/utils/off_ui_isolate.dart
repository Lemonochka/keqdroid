import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show visibleForTesting;

// по dart:isolate (Isolate.run) передаём только статическую функцию и данные без захвата this/Ref;
// не больше двух изолятов разом, иначе общая куча IsolateGroup раздувается пиком всех параллельных задач
abstract final class OffUiIsolate {
  static const int maxConcurrent = 2;
  static const int maxInteractiveConcurrent = 3;

  @visibleForTesting
  static bool forceRealIsolateForTest = false;

  static int _active = 0;
  static final Queue<Completer<void>> _highWaiters = Queue<Completer<void>>();
  static final Queue<Completer<void>> _lowWaiters = Queue<Completer<void>>();

  @visibleForTesting
  static int get activeCountForTest => _active;

  static Future<R> run<M, R>(
    FutureOr<R> Function(M message) fn,
    M message, {
    String? debugName,
    bool userInteractive = false,
  }) async {
    if (!forceRealIsolateForTest &&
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return Future<R>.sync(() => fn(message));
    }
    if (userInteractive) {
      if (_active >= maxInteractiveConcurrent) {
        final gate = Completer<void>();
        _highWaiters.addLast(gate);
        await gate.future;
      } else {
        _active++;
      }
    } else {
      if (_active >= maxConcurrent || _highWaiters.isNotEmpty) {
        final gate = Completer<void>();
        _lowWaiters.addLast(gate);
        await gate.future;
      } else {
        _active++;
      }
    }
    try {
      return await Isolate.run<R>(() => fn(message), debugName: debugName);
    } finally {
      _active--;
      if (_highWaiters.isNotEmpty && _active < maxInteractiveConcurrent) {
        _active++;
        _highWaiters.removeFirst().complete();
      } else if (_lowWaiters.isNotEmpty && _active < maxConcurrent) {
        _active++;
        _lowWaiters.removeFirst().complete();
      }
    }
  }
}

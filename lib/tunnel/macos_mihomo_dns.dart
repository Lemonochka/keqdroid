import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;

import '../core/app_logger.dart';

class MacosMihomoDnsWatch {
  MacosMihomoDnsWatch({
    required List<String> initial,
    required this.detect,
    required this.apply,
  }) : _previous = initial {
    _timer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => unawaited(refresh()),
    );
  }

  late final Timer _timer;
  Future<void>? _pending;
  List<String> _previous;
  final Future<List<String>> Function() detect;
  final Future<bool> Function(List<String>) apply;

  Future<void> refresh() {
    if (!_timer.isActive) return Future.value();
    return _pending ??= _refresh().whenComplete(() => _pending = null);
  }

  Future<void> _refresh() async {
    try {
      final next = await detect();
      if (!_timer.isActive || next.isEmpty || listEquals(next, _previous)) {
        return;
      }
      if (await apply(next)) _previous = next;
    } catch (e) {
      AppLogger.instance.debug('Mihomo physical DNS refresh failed', error: e);
    }
  }

  // дожидаемся текущего PUT перед сменой сервера или остановкой ядра
  Future<void> close() async {
    _timer.cancel();
    await _pending;
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

import '../core/app_logger.dart';
import '../utils/core_config_guard.dart';

enum TunServiceState { missing, outdated, ready }

// служба KeqdroidTun (windows/tun_service) поднимает ядро в TUN, когда у приложения нет прав администратора
class WindowsTunService {
  WindowsTunService._();

  // windows/runner/windows_tun_service_client.cpp
  static const _channel = MethodChannel('keqdroid/tun_service');

  static _ServiceCoreProcess? _current;
  static bool _handlerSet = false;
  static int _stateEpoch = 0;
  static Future<TunServiceState>? _inFlightState;
  static TunServiceState? _cachedReadyState;
  static final Stopwatch _readyClock = Stopwatch()..start();
  static int? _cachedReadyUntilMs;
  static const _readyCacheTtlMs = 3000;

  @visibleForTesting
  static bool forceStateCacheForTest = false;

  static void invalidateStateCache() {
    _stateEpoch++;
    _inFlightState = null;
    _cachedReadyState = null;
    _cachedReadyUntilMs = null;
  }

  static Future<TunServiceState> state() async {
    if (!Platform.isWindows) return TunServiceState.missing;
    final useCache =
        forceStateCacheForTest ||
        !Platform.environment.containsKey('FLUTTER_TEST');
    if (useCache &&
        _cachedReadyState == TunServiceState.ready &&
        _cachedReadyUntilMs != null &&
        _readyClock.elapsedMilliseconds < _cachedReadyUntilMs!) {
      return TunServiceState.ready;
    }
    final existing = _inFlightState;
    if (existing != null) return existing;
    final epoch = _stateEpoch;
    final future = _queryState();
    _inFlightState = future;
    try {
      final res = await future;
      if (epoch == _stateEpoch) {
        if (useCache && res == TunServiceState.ready) {
          _cachedReadyState = res;
          _cachedReadyUntilMs =
              _readyClock.elapsedMilliseconds + _readyCacheTtlMs;
        } else {
          _cachedReadyState = null;
          _cachedReadyUntilMs = null;
        }
      }
      return res;
    } finally {
      if (identical(_inFlightState, future)) _inFlightState = null;
    }
  }

  static Future<TunServiceState> _queryState() async {
    try {
      final map = await _channel.invokeMapMethod<String, Object?>('status');
      if (map?['installed'] != true) return TunServiceState.missing;
      final error = map?['error'];
      if (error is String && error.isNotEmpty) {
        AppLogger.instance.warn('TUN service: $error');
      }
      return map?['trusted'] == true
          ? TunServiceState.ready
          : TunServiceState.outdated;
    } on MissingPluginException {
      return TunServiceState.missing;
    } on PlatformException catch (e) {
      AppLogger.instance.warn('TUN service status failed', error: e);
      return TunServiceState.missing;
    }
  }

  // окно UAC появляется один раз, и при обновлении приложения ещё раз: в службе суммы прежних ядер
  static Future<({bool ok, bool cancelled})> install() async {
    invalidateStateCache();
    try {
      final map = await _channel.invokeMapMethod<String, Object?>('install');
      final ok = map?['ok'] == true;
      if (!ok && map?['cancelled'] != true) {
        AppLogger.instance.warn(
          'TUN service install failed: code ${map?['code']}',
        );
      }
      return (ok: ok, cancelled: map?['cancelled'] == true);
    } on PlatformException catch (e) {
      AppLogger.instance.warn('TUN service install failed', error: e);
      return (ok: false, cancelled: false);
    } on MissingPluginException {
      return (ok: false, cancelled: false);
    } finally {
      invalidateStateCache();
    }
  }

  static Future<Process> startCore({
    required String kind,
    required String config,
    String? geoDir,
    List<String> adapterIds = const [],
  }) async {
    _ensureHandler();
    final Map<String, Object?>? map;
    try {
      map = await _channel.invokeMapMethod<String, Object?>('startCore', {
        'kind': kind,
        'config': config,
        'geoDir': ?geoDir,
        'adapterIds': adapterIds,
      });
    } on PlatformException catch (e) {
      invalidateStateCache();
      throw ProcessException('keqdroid-tun', [
        kind,
      ], 'TUN service: ${e.message ?? e.code}');
    }
    final removed =
        (map?['removedAdapters'] as List?)?.cast<String>() ?? const [];
    if (removed.isNotEmpty) {
      AppLogger.instance.info(
        'Removed stale TUN adapters: ${removed.join(', ')}',
      );
    }
    final process = _ServiceCoreProcess((map?['pid'] as int?) ?? 0);
    _current = process;
    return process;
  }

  // xray от имени SYSTEM исполнил бы и запись лога в любой файл, и скачивание geodata, и чтение ключей с диска
  static String xrayForService(String xrayConfig) =>
      CoreConfigGuard.sanitizeXrayForElevated(xrayConfig);

  static Future<void> _stop({required bool graceful}) async {
    try {
      await _channel.invokeMethod<void>('stopCore', {'graceful': graceful});
    } on PlatformException catch (e) {
      AppLogger.instance.warn('TUN service stop failed', error: e);
    }
  }

  static void _ensureHandler() {
    if (_handlerSet) return;
    _handlerSet = true;
    _channel.setMethodCallHandler((call) async {
      final process = _current;
      final args = call.arguments;
      if (process == null || args is! Map) return;
      switch (call.method) {
        case 'onOutput':
          process._line(args['line'] as String? ?? '');
        case 'onExit':
          process._exit(args['code'] as int? ?? -1);
          if (identical(_current, process)) _current = null;
      }
    });
  }
}

// ядро службы под видом Process: бэкенд читает его вывод, ждёт выхода и гасит так же, как своё
class _ServiceCoreProcess implements Process {
  _ServiceCoreProcess(this.pid) {
    stdin = IOSink(_StdinCloser());
  }

  @override
  final int pid;

  final _stdout = StreamController<List<int>>();
  final _exitCode = Completer<int>();

  @override
  late final IOSink stdin;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  Future<int> get exitCode => _exitCode.future;

  void _line(String line) {
    if (!_stdout.isClosed) _stdout.add(utf8.encode('$line\n'));
  }

  void _exit(int code) {
    if (!_exitCode.isCompleted) _exitCode.complete(code);
    if (!_stdout.isClosed) unawaited(_stdout.close());
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    unawaited(WindowsTunService._stop(graceful: false));
    return true;
  }
}

// закрытый stdin xray понимает как просьбу выйти, и служба закрывает настоящий stdin ядра
class _StdinCloser implements StreamConsumer<List<int>> {
  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.drain<void>();

  @override
  Future<void> close() => WindowsTunService._stop(graceful: true);
}

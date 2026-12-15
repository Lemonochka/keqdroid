import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../utils/core_geodata_token.dart';
import '../utils/clean_core_environment.dart';

// когда mihomo запускается службой или под root отдельно от xray, хранитель поднимается обычным пользователем на 127.0.0.1:0
class GeodataIpcHelper {
  int _generation = 0;
  Process? _process;
  Completer<int?>? _pendingPort;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<List<int>>? _stderrSub;
  int? _port;
  String _token = '';

  int? get pid => _process?.pid;

  bool get isRunning => _process != null && _port != null && _token.isNotEmpty;

  Future<String> startAndAttach({
    required String? xrayBin,
    required String mihomoConfig,
    required String tempDir,
  }) async {
    final generation = ++_generation;
    await _stopOwned();
    if (generation != _generation) return mihomoConfig;

    final trimmed = mihomoConfig.trimLeft();
    if (!trimmed.startsWith('{')) return mihomoConfig;

    final Object? decoded;
    try {
      decoded = jsonDecode(mihomoConfig);
    } on FormatException {
      return mihomoConfig;
    }
    if (decoded is! Map<String, dynamic>) return mihomoConfig;

    final rawSpec = decoded[CoreGeodataToken.mihomoConfigKey];
    if (rawSpec is! String || rawSpec.trim().isEmpty) {
      return mihomoConfig;
    }
    if (xrayBin == null || xrayBin.isEmpty || !File(xrayBin).existsSync()) {
      return mihomoConfig;
    }

    final token = _randomHex(16);
    Process proc;
    try {
      proc = await Process.start(
        xrayBin,
        ['-keq-geo-listen', '127.0.0.1:0', '-keq-geo-auth', token],
        workingDirectory: p.dirname(xrayBin),
        environment: buildCleanCoreEnvironment(tempOrHomeDir: tempDir),
        includeParentEnvironment: false,
      );
    } catch (e) {
      AppLogger.instance.warn('Geodata IPC helper failed to launch', error: e);
      return mihomoConfig;
    }

    if (generation != _generation) {
      await _terminate(proc);
      return mihomoConfig;
    }
    _process = proc;
    final portCompleter = _pendingPort = Completer<int?>();
    unawaited(
      proc.exitCode.then<void>(
        (_) {
          if (identical(_process, proc)) _detach();
        },
        onError: (Object _) {
          if (identical(_process, proc)) _detach();
        },
      ),
    );
    _stderrSub = proc.stderr.listen(
      (_) {},
      onError: (Object _) {},
      cancelOnError: false,
    );
    _stdoutSub = proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            const prefix = 'KEQ_GEO_PORT=';
            if (!portCompleter.isCompleted && line.startsWith(prefix)) {
              final parsed = int.tryParse(line.substring(prefix.length).trim());
              portCompleter.complete(parsed);
            }
          },
          onError: (Object _) {
            if (!portCompleter.isCompleted) portCompleter.complete(null);
          },
          onDone: () {
            if (!portCompleter.isCompleted) portCompleter.complete(null);
          },
          cancelOnError: false,
        );

    int? port;
    try {
      port = await portCompleter.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => null,
      );
    } catch (_) {
      port = null;
    }

    if (generation != _generation || !identical(_process, proc)) {
      return mihomoConfig;
    }
    _pendingPort = null;
    if (port == null || port <= 0 || port > 65535) {
      await _stopOwned();
      AppLogger.instance.warn(
        'Geodata IPC helper did not report a loopback port, running fail-open',
      );
      return mihomoConfig;
    }

    _port = port;
    _token = token;

    final ticketOnly = rawSpec.split('|').first.trim();
    decoded[CoreGeodataToken.mihomoConfigKey] =
        '$ticketOnly|127.0.0.1:$port:$token';
    return jsonEncode(decoded);
  }

  String attachToReloadConfig(String mihomoConfig) {
    final port = _port;
    final token = _token;
    if (!isRunning || port == null || token.isEmpty) return mihomoConfig;

    final trimmed = mihomoConfig.trimLeft();
    if (!trimmed.startsWith('{')) return mihomoConfig;
    final Object? decoded;
    try {
      decoded = jsonDecode(mihomoConfig);
    } on FormatException {
      return mihomoConfig;
    }
    if (decoded is! Map<String, dynamic>) return mihomoConfig;
    final rawSpec = decoded[CoreGeodataToken.mihomoConfigKey];
    if (rawSpec is! String || rawSpec.trim().isEmpty) return mihomoConfig;

    final ticketOnly = rawSpec.split('|').first.trim();
    decoded[CoreGeodataToken.mihomoConfigKey] =
        '$ticketOnly|127.0.0.1:$port:$token';
    return jsonEncode(decoded);
  }

  Future<void> stop() {
    ++_generation;
    return _stopOwned();
  }

  Future<void> _stopOwned() async {
    final proc = _process;
    _detach();
    if (proc != null) await _terminate(proc);
  }

  void _detach() {
    final pending = _pendingPort;
    _pendingPort = null;
    if (pending != null && !pending.isCompleted) pending.complete(null);
    _port = null;
    _token = '';
    final outSub = _stdoutSub;
    final errSub = _stderrSub;
    _stdoutSub = null;
    _stderrSub = null;
    _process = null;

    if (outSub != null) unawaited(outSub.cancel());
    if (errSub != null) unawaited(errSub.cancel());
  }

  static Future<void> _terminate(Process proc) async {
    try {
      await proc.stdin.close().timeout(
        const Duration(milliseconds: 100),
        onTimeout: () {},
      );
    } catch (_) {}

    try {
      await proc.exitCode.timeout(const Duration(milliseconds: 300));
    } catch (_) {
      try {
        proc.kill();
        await proc.exitCode.timeout(const Duration(milliseconds: 300));
      } on TimeoutException {
        if (!Platform.isWindows) proc.kill(ProcessSignal.sigkill);
      } catch (_) {}
    }
  }

  static String _randomHex(int numBytes) {
    final rng = Random.secure();
    final sb = StringBuffer();
    for (var i = 0; i < numBytes; i++) {
      sb.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }
}

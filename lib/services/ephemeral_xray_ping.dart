import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../models/probe_results.dart';
import '../platform/windows_cert_trust.dart';
import '../tunnel/linux_core_paths.dart';
import '../tunnel/macos_core_paths.dart';
import '../tunnel/windows_core_paths.dart';
import '../tunnel/vpn_backend.dart';
import '../utils/clean_core_environment.dart';
import '../utils/pooled.dart';
import 'http_probe_response_reader.dart';
import 'windows_desktop_service.dart';

final _ansiEscape = RegExp(r'\x1B\[[0-9;]*[A-Za-z]');

@visibleForTesting
String stripAnsi(String value) => value.replaceAll(_ansiEscape, '');

// трубы обязаны вычитываться: ядро, наговорившее больше буфера, встаёт на записи навсегда
class _CoreLog {
  _CoreLog(Process process) {
    for (final stream in [process.stdout, process.stderr]) {
      stream
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(_add, onError: (Object _) {}, cancelOnError: false);
    }
  }

  static const _keep = 6;
  final _lines = <String>[];

  void _add(String line) {
    final trimmed = stripAnsi(line).trim();
    if (trimmed.isEmpty) return;
    _lines.add(trimmed);
    if (_lines.length > _keep) _lines.removeAt(0);
  }

  String get tail => _lines.isEmpty ? '' : ': ${_lines.join(' | ')}';
}

class EphemeralXrayPing {
  EphemeralXrayPing._();

  static Future<String?> _resolveXray() {
    if (Platform.isWindows) return WindowsCorePaths.xrayExecutable();
    if (Platform.isLinux) return LinuxCorePaths.xrayExecutable();
    if (Platform.isMacOS) return MacosCorePaths.xrayExecutable();
    return Future<String?>.value(null);
  }

  static Future<String?> _resolveMihomo() {
    if (Platform.isWindows) return WindowsCorePaths.mihomoExecutable();
    if (Platform.isLinux) return LinuxCorePaths.mihomoExecutable();
    if (Platform.isMacOS) return MacosCorePaths.mihomoExecutable();
    return Future<String?>.value(null);
  }

  @visibleForTesting
  static Future<String?> Function(VpnBackend core)? debugResolveCore;

  static Future<String?> _resolveCore(VpnBackend core) =>
      debugResolveCore?.call(core) ??
      (core == VpnBackend.mihomo ? _resolveMihomo() : _resolveXray());

  // свой каталог: mihomo держит cache.db через bbolt с секундным таймаутом на захват
  static List<String> _coreArgs(
    VpnBackend core,
    String configPath,
    String sessionDirPath,
  ) => core == VpnBackend.mihomo
      ? ['-d', sessionDirPath, '-f', configPath]
      : ['run', '-c', configPath];

  static String _coreConfig(String configJson, int port, VpnBackend core) {
    if (core == VpnBackend.mihomo) return _mihomoConfig(configJson, port);
    final config = jsonDecode(configJson) as Map<String, dynamic>;
    final inbounds = config['inbounds'];
    if (inbounds is List) {
      for (final inbound in inbounds) {
        if (inbound is Map<String, dynamic>) inbound['port'] = port;
      }
    }
    return jsonEncode(config);
  }

  static String _mihomoConfig(String configJson, int port) {
    final config = jsonDecode(configJson) as Map<String, dynamic>;
    for (final key in const ['port', 'socks-port', 'mixed-port']) {
      if (config.containsKey(key)) config[key] = port;
    }
    return jsonEncode(config);
  }

  static Future<int> _freeLoopbackPort() async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    return port;
  }

  static Future<Directory> _sessionDir() {
    if (Platform.isLinux) return LinuxCorePaths.sessionDir();
    if (Platform.isMacOS) return MacosCorePaths.sessionDir();
    return WindowsCorePaths.sessionDir();
  }

  static String get _binariesHint => Platform.isLinux
      ? LinuxCorePaths.binariesHint
      : Platform.isMacOS
      ? MacosCorePaths.binariesHint
      : WindowsCorePaths.binariesHint;

  static Future<void> _attachCoreProcess(int pid) async {
    if (Platform.isWindows) {
      try {
        await WindowsDesktopService.attachCoreProcess(pid);
      } on Object {
        // в dart-тестах нет ServicesBinding и платформенного канала
      }
    }
  }

  static Future<void>? _serialGate;

  static Future<T> _runSerial<T>(Future<T> Function() body) async {
    while (_serialGate != null) {
      await _serialGate;
    }
    final done = Completer<void>();
    _serialGate = done.future;
    try {
      return await body();
    } finally {
      done.complete();
      _serialGate = null;
    }
  }

  static Future<UrlTestResult> urlTest({
    required String xrayConfigJson,
    required int socksPort,
    required String testUrl,
    required int timeoutMs,
    VpnBackend core = VpnBackend.xray,
  }) async {
    return _runSingle(
      xrayConfigJson: xrayConfigJson,
      socksPort: socksPort,
      core: core,
      testUrl: testUrl,
      timeoutMs: timeoutMs,
    );
  }

  static Future<List<ServerUrlTestResult>> urlTestBatch({
    required List<({String id, String xrayConfigJson})> items,
    required int socksPort,
    required String testUrl,
    required int timeoutMs,
    VpnBackend core = VpnBackend.xray,
    bool keepAlive = true,
  }) async {
    if (items.isEmpty) return [];
    // по очереди: у всех элементов пачки один socksPort
    final out = <ServerUrlTestResult>[];
    for (final item in items) {
      final r = await _runSingle(
        xrayConfigJson: item.xrayConfigJson,
        socksPort: socksPort,
        core: core,
        testUrl: testUrl,
        timeoutMs: timeoutMs,
        keepAlive: keepAlive,
      );
      out.add((
        id: item.id,
        success: r.success,
        latencyMs: r.latencyMs,
        error: r.error,
        httpStatus: r.httpStatus,
      ));
    }
    return out;
  }

  // если ядро не поднялось, возвращаем null, и по нему PingService делит пачку пополам; список отказов той же
  // длины он принял бы за ответ, и живые соседи негодного сервера ушли бы в красные
  static Future<List<ServerUrlTestResult>?> urlTestMulti({
    required String configJson,
    required List<(String id, int port)> probes,
    required String testUrl,
    required int timeoutMs,
    VpnBackend core = VpnBackend.xray,
    bool keepAlive = true,
    int concurrency = 16,
    void Function(ServerUrlTestResult item)? onEach,
  }) async {
    if (probes.isEmpty) return const [];
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) {
      return null;
    }

    final coreBin = await _resolveCore(core);
    if (coreBin == null) {
      final error = '${core.wireValue} not found. $_binariesHint';
      return [
        for (final (id, _) in probes)
          (
            id: id,
            success: false,
            latencyMs: null,
            error: error,
            httpStatus: null,
          ),
      ];
    }

    final sessionDir = await _sessionDir();
    final configFile = File(
      p.join(sessionDir.path, '${core.wireValue}_ping_multi.json'),
    );
    Process? process;
    try {
      await configFile.writeAsString(configJson);
      process = await Process.start(
        coreBin,
        _coreArgs(core, configFile.path, sessionDir.path),
        workingDirectory: sessionDir.path,
        environment: buildCleanCoreEnvironment(tempOrHomeDir: sessionDir.path),
        includeParentEnvironment: false,
        mode: ProcessStartMode.normal,
      );
      unawaited(_attachCoreProcess(process.pid));
      final log = _CoreLog(process);
      final coreLife = Stopwatch()..start();

      for (var i = 0; i < probes.length; i++) {
        final port = probes[i].$2;
        final left = coreStartupBudget - coreLife.elapsed;
        final startup = await _waitForPort(
          '127.0.0.1',
          port,
          left > _laterPortWait ? left : _laterPortWait,
          process: process,
        );
        if (startup.ready) continue;
        final error = _startupError(startup.exitCode, port, log);
        // живое ядро без единого порта медленное, а не придирчивое: деление пополам
        // стоило бы по сроку старта на каждую половину. mihomo с занятым портом не выходит,
        // но остальные его порты открыты, и такую пачку делим
        final slowCore =
            startup.exitCode == null &&
            i == 0 &&
            !await _anyPortOpen([for (final probe in probes.skip(1)) probe.$2]);
        if (slowCore) {
          return [
            for (final (id, _) in probes)
              (
                id: id,
                success: false,
                latencyMs: null,
                error: error,
                httpStatus: null,
              ),
          ];
        }
        AppLogger.instance.debug(
          'EphemeralXrayPing: ${probes.length} probes on one ${core.wireValue}, splitting: $error',
        );
        return null;
      }

      // первая удачная проба показывает, что ядро дочитало конфиг, и остальным отказам верим сразу
      var coreAwake = false;
      return await mapPooled(probes, concurrency, (probe) async {
        while (true) {
          final result = await httpProbeViaSocks(
            testUrl: testUrl,
            socksPort: probe.$2,
            timeoutMs: timeoutMs,
            keepAlive: keepAlive,
          );
          if (result.success || result.httpStatus != null) coreAwake = true;
          if (result.success ||
              coreAwake ||
              !retryProbeWhileCoreWakesUp(
                core: core,
                sinceCoreStart: coreLife.elapsed,
              )) {
            final item = (
              id: probe.$1,
              success: result.success,
              latencyMs: result.latencyMs,
              error: result.error,
              httpStatus: result.httpStatus,
            );
            onEach?.call(item);
            return item;
          }
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      });
    } catch (e) {
      AppLogger.instance.debug('EphemeralXrayPing multi failed: $e');
      return null;
    } finally {
      await _killProcess(process);
      try {
        await sessionDir.delete(recursive: true);
      } catch (e) {
        AppLogger.instance.debug('Ping session dir not deleted', error: e);
      }
    }
  }

  static const _laterPortWait = Duration(seconds: 1);

  static Future<bool> _anyPortOpen(List<int> ports) async {
    for (final port in ports) {
      try {
        final socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          port,
          timeout: const Duration(milliseconds: 200),
        );
        socket.destroy();
        return true;
      } catch (_) {}
    }
    return false;
  }

  static Future<List<ServerSpeedTestResult>> speedTestBatch({
    required List<({String id, String xrayConfigJson})> items,
    required int socksPort,
    required String downloadUrl,
    required int timeoutMs,
    VpnBackend core = VpnBackend.xray,
  }) async {
    if (items.isEmpty) return [];
    return _runSerial(() async {
      final out = <ServerSpeedTestResult>[];
      for (final item in items) {
        final r = await _runSpeedSingle(
          xrayConfigJson: item.xrayConfigJson,
          socksPort: socksPort,
          core: core,
          downloadUrl: downloadUrl,
          timeoutMs: timeoutMs,
        );
        out.add((
          id: item.id,
          success: r.success,
          kbps: r.kbps,
          error: r.error,
        ));
      }
      return out;
    });
  }

  // открытый порт у mihomo ещё не готовность: до Running он молча закрывает соединения,
  // на Pixel 6a при живом туннеле около 1.3-1.8 с
  static const coreWakeupGrace = Duration(seconds: 3);

  @visibleForTesting
  static bool retryProbeWhileCoreWakesUp({
    required VpnBackend core,
    required Duration sinceCoreStart,
  }) => core == VpnBackend.mihomo && sinceCoreStart < coreWakeupGrace;

  static Future<UrlTestResult> _runSingle({
    required String xrayConfigJson,
    required int socksPort,
    required String testUrl,
    required int timeoutMs,
    VpnBackend core = VpnBackend.xray,
    bool keepAlive = true,
  }) async {
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) {
      return (
        success: false,
        latencyMs: null,
        error: 'Ephemeral Xray ping is only implemented on desktop in Dart',
        httpStatus: null,
      );
    }

    final coreBin = await _resolveCore(core);
    if (coreBin == null) {
      return (
        success: false,
        latencyMs: null,
        error: '${core.wireValue} not found. $_binariesHint',
        httpStatus: null,
      );
    }

    final sessionDir = await _sessionDir();
    final configFile = File(
      p.join(
        sessionDir.path,
        '${core.wireValue}_ping_${DateTime.now().microsecondsSinceEpoch}.json',
      ),
    );
    Process? process;
    var port = socksPort;

    try {
      for (var attempt = 0; attempt < 2; attempt++) {
        await configFile.writeAsString(_coreConfig(xrayConfigJson, port, core));
        process = await Process.start(
          coreBin,
          _coreArgs(core, configFile.path, sessionDir.path),
          workingDirectory: sessionDir.path,
          environment: buildCleanCoreEnvironment(
            tempOrHomeDir: sessionDir.path,
          ),
          includeParentEnvironment: false,
          mode: ProcessStartMode.normal,
        );
        unawaited(_attachCoreProcess(process.pid));
        final log = _CoreLog(process);

        final startup = await _waitForPort(
          '127.0.0.1',
          port,
          coreStartupBudget,
          process: process,
        );
        if (startup.ready) break;

        // в TUN свободный порт уводит чужое исходящее соединение, пока ядро стартует, отсюда address already in use
        await _killProcess(process);
        process = null;
        // exit 23 у xray означает ошибку конфига, смена порта её не исправит
        if (startup.exitCode == null ||
            attempt == 1 ||
            (core == VpnBackend.xray && startup.exitCode == 23)) {
          return (
            success: false,
            latencyMs: null,
            error: _startupError(startup.exitCode, port, log),
            httpStatus: null,
          );
        }
        port = await _freeLoopbackPort();
      }

      final coreLife = Stopwatch()..start();
      while (true) {
        final probe = await httpProbeViaSocks(
          testUrl: testUrl,
          socksPort: port,
          timeoutMs: timeoutMs,
          keepAlive: keepAlive,
        );
        if (probe.success ||
            probe.httpStatus != null ||
            !retryProbeWhileCoreWakesUp(
              core: core,
              sinceCoreStart: coreLife.elapsed,
            )) {
          return probe;
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    } catch (e) {
      AppLogger.instance.debug('EphemeralXrayPing failed: $e');
      return (
        success: false,
        latencyMs: null,
        error: e.toString(),
        httpStatus: null,
      );
    } finally {
      await _killProcess(process);
      try {
        await sessionDir.delete(recursive: true);
      } catch (e) {
        AppLogger.instance.debug('Ping session dir not deleted', error: e);
      }
    }
  }

  static Future<SpeedTestResult> _runSpeedSingle({
    required String xrayConfigJson,
    required int socksPort,
    required String downloadUrl,
    required int timeoutMs,
    VpnBackend core = VpnBackend.xray,
  }) async {
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) {
      return (
        success: false,
        kbps: null,
        error: 'Speed test runs on desktop only',
      );
    }

    final coreBin = await _resolveCore(core);
    if (coreBin == null) {
      return (
        success: false,
        kbps: null,
        error: '${core.wireValue} not found. $_binariesHint',
      );
    }

    final sessionDir = await _sessionDir();
    final configFile = File(
      p.join(
        sessionDir.path,
        '${core.wireValue}_speed_${DateTime.now().microsecondsSinceEpoch}.json',
      ),
    );
    Process? process;

    try {
      await configFile.writeAsString(
        _coreConfig(xrayConfigJson, socksPort, core),
      );
      process = await Process.start(
        coreBin,
        _coreArgs(core, configFile.path, sessionDir.path),
        workingDirectory: sessionDir.path,
        environment: buildCleanCoreEnvironment(tempOrHomeDir: sessionDir.path),
        includeParentEnvironment: false,
        mode: ProcessStartMode.normal,
      );
      unawaited(_attachCoreProcess(process.pid));
      final log = _CoreLog(process);

      final startup = await _waitForPort(
        '127.0.0.1',
        socksPort,
        coreStartupBudget,
        process: process,
      );
      if (!startup.ready) {
        return (
          success: false,
          kbps: null,
          error: _startupError(startup.exitCode, socksPort, log),
        );
      }

      final coreLife = Stopwatch()..start();
      while (true) {
        final speed = await downloadProbeViaSocks(
          downloadUrl: downloadUrl,
          socksPort: socksPort,
          timeoutMs: timeoutMs,
        );
        if (speed.success ||
            !retryProbeWhileCoreWakesUp(
              core: core,
              sinceCoreStart: coreLife.elapsed,
            )) {
          return speed;
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    } catch (e) {
      AppLogger.instance.debug('EphemeralXrayPing speed failed: $e');
      return (success: false, kbps: null, error: e.toString());
    } finally {
      await _killProcess(process);
      try {
        await sessionDir.delete(recursive: true);
      } catch (e) {
        AppLogger.instance.debug('Ping session dir not deleted', error: e);
      }
    }
  }

  static const maxSpeedProbeBytes = 256 * 1024 * 1024;

  @visibleForTesting
  static Future<SpeedTestResult> downloadProbeViaSocks({
    required String downloadUrl,
    required int socksPort,
    required int timeoutMs,
    int maxBytes = maxSpeedProbeBytes,
    HttpClient Function()? clientFactory,
    bool enforceHttps = true,
  }) async {
    final totalBudget = Duration(milliseconds: timeoutMs.clamp(250, 30000));
    final wallClock = Stopwatch()..start();
    Duration remaining() {
      final left = totalBudget - wallClock.elapsed;
      if (left <= Duration.zero) {
        throw TimeoutException('Speed test timed out', totalBudget);
      }
      return left;
    }

    final client = (clientFactory ?? HttpClient.new)();
    try {
      // dart:io HttpClient умеет только PROXY и DIRECT, поэтому у ядра замера HTTP-инбаунд
      client.findProxy = (_) => 'PROXY 127.0.0.1:$socksPort';
      // сертификат проверяем: иначе MITM нарисует успешный замер мёртвому серверу
      client.connectionTimeout = Duration(
        milliseconds: totalBudget.inMilliseconds.clamp(250, 8000),
      );

      final url = enforceHttps ? _ensureHttps(downloadUrl) : downloadUrl;
      final request = await client.getUrl(Uri.parse(url)).timeout(remaining());
      request.headers.set('User-Agent', 'KEQDIS/1.0');
      final response = await request.close().timeout(remaining());

      if (response.statusCode < 200 || response.statusCode >= 400) {
        unawaited(response.listen(null).cancel().catchError((_) {}));
        return (
          success: false,
          kbps: null,
          error: 'HTTP ${response.statusCode}',
        );
      }

      final sw = Stopwatch()..start();
      var bytes = 0;
      final iter = StreamIterator<List<int>>(response);
      try {
        while (await iter.moveNext().timeout(remaining())) {
          bytes += iter.current.length;
          if (bytes >= maxBytes) break;
          if (wallClock.elapsed >= totalBudget) {
            throw TimeoutException('Speed test timed out', totalBudget);
          }
        }
      } finally {
        unawaited(iter.cancel().catchError((_) {}));
      }
      sw.stop();

      if (bytes <= 0) {
        return (success: false, kbps: null, error: 'No data received');
      }
      final micros = sw.elapsedMicroseconds;
      final seconds = (micros > 0 ? micros : 1) / 1000000.0;
      final kbps = (bytes * 8 / 1000.0 / seconds).round();
      return (success: true, kbps: kbps, error: '');
    } on TimeoutException {
      return (success: false, kbps: null, error: 'Timeout');
    } catch (e) {
      return (success: false, kbps: null, error: e.toString());
    } finally {
      client.close(force: true);
    }
  }

  @visibleForTesting
  static String requestTargetOf(Uri uri) {
    final base = uri.path.isEmpty ? '/' : uri.path;
    return uri.hasQuery ? '$base?${uri.query}' : base;
  }

  static const _retryPause = Duration(milliseconds: 120);
  static const _minRetryBudgetMs = 650;
  static const _maxParallelProbeRetries = 3;
  static int _parallelProbeRetries = 0;

  @visibleForTesting
  static int firstProbeAttemptMs(int timeoutMs) {
    final clamped = timeoutMs.clamp(1000, 30000);
    if (clamped < 2000) return clamped;
    return ((clamped * 3) ~/ 5).clamp(1200, 4500);
  }

  @visibleForTesting
  static bool isExpectedProbeStatus(Uri uri, int status) {
    final path = uri.path.toLowerCase();
    if (path.endsWith('/generate_204') || path.endsWith('/gen_204')) {
      return status == 204;
    }
    final host = uri.host.toLowerCase();
    if (path == '/cdn-cgi/trace' ||
        (host == 'www.msftconnecttest.com' && path == '/connecttest.txt')) {
      return status >= 200 && status < 300;
    }
    return status >= 200 && status < 400;
  }

  @visibleForTesting
  static bool shouldRetryFailedProbe({
    required int? httpStatus,
    required Object? error,
    required String errorText,
    required int remainingAfterPauseMs,
  }) {
    if (remainingAfterPauseMs < _minRetryBudgetMs) return false;
    if (error is CertificateException ||
        errorText.contains('CERTIFICATE_VERIFY_FAILED') ||
        errorText.contains('unable to get local issuer certificate') ||
        errorText.contains('self signed certificate')) {
      return false;
    }
    if (httpStatus != null) {
      return httpStatus >= 500 || httpStatus == 408 || httpStatus == 429;
    }
    return true;
  }

  @visibleForTesting
  static Future<UrlTestResult> httpProbeViaSocks({
    required String testUrl,
    required int socksPort,
    required int timeoutMs,
    bool keepAlive = true,
  }) async {
    final uri = Uri.tryParse(_ensureHttps(testUrl));
    if (uri == null || uri.host.isEmpty) {
      return (
        success: false,
        latencyMs: null,
        error: 'Invalid URL',
        httpStatus: null,
      );
    }
    final totalMs = timeoutMs.clamp(1000, 30000);
    final wallClock = Stopwatch()..start();
    final staggerMs = firstProbeAttemptMs(totalMs);

    final handle1 = _ProbeAttemptHandle();
    final pass1Future = _httpProbeSinglePass(
      uri: uri,
      socksPort: socksPort,
      budgetMs: totalMs,
      keepAlive: keepAlive,
      handle: handle1,
    );

    final canHedge = totalMs - staggerMs >= _minRetryBudgetMs;
    if (!canHedge) {
      return (await pass1Future).result;
    }

    // первая попытка идёт с полным бюджетом totalMs: медленное рукопожатие длинной цепочки не рубится на полпути,
    // а при тихой потере пакета на пороге staggerMs рядом стартует страховочная вторая попытка
    var pass1Done = false;
    late ({UrlTestResult result, Object? rawError}) first;
    final signal1 = Completer<void>();
    unawaited(
      pass1Future.then((v) {
        first = v;
        pass1Done = true;
        if (!signal1.isCompleted) signal1.complete();
      }),
    );

    await Future.any<void>([
      signal1.future,
      Future<void>.delayed(Duration(milliseconds: staggerMs)),
    ]);

    final hedgeBudgetMs = totalMs - wallClock.elapsedMilliseconds;
    if (pass1Done ||
        hedgeBudgetMs < _minRetryBudgetMs ||
        _parallelProbeRetries >= _maxParallelProbeRetries) {
      await signal1.future;
      if (first.result.success) return first.result;
      final remainingAfterPauseMs =
          totalMs - wallClock.elapsedMilliseconds - _retryPause.inMilliseconds;
      if (!shouldRetryFailedProbe(
        httpStatus: first.result.httpStatus,
        error: first.rawError,
        errorText: first.result.error,
        remainingAfterPauseMs: remainingAfterPauseMs,
      )) {
        return first.result;
      }
      await Future<void>.delayed(_retryPause);
      final secondBudgetMs = totalMs - wallClock.elapsedMilliseconds;
      if (secondBudgetMs < _minRetryBudgetMs) return first.result;
      final handle2 = _ProbeAttemptHandle();
      final second = await _httpProbeSinglePass(
        uri: uri,
        socksPort: socksPort,
        budgetMs: secondBudgetMs,
        keepAlive: keepAlive,
        handle: handle2,
      );
      return second.result;
    }

    ++_parallelProbeRetries;
    final handle2 = _ProbeAttemptHandle();
    var pass2Done = false;
    late ({UrlTestResult result, Object? rawError}) second;
    final doneWinner = Completer<UrlTestResult>();

    void checkBoth() {
      if (doneWinner.isCompleted) return;
      if (pass1Done && first.result.success) {
        handle2.abort();
        doneWinner.complete(first.result);
        return;
      }
      if (pass2Done && second.result.success) {
        handle1.abort();
        doneWinner.complete(second.result);
        return;
      }
      if (pass1Done &&
          !shouldRetryFailedProbe(
            httpStatus: first.result.httpStatus,
            error: first.rawError,
            errorText: first.result.error,
            remainingAfterPauseMs: _minRetryBudgetMs,
          )) {
        handle2.abort();
        doneWinner.complete(first.result);
        return;
      }
      if (pass1Done && pass2Done) {
        doneWinner.complete(second.result);
      }
    }

    unawaited(signal1.future.then((_) => checkBoth()));
    final pass2Future = _httpProbeSinglePass(
      uri: uri,
      socksPort: socksPort,
      budgetMs: hedgeBudgetMs,
      keepAlive: keepAlive,
      handle: handle2,
    );
    unawaited(
      pass2Future.then((v) {
        second = v;
        pass2Done = true;
        checkBoth();
      }),
    );

    try {
      return await doneWinner.future;
    } finally {
      handle1.abort();
      handle2.abort();
      --_parallelProbeRetries;
    }
  }

  static Future<({UrlTestResult result, Object? rawError})>
  _httpProbeSinglePass({
    required Uri uri,
    required int socksPort,
    required int budgetMs,
    required bool keepAlive,
    required _ProbeAttemptHandle handle,
  }) async {
    final host = uri.host;
    final port = uri.hasPort ? uri.port : 443;
    final path = requestTargetOf(uri);
    final passDeadline = DateTime.now().add(Duration(milliseconds: budgetMs));
    Duration left([int capMs = 8000]) {
      if (handle.aborted) throw const SocketException('Probe aborted');
      final ms = passDeadline.difference(DateTime.now()).inMilliseconds;
      if (ms <= 0) throw TimeoutException('Timeout');
      return Duration(milliseconds: ms > capMs ? capMs : ms);
    }

    Socket? raw;
    SecureSocket? tls;
    HttpProbeResponseReader? connectReader;
    HttpProbeResponseReader? tlsReader;
    var closed = false;
    try {
      // HttpClient не переиспользует туннель CONNECT: каждый запрос платил заново TCP, CONNECT и TLS,
      // и сервер с честными 50 мс показывал 200
      raw = await Socket.connect(
        InternetAddress.loopbackIPv4,
        socksPort,
        timeout: left(6000),
      );
      handle.attach(raw);
      if (handle.aborted) throw const SocketException('Probe aborted');
      raw.setOption(SocketOption.tcpNoDelay, true);
      connectReader = HttpProbeResponseReader(raw);

      final bracketedHost = host.contains(':') ? '[$host]' : host;
      final hostHeader = port == 443 ? bracketedHost : '$bracketedHost:$port';
      raw.write(
        'CONNECT $bracketedHost:$port HTTP/1.1\r\n'
        'Host: $bracketedHost:$port\r\n\r\n',
      );
      await raw.flush().timeout(left());
      final tunnel = await connectReader.readResponse(
        passDeadline,
        headOnly: true,
      );
      if (tunnel.status < 200 || tunnel.status > 299) {
        return (
          result: (
            success: false,
            latencyMs: null,
            error: 'proxy CONNECT ${tunnel.status}',
            httpStatus: tunnel.status,
          ),
          rawError: null,
        );
      }

      // cancel() на живом Socket вызывает shutdown(receive) в dart:io до SecureSocket.secure
      connectReader.pause();
      // сырой сокет не проходит через WindowsSystemTrust: без этого на свежей Windows пинг давал N/A всему списку
      final tlsFuture = SecureSocket.secure(
        raw,
        host: host,
        onBadCertificate: Platform.isWindows
            ? (cert) => windowsTrustsCertificate(cert.der, host)
            : null,
      );
      unawaited(
        tlsFuture.then((s) {
          if (closed || handle.aborted) s.destroy();
        }, onError: (Object _) {}),
      );
      tls = await tlsFuture.timeout(left(8000));
      handle.attach(tls);
      if (handle.aborted) throw const SocketException('Probe aborted');
      tlsReader = HttpProbeResponseReader(tls);

      // первая попытка платит за рукопожатие, вторая меряет чистое время ответа
      UrlTestResult? best;
      final attempts = keepAlive ? 2 : 1;
      for (var attempt = 0; attempt < attempts; attempt++) {
        try {
          left();
          final sw = Stopwatch()..start();
          // всегда GET: на HEAD не отвечали как раз gstatic и Microsoft
          tls.write(
            'GET $path HTTP/1.1\r\n'
            'Host: $hostHeader\r\n'
            'User-Agent: KEQDIS/1.0\r\n'
            'Accept: */*\r\n'
            'Connection: keep-alive\r\n\r\n',
          );
          await tls.flush().timeout(left());
          final res = await tlsReader.readResponse(passDeadline);
          sw.stop();

          final ok = isExpectedProbeStatus(uri, res.status);
          final result = (
            success: ok,
            latencyMs: ok ? sw.elapsedMilliseconds : null,
            error: ok ? '' : 'HTTP ${res.status}',
            httpStatus: res.status,
          );
          if (!ok) {
            if (attempt > 0 && best != null) break;
            return (result: result, rawError: null);
          }
          if (best == null || sw.elapsedMilliseconds < best.latencyMs!) {
            best = result;
          }
          if (res.closing) break;
        } catch (_) {
          if (attempt == 0 || best == null) rethrow;
          break;
        }
      }
      return (result: best!, rawError: null);
    } on TimeoutException catch (e) {
      return (
        result: (
          success: false,
          latencyMs: null,
          error: 'Timeout',
          httpStatus: null,
        ),
        rawError: e,
      );
    } catch (e) {
      return (
        result: (
          success: false,
          latencyMs: null,
          error: e.toString(),
          httpStatus: null,
        ),
        rawError: e,
      );
    } finally {
      closed = true;
      tls?.destroy();
      raw?.destroy();
      await tlsReader?.cancel();
      await connectReader?.cancel();
    }
  }

  static String _ensureHttps(String url) {
    final trimmed = url.trim();
    if (trimmed.toLowerCase().startsWith('http://')) {
      return 'https://${trimmed.substring(7)}';
    }
    return trimmed;
  }

  // ядра стартуют пачкой и делят диск с антивирусом, 5 с не хватало; таймаут пробы сюда не годится,
  // он обрезал срок до 8 с у пинга и до 4 у автовыбора, #18
  static const coreStartupBudget = Duration(seconds: 12);

  static Future<({bool ready, int? exitCode})> _waitForPort(
    String host,
    int port,
    Duration maxWait, {
    Process? process,
  }) async {
    final deadline = DateTime.now().add(maxWait);
    var delay = const Duration(milliseconds: 20);
    while (DateTime.now().isBefore(deadline)) {
      if (process != null) {
        final code = await process.exitCode
            .then<int?>((c) => c)
            .timeout(const Duration(milliseconds: 1), onTimeout: () => null);
        if (code != null) return (ready: false, exitCode: code);
      }
      try {
        final s = await Socket.connect(
          host,
          port,
          timeout: const Duration(milliseconds: 200),
        );
        // close без подписки на поток шлёт только FIN и оставляет eventPort с дескриптором ОС навсегда
        s.destroy();
        return (ready: true, exitCode: null);
      } catch (_) {
        await Future<void>.delayed(delay);
        if (delay.inMilliseconds < 80) {
          delay = Duration(milliseconds: delay.inMilliseconds + 15);
        }
      }
    }
    return (ready: false, exitCode: null);
  }

  @visibleForTesting
  static Future<({bool ready, int? exitCode})> waitForPortForTest(
    String host,
    int port,
    Duration maxWait, {
    Process? process,
  }) => _waitForPort(host, port, maxWait, process: process);

  static String _startupError(int? exitCode, int port, _CoreLog log) =>
      exitCode != null
      ? 'Core exited with code $exitCode before opening port $port${log.tail}'
      : 'Core did not open port $port in time${log.tail}';

  static Future<void> _killProcess(Process? process) async {
    if (process == null) return;
    try {
      process.kill(ProcessSignal.sigterm);
      await process.exitCode
          .then<int?>((c) => c)
          .timeout(
            const Duration(seconds: 3),
            onTimeout: () {
              process.kill(ProcessSignal.sigkill);
              return null;
            },
          );
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 80));
  }
}

class _ProbeAttemptHandle {
  final _sockets = <Socket>[];
  bool aborted = false;

  void attach(Socket s) {
    if (aborted) {
      s.destroy();
      return;
    }
    _sockets.add(s);
  }

  void abort() {
    if (aborted) return;
    aborted = true;
    for (final s in _sockets) {
      try {
        s.destroy();
      } catch (_) {}
    }
    _sockets.clear();
  }
}

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../core/exceptions.dart';
import '../services/xray_route_decisions.dart';
import '../services/debug_log_service.dart';
import '../services/windows_desktop_service.dart';
import '../services/windows_tun_service.dart';
import '../utils/clean_core_environment.dart';
import '../utils/mihomo_api_session.dart';
import 'mihomo_hot_reload.dart';
import '../utils/desktop_tun.dart';
import 'geodata_ipc_helper.dart';
import 'connection_mode.dart';
import 'desktop_core_session.dart';
import 'desktop_traffic_stats.dart';
import 'local_proxy_probe.dart';
import 'mihomo_tun_ready.dart';
import 'socks_credential_generator.dart';
import 'tun_failure_hints.dart';
import 'tunnel_backend.dart';
import 'tunnel_session_request.dart';
import 'tunnel_state.dart';
import 'vpn_backend.dart';
import 'windows_core_paths.dart';
import 'wintun_adapters.dart';
import 'wintun_retry.dart';
import 'xray_desktop_config.dart';

class WindowsTunnelBackend
    with DesktopTrafficStats, DesktopCoreSession
    implements TunnelBackend {
  static const _method = MethodChannel('keqdroid_vpn_channel');

  static WindowsTunnelBackend? activeInstance;

  // после teardown activeInstance обнуляется, а логи нужнее всего как раз после смерти ядра
  static String lastSessionLogs = '';

  final _stateCtrl = StreamController<VpnState>.broadcast();
  Process? _xrayProcess;
  int? _xrayMetricsPort;

  // выключаем только если включали: рассылка WM_SETTINGCHANGE стоит до пяти секунд на занятом окне,
  // а остатки после падения снимает нативная уборка до старта Dart
  bool _systemProxyApplied = false;

  // раннер включает прокси в своём потоке, и выключение от стопа писало в реестр посреди включения
  Future<void>? _systemProxyEnabling;

  Process? _mihomoProcess;
  final GeodataIpcHelper _geodataHelper = GeodataIpcHelper();

  int? get clashApiPort =>
      _mihomoProcess != null ? MihomoApiSession().port : null;

  Map<String, int> get activeCorePids => {
    if (_mihomoProcess != null) 'mihomo': _mihomoProcess!.pid,
    if (_xrayProcess != null) 'xray': _xrayProcess!.pid,
  };
  Directory? _sessionDir;
  ({String username, String password})? _pendingCreds;
  ConnectionMode? _activeMode;

  @override
  ConnectionMode? get activeMode => _activeMode;
  final StringBuffer _xrayLog = StringBuffer();

  // TUN без прав администратора: ядро поднимает служба KeqdroidTun от имени SYSTEM
  bool _viaService = false;

  // отмена во время паузы между попытками: без счётчика повтор поднял бы ядро после нажатого Отключить
  int _stopEpoch = 0;

  // exitCode приходит раньше хвоста вывода, а признак отказа wintun как раз в последних строках
  Future<void>? _coreOutputDone;

  @override
  Stream<VpnState> get stateStream => _stateCtrl.stream;

  @override
  void init() {}

  @override
  void dispose() {
    if (identical(activeInstance, this)) activeInstance = null;
    unawaited(stopSession());
    _stateCtrl.close();
  }

  String exportSessionLogs({int maxLines = 400}) {
    return coreLogTail(_xrayLog, maxLines: maxLines);
  }

  @visibleForTesting
  void debugAdoptCore(
    Process process, {
    bool mihomo = false,
    int logThreshold = 0,
  }) {
    final label = mihomo ? 'mihomo' : 'xray';
    if (mihomo) {
      _mihomoProcess = process;
    } else {
      _xrayProcess = process;
    }
    xrayLogThreshold = logThreshold;
    mihomoLogFilter = mihomo;
    _coreOutputDone = _pipeProcessOutput(process);
    watchCoreExit(process, label);
  }

  @visibleForTesting
  bool get debugXrayStarted => xrayStarted;

  @visibleForTesting
  Future<void> debugApplySystemProxy(TunnelSessionRequest request) =>
      _applySystemProxy(request);

  @visibleForTesting
  Future<bool> debugWaitForPort(
    int port, {
    Process? process,
    StringBuffer? log,
    String processLabel = 'Process',
  }) => waitForLocalPort(
    port,
    process: process,
    log: log,
    processLabel: processLabel,
  );

  // на null попытку не блокируем, пусть ядро скажет своё
  Future<bool?> _isElevated() async {
    try {
      return await _method.invokeMethod<bool>('requestTunnelPermission');
    } on PlatformException {
      return null;
    }
  }

  String _sessionLogTail({int maxLines = 10}) {
    final text = exportSessionLogs(maxLines: maxLines).trim();
    return text == '(no process output)' ? '' : text;
  }

  @override
  Future<({String username, String password})?>
  fetchActiveSocksCredentials() async => null;

  @override
  Future<({String username, String password})> fetchSocksCredentials() async {
    _pendingCreds = SocksCredentialGenerator.generatePair();
    return _pendingCreds!;
  }

  @override
  Future<void> startSession(TunnelSessionRequest request) async {
    final creds = _pendingCreds;
    if (creds == null || creds.username.isEmpty || creds.password.isEmpty) {
      throw const VpnException(
        'Call fetchSocksCredentials before startSession on Windows',
      );
    }

    emit(VpnState(status: VpnStatus.connecting, activeMode: request.mode));
    _activeMode = request.mode;
    _xrayLog.clear();
    connectionLines.clear();
    XrayRouteDecisions.reset();

    try {
      await cleanupForRestart();
      activeInstance = this;
      // cleanupForRestart обнуляет режим, без возврата опрос счётчиков после трея не перезапустится
      _activeMode = request.mode;

      // без прав администратора и без службы ядро просто умирает с exit code 1, поэтому отсекаем заранее;
      // слова administrator rights ловит explainError (UiErrorCode.tunAdmin)
      _viaService = false;
      if (request.mode == ConnectionMode.tun && await _isElevated() == false) {
        if (await WindowsTunService.state() != TunServiceState.ready) {
          throw const VpnStartException(
            'TUN mode needs administrator rights: the wintun adapter and the '
            'system route table cannot be set up without them. Turn TUN on '
            'again in the app to install the keqdroid service, or use Proxy '
            'mode.',
          );
        }
        _viaService = true;
      }

      _sessionDir = await WindowsCorePaths.sessionDir();

      switch (request.vpnBackend) {
        // mihomo повторяет сам
        case VpnBackend.mihomo:
          await _startMihomoSession(request);
        case VpnBackend.xray:
          final epoch = _stopEpoch;
          await retryWhileWintunRefused(
            attempt: (n) =>
                _startXraySession(request, tunName: xrayTunNameForAttempt(n)),
            coreOutput: () => _xrayLog.toString(),
            resetAttempt: _resetXrayAttempt,
            cancelled: () => _stopEpoch != epoch,
            onRetry: (n) => AppLogger.instance.warn(
              'Windows refused the TUN adapter (attempt $n of '
              '$kWintunAttempts), trying again in '
              '${kWintunRetryPause.inSeconds} s\n${_sessionLogTail(maxLines: 4)}',
            ),
          );
      }

      startStatsLoop(request.mode);
      emitConnectedTelemetry(request.mode);

      unawaited(_verifyChainReachable(request));

      watchCoreExit(_mihomoProcess, 'mihomo');
      watchCoreExit(_xrayProcess, 'xray');
    } catch (e, st) {
      AppLogger.instance.error(
        'Windows tunnel start failed',
        error: e,
        stackTrace: st,
      );
      await cleanupForRestart();
      emit(
        VpnState(
          status: VpnStatus.error,
          errorMessage: e.toString(),
          activeMode: request.mode,
        ),
      );
      if (e is AppException) rethrow;
      throw VpnStartException(e.toString(), cause: e);
    }
  }

  Future<void> _startXraySession(
    TunnelSessionRequest request, {
    String tunName = kTunInterfaceName,
  }) async {
    final bin = await WindowsCorePaths.xrayExecutable();
    if (bin == null) {
      throw VpnStartException(
        'xray.exe not found. ${WindowsCorePaths.binariesHint}',
      );
    }
    final isTun = request.mode == ConnectionMode.tun;
    if (isTun) {
      await _ensureTunPrerequisites(bin, request);
    } else {
      await ensureLocalPortsFree(request);
    }

    final metricsPort = await freeLoopbackPort();
    final useService = _viaService && isTun;
    final prepared = await prepareXrayDesktopSessionAsync(
      request.xrayConfig,
      metricsPort: metricsPort,
      processLog: !isTun && request.processLog,
      tunName: isTun ? tunName : null,
      sanitizeForElevated: useService,
      assertSafeForElevated: useService,
    );
    xrayLogThreshold = prepared.threshold;
    mihomoLogFilter = false;
    final configFile = File('${_sessionDir!.path}/xray.json');
    await configFile.writeAsString(
      useService ? prepared.elevatedConfig : prepared.config,
    );
    _xrayMetricsPort = metricsPort;
    xrayStarted = false;

    if (useService) {
      _xrayProcess = await WindowsTunService.startCore(
        kind: 'xray',
        config: prepared.elevatedConfig,
        geoDir: await WindowsCorePaths.geoAssetDir(),
        adapterIds: ourWintunInstanceIds(),
      );
      _coreOutputDone = _pipeProcessOutput(_xrayProcess!);
    } else {
      // wintun.dll ядро грузит по имени, то есть из своего каталога
      _xrayProcess = await Process.start(
        bin,
        ['run', '-c', configFile.path],
        workingDirectory: p.dirname(bin),
        environment: buildCleanCoreEnvironment(
          tempOrHomeDir: _sessionDir!.path,
          extra: _coreProcessEnvironment(await WindowsCorePaths.geoAssetDir()),
        ),
        includeParentEnvironment: false,
        mode: ProcessStartMode.normal,
      );
      _coreOutputDone = _pipeProcessOutput(_xrayProcess!);
      // в job сразу: адаптер ядро ждёт десятки секунд, и приложение, закрытое в это время, оставляло его сиротой
      await WindowsDesktopService.registerSessionCoreProcesses(
        xrayPid: _xrayProcess!.pid,
        singboxPid: 0,
      );
    }

    if (isTun) {
      final ready = await _waitForXrayTun(_xrayProcess!);
      if (!ready) throw VpnStartException(_tunStartError(_xrayLog));
    } else {
      final socksReady = await waitForLocalPort(
        request.socksPort,
        process: _xrayProcess,
        log: _xrayLog,
        processLabel: 'xray',
      );
      if (!socksReady) {
        throw VpnStartException(
          'xray SOCKS port ${request.socksPort} did not open.\n${coreLogTail(_xrayLog)}',
        );
      }
      if (request.systemProxy) {
        final httpReady = await waitForLocalPort(
          request.httpPort,
          process: _xrayProcess,
          log: _xrayLog,
          processLabel: 'xray HTTP',
        );
        if (!httpReady) {
          throw VpnStartException(
            'xray HTTP port ${request.httpPort} did not open. '
            'System proxy needs the HTTP inbound.\n${coreLogTail(_xrayLog)}',
          );
        }
        await _applySystemProxy(request);
      }
    }
  }

  Future<void> _resetXrayAttempt() async {
    await stopCoreProcess(_xrayProcess, graceful: true);
    _xrayProcess = null;
    _xrayMetricsPort = null;
    await WindowsDesktopService.clearSessionCoreProcesses();
    _xrayLog.clear();
    connectionLines.clear();
    xrayStarted = false;
  }

  Future<void> _startMihomoSession(TunnelSessionRequest request) async {
    final bin = await WindowsCorePaths.mihomoExecutable();
    if (bin == null) {
      throw VpnStartException(
        'mihomo.exe not found. ${WindowsCorePaths.binariesHint}',
      );
    }
    final config = request.mihomoConfig;
    if (config == null || config.isEmpty) {
      throw const VpnStartException('mihomoConfig is required for mihomo');
    }

    final isTun = request.mode == ConnectionMode.tun;
    if (isTun) {
      await _ensureTunPrerequisites(bin, request);
    } else {
      await ensureLocalPortsFree(request);
    }

    var effectiveConfig = config;
    if (_viaService && isTun) {
      effectiveConfig = await _geodataHelper.startAndAttach(
        xrayBin: await WindowsCorePaths.xrayExecutable(),
        mihomoConfig: config,
        tempDir: _sessionDir!.path,
      );
      if (_geodataHelper.pid != null) {
        await WindowsDesktopService.registerSessionCoreProcesses(
          xrayPid: _geodataHelper.pid!,
          singboxPid: 0,
        );
      }
    }

    final mihomoLog = await prepareMihomoDesktopSessionAsync(
      effectiveConfig,
      assertSafeForElevated: _viaService && isTun,
    );
    xrayLogThreshold = mihomoLog.threshold;
    mihomoLogFilter = true;

    // ядро ждёт .yaml, а JSON для YAML 1.2 подмножество
    final configFile = File('${_sessionDir!.path}/mihomo.yaml');
    await configFile.writeAsString(mihomoLog.config);

    if (_viaService && isTun) {
      // ядро службы гаснет вместе с её каналом, job приложения ему не нужен и до SYSTEM не дотянется
      _mihomoProcess = await WindowsTunService.startCore(
        kind: 'mihomo',
        config: mihomoLog.config,
        geoDir: await WindowsCorePaths.geoAssetDir(),
        adapterIds: ourWintunInstanceIds(),
      );
      _coreOutputDone = _pipeProcessOutput(_mihomoProcess!);
    } else {
      final home = await WindowsCorePaths.mihomoHomeDir();
      _mihomoProcess = await Process.start(
        bin,
        ['-d', home, '-f', configFile.path],
        // wintun.dll ядро грузит по имени, то есть из каталога процесса
        workingDirectory: p.dirname(bin),
        environment: buildCleanCoreEnvironment(
          tempOrHomeDir: _sessionDir!.path,
        ),
        includeParentEnvironment: false,
        mode: ProcessStartMode.normal,
      );
      _coreOutputDone = _pipeProcessOutput(_mihomoProcess!);
      await WindowsDesktopService.registerSessionCoreProcesses(
        xrayPid: _mihomoProcess!.pid,
        singboxPid: 0,
      );
    }

    if (isTun) {
      final ready = await _waitForMihomoTun(
        process: _mihomoProcess!,
        log: _xrayLog,
      );
      if (!ready) {
        throw VpnStartException(_tunStartError(_xrayLog, core: 'mihomo.exe'));
      }
    } else {
      final socksReady = await waitForLocalPort(
        request.socksPort,
        process: _mihomoProcess,
        log: _xrayLog,
        processLabel: 'mihomo',
      );
      if (!socksReady) {
        throw VpnStartException(
          'mihomo SOCKS port ${request.socksPort} did not open.\n'
          '${coreLogTail(_xrayLog)}',
        );
      }
      if (request.systemProxy) {
        final httpReady = await waitForLocalPort(
          request.httpPort,
          process: _mihomoProcess,
          log: _xrayLog,
          processLabel: 'mihomo HTTP',
        );
        if (!httpReady) {
          throw VpnStartException(
            'mihomo HTTP port ${request.httpPort} did not open. '
            'System proxy needs the HTTP inbound.\n${coreLogTail(_xrayLog)}',
          );
        }
        await _applySystemProxy(request);
      }
    }
  }

  Future<bool> _waitForMihomoTun({
    required Process process,
    required StringBuffer log,
  }) async {
    final api = MihomoApiSession();
    final clock = Stopwatch()..start();
    while (clock.elapsedMilliseconds < _mihomoTunBudgetMs) {
      final code = await exitCodeOrNull(process);
      if (code != null) {
        await _coreOutputDrained();
        throw VpnStartException(
          'mihomo exited with code $code before the tunnel came up.\n'
          '${_tunStartError(log, core: 'mihomo.exe')}',
        );
      }
      final port = api.port;
      final state = mihomoTunState(
        coreOutput: log.toString(),
        configs: port == null
            ? null
            : await fetchMihomoConfigs(port, api.secret),
      );
      if (state != MihomoTunState.pending) return state == MihomoTunState.up;
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    return false;
  }

  // wintun.dll сносит антивирус и теряет ручная распаковка, без него адаптера нет вовсе
  Future<void> _ensureTunPrerequisites(
    String binPath,
    TunnelSessionRequest request,
  ) async {
    final wintun = File(p.join(p.dirname(binPath), 'wintun.dll'));
    if (!await wintun.exists()) {
      throw VpnStartException(
        'wintun.dll is missing next to ${p.basename(binPath)} (${wintun.path}). '
        'TUN mode cannot create the network adapter without it — antivirus '
        'quarantine and half-unpacked portable builds are the usual reasons. '
        'Reinstall the app or use Proxy mode.',
      );
    }
    // Остаток ядра, убитого посреди ожидания: пока такой висел, 27.10.2026 Windows отказала и mihomo четыре раза
    // подряд. Без прав удалить адаптер может только служба, она делает это перед запуском ядра
    if (!_viaService) {
      final removed = await WindowsDesktopService.removeStaleTunAdapters(
        ourWintunInstanceIds(),
      );
      if (removed.isNotEmpty) {
        AppLogger.instance.info(
          'Removed stale TUN adapters: ${removed.join(', ')}',
        );
      }
    }
    await ensureLocalPortsFree(request);
  }

  Future<void> _applySystemProxy(TunnelSessionRequest request) async {
    AppLogger.instance.info(
      'setSystemProxy: socks=${request.socksPort} http=${request.httpPort}',
    );
    // до вызова: наполовину применённый прокси тоже надо снять
    _systemProxyApplied = true;
    final enabling = _method
        .invokeMethod<Map<Object?, Object?>>('setSystemProxy', {
          'enabled': true,
          'host': '127.0.0.1',
          'socksPort': request.socksPort,
          'httpPort': request.httpPort,
          'probe': false,
        });
    _systemProxyEnabling = enabling.then<void>((_) {}, onError: (Object _) {});
    try {
      final proxyResult = await enabling;
      final registryEnabled = proxyResult?['registryEnabled'] == true;
      final registryServer = proxyResult?['registryServer']?.toString() ?? '';
      final logFile = proxyResult?['logFile']?.toString() ?? '';
      AppLogger.instance.info(
        'System proxy OK: registry enabled=$registryEnabled '
        'server=$registryServer logFile=$logFile',
      );
      unawaited(_logProxyProbesInBackground(request.httpPort));
      if (!registryEnabled ||
          !_registryProxyMatchesHttp(registryServer, request.httpPort)) {
        await _appendProxyDebugLogs('validation failed');
        throw VpnStartException(
          'System proxy was not applied (enabled=$registryEnabled, '
          'server="$registryServer", expected HTTP on 127.0.0.1:${request.httpPort}). '
          'Check Windows proxy settings (Settings → Network → Proxy).',
        );
      }
    } on PlatformException catch (e) {
      await _appendProxyDebugLogs('setSystemProxy PlatformException');
      final details = e.details;
      final detailLogs = details is Map ? details['logs']?.toString() : null;
      final logFile = details is Map ? details['logFile']?.toString() : null;
      final buffer = StringBuffer(e.message ?? e.code);
      if (logFile != null && logFile.isNotEmpty) {
        buffer.writeln();
        buffer.writeln('Log file: $logFile');
      }
      if (detailLogs != null && detailLogs.isNotEmpty) {
        buffer.writeln();
        buffer.writeln('--- Proxy debug (native) ---');
        buffer.writeln(detailLogs);
      }
      throw VpnStartException(buffer.toString(), cause: e);
    }
  }

  @override
  Iterable<Process?> get sessionCores => [_mihomoProcess, _xrayProcess];

  @override
  String? coreExitHint(String coreOutput) =>
      tunFailureHint(coreOutput, windows: true)?.message;

  @override
  String coreExitDetails() {
    final details = _sessionLogTail();
    // причину ищем во всём выводе: настоящая ошибка часто выше десятка строк агонии ядра
    final hint = coreExitHint(exportSessionLogs());
    return '${hint == null ? '' : '\n$hint'}'
        '${details.isEmpty ? '' : '\n$details'}';
  }

  @override
  Future<bool> reloadMihomoConfig(TunnelSessionRequest request) async {
    final config = request.mihomoConfig;
    final dir = _sessionDir;
    final api = MihomoApiSession();
    final port = api.port;
    if (_mihomoProcess == null ||
        stoppingSession ||
        dir == null ||
        port == null ||
        config == null ||
        config.isEmpty ||
        request.mode != _activeMode) {
      return false;
    }
    final effectiveConfig = _viaService && _activeMode == ConnectionMode.tun
        ? _geodataHelper.attachToReloadConfig(config)
        : config;
    final mihomoLog = await prepareMihomoDesktopSessionAsync(
      effectiveConfig,
      assertSafeForElevated: _viaService && _activeMode == ConnectionMode.tun,
    );
    if (!await putMihomoConfig(
      port: port,
      secret: api.secret,
      config: mihomoLog.config,
    )) {
      return false;
    }
    xrayLogThreshold = mihomoLog.threshold;
    mihomoLogFilter = true;
    // сбор диагностики кладёт в отчёт этот файл
    await File('${dir.path}/mihomo.yaml').writeAsString(mihomoLog.config);
    return true;
  }

  @override
  Future<void> stopSession() async {
    _stopEpoch++;
    await super.stopSession();
  }

  @override
  Future<void> stopSessionInner({bool emitStates = true}) async {
    final wasTun = _activeMode == ConnectionMode.tun;
    stopStatsLoop();
    final logs = exportSessionLogs();
    if (logs.trim().isNotEmpty && logs.trim() != '(no process output)') {
      lastSessionLogs = logs;
    }
    if (emitStates) emit(const VpnState(status: VpnStatus.disconnecting));

    if (_systemProxyApplied) {
      await _systemProxyEnabling;
      _systemProxyEnabling = null;
      try {
        await _method.invokeMethod<void>('setSystemProxy', {'enabled': false});
      } catch (e) {
        AppLogger.instance.warn('System proxy not turned off', error: e);
      }
      _systemProxyApplied = false;
    }

    // мягко, чтобы xray вернул адаптер, маршруты и weak host send
    await stopCoreProcess(_xrayProcess, graceful: true);
    // mihomo слушает сигналы, а не stdin, и на Windows его остановит только жёсткий TerminateProcess;
    // уборку адаптера доделывает драйвер, её ждёт _awaitTunAdapterGone
    await stopCoreProcess(_mihomoProcess);
    await _geodataHelper.stop();
    _xrayProcess = null;
    _mihomoProcess = null;
    _xrayMetricsPort = null;

    await WindowsDesktopService.clearSessionCoreProcesses();

    // процесс мёртв, а адаптер ещё нет, и на занятом имени ядро делает OpenAdapter и настраивает умирающий;
    // ждём только после TUN, потому что чужой sing-box рядом держит тот же 172.19.0.1
    if (wasTun) await _awaitTunAdapterGone();

    final dir = _sessionDir;
    _sessionDir = null;
    await deleteSessionDir(dir);

    _activeMode = null;
    if (identical(activeInstance, this)) activeInstance = null;
    if (emitStates) emit(VpnState.disconnected);
  }

  @override
  Future<bool> requestTunnelPermission() async {
    try {
      final ok = await _method.invokeMethod<bool>('requestTunnelPermission');
      return ok ?? false;
    } on PlatformException {
      return false;
    }
  }

  // счётчики API ядра, а не адаптера: рукопожатия TCP отвечает локальный стек,
  // и пришло было бы и от мёртвого сервера
  @override
  Future<({int down, int up})?> sessionTrafficCounters() async {
    if (_mihomoProcess != null) {
      final api = MihomoApiSession();
      final port = api.port;
      return port == null ? null : queryClashTraffic(port, secret: api.secret);
    }
    final port = _xrayMetricsPort;
    if (_xrayProcess == null || port == null) return null;
    return queryXrayTraffic(port);
  }

  @override
  Future<VpnState> getCurrentState() async {
    if (_xrayProcess != null || _mihomoProcess != null) {
      return buildConnectedState(_activeMode);
    }
    return VpnState.disconnected;
  }

  @override
  Future<List<Map<String, dynamic>>> getInstalledApps({
    bool includeSystem = false,
  }) async {
    try {
      final result = await _method.invokeMethod<List<dynamic>>(
        'listProcesses',
        <String, dynamic>{'includeSystem': includeSystem},
      );
      return result?.map((e) => Map<String, dynamic>.from(e as Map)).toList() ??
          [];
    } on PlatformException catch (e) {
      AppLogger.instance.warn('listProcesses failed: ${e.message}');
      return [];
    } catch (e, st) {
      AppLogger.instance.error(
        'listProcesses failed',
        error: e,
        stackTrace: st,
      );
      return [];
    }
  }

  @override
  Future<String?> getAppIcon(String path) async {
    if (path.isEmpty) return null;
    try {
      final result = await _method.invokeMethod<String>(
        'getAppIcon',
        <String, dynamic>{'path': path},
      );
      if (result == null || result.isEmpty) return null;
      return result;
    } on PlatformException catch (e) {
      AppLogger.instance.debug('getAppIcon failed: ${e.message}');
      return null;
    } catch (_) {
      return null;
    }
  }

  static Map<String, String> _coreProcessEnvironment(String? geoDir) => {
    'XRAY_LOCATION_ASSET': ?geoDir,
    kXrayStopOnStdinEof: '1',
  };

  Future<void> _pipeProcessOutput(Process process) => coreOutputDone([
    for (final lines in listenCoreOutput(process, _xrayLog))
      lines.asFuture<void>().catchError((Object _) {}),
  ]);

  // core.Start пишет started после всех входов, у TUN к этому времени есть адрес и маршруты
  Future<bool> _waitForXrayTun(Process process) async {
    var waited = 0;
    while (waited < _xrayTunBudgetMs) {
      final code = await exitCodeOrNull(process);
      if (code != null) {
        await _coreOutputDrained();
        throw VpnStartException(
          'xray exited with code $code before the tunnel came up.\n'
          '${_tunStartError(_xrayLog)}',
        );
      }
      if (xrayStarted) return true;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      waited += 300;
    }
    return false;
  }

  // xray сперва открывает адаптер по имени, потом создаёт, mihomo создаёт трижды, и ещё 10 с на geo-базы;
  // убитое раньше ядро бросило бы адаптер с ошибкой
  static const _xrayTunBudgetMs = 2 * kWintunWaitMs + 10000;
  static const _mihomoTunBudgetMs = kWintunAttempts * kWintunWaitMs + 10000;

  Future<void> _coreOutputDrained() async {
    await _coreOutputDone?.timeout(
      const Duration(seconds: 2),
      onTimeout: () {},
    );
  }

  String _tunStartError(StringBuffer log, {String core = 'xray.exe'}) {
    final text = log.toString();
    return tunStartFailureMessage(
      fallback:
          'The TUN tunnel did not start. Run the app as Administrator '
          'and make sure wintun.dll sits next to $core.',
      coreOutput: text,
      windows: true,
      tail: coreLogTail(log),
    );
  }

  Future<void> _awaitTunAdapterGone() async {
    const budgetMs = 6000;
    var waited = 0;
    while (waited < budgetMs) {
      if (!await _tunAdapterUp()) return;
      await Future<void>.delayed(const Duration(milliseconds: 250));
      waited += 250;
    }
    AppLogger.instance.warn(
      'TUN adapter $kTunInterfaceAddress is still up ${budgetMs ~/ 1000}s after '
      'the core was stopped. The next TUN start may take over the dying '
      'adapter instead of creating a new one.',
    );
  }

  // ищем по адресу: его задаём мы, а имя интерфейса на Windows зависит от системы
  Future<bool> _tunAdapterUp() async {
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );
      for (final iface in interfaces) {
        if (iface.name == kTunInterfaceName) return true;
        for (final addr in iface.addresses) {
          if (addr.address == kTunInterfaceAddress) return true;
        }
      }
    } catch (_) {}
    return false;
  }

  @override
  void emit(VpnState state) {
    if (!_stateCtrl.isClosed) _stateCtrl.add(state);
  }

  @override
  @override
  Future<void> pollTrafficStats(
    ConnectionMode mode, {
    bool force = false,
  }) async {
    if (!statsPollingEnabled && !force) return;
    if (_xrayProcess == null && _mihomoProcess == null) return;
    try {
      final int inOctets;
      final int outOctets;

      if (_mihomoProcess != null) {
        final api = MihomoApiSession();
        final port = api.port;
        if (port == null) {
          emitConnectedTelemetry(mode);
          return;
        }
        final t = await queryClashTraffic(port, secret: api.secret);
        if (t == null) {
          emitConnectedTelemetry(mode);
          return;
        }
        inOctets = t.down;
        outOctets = t.up;
      } else if (mode == ConnectionMode.tun) {
        final result = await _method.invokeMethod<Map<Object?, Object?>>(
          'getTrafficStats',
          {'mode': 'tun'},
        );
        if (result == null || result['ok'] != true) {
          emitConnectedTelemetry(mode);
          return;
        }
        inOctets = (result['inOctets'] as num?)?.toInt() ?? 0;
        outOctets = (result['outOctets'] as num?)?.toInt() ?? 0;
      } else if (mode == ConnectionMode.proxy && _xrayMetricsPort != null) {
        final t = await queryXrayTraffic(_xrayMetricsPort!);
        if (t == null) {
          emitConnectedTelemetry(mode);
          return;
        }
        inOctets = t.down;
        outOctets = t.up;
      } else {
        emitConnectedTelemetry(mode);
        return;
      }

      if (!statsBaselineTaken) {
        statsBaselineTaken = true;
        prevInOctets = inOctets;
        prevOutOctets = outOctets;
        resumeBaselinePending = false;
        emitConnectedTelemetry(mode);
        return;
      }

      final deltaIn = inOctets >= prevInOctets ? inOctets - prevInOctets : 0;
      final deltaOut = outOctets >= prevOutOctets
          ? outOctets - prevOutOctets
          : 0;
      prevInOctets = inOctets;
      prevOutOctets = outOctets;
      totalDownload += deltaIn;
      totalUpload += deltaOut;

      final suppressSpeed = resumeBaselinePending;
      resumeBaselinePending = false;
      emitConnectedTelemetry(
        mode,
        downloadSpeed: suppressSpeed ? null : deltaIn,
        uploadSpeed: suppressSpeed ? null : deltaOut,
      );
    } catch (e) {
      AppLogger.instance.debug('getTrafficStats failed: $e');
    }
  }

  Future<void> _logProxyProbesInBackground(int httpPort) async {
    try {
      final localProbe = await _probeLocalHttpProxy(httpPort);
      await _proxyDebugLogViaChannel(
        'Background local HTTP probe: $localProbe',
      );
      final result = await _method.invokeMethod<Map<Object?, Object?>>(
        'testSystemProxyHttp',
      );
      final winInet = result?['winInet'];
      final winHttp = result?['winHttp'];
      AppLogger.instance.info(
        'System proxy probes (background): winInet=$winInet winHttp=$winHttp',
      );
      await _proxyDebugLogViaChannel(
        'Background OS probes: winInet=$winInet winHttp=$winHttp '
        '(204=system proxy works like Chrome)',
      );
      if (winInet != 204 && winHttp != 204) {
        AppLogger.instance.warn(
          'System proxy registry is set but OS HTTP probes did not return 204. '
          'Fully quit and restart the browser. Firefox: enable system proxy.',
        );
      }
    } catch (e) {
      AppLogger.instance.debug('Background proxy probes failed: $e');
    }
  }

  Future<void> _verifyChainReachable(TunnelSessionRequest request) async {
    await Future<void>.delayed(const Duration(seconds: 3));
    if (_activeMode == null) return;
    final result = await _probeLocalHttpProxy(request.httpPort);
    if (result.contains('status=204') || result.contains('status=200')) return;
    if (_activeMode == null) return;
    AppLogger.instance.warn(
      'The tunnel is up, but a test request through the core did not go '
      'through ($result). Nothing will load until this is fixed — the usual '
      'reasons are an unreachable or expired server, wrong server settings, or '
      'a routing rule that blocks the test address.',
    );
  }

  Future<String> _probeLocalHttpProxy(int httpPort) async {
    final result = await probeLocalHttpProxy(httpPort);
    if (result.status != null) return 'status=${result.status}';
    return 'FAILED (${result.error}) — Xray HTTP inbound on 127.0.0.1:$httpPort '
        'may be down or routing blocks the test URL';
  }

  Future<void> _proxyDebugLogViaChannel(String message) async {
    try {
      await _method.invokeMethod<void>('appendProxyDebugLog', {
        'message': message,
      });
    } catch (_) {}
  }

  Future<void> _appendProxyDebugLogs(String reason) async {
    try {
      final path = await DebugLogService.getProxyDebugLogPath();
      final logs = await DebugLogService.getProxyDebugLogs(maxLines: 200);
      AppLogger.instance.error('Proxy debug ($reason)\nFile: $path\n$logs');
    } catch (e) {
      AppLogger.instance.warn('Proxy debug logs unavailable: $e');
    }
  }

  static bool _registryProxyMatchesHttp(String registryServer, int httpPort) {
    if (registryServer.isEmpty) return false;
    final hostPort = '127.0.0.1:$httpPort';
    if (registryServer == hostPort) return true;
    return registryServer.contains('http=$hostPort') &&
        registryServer.contains('https=$hostPort');
  }
}

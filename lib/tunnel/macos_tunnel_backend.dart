import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/app_logger.dart';
import '../core/exceptions.dart';
import '../models/xray_core_settings.dart';
import '../platform/vpn_native_bridge.dart';
import '../services/macos_tun_service.dart';
import '../services/xray_route_decisions.dart';
import '../utils/core_geodata_token.dart';
import '../utils/clean_core_environment.dart';
import '../utils/desktop_tun.dart';
import '../utils/macos_app_bundle.dart';
import '../utils/mihomo_api_session.dart';
import 'geodata_ipc_helper.dart';
import 'connection_mode.dart';
import 'desktop_core_session.dart';
import 'desktop_traffic_stats.dart';
import 'local_proxy_probe.dart';
import 'macos_core_paths.dart';
import 'macos_elevation.dart';
import 'macos_mihomo_dns.dart';
import 'macos_system_proxy.dart';
import 'mihomo_hot_reload.dart';
import 'mihomo_tun_ready.dart';
import 'socks_credential_generator.dart';
import 'tun_failure_hints.dart';
import 'tunnel_backend.dart';
import 'tunnel_session_request.dart';
import 'tunnel_state.dart';
import 'vpn_backend.dart';
import 'wintun_retry.dart';
import 'xray_desktop_config.dart';

class MacosTunnelBackend
    with DesktopTrafficStats, DesktopCoreSession
    implements TunnelBackend {
  static const tunInterfaceName = kMacosTunInterfaceName;
  static const coresLogName = 'keqdroid_cores.log';
  static const _tunStartBudgetMs = 20000;

  static MacosTunnelBackend? activeInstance;
  static String lastSessionLogs = '';

  final _stateCtrl = StreamController<VpnState>.broadcast();
  final StringBuffer _xrayLog = StringBuffer();

  Process? _xrayProcess;
  Process? _mihomoProcess;
  final GeodataIpcHelper _geodataHelper = GeodataIpcHelper();
  Directory? _sessionDir;
  ConnectionMode? _activeMode;
  int? _xrayMetricsPort;
  bool _viaService = false;
  bool _systemProxyApplied = false;
  Future<void>? _coreOutputDone;
  List<String> _lastPhysicalDns = const [];
  MacosMihomoDnsWatch? _dnsWatch;
  Future<bool>? _reloadPending;

  @override
  ConnectionMode? get activeMode => _activeMode;

  int? get clashApiPort =>
      _mihomoProcess != null ? MihomoApiSession().port : null;

  String get clashApiSecret => MihomoApiSession().secret;

  Map<String, int> get activeCorePids => {
    if (_mihomoProcess != null) 'mihomo': _mihomoProcess!.pid,
    if (_xrayProcess != null) 'xray': _xrayProcess!.pid,
  };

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

  String exportSessionLogs({int maxLines = 400}) =>
      coreLogTail(_xrayLog, maxLines: maxLines);

  String _sessionLogTail({int maxLines = 10}) {
    final text = exportSessionLogs(maxLines: maxLines).trim();
    return text == '(no process output)' ? '' : text;
  }

  Future<void> _dumpLogsToFile(String logs) async {
    try {
      final dir = (await getApplicationSupportDirectory()).path;
      final path = p.join(dir, coresLogName);
      await File(path).writeAsString(logs);
      await Process.run('/bin/chmod', ['600', path]);
    } catch (e) {
      AppLogger.instance.debug('Core logs not written', error: e);
    }
  }

  @override
  Future<({String username, String password})?>
  fetchActiveSocksCredentials() async => null;

  @override
  Future<({String username, String password})> fetchSocksCredentials() async =>
      SocksCredentialGenerator.generatePair();

  @override
  Future<void> startSession(TunnelSessionRequest request) async {
    emit(VpnState(status: VpnStatus.connecting, activeMode: request.mode));
    _activeMode = request.mode;
    _xrayLog.clear();
    connectionLines.clear();
    XrayRouteDecisions.reset();

    try {
      await cleanupForRestart();
      activeInstance = this;
      _activeMode = request.mode;

      _viaService = false;
      if (request.mode == ConnectionMode.tun && !macosRunningAsRoot()) {
        if (await MacosTunService.state() != TunServiceState.ready) {
          throw const VpnStartException(
            'TUN mode needs administrator rights: the utun interface and the '
            'system route table cannot be set up without them. Turn TUN on '
            'again in the app to install the keqdroid service, or use Proxy '
            'mode.',
          );
        }
        _viaService = true;
      }

      if (request.mode == ConnectionMode.tun && await _tunInterfaceExists()) {
        throw VpnStartException(
          'The macOS interface $tunInterfaceName already exists. Disconnect '
          'the other tunnel or wait for the previous keqdroid core to stop.',
        );
      }

      _sessionDir = await MacosCorePaths.sessionDir();

      switch (request.vpnBackend) {
        case VpnBackend.mihomo:
          await _startMihomoSession(request);
        case VpnBackend.xray:
          await _startXraySession(request);
      }

      startStatsLoop(request.mode);
      emitConnectedTelemetry(request.mode);

      unawaited(_verifyChainReachable(request));

      watchCoreExit(_mihomoProcess, 'mihomo');
      watchCoreExit(_xrayProcess, 'xray');
    } catch (e, st) {
      AppLogger.instance.error(
        'macOS tunnel start failed',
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

  Future<void> _startXraySession(TunnelSessionRequest request) async {
    final isTun = request.mode == ConnectionMode.tun;
    final bin = _viaService && isTun
        ? MacosCorePaths.bundledCorePath('xray')
        : await MacosCorePaths.xrayExecutable();
    if (bin == null) {
      throw VpnStartException('xray not found. ${MacosCorePaths.binariesHint}');
    }

    final geoDir = await MacosCorePaths.geoAssetDir();
    assertGeoAssetsPresent(
      config: request.xrayConfig,
      backend: VpnBackend.xray,
      geoDir: geoDir,
    );

    await ensureLocalPortsFree(request);

    final rawXrayConfig = isTun
        ? injectXrayPhysicalDns(request.xrayConfig, await _detectPhysicalDns())
        : request.xrayConfig;

    final metricsPort = await freeLoopbackPort();
    final useService = _viaService && isTun;
    final prepared = await prepareXrayDesktopSessionAsync(
      rawXrayConfig,
      metricsPort: metricsPort,
      processLog: !isTun && request.processLog,
      tunName: isTun ? tunInterfaceName : null,
      sanitizeForElevated: useService,
      assertSafeForElevated: useService,
    );
    xrayLogThreshold = prepared.threshold;
    mihomoLogFilter = false;
    final configFile = File(p.join(_sessionDir!.path, 'xray.json'));
    await configFile.writeAsString(
      useService ? prepared.elevatedConfig : prepared.config,
    );
    _xrayMetricsPort = metricsPort;
    xrayStarted = false;

    if (useService) {
      _xrayProcess = await MacosTunService.startCore(
        kind: 'xray',
        config: prepared.elevatedConfig,
        geoDir: geoDir,
      );
    } else {
      _xrayProcess = await Process.start(
        bin,
        ['run', '-c', configFile.path],
        workingDirectory: _sessionDir!.path,
        environment: buildCleanCoreEnvironment(
          tempOrHomeDir: _sessionDir!.path,
          extra: {'XRAY_LOCATION_ASSET': ?geoDir, kXrayStopOnStdinEof: '1'},
        ),
        includeParentEnvironment: false,
        mode: ProcessStartMode.normal,
      );
    }
    _coreOutputDone = _pipeProcessOutput(_xrayProcess!);

    if (isTun) {
      final ready = await _waitForXrayTun(_xrayProcess!);
      if (!ready) throw VpnStartException(_tunStartError(_xrayLog));
      return;
    }

    final socksReady = await waitForLocalPort(
      request.socksPort,
      process: _xrayProcess,
      log: _xrayLog,
      processLabel: 'xray',
    );
    if (!socksReady) {
      throw VpnStartException(
        'xray SOCKS port ${request.socksPort} did not open.\n'
        '${coreLogTail(_xrayLog)}',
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

  Future<void> _startMihomoSession(TunnelSessionRequest request) async {
    final isTun = request.mode == ConnectionMode.tun;
    final bin = _viaService && isTun
        ? MacosCorePaths.bundledCorePath('mihomo')
        : await MacosCorePaths.mihomoExecutable();
    if (bin == null) {
      throw VpnStartException(
        'mihomo not found. ${MacosCorePaths.binariesHint}',
      );
    }
    final config = request.mihomoConfig;
    if (config == null || config.isEmpty) {
      throw const VpnStartException('mihomoConfig is required for mihomo');
    }

    final geoDir = await MacosCorePaths.geoAssetDir();
    final homeDir = (_viaService && isTun)
        ? null
        : await MacosCorePaths.mihomoHomeDir();
    assertGeoAssetsPresent(
      config: config,
      backend: VpnBackend.mihomo,
      geoDir: geoDir,
      fallbackGeoDir: homeDir,
    );

    await ensureLocalPortsFree(request);

    var effectiveConfig = config;
    if (_viaService && isTun) {
      effectiveConfig = await _geodataHelper.startAndAttach(
        xrayBin: await MacosCorePaths.xrayExecutable(),
        mihomoConfig: config,
        tempDir: _sessionDir!.path,
      );
    } else {
      await MacosCorePaths.xrayExecutable();
    }

    final physicalDns = isTun ? await _detectPhysicalDns() : const <String>[];
    final rawMihomoConfig = isTun
        ? injectMihomoPhysicalDns(effectiveConfig, physicalDns)
        : effectiveConfig;

    final mihomoLog = await prepareMihomoDesktopSessionAsync(
      rawMihomoConfig,
      assertSafeForElevated: _viaService && isTun,
    );
    xrayLogThreshold = mihomoLog.threshold;
    mihomoLogFilter = true;

    final configFile = File(p.join(_sessionDir!.path, 'mihomo.yaml'));
    await configFile.writeAsString(mihomoLog.config);

    if (_viaService && isTun) {
      _mihomoProcess = await MacosTunService.startCore(
        kind: 'mihomo',
        config: mihomoLog.config,
        geoDir: geoDir,
      );
    } else {
      _mihomoProcess = await Process.start(
        bin,
        ['-d', homeDir!, '-f', configFile.path],
        workingDirectory: _sessionDir!.path,
        environment: buildCleanCoreEnvironment(
          tempOrHomeDir: _sessionDir!.path,
        ),
        includeParentEnvironment: false,
        mode: ProcessStartMode.normal,
      );
    }
    _coreOutputDone = _pipeProcessOutput(_mihomoProcess!);

    if (isTun) {
      final ready = await _waitForMihomoTun(
        process: _mihomoProcess!,
        log: _xrayLog,
      );
      if (!ready) {
        throw VpnStartException(_tunStartError(_xrayLog, core: 'mihomo'));
      }
      _watchPhysicalDns(effectiveConfig, physicalDns, rawMihomoConfig);
      return;
    }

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

  Future<List<String>> _detectPhysicalDns() async {
    String? primaryInterface;
    try {
      final routeRes = await Process.run('/sbin/route', const [
        '-n',
        'get',
        'default',
      ]).timeout(const Duration(seconds: 2));
      if (routeRes.exitCode == 0) {
        primaryInterface = parseDefaultRouteInterface('${routeRes.stdout}');
      }
    } catch (e) {
      AppLogger.instance.debug('macOS default route lookup failed: $e');
    }

    try {
      final scutilRes = await Process.run('/usr/sbin/scutil', const [
        '--dns',
      ]).timeout(const Duration(seconds: 2));
      if (scutilRes.exitCode == 0) {
        final parsed = parseScutilDns(
          '${scutilRes.stdout}',
          primaryInterface: primaryInterface,
        );
        if (parsed.isNotEmpty) {
          _lastPhysicalDns = parsed;
          return parsed;
        }
      }
    } catch (e) {
      AppLogger.instance.debug('macOS scutil --dns lookup failed: $e');
    }

    if (primaryInterface != null) {
      try {
        final portsRes = await Process.run('/usr/sbin/networksetup', const [
          '-listallhardwareports',
        ]).timeout(const Duration(seconds: 2));
        if (portsRes.exitCode == 0) {
          final service = parseServiceForDevice(
            '${portsRes.stdout}',
            primaryInterface,
          );
          if (service != null) {
            final dnsRes = await Process.run('/usr/sbin/networksetup', [
              '-getdnsservers',
              service,
            ]).timeout(const Duration(seconds: 2));
            if (dnsRes.exitCode == 0) {
              final fromSetup = parseNetworksetupDns('${dnsRes.stdout}');
              if (fromSetup.isNotEmpty) {
                _lastPhysicalDns = fromSetup;
                return fromSetup;
              }
            }
          }
        }
      } catch (e) {
        AppLogger.instance.debug('macOS networksetup DNS lookup failed: $e');
      }
    }

    try {
      final resolv = File('/etc/resolv.conf');
      if (resolv.existsSync()) {
        final fromResolv = parseResolvConfDns(resolv.readAsStringSync());
        if (fromResolv.isNotEmpty) {
          _lastPhysicalDns = fromResolv;
          return fromResolv;
        }
      }
    } catch (_) {}

    return _lastPhysicalDns;
  }

  @visibleForTesting
  static String? parseDefaultRouteInterface(
    String routeOutput, {
    String tunInterface = tunInterfaceName,
  }) {
    for (final raw in routeOutput.split('\n')) {
      final line = raw.trim();
      if (!line.startsWith('interface:')) continue;
      final name = line.substring('interface:'.length).trim();
      if (name.isEmpty ||
          name == tunInterface ||
          name.startsWith('lo') ||
          name.startsWith('utun')) {
        return null;
      }
      return name;
    }
    return null;
  }

  @visibleForTesting
  static String? parseServiceForDevice(
    String hardwarePortsOutput,
    String device,
  ) {
    String? currentPort;
    for (final raw in hardwarePortsOutput.split('\n')) {
      final line = raw.trim();
      if (line.startsWith('Hardware Port:')) {
        currentPort = line.substring('Hardware Port:'.length).trim();
      } else if (line.startsWith('Device:')) {
        final dev = line.substring('Device:'.length).trim();
        if (dev == device && currentPort != null && currentPort.isNotEmpty) {
          return currentPort;
        }
      }
    }
    return null;
  }

  @visibleForTesting
  static List<String> parseNetworksetupDns(String output) {
    final text = output.trim();
    if (text.isEmpty || text.startsWith("There aren't any")) return const [];
    final out = <String>[];
    for (final line in text.split('\n')) {
      final usable = usablePhysicalDnsServer(line);
      if (usable != null && !out.contains(usable)) out.add(usable);
    }
    return out;
  }

  @visibleForTesting
  static List<String> parseResolvConfDns(String content) {
    final out = <String>[];
    for (final raw in content.split('\n')) {
      final hash = raw.indexOf('#');
      final line = (hash >= 0 ? raw.substring(0, hash) : raw).trim();
      if (!line.startsWith('nameserver')) continue;
      final parts = line.split(RegExp(r'\s+'));
      if (parts.length < 2) continue;
      final usable = usablePhysicalDnsServer(parts[1]);
      if (usable != null && !out.contains(usable)) out.add(usable);
    }
    return out;
  }

  static final _ipLiteralChars = RegExp(r'^[0-9a-fA-F:.]+$');

  @visibleForTesting
  static String? usablePhysicalDnsServer(String? raw) {
    if (raw == null) return null;
    var trimmed = raw.trim();
    if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
      trimmed = trimmed.substring(1, trimmed.length - 1);
    }
    if (trimmed.isEmpty ||
        trimmed.contains('%') ||
        !_ipLiteralChars.hasMatch(trimmed)) {
      return null;
    }
    if (trimmed == '0.0.0.0' || trimmed == '::') return null;
    final addr = InternetAddress.tryParse(trimmed);
    if (addr == null) return null;
    if (addr.isLoopback || addr.isLinkLocal || addr.isMulticast) return null;
    final b = addr.rawAddress;
    if (b.length == 4) {
      final b0 = b[0];
      final b1 = b[1];
      final b2 = b[2];
      final b3 = b[3];
      if (b0 == 0 || b0 == 127 || b0 >= 224) return null;
      if (b0 == 169 && b1 == 254) return null;
      if (b0 == 172 && b1 == 19 && b2 == 0 && b3 <= 3) return null;
      if (b0 == 198 && (b1 == 18 || b1 == 19)) return null;
      return '$b0.$b1.$b2.$b3';
    }
    if (b.length == 16) {
      if (b.every((byte) => byte == 0)) return null;
      var v4Mapped = b[10] == 0xff && b[11] == 0xff;
      for (var i = 0; i < 10 && v4Mapped; i++) {
        if (b[i] != 0) v4Mapped = false;
      }
      if (v4Mapped) {
        return usablePhysicalDnsServer('${b[12]}.${b[13]}.${b[14]}.${b[15]}');
      }
      if (b[0] == 0x20 &&
          b[1] == 0x01 &&
          b[2] == 0x00 &&
          b[3] == 0x02 &&
          b[4] == 0x00 &&
          b[5] == 0x00) {
        return null;
      }
      if (b[0] == 0xfc && b[1] == 0x00 && (b[2] & 0xc0) == 0) return null;
      if (b[0] == 0xfd &&
          b[1] == 0xfe &&
          b[2] == 0xdc &&
          b[3] == 0xba &&
          b[4] == 0x98 &&
          b[5] == 0x76) {
        return null;
      }
      return '[${trimmed.toLowerCase()}]';
    }
    return null;
  }

  static final _scutilResolverHeader = RegExp(r'^resolver\s+#\d+\s*$');
  static final _scutilNameserver = RegExp(r'^nameserver\[\d+\]\s*:\s*(\S+)');
  static final _scutilIfIndex = RegExp(r'^if_index\s*:\s*\d+\s*\(([^)]+)\)');
  static final _scutilDomain = RegExp(r'^domain\s*:\s*(\S+)');
  static final _scutilOptions = RegExp(r'^options\s*:\s*(.+)$');

  @visibleForTesting
  static List<String> parseScutilDns(
    String scutilOutput, {
    String? primaryInterface,
  }) {
    final blocks = <({List<String> servers, String? iface, String? domain, bool mdns})>[];
    var currentServers = <String>[];
    String? currentIface;
    String? currentDomain;
    var currentMdns = false;
    var inBlock = false;

    void flush() {
      if (!inBlock) return;
      blocks.add((
        servers: currentServers,
        iface: currentIface,
        domain: currentDomain,
        mdns: currentMdns,
      ));
      currentServers = <String>[];
      currentIface = null;
      currentDomain = null;
      currentMdns = false;
    }

    for (final rawLine in scutilOutput.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (_scutilResolverHeader.hasMatch(line)) {
        flush();
        inBlock = true;
        continue;
      }
      if (!inBlock) continue;

      final nsMatch = _scutilNameserver.firstMatch(line);
      if (nsMatch != null) {
        final usable = usablePhysicalDnsServer(nsMatch.group(1));
        if (usable != null && !currentServers.contains(usable)) {
          currentServers.add(usable);
        }
        continue;
      }
      final ifMatch = _scutilIfIndex.firstMatch(line);
      if (ifMatch != null) {
        currentIface = ifMatch.group(1)?.trim();
        continue;
      }
      final domMatch = _scutilDomain.firstMatch(line);
      if (domMatch != null) {
        currentDomain = domMatch.group(1)?.trim();
        continue;
      }
      final optMatch = _scutilOptions.firstMatch(line);
      if (optMatch != null &&
          optMatch.group(1)!.toLowerCase().contains('mdns')) {
        currentMdns = true;
      }
    }
    flush();

    bool isVirtualIface(String? iface) {
      if (iface == null || iface.isEmpty) return false;
      return iface == tunInterfaceName ||
          iface.startsWith('lo') ||
          iface.startsWith('utun');
    }

    bool isGeneralPhysicalBlock(
      ({List<String> servers, String? iface, String? domain, bool mdns}) b,
    ) {
      if (b.mdns || b.servers.isEmpty || isVirtualIface(b.iface)) return false;
      final d = b.domain;
      return d == null || d.isEmpty || d == '.';
    }

    final targetIface = primaryInterface?.trim();
    if (targetIface != null && targetIface.isNotEmpty) {
      final matched = <String>[];
      for (final b in blocks) {
        if (!isGeneralPhysicalBlock(b) || b.iface != targetIface) continue;
        for (final ip in b.servers) {
          if (!matched.contains(ip)) matched.add(ip);
        }
      }
      if (matched.isNotEmpty) return matched;
    }

    final fallback = <String>[];
    for (final b in blocks) {
      if (!isGeneralPhysicalBlock(b)) continue;
      for (final ip in b.servers) {
        if (!fallback.contains(ip)) fallback.add(ip);
      }
    }
    return fallback;
  }

  @visibleForTesting
  static String injectXrayPhysicalDns(
    String xrayConfig,
    List<String> physicalDns,
  ) {
    final usable = <String>[];
    for (final raw in physicalDns) {
      final ip = usablePhysicalDnsServer(raw);
      if (ip != null && !usable.contains(ip)) usable.add(ip);
    }
    if (usable.isEmpty) return xrayConfig;

    final Object? decoded;
    try {
      decoded = jsonDecode(xrayConfig);
    } on FormatException {
      return xrayConfig;
    }
    if (decoded is! Map<String, dynamic>) return xrayConfig;
    final dns = decoded['dns'];
    if (dns is! Map) return xrayConfig;
    final servers = dns['servers'];
    if (servers is! List) return xrayConfig;
    final ipv6Allowed =
        dns['queryStrategy']?.toString().trim().toLowerCase() != 'useipv4';
    final effectiveUsable = ipv6Allowed
        ? usable
        : usable.where((ip) => !ip.startsWith('[')).toList();

    var changed = false;
    var needsBootstrapRule = false;
    final rewritten = <Object?>[];
    for (final entry in servers) {
      if (entry is String && entry.trim().toLowerCase() == 'localhost') {
        final target = effectiveUsable.isNotEmpty ? effectiveUsable : usable;
        for (final ip in target) {
          rewritten.add({
            'address': ip,
            'tag': XrayCoreSettings.bootstrapDnsTag,
          });
        }
        // оставляем localhost запасным: патч xray-macos-system-dns обновляет его при смене сети и после сна
        rewritten.add(entry);
        changed = true;
        needsBootstrapRule = true;
      } else if (entry is Map &&
          (entry['address'] as String?)?.trim().toLowerCase() == 'localhost') {
        final original = Map<String, Object?>.from(
          entry.cast<String, Object?>(),
        );
        final rawTag = (original['tag'] as String?)?.trim();
        final tag = (rawTag != null && rawTag.isNotEmpty)
            ? rawTag
            : XrayCoreSettings.bootstrapDnsTag;
        final isBootstrap = tag == XrayCoreSettings.bootstrapDnsTag;
        if (isBootstrap) {
          needsBootstrapRule = true;
        }
        final target = (effectiveUsable.isNotEmpty || !isBootstrap)
            ? effectiveUsable
            : usable;
        if (target.isEmpty) {
          rewritten.add(entry);
          continue;
        }
        for (final ip in target) {
          // finalQuery держит только последний резолвер группы
          rewritten.add(
            <String, Object?>{...original, 'address': ip, 'tag': tag}
              ..remove('finalQuery'),
          );
        }
        rewritten.add(original);
        changed = true;
      } else {
        rewritten.add(entry);
      }
    }
    if (!changed) return xrayConfig;

    final updatedDns = <String, Object?>{
      ...dns.cast<String, Object?>(),
      'servers': rewritten,
    };
    decoded['dns'] = updatedDns;

    if (needsBootstrapRule) {
      _ensureXrayBootstrapDirectRule(decoded);
    }
    return jsonEncode(decoded);
  }

  static void _ensureXrayBootstrapDirectRule(Map<String, dynamic> root) {
    final routing = root['routing'] is Map
        ? Map<String, Object?>.from((root['routing'] as Map).cast())
        : <String, Object?>{};
    final rawRules = routing['rules'];
    final rules = rawRules is List
        ? List<Object?>.from(rawRules)
        : <Object?>[];

    final alreadyHas = rules.any((r) {
      if (r is! Map) return false;
      final inbound = r['inboundTag'];
      return inbound is List &&
          inbound.contains(XrayCoreSettings.bootstrapDnsTag);
    });
    if (alreadyHas) return;

    var directTag = 'direct';
    final outbounds = root['outbounds'];
    if (outbounds is List) {
      final hasExactDirect = outbounds.any(
        (o) => o is Map && o['tag'] == 'direct',
      );
      if (!hasExactDirect) {
        for (final o in outbounds) {
          if (o is Map &&
              o['protocol'] == 'freedom' &&
              (o['tag'] as String?)?.trim().isNotEmpty == true) {
            directTag = (o['tag'] as String).trim();
            break;
          }
        }
      }
    }

    rules.insert(0, <String, Object?>{
      'type': 'field',
      'ruleTag': 'dns-bootstrap',
      'inboundTag': <String>[XrayCoreSettings.bootstrapDnsTag],
      'outboundTag': directTag,
    });
    routing['rules'] = rules;
    root['routing'] = routing;
  }

  @visibleForTesting
  static String injectMihomoPhysicalDns(
    String mihomoConfig,
    List<String> physicalDns,
  ) {
    final trimmed = mihomoConfig.trimLeft();
    if (!trimmed.startsWith('{')) return mihomoConfig;
    final usable = <String>[];
    for (final raw in physicalDns) {
      final ip = usablePhysicalDnsServer(raw);
      if (ip != null && !usable.contains(ip)) usable.add(ip);
    }
    if (usable.isEmpty) return mihomoConfig;

    final Object? decoded;
    try {
      decoded = jsonDecode(mihomoConfig);
    } on FormatException {
      return mihomoConfig;
    }
    if (decoded is! Map<String, dynamic>) return mihomoConfig;
    final rawDns = decoded['dns'];
    if (rawDns is! Map) return mihomoConfig;
    final dns = Map<String, Object?>.from(rawDns.cast());
    final ipv6Allowed =
        decoded['keqdroid-tun-close-ipv6'] != true &&
        decoded['ipv6'] != false &&
        dns['ipv6'] != false;
    final usableV4 = usable.where((ip) => !ip.startsWith('[')).toList();
    final generalServers = ipv6Allowed ? usable : usableV4;
    // для адреса самого сервера оставляем IPv6 в сетях IPv6-only и NAT64
    final bootstrapServers = (ipv6Allowed || usableV4.isNotEmpty)
        ? generalServers
        : usable;
    var changed = false;

    bool isSystemToken(String s) {
      final v = s.trim().toLowerCase();
      return v == 'system' || v == 'system://' || v == 'dhcp://system';
    }

    List<String>? rewriteList(
      Object? rawList, {
      required bool directSuffix,
      required List<String> servers,
    }) {
      if (rawList is! List) return null;
      final out = <String>[];
      var listChanged = false;
      for (final item in rawList) {
        if (item is! String || item.isEmpty) continue;
        if (isSystemToken(item)) {
          for (final ip in servers) {
            final formatted = directSuffix ? '$ip#DIRECT' : ip;
            if (!out.contains(formatted)) out.add(formatted);
          }
          listChanged = true;
        } else if (!out.contains(item)) {
          out.add(item);
        }
      }
      if (!listChanged) return null;
      if (out.isEmpty) out.add('rcode://server_failure');
      changed = true;
      return out;
    }

    for (final (key, directSuffix, isBootstrap) in const [
      ('nameserver', true, false),
      ('fallback', true, false),
      ('default-nameserver', false, true),
      ('proxy-server-nameserver', false, true),
      ('direct-nameserver', false, false),
    ]) {
      final next = rewriteList(
        dns[key],
        directSuffix: directSuffix,
        servers: isBootstrap ? bootstrapServers : generalServers,
      );
      if (next != null) dns[key] = next;
    }

    for (final (policyKey, directSuffix, isBootstrap) in const [
      ('nameserver-policy', true, false),
      ('proxy-server-nameserver-policy', false, true),
    ]) {
      final rawPolicy = dns[policyKey];
      if (rawPolicy is! Map) continue;
      final policy = Map<String, Object?>.from(rawPolicy.cast());
      final servers = isBootstrap ? bootstrapServers : generalServers;
      var policyChanged = false;
      for (final entry in rawPolicy.entries) {
        final k = '${entry.key}';
        final val = entry.value;
        if (val is List) {
          final next = rewriteList(
            val,
            directSuffix: directSuffix,
            servers: servers,
          );
          if (next != null) {
            policy[k] = next;
            policyChanged = true;
          }
        } else if (val is String && isSystemToken(val)) {
          policy[k] = servers.isEmpty
              ? <String>['rcode://server_failure']
              : [for (final ip in servers) directSuffix ? '$ip#DIRECT' : ip];
          changed = true;
          policyChanged = true;
        }
      }
      if (policyChanged) dns[policyKey] = policy;
    }

    if (!changed) return mihomoConfig;
    decoded['dns'] = dns;
    return jsonEncode(decoded);
  }

  @visibleForTesting
  static ({bool needsGeoip, bool needsGeosite}) configGeoRequirements(
    String config, {
    required VpnBackend backend,
  }) {
    final trimmed = config.trimLeft();
    if (!trimmed.startsWith('{')) {
      final lower = config.toLowerCase();
      return (
        needsGeoip: lower.contains('geoip:') || lower.contains('geoip,'),
        needsGeosite: lower.contains('geosite:') || lower.contains('geosite,'),
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(config);
    } on FormatException {
      return (needsGeoip: false, needsGeosite: false);
    }
    if (decoded is! Map) return (needsGeoip: false, needsGeosite: false);
    if (backend == VpnBackend.xray && CoreGeodataToken.xrayMapHasGeodata(decoded)) {
      return (needsGeoip: false, needsGeosite: false);
    }
    if (backend == VpnBackend.mihomo &&
        CoreGeodataToken.mihomoMapHasGeodata(decoded)) {
      return (needsGeoip: false, needsGeosite: false);
    }

    var needsGeoip = false;
    var needsGeosite = false;

    void scanToken(String raw) {
      final lower = raw.trim().toLowerCase();
      if (lower.startsWith('!')) {
        scanToken(lower.substring(1));
        return;
      }
      if (lower.startsWith('geoip:') || lower.startsWith('ext:geoip.dat:')) {
        needsGeoip = true;
      } else if (lower.startsWith('geosite:') ||
          lower.startsWith('ext:geosite.dat:')) {
        needsGeosite = true;
      }
    }

    void walkXraySection(Object? node) {
      if (node is String) {
        scanToken(node);
      } else if (node is List) {
        for (final item in node) {
          walkXraySection(item);
        }
      } else if (node is Map) {
        for (final entry in node.entries) {
          walkXraySection(entry.key);
          walkXraySection(entry.value);
        }
      }
    }

    if (backend == VpnBackend.xray) {
      walkXraySection(decoded['routing']);
      walkXraySection(decoded['dns']);
      return (needsGeoip: needsGeoip, needsGeosite: needsGeosite);
    }

    final rules = decoded['rules'];
    if (rules is List) {
      for (final item in rules) {
        if (item is! String) continue;
        final upper = item.trim().toUpperCase();
        if (upper.startsWith('GEOIP,') || upper.contains('(GEOIP,')) {
          needsGeoip = true;
        }
        if (upper.startsWith('GEOSITE,') || upper.contains('(GEOSITE,')) {
          needsGeosite = true;
        }
      }
    }
    final dns = decoded['dns'];
    if (dns is Map) {
      for (final key in const [
        'nameserver-policy',
        'proxy-server-nameserver-policy',
      ]) {
        final policy = dns[key];
        if (policy is Map) {
          for (final k in policy.keys) {
            if ('$k'.trim().toLowerCase().startsWith('geosite:')) {
              needsGeosite = true;
            }
          }
        }
      }
      final filter = dns['fallback-filter'];
      if (filter is Map && filter['geoip'] == true) {
        needsGeoip = true;
      }
    }
    return (needsGeoip: needsGeoip, needsGeosite: needsGeosite);
  }

  @visibleForTesting
  static void assertGeoAssetsPresent({
    required String config,
    required VpnBackend backend,
    required String? geoDir,
    String? fallbackGeoDir,
    bool Function(String path)? fileExists,
  }) {
    final req = configGeoRequirements(config, backend: backend);
    if (!req.needsGeoip && !req.needsGeosite) return;

    final exists = fileExists ?? (path) => File(path).existsSync();
    bool hasAsset(String fileName) {
      if (geoDir != null && exists(p.join(geoDir, fileName))) return true;
      if (fallbackGeoDir != null && exists(p.join(fallbackGeoDir, fileName))) {
        return true;
      }
      return false;
    }

    final missing = <String>[
      if (req.needsGeoip && !hasAsset('geoip.dat')) 'geoip.dat',
      if (req.needsGeosite && !hasAsset('geosite.dat')) 'geosite.dat',
    ];
    if (missing.isEmpty) return;

    throw VpnStartException(
      'Missing ${missing.join(' and ')} required by active GeoIP/GeoSite '
      'routing rules. Build macOS geo assets with '
      '`bash tool/build_macos_cores.sh`, reinstall the packaged app, or turn '
      'off GeoIP/GeoSite presets in Routing.',
    );
  }

  @visibleForTesting
  static ({bool bypassLan, List<String> proxiedEntries})
  extractSystemProxyBypassConfig(TunnelSessionRequest request) {
    if (request.vpnBackend == VpnBackend.mihomo &&
        request.mihomoConfig != null &&
        request.mihomoConfig!.trimLeft().startsWith('{')) {
      return _extractMihomoBypassConfig(request.mihomoConfig!);
    }
    return _extractXrayBypassConfig(request.xrayConfig);
  }

  static const _lanIndicatorTokens = {
    'geoip:private',
    '10.0.0.0/8',
    '172.16.0.0/12',
    '192.168.0.0/16',
  };

  static ({bool bypassLan, List<String> proxiedEntries})
  _extractXrayBypassConfig(String xrayConfig) {
    final Object? decoded;
    try {
      decoded = jsonDecode(xrayConfig);
    } on FormatException {
      return (bypassLan: true, proxiedEntries: const []);
    }
    if (decoded is! Map) return (bypassLan: true, proxiedEntries: const []);

    final directTags = <String>{'direct'};
    final blockTags = <String>{'block'};
    final outbounds = decoded['outbounds'];
    if (outbounds is List) {
      for (final item in outbounds) {
        if (item is! Map) continue;
        final tag = (item['tag'] as String?)?.trim();
        final proto = (item['protocol'] as String?)?.trim().toLowerCase();
        if (tag == null || tag.isEmpty) continue;
        if (proto == 'freedom') {
          directTags.add(tag);
        } else if (proto == 'blackhole') {
          blockTags.add(tag);
        }
      }
    }

    final routing = decoded['routing'];
    final rules = routing is Map ? routing['rules'] : null;
    if (rules is! List || rules.isEmpty) {
      return (bypassLan: true, proxiedEntries: const []);
    }

    var hasLanDirect = false;
    var hasFinalProxy = false;
    final proxied = <String>[];

    for (final rawRule in rules) {
      if (rawRule is! Map) continue;
      final outTag = (rawRule['outboundTag'] as String?)?.trim() ?? '';
      final balancerTag = (rawRule['balancerTag'] as String?)?.trim() ?? '';
      final isDirect = directTags.contains(outTag);
      final isBlock = blockTags.contains(outTag);
      final isProxy =
          !isDirect && !isBlock && (outTag.isNotEmpty || balancerTag.isNotEmpty);

      final ips = [
        if (rawRule['ip'] is List)
          for (final ip in rawRule['ip'] as List)
            if (ip is String && ip.trim().isNotEmpty) ip.trim(),
      ];
      final domains = [
        if (rawRule['domain'] is List)
          for (final dom in rawRule['domain'] as List)
            if (dom is String && dom.trim().isNotEmpty) dom.trim(),
      ];

      final isCatchAll =
          (ips.isEmpty && domains.isEmpty) ||
          ips.any((ip) => ip == '0.0.0.0/0' || ip == '::/0');

      if (isDirect) {
        if (isCatchAll ||
            ips.any((ip) => _lanIndicatorTokens.contains(ip.toLowerCase()))) {
          hasLanDirect = true;
        }
      } else if (isProxy) {
        if (isCatchAll && domains.isEmpty) {
          hasFinalProxy = true;
        }
        for (final ip in ips) {
          if (ip != '0.0.0.0/0' && ip != '::/0' && !proxied.contains(ip)) {
            proxied.add(ip);
          }
        }
        for (final dom in domains) {
          if (!proxied.contains(dom)) proxied.add(dom);
        }
      }
    }

    final bypassLan = hasLanDirect || !hasFinalProxy;
    return (bypassLan: bypassLan, proxiedEntries: proxied);
  }

  static ({bool bypassLan, List<String> proxiedEntries})
  _extractMihomoBypassConfig(String mihomoConfig) {
    final Object? decoded;
    try {
      decoded = jsonDecode(mihomoConfig);
    } on FormatException {
      return (bypassLan: true, proxiedEntries: const []);
    }
    if (decoded is! Map) return (bypassLan: true, proxiedEntries: const []);
    final rules = decoded['rules'];
    if (rules is! List || rules.isEmpty) {
      return (bypassLan: true, proxiedEntries: const []);
    }

    var hasLanDirect = false;
    var hasFinalProxy = false;
    final proxied = <String>{};
    final subRules = decoded['sub-rules'] is Map
        ? (decoded['sub-rules'] as Map).cast<String, Object?>()
        : const <String, Object?>{};
    final ruleProviders = decoded['rule-providers'] is Map
        ? (decoded['rule-providers'] as Map).cast<String, Object?>()
        : const <String, Object?>{};
    final visitedSubRules = <String>{};
    final visitedProviders = <String>{};

    void addProxied(String token) {
      if (token.isNotEmpty) proxied.add(token);
    }

    void addProxiedRuleAtom(String type, String payload) {
      switch (type) {
        case 'IP-CIDR':
          if (payload != '0.0.0.0/0') addProxied(payload);
        case 'IP-CIDR6':
          if (payload != '::/0') addProxied(payload);
        case 'DOMAIN':
          addProxied('full:$payload');
        case 'DOMAIN-SUFFIX':
          addProxied('domain:$payload');
        case 'DOMAIN-KEYWORD':
          addProxied('keyword:$payload');
        case 'DOMAIN-REGEX':
          if (payload.toLowerCase().contains('local')) {
            addProxied('domain:local');
          }
        case 'GEOSITE':
          addProxied('geosite:$payload');
        case 'RULE-SET':
          if (!visitedProviders.add(payload)) return;
          final provider = ruleProviders[payload];
          if (provider is Map && provider['payload'] is List) {
            for (final entry in provider['payload'] as List) {
              if (entry is! String) continue;
              final clean = entry.trim().replaceFirst(RegExp(r'^\+\.'), '');
              if (clean.isEmpty) continue;
              if (provider['behavior'] == 'ipcidr') {
                addProxied(clean);
              } else if (provider['behavior'] == 'classical') {
                final parts = clean.split(',');
                if (parts.length >= 2 &&
                    parts.first.trim().toUpperCase() != 'RULE-SET') {
                  addProxiedRuleAtom(
                    parts.first.trim().toUpperCase(),
                    parts[1].trim(),
                  );
                }
              } else {
                addProxied('domain:$clean');
              }
            }
          }
      }
    }

    void scanCompoundAtoms(String expr) {
      // вытаскиваем листья (TYPE,PAYLOAD[,options]) из AND/OR
      final atomRe = RegExp(r'\(([A-Z0-9-]+),([^()]+)\)');
      for (final m in atomRe.allMatches(expr)) {
        final atomType = m.group(1)!.trim().toUpperCase();
        final atomPayload = m.group(2)!.split(',').first.trim();
        if (atomPayload.isNotEmpty) {
          addProxiedRuleAtom(atomType, atomPayload);
        }
      }
    }

    // вложенный sub-rule может задавать исключения, но его MATCH и DIRECT условны
    final pending = <List<Object?>>[rules];
    while (pending.isNotEmpty) {
      final list = pending.removeLast();
      final topLevel = identical(list, rules);
      for (final item in list) {
        if (item is! String) continue;
        final trimmed = item.trim();
        if (trimmed.isEmpty) continue;
        final firstComma = trimmed.indexOf(',');
        if (firstComma <= 0) continue;
        final type = trimmed.substring(0, firstComma).trim().toUpperCase();
        final rest = trimmed.substring(firstComma + 1);

        if (type == 'MATCH') {
          if (!topLevel) continue;
          final target = rest.split(',').first.trim().toUpperCase();
          if (target == 'DIRECT') {
            hasLanDirect = true;
          } else if (target != 'REJECT' && target != 'REJECT-DROP') {
            hasFinalProxy = true;
          }
          continue;
        }

        if (type == 'SUB-RULE') {
          final lastComma = rest.lastIndexOf(',');
          if (lastComma > 0) {
            final subName = rest.substring(lastComma + 1).trim();
            if (subName.isNotEmpty && visitedSubRules.add(subName)) {
              final nested = subRules[subName];
              if (nested is List) pending.add(nested);
            }
          }
          continue;
        }

        if (type == 'AND' || type == 'OR' || type == 'NOT') {
          final lastComma = rest.lastIndexOf(',');
          if (lastComma <= 0) continue;
          final expr = rest.substring(0, lastComma).trim();
          final target = rest.substring(lastComma + 1).trim().toUpperCase();
          if (target != 'DIRECT' &&
              target != 'REJECT' &&
              target != 'REJECT-DROP' &&
              target != 'PASS') {
            scanCompoundAtoms(expr);
          }
          continue;
        }

        final parts = trimmed.split(',');
        if (parts.length < 3) continue;
        final payload = parts[1].trim();
        final target = parts[2].trim().toUpperCase();
        final isDirect = target == 'DIRECT';
        final isReject =
            target == 'REJECT' || target == 'REJECT-DROP' || target == 'PASS';

        if (isDirect) {
          if (!topLevel) continue;
          if ((type == 'GEOIP' && payload.toLowerCase() == 'private') ||
              ((type == 'IP-CIDR' || type == 'IP-CIDR6') &&
                  _lanIndicatorTokens.contains(payload.toLowerCase()))) {
            hasLanDirect = true;
          }
        } else if (!isReject) {
          addProxiedRuleAtom(type, payload);
        }
      }
    }

    final bypassLan = hasLanDirect || !hasFinalProxy;
    return (bypassLan: bypassLan, proxiedEntries: proxied.toList());
  }

  Future<void> _pipeProcessOutput(Process process) => coreOutputDone([
    for (final lines in listenCoreOutput(process, _xrayLog))
      lines.asFuture<void>().catchError((Object _) {}),
  ]);

  Future<void> _coreOutputDrained() async {
    await _coreOutputDone?.timeout(
      const Duration(seconds: 2),
      onTimeout: () {},
    );
  }

  Future<bool> _waitForXrayTun(Process process) async {
    var waited = 0;
    while (waited < _tunStartBudgetMs) {
      final code = await exitCodeOrNull(process);
      if (code != null) {
        await _coreOutputDrained();
        throw VpnStartException(
          'xray exited with code $code before the tunnel came up.\n'
          '${_tunStartError(_xrayLog)}',
        );
      }
      if (xrayStarted) return true;
      await Future<void>.delayed(const Duration(milliseconds: 250));
      waited += 250;
    }
    return false;
  }

  Future<bool> _waitForMihomoTun({
    required Process process,
    required StringBuffer log,
  }) async {
    final api = MihomoApiSession();
    final clock = Stopwatch()..start();
    while (clock.elapsedMilliseconds < _tunStartBudgetMs) {
      final code = await exitCodeOrNull(process);
      if (code != null) {
        await _coreOutputDrained();
        throw VpnStartException(
          'mihomo exited with code $code before the tunnel came up.\n'
          '${_tunStartError(log, core: 'mihomo')}',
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
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    return false;
  }

  String _tunStartError(StringBuffer log, {String core = 'xray'}) =>
      tunStartFailureMessage(
        fallback: 'The $core TUN tunnel did not start.',
        coreOutput: log.toString(),
        windows: false,
        macos: true,
        tail: coreLogTail(log),
      );

  Future<bool> _tunInterfaceExists() async {
    try {
      final r = await Process.run('/sbin/ifconfig', [tunInterfaceName]);
      return r.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  Future<void> _awaitTunInterfaceGone() async {
    const budgetMs = 4000;
    var waited = 0;
    while (waited < budgetMs && await _tunInterfaceExists()) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
      waited += 150;
    }
  }

  Future<void> _verifyChainReachable(TunnelSessionRequest request) async {
    await Future<void>.delayed(const Duration(seconds: 3));
    if (_activeMode == null) return;
    final result = await probeLocalHttpProxy(request.httpPort);
    if (probeWentThrough(result)) return;
    final outcome = result.status != null
        ? 'status=${result.status}'
        : 'failed (${result.error})';
    if (_activeMode == null) return;
    AppLogger.instance.warn(
      'The tunnel is up, but a test request through the core did not go '
      'through ($outcome). Nothing will load until this is fixed — the usual '
      'reasons are an unreachable or expired server, wrong server settings, or '
      'a routing rule that blocks the test address.',
    );
  }

  Future<void> _applySystemProxy(TunnelSessionRequest request) async {
    _systemProxyApplied = true;
    final bypassCfg = extractSystemProxyBypassConfig(request);
    final ok = await (await MacosSystemProxy.system()).enable(
      httpPort: request.httpPort,
      socksPort: request.socksPort,
      bypassLan: bypassCfg.bypassLan,
      proxiedEntries: bypassCfg.proxiedEntries,
    );
    if (!ok) {
      AppLogger.instance.warn(
        'Could not set the macOS system proxy via networksetup. '
        'The local proxy is up on 127.0.0.1: '
        'SOCKS ${request.socksPort} / HTTP ${request.httpPort}.',
      );
    }
  }

  static Future<void> _restoreSystemProxy() async {
    try {
      await (await MacosSystemProxy.system()).disable();
    } catch (e) {
      AppLogger.instance.warn('Could not restore the system proxy', error: e);
    }
  }

  static Future<void> cleanupStaleState() => _restoreSystemProxy();

  @override
  Iterable<Process?> get sessionCores => [_mihomoProcess, _xrayProcess];

  @override
  String? coreExitHint(String coreOutput) =>
      tunFailureHint(coreOutput, windows: false, macos: true)?.message;

  @override
  String coreExitDetails() {
    final details = _sessionLogTail();
    final hint = coreExitHint(exportSessionLogs());
    return '${hint == null ? '' : '\n$hint'}'
        '${details.isEmpty ? '' : '\n$details'}';
  }

  @override
  Future<bool> reloadMihomoConfig(TunnelSessionRequest request) {
    if (_reloadPending != null || stoppingSession) return Future.value(false);
    return _reloadPending = _reload(
      request,
    ).whenComplete(() => _reloadPending = null);
  }

  Future<bool> _reload(TunnelSessionRequest request) async {
    final config = request.mihomoConfig;
    final dir = _sessionDir;
    if (_mihomoProcess == null ||
        stoppingSession ||
        dir == null ||
        MihomoApiSession().port == null ||
        config == null ||
        config.isEmpty ||
        request.mode != _activeMode) {
      return false;
    }
    final isTun = _activeMode == ConnectionMode.tun;
    try {
      assertGeoAssetsPresent(
        config: config,
        backend: VpnBackend.mihomo,
        geoDir: await MacosCorePaths.geoAssetDir(),
        fallbackGeoDir: (_viaService && isTun)
            ? null
            : await MacosCorePaths.mihomoHomeDir(),
      );
    } on VpnStartException {
      return false;
    }
    await _dnsWatch?.close();
    _dnsWatch = null;
    final effectiveConfig = _viaService && isTun
        ? _geodataHelper.attachToReloadConfig(config)
        : config;
    final physicalDns = isTun ? await _detectPhysicalDns() : const <String>[];
    final rawConfig = isTun
        ? injectMihomoPhysicalDns(effectiveConfig, physicalDns)
        : effectiveConfig;
    if (!await _applyMihomoConfig(rawConfig, dir, closeConnections: true)) {
      return false;
    }
    if (isTun) {
      _watchPhysicalDns(effectiveConfig, physicalDns, rawConfig);
    } else if (_systemProxyApplied && request.systemProxy) {
      final cfg = extractSystemProxyBypassConfig(request);
      await (await MacosSystemProxy.system()).refreshBypass(
        bypassLan: cfg.bypassLan,
        proxiedEntries: cfg.proxiedEntries,
      );
    }
    return true;
  }

  void _watchPhysicalDns(
    String template,
    List<String> initial,
    String applied,
  ) {
    final dir = _sessionDir;
    if (dir == null || stoppingSession || _mihomoProcess == null) return;
    if (template == applied &&
        (initial.isNotEmpty || !template.toLowerCase().contains('system'))) {
      return;
    }
    var current = applied;
    _dnsWatch = MacosMihomoDnsWatch(
      initial: initial,
      detect: _detectPhysicalDns,
      apply: (next) async {
        final updated = injectMihomoPhysicalDns(template, next);
        if (updated == template || updated == current) return true;
        if (!await _applyMihomoConfig(updated, dir, closeConnections: false)) {
          return false;
        }
        current = updated;
        return true;
      },
    );
  }

  Future<bool> _applyMihomoConfig(
    String rawConfig,
    Directory dir, {
    required bool closeConnections,
  }) async {
    bool active() =>
        !stoppingSession &&
        identical(dir, _sessionDir) &&
        _mihomoProcess != null;
    final api = MihomoApiSession();
    final port = api.port;
    if (!active() || port == null) return false;
    final isTun = _activeMode == ConnectionMode.tun;
    final mihomoLog = await prepareMihomoDesktopSessionAsync(
      rawConfig,
      assertSafeForElevated: _viaService && isTun,
    );
    if (!active() ||
        !await putMihomoConfig(
          port: port,
          secret: api.secret,
          config: mihomoLog.config,
          closeConnections: closeConnections,
        ) ||
        !active()) {
      return false;
    }
    xrayLogThreshold = mihomoLog.threshold;
    mihomoLogFilter = true;
    await File(p.join(dir.path, 'mihomo.yaml')).writeAsString(mihomoLog.config);
    return true;
  }

  @override
  Future<void> stopSessionInner({bool emitStates = true}) async {
    final wasTun = _activeMode == ConnectionMode.tun;
    stopStatsLoop();
    try {
      await _reloadPending;
    } catch (e) {
      AppLogger.instance.debug('Mihomo reload interrupted by stop', error: e);
    }
    await _dnsWatch?.close();
    _dnsWatch = null;
    _lastPhysicalDns = const [];
    final logs = exportSessionLogs(maxLines: 2000);
    if (logs.trim().isNotEmpty && logs.trim() != '(no process output)') {
      lastSessionLogs = logs;
      unawaited(_dumpLogsToFile(logs));
    }
    if (emitStates) emit(const VpnState(status: VpnStatus.disconnecting));

    if (_systemProxyApplied) {
      await _restoreSystemProxy();
      _systemProxyApplied = false;
    }

    await stopCoreProcess(_xrayProcess, graceful: true);
    await stopCoreProcess(_mihomoProcess, graceful: false);
    await _geodataHelper.stop();
    _xrayProcess = null;
    _mihomoProcess = null;
    _xrayMetricsPort = null;
    _coreOutputDone = null;

    if (wasTun) await _awaitTunInterfaceGone();

    final dir = _sessionDir;
    _sessionDir = null;
    await deleteSessionDir(dir);

    _activeMode = null;
    if (identical(activeInstance, this)) activeInstance = null;
    if (emitStates) emit(VpnState.disconnected);
  }

  @override
  Future<bool> requestTunnelPermission() async => macosRunningAsRoot();

  @override
  Future<VpnState> getCurrentState() async {
    if (_xrayProcess != null || _mihomoProcess != null) {
      return buildConnectedState(_activeMode);
    }
    return VpnState.disconnected;
  }

  @visibleForTesting
  static ({
    Set<String> runningBundlesLower,
    Set<String> runningNamesLower,
    List<({String name, String path})> standaloneProcesses,
  })
  parseRunningPsComm(String psOutput) {
    final bundles = <String>{};
    final names = <String>{};
    final standalone = <({String name, String path})>[];
    for (final raw in psOutput.split('\n')) {
      final comm = raw.trim();
      if (comm.isEmpty) continue;
      final bundleRoot = MacosAppBundle.bundleRootPath(comm);
      if (bundleRoot != null) {
        bundles.add(bundleRoot.toLowerCase());
      }
      final base = p.posix.basename(comm.replaceAll(r'\', '/'));
      if (base.isEmpty) continue;
      names.add(base.toLowerCase());
      if (bundleRoot == null) {
        standalone.add((name: base, path: comm));
      }
    }
    return (
      runningBundlesLower: bundles,
      runningNamesLower: names,
      standaloneProcesses: standalone,
    );
  }

  @visibleForTesting
  static Map<String, dynamic> buildInstalledAppEntry({
    required String appBundlePath,
    required bool isSystem,
    bool isRunning = false,
  }) {
    final bundlePath =
        MacosAppBundle.bundleRootPath(appBundlePath) ??
        p.posix.normalize(appBundlePath);
    final displayName = p.posix.basenameWithoutExtension(bundlePath);
    return <String, dynamic>{
      'packageName': bundlePath,
      'appName': displayName,
      'isRunning': isRunning,
      'isSystem': isSystem,
      'installPath': bundlePath,
    };
  }

  @visibleForTesting
  static Future<List<Map<String, dynamic>>> scanAppDirectories(
    List<({String path, bool isSystem})> roots, {
    int maxDepth = 1,
  }) async {
    final seen = <String>{};
    final apps = <Map<String, dynamic>>[];

    Future<void> scanDir(Directory dir, bool isSystem, int depth) async {
      if (depth > maxDepth || !await dir.exists()) return;
      try {
        await for (final entity in dir.list(followLinks: false)) {
          final entityPath = entity.path;
          if (entity is File || p.basename(entityPath).startsWith('.')) {
            continue;
          }
          if (entityPath.toLowerCase().endsWith('.app')) {
            final entry = buildInstalledAppEntry(
              appBundlePath: entityPath,
              isSystem: isSystem,
            );
            final bundlePath = entry['packageName'] as String;
            final displayName = entry['appName'] as String;
            if (displayName.isEmpty || !seen.add(bundlePath.toLowerCase())) {
              continue;
            }
            apps.add(entry);
            continue;
          }
          if (depth < maxDepth && entity is Directory) {
            await scanDir(entity, isSystem, depth + 1);
          }
        }
      } catch (e) {
        AppLogger.instance.debug('Could not scan ${dir.path}', error: e);
      }
    }

    for (final root in roots) {
      await scanDir(Directory(root.path), root.isSystem, 0);
    }
    return apps;
  }

  @override
  Future<List<Map<String, dynamic>>> getInstalledApps({
    bool includeSystem = false,
  }) async {
    final home = Platform.environment['HOME'];
    final appRoots = <({String path, bool isSystem})>[
      (path: '/Applications', isSystem: false),
      if (home != null && home.isNotEmpty)
        (path: p.join(home, 'Applications'), isSystem: false),
      if (includeSystem) (path: '/System/Applications', isSystem: true),
    ];

    final apps = await scanAppDirectories(appRoots);
    final seen = <String>{
      for (final app in apps) (app['packageName'] as String).toLowerCase(),
    };

    try {
      final r = await Process.run('/bin/ps', const ['-axo', 'comm=']);
      if (r.exitCode == 0) {
        final ps = parseRunningPsComm('${r.stdout}');
        for (final app in apps) {
          final bundlePath = app['packageName'] as String;
          final bundleLower = bundlePath.toLowerCase();
          final canonicalLower = (await MacosAppBundle.canonicalBundlePath(
            bundlePath,
          ))?.toLowerCase();
          final nameLower = (app['appName'] as String).toLowerCase();
          if (ps.runningBundlesLower.contains(bundleLower) ||
              (canonicalLower != null &&
                  ps.runningBundlesLower.contains(canonicalLower)) ||
              ps.runningNamesLower.contains(nameLower)) {
            app['isRunning'] = true;
          }
        }
        if (includeSystem) {
          for (final proc in ps.standaloneProcesses) {
            if (!seen.add(proc.name.toLowerCase())) continue;
            apps.add({
              'packageName': proc.name,
              'appName': proc.name,
              'isRunning': true,
              'isSystem': true,
              'installPath': proc.path,
            });
          }
        }
      }
    } catch (e) {
      AppLogger.instance.debug('ps failed when listing apps', error: e);
    }

    apps.sort(
      (a, b) => (a['appName'] as String).toLowerCase().compareTo(
        (b['appName'] as String).toLowerCase(),
      ),
    );
    return apps;
  }

  @override
  Future<String?> getAppIcon(String path) async {
    if (path.isEmpty) return null;
    final resolved = MacosAppBundle.bundleRootPath(path) ?? path;
    try {
      return await VpnNativeBridge.channel.invokeMethod<String>('getAppIcon', {
        'path': resolved,
      });
    } catch (_) {
      return null;
    }
  }

  @override
  void emit(VpnState state) {
    if (!_stateCtrl.isClosed) _stateCtrl.add(state);
  }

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
  Future<void> pollTrafficStats(
    ConnectionMode mode, {
    bool force = false,
  }) async {
    if (!statsPollingEnabled && !force) return;
    if (_xrayProcess == null && _mihomoProcess == null) return;
    try {
      final counters = await sessionTrafficCounters();
      if (counters == null) {
        emitConnectedTelemetry(mode);
        return;
      }
      final inOctets = counters.down;
      final outOctets = counters.up;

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
      AppLogger.instance.debug('macOS getTrafficStats failed: $e');
    }
  }
}

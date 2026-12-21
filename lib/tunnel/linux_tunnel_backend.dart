import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/app_logger.dart';
import '../core/exceptions.dart';
import '../services/xray_route_decisions.dart';
import '../utils/clean_core_environment.dart';
import '../utils/core_config_guard.dart';
import '../utils/mihomo_api_session.dart';
import 'mihomo_hot_reload.dart';
import 'geodata_ipc_helper.dart';
import 'connection_mode.dart';
import 'desktop_core_session.dart';
import 'desktop_traffic_stats.dart';
import 'linux_core_paths.dart';
import 'linux_elevation.dart';
import 'linux_system_proxy.dart';
import 'local_proxy_probe.dart';
import 'socks_credential_generator.dart';
import 'tun_failure_hints.dart';
import 'tunnel_backend.dart';
import 'tunnel_session_request.dart';
import 'tunnel_state.dart';
import 'vpn_backend.dart';
import 'xray_desktop_config.dart';

class LinuxTunnelBackend
    with DesktopTrafficStats, DesktopCoreSession
    implements TunnelBackend {
  static const tunInterfaceName = 'tun-keqdis';

  // pkexec не держит наш pipe, причину падения ядра видно только из файла.
  // root пишет только в свой каталог: в нашем каталоге сессии ссылка вместо файла увела бы запись куда угодно
  static String get _rootRunDir => '$_runRootDir/${linuxRealUid()}';

  String get _coreLogPath => p.join(_rootRunDir, 'core.log');

  // по mtime отличаем свежий лог от прошлой сессии: при падении самого pkexec файл не обнулён
  DateTime? _rootCoreLaunchedAt;

  static LinuxTunnelBackend? activeInstance;
  static String lastSessionLogs = '';

  final _stateCtrl = StreamController<VpnState>.broadcast();

  Process? _xrayProcess;
  Process? _rootXrayProcess;
  File? _rootSentinel;
  Directory? _sessionDir;
  ConnectionMode? _activeMode;

  @override
  ConnectionMode? get activeMode => _activeMode;
  final StringBuffer _xrayLog = StringBuffer();
  final StringBuffer _rootLog = StringBuffer();

  int? _xrayMetricsPort;

  Timer? _rootLogTimer;
  int _rootLogOffset = 0;
  String _rootLogPending = '';
  bool _rootLogReading = false;

  Process? _mihomoProcess;
  final GeodataIpcHelper _geodataHelper = GeodataIpcHelper();

  int? get clashApiPort =>
      _mihomoProcess != null ? MihomoApiSession().port : null;

  String get clashApiSecret => MihomoApiSession().secret;

  Map<String, int> get activeCorePids => {
    if (_xrayProcess != null) 'xray': _xrayProcess!.pid,
    if (_mihomoProcess != null)
      _mihomoRunsAsRoot ? 'mihomo (root, TUN)' : 'mihomo': _mihomoProcess!.pid,
    if (_rootXrayProcess != null) 'xray (root, TUN)': _rootXrayProcess!.pid,
  };

  // root-процессу обычный пользователь сигнал не пошлёт, останавливаем удалением сентинела
  bool _mihomoRunsAsRoot = false;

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
    final combined = StringBuffer()
      ..writeln('=== core ===')
      ..writeln(_xrayLog)
      ..writeln('=== root ===')
      ..writeln(_rootLog);
    return coreLogTail(combined, maxLines: maxLines);
  }

  @visibleForTesting
  void debugAdoptCore(
    Process process, {
    bool mihomo = false,
    bool root = false,
    int logThreshold = 0,
  }) {
    final String label;
    if (mihomo) {
      _mihomoProcess = process;
      label = 'mihomo';
    } else if (root) {
      _rootXrayProcess = process;
      label = 'xray TUN';
    } else {
      _xrayProcess = process;
      label = 'xray';
    }
    xrayLogThreshold = logThreshold;
    mihomoLogFilter = mihomo;
    listenCoreOutput(process, root ? _rootLog : _xrayLog);
    watchCoreExit(process, label);
  }

  @visibleForTesting
  bool get debugXrayStarted => xrayStarted;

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

  // не в общий /tmp: там адреса серверов и посещённые сайты
  Future<void> _dumpLogsToFile() async {
    try {
      final runtime = Platform.environment['XDG_RUNTIME_DIR'];
      final private = runtime != null && Directory(runtime).existsSync();
      final dir = private
          ? runtime
          : (await getApplicationSupportDirectory()).path;
      final path = p.join(dir, coresLogName);
      await File(path).writeAsString(exportSessionLogs(maxLines: 2000));
      if (!private) await Process.run('chmod', ['600', path]);
      AppLogger.instance.info('Core logs written to $path');
    } catch (e) {
      AppLogger.instance.debug('Core logs not written', error: e);
    }
  }

  static const coresLogName = 'keqdroid_cores.log';

  @override
  Future<({String username, String password})?>
  fetchActiveSocksCredentials() async => null;

  @override
  Future<({String username, String password})> fetchSocksCredentials() async {
    return SocksCredentialGenerator.generatePair();
  }

  @override
  Future<void> startSession(TunnelSessionRequest request) async {
    emit(VpnState(status: VpnStatus.connecting, activeMode: request.mode));
    _activeMode = request.mode;
    _xrayLog.clear();
    _rootLog.clear();
    connectionLines.clear();
    XrayRouteDecisions.reset();

    try {
      await cleanupForRestart();
      activeInstance = this;
      // cleanupForRestart обнуляет режим, без возврата опрос счётчиков после трея не перезапустится
      _activeMode = request.mode;
      _sessionDir = await LinuxCorePaths.sessionDir();

      final isTun = request.mode == ConnectionMode.tun;
      switch (request.vpnBackend) {
        case VpnBackend.mihomo:
          await _startMihomoSession(request);
        case VpnBackend.xray:
          await (isTun
              ? _startXrayTunSession(request)
              : _startXrayProxySession(request));
      }

      startStatsLoop(request.mode);
      emitConnectedTelemetry(request.mode);

      unawaited(_verifyChainReachable(request));

      watchCoreExit(_xrayProcess, 'xray');
      watchCoreExit(_mihomoProcess, 'mihomo');
      watchCoreExit(_rootXrayProcess, 'xray TUN');
    } catch (e, st) {
      AppLogger.instance.error(
        'Linux tunnel start failed',
        error: e,
        stackTrace: st,
      );
      await _dumpLogsToFile();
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

  Future<void> _startXrayProxySession(TunnelSessionRequest request) async {
    final bin = await LinuxCorePaths.xrayExecutable();
    if (bin == null) {
      throw VpnStartException('xray not found. ${LinuxCorePaths.binariesHint}');
    }

    final metricsPort = await freeLoopbackPort();
    final prepared = await prepareXrayDesktopSessionAsync(
      request.xrayConfig,
      metricsPort: metricsPort,
      processLog: request.processLog,
    );
    xrayLogThreshold = prepared.threshold;
    mihomoLogFilter = false;
    final configFile = File(p.join(_sessionDir!.path, 'xray.json'));
    await configFile.writeAsString(prepared.config);
    _xrayMetricsPort = metricsPort;

    await ensureLocalPortsFree(request);

    final geoDir = await LinuxCorePaths.geoAssetDir();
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
    listenCoreOutput(_xrayProcess!, _xrayLog);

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

  Future<void> _startXrayTunSession(TunnelSessionRequest request) async {
    await ensureLocalPortsFree(request);

    final metricsPort = await freeLoopbackPort();
    final prepared = await prepareXrayDesktopSessionAsync(
      request.xrayConfig,
      metricsPort: metricsPort,
      sanitizeForElevated: true,
      assertSafeForElevated: true,
    );
    xrayLogThreshold = prepared.threshold;
    mihomoLogFilter = false;
    _xrayMetricsPort = metricsPort;
    await _runXrayAsRoot(prepared.elevatedConfig, alreadyVerified: true);
  }

  Future<void> _startMihomoSession(TunnelSessionRequest request) async {
    final bin = await LinuxCorePaths.mihomoExecutable();
    if (bin == null) {
      throw VpnStartException(
        'mihomo not found. ${LinuxCorePaths.binariesHint}',
      );
    }
    final config = request.mihomoConfig;
    if (config == null || config.isEmpty) {
      throw const VpnStartException('mihomoConfig is required for mihomo');
    }

    final isTun = request.mode == ConnectionMode.tun;
    await ensureLocalPortsFree(request);

    var effectiveConfig = config;
    if (isTun) {
      effectiveConfig = await _geodataHelper.startAndAttach(
        xrayBin: await LinuxCorePaths.xrayExecutable(),
        mihomoConfig: config,
        tempDir: _sessionDir!.path,
      );
    } else {
      // чтобы xray уже лежал рядом с mihomo в кэше ядер для -keq-geo-stdio
      await LinuxCorePaths.xrayExecutable();
    }

    final mihomoLog = await prepareMihomoDesktopSessionAsync(
      effectiveConfig,
      assertSafeForElevated: isTun,
    );
    xrayLogThreshold = mihomoLog.threshold;
    mihomoLogFilter = true;

    // ядро ждёт .yaml, а JSON для YAML 1.2 подмножество
    final configFile = File(p.join(_sessionDir!.path, 'mihomo.yaml'));
    await configFile.writeAsString(mihomoLog.config);

    if (isTun) {
      _mihomoRunsAsRoot = true;
      // дом в каталоге сессии: иначе root наплодил бы в кэше файлов, которые обычный запуск не перепишет
      final home = await _stageGeoAssetsForRoot() ?? _sessionDir!.path;
      final rootBin = await _stageBinaryForRoot(bin, 'mihomo');

      _mihomoProcess = await _startElevatedCore(
        binPath: rootBin,
        configPath: configFile.path,
        geoOrHomeDir: home,
        kind: 'mihomo',
        label: 'mihomo',
        log: _rootLog,
        onStarted: (p) => _mihomoProcess = p,
      );
      _startRootLogTail();

      final ready = await _waitForTunCore(
        process: _mihomoProcess!,
        log: _rootLog,
      );
      final coreLog = await _readRootCoreLog();
      if (coreLog.trim().isNotEmpty) {
        _rootLog
          ..writeln('=== mihomo (core) ===')
          ..writeln(coreLog);
      }
      if (!ready) {
        final tail = coreLog.trim().isEmpty
            ? coreLogTail(_rootLog)
            : coreLogTail(StringBuffer(coreLog));
        throw VpnStartException(
          tunStartFailureMessage(
            fallback: 'The mihomo TUN tunnel did not start.',
            coreOutput: coreLog.trim().isEmpty ? _rootLog.toString() : coreLog,
            windows: false,
            tail: tail,
          ),
        );
      }
      return;
    }

    _mihomoRunsAsRoot = false;
    _mihomoProcess = await Process.start(
      bin,
      ['-d', await LinuxCorePaths.mihomoHomeDir(), '-f', configFile.path],
      workingDirectory: _sessionDir!.path,
      environment: buildCleanCoreEnvironment(tempOrHomeDir: _sessionDir!.path),
      includeParentEnvironment: false,
      mode: ProcessStartMode.normal,
    );
    listenCoreOutput(_mihomoProcess!, _xrayLog);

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

  // путь версионирован: тело обёртки служит контрактом по позициям аргументов, и со старым путём
  // у тех, кто уже поставил правило, mihomo запускался бы командой keqrnel

  static const _polkitHelperPath = '/usr/local/lib/keqdroid/core-tun-root';

  // на Fedora Silverblue/Kinoite/Bazzite /usr/local это симлинк в /var/usrlocal, и pkexec передаёт в polkit realpath
  static const _ostreePolkitHelperPath =
      '/var/usrlocal/lib/keqdroid/core-tun-root';

  // старый хелпер сносим, иначе он остался бы разрешён в polkit навсегда
  static const _legacyPolkitHelperPath =
      '/usr/local/lib/keqdroid/keqrnel-tun-root';

  static const _polkitRulePath = '/etc/polkit-1/rules.d/49-keqdroid-tun.rules';

  static const _polkitPolicyPath =
      '/usr/share/polkit-1/actions/com.keqdroid.tun.policy';

  // в /usr/local/lib у Fedora метка lib_t, с ней systemd оставляет ядро в init_t без доступа к /dev/net/tun (#36)
  static const _trustedCoresDir = '/usr/local/libexec/keqdroid/bin';

  static const _legacyTrustedCoresDir = '/usr/local/lib/keqdroid/cores';

  static const _runRootDir = '/run/keqdroid';

  // v6 падал под SELinux (#36), v7 не знал .policy, v8 не знал /var/usrlocal, v9 сверял один путь, v10 без check_conf
  static const _helperVersionMark = '[wrap v12';

  // pkexec даёт root PATH=/usr/sbin:/usr/bin:/sbin:/bin, а на NixOS утилиты лежат только в /run/current-system/sw/bin;
  // дописано в конец, поэтому на других дистрибутивах команды находятся ровно как раньше
  static const _rootPathLine =
      r'PATH="$PATH:/run/current-system/sw/bin"; export PATH';

  static const _untrustedCoreExit = 4;

  @visibleForTesting
  static const rootPathLineForTest = _rootPathLine;

  @visibleForTesting
  static String get removeScriptForTest => _removeScript;

  @visibleForTesting
  static String get tunWrapperBodyForTest => _tunWrapperBody;

  @visibleForTesting
  static String get polkitRuleForTest => _polkitRuleContent;

  @visibleForTesting
  static String get polkitPolicyForTest => _polkitPolicyContent;

  @visibleForTesting
  static const polkitHelperPathForTest = _polkitHelperPath;

  @visibleForTesting
  static const helperVersionMarkForTest = _helperVersionMark;

  // Беспарольный хелпер может позвать любая программа пользователя, поэтому названное в аргументах читается
  // его правами, а root пишет только в свой /run/keqdroid/<uid>. Журнал отдан владельцу 0600, в нём адреса серверов.
  // Без --pipe: dbus-broker под SELinux режет дескриптор O_APPEND в /run (#36), файл открывает сам systemd
  static const _tunWrapperBody =
      r'''PATH="$PATH:/run/current-system/sw/bin"; export PATH
umask 022
unset SAFE_PATHS SKIP_SAFE_PATH_CHECK
SB="$1"; CFG="$2"; GEO="$3"; SENT="$4"; APPPID="$5"; KIND="$6"
HELPER=/usr/local/lib/keqdroid/core-tun-root
CORES=/usr/local/libexec/keqdroid/bin
IS_HELPER=
[ "$0" != sh ] && IS_HELPER=1
case "$KIND" in xray) NAME=keqrnel; EXT=json ;; mihomo) NAME=mihomo; EXT=yaml ;; *) exit 5 ;; esac
case "$APPPID" in ''|*[!0-9]*) exit 5 ;; esac
OWNER="${PKEXEC_UID:-$(id -u)}"
case "$OWNER" in ''|*[!0-9]*) exit 5 ;; esac
if command -v setpriv >/dev/null 2>&1; then
  GID=$(getent passwd "$OWNER" | cut -d: -f4)
  case "$GID" in ''|*[!0-9]*) exit 5 ;; esac
  as_owner() { setpriv --reuid="$OWNER" --regid="$GID" --clear-groups "$@"; }
elif [ -n "$IS_HELPER" ]; then
  exit 5
else
  as_owner() { "$@"; }
fi
if [ -z "$IS_HELPER" ] && [ -f "$HELPER" ] && ! grep -q '\[wrap v12' "$HELPER"; then
  rm -rf "$HELPER" /usr/local/lib/keqdroid/keqrnel-tun-root /usr/local/lib/keqdroid/cores "$CORES" /etc/polkit-1/rules.d/49-keqdroid-tun.rules /usr/share/polkit-1/actions/com.keqdroid.tun.policy
fi
check_conf() {
  command -v awk >/dev/null 2>&1 || return 1
  [ -s "$2" ] || return 1
  [ "$(LC_ALL=C tr -d '\000' <"$2" | wc -c)" = "$(wc -c <"$2")" ] || return 1
  LC_ALL=C awk -v kind="$1" '
  function fail() { bad = 1; exit 1 }
  function trim_ws(v) { sub(/^[ \t\r\n]+/, "", v); sub(/[ \t\r\n]+$/, "", v); return v }
  function skip_ws(    c) {
    while (pos <= n) {
      c = substr(s, pos, 1)
      if (c == " " || c == "\t" || c == "\r" || c == "\n") pos++
      else break
    }
  }
  function hex_val(ch,    o) {
    o = ord[ch]
    if (o >= 48 && o <= 57) return o - 48
    if (o >= 97 && o <= 102) return o - 87
    if (o >= 65 && o <= 70) return o - 55
    return -1
  }
  function read_str(is_key, need_val,    out, c, o, e, k, hv, code, low, cp) {
    if (substr(s, pos, 1) != "\"") fail()
    pos++
    out = ""
    str_ascii = 1
    while (pos <= n) {
      c = substr(s, pos, 1)
      pos++
      if (c == "\"") { str_val = out; return }
      o = ord[c]
      if (o < 32) fail()
      if (o >= 128) {
        if (is_key && kind == "xray") fail()
        str_ascii = 0
        if (o == 197 && pos <= n && ord[substr(s, pos, 1)] == 191) {
          pos++
          if (need_val) out = out "s"
          continue
        }
        if (o == 226 && pos + 1 <= n && ord[substr(s, pos, 1)] == 132 && ord[substr(s, pos + 1, 1)] == 170) {
          pos += 2
          if (need_val) out = out "k"
          continue
        }
        if (need_val) out = out c
        continue
      }
      if (c != "\\") {
        if (need_val) out = out c
        continue
      }
      if (pos > n) fail()
      e = substr(s, pos, 1)
      pos++
      if (e == "\"" || e == "\\" || e == "/") {
        if (need_val) out = out e
      } else if (e == "b" || e == "f" || e == "n" || e == "r" || e == "t") {
        if (need_val) out = out " "
      } else if (e == "u") {
        if (pos + 3 > n) fail()
        code = 0
        for (k = 0; k < 4; k++) {
          hv = hex_val(substr(s, pos + k, 1))
          if (hv < 0) fail()
          code = code * 16 + hv
        }
        pos += 4
        if (code == 0) {
          if (is_key && kind == "xray") fail()
          if (need_val) out = out "\\u0000"
        } else if (code < 128) {
          if (is_key && kind == "xray" && code < 32) fail()
          if (need_val) out = out sprintf("%c", code)
        } else {
          if (is_key && kind == "xray") fail()
          str_ascii = 0
          if (code == 383) {
            if (need_val) out = out "s"
          } else if (code == 8490) {
            if (need_val) out = out "k"
          } else if (code >= 55296 && code <= 56319) {
            if (pos + 5 > n || substr(s, pos, 2) != "\\u") fail()
            pos += 2
            low = 0
            for (k = 0; k < 4; k++) {
              hv = hex_val(substr(s, pos + k, 1))
              if (hv < 0) fail()
              low = low * 16 + hv
            }
            if (low < 56320 || low > 57343) fail()
            pos += 4
            if (need_val) {
              cp = 65536 + (code - 55296) * 1024 + (low - 56320)
              out = out sprintf("%c%c%c%c", 240 + int(cp / 262144), 128 + (int(cp / 4096) % 64), 128 + (int(cp / 64) % 64), 128 + (cp % 64))
            }
          } else if (code >= 56320 && code <= 57343) {
            fail()
          } else if (need_val) {
            if (code < 2048) {
              out = out sprintf("%c%c", 192 + int(code / 64), 128 + (code % 64))
            } else {
              out = out sprintf("%c%c%c", 224 + int(code / 4096), 128 + (int(code / 64) % 64), 128 + (code % 64))
            }
          }
        }
      } else fail()
    }
    fail()
  }
  function read_lit(word,    wl) {
    wl = length(word)
    if (substr(s, pos, wl) != word) fail()
    pos += wl
  }
  function read_num(    c, o) {
    if (pos <= n && substr(s, pos, 1) == "-") pos++
    if (pos > n) fail()
    c = substr(s, pos, 1)
    o = ord[c]
    if (c == "0") {
      pos++
    } else if (o >= 49 && o <= 57) {
      pos++
      while (pos <= n) {
        o = ord[substr(s, pos, 1)]
        if (o >= 48 && o <= 57) pos++
        else break
      }
    } else fail()
    if (pos <= n && substr(s, pos, 1) == ".") {
      pos++
      if (pos > n) fail()
      o = ord[substr(s, pos, 1)]
      if (o < 48 || o > 57) fail()
      pos++
      while (pos <= n) {
        o = ord[substr(s, pos, 1)]
        if (o >= 48 && o <= 57) pos++
        else break
      }
    }
    if (pos <= n) {
      c = substr(s, pos, 1)
      if (c == "e" || c == "E") {
        pos++
        if (pos <= n) {
          c = substr(s, pos, 1)
          if (c == "+" || c == "-") pos++
        }
        if (pos > n) fail()
        o = ord[substr(s, pos, 1)]
        if (o < 48 || o > 57) fail()
        pos++
        while (pos <= n) {
          o = ord[substr(s, pos, 1)]
          if (o >= 48 && o <= 57) pos++
          else break
        }
      }
    }
    if (pos <= n) {
      c = substr(s, pos, 1)
      o = ord[c]
      if ((o >= 48 && o <= 57) || c == "." || c == "e" || c == "E" || c == "+" || c == "-") fail()
    }
  }
  function is_loopback(v) {
    return v == "" || index(v, "127.0.0.1:") == 1 || index(v, "[::1]:") == 1
  }
  function is_safe_listen(v,    i, lv, c, o) {
    lv = tolower(v)
    if (lv == "" || lv == "localhost") return 1
    for (i = 1; i <= length(lv); i++) {
      c = substr(lv, i, 1)
      o = ord[c]
      if (!((o >= 48 && o <= 57) || (o >= 97 && o <= 102) || c == "." || c == ":")) return 0
    }
    return 1
  }
  function has_xray_env(v,    lv, p, idx, prev) {
    lv = tolower(trim_ws(v))
    p = 1
    while (p <= length(lv)) {
      idx = index(substr(lv, p), "env:")
      if (idx == 0) return 0
      idx = p + idx - 1
      if (idx == 1) return 1
      prev = substr(lv, idx - 1, 1)
      if (prev == "," || prev == "-" || prev == " " || prev == "\t" || prev == "\n" || prev == "\r") return 1
      p = idx + 4
    }
    return 0
  }
  BEGIN {
    for (b = 1; b < 256; b++) ord[sprintf("%c", b)] = b
    split("log inbounds outbounds routing dns policy stats metrics fakedns observatory burstobservatory version", a, " ")
    for (i in a) xray_top[a[i]] = 1
    split("iptables tuic-server tunnels ss-config vmess-config external-ui external-ui-url external-ui-name external-doh-server geox-url external-controller-tls external-controller-cors", a, " ")
    for (i in a) mihomo_top_deny[a[i]] = 1
    split("script webhook certificatefile keyfile masterkeylog xdrivesettings remotefolder masquerade write-to-system external-controller-unix external-controller-pipe iptables tuic-server tunnels ss-config vmess-config", a, " ")
    for (i in a) deny_any[a[i]] = 1
  }
  { s = (NR == 1 ? $0 : s "\n" $0) }
  END {
    if (bad || NR == 0) exit 1
    if (length(s) >= 3 && ord[substr(s, 1, 1)] == 239 && ord[substr(s, 2, 1)] == 187 && ord[substr(s, 3, 1)] == 191) {
      s = substr(s, 4)
    }
    n = length(s)
    pos = 1
    skip_ws()
    if (substr(s, pos, 1) != "{") exit 1
    d = 0
    state = "VAL"
    val_rule = "root"
    while (1) {
      skip_ws()
      if (state == "KEY_OR_END" || state == "KEY") {
        c = substr(s, pos, 1)
        if (state == "KEY_OR_END" && c == "}") {
          pos++
          if (role[d] == "listener" && !has_type[oid[d]]) exit 1
          d--
          if (d == 0) break
          state = "AFTER"
          continue
        }
        read_str(1, 1)
        if ((role[d] == "log" || role[d] == "metrics" || role[d] == "inbound") && !str_ascii) exit 1
        k_raw = str_val
        k_low = tolower(k_raw)
        if ((k_low in deny_any) || (kind == "xray" && k_low == "reverse")) exit 1
        dk = (kind == "xray") ? k_low : k_raw
        if (seen[oid[d], dk]++) exit 1
        if (d == 1) {
          if (kind == "xray" && !(k_low in xray_top)) exit 1
          if (kind == "mihomo" && (k_low in mihomo_top_deny)) exit 1
        }
        if (role[d] == "provider" && k_low == "path") exit 1
        skip_ws()
        if (substr(s, pos, 1) != ":") exit 1
        pos++
        val_rule = ""
        if (d == 1 && k_low == "log") val_rule = "log_obj"
        else if (d == 1 && kind == "xray" && k_low == "metrics") val_rule = "metrics_obj"
        else if (d == 1 && kind == "xray" && k_low == "inbounds") val_rule = "inbounds_arr"
        else if (d == 1 && kind == "mihomo" && k_low == "external-controller") {
          if (!str_ascii || k_raw != "external-controller") exit 1
          val_rule = "ec_val"
        } else if (d == 1 && kind == "mihomo" && k_low == "secret") {
          if (!str_ascii || k_raw != "secret") exit 1
          val_rule = "sec_val"
        } else if (d == 1 && kind == "mihomo" && k_low == "listeners") val_rule = "listeners_arr"
        else if (d == 1 && (k_low == "proxy-providers" || k_low == "rule-providers")) val_rule = "prov_map"
        else if (role[d] == "providers_map") val_rule = "prov_obj"
        else if (role[d] == "log" && (k_low == "access" || k_low == "error")) val_rule = "log_path"
        else if (role[d] == "metrics" && k_low == "listen") val_rule = "loopback_listen"
        else if (role[d] == "inbound" && k_low == "listen") val_rule = "inbound_listen"
        else if (role[d] == "listener" && k_low == "type") val_rule = "listener_type"
        else if (role[d] == "provider" && k_low == "type") val_rule = "provider_type"
        allow_env = (kind == "xray" && (k_low == "remarks" || k_low == "ps")) ? 1 : 0
        state = "VAL"
        continue
      }
      if (state == "VAL") {
        c = substr(s, pos, 1)
        if (d > 0 && kind_c[d] == "[" && state_arr_empty[d] && c == "]") {
          pos++
          d--
          if (d == 0) break
          state = "AFTER"
          continue
        }
        if (d > 0 && kind_c[d] == "[") {
          state_arr_empty[d] = 0
          if (role[d] == "inbounds") val_rule = "inbound_obj"
          else if (role[d] == "listeners") val_rule = "listener_obj"
        }
        if ((val_rule == "log_obj" || val_rule == "metrics_obj" || val_rule == "prov_map") && c != "{" && c != "n") exit 1
        if ((val_rule == "inbounds_arr" || val_rule == "listeners_arr") && c != "[" && c != "n") exit 1
        if ((val_rule == "inbound_obj" || val_rule == "listener_obj" || val_rule == "prov_obj") && c != "{") exit 1
        if (c == "{") {
          if (val_rule == "ec_val" || val_rule == "sec_val" || val_rule == "log_path" || val_rule == "loopback_listen" || val_rule == "inbound_listen" || val_rule == "listener_type" || val_rule == "provider_type") exit 1
          if (d >= 512) exit 1
          pos++
          d++
          kind_c[d] = "{"
          oid[d] = ++next_oid
          role[d] = ""
          if (val_rule == "log_obj") role[d] = "log"
          else if (val_rule == "metrics_obj") role[d] = "metrics"
          else if (val_rule == "inbound_obj") role[d] = "inbound"
          else if (val_rule == "listener_obj") role[d] = "listener"
          else if (val_rule == "prov_map") role[d] = "providers_map"
          else if (val_rule == "prov_obj") role[d] = "provider"
          val_rule = ""
          allow_env = 0
          state = "KEY_OR_END"
          continue
        }
        if (c == "[") {
          if (val_rule == "ec_val" || val_rule == "sec_val" || val_rule == "log_path" || val_rule == "loopback_listen" || val_rule == "inbound_listen" || val_rule == "listener_type" || val_rule == "provider_type") exit 1
          if (d >= 512) exit 1
          pos++
          d++
          kind_c[d] = "["
          state_arr_empty[d] = 1
          role[d] = ""
          if (val_rule == "inbounds_arr") role[d] = "inbounds"
          else if (val_rule == "listeners_arr") role[d] = "listeners"
          val_rule = ""
          allow_env = 0
          state = "VAL"
          continue
        }
        if (c == "\"") {
          read_str(0, (val_rule != "" || kind == "xray") ? 1 : 0)
          if (kind == "xray" && !allow_env && has_xray_env(str_val)) exit 1
          if (val_rule != "") {
            v_low = tolower(str_val)
            if (val_rule == "log_path" && str_val != "" && v_low != "none") exit 1
            if (val_rule == "loopback_listen" && !is_loopback(str_val)) exit 1
            if (val_rule == "inbound_listen" && (!str_ascii || !is_safe_listen(str_val))) exit 1
            if (val_rule == "ec_val") {
              if (!is_loopback(str_val)) exit 1
              if (str_val != "") has_ec = 1
            }
            if (val_rule == "sec_val") {
              if (str_val == "") bad_sec = 1
              else has_sec = 1
            }
            if (val_rule == "listener_type") {
              if (v_low != "socks" && v_low != "http" && v_low != "mixed") exit 1
              has_type[oid[d]] = 1
            }
            if (val_rule == "provider_type") {
              if (trim_ws(v_low) == "file") exit 1
            }
          }
        } else if (c == "n") {
          read_lit("null")
          if (val_rule == "listener_type" || val_rule == "provider_type") exit 1
          if (val_rule == "sec_val") bad_sec = 1
        } else if (c == "t") {
          if (val_rule != "") exit 1
          read_lit("true")
        } else if (c == "f") {
          if (val_rule != "") exit 1
          read_lit("false")
        } else {
          if (val_rule != "") exit 1
          read_num()
        }
        val_rule = ""
        allow_env = 0
        if (d == 0) break
        state = "AFTER"
        continue
      }
      if (state == "AFTER") {
        c = substr(s, pos, 1)
        if (kind_c[d] == "{") {
          if (c == ",") { pos++; state = "KEY"; continue }
          if (c == "}") {
            pos++
            if (role[d] == "listener" && !has_type[oid[d]]) exit 1
            d--
            if (d == 0) break
            state = "AFTER"
            continue
          }
          exit 1
        } else {
          if (c == ",") { pos++; val_rule = ""; allow_env = 0; state = "VAL"; continue }
          if (c == "]") {
            pos++
            d--
            if (d == 0) break
            state = "AFTER"
            continue
          }
          exit 1
        }
      }
    }
    skip_ws()
    if (pos <= n) exit 1
    if (has_ec && (!has_sec || bad_sec)) exit 1
  }' "$2"
}
RUN=/run/keqdroid/$OWNER
STAGE=/usr/local/libexec/keqdroid/run-$OWNER
UNIT=keqdroid-core-$OWNER
SANDBOX=
[ -d /run/systemd/system ] && command -v systemd-run >/dev/null 2>&1 && SANDBOX=1
[ -n "$SANDBOX" ] && { systemctl stop "$UNIT"; systemctl reset-failed "$UNIT"; } >/dev/null 2>&1
mkdir -p /run/keqdroid && rm -rf "$RUN" "$STAGE" && mkdir -m 0755 "$RUN" "$RUN/home" || exit 5
LOGF=$RUN/core.log
: >"$LOGF" && chown "$OWNER" "$LOGF" && chmod 0600 "$LOGF" || exit 5
if [ -n "$IS_HELPER" ]; then
  [ "$(as_owner cat -- "$SB" | sha256sum)" = "$(sha256sum <"$CORES/$NAME")" ] || exit 4
  SB=$CORES/$NAME
else
  as_owner cat -- "$SB" >"$RUN/$NAME" && chmod 0755 "$RUN/$NAME" || exit 5
  SB=$RUN/$NAME
  if [ ! -x "$SB" ]; then
    RESTORE_DIR=/usr/local/libexec/keqdroid
    if ! mkdir -p -m 0755 "$STAGE"; then
      STAGE=/var/lib/keqdroid/run-$OWNER
      rm -rf "$STAGE" 2>/dev/null || true
      mkdir -p -m 0755 "$STAGE" || exit 5
      RESTORE_DIR=$STAGE
    fi
    mv -f "$SB" "$STAGE/$NAME" && chmod 0755 "$STAGE/$NAME" || exit 5
    SB=$STAGE/$NAME
    [ -e /sys/fs/selinux/enforce ] && restorecon -RF "$RESTORE_DIR" 2>/dev/null || true
  fi
fi
[ -e /sys/fs/selinux/enforce ] && chcon -h -t bin_t "$SB" 2>/dev/null || true
CONF=$RUN/config.$EXT
as_owner cat -- "$CFG" >"$CONF" || exit 5
if ! check_conf "$KIND" "$CONF"; then
  echo "[wrap] unsafe config" >>"$LOGF"
  rm -f "$CONF"
  exit 5
fi
for f in geoip.dat geosite.dat; do
  [ -n "$GEO" ] && as_owner test -f "$GEO/$f" && as_owner cat -- "$GEO/$f" >"$RUN/home/$f"
done
: >"$RUN/core.auth"
echo "[wrap v12] start KIND=$KIND sandbox=${SANDBOX:-no} app=$(kill -0 "$APPPID" 2>/dev/null && echo y || echo n)" >>"$LOGF"
if [ ! -e /dev/net/tun ]; then
  echo "[wrap] /dev/net/tun missing, loading module" >>"$LOGF"
  modprobe tun >>"$LOGF" 2>&1 || echo "[wrap] modprobe tun failed" >>"$LOGF"
fi
if [ "$KIND" = mihomo ]; then
  set -- "$SB" -d "$RUN/home" -f "$CONF"
else
  set -- "$SB" run -c "$CONF"
fi
if [ -n "$SANDBOX" ]; then
  systemd-run --quiet --collect --wait --unit="$UNIT" -p NoNewPrivileges=yes -p ProtectKernelTunables=yes -p ProtectKernelModules=yes -p ProtectControlGroups=yes -p ProtectSystem=strict -p ProtectHome=read-only -p ReadWritePaths="$RUN" -p StandardOutput="append:$LOGF" -p StandardError="append:$LOGF" --setenv=HOME="$RUN/home" --setenv=TMPDIR="$RUN/home" --setenv=XRAY_LOCATION_ASSET="$RUN/home" "$@" >>"$LOGF" 2>&1 &
else
  HOME="$RUN/home" TMPDIR="$RUN/home" XRAY_LOCATION_ASSET="$RUN/home" "$@" >>"$LOGF" 2>&1 &
fi
sb=$!
stop_core() {
  [ -n "$SANDBOX" ] && systemctl stop "$UNIT" >/dev/null 2>&1
  kill -TERM "$sb" 2>/dev/null
}
trap 'stop_core; wait "$sb"; rm -rf "$STAGE"; exit 0' TERM INT HUP
while as_owner test -e "$SENT" && kill -0 "$APPPID" 2>/dev/null; do
  kill -0 "$sb" 2>/dev/null || break
  sleep 1
done
echo "[wrap v12] stop sent=$(as_owner test -e "$SENT" && echo y || echo n) app=$(kill -0 "$APPPID" 2>/dev/null && echo y || echo n) core=$(kill -0 "$sb" 2>/dev/null && echo y || echo n)" >>"$LOGF"
stop_core
wait "$sb"
rm -rf "$STAGE"
''';

  static const _polkitRuleContent =
      '''// keqdroid: passwordless authorization for TUN mode.
// Turn passwordless TUN off in Settings -> Advanced -> Permissions to remove this rule and policy.
polkit.addRule(function(action, subject) {
    if ((action.id == "com.keqdroid.tun" ||
         action.id == "com.keqdroid.tun.ostree" ||
         (action.id == "org.freedesktop.policykit.exec" &&
          (action.lookup("program") == "$_polkitHelperPath" ||
           action.lookup("program") == "$_ostreePolkitHelperPath"))) &&
        subject.local && subject.active) {
        return polkit.Result.YES;
    }
});
''';

  // Ubuntu 22.04 поставляет polkit 0.105 без JavaScript rules.d: там беспарольный запуск работает только через .policy
  static const _polkitPolicyContent =
      '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE policyconfig PUBLIC
 "-//freedesktop//DTD PolicyKit Policy Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/PolicyKit/1/policyconfig.dtd">
<policyconfig>
  <action id="com.keqdroid.tun">
    <description>Run keqdroid TUN core</description>
    <message>Authentication is required to start the keqdroid TUN tunnel</message>
    <defaults>
      <allow_any>auth_admin</allow_any>
      <allow_inactive>auth_admin</allow_inactive>
      <allow_active>yes</allow_active>
    </defaults>
    <annotate key="org.freedesktop.policykit.exec.path">$_polkitHelperPath</annotate>
  </action>
  <action id="com.keqdroid.tun.ostree">
    <description>Run keqdroid TUN core</description>
    <message>Authentication is required to start the keqdroid TUN tunnel</message>
    <defaults>
      <allow_any>auth_admin</allow_any>
      <allow_inactive>auth_admin</allow_inactive>
      <allow_active>yes</allow_active>
    </defaults>
    <annotate key="org.freedesktop.policykit.exec.path">$_ostreePolkitHelperPath</annotate>
  </action>
</policyconfig>
''';

  // правило не статим: /etc/polkit-1/rules.d с правами 0700, existsSync оттуда всегда false; признаком служит хелпер
  static bool isPasswordlessTunInstalled() {
    if (!Platform.isLinux) return false;
    try {
      final helper = File(_polkitHelperPath);
      if (!helper.existsSync() ||
          !helper.readAsStringSync().contains(_helperVersionMark)) {
        return false;
      }
      if (File('/usr/lib/policykit-1/polkitd').existsSync() &&
          !File(_polkitPolicyPath).existsSync()) {
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  // отказ хранится файлом у данных приложения: он про эту машину, в резервную копию на другой компьютер ехать не должен
  static Future<File> _passwordlessOffMarker() async => File(
    p.join(
      (await getApplicationSupportDirectory()).path,
      'tun_password_always',
    ),
  );

  static Future<bool> passwordlessTunDeclined() async {
    if (!Platform.isLinux) return false;
    try {
      return (await _passwordlessOffMarker()).existsSync();
    } catch (_) {
      return false;
    }
  }

  // с runAfter тот же root сразу запускает ядро через новый хелпер: один пароль на установку и подключение
  static Future<String> _installScript({required bool runAfter}) async {
    final helper = '#!/bin/sh\n$_tunWrapperBody';
    final cores = <String, String?>{
      'keqrnel': await LinuxCorePaths.xrayExecutable(),
      'mihomo': await LinuxCorePaths.mihomoExecutable(),
    };
    final installCores = [
      for (final MapEntry(:key, :value) in cores.entries)
        if (value != null)
          "as_owner test -f ${_shellQuote(value)} && as_owner cat -- ${_shellQuote(value)} > '$_trustedCoresDir/$key' && chmod 0755 '$_trustedCoresDir/$key' || exit 5",
    ].join('\n');
    // <<'EOF' в кавычках: $1 и $(...) пишутся в файл буквально
    const prepare = '''
can_write() {
  _p="\$1"
  while [ ! -e "\$_p" ]; do
    [ -L "\$_p" ] && return 1
    case "\$_p" in
      */*) _next="\${_p%/*}"; [ -z "\$_next" ] && _next=/ ;;
      *) _next=. ;;
    esac
    [ "\$_next" = "\$_p" ] && break
    _p="\$_next"
  done
  [ -d "\$_p" ] && [ -w "\$_p" ]
}
can_write /usr/local/lib/keqdroid &&
  can_write '$_trustedCoresDir' &&
  can_write /etc/polkit-1/rules.d &&
  mkdir -p /usr/local/lib/keqdroid '$_trustedCoresDir' /etc/polkit-1/rules.d''';
    final installSteps = '''
OWNER="\${PKEXEC_UID:-\$(id -u)}"
case "\$OWNER" in ''|*[!0-9]*) exit 5 ;; esac
command -v setpriv >/dev/null 2>&1 || exit 5
GID=\$(getent passwd "\$OWNER" | cut -d: -f4)
case "\$GID" in ''|*[!0-9]*) exit 5 ;; esac
as_owner() { setpriv --reuid="\$OWNER" --regid="\$GID" --clear-groups "\$@"; }
rm -rf '$_legacyPolkitHelperPath' '$_legacyTrustedCoresDir'
$installCores
cat > '$_polkitHelperPath' <<'KEQDROID_HELPER_EOF'
$helper
KEQDROID_HELPER_EOF
chmod 0755 '$_polkitHelperPath'
chown root:root '$_polkitHelperPath' 2>/dev/null || true
cat > '$_polkitRulePath' <<'KEQDROID_RULE_EOF'
$_polkitRuleContent
KEQDROID_RULE_EOF
chmod 0644 '$_polkitRulePath'
chown root:root '$_polkitRulePath' 2>/dev/null || true
if [ -d /usr/share/polkit-1/actions ] && [ -w /usr/share/polkit-1/actions ]; then
  cat > '$_polkitPolicyPath' <<'KEQDROID_POLICY_EOF'
$_polkitPolicyContent
KEQDROID_POLICY_EOF
  chmod 0644 '$_polkitPolicyPath'
  chown root:root '$_polkitPolicyPath' 2>/dev/null || true
fi
if [ -e /sys/fs/selinux/enforce ]; then
  restorecon -RF /usr/local/libexec/keqdroid /usr/local/lib/keqdroid '$_polkitRulePath' 2>/dev/null || true
  [ -f '$_polkitPolicyPath' ] && restorecon -F '$_polkitPolicyPath' 2>/dev/null || true
  chcon -R -h -t bin_t '$_trustedCoresDir' 2>/dev/null || true
fi''';
    const start = '$_rootPathLine\nset -e';
    if (!runAfter) return '$start\n$prepare || exit 1\n$installSteps\n';

    // #42: если системные каталоги закрыты для записи, используем уже полученное разрешение
    return '''
$start
if $prepare; then
$installSteps
  exec '$_polkitHelperPath' "\$@"
fi
set +e
echo '[wrap] passwordless TUN unavailable, using one-off authorization' >&2
$_tunWrapperBody''';
  }

  @visibleForTesting
  static Future<String> installScriptForTest({required bool runAfter}) =>
      _installScript(runAfter: runAfter);

  static Future<bool> installPasswordlessTun() async {
    if (!Platform.isLinux) return false;
    try {
      final pkexec = LinuxCorePaths.findPkexec() ?? 'pkexec';
      final res = await Process.run(pkexec, [
        'sh',
        '-c',
        await _installScript(runAfter: false),
      ]);
      if (res.exitCode != 0) {
        AppLogger.instance.warn(
          'installPasswordlessTun failed: code=${res.exitCode} '
          'err=${res.stderr}',
        );
        return false;
      }
      final marker = await _passwordlessOffMarker();
      if (marker.existsSync()) await marker.delete();
      return true;
    } catch (e, st) {
      AppLogger.instance.error(
        'installPasswordlessTun error',
        error: e,
        stackTrace: st,
      );
      return false;
    }
  }

  static String get _removeScript =>
      "$_rootPathLine; "
      "rm -f '$_polkitHelperPath' '$_legacyPolkitHelperPath' '$_polkitRulePath' '$_polkitPolicyPath'; "
      "rm -rf '$_trustedCoresDir' '$_legacyTrustedCoresDir' /usr/local/libexec/keqdroid/run-*; "
      "rmdir /usr/local/libexec/keqdroid /usr/local/lib/keqdroid 2>/dev/null || true";

  static Future<bool> removePasswordlessTun() async {
    if (!Platform.isLinux) return false;
    try {
      final pkexec = LinuxCorePaths.findPkexec() ?? 'pkexec';
      final res = await Process.run(pkexec, ['sh', '-c', _removeScript]);
      if (res.exitCode != 0) return false;
      final marker = await _passwordlessOffMarker();
      await marker.parent.create(recursive: true);
      await marker.writeAsString('1');
      return true;
    } catch (e, st) {
      AppLogger.instance.error(
        'removePasswordlessTun error',
        error: e,
        stackTrace: st,
      );
      return false;
    }
  }

  static String _shellQuote(String value) =>
      "'${value.replaceAll("'", r"'\''")}'";

  // своё имя, а не xray: pkill -x в _stopRootCore иначе задел бы чужие xray в системе
  static const _rootXrayName = 'keqdroid-xray';

  Future<void> _runXrayAsRoot(
    String config, {
    bool alreadyVerified = false,
  }) async {
    final bin = await LinuxCorePaths.xrayExecutable();
    if (bin == null) {
      throw VpnStartException(
        'xray not found (required for TUN mode). ${LinuxCorePaths.binariesHint}',
      );
    }

    final safeConfig = alreadyVerified
        ? config
        : CoreConfigGuard.assertSafeXrayForElevated(config);
    final configFile = File(p.join(_sessionDir!.path, 'xray-tun.json'));
    await configFile.writeAsString(safeConfig);
    final rootGeoDir = await _stageGeoAssetsForRoot();
    final rootBin = await _stageBinaryForRoot(bin, _rootXrayName);

    xrayStarted = false;
    _rootXrayProcess = await _startElevatedCore(
      binPath: rootBin,
      configPath: configFile.path,
      geoOrHomeDir: rootGeoDir ?? '',
      kind: 'xray',
      label: 'xray',
      log: _rootLog,
      onStarted: (p) => _rootXrayProcess = p,
    );
    _startRootLogTail();

    final ready = await _waitForTunCore(
      process: _rootXrayProcess!,
      log: _rootLog,
      started: () => xrayStarted,
    );

    if (!ready) {
      final coreLog = await _readRootCoreLog();
      final tail = coreLog.trim().isEmpty
          ? coreLogTail(_rootLog)
          : coreLogTail(StringBuffer(coreLog));
      throw VpnStartException(
        tunStartFailureMessage(
          fallback: 'The TUN tunnel did not start.',
          coreOutput: coreLog.trim().isEmpty ? _rootLog.toString() : coreLog,
          windows: false,
          tail: tail,
        ),
      );
    }
  }

  // вывод root-ядра обёртка пишет в файл, а не в наш pipe, а по его строкам работают Соединения и счётчик отказов
  void _startRootLogTail() {
    _stopRootLogTail();
    _rootLogOffset = 0;
    _rootLogPending = '';
    _rootLogTimer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => unawaited(_readRootLogTail()),
    );
  }

  void _stopRootLogTail() {
    _rootLogTimer?.cancel();
    _rootLogTimer = null;
  }

  Future<void> _readRootLogTail() async {
    final path = _coreLogPath;
    if (_rootLogReading || path.isEmpty) return;
    _rootLogReading = true;
    RandomAccessFile? file;
    try {
      final length = await File(path).length();
      if (length < _rootLogOffset) {
        _rootLogOffset = 0;
        _rootLogPending = '';
      }
      if (length == _rootLogOffset) return;
      file = await File(path).open();
      await file.setPosition(_rootLogOffset);
      final bytes = await file.read(length - _rootLogOffset);
      _rootLogOffset += bytes.length;
      final lines =
          (_rootLogPending +
                  const Utf8Decoder(allowMalformed: true).convert(bytes))
              .split('\n');
      _rootLogPending = lines.removeLast();
      for (final line in lines) {
        appendCoreLine(_xrayLog, line.trimRight());
      }
    } catch (_) {
    } finally {
      await file?.close();
      _rootLogReading = false;
    }
  }

  // монт AppImage root не видит, pkexec падает с Permission denied, поэтому копия в каталоге сессии
  Future<String> _stageBinaryForRoot(String binPath, String name) async {
    final staged = p.join(_sessionDir!.path, name);
    try {
      await File(binPath).copy(staged);
      await Process.run('chmod', ['0755', staged]);
    } catch (e) {
      throw VpnStartException('Could not stage $name for elevation: $e');
    }
    return staged;
  }

  Future<String> _readRootCoreLog() async {
    try {
      return await File(_coreLogPath).readAsString();
    } catch (_) {
      return '';
    }
  }

  // onStarted сразу после запуска: стоп в этом окне обязан найти процесс и снять сентинел,
  // иначе root-ядро останется с поднятым TUN
  Future<Process> _startElevatedCore({
    required String binPath,
    required String configPath,
    required String geoOrHomeDir,
    required String kind,
    required String label,
    required StringBuffer log,
    required void Function(Process) onStarted,
    bool allowPasswordless = true,
  }) async {
    // pkexec не пробрасывает сигналы root-потомку, а stdin у него сразу на EOF,
    // поэтому жизнь ядра привязана к файлу-сентинелу и kill -0 по pid приложения
    final sentinelFile = File(p.join(_sessionDir!.path, 'core.run'));
    await sentinelFile.writeAsString('1');
    _rootSentinel = sentinelFile;
    // маркер создаёт обёртка сразу после polkit, по нему отличаем ввод пароля от старта ядра;
    // каталог переживает сессию, поэтому маркер прошлой отсекаем по времени
    final authMarker = File(p.join(_rootRunDir, 'core.auth'));
    _rootCoreLaunchedAt = DateTime.now();

    // позиции аргументов это контракт с телом обёртки, менять только вместе с меткой версии хелпера
    final coreArgs = <String>[
      binPath,
      configPath,
      geoOrHomeDir,
      sentinelFile.path,
      '$pid',
      kind,
    ];
    final asRoot = runningAsRoot();
    final usePasswordless = allowPasswordless && isPasswordlessTunInstalled();
    final installNow =
        !asRoot && !usePasswordless && !await passwordlessTunDeclined();
    final launch = planElevation(
      coreArgs: coreArgs,
      wrapperBody: installNow
          ? await _installScript(runAfter: true)
          : _tunWrapperBody,
      helperPath: _polkitHelperPath,
      asRoot: asRoot,
      passwordless: usePasswordless,
    );
    final String executable;
    if (launch.viaPkexec) {
      final pkexec = LinuxCorePaths.findPkexec();
      if (pkexec == null) {
        throw const VpnStartException(
          'TUN mode needs root through pkexec, and polkit is not installed. '
          'Install polkit with an authentication agent, run the app as root '
          '(sudo), or use Proxy mode.',
        );
      }
      executable = pkexec;
    } else {
      executable = launch.executable;
    }
    final Process process;
    try {
      process = await Process.start(
        executable,
        launch.args,
        workingDirectory: _sessionDir!.path,
        mode: ProcessStartMode.normal,
      );
    } on ProcessException catch (e) {
      // только message: $e затащил бы сюда команду целиком
      throw VpnStartException(
        'Could not launch $label with elevated privileges through '
        '$executable: ${e.message}',
      );
    }
    onStarted(process);
    listenCoreOutput(process, log);

    // сначала ждём polkit, иначе бюджет готовности TUN тикал, пока пользователь вводил пароль
    final authorized = await _waitForElevation(
      process: process,
      authMarker: authMarker,
      log: log,
      untrustedCoreExit: usePasswordless ? _untrustedCoreExit : null,
    );
    if (!authorized) {
      AppLogger.instance.info(
        '$label changed since passwordless TUN was set up; asking for the '
        'password once to trust the new one',
      );
      return _startElevatedCore(
        binPath: binPath,
        configPath: configPath,
        geoOrHomeDir: geoOrHomeDir,
        kind: kind,
        label: label,
        log: log,
        onStarted: onStarted,
        allowPasswordless: false,
      );
    }
    return process;
  }

  Future<String?> _stageGeoAssetsForRoot() async {
    final geoDir = await LinuxCorePaths.geoAssetDir();
    if (geoDir == null) return null;

    final rootGeoDir = Directory(p.join(_sessionDir!.path, 'geo'));
    if (!rootGeoDir.existsSync()) rootGeoDir.createSync(recursive: true);

    var copied = false;
    for (final name in LinuxCorePaths.geoFileNames) {
      final src = File(p.join(geoDir, name));
      if (!src.existsSync()) continue;
      await src.copy(p.join(rootGeoDir.path, name));
      copied = true;
    }
    return copied ? rootGeoDir.path : null;
  }

  Future<bool> _waitForElevation({
    required Process process,
    required File authMarker,
    required StringBuffer log,
    int? untrustedCoreExit,
  }) async {
    const maxWait = Duration(minutes: 2);
    final sw = Stopwatch()..start();
    while (sw.elapsed < maxWait) {
      final code = await exitCodeOrNull(process);
      if (code != null) {
        if (code == untrustedCoreExit) return false;
        throw VpnStartException(_elevationError(code, log));
      }
      if (_freshSince(authMarker, _rootCoreLaunchedAt)) return true;
      if (await _tunInterfaceExists()) return true;
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    // auth не выдана и root-потомка ещё нет, сворачивать pkexec безопасно
    try {
      process.kill(ProcessSignal.sigterm);
    } catch (_) {}
    throw const VpnStartException(
      'Polkit authorization timed out (2 min). Approve the password prompt '
      'to start TUN mode, or use Proxy mode.',
    );
  }

  // у xray устройство появляется раньше маршрутов, готовность по его строке started
  Future<bool> _waitForTunCore({
    required Process process,
    required StringBuffer log,
    bool Function()? started,
  }) async {
    var waited = 0;
    while (waited < 20000) {
      final code = await exitCodeOrNull(process);
      if (code != null) {
        throw VpnStartException(_elevationError(code, log));
      }
      if (started != null) {
        if (started()) return true;
      } else if (await _tunInterfaceExists()) {
        return true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
      waited += 300;
    }
    if (await _tunInterfaceExists()) return true;

    try {
      final coreLog = await File(_coreLogPath).readAsString();
      if (coreLog.trim().isNotEmpty) {
        log
          ..writeln('=== core log (timeout) ===')
          ..writeln(coreLog);
      }
    } catch (_) {}

    final stillRunning = await exitCodeOrNull(process);
    if (stillRunning != null) {
      throw VpnStartException(_elevationError(stillRunning, log));
    }
    return false;
  }

  // код 126 приходит, когда окно пароля закрыли, 127 когда не авторизовано или нет агента polkit
  String _elevationError(int code, StringBuffer log) {
    switch (code) {
      case 126:
        return 'Authorization cancelled. TUN mode needs root via pkexec '
            '(polkit) — approve the password prompt, or use Proxy mode.';
      case 127:
        return 'Could not get root for TUN mode: no polkit agent answered '
            '(pkexec). Install/start a polkit authentication agent, or use '
            'Proxy mode.';
      default:
        var coreTail = '';
        try {
          final coreLog = File(_coreLogPath);
          final launchedAt = _rootCoreLaunchedAt;
          if (launchedAt != null &&
              !coreLog.lastModifiedSync().isBefore(launchedAt)) {
            coreTail = coreLog.readAsStringSync().trim();
          }
        } catch (_) {}
        final detail = coreTail.isNotEmpty
            ? coreLogTail(StringBuffer(coreTail))
            : coreLogTail(log);
        final hint = tunFailureHint(
          coreTail.isNotEmpty ? coreTail : log.toString(),
          windows: false,
        );
        if (hint != null) {
          return 'The tunnel core exited with code $code.\n'
              '${hint.message}\n$detail';
        }
        return 'The tunnel core exited with code $code (TUN/elevation failed?).\n'
            '$detail';
    }
  }

  // секунда запаса: у tmpfs время файла и наши часы могут разойтись на доли секунды
  static bool _freshSince(File file, DateTime? since) {
    try {
      if (!file.existsSync()) return false;
      if (since == null) return true;
      return !file.lastModifiedSync().isBefore(
        since.subtract(const Duration(seconds: 1)),
      );
    } catch (_) {
      return false;
    }
  }

  Future<bool> _tunInterfaceExists() async {
    return Directory('/sys/class/net/$tunInterfaceName').exists();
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
    final ok = await (await LinuxSystemProxy.system()).enable(
      httpPort: request.httpPort,
      socksPort: request.socksPort,
    );
    if (!ok) {
      AppLogger.instance.warn(
        'Could not set the system proxy (neither gsettings nor KDE settings '
        'are available). The local proxy is up on 127.0.0.1: '
        'SOCKS ${request.socksPort} / HTTP ${request.httpPort}.',
      );
    }
  }

  static Future<void> _restoreSystemProxy() async {
    try {
      await (await LinuxSystemProxy.system()).disable();
    } catch (e) {
      AppLogger.instance.warn('Could not restore the system proxy', error: e);
    }
  }

  static Future<void> cleanupStaleState() => _restoreSystemProxy();

  @override
  Iterable<Process?> get sessionCores => [
    _xrayProcess,
    _rootXrayProcess,
    _mihomoProcess,
  ];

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
    final effectiveConfig = _activeMode == ConnectionMode.tun
        ? _geodataHelper.attachToReloadConfig(config)
        : config;
    final mihomoLog = await prepareMihomoDesktopSessionAsync(
      effectiveConfig,
      assertSafeForElevated: _activeMode == ConnectionMode.tun,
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
    await File(p.join(dir.path, 'mihomo.yaml')).writeAsString(mihomoLog.config);
    return true;
  }

  @override
  Future<void> stopSessionInner({bool emitStates = true}) async {
    stopStatsLoop();
    final logs = exportSessionLogs(maxLines: 2000);
    if (logs.trim().isNotEmpty && logs.trim() != '(no process output)') {
      lastSessionLogs = logs;
    }
    if (emitStates) emit(const VpnState(status: VpnStatus.disconnecting));

    if (_rootXrayProcess != null ||
        _xrayProcess != null ||
        _mihomoProcess != null) {
      await _dumpLogsToFile();
    }

    // прокси возвращаем всегда, даже если ставил не этот экземпляр (прошлое падение)
    await _restoreSystemProxy();

    // сначала ядро с TUN: трафик должен падать закрытым, а не в мёртвый socks
    await _stopRootCore(_rootXrayProcess, 'keqrnel|$_rootXrayName');
    _stopRootLogTail();
    if (_mihomoRunsAsRoot) {
      await _stopRootCore(_mihomoProcess, 'mihomo');
    } else {
      await stopCoreProcess(_mihomoProcess);
    }
    await stopCoreProcess(_xrayProcess);
    await _geodataHelper.stop();
    _rootXrayProcess = null;
    _mihomoProcess = null;
    _mihomoRunsAsRoot = false;
    _xrayProcess = null;
    _xrayMetricsPort = null;

    final dir = _sessionDir;
    _sessionDir = null;
    await deleteSessionDir(dir);

    _activeMode = null;
    if (identical(activeInstance, this)) activeInstance = null;
    if (emitStates) emit(VpnState.disconnected);
  }

  @override
  Future<bool> requestTunnelPermission() async => true;

  @override
  Future<VpnState> getCurrentState() async {
    if (_xrayProcess != null ||
        _mihomoProcess != null ||
        _rootXrayProcess != null) {
      return buildConnectedState(_activeMode);
    }
    return VpnState.disconnected;
  }

  @override
  Future<List<Map<String, dynamic>>> getInstalledApps({
    bool includeSystem = false,
  }) async {
    final seen = <String>{};
    final apps = <Map<String, dynamic>>[];
    try {
      await for (final entry in Directory('/proc').list(followLinks: false)) {
        final pid = p.basename(entry.path);
        if (int.tryParse(pid) == null) continue;

        String? exePath;
        try {
          exePath = await Link('${entry.path}/exe').target();
        } catch (_) {
          exePath = null;
        }

        String name;
        if (exePath != null && exePath.isNotEmpty) {
          name = p.basename(exePath);
        } else {
          if (!includeSystem) continue;
          try {
            name = (await File('${entry.path}/comm').readAsString()).trim();
          } catch (_) {
            continue;
          }
        }
        if (name.isEmpty || !seen.add(name.toLowerCase())) continue;

        apps.add({
          'packageName': name,
          'appName': name,
          'isRunning': true,
          'isSystem': exePath == null,
          'installPath': ?exePath,
        });
      }
    } catch (e, st) {
      AppLogger.instance.warn(
        'listProcesses (/proc) failed',
        error: e,
        stackTrace: st,
      );
    }
    apps.sort(
      (a, b) => (a['appName'] as String).toLowerCase().compareTo(
        (b['appName'] as String).toLowerCase(),
      ),
    );
    return apps;
  }

  @override
  Future<String?> getAppIcon(String path) async => null;

  @visibleForTesting
  static Future<int?> runBoundedCommand(
    String executable,
    List<String> arguments, {
    Duration timeout = const Duration(seconds: 5),
    void Function(Process process)? onSpawned,
  }) async {
    final child = await Process.start(executable, arguments);
    onSpawned?.call(child);
    child.stdout.drain<void>().ignore();
    child.stderr.drain<void>().ignore();
    try {
      return await child.exitCode.timeout(timeout);
    } on TimeoutException {
      try {
        child.kill();
      } catch (_) {}
      try {
        await child.exitCode.timeout(const Duration(milliseconds: 250));
      } on TimeoutException {
        try {
          child.kill(ProcessSignal.sigkill);
        } catch (_) {}
      }
      return null;
    }
  }

  Future<void> _stopRootCore(Process? proc, String coreName) async {
    if (proc == null) return;
    try {
      final sentinel = _rootSentinel;
      if (sentinel != null && sentinel.existsSync()) sentinel.deleteSync();
    } catch (e) {
      AppLogger.instance.warn('Root core sentinel not removed', error: e);
    }
    _rootSentinel = null;
    try {
      await proc.exitCode.timeout(const Duration(seconds: 8));
    } catch (_) {
      // обёртка не вышла вовремя: добиваем, чтобы root-ядро не держало TUN (может спросить пароль)
      try {
        final pkexec = LinuxCorePaths.findPkexec() ?? 'pkexec';
        await runBoundedCommand(pkexec, ['pkill', '-TERM', '-x', coreName]);
      } catch (_) {}
      try {
        proc.kill(ProcessSignal.sigkill);
      } catch (_) {}
    }

    // процесс мёртв, а устройство ещё нет: поверх живого tun-keqdis следующая сессия падает
    const budgetMs = 6000;
    var waited = 0;
    while (waited < budgetMs && await _tunInterfaceExists()) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      waited += 250;
    }
    if (waited >= budgetMs) {
      AppLogger.instance.warn(
        'TUN interface $tunInterfaceName is still present '
        '${budgetMs ~/ 1000}s after the core was stopped.',
      );
    }
  }

  @override
  void emit(VpnState state) {
    if (!_stateCtrl.isClosed) _stateCtrl.add(state);
  }

  // счётчики API ядра, а не интерфейса: рукопожатия TCP отвечает локальный стек,
  // и пришло было бы и от мёртвого сервера
  @override
  Future<({int down, int up})?> sessionTrafficCounters() async {
    if (_mihomoProcess != null) {
      final api = MihomoApiSession();
      final port = api.port;
      return port == null ? null : queryClashTraffic(port, secret: api.secret);
    }
    final port = _xrayMetricsPort;
    return port == null ? null : queryXrayTraffic(port);
  }

  @override
  Future<void> pollTrafficStats(
    ConnectionMode mode, {
    bool force = false,
  }) async {
    if (!statsPollingEnabled && !force) return;
    if (_xrayProcess == null &&
        _mihomoProcess == null &&
        _rootXrayProcess == null) {
      return;
    }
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
        // в интерфейс ядро ОС пишет исходящее (tx) и читает ответы (rx)
        final c = await _queryTunCounters();
        if (c == null) {
          emitConnectedTelemetry(mode);
          return;
        }
        inOctets = c.rx;
        outOctets = c.tx;
      } else if (_xrayMetricsPort != null) {
        final t = await queryXrayTraffic(_xrayMetricsPort!);
        if (t == null) {
          emitConnectedTelemetry(mode);
          return;
        }
        inOctets = t.down;
        outOctets = t.up;
      } else {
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
      AppLogger.instance.debug('Linux getTrafficStats failed: $e');
    }
  }

  Future<({int rx, int tx})?> _queryTunCounters() async {
    try {
      final base = '/sys/class/net/$tunInterfaceName/statistics';
      final rx = int.parse(
        (await File('$base/rx_bytes').readAsString()).trim(),
      );
      final tx = int.parse(
        (await File('$base/tx_bytes').readAsString()).trim(),
      );
      return (rx: rx, tx: tx);
    } catch (_) {
      return null;
    }
  }
}

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';

import '../core/app_logger.dart';
import '../models/app_settings.dart';
import '../models/probe_results.dart';
import '../platform/platform_bootstrap.dart';
import '../models/ping_test_config.dart';
import '../models/server_item.dart';
import '../models/tun_settings.dart';
import '../services/vpn_engine.dart';
import '../services/windows_desktop_service.dart';
import '../tunnel/linux_tunnel_backend.dart';
import '../tunnel/macos_tunnel_backend.dart';
import '../tunnel/vpn_backend.dart';
import '../tunnel/windows_tunnel_backend.dart';
import '../utils/awg_profile.dart';
import '../utils/config_gen.dart';
import '../utils/custom_clash_config.dart';
import '../utils/custom_xray_config.dart';
import '../utils/desktop_tun.dart';
import '../utils/doh_lookup.dart';
import '../utils/hysteria_uri.dart';
import '../utils/mihomo_config_gen.dart';
import '../utils/multi_ping_config.dart';
import '../utils/off_ui_isolate.dart';
import '../utils/pooled.dart';
import '../utils/proxy_chain.dart';
import '../utils/vpn_core_support.dart';

enum PingType { tcp, url, speed, icmp }

typedef _ExitGroups = List<List<String?>>;

const _defaultExit = <List<String?>>[
  [null],
];

typedef _MultiCandidate = ({
  String probeId,
  ServerItem server,
  String? exitTag,
});

enum PingLatencyQuality { good, fair, poor }

const String kDefaultPingTestUrl =
    'https://connectivitycheck.gstatic.com/generate_204';

class _PingDns {
  _PingDns(this._lookup);

  static const maxConcurrent = 8;
  final Future<String?> Function(ServerItem) _lookup;
  final _byHost = <String, Future<String?>>{};
  final _waiters = Queue<Completer<void>>();
  int _active = 0;

  static String _unbracketAndTrimDots(String raw) =>
      PingService.unbracketHost(raw);

  Future<String?> resolve(ServerItem server) async {
    final host = _unbracketAndTrimDots(server.address);
    if (host.isEmpty || host == '0.0.0.0' || host == '::') return null;
    final key = host.toLowerCase();
    // готовый IP не занимает слот DNS: иначе пачка с IP ждёт восемь мёртвых доменов
    if (InternetAddress.tryParse(host) != null) {
      return _byHost.putIfAbsent(key, () async {
        try {
          final ip = await _lookup(server);
          return ip == '' ? null : ip;
        } catch (_) {
          return null;
        }
      });
    }
    return _byHost.putIfAbsent(key, () async {
      if (_active == maxConcurrent) {
        final gate = Completer<void>();
        _waiters.addLast(gate);
        await gate.future;
      } else {
        ++_active;
      }

      try {
        final ip = await _lookup(server);
        return ip == '' ? null : ip;
      } catch (_) {
        return null;
      } finally {
        if (_waiters.isEmpty) {
          --_active;
        } else {
          _waiters.removeFirst().complete();
        }
      }
    });
  }
}

class PingResult {
  final String serverId;
  final String serverName;
  final int? latencyMs;
  final bool success;
  final String error;
  final PingType pingType;

  const PingResult({
    required this.serverId,
    required this.serverName,
    this.latencyMs,
    required this.success,
    this.error = '',
    this.pingType = PingType.tcp,
  });

  @override
  String toString() => success
      ? 'PingResult($serverName: ${latencyMs}ms)'
      : 'PingResult($serverName: FAIL - $error)';
}

class PingService {
  @visibleForTesting
  static Future<List<InternetAddress>> Function(String host)? debugSystemLookup;

  static String unbracketHost(String raw) {
    var clean = raw.trim();
    while (clean.endsWith('.')) {
      clean = clean.substring(0, clean.length - 1);
    }
    if (clean.startsWith('[') && clean.endsWith(']') && clean.length >= 2) {
      clean = clean.substring(1, clean.length - 1).trim();
    }
    while (clean.endsWith('.')) {
      clean = clean.substring(0, clean.length - 1);
    }
    return clean;
  }

  static Future<InternetAddress?> _resolvePingTargetAddress(
    String rawHost, {
    String? resolvedServerIp,
    AppSettings? settings,
    int? localHttpProxyPort,
    bool disallowSystemDns = false,
    int timeoutSeconds = 5,
  }) async {
    final clean = unbracketHost(rawHost);
    if (clean.isEmpty ||
        clean.startsWith('-') ||
        clean == '0.0.0.0' ||
        clean == '::') {
      return null;
    }
    final literal = InternetAddress.tryParse(clean);
    if (literal != null) return literal;

    if (resolvedServerIp != null && resolvedServerIp.trim().isNotEmpty) {
      final pre = InternetAddress.tryParse(unbracketHost(resolvedServerIp));
      if (pre != null) return pre;
    }

    final noSysDns = disallowSystemDns || localHttpProxyPort != null;
    final dohIp = await DohLookup.resolveServerAddress(
      clean,
      settings: settings,
      localHttpProxyPort: localHttpProxyPort,
      allowDirectFallback: !noSysDns,
      systemLookup: noSysDns ? null : debugSystemLookup,
    );
    if (dohIp != null) {
      final parsed = InternetAddress.tryParse(unbracketHost(dohIp));
      if (parsed != null) return parsed;
    }
    if (noSysDns) return null;

    try {
      final lookup = debugSystemLookup;
      final list = lookup != null
          ? await lookup(clean)
          : await InternetAddress.lookup(
              clean,
            ).timeout(Duration(seconds: timeoutSeconds));
      return list.isEmpty ? null : list.first;
    } catch (_) {
      return null;
    }
  }

  static Future<PingResult> pingTcp(
    ServerItem server, {
    int timeoutSeconds = 5,
    String? resolvedServerIp,
    AppSettings? settings,
    int? localHttpProxyPort,
    bool disallowSystemDns = false,
  }) async {
    final protocol = server.protocol;
    // AmneziaWG не отвечает ни на tcp-коннект, ни на случайный udp, остаётся ICMP
    if (protocol == 'awg') {
      return _pingIcmp(
        server,
        timeoutSeconds: timeoutSeconds,
        resolvedServerIp: resolvedServerIp,
        settings: settings,
        localHttpProxyPort: localHttpProxyPort,
        disallowSystemDns: disallowSystemDns,
      );
    }
    if (protocol == 'hysteria' ||
        protocol == 'hysteria2' ||
        protocol == 'hy2' ||
        protocol == 'tuic') {
      return _pingHysteria(
        server,
        timeoutSeconds: timeoutSeconds,
        resolvedServerIp: resolvedServerIp,
        settings: settings,
        localHttpProxyPort: localHttpProxyPort,
        disallowSystemDns: disallowSystemDns,
      );
    }

    final host = unbracketHost(server.address);
    final port = server.port;

    if (host.isEmpty || host.startsWith('-') || port <= 0 || port > 65535) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: 'Invalid server address or port',
      );
    }

    final targetAddr = await _resolvePingTargetAddress(
      host,
      resolvedServerIp: resolvedServerIp,
      settings: settings,
      localHttpProxyPort: localHttpProxyPort,
      disallowSystemDns: disallowSystemDns,
      timeoutSeconds: timeoutSeconds,
    );
    if (targetAddr == null) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: 'DNS lookup failed',
      );
    }

    Socket? socket;
    try {
      final sw = Stopwatch()..start();
      socket = await Socket.connect(
        targetAddr,
        port,
        timeout: Duration(seconds: timeoutSeconds),
      );
      sw.stop();

      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        latencyMs: sw.elapsedMilliseconds,
        success: true,
      );
    } on SocketException catch (e) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: 'Connection failed: ${e.message}',
      );
    } on TimeoutException {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: 'Timeout (${timeoutSeconds}s)',
      );
    } catch (e) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: e.toString(),
      );
    } finally {
      try {
        socket?.destroy();
      } catch (_) {}
    }
  }

  static Future<PingResult> _pingIcmp(
    ServerItem server, {
    required int timeoutSeconds,
    String? resolvedServerIp,
    AppSettings? settings,
    int? localHttpProxyPort,
    bool disallowSystemDns = false,
  }) async {
    final host = unbracketHost(server.address);
    // host с минусом ping принял бы за флаг
    if (host.isEmpty || host.startsWith('-')) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: 'Invalid server address',
        pingType: PingType.icmp,
      );
    }
    final targetAddr = await _resolvePingTargetAddress(
      host,
      resolvedServerIp: resolvedServerIp,
      settings: settings,
      localHttpProxyPort: localHttpProxyPort,
      disallowSystemDns: disallowSystemDns,
      timeoutSeconds: timeoutSeconds,
    );
    if (targetAddr == null) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: 'DNS lookup failed',
        pingType: PingType.icmp,
      );
    }
    final targetIp = targetAddr.address;
    try {
      final timeoutMs = timeoutSeconds * 1000;
      final safeHost = RegExp(r'^[A-Za-z0-9._:\-]+$').hasMatch(targetIp);
      final sw = Stopwatch()..start();
      final ProcessResult result;
      if (Platform.isWindows && safeHost) {
        // chcp 65001: иначе на русской Windows вывод в OEM-кодировке, и мс не парсится
        result = await Process.run('cmd', [
          '/c',
          'chcp 65001>nul & ping -n 1 -w $timeoutMs $targetIp',
        ], stdoutEncoding: utf8).timeout(Duration(seconds: timeoutSeconds + 3));
      } else {
        // On macOS ping -W expects milliseconds, while Linux expects seconds.
        final args = Platform.isWindows
            ? ['-n', '1', '-w', '$timeoutMs', targetIp]
            : Platform.isMacOS
            ? ['-c', '1', '-W', '$timeoutMs', targetIp]
            : ['-c', '1', '-W', '$timeoutSeconds', targetIp];
        result = await Process.run(
          'ping',
          args,
        ).timeout(Duration(seconds: timeoutSeconds + 3));
      }
      sw.stop();
      final out = '${result.stdout}\n${result.stderr}';

      // вывод ping локализован: time=23ms, время=23мс, time=23.4 ms
      final timeMatch = RegExp(
        r'[=<]\s*([\d]+(?:[.,]\d+)?)\s*(?:ms|мс)',
        caseSensitive: false,
      ).firstMatch(out);
      final hasTtl = RegExp(
        r'ttl[=:]\s*\d+',
        caseSensitive: false,
      ).hasMatch(out);

      if (timeMatch != null || hasTtl) {
        final int ms;
        if (timeMatch != null) {
          ms = double.parse(timeMatch.group(1)!.replaceAll(',', '.')).round();
        } else {
          ms = sw.elapsedMilliseconds;
        }
        return PingResult(
          serverId: server.id,
          serverName: server.displayName,
          latencyMs: ms,
          success: true,
          pingType: PingType.icmp,
        );
      }
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: 'ICMP: no reply (server may block ping)',
        pingType: PingType.icmp,
      );
    } catch (e) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: e.toString(),
      );
    }
  }

  static Future<PingResult> _pingHysteria(
    ServerItem server, {
    required int timeoutSeconds,
    String? resolvedServerIp,
    AppSettings? settings,
    int? localHttpProxyPort,
    bool disallowSystemDns = false,
  }) async {
    final params = HysteriaLinkParams.fromConfig(server.config);
    if (params.hasSalamanderObfs) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: 'Hysteria2+obfs: use HTTP via proxy ping in Advanced settings',
      );
    }

    final host = unbracketHost(server.address);
    if (host.isEmpty ||
        host.startsWith('-') ||
        server.port <= 0 ||
        server.port > 65535) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: 'Invalid server address or port',
      );
    }

    final targetAddr = await _resolvePingTargetAddress(
      host,
      resolvedServerIp: resolvedServerIp,
      settings: settings,
      localHttpProxyPort: localHttpProxyPort,
      disallowSystemDns: disallowSystemDns,
      timeoutSeconds: timeoutSeconds,
    );
    if (targetAddr == null) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: 'DNS lookup failed',
      );
    }

    final udp = await _pingUdp(
      server,
      timeoutSeconds: timeoutSeconds,
      targetAddress: targetAddr,
    );
    if (udp.success) return udp;

    final tcp = await _pingTcpReachability(
      server,
      timeoutSeconds: timeoutSeconds,
      targetAddress: targetAddr,
    );
    if (tcp.success) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        latencyMs: tcp.latencyMs,
        success: true,
      );
    }

    return PingResult(
      serverId: server.id,
      serverName: server.displayName,
      success: false,
      error: udp.error.isNotEmpty ? udp.error : tcp.error,
    );
  }

  static Future<PingResult> _pingTcpReachability(
    ServerItem server, {
    required int timeoutSeconds,
    InternetAddress? targetAddress,
    String? resolvedServerIp,
    AppSettings? settings,
    int? localHttpProxyPort,
    bool disallowSystemDns = false,
  }) async {
    final host = unbracketHost(server.address);
    final port = server.port;
    if (host.isEmpty || host.startsWith('-') || port <= 0 || port > 65535) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: 'Invalid server address or port',
      );
    }
    final target =
        targetAddress ??
        await _resolvePingTargetAddress(
          host,
          resolvedServerIp: resolvedServerIp,
          settings: settings,
          localHttpProxyPort: localHttpProxyPort,
          disallowSystemDns: disallowSystemDns,
          timeoutSeconds: timeoutSeconds,
        );
    if (target == null) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: 'DNS lookup failed',
      );
    }

    Socket? socket;
    try {
      final sw = Stopwatch()..start();
      socket = await Socket.connect(
        target,
        port,
        timeout: Duration(seconds: timeoutSeconds),
      );
      sw.stop();
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        latencyMs: sw.elapsedMilliseconds,
        success: true,
      );
    } on SocketException catch (e) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: 'TCP: ${e.message}',
      );
    } on TimeoutException {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: 'TCP timeout (${timeoutSeconds}s)',
      );
    } catch (e) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: e.toString(),
      );
    } finally {
      try {
        socket?.destroy();
      } catch (_) {}
    }
  }

  static Future<PingResult> _pingUdp(
    ServerItem server, {
    required int timeoutSeconds,
    InternetAddress? targetAddress,
    String? resolvedServerIp,
    AppSettings? settings,
    int? localHttpProxyPort,
    bool disallowSystemDns = false,
  }) async {
    final host = unbracketHost(server.address);
    final port = server.port;
    if (host.isEmpty || host.startsWith('-') || port <= 0 || port > 65535) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: 'Invalid Endpoint',
      );
    }

    RawDatagramSocket? socket;
    try {
      final target =
          targetAddress ??
          await _resolvePingTargetAddress(
            host,
            resolvedServerIp: resolvedServerIp,
            settings: settings,
            localHttpProxyPort: localHttpProxyPort,
            disallowSystemDns: disallowSystemDns,
            timeoutSeconds: timeoutSeconds,
          );
      if (target == null) {
        return PingResult(
          serverId: server.id,
          serverName: server.displayName,
          success: false,
          error: 'DNS lookup failed',
        );
      }

      socket = await RawDatagramSocket.bind(
        target.type == InternetAddressType.IPv6
            ? InternetAddress.anyIPv6
            : InternetAddress.anyIPv4,
        0,
      );

      final sw = Stopwatch()..start();

      Uint8List payload;
      if (server.protocol == 'hysteria2' ||
          server.protocol == 'hy2' ||
          server.protocol == 'tuic') {
        // QUIC initial с выдуманной версией: сервер ответит version negotiation
        payload = Uint8List.fromList([
          0xc0, // long header
          0x12, 0x34, 0x56, 0x78, // dummy version
          0x08, // dcid len
          0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // dcid
          0x00, // scid len
        ]);
      } else if (server.protocol == 'awg') {
        payload = Uint8List(148);
        payload[0] = 1; // type: initiation
      } else {
        payload = Uint8List(32);
      }

      socket.send(payload, target, port);

      final completer = Completer<int?>();
      late final StreamSubscription<RawSocketEvent> sub;
      sub = socket.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = socket?.receive();
          if (dg != null && !completer.isCompleted) {
            sw.stop();
            completer.complete(sw.elapsedMilliseconds);
          }
        }
      });

      final ms = await completer.future.timeout(
        Duration(seconds: timeoutSeconds),
        onTimeout: () => null,
      );

      await sub.cancel();

      if (ms != null) {
        return PingResult(
          serverId: server.id,
          serverName: server.displayName,
          latencyMs: ms,
          success: true,
        );
      }
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: 'No UDP reply',
      );
    } catch (e) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: e.toString(),
      );
    } finally {
      socket?.close();
    }
  }

  static Future<PingResult> pingUrl(
    ServerItem server,
    AppSettings settings, {
    String testUrl = kDefaultPingTestUrl,
    int? timeoutSeconds,
    String? resolvedServerIp,
    int? localHttpProxyPort,
    bool disallowSystemDns = false,
    Set<String> templateServers = const {},
  }) async {
    final results = await pingUrlBatch(
      [server],
      settings,
      testUrl: testUrl,
      timeoutSeconds: timeoutSeconds ?? settings.pingTimeoutSeconds,
      localHttpProxyPort: localHttpProxyPort,
      disallowSystemDns: disallowSystemDns,
      templateServers: templateServers,
      resolvedIps: resolvedServerIp != null
          ? {server.id: resolvedServerIp}
          : null,
    );
    return results.first;
  }

  // каждый замер поднимает процесс с Go-рантаймом, 28 МБ у keqrnel и 19 у mihomo;
  // на телефоне больше шести держать негде
  static int get urlPingConcurrency => PlatformBootstrap.isDesktop ? 16 : 6;

  static int effectivePingConcurrency(AppSettings settings) =>
      settings.pingConcurrency > 0
      ? settings.pingConcurrency.clamp(
          AppSettings.minPingConcurrency,
          AppSettings.maxPingConcurrency,
        )
      : urlPingConcurrency;

  static ({int chunk, int batches}) _multiPingLimits(int workers) {
    final total = workers.clamp(
      AppSettings.minPingConcurrency,
      AppSettings.maxPingConcurrency,
    );
    if (total <= multiPingChunk) return (chunk: total, batches: 1);
    final batches = (total / multiPingChunk).ceil().clamp(1, multiPingBatches);
    final chunk = (total / batches).floor().clamp(1, multiPingChunk);
    return (chunk: chunk, batches: batches);
  }

  static Future<List<PingResult>> pingUrlBatch(
    List<ServerItem> servers,
    AppSettings settings, {
    String testUrl = kDefaultPingTestUrl,
    int? timeoutSeconds,
    Map<String, String>? resolvedIps,
    Future<String?> Function(ServerItem server)? resolveServerIp,
    int? localHttpProxyPort,
    bool disallowSystemDns = false,
    void Function(PingResult)? onResult,
    int? concurrency,
    Set<String> templateServers = const {},
  }) async {
    if (servers.isEmpty) return [];
    final effectiveTimeout = timeoutSeconds ?? settings.pingTimeoutSeconds;
    final workers = concurrency ?? effectivePingConcurrency(settings);
    final customPool = concurrency != null || settings.pingConcurrency > 0;
    final limits = customPool
        ? _multiPingLimits(workers)
        : (chunk: multiPingChunk, batches: multiPingBatches);

    final dns = resolvedIps == null
        ? _PingDns(
            resolveServerIp ??
                (server) => DohLookup.resolveServerAddress(
                  server.address,
                  settings: settings,
                  localHttpProxyPort: localHttpProxyPort,
                  allowDirectFallback:
                      !disallowSystemDns && localHttpProxyPort == null,
                ),
          )
        : null;
    Future<String?> ipFor(ServerItem server) async {
      if (dns != null) return dns.resolve(server);
      return resolvedIps?[server.id];
    }

    final takenPorts = <int>{};
    final outboundInterface = await _tunBypassInterface(settings);

    if (multiPingSupported) {
      final planInput = (
        items: [
          for (final s in servers)
            (
              id: s.id,
              config: s.config,
              viaTemplate: templateServers.contains(s.id),
              pinnedExitTag: s.pinnedExitTag,
            ),
        ],
        settings: settings,
        mihomoAvailable: mihomoShipsHere,
      );
      final planned = servers.length >= 12
          ? await OffUiIsolate.run(
              _planMultiPingBatchSync,
              planInput,
              debugName: 'planMultiPingBatch',
            )
          : _planMultiPingBatchSync(planInput);
      final byCore = <VpnBackend, List<ServerItem>>{};
      final singles = <ServerItem>[];
      final exitsById = <String, _ExitGroups>{};
      for (var i = 0; i < servers.length; i++) {
        final server = servers[i];
        final item = planned[i];
        exitsById[server.id] = item.exits;
        if (item.mergeable) {
          byCore.putIfAbsent(item.core, () => []).add(server);
        } else {
          singles.add(server);
        }
      }
      if (byCore.values.any((group) => group.length > 1)) {
        final results = <String, PingResult>{};
        final batches = <({VpnBackend core, List<ServerItem> chunk})>[];
        for (final entry in byCore.entries) {
          final group = entry.value;
          if (group.length == 1) {
            singles.addAll(group);
            continue;
          }
          for (final chunk in _chunked(group, limits.chunk)) {
            batches.add((core: entry.key, chunk: chunk));
          }
        }
        final measured = await mapPooled(batches, limits.batches, (
          batch,
        ) async {
          final ips = await Future.wait(batch.chunk.map(ipFor));
          return _pingUrlMulti(
            batch.chunk,
            settings,
            core: batch.core,
            testUrl: testUrl,
            timeoutMs: effectiveTimeout * 1000,
            ips: {
              for (var i = 0; i < ips.length; ++i) batch.chunk[i].id: ?ips[i],
            },
            takenPorts: takenPorts,
            outboundInterface: outboundInterface,
            onResult: onResult,
            templateServers: templateServers,
            precomputedExits: exitsById,
            chunkSize: limits.chunk,
          );
        });
        for (final list in measured) {
          for (final result in list) {
            results[result.serverId] = result;
          }
        }
        final rest = await mapPooled(singles, workers, (server) async {
          final result = await _pingUrlSingle(
            server,
            settings,
            testUrl: testUrl,
            timeoutMs: effectiveTimeout * 1000,
            resolvedIp: await ipFor(server),
            takenPorts: takenPorts,
            outboundInterface: outboundInterface,
            viaTemplate: templateServers.contains(server.id),
          );
          onResult?.call(result);
          return result;
        });
        for (final result in rest) {
          results[result.serverId] = result;
        }
        return [
          for (final server in servers)
            results[server.id] ??
                PingResult(
                  serverId: server.id,
                  serverName: server.displayName,
                  success: false,
                  error: 'no result',
                  pingType: PingType.url,
                ),
        ];
      }
    }

    return mapPooled(servers, workers, (server) async {
      final result = await _pingUrlSingle(
        server,
        settings,
        testUrl: testUrl,
        timeoutMs: effectiveTimeout * 1000,
        resolvedIp: await ipFor(server),
        takenPorts: takenPorts,
        outboundInterface: outboundInterface,
        viaTemplate: templateServers.contains(server.id),
      );
      onResult?.call(result);
      return result;
    });
  }

  @visibleForTesting
  static bool? debugMultiPingSupported;

  @visibleForTesting
  static VpnEngine? debugEngine;

  static VpnEngine get _engine => debugEngine ?? VpnEngine();

  static bool get multiPingSupported =>
      debugMultiPingSupported ??
      (Platform.isAndroid ||
          Platform.isWindows ||
          Platform.isLinux ||
          Platform.isMacOS);

  static const multiPingChunk = 10;

  static const multiPingBatches = 3;

  static bool mergeableForMultiPing(String serverConfig) =>
      switch (detectServerFormat(serverConfig)) {
        ServerFormat.unknown => false,
        ServerFormat.clashYaml =>
          CustomClashConfig.tryParse(
                serverConfig.trim(),
              )?.routeNodes(MihomoConfigGen.proxyName) !=
              null,
        _ => true,
      };

  static List<String?> _pingExitCandidates(
    VpnBackend core,
    String serverConfig, {
    int? maxCandidates = 6,
    String? pinnedExitTag,
  }) {
    if (core != VpnBackend.xray ||
        !CustomXrayConfig.looksLikeJson(serverConfig)) {
      return const <String?>[null];
    }
    final custom = CustomXrayConfig.tryParse(serverConfig.trim());
    if (custom == null) return const <String?>[null];
    final pinned = pinnedExitTag?.trim() ?? '';
    if (pinned.isNotEmpty && custom.proxyOutboundTags.contains(pinned)) {
      return [pinned];
    }
    final tags = custom.pingExitTags(maxCandidates: maxCandidates);
    return tags.isEmpty ? const <String?>[null] : tags;
  }

  static Iterable<List<T>> _chunked<T>(List<T> items, int size) sync* {
    for (var i = 0; i < items.length; i += size) {
      yield items.sublist(i, (i + size).clamp(0, items.length));
    }
  }

  static List<({bool mergeable, VpnBackend core, _ExitGroups exits})>
  _planMultiPingBatchSync(
    ({
      List<
        ({String id, String config, bool viaTemplate, String? pinnedExitTag})
      >
      items,
      AppSettings settings,
      bool mihomoAvailable,
    })
    input,
  ) => [
    for (final item in input.items)
      _planMultiPingOne(
        item.config,
        input.settings,
        viaTemplate: item.viaTemplate,
        mihomoAvailable: input.mihomoAvailable,
        pinnedExitTag: item.pinnedExitTag,
      ),
  ];

  static ({bool mergeable, VpnBackend core, _ExitGroups exits})
  _planMultiPingOne(
    String serverConfig,
    AppSettings settings, {
    required bool viaTemplate,
    required bool mihomoAvailable,
    String? pinnedExitTag,
  }) {
    final trimmed = serverConfig.trim();
    VpnBackend coreOf(String raw) {
      if (viaTemplate) return VpnBackend.mihomo;
      final choice = resolveVpnBackend(
        config: raw,
        preference: settings.vpnCore,
        mihomoAvailable: mihomoAvailable,
      );
      return choice.backend == VpnBackend.mihomo
          ? VpnBackend.mihomo
          : VpnBackend.xray;
    }

    if (trimmed.isEmpty) {
      return (
        mergeable: false,
        core: viaTemplate ? VpnBackend.mihomo : VpnBackend.xray,
        exits: _defaultExit,
      );
    }
    if (ProxyChainConfig.looksLikeChain(trimmed) ||
        AwgProfile.isAwgConfig(trimmed) ||
        (!trimmed.startsWith('{') &&
            !CustomClashConfig.looksLikeClash(trimmed)) ||
        (!trimmed.startsWith('{') &&
            detectServerFormat(trimmed) == ServerFormat.link)) {
      return (
        mergeable: detectServerFormat(trimmed) != ServerFormat.unknown,
        core: coreOf(trimmed),
        exits: _defaultExit,
      );
    }
    if (CustomClashConfig.looksLikeClash(trimmed)) {
      final clash = CustomClashConfig.tryParse(trimmed);
      if (clash != null) {
        return (
          mergeable: clash.routeNodes(MihomoConfigGen.proxyName) != null,
          core: VpnBackend.mihomo,
          exits: _defaultExit,
        );
      }
    }
    if (CustomXrayConfig.looksLikeJson(trimmed)) {
      final custom = CustomXrayConfig.tryParse(trimmed);
      if (custom != null) {
        final core = viaTemplate ? VpnBackend.mihomo : VpnBackend.xray;
        final pinned = pinnedExitTag?.trim() ?? '';
        final _ExitGroups exits;
        if (core != VpnBackend.xray) {
          exits = _defaultExit;
        } else if (pinned.isNotEmpty &&
            custom.proxyOutboundTags.contains(pinned)) {
          exits = [
            [pinned],
          ];
        } else {
          final groups = custom.pingExitGroups(
            maxCandidates: settings.pingBalancerDepth,
          );
          exits = groups.isEmpty ? _defaultExit : groups;
        }
        return (mergeable: true, core: core, exits: exits);
      }
    }
    return (mergeable: false, core: coreOf(trimmed), exits: _defaultExit);
  }

  static Future<List<PingResult>> _pingUrlMulti(
    List<ServerItem> servers,
    AppSettings settings, {
    required VpnBackend core,
    required String testUrl,
    required int timeoutMs,
    required Map<String, String> ips,
    required Set<int> takenPorts,
    required String? outboundInterface,
    void Function(PingResult)? onResult,
    Set<String> templateServers = const {},
    required Map<String, _ExitGroups> precomputedExits,
    int chunkSize = multiPingChunk,
  }) async {
    if (servers.isEmpty) return [];
    if (servers.length == 1) {
      final result = await _pingUrlSingle(
        servers.first,
        settings,
        testUrl: testUrl,
        timeoutMs: timeoutMs,
        resolvedIp: ips[servers.first.id],
        takenPorts: takenPorts,
        outboundInterface: outboundInterface,
        viaTemplate: templateServers.contains(servers.first.id),
      );
      onResult?.call(result);
      return [result];
    }

    bool hasMore(String id) {
      final groups = precomputedExits[id]!;
      return groups.length > 1 || groups.first.length > 1;
    }

    final pass1 = <_MultiCandidate>[
      for (final s in servers)
        (
          probeId: s.id,
          server: s,
          exitTag: precomputedExits[s.id]!.first.first,
        ),
    ];
    final pass1Results = await _runMultiCandidates(
      pass1,
      settings,
      core: core,
      testUrl: testUrl,
      timeoutMs: timeoutMs,
      ips: ips,
      takenPorts: takenPorts,
      outboundInterface: outboundInterface,
      onResult: onResult,
      emitImmediate: (c, r) => r.success || !hasMore(c.server.id),
      perBatchConcurrency: chunkSize,
    );

    final finalByServer = <String, PingResult>{
      for (final s in servers) s.id: ?pass1Results[s.id],
    };

    final pending = <String, Queue<List<_MultiCandidate>>>{};
    for (final s in servers) {
      if (!hasMore(s.id) || finalByServer[s.id]?.success == true) continue;
      final groups = precomputedExits[s.id]!;
      var index = 1;
      pending[s.id] = Queue.of([
        for (final (i, group) in groups.indexed)
          if (i > 0 || group.length > 1)
            [
              for (final tag in group.skip(i == 0 ? 1 : 0))
                (probeId: '${s.id}#${index++}', server: s, exitTag: tag),
            ],
      ]);
    }
    while (pending.isNotEmpty) {
      final candidates = [
        for (final groups in pending.values) ...groups.removeFirst(),
      ];
      final results = <String, PingResult>{};
      for (final chunk in _chunked(candidates, chunkSize)) {
        results.addAll(
          await _runMultiCandidates(
            chunk,
            settings,
            core: core,
            testUrl: testUrl,
            timeoutMs: timeoutMs,
            ips: ips,
            takenPorts: takenPorts,
            outboundInterface: outboundInterface,
            perBatchConcurrency: chunkSize,
          ),
        );
      }
      // порядок как у одиночной проверки, независимо от того, кто ответил раньше
      for (final candidate in candidates) {
        final id = candidate.server.id;
        final result = results[candidate.probeId];
        if (result == null || !result.success || !pending.containsKey(id)) {
          continue;
        }
        pending.remove(id);
        finalByServer[id] = result;
        onResult?.call(result);
      }
      pending.removeWhere((id, groups) {
        if (groups.isNotEmpty) return false;
        final failure = finalByServer[id];
        if (failure != null) onResult?.call(failure);
        return true;
      });
    }

    return [
      for (final s in servers)
        finalByServer[s.id] ??
            PingResult(
              serverId: s.id,
              serverName: s.displayName,
              success: false,
              error: 'no result',
              pingType: PingType.url,
            ),
    ];
  }

  // ядро не говорит, какой аутбаунд ему не понравился, поэтому делим пополам
  static Future<Map<String, PingResult>> _runMultiCandidates(
    List<_MultiCandidate> candidates,
    AppSettings settings, {
    required VpnBackend core,
    required String testUrl,
    required int timeoutMs,
    required Map<String, String> ips,
    required Set<int> takenPorts,
    required String? outboundInterface,
    void Function(PingResult)? onResult,
    bool Function(_MultiCandidate, PingResult)? emitImmediate,
    void Function(String exitTag, PingResult result)? onExitResult,
    int? perBatchConcurrency,
  }) async {
    if (candidates.isEmpty) return const {};
    if (candidates.length == 1) {
      final only = candidates.single;
      final result = await _pingUrlSingleCandidate(
        only.server,
        settings,
        core: core,
        testUrl: testUrl,
        timeoutMs: timeoutMs,
        resolvedIp: ips[only.server.id],
        takenPorts: takenPorts,
        outboundInterface: outboundInterface,
        customOutboundTag: only.exitTag,
      );
      if (emitImmediate != null && emitImmediate(only, result)) {
        onResult?.call(result);
      }
      if (only.exitTag != null) onExitResult?.call(only.exitTag!, result);
      return {only.probeId: result};
    }

    final slots =
        <
          ({
            String probeId,
            String config,
            String? exitTag,
            String? resolvedIp,
            int port,
          })
        >[];
    for (final candidate in candidates) {
      final port = await _freePort(avoid: takenPorts);
      takenPorts.add(port);
      slots.add((
        probeId: candidate.probeId,
        config: candidate.server.config,
        exitTag: candidate.exitTag,
        resolvedIp: ips[candidate.server.id],
        port: port,
      ));
    }

    final batchInput = (
      slots: slots,
      settings: settings,
      core: core,
      outboundInterface: outboundInterface,
      httpInbound: !Platform.isAndroid,
    );
    final built = slots.length >= 4
        ? await OffUiIsolate.run(
            _buildMultiPingBatchSync,
            batchInput,
            debugName: 'buildMultiPingBatch',
          )
        : _buildMultiPingBatchSync(batchInput);

    final measured = <_MultiCandidate>[];
    final out = <String, PingResult>{};
    for (var i = 0; i < candidates.length; i++) {
      final candidate = candidates[i];
      final err = built.errorsByIndex[i];
      if (err == null) {
        measured.add(candidate);
      } else {
        final server = candidate.server;
        final result = PingResult(
          serverId: server.id,
          serverName: server.displayName,
          success: false,
          error: err,
          pingType: PingType.url,
        );
        if (emitImmediate != null && emitImmediate(candidate, result)) {
          onResult?.call(result);
        }
        out[candidate.probeId] = result;
      }
    }
    if (built.probes.isEmpty) return out;

    final byProbeId = {for (final c in measured) c.probeId: c};
    PingResult toResult(
      ServerItem server,
      bool success,
      int? latencyMs,
      String error,
    ) => PingResult(
      serverId: server.id,
      serverName: server.displayName,
      latencyMs: latencyMs,
      success: success,
      error: error,
      pingType: PingType.url,
    );
    final reported = <String>{};
    final exitReported = <String>{};

    List<ServerUrlTestResult>? raw;
    if (built.mergedConfig != null) {
      try {
        raw = await _engine.xrayUrlTestMulti(
          config: built.mergedConfig!,
          probes: built.probes,
          core: core,
          testUrl: testUrl,
          timeoutMs: timeoutMs,
          keepAlive: settings.pingKeepAlive,
          concurrency: perBatchConcurrency ?? 16,
          onEach:
              (onResult == null || emitImmediate == null) &&
                  onExitResult == null
              ? null
              : (item) {
                  final candidate = byProbeId[item.id];
                  if (candidate == null) return;
                  final result = toResult(
                    candidate.server,
                    item.success,
                    item.latencyMs,
                    item.error,
                  );
                  if (onExitResult != null &&
                      candidate.exitTag != null &&
                      exitReported.add(item.id)) {
                    onExitResult(candidate.exitTag!, result);
                  }
                  if (onResult == null || emitImmediate == null) return;
                  if (!emitImmediate(candidate, result)) return;
                  if (!reported.add(item.id)) return;
                  onResult(result);
                },
        );
      } catch (e) {
        AppLogger.instance.debug(
          'Multi-ping batch failed, splitting',
          error: e,
        );
        raw = null;
      }
    } else if (built.mergeError != null) {
      AppLogger.instance.debug(
        'Multi-ping batch merge failed, splitting',
        error: built.mergeError,
      );
    }

    if (raw == null || raw.length != built.probes.length) {
      final half = measured.length ~/ 2;
      final left = await _runMultiCandidates(
        measured.sublist(0, half),
        settings,
        core: core,
        testUrl: testUrl,
        timeoutMs: timeoutMs,
        ips: ips,
        takenPorts: takenPorts,
        outboundInterface: outboundInterface,
        onResult: onResult,
        emitImmediate: emitImmediate,
        onExitResult: onExitResult,
        perBatchConcurrency: perBatchConcurrency,
      );
      final right = await _runMultiCandidates(
        measured.sublist(half),
        settings,
        core: core,
        testUrl: testUrl,
        timeoutMs: timeoutMs,
        ips: ips,
        takenPorts: takenPorts,
        outboundInterface: outboundInterface,
        onResult: onResult,
        emitImmediate: emitImmediate,
        onExitResult: onExitResult,
        perBatchConcurrency: perBatchConcurrency,
      );
      return {...out, ...left, ...right};
    }

    for (final item in raw) {
      final candidate = byProbeId[item.id];
      if (candidate == null) continue;
      final result = toResult(
        candidate.server,
        item.success,
        item.latencyMs,
        item.error,
      );
      if (onExitResult != null &&
          candidate.exitTag != null &&
          exitReported.add(item.id)) {
        onExitResult(candidate.exitTag!, result);
      }
      if (onResult != null &&
          emitImmediate != null &&
          emitImmediate(candidate, result) &&
          !reported.contains(item.id)) {
        reported.add(item.id);
        onResult(result);
      }
      out[item.id] = result;
    }
    return out;
  }

  // сервер, взятый шаблоном подписки, подключение исполнит на mihomo: мерить тем же ядром
  static VpnBackend pingCoreFor(
    String serverConfig,
    AppSettings settings, {
    bool viaTemplate = false,
  }) {
    if (viaTemplate) return VpnBackend.mihomo;
    final choice = resolveVpnBackend(
      config: serverConfig,
      preference: settings.vpnCore,
      mihomoAvailable: mihomoShipsHere,
    );
    return choice.backend == VpnBackend.mihomo
        ? VpnBackend.mihomo
        : VpnBackend.xray;
  }

  static ({
    List<(String, int)> probes,
    Map<int, String> errorsByIndex,
    String? mergedConfig,
    String? mergeError,
  })
  _buildMultiPingBatchSync(
    ({
      List<
        ({
          String probeId,
          String config,
          String? exitTag,
          String? resolvedIp,
          int port,
        })
      >
      slots,
      AppSettings settings,
      VpnBackend core,
      String? outboundInterface,
      bool httpInbound,
    })
    input,
  ) {
    final probes = <PingProbe>[];
    final errorsByIndex = <int, String>{};
    for (var i = 0; i < input.slots.length; i++) {
      final slot = input.slots[i];
      try {
        final configJson = input.core == VpnBackend.mihomo
            ? MihomoConfigGen.generatePingConfig(
                slot.config,
                input.settings,
                socksPort: slot.port,
                resolvedServerIp: slot.resolvedIp,
                httpInbound: input.httpInbound,
                outboundInterface: input.outboundInterface,
              )
            : ConfigGeneratorV2.generatePingConfig(
                slot.config,
                input.settings,
                socksPort: slot.port,
                resolvedServerIp: slot.resolvedIp,
                httpInbound: input.httpInbound,
                outboundInterface: input.outboundInterface,
                customOutboundTag: slot.exitTag,
              );
        probes.add((id: slot.probeId, configJson: configJson, port: slot.port));
      } catch (e) {
        errorsByIndex[i] = e.toString();
      }
    }
    if (probes.isEmpty) {
      return (
        probes: const [],
        errorsByIndex: errorsByIndex,
        mergedConfig: null,
        mergeError: null,
      );
    }
    String? mergedConfig;
    String? mergeError;
    try {
      mergedConfig = input.core == VpnBackend.mihomo
          ? MultiPingConfig.mergeMihomo(
              probes,
              httpListeners: input.httpInbound,
            )
          : MultiPingConfig.mergeXray(probes);
    } catch (e) {
      mergeError = e.toString();
    }
    return (
      probes: [for (final probe in probes) (probe.id, probe.port)],
      errorsByIndex: errorsByIndex,
      mergedConfig: mergedConfig,
      mergeError: mergeError,
    );
  }

  static String _pingConfigFor(
    VpnBackend core,
    String serverConfig,
    AppSettings settings, {
    required int socksPort,
    String? resolvedServerIp,
    required String? outboundInterface,
    String? customOutboundTag,
  }) => core == VpnBackend.mihomo
      ? MihomoConfigGen.generatePingConfig(
          serverConfig,
          settings,
          socksPort: socksPort,
          resolvedServerIp: resolvedServerIp,
          httpInbound: !Platform.isAndroid,
          outboundInterface: outboundInterface,
        )
      : ConfigGeneratorV2.generatePingConfig(
          serverConfig,
          settings,
          socksPort: socksPort,
          resolvedServerIp: resolvedServerIp,
          httpInbound: !Platform.isAndroid,
          outboundInterface: outboundInterface,
          customOutboundTag: customOutboundTag,
        );

  // в TUN туннель нюхает SNI раньше правила своих процессов и подменяет адрес REALITY на маску, и замер сервера
  // с маской store.teamfortress.com уходил к Valve; выходим той сетью, что ядро туннеля
  static Future<String?> _tunBypassInterface(AppSettings settings) async {
    if (!settings.tun.autoRoute) return null;
    if (Platform.isLinux) return _linuxTunBypassInterface();
    if (Platform.isMacOS) return _macosTunBypassInterface();
    if (!Platform.isWindows) return null;
    final backend = WindowsTunnelBackend.activeInstance;
    if (backend == null || backend.activeMode != ConnectionMode.tun) {
      return null;
    }
    final cores = backend.activeCorePids;
    if (cores.isEmpty) return null;
    int? tunIndex;
    try {
      for (final iface in await NetworkInterface.list()) {
        if (iface.name == kTunInterfaceName ||
            iface.addresses.any((a) => a.address == kTunInterfaceAddress)) {
          tunIndex = iface.index;
          break;
        }
      }
    } catch (e) {
      AppLogger.instance.debug(
        'Network interfaces not listed for TUN ping',
        error: e,
      );
    }
    if (tunIndex == null) return null;
    return WindowsDesktopService.tunBypassInterface(
      tunIndex: tunIndex,
      mihomoRule: cores.containsKey('mihomo'),
    );
  }

  @visibleForTesting
  static bool linuxKernelSupportsUnprivilegedBindToDevice(String osRelease) {
    final m = RegExp(r'^(\d+)\.(\d+)').firstMatch(osRelease.trim());
    if (m == null) return false;
    final major = int.tryParse(m.group(1)!) ?? 0;
    final minor = int.tryParse(m.group(2)!) ?? 0;
    return major > 5 || (major == 5 && minor >= 7);
  }

  static bool _isVirtualOrTunInterface(String name) {
    final lower = name.trim().toLowerCase();
    return lower.isEmpty ||
        lower == 'lo' ||
        lower.startsWith('lo') ||
        lower.startsWith('tun') ||
        lower.startsWith('keq') ||
        lower.startsWith('utun') ||
        lower.startsWith('wg');
  }

  @visibleForTesting
  static String? parseLinuxDefaultRouteInterface(
    String ipv4Route, {
    String ipv6Route = '',
  }) {
    String? bestIface;
    int? bestMetric;
    for (final raw in ipv4Route.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final cols = line.split(RegExp(r'\s+'));
      if (cols.length < 8) continue;
      final iface = cols[0];
      if (_isVirtualOrTunInterface(iface)) continue;
      if (cols[1] != '00000000' || cols[7] != '00000000') continue;
      final flags = int.tryParse(cols[3], radix: 16) ?? 0;
      if ((flags & 0x1) == 0 || (flags & 0x200) != 0) continue;
      final metric = int.tryParse(cols[6]) ?? 0;
      if (bestMetric == null || metric < bestMetric) {
        bestMetric = metric;
        bestIface = iface;
      }
    }
    if (bestIface != null) return bestIface;

    for (final raw in ipv6Route.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final cols = line.split(RegExp(r'\s+'));
      if (cols.length < 10) continue;
      final iface = cols[9];
      if (_isVirtualOrTunInterface(iface)) continue;
      if (cols[0] != '00000000000000000000000000000000' ||
          cols[1] != '00' ||
          cols[3] != '00') {
        continue;
      }
      final flags = int.tryParse(cols[8], radix: 16) ?? 0;
      if ((flags & 0x1) == 0 || (flags & 0x200) != 0) continue;
      final metric = int.tryParse(cols[5], radix: 16) ?? 0x7fffffff;
      if (bestMetric == null || metric < bestMetric) {
        bestMetric = metric;
        bestIface = iface;
      }
    }
    return bestIface;
  }

  static Future<String?> _linuxTunBypassInterface() async {
    final backend = LinuxTunnelBackend.activeInstance;
    if (backend == null ||
        backend.activeMode != ConnectionMode.tun ||
        backend.activeCorePids.isEmpty) {
      return null;
    }
    try {
      final release = await File('/proc/sys/kernel/osrelease').readAsString();
      if (!linuxKernelSupportsUnprivilegedBindToDevice(release)) return null;
      final v4File = File('/proc/net/route');
      final v6File = File('/proc/net/ipv6_route');
      final v4Text = v4File.existsSync() ? await v4File.readAsString() : '';
      final v6Text = v6File.existsSync() ? await v6File.readAsString() : '';
      final name = parseLinuxDefaultRouteInterface(v4Text, ipv6Route: v6Text);
      if (name == null) return null;
      final interfaces = await NetworkInterface.list();
      return interfaces.any((i) => i.name == name) ? name : null;
    } catch (e) {
      AppLogger.instance.debug('Linux default route lookup failed: $e');
      return null;
    }
  }

  // на macOS ядра ставят маршруты /1..8, а default в таблице остаётся на физическом интерфейсе
  static Future<String?> _macosTunBypassInterface() async {
    final backend = MacosTunnelBackend.activeInstance;
    if (backend == null ||
        backend.activeMode != ConnectionMode.tun ||
        backend.activeCorePids.isEmpty) {
      return null;
    }
    try {
      final res = await Process.run('/sbin/route', const [
        '-n',
        'get',
        'default',
      ]).timeout(const Duration(seconds: 2));
      if (res.exitCode != 0) return null;
      final name = parseDarwinDefaultRouteInterface('${res.stdout}');
      if (name == null) return null;
      final interfaces = await NetworkInterface.list();
      return interfaces.any((i) => i.name == name) ? name : null;
    } catch (e) {
      AppLogger.instance.debug('macOS default route lookup failed: $e');
      return null;
    }
  }

  @visibleForTesting
  static String? parseDarwinDefaultRouteInterface(
    String routeOutput, {
    String tunInterface = kMacosTunInterfaceName,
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

  static Future<PingResult> _pingUrlSingle(
    ServerItem server,
    AppSettings settings, {
    required String testUrl,
    required int timeoutMs,
    String? resolvedIp,
    Set<int>? takenPorts,
    required String? outboundInterface,
    bool viaTemplate = false,
  }) async {
    final core = pingCoreFor(server.config, settings, viaTemplate: viaTemplate);
    final candidates = _pingExitCandidates(
      core,
      server.config,
      maxCandidates: settings.pingBalancerDepth,
      pinnedExitTag: server.pinnedExitTag,
    );
    PingResult? firstFailure;
    for (final exitTag in candidates) {
      final r = await _pingUrlSingleCandidate(
        server,
        settings,
        core: core,
        testUrl: testUrl,
        timeoutMs: timeoutMs,
        resolvedIp: resolvedIp,
        takenPorts: takenPorts,
        outboundInterface: outboundInterface,
        customOutboundTag: exitTag,
      );
      if (r.success) return r;
      firstFailure ??= r;
    }
    return firstFailure!;
  }

  static Future<Map<String, PingResult>> probeCustomXrayExits(
    ServerItem server,
    List<String> exitTags,
    AppSettings settings, {
    String? testUrl,
    int? timeoutSeconds,
    int? concurrency,
    int? localHttpProxyPort,
    bool disallowSystemDns = false,
    bool Function()? isCancelled,
    void Function(String exitTag, PingResult result)? onEach,
  }) async {
    final unique = <String>[];
    for (final raw in exitTags) {
      final tag = raw.trim();
      if (tag.isNotEmpty && !unique.contains(tag)) unique.add(tag);
    }
    if (unique.isEmpty || isCancelled?.call() == true) return const {};

    final url = testUrl ?? testUrlFromSettings(settings);
    final timeoutMs = (timeoutSeconds ?? settings.pingTimeoutSeconds) * 1000;
    final workers = concurrency ?? effectivePingConcurrency(settings);
    final limits = _multiPingLimits(workers);
    final noSysDns = disallowSystemDns || localHttpProxyPort != null;
    final resolvedIp = await DohLookup.resolveServerAddress(
      server.address,
      settings: settings,
      localHttpProxyPort: localHttpProxyPort,
      allowDirectFallback: !noSysDns,
    );
    if (isCancelled?.call() == true) return const {};

    final takenPorts = <int>{};
    final outboundInterface = await _tunBypassInterface(settings);
    final ips = {server.id: ?resolvedIp};
    final out = <String, PingResult>{};
    void emit(String tag, PingResult result) {
      out[tag] = result;
      if (isCancelled?.call() != true) onEach?.call(tag, result);
    }

    if (multiPingSupported && unique.length > 1) {
      final candidates = [
        for (var i = 0; i < unique.length; i++)
          (probeId: '${server.id}#$i', server: server, exitTag: unique[i]),
      ];
      final chunks = _chunked(candidates, limits.chunk).toList();
      await mapPooled(chunks, limits.batches, (chunk) async {
        if (isCancelled?.call() == true) return const <String, PingResult>{};
        return _runMultiCandidates(
          chunk,
          settings,
          core: VpnBackend.xray,
          testUrl: url,
          timeoutMs: timeoutMs,
          ips: ips,
          takenPorts: takenPorts,
          outboundInterface: outboundInterface,
          onExitResult: emit,
          perBatchConcurrency: limits.chunk,
        );
      });
      return out;
    }

    await mapPooled(unique, workers, (tag) async {
      if (isCancelled?.call() == true) return null;
      final result = await _pingUrlSingleCandidate(
        server,
        settings,
        core: VpnBackend.xray,
        testUrl: url,
        timeoutMs: timeoutMs,
        resolvedIp: resolvedIp,
        takenPorts: takenPorts,
        outboundInterface: outboundInterface,
        customOutboundTag: tag,
      );
      emit(tag, result);
      return result;
    });
    return out;
  }

  static Future<PingResult> _pingUrlSingleCandidate(
    ServerItem server,
    AppSettings settings, {
    required VpnBackend core,
    required String testUrl,
    required int timeoutMs,
    String? resolvedIp,
    Set<int>? takenPorts,
    required String? outboundInterface,
    String? customOutboundTag,
  }) async {
    // порт на каждый замер: с общим проба уходила в чужое ядро и мерила не тот сервер
    final socksPort = await _freePort(avoid: takenPorts);
    // внутри try: исключение генератора иначе роняло бы всю пачку
    try {
      final config = _pingConfigFor(
        core,
        server.config,
        settings,
        socksPort: socksPort,
        resolvedServerIp: resolvedIp,
        outboundInterface: outboundInterface,
        customOutboundTag: customOutboundTag,
      );
      final raw = await _engine.xrayUrlTest(
        xrayConfig: config,
        socksPort: socksPort,
        core: core,
        testUrl: testUrl,
        timeoutMs: timeoutMs,
        keepAlive: settings.pingKeepAlive,
      );
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        latencyMs: raw.latencyMs,
        success: raw.success,
        error: raw.error,
        pingType: PingType.url,
      );
    } catch (e) {
      return PingResult(
        serverId: server.id,
        serverName: server.displayName,
        success: false,
        error: e.toString(),
        pingType: PingType.url,
      );
    }
  }

  // У имени только AAAA, ответ придёт, лишь если выход сервера ходит по IPv6. Замер всегда идёт по https, а
  // ipv6.msftconnecttest.com его не держит: 20.11 через два сервера с IPv6 он молчал, а этот отвечал 204
  static const ipv6ProbeUrl = 'https://ipv6.google.com/generate_204';

  static const ipv6ProbeMaxAge = Duration(hours: 24);

  // проверяют только при IPv6 через VPN и только живые: упавший замер не говорит ничего про IPv6
  static List<ServerItem> dueForIpv6Probe(
    Iterable<ServerItem> servers,
    Iterable<PingResult> results,
    AppSettings settings,
    DateTime now,
  ) {
    if (settings.tun.ipv6 != TunSettings.ipv6Vpn) return const [];
    final alive = {
      for (final r in results)
        if (r.success) r.serverId,
    };
    return [
      for (final server in servers)
        if (alive.contains(server.id) &&
            (server.ipv6CheckedAt == null ||
                now.difference(server.ipv6CheckedAt!) >= ipv6ProbeMaxAge))
          server,
    ];
  }

  static Future<Map<String, bool>> probeIpv6Exits(
    List<ServerItem> servers,
    AppSettings settings, {
    Set<String> templateServers = const {},
    Map<String, String>? resolvedIps,
    int? localHttpProxyPort,
  }) async {
    if (servers.isEmpty) return const {};
    final results = await pingUrlBatch(
      servers,
      settings,
      testUrl: ipv6ProbeUrl,
      timeoutSeconds: 8,
      templateServers: templateServers,
      resolvedIps: resolvedIps,
      localHttpProxyPort: localHttpProxyPort,
    );
    return {for (final r in results) r.serverId: r.success};
  }

  static Future<List<PingResult>> pingSpeedBatch(
    List<ServerItem> servers,
    AppSettings settings, {
    int timeoutSeconds = 20,
    Map<String, String>? resolvedIps,
    int? localHttpProxyPort,
    bool disallowSystemDns = false,
    void Function(PingResult)? onResult,
    Set<String> templateServers = const {},
  }) async {
    if (servers.isEmpty) return [];

    final ips =
        resolvedIps ??
        await _resolveServerIps(
          servers,
          settings: settings,
          localHttpProxyPort: localHttpProxyPort,
          disallowSystemDns: disallowSystemDns,
        );
    final timeoutMs = timeoutSeconds * 1000;
    final results = <PingResult>[];
    final outboundInterface = await _tunBypassInterface(settings);

    for (final s in servers) {
      final core = pingCoreFor(
        s.config,
        settings,
        viaTemplate: templateServers.contains(s.id),
      );
      final candidates = _pingExitCandidates(core, s.config);
      PingResult? firstFailure;
      PingResult? succeeded;
      for (final exitTag in candidates) {
        final socksPort = await _freePort();
        PingResult attempt;
        try {
          final config = _pingConfigFor(
            core,
            s.config,
            settings,
            socksPort: socksPort,
            resolvedServerIp: ips[s.id],
            outboundInterface: outboundInterface,
            customOutboundTag: exitTag,
          );
          final raw = await _engine.xraySpeedTest(
            xrayConfig: config,
            socksPort: socksPort,
            core: core,
            timeoutMs: timeoutMs,
          );
          attempt = PingResult(
            serverId: s.id,
            serverName: s.displayName,
            latencyMs: raw.kbps,
            success: raw.success,
            error: raw.error,
            pingType: PingType.speed,
          );
        } catch (e) {
          attempt = PingResult(
            serverId: s.id,
            serverName: s.displayName,
            success: false,
            error: e.toString(),
            pingType: PingType.speed,
          );
        }
        if (attempt.success) {
          succeeded = attempt;
          break;
        }
        firstFailure ??= attempt;
      }
      final result = succeeded ?? firstFailure!;
      results.add(result);
      onResult?.call(result);
    }

    return results;
  }

  static Future<int> _freePort({Set<int>? avoid}) async {
    var port = 0;
    for (var attempt = 0; attempt < 8; attempt++) {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      port = socket.port;
      await socket.close();
      if (avoid == null || avoid.add(port)) return port;
    }
    return port;
  }

  static Future<Map<String, String>> _resolveServerIps(
    List<ServerItem> servers, {
    AppSettings? settings,
    int? localHttpProxyPort,
    bool disallowSystemDns = false,
  }) => _resolveDeduplicatedIps(
    servers,
    (s) => DohLookup.resolveServerAddress(
      s.address,
      settings: settings,
      localHttpProxyPort: localHttpProxyPort,
      allowDirectFallback: !disallowSystemDns && localHttpProxyPort == null,
    ),
  );

  // десятки параллельных getaddrinfo на мёртвых доменах забивают пул потоков Dart VM, и живые ловят таймаут
  static Future<Map<String, String>> _resolveDeduplicatedIps(
    List<ServerItem> servers,
    Future<String?> Function(ServerItem server) lookup,
  ) async {
    final byHost = <String, List<ServerItem>>{};
    for (final s in servers) {
      final host = unbracketHost(s.address);
      if (host.isEmpty ||
          host.startsWith('-') ||
          host == '0.0.0.0' ||
          host == '::') {
        continue;
      }
      byHost.putIfAbsent(host.toLowerCase(), () => []).add(s);
    }
    final out = <String, String>{};
    await mapPooled(byHost.entries.toList(), _PingDns.maxConcurrent, (
      entry,
    ) async {
      final ip = await lookup(entry.value.first);
      if (ip == null || ip.isEmpty) return;
      for (final s in entry.value) {
        out[s.id] = ip;
      }
    });
    return out;
  }

  static PingType pingTypeFromSettings(AppSettings settings) {
    switch (settings.pingType) {
      case 'url':
        return PingType.url;
      case 'speed':
        return PingType.speed;
      case 'icmp':
        return PingType.icmp;
      default:
        return PingType.tcp;
    }
  }

  static String testUrlFromSettings(AppSettings settings) =>
      PingTestConfig.resolveTestUrl(settings);

  static bool shouldUseUrlPingForServer(ServerItem server, PingType type) {
    if (type == PingType.url) return true;
    final protocol = server.protocol;
    if (protocol != 'hysteria' &&
        protocol != 'hysteria2' &&
        protocol != 'hy2') {
      return false;
    }
    return HysteriaLinkParams.fromConfig(server.config).hasSalamanderObfs;
  }

  static PingType effectivePingType(ServerItem server, PingType type) {
    if (type == PingType.speed) return PingType.speed;
    // у цепочки tcp/icmp померил бы только входной узел
    if (server.protocol == 'chain') return PingType.url;
    return shouldUseUrlPingForServer(server, type) ? PingType.url : type;
  }

  // при поднятом TUN сырой tcp-коннект закрывает локальный стек, и у всех серверов одинаковые 2-4 мс
  static PingType pingTypeForConnectionState(
    PingType base, {
    required bool vpnConnected,
    required bool tunMode,
    bool? platformAlwaysTun,
  }) {
    final throughTun = tunMode || (platformAlwaysTun ?? false);
    if (vpnConnected &&
        throughTun &&
        (base == PingType.tcp || base == PingType.icmp)) {
      return PingType.url;
    }
    return base;
  }

  static String pingTypeToStored(PingType type) => type.name;

  static PingType? pingTypeFromStored(String? raw) {
    switch (raw) {
      case 'url':
        return PingType.url;
      case 'speed':
        return PingType.speed;
      case 'icmp':
        return PingType.icmp;
      case 'tcp':
        return PingType.tcp;
      default:
        return null;
    }
  }

  static PingType pingColorTypeForServer(
    ServerItem server,
    AppSettings settings, {
    String? lastPingType,
  }) {
    final stored = pingTypeFromStored(lastPingType ?? server.lastPingType);
    if (stored != null) return stored;
    return effectivePingType(server, pingTypeFromSettings(settings));
  }

  static const tcpPingGoodMs = 80;
  static const tcpPingFairMs = 150;
  static const urlPingGoodMs = 600;
  static const urlPingFairMs = 1200;
  static const speedGoodKbps = 25000;
  static const speedFairKbps = 8000;

  static PingLatencyQuality pingLatencyQuality(int value, PingType type) {
    if (type == PingType.speed) {
      if (value >= speedGoodKbps) return PingLatencyQuality.good;
      if (value >= speedFairKbps) return PingLatencyQuality.fair;
      return PingLatencyQuality.poor;
    }
    final (good, fair) = type == PingType.url
        ? (urlPingGoodMs, urlPingFairMs)
        : (tcpPingGoodMs, tcpPingFairMs);
    if (value < good) return PingLatencyQuality.good;
    if (value < fair) return PingLatencyQuality.fair;
    return PingLatencyQuality.poor;
  }

  // без этой строки N/A у всей подписки в журнале не видно вовсе, #18
  static String? failureSummary(PingType type, List<PingResult> results) {
    final failed = [
      for (final r in results)
        if (!r.success) r,
    ];
    if (failed.isEmpty) return null;
    final counts = <String, int>{};
    for (final r in failed) {
      final reason = _failureReason(r.error);
      counts[reason] = (counts[reason] ?? 0) + 1;
    }
    final ranked = counts.entries.indexed.toList()
      ..sort((x, y) {
        final byCount = y.$2.value.compareTo(x.$2.value);
        return byCount != 0 ? byCount : x.$1.compareTo(y.$1);
      });
    const shown = 4;
    final reasons = [
      for (final (_, e) in ranked.take(shown)) '${e.key} x${e.value}',
      if (ranked.length > shown) 'and ${ranked.length - shown} more',
    ];
    return 'Ping ${type.name}: ${results.length - failed.length} of '
        '${results.length} answered; ${reasons.join('; ')}';
  }

  static final _portInError = RegExp(r'\b(port|127\.0\.0\.1:)\s*\d+');
  static final _spaces = RegExp(r'\s+');

  static String _failureReason(String error) {
    final text = error
        .replaceAllMapped(
          _portInError,
          (m) => m[1] == 'port' ? 'port' : '127.0.0.1',
        )
        .replaceAll(_spaces, ' ')
        .trim();
    if (text.isEmpty) return 'no reason';
    return text.length <= 160 ? text : '${text.substring(0, 160)}...';
  }

  static String formatPingValue(int value, PingType type) {
    if (type == PingType.speed) {
      final mbps = value / 1000.0;
      return mbps >= 100
          ? '${mbps.toStringAsFixed(0)} Mbps'
          : '${mbps.toStringAsFixed(1)} Mbps';
    }
    return '$value ms';
  }

  static Future<PingResult> ping(
    ServerItem server,
    PingType type, {
    AppSettings settings = const AppSettings(),
    int proxyPort = 2080,
    int timeoutSeconds = 5,
    String? testUrl,
    String? resolvedServerIp,
    int? localHttpProxyPort,
    bool disallowSystemDns = false,
    bool vpnConnected = false,
    Set<String> templateServers = const {},
  }) async {
    final url = testUrl ?? testUrlFromSettings(settings);
    final effectiveType = effectivePingType(server, type);
    final noSysDns =
        disallowSystemDns || vpnConnected || localHttpProxyPort != null;
    if (effectiveType == PingType.tcp) {
      return pingTcp(
        server,
        timeoutSeconds: timeoutSeconds,
        resolvedServerIp: resolvedServerIp,
        settings: settings,
        localHttpProxyPort: localHttpProxyPort,
        disallowSystemDns: noSysDns,
      );
    }
    if (effectiveType == PingType.icmp) {
      return _pingIcmp(
        server,
        timeoutSeconds: timeoutSeconds,
        resolvedServerIp: resolvedServerIp,
        settings: settings,
        localHttpProxyPort: localHttpProxyPort,
        disallowSystemDns: noSysDns,
      );
    }
    if (effectiveType == PingType.speed) {
      final results = await pingSpeedBatch(
        [server],
        settings,
        timeoutSeconds: timeoutSeconds,
        resolvedIps: resolvedServerIp != null
            ? {server.id: resolvedServerIp}
            : null,
        localHttpProxyPort: localHttpProxyPort,
        disallowSystemDns: noSysDns,
        templateServers: templateServers,
      );
      return results.first;
    }
    // всегда временное ядро: у инбаунда VPN пароль, а HttpClient не умеет SOCKS с кредами
    return pingUrl(
      server,
      settings,
      testUrl: url,
      timeoutSeconds: timeoutSeconds,
      resolvedServerIp: resolvedServerIp,
      localHttpProxyPort: localHttpProxyPort,
      disallowSystemDns: noSysDns,
      templateServers: templateServers,
    );
  }

  static Future<List<PingResult>> pingBatch(
    List<ServerItem> servers,
    PingType type, {
    AppSettings settings = const AppSettings(),
    int proxyPort = 2080,
    int timeoutSeconds = 5,
    int batchSize = 5,
    String? testUrl,
    bool vpnConnected = false,
    int? localHttpProxyPort,
    bool disallowSystemDns = false,
    Future<String?> Function(ServerItem server)? resolveServerIp,
    void Function(PingResult)? onResult,
    Set<String> templateServers = const {},
  }) async {
    final url = testUrl ?? testUrlFromSettings(settings);
    final resultById = <String, PingResult>{};
    final noSysDns =
        disallowSystemDns || vpnConnected || localHttpProxyPort != null;

    final urlServers = servers
        .where((s) => effectivePingType(s, type) == PingType.url)
        .toList();
    final speedServers = servers
        .where((s) => effectivePingType(s, type) == PingType.speed)
        .toList();
    final tcpServers = servers
        .where((s) => effectivePingType(s, type) == PingType.tcp)
        .toList();
    final icmpServers = servers
        .where((s) => effectivePingType(s, type) == PingType.icmp)
        .toList();

    if (speedServers.isNotEmpty) {
      final ips = resolveServerIp != null
          ? await _resolveDeduplicatedIps(speedServers, resolveServerIp)
          : null;
      final speedResults = await pingSpeedBatch(
        speedServers,
        settings,
        timeoutSeconds: timeoutSeconds,
        resolvedIps: ips,
        localHttpProxyPort: localHttpProxyPort,
        disallowSystemDns: noSysDns,
        onResult: onResult,
        templateServers: templateServers,
      );
      for (final r in speedResults) {
        resultById[r.serverId] = r;
      }
    }

    if (urlServers.isNotEmpty) {
      final urlResults = await pingUrlBatch(
        urlServers,
        settings,
        testUrl: url,
        timeoutSeconds: timeoutSeconds,
        resolveServerIp: resolveServerIp,
        localHttpProxyPort: localHttpProxyPort,
        disallowSystemDns: noSysDns,
        onResult: onResult,
        templateServers: templateServers,
      );
      for (final r in urlResults) {
        resultById[r.serverId] = r;
      }
    }

    final rawSocketServers = [...tcpServers, ...icmpServers];
    final rawIps = rawSocketServers.isEmpty
        ? const <String, String>{}
        : await _resolveDeduplicatedIps(
            rawSocketServers,
            resolveServerIp ??
                (s) => DohLookup.resolveServerAddress(
                  unbracketHost(s.address),
                  settings: settings,
                  localHttpProxyPort: localHttpProxyPort,
                  allowDirectFallback: !noSysDns,
                  systemLookup: noSysDns ? null : debugSystemLookup,
                ),
          );

    // при промахе DoH без внешнего resolveServerIp не повторяем запрос на копиях того же домена в пачке
    final measure = type == PingType.icmp ? _pingIcmp : pingTcp;
    for (var i = 0; i < rawSocketServers.length; i += batchSize) {
      final batch = rawSocketServers.skip(i).take(batchSize);
      final batchResults = await Future.wait(
        batch.map((s) async {
          final ip = rawIps[s.id];
          if (noSysDns && resolveServerIp == null && ip == null) {
            final host = unbracketHost(s.address);
            final icmp = type == PingType.icmp || s.protocol == 'awg';
            if ((icmp || (s.port > 0 && s.port <= 65535)) &&
                host.isNotEmpty &&
                !host.startsWith('-') &&
                InternetAddress.tryParse(host) == null) {
              return PingResult(
                serverId: s.id,
                serverName: s.displayName,
                success: false,
                error: 'DNS lookup failed',
                pingType: icmp ? PingType.icmp : type,
              );
            }
          }
          return measure(
            s,
            timeoutSeconds: timeoutSeconds,
            resolvedServerIp: ip,
            settings: settings,
            localHttpProxyPort: localHttpProxyPort,
            disallowSystemDns: noSysDns,
          );
        }),
      );
      for (final r in batchResults) {
        resultById[r.serverId] = r;
        onResult?.call(r);
      }
    }

    return servers
        .map(
          (s) =>
              resultById[s.id] ??
              PingResult(
                serverId: s.id,
                serverName: s.displayName,
                success: false,
                error: 'Ping skipped',
                pingType: effectivePingType(s, type),
              ),
        )
        .toList();
  }
}

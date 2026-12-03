import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/core/app_logger.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/models/connection_entry.dart' show ConnectionsSource;
import 'package:keqdroid/models/probe_results.dart';
import 'package:keqdroid/models/routing_profile.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/models/subscription.dart';
import 'package:keqdroid/models/traffic_route.dart';
import 'package:keqdroid/services/backup_crypto.dart';
import 'package:keqdroid/services/connections_service.dart';
import 'package:keqdroid/services/ephemeral_xray_ping.dart';
import 'package:keqdroid/services/exit_ip_service.dart';
import 'package:keqdroid/services/http_probe_response_reader.dart';
import 'package:keqdroid/services/ping_service.dart';
import 'package:keqdroid/services/rule_list_service.dart';
import 'package:keqdroid/services/settings_backup_service.dart';
import 'package:keqdroid/services/storage_service.dart';
import 'package:keqdroid/services/subscription_service.dart';
import 'package:keqdroid/services/traffic_split_service.dart'
    show TrafficSplitSource;
import 'package:keqdroid/services/vpn_engine.dart';
import 'package:keqdroid/services/windows_prefs_store.dart';
import 'package:keqdroid/tunnel/desktop_traffic_stats.dart';
import 'package:keqdroid/tunnel/local_proxy_probe.dart';
import 'package:keqdroid/tunnel/mihomo_hot_reload.dart';
import 'package:keqdroid/tunnel/mihomo_tun_ready.dart';
import 'package:keqdroid/tunnel/tunnel_backend.dart';
import 'package:keqdroid/tunnel/vpn_backend.dart';
import 'package:keqdroid/utils/doh_lookup.dart';
import 'package:keqdroid/utils/local_vpn_proxy.dart';
import 'package:keqdroid/utils/socks5_credentials.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import '../helpers/test_storage.dart';

class _TestTrafficHost with DesktopTrafficStats {
  final emitted = <VpnState>[];

  @override
  ConnectionMode? get activeMode => ConnectionMode.proxy;

  @override
  void emit(VpnState state) => emitted.add(state);

  @override
  Future<void> pollTrafficStats(ConnectionMode mode, {bool force = false}) =>
      Future<void>.value();
}

class _FakePingBackend extends TunnelBackend {
  final recordedConfigs = <String>[];
  final recordedUrls = <String>[];

  @override
  Stream<VpnState> get stateStream => const Stream<VpnState>.empty();

  @override
  void init() {}

  @override
  void dispose() {}

  @override
  Future<({String username, String password})> fetchSocksCredentials() async =>
      (username: '', password: '');

  @override
  Future<void> startSession(TunnelSessionRequest request) async {}

  @override
  Future<void> stopSession() async {}

  @override
  Future<bool> requestTunnelPermission() async => true;

  @override
  Future<VpnState> getCurrentState() async =>
      const VpnState(status: VpnStatus.disconnected);

  @override
  Future<int?> getPing(String address, int port) async => 10;

  @override
  Future<List<Map<String, dynamic>>> getInstalledApps({
    bool includeSystem = false,
  }) async => const [];

  @override
  Future<List<ServerUrlTestResult>> xrayUrlTestBatch({
    required List<(String id, String xrayConfig)> items,
    required int socksPort,
    VpnBackend core = VpnBackend.xray,
    String testUrl = 'https://connectivitycheck.gstatic.com/generate_204',
    int timeoutMs = 15000,
    bool keepAlive = true,
  }) async {
    recordedUrls.add(testUrl);
    return [
      for (final item in items)
        () {
          recordedConfigs.add(item.$2);
          return (
            id: item.$1,
            success: true,
            latencyMs: 42,
            error: '',
            httpStatus: 204,
          );
        }(),
    ];
  }
}

class _FailingPrefsStore extends SharedPreferencesStorePlatform {
  final Map<String, Object> data = <String, Object>{};
  bool failWrites = true;

  @override
  Future<bool> clear() async {
    if (failWrites) return false;
    data.clear();
    return true;
  }

  @override
  Future<bool> clearWithPrefix(String prefix) => clearWithParameters(
    ClearParameters(filter: PreferencesFilter(prefix: prefix)),
  );

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) async {
    if (failWrites) return false;
    data.removeWhere((k, _) => k.startsWith(parameters.filter.prefix));
    return true;
  }

  @override
  Future<Map<String, Object>> getAll() => getAllWithParameters(
    GetAllParameters(filter: PreferencesFilter(prefix: 'flutter.')),
  );

  @override
  Future<Map<String, Object>> getAllWithPrefix(String prefix) =>
      getAllWithParameters(
        GetAllParameters(filter: PreferencesFilter(prefix: prefix)),
      );

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async => {
    for (final e in data.entries)
      if (e.key.startsWith(parameters.filter.prefix)) e.key: e.value,
  };

  @override
  Future<bool> remove(String key) async {
    if (failWrites) return false;
    data.remove(key);
    return true;
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (failWrites) return false;
    data[key] = value;
    return true;
  }
}

const _safeMihomoJson =
    '{"mixed-port":7890,"mode":"rule","proxies":[],"rules":["MATCH,DIRECT"]}';

const _sampleVless =
    'vless://11111111-1111-1111-1111-111111111111@node.example.com:443'
    '?encryption=none&security=tls&sni=node.example.com#Node1';

ServerItem _server(String id) => ServerItem(
  id: id,
  config: _sampleVless,
  type: ServerItemType.manual,
);

void main() {
  late Directory logRoot;

  setUpAll(() async {
    logRoot = await Directory.systemTemp.createTemp('kq_audit_logs');
    AppLogger.instance.enableFileLogIn(logRoot);
  });

  tearDownAll(() async {
    await AppLogger.instance.flush();
    if (logRoot.existsSync()) {
      await logRoot.delete(recursive: true);
    }
  });

  tearDown(() {
    Socks5Credentials().init('', '');
    localProxyCredentialsSync = null;
    SubscriptionService.debugLookupHost = null;
    ConnectionsService.debugClashPort = null;
    PingService.debugEngine = null;
    PingService.debugMultiPingSupported = null;
    DohLookup.debugDohTransport = null;
    DohLookup.resetCooldownForTesting();
    BackupKeys.releaseOverride = null;
    BackupKeys.noReleaseKey = false;
    SharedPreferences.resetStatic();
  });

  group('1. putMihomoConfig client lifecycle and bounded DELETE drain', () {
    test(
      'non-2xx response closes HttpClient socket immediately via finally',
      () async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        final clientDisconnected = Completer<void>();

        server.listen((socket) {
          var buf = '';
          var responded = false;
          socket.listen(
            (chunk) {
              buf += latin1.decode(chunk);
              if (!responded &&
                  buf.contains('\r\n\r\n') &&
                  buf.contains('"payload"')) {
                responded = true;
                const body = '{"message":"bad config"}';
                socket.write(
                  'HTTP/1.1 400 Bad Request\r\n'
                  'Content-Type: application/json\r\n'
                  'Content-Length: ${body.length}\r\n'
                  'Connection: keep-alive\r\n\r\n'
                  '$body',
                );
                unawaited(socket.flush().catchError((_) {}));
              }
            },
            onDone: () {
              if (!clientDisconnected.isCompleted) {
                clientDisconnected.complete();
              }
              socket.destroy();
            },
            onError: (_) {
              if (!clientDisconnected.isCompleted) {
                clientDisconnected.complete();
              }
              socket.destroy();
            },
          );
        });

        final ok = await putMihomoConfig(
          port: server.port,
          secret: 'tok',
          config: _safeMihomoJson,
        );

        expect(ok, isFalse);
        await clientDisconnected.future.timeout(const Duration(seconds: 1));
      },
    );

    test(
      'hung DELETE /connections body times out and still closes client',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final openResponses = <HttpResponse>[];

        server.listen((req) async {
          if (req.method == 'PUT') {
            await req.drain<void>();
            req.response.statusCode = HttpStatus.noContent;
            await req.response.close();
            return;
          }
          if (req.method == 'DELETE') {
            req.response
              ..statusCode = HttpStatus.ok
              ..bufferOutput = false;
            req.response.write('partial');
            await req.response.flush();
            openResponses.add(req.response);
          }
        });
        addTearDown(() async {
          for (final r in openResponses) {
            try {
              await r.close();
            } catch (_) {}
          }
        });

        final sw = Stopwatch()..start();
        final ok = await putMihomoConfig(
          port: server.port,
          secret: 'tok',
          config: _safeMihomoJson,
        ).timeout(const Duration(seconds: 6));
        sw.stop();

        expect(ok, isTrue);
        expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
      },
    );
  });

  group('2. ClashTrafficFeed cancel on close and bounded drains', () {
    test(
      'ClashTrafficFeed closed before /traffic headers arrive cancels infinite stream',
      () async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        final requestSeen = Completer<Socket>();
        final peerClosed = Completer<void>();

        server.listen((socket) {
          var raw = '';
          socket.listen(
            (data) {
              raw += latin1.decode(data);
              if (raw.contains('\r\n\r\n') && !requestSeen.isCompleted) {
                requestSeen.complete(socket);
              }
            },
            onDone: () {
              if (!peerClosed.isCompleted) peerClosed.complete();
              socket.destroy();
            },
            onError: (_) {
              if (!peerClosed.isCompleted) peerClosed.complete();
              socket.destroy();
            },
          );
        });

        final client = HttpClient()..findProxy = ((_) => 'DIRECT');
        addTearDown(() => client.close(force: true));

        final feed = ClashTrafficFeed(server.port, '', onDone: (_) {});
        final nextFuture = feed.next(() => client, const Duration(seconds: 5));

        final serverSocket = await requestSeen.future.timeout(
          const Duration(seconds: 2),
        );
        // закрываем фид до прихода заголовков 200 OK бесконечного потока /traffic
        feed.close();
        expect(await nextFuture, isNull);

        serverSocket.write(
          'HTTP/1.1 200 OK\r\n'
          'Transfer-Encoding: chunked\r\n'
          'Connection: keep-alive\r\n\r\n'
          '1b\r\n{"upTotal":1,"downTotal":2}\r\n',
        );
        await serverSocket.flush();

        // при старом resp.drain() сокет висел вечно; cancel() рвёт его сразу
        await peerClosed.future.timeout(const Duration(seconds: 1));
      },
    );

    test(
      'non-200 responses with stalled bodies time out instead of hanging forever',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final held = <HttpResponse>[];

        server.listen((req) async {
          req.response
            ..statusCode = HttpStatus.internalServerError
            ..bufferOutput = false;
          req.response.write('stalled error body...');
          await req.response.flush();
          held.add(req.response);
        });
        addTearDown(() async {
          for (final r in held) {
            try {
              await r.close();
            } catch (_) {}
          }
        });

        expect(
          await fetchMihomoConfigs(
            server.port,
            '',
            timeout: const Duration(milliseconds: 200),
          ).timeout(const Duration(seconds: 2)),
          isNull,
        );

        final probe = await probeLocalHttpProxy(
          server.port,
          url: Uri.parse('http://probe.example/generate_204'),
          timeout: const Duration(milliseconds: 250),
        ).timeout(const Duration(seconds: 2));
        expect(probe.status, isNull);
        expect(probe.error, isA<TimeoutException>());
        expect(probeWentThrough(probe), isFalse);

        expect(
          await ExitIpService.lookup(
            proxyPort: server.port,
            traceUrl: Uri.parse('http://trace.example/cdn-cgi/trace'),
            timeout: const Duration(milliseconds: 200),
          ).timeout(const Duration(seconds: 2)),
          isNull,
        );

        final host = _TestTrafficHost();
        addTearDown(host.stopStatsLoop);
        expect(
          await host
              .queryXrayTraffic(server.port)
              .timeout(const Duration(seconds: 4)),
          isNull,
        );

        ConnectionsService.debugClashPort = server.port;
        final snap = await ConnectionsService.snapshot().timeout(
          const Duration(seconds: 5),
        );
        expect(snap.source, ConnectionsSource.unavailable);

        expect(
          await TrafficSplitSource.fetch(
            port: server.port,
            secret: '',
          ).timeout(const Duration(seconds: 4)),
          isNull,
        );
      },
    );
  });

  group('3. EphemeralXrayPing.downloadProbeViaSocks deadlines and maxBytes', () {
    test(
      'stalled CONNECT handshake through proxy times out within budget',
      () async {
        final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(proxy.close);
        final sockets = <Socket>[];
        proxy.listen((s) {
          sockets.add(s);
          // читаем CONNECT и молчим: connectionTimeout dart:_http уже прошёл
          s.listen((_) {});
        });
        addTearDown(() {
          for (final s in sockets) {
            s.destroy();
          }
        });

        final sw = Stopwatch()..start();
        final res = await EphemeralXrayPing.downloadProbeViaSocks(
          downloadUrl: 'https://speed.example/__down',
          socksPort: proxy.port,
          timeoutMs: 300,
        ).timeout(const Duration(seconds: 2));
        sw.stop();

        expect(res.success, isFalse);
        expect(res.error, 'Timeout');
        expect(sw.elapsed, lessThan(const Duration(milliseconds: 1500)));
      },
    );

    test(
      'slow trickle body stops at total wall-clock budget instead of streaming forever',
      () async {
        final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => proxy.close(force: true));
        Timer? drip;
        addTearDown(() => drip?.cancel());

        proxy.listen((req) async {
          req.response
            ..statusCode = HttpStatus.ok
            ..bufferOutput = false;
          req.response.add(Uint8List(1024));
          await req.response.flush();
          drip = Timer.periodic(const Duration(milliseconds: 60), (_) {
            try {
              req.response.add(Uint8List(512));
            } catch (_) {}
          });
        });

        final res = await EphemeralXrayPing.downloadProbeViaSocks(
          downloadUrl: 'http://speed.example/__down',
          socksPort: proxy.port,
          timeoutMs: 300,
          enforceHttps: false,
        ).timeout(const Duration(seconds: 2));

        expect(res.success, isFalse);
        expect(res.error, 'Timeout');
      },
    );

    test(
      'caps downloaded volume at maxBytes and returns measured speed cleanly',
      () async {
        expect(EphemeralXrayPing.maxSpeedProbeBytes, 256 * 1024 * 1024);

        final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => proxy.close(force: true));
        var chunksSent = 0;

        proxy.listen((req) async {
          req.response
            ..statusCode = HttpStatus.ok
            ..bufferOutput = false;
          final block = Uint8List(32 * 1024);
          try {
            for (var i = 0; i < 200; i++) {
              chunksSent++;
              req.response.add(block);
              await req.response.flush();
              await Future<void>.delayed(const Duration(milliseconds: 2));
            }
          } catch (_) {}
        });

        final res = await EphemeralXrayPing.downloadProbeViaSocks(
          downloadUrl: 'http://speed.example/__down',
          socksPort: proxy.port,
          timeoutMs: 5000,
          maxBytes: 128 * 1024,
          enforceHttps: false,
        );

        expect(res.success, isTrue);
        expect(res.kbps, isNotNull);
        expect(res.kbps!, greaterThan(0));
        expect(chunksSent, lessThan(100));
      },
    );
  });

  group('4. HttpProbeResponseReader RFC 9110 5.3 and RFC 9112 6.1', () {
    test('handles up to 16 informational 1xx responses iteratively', () async {
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      final reader = HttpProbeResponseReader(
        Stream<List<int>>.fromIterable([
          for (var i = 0; i < 16; i++)
            ascii.encode('HTTP/1.1 100 Continue\r\n\r\n'),
          ascii.encode('HTTP/1.1 204 No Content\r\n\r\n'),
        ]),
      );
      addTearDown(reader.cancel);

      expect(
        await reader.readResponse(deadline),
        (status: 204, closing: false),
      );
    });

    test(
      'rejects flood of 100 Continue responses with FormatException instead of StackOverflowError',
      () async {
        final deadline = DateTime.now().add(const Duration(seconds: 3));
        final reader = HttpProbeResponseReader(
          Stream<List<int>>.fromIterable([
            for (var i = 0; i < 2000; i++)
              ascii.encode('HTTP/1.1 100 Continue\r\n\r\n'),
            ascii.encode('HTTP/1.1 204 No Content\r\n\r\n'),
          ]),
        );
        addTearDown(reader.cancel);

        await expectLater(
          reader.readResponse(deadline),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('Too many informational responses'),
            ),
          ),
        );
      },
    );

    test('checks deadline across buffered informational responses', () async {
      final expired = DateTime.now().subtract(const Duration(milliseconds: 10));
      final reader = HttpProbeResponseReader(
        Stream<List<int>>.value(
          ascii.encode(
            'HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 204 No Content\r\n\r\n',
          ),
        ),
      );
      addTearDown(reader.cancel);

      await expectLater(
        reader.readResponse(expired),
        throwsA(isA<TimeoutException>()),
      );
    });

    test(
      'combines duplicate Transfer-Encoding and Connection headers with comma',
      () async {
        final deadline = DateTime.now().add(const Duration(seconds: 3));
        final reader = HttpProbeResponseReader(
          Stream<List<int>>.fromIterable([
            ascii.encode(
              'HTTP/1.1 200 OK\r\n'
              'Transfer-Encoding: chunked\r\n'
              'Transfer-Encoding: identity\r\n'
              'Connection: close\r\n'
              'Connection: x-extra\r\n\r\n'
              '4\r\ntest\r\n0\r\n\r\n',
            ),
          ]),
        );
        addTearDown(reader.cancel);

        expect(
          await reader.readResponse(deadline),
          (status: 200, closing: true),
        );
      },
    );
  });

  group('5. PingService.probeIpv6Exits DNS leak prevention', () {
    test(
      'uses pre-resolved server IPs without issuing any DNS/DoH queries',
      () async {
        final backend = _FakePingBackend();
        PingService.debugEngine = VpnEngine.withBackend(backend);
        PingService.debugMultiPingSupported = false;
        var dohCalls = 0;
        DohLookup.debugDohTransport =
            (
              host, {
              required endpoints,
              required localHttpProxyPort,
            }) async {
              dohCalls++;
              return '198.51.100.99';
            };

        final srv = _server('s1');
        final out = await PingService.probeIpv6Exits(
          [srv],
          const AppSettings(),
          resolvedIps: const {'s1': '203.0.113.77'},
          localHttpProxyPort: 10809,
        );

        expect(out, {'s1': true});
        expect(dohCalls, 0);
        expect(backend.recordedUrls, [PingService.ipv6ProbeUrl]);
        expect(backend.recordedConfigs.single, contains('203.0.113.77'));
      },
    );

    test(
      'routes DoH through localHttpProxyPort when resolvedIps is omitted',
      () async {
        final backend = _FakePingBackend();
        PingService.debugEngine = VpnEngine.withBackend(backend);
        PingService.debugMultiPingSupported = false;
        final seenProxyPorts = <int?>[];
        DohLookup.debugDohTransport =
            (
              host, {
              required endpoints,
              required localHttpProxyPort,
            }) async {
              seenProxyPorts.add(localHttpProxyPort);
              return '203.0.113.88';
            };

        final srv = _server('s2');
        final out = await PingService.probeIpv6Exits(
          [srv],
          const AppSettings(),
          localHttpProxyPort: 2081,
        );

        expect(out, {'s2': true});
        expect(seenProxyPorts, [2081]);
        expect(backend.recordedConfigs.single, contains('203.0.113.88'));
      },
    );
  });

  group('6. SubscriptionService SSRF / 407 and RuleListService', () {
    test(
      'blocks 224.0.0.0/4 and 240.0.0.0/4 in IPv4 and IPv6-embedded forms while preserving Fake-IP',
      () async {
        final blockedLiterals = <String>[
          '224.0.0.1',
          '239.255.255.250',
          '240.0.0.1',
          '255.255.255.255',
          '::ffff:224.0.0.1',
          '::ffff:240.0.0.1',
          '::ffff:255.255.255.255',
          '64:ff9b::e000:0001',
          '64:ff9b::f000:0001',
          '2002:e000:0001::',
          '2002:f000:0001::',
        ];
        for (final ip in blockedLiterals) {
          final parsed = InternetAddress(ip);
          expect(
            SubscriptionService.isDisallowedAddress(parsed),
            isTrue,
            reason: 'must block $ip',
          );
          final host = ip.contains(':') ? '[$ip]' : ip;
          expect(
            SubscriptionService.isSafeUrl('https://$host/sub'),
            isFalse,
            reason: 'isSafeUrl must reject $ip',
          );
        }

        // 198.18.0.0/15 и fc00::/18 оставлены для соседнего клиента с Fake-IP
        expect(
          SubscriptionService.isDisallowedAddress(InternetAddress('198.18.0.1')),
          isFalse,
        );
        expect(
          SubscriptionService.isDisallowedAddress(
            InternetAddress('198.19.255.254'),
          ),
          isFalse,
        );
        SubscriptionService.debugLookupHost = (_) async => [
          InternetAddress('fc00::1234'),
        ];
        final resolved = await SubscriptionService.resolveVerifiedHostAddresses(
          'sub.example.com',
          url: 'https://sub.example.com/s',
        );
        expect(resolved.single.address, 'fc00::1234');
      },
    );

    test(
      'SubscriptionService.tryFetchWithHttpClientFallback times out stalled getUrl and retries 407 once with fresh creds',
      () async {
        final storage = await buildStorageService();

        // 1) зависший CONNECT в getUrl обрывается по requestTimeout
        final deadProxy = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(deadProxy.close);
        final heldSockets = <Socket>[];
        deadProxy.listen((s) {
          heldSockets.add(s);
          s.listen((_) {});
        });
        addTearDown(() {
          for (final s in heldSockets) {
            s.destroy();
          }
        });

        final timeoutSub = SubscriptionService(
          storage,
          localProxyPort: () => deadProxy.port,
          httpClientFactory: HttpClient.new,
        );
        addTearDown(timeoutSub.close);
        expect(
          await timeoutSub
              .tryFetchWithHttpClientFallback(
                'https://sub.example.com/token',
                hwid: null,
                requestTimeout: const Duration(milliseconds: 250),
              )
              .timeout(const Duration(seconds: 2)),
          isNull,
        );

        // 2) 407 на CONNECT вызывает localProxyCredentialsSync и повторяет один раз со свежим HttpClient
        final authProxy = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(authProxy.close);
        final expectedFresh =
            'Basic ${base64Encode(utf8.encode('keq:freshpass'))}';
        final connectAuthHeaders = <String?>[];
        var createdClients = 0;

        authProxy.listen((clientSock) {
          var headerBuf = '';
          var handled = false;
          clientSock.listen((chunk) async {
            if (handled) return;
            headerBuf += latin1.decode(chunk);
            if (!headerBuf.contains('\r\n\r\n')) return;
            handled = true;
            final lines = headerBuf.split('\r\n');
            String? proxyAuth;
            for (final l in lines) {
              if (l.toLowerCase().startsWith('proxy-authorization:')) {
                proxyAuth = l.substring(l.indexOf(':') + 1).trim();
              }
            }
            connectAuthHeaders.add(proxyAuth);
            if (proxyAuth != expectedFresh) {
              clientSock.write(
                'HTTP/1.1 407 Proxy Authentication Required\r\n'
                'Proxy-Authenticate: Basic realm="keqdroid"\r\n'
                'Content-Length: 0\r\n'
                'Connection: close\r\n\r\n',
              );
              await clientSock.flush();
              await clientSock.close();
              return;
            }
            // после успешной проверки пароля отдаём второй отказ уже на уровне upstream,
            // чтобы не поднимать TLS, но доказать ровно один повтор со свежим паролем
            clientSock.write(
              'HTTP/1.1 502 Bad Gateway\r\n'
              'Content-Length: 0\r\n'
              'Connection: close\r\n\r\n',
            );
            await clientSock.flush();
            await clientSock.close();
          });
        });

        Socks5Credentials().init('keq', 'stalepass');
        var syncCalls = 0;
        localProxyCredentialsSync = () async {
          syncCalls++;
          Socks5Credentials().init('keq', 'freshpass');
        };

        final authSub = SubscriptionService(
          storage,
          localProxyPort: () => authProxy.port,
          httpClientFactory: () {
            createdClients++;
            return HttpClient();
          },
        );
        addTearDown(authSub.close);

        await authSub.tryFetchWithHttpClientFallback(
          'https://sub.example.com/plain',
          hwid: null,
        );

        expect(syncCalls, 1);
        // /plain делает 1 повтор после 407, а следующий кандидат /plain/ уже шлёт свежий логин и пароль
        expect(createdClients, 3);
        expect(connectAuthHeaders, hasLength(3));
        expect(connectAuthHeaders.first, isNot(expectedFresh));
        expect(connectAuthHeaders[1], expectedFresh);
        expect(connectAuthHeaders.last, expectedFresh);
      },
    );

    test(
      'RuleListService deduplicates concurrent refreshes, enforces wall-clock timeout, and retries 407',
      () async {
        final root = await Directory.systemTemp.createTemp('kq_rule_audit');
        addTearDown(() => root.delete(recursive: true));

        // 1) параллельные refresh(url) дедуплицируются в один сетевой запрос и пишут атомарно без .tmp
        var hits = 0;
        final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => origin.close(force: true));
        origin.listen((req) async {
          hits++;
          await Future<void>.delayed(const Duration(milliseconds: 60));
          req.response
            ..statusCode = HttpStatus.ok
            ..write('||one.example^\n||two.example^\n');
          await req.response.close();
        });

        final dedupSvc = RuleListService(
          root: () async => root,
          allowPlainHttp: true,
        );
        final listUrl = 'http://127.0.0.1:${origin.port}/list.txt';
        final parallel = await Future.wait([
          dedupSvc.refresh(listUrl),
          dedupSvc.refresh(listUrl),
          dedupSvc.refresh(listUrl),
        ]);
        expect(hits, 1);
        for (final r in parallel) {
          expect(r.failure, isNull);
          expect(r.domains, 2);
        }
        final leftoverTmp = root
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.tmp'));
        expect(leftoverTmp, isEmpty);

        // 2) медленная покапельная отдача тела режется общим downloadTimeout
        Timer? drip;
        addTearDown(() => drip?.cancel());
        final slowServer = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => slowServer.close(force: true));
        slowServer.listen((req) async {
          req.response
            ..statusCode = HttpStatus.ok
            ..bufferOutput = false;
          req.response.write('a.example\n');
          await req.response.flush();
          drip = Timer.periodic(const Duration(milliseconds: 50), (_) {
            try {
              req.response.write('b.example\n');
            } catch (_) {}
          });
        });

        final slowSvc = RuleListService(
          root: () async => root,
          allowPlainHttp: true,
          downloadTimeout: const Duration(milliseconds: 220),
        );
        final slowRes = await slowSvc
            .refresh('http://127.0.0.1:${slowServer.port}/slow.txt')
            .timeout(const Duration(seconds: 2));
        expect(slowRes.failure, RuleListFailure.network);

        // 3) 407 на локальном прокси синхронизирует логин и пароль и повторяет запрос со свежим HttpClient
        final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => proxy.close(force: true));
        final validAuth =
            'Basic ${base64Encode(utf8.encode('user1:newsecret'))}';
        var proxyHits = 0;
        proxy.listen((req) async {
          proxyHits++;
          final auth = req.headers.value(HttpHeaders.proxyAuthorizationHeader);
          if (auth != validAuth) {
            req.response
              ..statusCode = HttpStatus.proxyAuthenticationRequired
              ..headers.set(
                HttpHeaders.proxyAuthenticateHeader,
                'Basic realm="keqdroid"',
              );
            await req.response.close();
            return;
          }
          req.response
            ..statusCode = HttpStatus.ok
            ..write('||synced.example^\n');
          await req.response.close();
        });

        Socks5Credentials().init('user1', 'oldsecret');
        var synced = 0;
        localProxyCredentialsSync = () async {
          synced++;
          Socks5Credentials().init('user1', 'newsecret');
        };
        var builtClients = 0;
        final authSvc = RuleListService(
          root: () async => root,
          allowPlainHttp: true,
          localProxyPort: () => proxy.port,
          httpClientFactory: () {
            builtClients++;
            return HttpClient();
          },
        );
        final authRes = await authSvc.refresh('http://lists.example/rules.txt');
        expect(authRes.failure, isNull);
        expect(authRes.domains, 1);
        expect(synced, 1);
        expect(proxyHits, 2);
        expect(builtClients, 2);
      },
    );
  });

  group('7. BackupCrypto gzip-bomb cap and SettingsBackupService atomicity', () {
    test(
      'BackupCrypto.open aborts on >64 MB gzip bomb sealed with public dev key',
      () async {
        expect(BackupCrypto.maxUncompressedBytes, 64 * 1024 * 1024);

        final bombPlain = Uint8List(65 * 1024 * 1024);
        final sealed = await BackupCrypto.seal(
          bombPlain,
          keyId: BackupCrypto.keyDev,
          key: BackupKeys.dev,
        );
        // сжатый архив весит десятки КБ, но распаковка обязана оборваться сразу за 64 МБ
        expect(sealed.length, lessThan(256 * 1024));

        await expectLater(
          BackupCrypto.open(sealed, keyFor: BackupKeys.forReading),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              'Backup exceeds maximum size',
            ),
          ),
        );
      },
    );

    test(
      'SettingsBackupService.applyBackup skips corrupt list items with warning',
      () async {
        final storage = await buildStorageService();
        final backup = KeqdroidBackup(
          version: 1,
          exportedAt: DateTime.utc(2026, 12, 3),
          data: {
            'subscriptions': [
              {
                'id': 'sub-ok',
                'name': 'Valid Sub',
                'url': 'https://sub.example/ok',
              },
              {'broken': true},
              'not-a-map',
            ],
            'servers': {
              'activeServerId': 'srv-ok',
              'items': [
                _server('srv-ok').toJson(),
                {'id': 12345},
              ],
            },
            'appSettings': {'darkTheme': true},
            'routes': [
              const TrafficRoute(
                id: 'r-ok',
                sites: 'example.com',
                target: RouteTarget.direct,
              ).toJson(),
              {'enabled': 'bad'},
            ],
            'routingProfiles': [
              const RoutingProfile(
                id: 'p-ok',
                name: 'Work',
              ).toJson(),
              {'name': 'missing-id'},
            ],
          },
        );

        await SettingsBackupService.applyBackup(
          storage,
          backup: backup,
          sections: const {
            BackupSection.subscriptions,
            BackupSection.servers,
            BackupSection.appSettings,
          },
        );

        expect((await storage.getSubscriptions()).map((s) => s.id), ['sub-ok']);
        expect((await storage.getServers()).map((s) => s.id), ['srv-ok']);
        expect(storage.getActiveServerId(), 'srv-ok');
        expect((await storage.getRoutes()).map((r) => r.id), ['r-ok']);
        expect((await storage.getRoutingProfiles()).map((p) => p.id), ['p-ok']);
        expect((await storage.getSettings()).darkTheme, isTrue);

        final log = await AppLogger.instance.readFileLog();
        expect(log, contains('Skipping unreadable subscription entry'));
        expect(log, contains('Skipping unreadable server entry'));
        expect(log, contains('Skipping unreadable route entry'));
        expect(log, contains('Skipping unreadable routing profile entry'));
      },
    );

    test(
      'SettingsBackupService.applyBackup does not half-overwrite storage when later section fails',
      () async {
        final storage = await buildStorageService();
        await storage.setExcludePackages(['org.keep.app']);
        await storage.saveSubscriptions([
          const Subscription(
            id: 'keep-sub',
            name: 'Keep',
            url: 'https://keep.example/s',
          ),
        ]);
        final existingServer = _server('keep-srv');
        await storage.saveServers([existingServer]);
        await storage.setActiveServerId('keep-srv');
        await storage.saveSettings(
          const AppSettings(darkTheme: false, themePresetId: 'sakura'),
        );
        await storage.saveRoutes([
          const TrafficRoute(
            id: 'keep-route',
            sites: 'keep.example',
            target: RouteTarget.direct,
          ),
        ]);

        final badBackup = KeqdroidBackup(
          version: 1,
          exportedAt: DateTime.utc(2026, 12, 3),
          data: {
            'splitTunneling': {
              'excludePackages': ['org.new.app'],
              'includePackages': <String>[],
            },
            'subscriptions': [
              {
                'id': 'new-sub',
                'name': 'New',
                'url': 'https://new.example/s',
              },
            ],
            'servers': {
              'activeServerId': null,
              'items': <Map<String, dynamic>>[],
            },
            // битый тип внутри appSettings ломает AppSettings.fromJson в последнем разделе
            'appSettings': {'darkTheme': 'not-a-boolean'},
          },
        );

        await expectLater(
          SettingsBackupService.applyBackup(
            storage,
            backup: badBackup,
            sections: BackupSection.values.toSet(),
          ),
          throwsA(isA<FormatException>()),
        );

        expect(storage.getExcludePackages(), ['org.keep.app']);
        expect(
          (await storage.getSubscriptions()).map((s) => s.id),
          ['keep-sub'],
        );
        expect((await storage.getServers()).map((s) => s.id), ['keep-srv']);
        expect(storage.getActiveServerId(), 'keep-srv');
        expect((await storage.getSettings()).themePresetId, 'sakura');
        expect((await storage.getRoutes()).map((r) => r.id), ['keep-route']);
      },
    );
  });

  group('8. WindowsPrefsStore dirty retry and StorageService warnings', () {
    test(
      'StorageService logs warning when SharedPreferences.setString returns false',
      () async {
        final failingStore = _FailingPrefsStore();
        SharedPreferencesStorePlatform.instance = failingStore;
        SharedPreferences.resetStatic();
        final prefs = await SharedPreferences.getInstance();
        final storage = StorageService(prefs);

        await storage.saveServers([_server('s1')]);
        await storage.saveSubscriptions([
          const Subscription(
            id: 'sub1',
            name: 'Sub',
            url: 'https://sub.example/1',
          ),
        ]);
        await storage.saveRoutes([
          const TrafficRoute(
            id: 'r1',
            sites: 'example.com',
            target: RouteTarget.direct,
          ),
        ]);
        await storage.saveRoutingProfiles([
          const RoutingProfile(id: 'p1', name: 'Profile'),
        ]);
        await storage.saveSettings(const AppSettings(darkTheme: true));
        await storage.flush();

        final log = await AppLogger.instance.readFileLog();
        expect(log, contains('StorageService: servers write not persisted'));
        expect(
          log,
          contains('StorageService: subscriptions write not persisted'),
        );
        expect(log, contains('StorageService: routes write not persisted'));
        expect(
          log,
          contains('StorageService: routing profiles write not persisted'),
        );
        expect(log, contains('StorageService: settings write not persisted'));
      },
    );

    test(
      'WindowsPrefsStore keeps dirty state after failed write and persists on next flush or getAll',
      () async {
        final dir = await Directory.systemTemp.createTemp('kq_win_prefs_dirty');
        addTearDown(() => dir.delete(recursive: true));
        final prefsPath =
            '${dir.path}${Platform.pathSeparator}${WindowsPrefsStore.fileName}';

        // сценарий А: восстановление через flush() после снятия блокировки
        final storeA = WindowsPrefsStore(directory: () async => dir);
        expect(await storeA.getAll(), isEmpty);

        // директория на месте целевого файла имитирует жёсткий отказ rename + writeAsBytes
        Directory(prefsPath).createSync();
        final okWhileBlocked = await storeA.setValue(
          'String',
          'flutter.keqdis_settings',
          '{"themePresetId":"sakura"}',
        );
        expect(okWhileBlocked, isFalse);
        expect(storeA.hasPendingWrite, isTrue);

        Directory(prefsPath).deleteSync();
        await storeA.flush();

        expect(storeA.hasPendingWrite, isFalse);
        final diskA =
            json.decode(File(prefsPath).readAsStringSync())
                as Map<String, dynamic>;
        expect(diskA['flutter.keqdis_settings'], '{"themePresetId":"sakura"}');

        // сценарий Б: восстановление при следующем чтении getAll()
        final dirB = await Directory.systemTemp.createTemp('kq_win_prefs_dirty_b');
        addTearDown(() => dirB.delete(recursive: true));
        final prefsPathB =
            '${dirB.path}${Platform.pathSeparator}${WindowsPrefsStore.fileName}';
        final storeB = WindowsPrefsStore(directory: () async => dirB);
        expect(await storeB.getAll(), isEmpty);

        Directory(prefsPathB).createSync();
        expect(
          await storeB.setValue('String', 'flutter.keqdis_active_server', 's9'),
          isFalse,
        );
        expect(storeB.hasPendingWrite, isTrue);

        Directory(prefsPathB).deleteSync();
        final reloaded = await storeB.getAll();
        await storeB.flush();
        expect(reloaded['flutter.keqdis_active_server'], 's9');
        expect(storeB.hasPendingWrite, isFalse);
        final diskB =
            json.decode(File(prefsPathB).readAsStringSync())
                as Map<String, dynamic>;
        expect(diskB['flutter.keqdis_active_server'], 's9');
      },
    );
  });
}

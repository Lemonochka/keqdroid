import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import '../platform/windows_cert_trust.dart';
import '../utils/doh_lookup.dart';
import '../utils/local_vpn_proxy.dart';
import '../utils/off_ui_isolate.dart';
import '../utils/socks5_credentials.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:uuid/uuid.dart';

import '../core/app_logger.dart';
import '../models/app_settings.dart';
import '../models/server_item.dart';
import '../models/subscription.dart';
import '../services/auto_select_home.dart';
import '../services/auto_server_select.dart';
import '../services/network_tag_service.dart';
import '../services/storage_service.dart';
import '../services/subscription_body_parser.dart';
import '../utils/awg_profile.dart';
import '../utils/clash_template.dart';
import '../utils/custom_clash_config.dart';
import '../utils/custom_xray_config.dart';
import '../utils/hysteria_uri.dart';
import '../utils/identity_presets.dart';
import '../utils/mieru_uri.dart';
import '../utils/protocol_filter.dart';
import '../utils/provider_routing.dart';
import '../utils/proxy_link.dart';
import '../utils/raw_share_uri.dart';
import '../utils/routing_profiles.dart';
import '../utils/same_server_key.dart';
import '../utils/singbox_outbounds.dart';
import '../utils/socks_uri.dart';
import '../utils/subscription_url.dart';
import '../utils/ssr_uri.dart';
import '../core/exceptions.dart';

class SubscriptionProfileHeaders {
  final String? title;
  final String? announce;
  final String? supportUrl;
  final String? webPageUrl;
  final int? updateIntervalHours;
  final String? newUrl;
  final String? newDomain;
  final String? fallbackUrl;
  final bool remindExpiry;

  const SubscriptionProfileHeaders({
    this.title,
    this.announce,
    this.supportUrl,
    this.webPageUrl,
    this.updateIntervalHours,
    this.newUrl,
    this.newDomain,
    this.fallbackUrl,
    this.remindExpiry = false,
  });

  static const empty = SubscriptionProfileHeaders();

  bool get isEmpty =>
      title == null &&
      announce == null &&
      supportUrl == null &&
      webPageUrl == null &&
      updateIntervalHours == null &&
      newUrl == null &&
      newDomain == null &&
      fallbackUrl == null &&
      !remindExpiry;

  static final _bodyLine = RegExp(
    r'^[ \t]*#[ \t]*(profile-title|profile_title|announce|profile-announce|support-url|profile-support-url|profile-web-page-url|profile-webpage-url|profile-update-interval|update-interval|new-url|new-domain|fallback-url|notification-subs-expire)(?:[ \t]*:[ \t]*|[ \t]+)(\S(?:[^\r\n]*\S)?)[ \t]*\r?$',
    caseSensitive: false,
    multiLine: true,
  );

  // Happ и панели без доступа к HTTP-заголовкам пишут метаданные строками #key: ... прямо в тело
  SubscriptionProfileHeaders withBody(String body) {
    final found = <String, String>{};
    final decoded = SubscriptionBodyParser.tryDecodeBase64Flexible(body.trim());
    for (final text in [body, ?decoded]) {
      for (final m in _bodyLine.allMatches(text)) {
        final key = m.group(1)!.toLowerCase().replaceAll('_', '-');
        final val = m.group(2)!.trim();
        if (val.isNotEmpty) found.putIfAbsent(key, () => val);
      }
    }
    if (found.isEmpty) return this;
    final remind = found['notification-subs-expire'];
    final bodyInterval = int.tryParse(
      found['profile-update-interval'] ?? found['update-interval'] ?? '',
    );
    return SubscriptionProfileHeaders(
      title:
          SubscriptionService._decodeHeaderText(found['profile-title']) ??
          title,
      announce:
          SubscriptionService._decodeHeaderText(
            found['announce'] ?? found['profile-announce'],
          ) ??
          announce,
      supportUrl:
          SubscriptionService._sanitizeUrl(
            found['support-url'] ?? found['profile-support-url'],
          ) ??
          supportUrl,
      webPageUrl:
          SubscriptionService._sanitizeUrl(
            found['profile-web-page-url'] ?? found['profile-webpage-url'],
          ) ??
          webPageUrl,
      updateIntervalHours: (bodyInterval != null && bodyInterval > 0)
          ? bodyInterval
          : updateIntervalHours,
      newUrl: SubscriptionService._sanitizeUrl(found['new-url']) ?? newUrl,
      newDomain: found['new-domain'] ?? newDomain,
      fallbackUrl:
          SubscriptionService._sanitizeUrl(found['fallback-url']) ??
          fallbackUrl,
      remindExpiry: remind == null
          ? remindExpiry
          : SubscriptionService._isOn(remind),
    );
  }
}

class SubscriptionFetchResult {
  final List<String> configs;
  final int? usedBytes;
  final int? totalBytes;
  final DateTime? expiresAt;
  final bool hasUserInfo;

  final String? usedUserAgent;

  final SubscriptionProfileHeaders profile;

  final ProviderRouting? routing;

  final String? clashTemplate;

  const SubscriptionFetchResult({
    required this.configs,
    required this.usedBytes,
    required this.totalBytes,
    required this.expiresAt,
    this.hasUserInfo = false,
    required this.usedUserAgent,
    required this.profile,
    this.routing,
    this.clashTemplate,
  });
}

typedef _ParsedSubscriptionPayload = ({
  List<String> configs,
  String? skippedSummary,
  ({int? usedBytes, int? totalBytes, DateTime? expiresAt})? meta,
  SubscriptionProfileHeaders profile,
  ProviderRouting? bodyRouting,
  String? clashTemplate,
  String? templateError,
});

class UpdateResult {
  final bool success;
  final int serverCount;
  final String? error;
  final Subscription subscription;

  final bool routingChanged;

  const UpdateResult({
    required this.success,
    this.serverCount = 0,
    this.error,
    required this.subscription,
    this.routingChanged = false,
  });
}

class _ResponseTooLargeException extends SubscriptionFetchException {
  const _ResponseTooLargeException(String url)
    : super('Response too large (>10MB)', url: url);
}

class _UnsafeUrlException extends SubscriptionFetchException {
  const _UnsafeUrlException(super.message, {required super.url});
}

class _BoundedSubscriptionAdapter implements HttpClientAdapter {
  _BoundedSubscriptionAdapter(this._inner);

  final HttpClientAdapter _inner;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final response = await _inner.fetch(options, requestStream, cancelFuture);
    response.stream = SubscriptionService._limitedBody(
      response.stream,
      url: options.uri.toString(),
    );
    return response;
  }

  @override
  void close({bool force = false}) => _inner.close(force: force);
}

class SubscriptionService {
  final StorageService _storage;
  final Dio _dio;
  final bool _ownsDio;

  final LocalProxyPortResolver? _localProxyPort;
  final HttpClient Function() _httpClientFactory;
  final bool _usesRealNetwork;
  static Future<List<InternetAddress>> Function(String host)? debugLookupHost;
  String? _cachedHwid;
  String? _cachedDeviceModel;
  static const MethodChannel _platform = MethodChannel('keqdroid_vpn_channel');

  static const browserUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

  static const clientUserAgents = ClientUaPresets.rotation;

  static String _appUserAgentCache = 'keqdroid';
  static bool _appUserAgentResolved = false;
  static Future<String> appUserAgent() async {
    if (!_appUserAgentResolved) {
      try {
        final info = await PackageInfo.fromPlatform();
        if (info.version.isNotEmpty) {
          _appUserAgentCache = 'keqdroid/${info.version}';
        }
      } on Object {
        // нет платформы, остаётся голый keqdroid
      }
      _appUserAgentResolved = true;
    }
    return _appUserAgentCache;
  }

  SubscriptionService(
    this._storage, {
    Dio? dio,
    LocalProxyPortResolver? localProxyPort,
    HttpClient Function()? httpClientFactory,
  }) : _ownsDio = dio == null,
       _localProxyPort = localProxyPort,
       _httpClientFactory = httpClientFactory ?? HttpClient.new,
       _usesRealNetwork = dio == null && httpClientFactory == null,
       _dio =
           dio ??
           _buildDio(
             localProxyPort: localProxyPort,
             settingsResolver: () => _storage.cachedSettings,
           ) {
    final adapter = _dio.httpClientAdapter;
    if (adapter is! _BoundedSubscriptionAdapter) {
      _dio.httpClientAdapter = _BoundedSubscriptionAdapter(adapter);
    }
  }

  void close() {
    if (_ownsDio) _dio.close(force: true);
  }

  static const _redirectCodes = {301, 302, 303, 307, 308};

  static void _ensureSafeUrl(String url) {
    if (isSafeUrl(url)) return;
    if (Uri.tryParse(url)?.scheme.toLowerCase() == 'http') {
      throw _UnsafeUrlException('Insecure http URL', url: url);
    }
    throw _UnsafeUrlException('Forbidden URL', url: url);
  }

  Future<void> _ensureSafeHop(String url) async {
    _ensureSafeUrl(url);
    if (_usesRealNetwork) return;
    if (_localProxyPort?.call() != null) return;
    if (debugLookupHost == null) return;
    final host = Uri.parse(url).host;
    if (await hostResolvesToDisallowedIp(host)) {
      throw _UnsafeUrlException('Forbidden URL', url: url);
    }
  }

  Future<Response<String>> _getSubscription(
    String url, {
    CancelToken? cancelToken,
    Options? options,
  }) async {
    final callerValidate =
        options?.validateStatus ??
        ((int? s) => s != null && s >= 200 && s < 300);
    var currentUrl = url;
    for (var hop = 0; ; hop++) {
      await _ensureSafeHop(currentUrl);
      final hopOptions = (options ?? Options()).copyWith(
        followRedirects: false,
        validateStatus: (s) =>
            callerValidate(s) || (s != null && _redirectCodes.contains(s)),
      );
      final Response<String> response;
      try {
        response = await _dio.get<String>(
          currentUrl,
          cancelToken: cancelToken,
          options: hopOptions,
        );
      } on DioException catch (e) {
        if (e.error case final _ResponseTooLargeException error) throw error;
        if (e.error case final _UnsafeUrlException error) throw error;
        rethrow;
      }
      final status = response.statusCode;
      if (status != null && _redirectCodes.contains(status)) {
        final location = response.headers
            .value(HttpHeaders.locationHeader)
            ?.trim();
        if (location != null && location.isNotEmpty) {
          if (hop >= 8) {
            throw SubscriptionFetchException(
              'Too many redirects',
              url: currentUrl,
            );
          }
          final nextUri = Uri.parse(currentUrl).resolve(location);
          currentUrl = nextUri.toString();
          await _ensureSafeHop(currentUrl);
          continue;
        }
        if (!callerValidate(status)) {
          throw DioException.badResponse(
            statusCode: status,
            requestOptions: response.requestOptions,
            response: response,
          );
        }
      }
      return response;
    }
  }

  // при включённом VPN только через локальный инбаунд: пакет приложения исключён из TUN
  static Dio _buildDio({
    LocalProxyPortResolver? localProxyPort,
    AppSettings? Function()? settingsResolver,
  }) {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 30),
        headers: {
          'User-Agent': browserUserAgent,
          'Accept': '*/*',
          'Accept-Language': 'en-US,en;q=0.9',
        },
      ),
    );

    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        configureHttpClientWithSafePinning(
          client,
          localProxyPort: localProxyPort,
          settingsResolver: settingsResolver,
        );
        return client;
      },
    );
    if (localProxyPort != null &&
        !dio.interceptors.any((i) => i is LocalProxyAuthRetry)) {
      dio.interceptors.add(LocalProxyAuthRetry(dio));
    }

    return dio;
  }

  // сокет открывается к тому же проверенному IP, без повторного DNS-запроса и окна для rebinding
  static void configureHttpClientWithSafePinning(
    HttpClient client, {
    LocalProxyPortResolver? localProxyPort,
    AppSettings? Function()? settingsResolver,
  }) {
    if (localProxyPort != null) {
      configureHttpClientForLocalVpnProxy(client, localProxyPort);
    } else {
      client.findProxy = (_) => 'DIRECT';
    }
    client.connectionFactory =
        (Uri uri, String? proxyHost, int? proxyPort) async {
          final url = uri.toString();
          _ensureSafeUrl(url);
          if (proxyHost != null && proxyPort != null) {
            if (debugLookupHost != null) {
              if (await hostResolvesToDisallowedIp(uri.host)) {
                throw _UnsafeUrlException('Forbidden URL', url: url);
              }
            } else if (!Platform.environment.containsKey('FLUTTER_TEST')) {
              final blocked = await DohLookup.hostResolvesToDisallowedViaProxy(
                uri.host,
                proxyPort: proxyPort,
                isDisallowed: (addr) =>
                    isDisallowedAddress(addr) ||
                    _isBenchmarkFakeIpAddress(addr),
                settings: settingsResolver?.call(),
              );
              if (blocked) {
                throw _UnsafeUrlException('Forbidden URL', url: url);
              }
            }
            return Socket.startConnect(proxyHost, proxyPort);
          }

          final verified = await resolveVerifiedHostAddresses(
            uri.host,
            url: url,
          );
          final targetPort = uri.hasPort && uri.port > 0
              ? uri.port
              : (uri.isScheme('https') ? 443 : 80);

          var cancelled = false;
          ConnectionTask<Socket>? pendingTask;
          Socket? activeRaw;

          Future<Socket> connectPinned() async {
            Object? lastErr;
            StackTrace? lastSt;
            for (final addr in verified) {
              if (cancelled) {
                throw const SocketException('Connection attempt cancelled');
              }
              try {
                final task = await Socket.startConnect(addr, targetPort);
                pendingTask = task;
                if (cancelled) {
                  task.cancel();
                  throw const SocketException('Connection attempt cancelled');
                }
                final raw = await task.socket;
                activeRaw = raw;
                pendingTask = null;
                if (!uri.isScheme('https')) return raw;
                return await SecureSocket.secure(
                  raw,
                  host: uri.host,
                  onBadCertificate: (cert) =>
                      Platform.isWindows &&
                      windowsTrustsCertificate(cert.der, uri.host),
                );
              } catch (e, st) {
                activeRaw?.destroy();
                activeRaw = null;
                lastErr = e;
                lastSt = st;
              }
            }
            Error.throwWithStackTrace(
              lastErr ?? const SocketException('No verified address reachable'),
              lastSt ?? StackTrace.current,
            );
          }

          return ConnectionTask.fromSocket<Socket>(connectPinned(), () {
            cancelled = true;
            pendingTask?.cancel();
            activeRaw?.destroy();
          });
        };
  }

  static Future<void> discardResponseBody(
    HttpClientResponse response, {
    Duration timeout = const Duration(milliseconds: 500),
  }) async {
    try {
      await response.drain<void>().timeout(timeout);
    } catch (_) {
      try {
        final sock = await response.detachSocket().timeout(
          const Duration(milliseconds: 250),
        );
        sock.destroy();
      } catch (_) {}
    }
  }

  static const _maxBodyLength = 10 * 1024 * 1024;

  static void _throwIfBodyTooLarge(String body, {required String url}) {
    if (body.length > _maxBodyLength) {
      throw _ResponseTooLargeException(url);
    }
  }

  static const _blockedHostnames = {
    'metadata.google.internal',
    '169.254.169.254', // AWS/GCP/Azure IMDS
    'fd00:ec2::254', // AWS IMDSv2 IPv6
  };

  static String? _normalizeSafeHost(String rawHost) {
    if (rawHost.isEmpty || rawHost.contains('%')) return null;
    for (final c in rawHost.codeUnits) {
      if (c <= 0x20 || c >= 0x7f) return null;
    }
    final bracketed = rawHost.startsWith('[') || rawHost.endsWith(']');
    var h = bracketed
        ? (rawHost.startsWith('[') && rawHost.endsWith(']')
              ? rawHost.substring(1, rawHost.length - 1)
              : '')
        : rawHost;
    if (h.isEmpty) return null;
    if (bracketed || h.contains(':')) {
      final v6 = InternetAddress.tryParse(h);
      if (v6 == null || v6.type != InternetAddressType.IPv6) return null;
      return h.toLowerCase();
    }
    while (h.endsWith('.')) {
      h = h.substring(0, h.length - 1);
    }
    return h.isEmpty ? null : h.toLowerCase();
  }

  static bool isSafeUrl(String url) {
    try {
      if (url.length > 2048 || url.contains('[') && url.contains('%')) {
        return false;
      }
      final uri = Uri.parse(url);
      // только https: в payload пароли и ключи серверов, по http их читает любой посредник
      if (!uri.hasScheme || uri.scheme != 'https') {
        return false;
      }
      final host = _normalizeSafeHost(uri.host);
      if (host == null) return false;

      if (host == 'localhost' ||
          host.endsWith('.localhost') ||
          host.startsWith('127.') ||
          host == '0.0.0.0' ||
          host == '::1' ||
          _blockedHostnames.contains(host)) {
        return false;
      }

      if (_isDisallowedIpHost(host)) return false;
      return true;
    } catch (_) {
      return false;
    }
  }

  static final _numericOrHexIpv4Like = RegExp(
    r'^(0x[0-9a-f]+|\d+)(\.(0x[0-9a-f]+|\d+))*$',
  );

  // числовые, восьмеричные и сокращённые записи вроде 0177.0.0.1, 0x7f.0.0.1, 10.1 тоже ведут в локальную сеть
  static bool _isDisallowedIpHost(String host) {
    final clean = host.startsWith('[') && host.endsWith(']')
        ? host.substring(1, host.length - 1)
        : host;
    final addr = InternetAddress.tryParse(clean);
    if (addr == null) {
      return _numericOrHexIpv4Like.hasMatch(clean);
    }
    if (addr.type == InternetAddressType.IPv4 &&
        clean.split('.').any((p) => p.length > 1 && p.startsWith('0'))) {
      return true;
    }
    return isDisallowedAddress(addr) || _isBenchmarkFakeIpAddress(addr);
  }

  static bool _isBenchmarkFakeIpv4Bytes(List<int> b, {int offset = 0}) =>
      b[offset] == 198 && (b[offset + 1] == 18 || b[offset + 1] == 19);

  static bool _isBenchmarkFakeIpAddress(InternetAddress addr) {
    final b = addr.rawAddress;
    if (addr.type == InternetAddressType.IPv4) {
      return _isBenchmarkFakeIpv4Bytes(b);
    }
    if (addr.type == InternetAddressType.IPv6) {
      final v4Mapped =
          b.take(10).every((x) => x == 0) && b[10] == 0xff && b[11] == 0xff;
      final v4Compat = b.take(12).every((x) => x == 0);
      final v4Siit =
          b.take(8).every((x) => x == 0) &&
          b[8] == 0xff &&
          b[9] == 0xff &&
          b[10] == 0 &&
          b[11] == 0;
      final nat64WellKnown =
          b[0] == 0x00 &&
          b[1] == 0x64 &&
          b[2] == 0xff &&
          b[3] == 0x9b &&
          b.skip(4).take(8).every((x) => x == 0);
      final isatap =
          (b[8] == 0x00 || b[8] == 0x02) &&
          b[9] == 0x00 &&
          b[10] == 0x5e &&
          b[11] == 0xfe;
      if ((v4Mapped || v4Compat || v4Siit || nat64WellKnown || isatap) &&
          _isBenchmarkFakeIpv4Bytes(b, offset: 12)) {
        return true;
      }
      if (b[0] == 0x20 &&
          b[1] == 0x02 &&
          _isBenchmarkFakeIpv4Bytes(b, offset: 2)) {
        return true;
      }
    }
    return false;
  }

  static bool isDisallowedAddress(InternetAddress addr) {
    if (addr.isLoopback || addr.isLinkLocal || addr.isMulticast) return true;

    final b = addr.rawAddress;
    if (addr.type == InternetAddressType.IPv4) {
      return _isDisallowedIpv4Bytes(b);
    }
    if (addr.type == InternetAddressType.IPv6) {
      if (b.every((x) => x == 0)) return true; // ::
      if ((b[0] & 0xfe) == 0xfc) return true; // fc00::/7 ULA
      // Discard-Only 0100::/64 (RFC 6666)
      if (b[0] == 0x01 &&
          b[1] == 0x00 &&
          b[2] == 0 &&
          b[3] == 0 &&
          b[4] == 0 &&
          b[5] == 0 &&
          b[6] == 0 &&
          b[7] == 0) {
        return true;
      }
      // Teredo 2001:0000::/32 (RFC 4380)
      if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x00 && b[3] == 0x00) {
        return true;
      }
      // Benchmarking 2001:0002::/48 (RFC 5180)
      if (b[0] == 0x20 &&
          b[1] == 0x01 &&
          b[2] == 0x00 &&
          b[3] == 0x02 &&
          b[4] == 0x00 &&
          b[5] == 0x00) {
        return true;
      }
      // Documentation 2001:0db8::/32 (RFC 3849)
      if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8) {
        return true;
      }
      // NAT64 Local-Use 64:ff9b:1::/48 (RFC 8215)
      if (b[0] == 0x00 &&
          b[1] == 0x64 &&
          b[2] == 0xff &&
          b[3] == 0x9b &&
          b[4] == 0x00 &&
          b[5] == 0x01) {
        return true;
      }
      final v4Mapped =
          b.take(10).every((x) => x == 0) && b[10] == 0xff && b[11] == 0xff;
      final v4Compat = b.take(12).every((x) => x == 0);
      final v4Siit =
          b.take(8).every((x) => x == 0) &&
          b[8] == 0xff &&
          b[9] == 0xff &&
          b[10] == 0 &&
          b[11] == 0;
      final nat64WellKnown =
          b[0] == 0x00 &&
          b[1] == 0x64 &&
          b[2] == 0xff &&
          b[3] == 0x9b &&
          b.skip(4).take(8).every((x) => x == 0);
      final isatap =
          (b[8] == 0x00 || b[8] == 0x02) &&
          b[9] == 0x00 &&
          b[10] == 0x5e &&
          b[11] == 0xfe;
      if ((v4Mapped || v4Compat || v4Siit || nat64WellKnown || isatap) &&
          _isDisallowedIpv4Bytes(b, offset: 12)) {
        return true;
      }
      if (b[0] == 0x20 &&
          b[1] == 0x02 &&
          _isDisallowedIpv4Bytes(b, offset: 2)) {
        return true;
      }
    }
    return false;
  }

  // пул Fake-IP sing-box (fc00::/18), когда подписку качают через соседний клиент в РФ
  static bool _isSingboxFakeIpv6(InternetAddress addr) {
    if (addr.type != InternetAddressType.IPv6) return false;
    final b = addr.rawAddress;
    return b.length == 16 && b[0] == 0xfc && b[1] == 0x00 && (b[2] & 0xc0) == 0;
  }

  static Future<List<InternetAddress>> resolveVerifiedHostAddresses(
    String host, {
    required String url,
  }) async {
    final clean = _normalizeSafeHost(host);
    if (clean == null ||
        clean == 'localhost' ||
        clean.endsWith('.localhost') ||
        _blockedHostnames.contains(clean)) {
      throw _UnsafeUrlException('Forbidden URL', url: url);
    }
    if (InternetAddress.tryParse(clean) != null ||
        _numericOrHexIpv4Like.hasMatch(clean)) {
      if (_isDisallowedIpHost(clean)) {
        throw _UnsafeUrlException('Forbidden URL', url: url);
      }
      final parsed = InternetAddress.tryParse(clean);
      if (parsed == null || isDisallowedAddress(parsed)) {
        throw _UnsafeUrlException('Forbidden URL', url: url);
      }
      return [parsed];
    }
    final List<InternetAddress> addrs;
    try {
      final lookup =
          debugLookupHost ??
          ((String h) =>
              InternetAddress.lookup(h).timeout(const Duration(seconds: 5)));
      addrs = await lookup(clean);
    } on Object {
      throw _UnsafeUrlException('Forbidden URL', url: url);
    }
    if (addrs.isEmpty ||
        addrs.any((a) => !_isSingboxFakeIpv6(a) && isDisallowedAddress(a))) {
      throw _UnsafeUrlException('Forbidden URL', url: url);
    }
    return [
      ...addrs.where((a) => a.type == InternetAddressType.IPv4),
      ...addrs.where((a) => a.type != InternetAddressType.IPv4),
    ];
  }

  static Future<bool> hostResolvesToDisallowedIp(String host) async {
    try {
      await resolveVerifiedHostAddresses(host, url: 'https://$host/');
      return false;
    } on _UnsafeUrlException {
      return true;
    }
  }

  static bool _isDisallowedIpv4Bytes(List<int> b, {int offset = 0}) {
    final a0 = b[offset];
    final a1 = b[offset + 1];
    if (a0 == 0) return true; // 0.0.0.0/8
    if (a0 == 10) return true; // 10/8
    if (a0 == 127) return true; // 127/8
    if (a0 == 169 && a1 == 254) return true; // 169.254/16
    if (a0 == 172 && a1 >= 16 && a1 <= 31) return true; // 172.16/12
    if (a0 == 192 && a1 == 0 && b[offset + 2] == 0) return true; // 192.0.0.0/24
    if (a0 == 192 && a1 == 168) return true; // 192.168/16
    if (a0 == 100 && a1 >= 64 && a1 <= 127) return true; // CGNAT 100.64/10
    if (a0 >= 224) return true; // 224/4 multicast и 240/4 reserved
    return false;
  }

  static String _normalizeWgPublicKey(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    try {
      return base64.normalize(
        trimmed.replaceAll('-', '+').replaceAll('_', '/'),
      );
    } on FormatException {
      return trimmed;
    }
  }

  static String _tryDecodePercent(String raw) {
    if (!raw.contains('%')) return raw;
    try {
      return Uri.decodeComponent(raw);
    } on Object {
      return raw;
    }
  }

  // ключ без query: REALITY-провайдеры ротируют sid/spx/pbk, а сервер тот же
  static String _stableKey(String rawConfig) {
    try {
      if (CustomClashConfig.looksLikeClash(rawConfig)) {
        final clash = CustomClashConfig.tryParse(rawConfig);
        if (clash != null) {
          if (clash.usesProviders) {
            final providers = (clash.map['proxy-providers'] as Map?)?.keys
                .map((e) => e.toString())
                .toList();
            providers?.sort();
            return 'clash-providers:${providers?.join(',') ?? ''}'
                '@${clash.remarks.toLowerCase()}';
          }
          if (clash.proxies.isNotEmpty) {
            final p = clash.proxies.firstWhere(
              (x) => CustomClashConfig.serverOf(x).address.isNotEmpty,
              orElse: () => clash.proxies.first,
            );
            final ep = CustomClashConfig.serverOf(p);
            final type = (p['type'] ?? '').toString().trim().toLowerCase();
            if (type == 'wireguard') {
              var rawPub = (p['public-key'] ?? '').toString().trim();
              final peers = p['peers'];
              if (rawPub.isEmpty &&
                  peers is List &&
                  peers.isNotEmpty &&
                  peers.first is Map) {
                rawPub = ((peers.first as Map)['public-key'] ?? '')
                    .toString()
                    .trim();
              }
              final pubKey = _normalizeWgPublicKey(rawPub);
              return 'awg:$pubKey@${ep.address.toLowerCase()}:${ep.port}';
            }
            String cred = '';
            for (final k in const [
              'uuid',
              'password',
              'psk',
              'token',
              'auth-str',
              'auth_str',
            ]) {
              final v = (p[k] ?? '').toString().trim();
              if (v.isNotEmpty) {
                cred = k == 'uuid' ? v.toLowerCase() : v;
                break;
              }
            }
            if (cred.isEmpty && p['username'] != null) {
              cred =
                  '${(p['username'] ?? '').toString().trim()}:'
                  '${(p['password'] ?? '').toString().trim()}';
            }
            return 'clash:$type:$cred@${ep.address.toLowerCase()}:${ep.port}';
          }
        }
      }

      if (CustomXrayConfig.looksLikeJson(rawConfig)) {
        final custom = CustomXrayConfig.tryParse(rawConfig);
        if (custom != null) {
          final endpoint = custom.endpoint;
          return 'custom:${custom.remarks.toLowerCase()}'
              '@${endpoint.address.toLowerCase()}:${endpoint.port}';
        }
      }

      if (AwgProfile.isAwgConfig(rawConfig)) {
        final profile = AwgProfile.parse(rawConfig);
        final pubKey = _normalizeWgPublicKey(profile.peer.publicKey);
        return 'awg:$pubKey'
            '@${profile.endpointHost.toLowerCase()}:${profile.endpointPort}';
      }

      if (MieruLink.looksLikeUri(rawConfig)) {
        final mieru = MieruLink.tryParse(rawConfig);
        if (mieru != null) {
          final p = mieru.port?.toString() ?? mieru.portRange;
          return 'mierus:${mieru.username}:${mieru.password}'
              '@${mieru.host.toLowerCase()}:$p/${mieru.transport.toLowerCase()}';
        }
      }

      if (SocksLink.isSocks(rawConfig)) {
        final socks = SocksLink.tryParse(rawConfig);
        if (socks != null) {
          return 'socks:${socks.username}:${socks.password}'
              '@${socks.host.toLowerCase()}:${socks.port}';
        }
      }

      // у SSR имя внутри base64, ключ по сырой ссылке менялся бы при переименовании
      if (rawConfig.trimLeft().toLowerCase().startsWith('ssr://')) {
        final ssr = SsrLink.tryParse(rawConfig);
        if (ssr != null) {
          return 'ssr:${ssr.password}@'
              '${ssr.host.toLowerCase()}:${ssr.port}';
        }
      }

      // из сырой строки: uri.host портит регистр base64, и ключ уходил бы в запасной вариант вместе с именем
      if (rawConfig.trimLeft().toLowerCase().startsWith('vmess://')) {
        try {
          final trimmed = rawConfig.trim();
          final payload = trimmed.substring('vmess://'.length);
          final decoded = SubscriptionBodyParser.tryDecodeBase64Flexible(
            payload,
          );
          if (decoded == null) {
            final parsed = ProxyLink.parseStandardUri(trimmed);
            final host = (parsed?.host ?? '').toLowerCase();
            final port = (parsed != null && parsed.port > 0)
                ? parsed.port.toString()
                : '443';
            final user = _tryDecodePercent(
              parsed?.uri.userInfo ?? '',
            ).toLowerCase();
            return 'vmess:$user@$host:$port';
          }
          final json = jsonDecode(decoded) as Map<String, dynamic>;
          final id = (json['id'] as String? ?? '').toLowerCase();
          final add = ProxyLink.unbracketHost(
            (json['add'] as String? ?? '').trim(),
          ).toLowerCase();
          final portJ = json['port']?.toString() ?? '443';
          return 'vmess:$id@$add:$portJ';
        } catch (_) {
          final parsed = ProxyLink.parseStandardUri(rawConfig);
          return 'vmess:@${(parsed?.host ?? '').toLowerCase()}:${parsed?.port ?? 0}';
        }
      }

      if (rawConfig.trimLeft().toLowerCase().startsWith('ss://')) {
        final norm = ProxyLink.tryNormalizeShadowsocks(rawConfig);
        final parsed = ProxyLink.parseStandardUri(norm);
        if (parsed != null) {
          var creds = _tryDecodePercent(parsed.uri.userInfo);
          if (!creds.contains(':')) {
            final b64 = SubscriptionBodyParser.tryDecodeBase64Flexible(creds);
            if (b64 != null && b64.contains(':')) creds = b64;
          }
          return 'ss:$creds@${parsed.host.toLowerCase()}:${parsed.port}';
        }
      }

      final parsed = ProxyLink.parseStandardUri(
        SubscriptionBodyParser.parsableUri(rawConfig),
      );
      if (parsed != null) {
        final uri = parsed.uri;
        final schemeLower = uri.scheme.toLowerCase();
        final host = parsed.host.toLowerCase();
        if (schemeLower == 'hysteria' ||
            schemeLower == 'hysteria2' ||
            schemeLower == 'hy2') {
          Map<String, String> qp;
          try {
            qp = uri.queryParameters;
          } catch (_) {
            qp = const {};
          }
          var auth = (qp['auth'] ?? qp['password'] ?? '').trim();
          if (auth.isEmpty && uri.userInfo.isNotEmpty) {
            final decodedUser = _tryDecodePercent(uri.userInfo);
            auth = decodedUser.endsWith(':')
                ? decodedUser.substring(0, decodedUser.length - 1)
                : decodedUser;
          }
          final hyPort = HysteriaLinkParams.port(rawConfig);
          final prefix = schemeLower == 'hysteria' ? 'hysteria' : 'hysteria2';
          return '$prefix:$auth@$host:$hyPort';
        }
        final effectivePort =
            parsed.port == 0 &&
                const {
                  'trojan',
                  'vless',
                  'tuic',
                  'anytls',
                }.contains(schemeLower)
            ? 443
            : parsed.port;
        var userInfo = _tryDecodePercent(uri.userInfo);
        if (schemeLower == 'vless') {
          userInfo = userInfo.toLowerCase();
        } else if (schemeLower == 'tuic') {
          final colon = userInfo.indexOf(':');
          userInfo = colon >= 0
              ? '${userInfo.substring(0, colon).toLowerCase()}${userInfo.substring(colon)}'
              : userInfo.toLowerCase();
        }
        return '$schemeLower:$userInfo@$host:$effectivePort';
      }

      final raw = RawShareUri.parse(rawConfig.trim());
      if (raw != null) {
        final schemeLower = raw.scheme.toLowerCase();
        final host = ProxyLink.unbracketHost(raw.host).toLowerCase();
        final rawPort = int.tryParse(raw.port) ?? 0;
        final port =
            rawPort == 0 &&
                const {
                  'trojan',
                  'vless',
                  'tuic',
                  'anytls',
                }.contains(schemeLower)
            ? 443
            : rawPort;
        final user = _tryDecodePercent(raw.userInfo);
        final normUser = schemeLower == 'vless' ? user.toLowerCase() : user;
        return '$schemeLower:$normUser@$host:$port';
      }

      final noFragment = rawConfig.split('#').first;
      return noFragment.substring(0, noFragment.length.clamp(0, 80));
    } catch (_) {
      final noFragment = rawConfig.split('#').first;
      return noFragment.substring(0, noFragment.length.clamp(0, 80));
    }
  }

  Future<SubscriptionFetchResult> fetchRaw(
    String url, {
    CancelToken? cancelToken,
    String? userAgent,
    SubscriptionFetchIdentity identity = SubscriptionFetchIdentity.empty,
  }) async {
    if (!isSafeUrl(url)) {
      if (Uri.tryParse(url)?.scheme.toLowerCase() == 'http') {
        throw SubscriptionFetchException('Insecure http URL', url: url);
      }
      throw SubscriptionFetchException('Forbidden URL', url: url);
    }

    // настройку читаем на каждый запрос: в фоновых изолятах значение по умолчанию расходится с переключателем
    final settings = await _storage.getSettings();
    final shareHwid = settings.shareDeviceHwid;
    final filterMetadataNames = settings.filterMetadataServers;
    // выключенный тумблер HWID главнее подмены
    final hwid = shareHwid
        ? await _getOrCreateHwid(override: identity.activeHwid)
        : null;
    final hwidHeaders = hwid != null
        ? await _buildRemnawaveHeaders(
            hwid,
            overrideOs: identity.activeDeviceOs,
            overrideModel: identity.activeDeviceModel,
            overrideOsVersion: identity.activeOsVersion,
          )
        : const <String, String>{};
    // закреплённый UA не перебираем, иначе подмена схлопнется в наш; кириллица в заголовке роняет dart:io
    final pinnedUserAgent = _asciiHeaderValueOrNull(identity.activeUserAgent);

    try {
      final result = await _fetchWithRetry(
        url,
        cancelToken: cancelToken,
        attempt: 0,
        hwid: hwid,
        hwidHeaders: hwidHeaders,
        savedUserAgent: userAgent,
        pinnedUserAgent: pinnedUserAgent,
        filterMetadataNames: filterMetadataNames,
      );

      return SubscriptionFetchResult(
        configs: result.configs,
        usedBytes: result.usedBytes,
        totalBytes: result.totalBytes,
        expiresAt: result.expiresAt,
        hasUserInfo: result.hasUserInfo,
        usedUserAgent: result.usedUserAgent,
        profile: result.profile,
        routing: result.routing,
        clashTemplate: result.clashTemplate,
      );
    } on Object catch (e, st) {
      AppLogger.instance.warn(
        'Subscription fetch failed, checking HWID query fallback',
        error: e,
        stackTrace: st,
      );
      if (hwid != null && _shouldRetryWithHwidQuery(e)) {
        final urlWithHwid = _appendHwidQuery(url, hwid);
        if (urlWithHwid != url) {
          return _fetchWithRetry(
            urlWithHwid,
            cancelToken: cancelToken,
            attempt: 0,
            hwid: hwid,
            hwidHeaders: hwidHeaders,
            savedUserAgent: userAgent,
            pinnedUserAgent: pinnedUserAgent,
            filterMetadataNames: filterMetadataNames,
          );
        }
      }
      rethrow;
    }
  }

  Future<SubscriptionFetchResult> _fetchWithRetry(
    String url, {
    CancelToken? cancelToken,
    required int attempt,
    required String? hwid,
    required Map<String, String> hwidHeaders,
    String? savedUserAgent,
    String? pinnedUserAgent,
    bool filterMetadataNames = true,
  }) async {
    String? usedUserAgent;
    var profile = SubscriptionProfileHeaders.empty;
    // свой UA из сохранённого не берём: в нём версия с первой загрузки, панель видела keqdroid/0.8.7 на 0.34.1
    final ownSaved =
        savedUserAgent == 'keqdroid' ||
        (savedUserAgent?.startsWith('keqdroid/') ?? false);
    final initialUa =
        pinnedUserAgent ??
        ((savedUserAgent != null && savedUserAgent.isNotEmpty && !ownSaved)
            ? savedUserAgent
            : await appUserAgent());
    try {
      Response<String> response = await _getSubscription(
        url,
        cancelToken: cancelToken,
        options: _hwidOptions({'User-Agent': initialUa, ...hwidHeaders}),
      );
      _throwIfRemnawaveHwidHeadersIndicateError(response.headers, url: url);

      if (response.statusCode != 200) {
        throw SubscriptionFetchException(
          'HTTP ${response.statusCode}',
          url: url,
        );
      }

      final body = response.data ?? '';
      _throwIfBodyTooLarge(body, url: url);
      final contentType =
          response.headers.value('content-type')?.toLowerCase() ?? '';

      int? usedBytes, totalBytes;
      DateTime? expiresAt;
      var hasUserInfo = _hasUserInfoHeader(response.headers);

      final headerMetaInitial = _parseUserInfoHeader(response.headers);
      profile = _parseProfileHeaders(response.headers);
      usedBytes = headerMetaInitial.usedBytes;
      totalBytes = headerMetaInitial.totalBytes;
      expiresAt = headerMetaInitial.expiresAt;

      var looksLikeHtml =
          contentType.contains('text/html') || _hasHtmlMarkup(body);
      var effectiveBody = body;
      _ParsedSubscriptionPayload? preParsedPayload;
      FormatException? directFormatError;

      // Express без res.type шлёт text/html на обычный список ссылок или base64
      if (looksLikeHtml && !_hasHtmlMarkup(body)) {
        final needMetaInitial =
            usedBytes == null || totalBytes == null || expiresAt == null;
        try {
          preParsedPayload = await _parsePayloadOffThread(
            body,
            headerProfile: profile,
            needMeta: needMetaInitial,
            includeSkippedSummary: true,
            filterMetadataNames: filterMetadataNames,
          );
          looksLikeHtml = false;
          usedUserAgent = initialUa;
        } on FormatException catch (fe) {
          if (_isAccountStateRefusal(fe)) {
            throw SubscriptionFetchException(fe.message, url: url, cause: fe);
          }
          directFormatError = fe;
        }
      }

      if (looksLikeHtml) {
        final uaResponse = await _retryWithSubscriptionUserAgents(
          url,
          cancelToken: cancelToken,
          hwidHeaders: hwidHeaders,
          skipUserAgents: {initialUa},
          pinnedUserAgent: pinnedUserAgent,
          filterMetadataNames: filterMetadataNames,
        );
        if (uaResponse != null) {
          _throwIfRemnawaveHwidHeadersIndicateError(
            uaResponse.headers,
            url: url,
          );
          response = uaResponse;
          effectiveBody = uaResponse.data ?? '';
          looksLikeHtml = _hasHtmlMarkup(effectiveBody);
          usedUserAgent =
              uaResponse.requestOptions.headers['User-Agent'] as String?;
          hasUserInfo = hasUserInfo || _hasUserInfoHeader(uaResponse.headers);
          if (usedBytes == null || totalBytes == null || expiresAt == null) {
            final headerMetaUa = _parseUserInfoHeader(uaResponse.headers);
            profile = _parseProfileHeaders(uaResponse.headers);
            usedBytes ??= headerMetaUa.usedBytes;
            totalBytes ??= headerMetaUa.totalBytes;
            expiresAt ??= headerMetaUa.expiresAt;
          }
        }
      } else {
        usedUserAgent = initialUa;
      }

      final needMeta =
          usedBytes == null || totalBytes == null || expiresAt == null;
      final _ParsedSubscriptionPayload payload;
      if (preParsedPayload != null) {
        payload = preParsedPayload;
      } else if (looksLikeHtml) {
        var htmlConfigs =
            SubscriptionBodyParser.extractConfigsFromHtml(
              effectiveBody,
              filterMetadataNames: filterMetadataNames,
            ) ??
            const [];
        if (htmlConfigs.isEmpty) {
          final realPageUrl = response.realUri.toString();
          htmlConfigs = await _crawlHtmlForSubscriptionConfigs(
            html: effectiveBody,
            pageUrl: realPageUrl.isNotEmpty ? realPageUrl : url,
            userAgent: usedUserAgent ?? initialUa,
            hwidHeaders: hwidHeaders,
            cancelToken: cancelToken,
            filterMetadataNames: filterMetadataNames,
          );
        }
        if (htmlConfigs.isEmpty) {
          if (directFormatError != null &&
              !directFormatError.message.startsWith(
                'No supported proxy links found',
              )) {
            throw SubscriptionFetchException(
              directFormatError.message,
              url: url,
              cause: directFormatError,
            );
          }
          if (effectiveBody.length <= 256 * 1024) {
            final stripped = effectiveBody
                .replaceAll(RegExp(r'<[^>]+>'), '\n')
                .trim();
            if (stripped.isNotEmpty) {
              try {
                await _parseBodyOffThread(stripped);
              } on FormatException catch (fe) {
                if (!fe.message.startsWith('No supported proxy links found')) {
                  throw SubscriptionFetchException(
                    fe.message,
                    url: url,
                    cause: fe,
                  );
                }
              }
            }
          }
          throw SubscriptionFetchException(
            'Server returned an HTML page and no subscription payload was found in it. '
            'Use a direct subscription URL (base64/plain URI list).',
            url: url,
          );
        }
        payload = await _enrichHtmlPayloadOffThread(
          effectiveBody,
          configs: htmlConfigs,
          headerProfile: profile,
          needMeta: needMeta,
        );
      } else {
        payload = await _parsePayloadOffThread(
          effectiveBody,
          headerProfile: profile,
          needMeta: needMeta,
          includeSkippedSummary: true,
          filterMetadataNames: filterMetadataNames,
        );
      }
      if (payload.skippedSummary != null) {
        AppLogger.instance.warn(
          'Subscription: skipped nodes this client cannot run: ${payload.skippedSummary}',
        );
      }
      if (payload.templateError != null) {
        AppLogger.instance.warn(
          'Clash template not parsed: ${payload.templateError}',
        );
      }
      final meta = payload.meta;
      if (meta != null) {
        usedBytes ??= meta.usedBytes;
        totalBytes ??= meta.totalBytes;
        expiresAt ??= meta.expiresAt;
      }

      return SubscriptionFetchResult(
        configs: payload.configs,
        usedBytes: usedBytes,
        totalBytes: totalBytes,
        expiresAt: expiresAt,
        hasUserInfo:
            hasUserInfo ||
            SubscriptionBodyParser.hasBodyUserInfoLine(effectiveBody),
        usedUserAgent: usedUserAgent,
        profile: payload.profile,
        routing: resolveProviderRouting(
          payload.bodyRouting,
          (name) => response.headers.value(name),
        ),
        clashTemplate: payload.clashTemplate,
      );
    } on DioException catch (e) {
      if (e.response case final errResp?) {
        _throwIfRemnawaveHwidHeadersIndicateError(errResp.headers, url: url);
      }
      // бывает не-200 (502), а в теле уже валидный payload
      final parsedFromError = await _tryParseFromErrorResponse(
        e,
        filterMetadataNames: filterMetadataNames,
      );
      if (parsedFromError != null) {
        return parsedFromError;
      }

      // dio кидает на не-2xx раньше UA-перебора, а часть панелей браузерному UA отдаёт html и 502
      final errStatus = e.response?.statusCode ?? 0;
      if (errStatus >= 400 && errStatus != HttpStatus.tooManyRequests) {
        final parsedWithClientUa = await _tryParseWithClientUserAgents(
          url,
          cancelToken: cancelToken,
          hwidHeaders: hwidHeaders,
          skipUserAgents: {initialUa},
          pinnedUserAgent: pinnedUserAgent,
          filterMetadataNames: filterMetadataNames,
        );
        if (parsedWithClientUa != null) {
          return parsedWithClientUa;
        }
      }

      // только если сервер ответил: молчащий хост другой клиент не оживит, а каждый кандидат ждёт 15 с
      if (e.response != null && errStatus != HttpStatus.tooManyRequests) {
        try {
          final parsedViaHttpClient = await tryFetchWithHttpClientFallback(
            url,
            hwid: hwid,
            hwidHeaders: hwidHeaders,
            pinnedUserAgent: pinnedUserAgent,
            filterMetadataNames: filterMetadataNames,
          );
          if (parsedViaHttpClient != null) {
            return parsedViaHttpClient;
          }
        } on FormatException catch (fe) {
          throw SubscriptionFetchException(fe.message, url: url, cause: fe);
        }
      }

      // сбой сокета или TLS посреди обмена dio отдаёт как unknown, он разовый
      final isRetryable =
          e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.connectionError ||
          (e.type == DioExceptionType.unknown && e.error is IOException);

      if (isRetryable && attempt == 0) {
        await Future<void>.delayed(const Duration(seconds: 2));
        return _fetchWithRetry(
          url,
          cancelToken: cancelToken,
          attempt: 1,
          hwid: hwid,
          hwidHeaders: hwidHeaders,
          savedUserAgent: savedUserAgent,
          pinnedUserAgent: pinnedUserAgent,
          filterMetadataNames: filterMetadataNames,
        );
      }

      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout) {
        throw RequestTimeoutException('Request timed out', cause: e);
      }
      final status = e.response?.statusCode;
      if (status != null && status >= 400) {
        throw SubscriptionFetchException('HTTP $status', url: url, cause: e);
      }
      throw SubscriptionFetchException(
        e.message ?? 'Network error',
        url: url,
        cause: e,
      );
    }
  }

  Future<SubscriptionFetchResult?> _tryParseFromErrorResponse(
    DioException e, {
    bool filterMetadataNames = true,
  }) async {
    final response = e.response;
    if (response == null) {
      return null;
    }

    final status = response.statusCode ?? 0;
    if (status < 400) {
      return null;
    }

    final raw = response.data;
    final body = raw is String ? raw : (raw?.toString() ?? '');
    _throwIfBodyTooLarge(body, url: e.requestOptions.uri.toString());
    if (body.trim().isEmpty) {
      return null;
    }

    try {
      final headerMeta = _parseUserInfoHeader(response.headers);
      final needMeta =
          headerMeta.usedBytes == null ||
          headerMeta.totalBytes == null ||
          headerMeta.expiresAt == null;
      final payload = await _parsePayloadOffThread(
        body,
        headerProfile: _parseProfileHeaders(response.headers),
        needMeta: needMeta,
        includeSkippedSummary: false,
        filterMetadataNames: filterMetadataNames,
      );
      if (payload.configs.isEmpty) {
        return null;
      }
      if (payload.templateError != null) {
        AppLogger.instance.warn(
          'Clash template not parsed: ${payload.templateError}',
        );
      }
      final bodyMeta = payload.meta;
      return SubscriptionFetchResult(
        configs: payload.configs,
        usedBytes: headerMeta.usedBytes ?? bodyMeta?.usedBytes,
        totalBytes: headerMeta.totalBytes ?? bodyMeta?.totalBytes,
        expiresAt: headerMeta.expiresAt ?? bodyMeta?.expiresAt,
        hasUserInfo:
            _hasUserInfoHeader(response.headers) ||
            SubscriptionBodyParser.hasBodyUserInfoLine(body),
        usedUserAgent: null,
        profile: payload.profile,
        routing: resolveProviderRouting(
          payload.bodyRouting,
          (name) => response.headers.value(name),
        ),
        clashTemplate: payload.clashTemplate,
      );
    } on FormatException catch (fe) {
      if (_isAccountStateRefusal(fe)) {
        throw SubscriptionFetchException(
          fe.message,
          url: e.requestOptions.uri.toString(),
          cause: fe,
        );
      }
      return null;
    } on Object {
      return null;
    }
  }

  Future<SubscriptionFetchResult?> _tryParseWithClientUserAgents(
    String url, {
    CancelToken? cancelToken,
    required Map<String, String> hwidHeaders,
    Set<String> skipUserAgents = const {},
    String? pinnedUserAgent,
    bool filterMetadataNames = true,
  }) async {
    final response = await _retryWithSubscriptionUserAgents(
      url,
      cancelToken: cancelToken,
      hwidHeaders: hwidHeaders,
      skipUserAgents: skipUserAgents,
      pinnedUserAgent: pinnedUserAgent,
      filterMetadataNames: filterMetadataNames,
    );
    if (response == null) {
      return null;
    }
    _throwIfRemnawaveHwidHeadersIndicateError(response.headers, url: url);

    final body = response.data ?? '';
    _throwIfBodyTooLarge(body, url: url);

    final headerMeta = _parseUserInfoHeader(response.headers);
    final needMeta =
        headerMeta.usedBytes == null ||
        headerMeta.totalBytes == null ||
        headerMeta.expiresAt == null;
    final _ParsedSubscriptionPayload payload;
    try {
      payload = await _parsePayloadOffThread(
        body,
        headerProfile: _parseProfileHeaders(response.headers),
        needMeta: needMeta,
        includeSkippedSummary: false,
        filterMetadataNames: filterMetadataNames,
      );
    } on FormatException {
      return null;
    }
    if (payload.configs.isEmpty) {
      return null;
    }
    if (payload.templateError != null) {
      AppLogger.instance.warn(
        'Clash template not parsed: ${payload.templateError}',
      );
    }
    final bodyMeta = payload.meta;
    return SubscriptionFetchResult(
      configs: payload.configs,
      usedBytes: headerMeta.usedBytes ?? bodyMeta?.usedBytes,
      totalBytes: headerMeta.totalBytes ?? bodyMeta?.totalBytes,
      expiresAt: headerMeta.expiresAt ?? bodyMeta?.expiresAt,
      usedUserAgent: response.requestOptions.headers['User-Agent'] as String?,
      profile: payload.profile,
      routing: resolveProviderRouting(
        payload.bodyRouting,
        (name) => response.headers.value(name),
      ),
      clashTemplate: payload.clashTemplate,
    );
  }

  @visibleForTesting
  Future<SubscriptionFetchResult?> tryFetchWithHttpClientFallback(
    String url, {
    required String? hwid,
    Map<String, String>? hwidHeaders,
    String? pinnedUserAgent,
    Duration requestTimeout = const Duration(seconds: 20),
    bool? filterMetadataNames,
  }) async {
    final shouldFilterMetadataNames =
        filterMetadataNames ??
        (await _storage.getSettings()).filterMetadataServers;
    final effectiveHwidHeaders =
        hwidHeaders ??
        (hwid == null
            ? const <String, String>{}
            : await _buildRemnawaveHeaders(hwid));
    final candidates = _fallbackUrlCandidates(url, hwid);
    FormatException? lastFormatError;
    candidateLoop:
    for (final candidate in candidates) {
      for (var authAttempt = 0; authAttempt < 2; authAttempt++) {
        HttpClient? client;
        int? responseStatus;
        final sentGen = Socks5Credentials().generation;
        try {
          client = _httpClientFactory()
            ..connectionTimeout = const Duration(seconds: 15);
          // свой клиент мимо dio, прокси и привязка проверенного IP ему отдельно
          final resolveProxy = _localProxyPort;
          if (_usesRealNetwork) {
            configureHttpClientWithSafePinning(
              client,
              localProxyPort: resolveProxy,
              settingsResolver: () => _storage.cachedSettings,
            );
          } else if (resolveProxy != null) {
            configureHttpClientForLocalVpnProxy(client, resolveProxy);
          }
          var currentUri = Uri.parse(candidate);
          late HttpClientResponse resp;
          var abortedRedirect = false;
          for (var hop = 0; ; hop++) {
            await _ensureSafeHop(currentUri.toString());
            final req = await client.getUrl(currentUri).timeout(requestTimeout);
            req.headers.set(
              HttpHeaders.userAgentHeader,
              pinnedUserAgent ?? browserUserAgent,
            );
            req.headers.set(HttpHeaders.acceptHeader, '*/*');
            req.headers.set(HttpHeaders.acceptLanguageHeader, 'en-US,en;q=0.9');
            req.headers.set('Cache-Control', 'no-cache');
            req.headers.set('Pragma', 'no-cache');
            req.headers.set('Upgrade-Insecure-Requests', '1');
            effectiveHwidHeaders.forEach(req.headers.set);
            req.followRedirects = false;

            resp = await req.close().timeout(const Duration(seconds: 30));
            responseStatus = resp.statusCode;
            if (!_redirectCodes.contains(resp.statusCode)) break;
            final location = resp.headers
                .value(HttpHeaders.locationHeader)
                ?.trim();
            await discardResponseBody(resp);
            if (location == null || location.isEmpty || hop >= 8) {
              abortedRedirect = true;
              break;
            }
            currentUri = currentUri.resolve(location);
            await _ensureSafeHop(currentUri.toString());
          }
          if (abortedRedirect) continue candidateLoop;
          if (resp.statusCode == HttpStatus.proxyAuthenticationRequired &&
              authAttempt == 0 &&
              resolveProxy?.call() != null &&
              localProxyCredentialsSync != null) {
            await discardResponseBody(resp);
            client.close(force: true);
            client = null;
            await localProxyCredentialsSync!();
            if (Socks5Credentials().generation != sentGen) {
              continue;
            }
            continue candidateLoop;
          }
          final responseHeaders = <String, List<String>>{};
          resp.headers.forEach((k, v) {
            responseHeaders[k] = v;
          });
          final dioLikeHeaders = Headers.fromMap(responseHeaders);
          _throwIfRemnawaveHwidHeadersIndicateError(
            dioLikeHeaders,
            url: candidate,
          );
          final bytes = await _readBodyBytes(resp, url: candidate);
          final body = await _decodeHttpBody(
            bytes,
            dioLikeHeaders,
            url: candidate,
          );
          if (body.trim().isEmpty) continue candidateLoop;
          final contentType =
              (resp.headers.contentType?.mimeType ??
                      dioLikeHeaders.value('content-type') ??
                      '')
                  .toLowerCase();
          final looksLikeHtml = _hasHtmlMarkup(body);
          // без содержимого: в теле ключи серверов, а лог пересылают при жалобах
          AppLogger.instance.debug(
            'HttpClient fallback candidate response: $candidate '
            '(status=${resp.statusCode}, type=$contentType, len=${body.length}, html=$looksLikeHtml)',
          );

          final hwidError = _detectHwidGateMessage(body);
          if (hwidError != null) {
            lastFormatError = FormatException(hwidError);
            continue candidateLoop;
          }

          final headerMeta = _parseUserInfoHeader(dioLikeHeaders);
          final needMeta =
              headerMeta.usedBytes == null ||
              headerMeta.totalBytes == null ||
              headerMeta.expiresAt == null;
          final headerProfile = _parseProfileHeaders(dioLikeHeaders);
          _ParsedSubscriptionPayload? payload;
          if (looksLikeHtml) {
            var htmlConfigs =
                SubscriptionBodyParser.extractConfigsFromHtml(
                  body,
                  filterMetadataNames: shouldFilterMetadataNames,
                ) ??
                const [];
            if (htmlConfigs.isEmpty && resp.statusCode < 400) {
              htmlConfigs = await _crawlHtmlForSubscriptionConfigs(
                html: body,
                pageUrl: currentUri.toString(),
                userAgent: pinnedUserAgent ?? browserUserAgent,
                hwidHeaders: effectiveHwidHeaders,
                filterMetadataNames: shouldFilterMetadataNames,
              );
            }
            if (htmlConfigs.isNotEmpty) {
              payload = await _enrichHtmlPayloadOffThread(
                body,
                configs: htmlConfigs,
                headerProfile: headerProfile,
                needMeta: needMeta,
              );
            }
          } else {
            try {
              payload = await _parsePayloadOffThread(
                body,
                headerProfile: headerProfile,
                needMeta: needMeta,
                includeSkippedSummary: false,
                filterMetadataNames: shouldFilterMetadataNames,
              );
            } on FormatException {
              final htmlConfigs =
                  SubscriptionBodyParser.extractConfigsFromHtml(
                    body,
                    filterMetadataNames: shouldFilterMetadataNames,
                  ) ??
                  const [];
              if (htmlConfigs.isEmpty) rethrow;
              payload = await _enrichHtmlPayloadOffThread(
                body,
                configs: htmlConfigs,
                headerProfile: headerProfile,
                needMeta: needMeta,
              );
            }
          }
          if (payload == null || payload.configs.isEmpty) {
            continue candidateLoop;
          }
          if (payload.templateError != null) {
            AppLogger.instance.warn(
              'Clash template not parsed: ${payload.templateError}',
            );
          }
          final bodyMeta = payload.meta;
          return SubscriptionFetchResult(
            configs: payload.configs,
            usedBytes: headerMeta.usedBytes ?? bodyMeta?.usedBytes,
            totalBytes: headerMeta.totalBytes ?? bodyMeta?.totalBytes,
            expiresAt: headerMeta.expiresAt ?? bodyMeta?.expiresAt,
            usedUserAgent: null,
            profile: payload.profile,
            routing: resolveProviderRouting(
              payload.bodyRouting,
              (name) => dioLikeHeaders.value(name),
            ),
            clashTemplate: payload.clashTemplate,
          );
        } on _ResponseTooLargeException {
          rethrow;
        } on _UnsafeUrlException {
          rethrow;
        } on SubscriptionFetchException {
          rethrow;
        } on Object catch (e, st) {
          if (authAttempt == 0 &&
              isLocalProxyAuthRefusal(e) &&
              _localProxyPort?.call() != null &&
              localProxyCredentialsSync != null) {
            client?.close(force: true);
            client = null;
            await localProxyCredentialsSync!();
            if (Socks5Credentials().generation != sentGen) {
              continue;
            }
          }
          if (e is FormatException) {
            final isGenericNoLinks = e.message.startsWith(
              'No supported proxy links found',
            );
            if (_isAccountStateRefusal(e) ||
                ((responseStatus ?? 0) < 400 &&
                    (candidate == candidates.first || !isGenericNoLinks))) {
              lastFormatError = e;
            }
            continue candidateLoop;
          }
          AppLogger.instance.debug(
            'HttpClient fallback candidate failed: $candidate',
            error: e,
            stackTrace: st,
          );
          continue candidateLoop;
        } finally {
          client?.close(force: true);
        }
      }
    }
    if (lastFormatError != null) {
      throw lastFormatError;
    }
    return null;
  }

  static Future<List<int>> _readBodyBytes(
    Stream<List<int>> body, {
    required String url,
  }) async {
    final bytes = BytesBuilder();
    await for (final chunk in _limitedBody(body, url: url)) {
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  // Dio собирает plain-ответ целиком, поэтому ограничиваем ещё поток адаптера
  static Stream<T> _limitedBody<T extends List<int>>(
    Stream<T> body, {
    required String url,
  }) async* {
    var length = 0;
    await for (final chunk in body) {
      length += chunk.length;
      if (length > _maxBodyLength) throw _ResponseTooLargeException(url);
      yield chunk;
    }
  }

  static Future<String> _decodeHttpBody(
    List<int> bytes,
    Headers headers, {
    required String url,
  }) async {
    if (bytes.isEmpty) return '';
    final encoding = (headers.value('content-encoding') ?? '').toLowerCase();
    var data = bytes;
    try {
      if (encoding.contains('gzip')) {
        data = await _readBodyBytes(
          gzip.decoder.bind(Stream.value(data)),
          url: url,
        );
      } else if (encoding.contains('deflate')) {
        data = await _readBodyBytes(
          zlib.decoder.bind(Stream.value(data)),
          url: url,
        );
      } else if (data.length >= 2 && data[0] == 0x1f && data[1] == 0x8b) {
        data = await _readBodyBytes(
          gzip.decoder.bind(Stream.value(data)),
          url: url,
        );
      }
    } on _ResponseTooLargeException {
      rethrow;
    } on Object catch (e) {
      AppLogger.instance.debug('Subscription body not decompressed', error: e);
    }
    try {
      return utf8.decode(data, allowMalformed: true);
    } on Object {
      return latin1.decode(data, allowInvalid: true);
    }
  }

  List<String> _fallbackUrlCandidates(String url, String? hwid) {
    final out = <String>{url};
    final uri = Uri.tryParse(url);
    if (uri == null) return out.toList();

    if (!uri.path.endsWith('/')) {
      out.add(uri.replace(path: '${uri.path}/').toString());
    } else {
      final p = uri.path.substring(0, uri.path.length - 1);
      out.add(uri.replace(path: p.isEmpty ? '/' : p).toString());
    }

    // http-вариант не пробуем: в URL токен, а в заголовках hwid.
    // query-вариант только для одного проблемного домена
    final host = uri.host.toLowerCase();
    if (hwid != null && host.contains('warriorofblacksun.run')) {
      out.add(_appendHwidQuery(url, hwid));
    }
    return out.toList();
  }

  bool _shouldRetryWithHwidQuery(Object e) {
    final msg = e.toString().toLowerCase();
    return msg.contains('service links') ||
        msg.contains('hwid') ||
        msg.contains('enable/bind');
  }

  String _appendHwidQuery(String url, String hwid) {
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    final qp = Map<String, String>.from(uri.queryParameters);
    qp.putIfAbsent('hwid', () => hwid);
    qp.putIfAbsent('device_id', () => hwid);
    qp.putIfAbsent('deviceId', () => hwid);
    return uri.replace(queryParameters: qp).toString();
  }

  String? _detectHwidGateMessage(String body) {
    // только конкретные фразы: голое hwid ловило html заглушек
    final lower = body.toLowerCase();
    if (lower.contains('turn on hwid') ||
        lower.contains('enable hwid') ||
        lower.contains('bind hwid') ||
        lower.contains('hwid required') ||
        lower.contains('hwid is required')) {
      return 'Provider requires HWID binding for this client. '
          'Enable/bind HWID in provider panel and try updating subscription again.';
    }
    return null;
  }

  Options _hwidOptions(Map<String, String> headers) =>
      Options(headers: headers);

  // подставной HWID не кэшируем и не сохраняем, иначе он станет HWID устройства для всех подписок
  Future<String> _getOrCreateHwid({String? override}) async {
    final custom = override?.trim();
    if (custom != null && custom.isNotEmpty) return custom;

    if (_cachedHwid != null && _cachedHwid!.isNotEmpty) return _cachedHwid!;

    String? androidId;
    if (Platform.isAndroid) {
      try {
        androidId = (await _platform.invokeMethod<String>(
          'getAndroidId',
        ))?.trim().toLowerCase();
      } on Object {
        androidId = null;
      }
    }

    final fromStorage = (_storage.getHwid() ?? '').trim().toLowerCase();

    if (androidId != null && androidId.isNotEmpty) {
      if (fromStorage != androidId) {
        await _storage.setHwid(androidId);
      }
      _cachedHwid = androidId;
      return androidId;
    }

    if (fromStorage.isNotEmpty) {
      _cachedHwid = fromStorage;
      return fromStorage;
    }

    final created = const Uuid().v4().replaceAll('-', '');
    await _storage.setHwid(created);
    _cachedHwid = created;
    return created;
  }

  Future<Map<String, String>> _buildRemnawaveHeaders(
    String hwid, {
    String? overrideOs,
    String? overrideModel,
    String? overrideOsVersion,
  }) async {
    final os =
        _trimmedOrNull(overrideOs) ??
        (Platform.isAndroid
            ? 'Android'
            : Platform.isIOS
            ? 'iOS'
            : Platform.isWindows
            ? 'Windows'
            : Platform.isMacOS
            ? 'macOS'
            : Platform.isLinux
            ? 'Linux'
            : Platform.operatingSystem);
    final model = _trimmedOrNull(overrideModel) ?? await _getDeviceModel();
    final osVersion =
        _trimmedOrNull(overrideOsVersion) ?? Platform.operatingSystemVersion;
    // только ASCII: на русской Windows версия ОС кириллицей, и dart:io роняет запрос до сети
    final osAscii = _asciiHeaderValue(os, fallback: Platform.operatingSystem);
    final verAscii = _asciiHeaderValue(osVersion, fallback: 'unknown');
    final modelAscii = _asciiHeaderValue(model, fallback: 'Unknown Device');
    return {
      'x-hwid': hwid,
      'X-HWID': hwid,
      'hwid': hwid,
      'x-device-os': osAscii,
      'X-Device-Os': osAscii,
      'x-ver-os': verAscii,
      'X-Ver-Os': verAscii,
      'x-device-model': modelAscii,
      'X-Device-Model': modelAscii,
    };
  }

  static String _asciiHeaderValue(String value, {required String fallback}) {
    final cleaned = value
        .replaceAll(RegExp(r'[^\x20-\x7E]'), '')
        .replaceAll('""', '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return RegExp(r'[A-Za-z0-9]').hasMatch(cleaned) ? cleaned : fallback;
  }

  static String? _asciiHeaderValueOrNull(String? value) {
    final trimmed = _trimmedOrNull(value);
    if (trimmed == null) return null;
    final cleaned = _asciiHeaderValue(trimmed, fallback: '');
    return cleaned.isEmpty ? null : cleaned;
  }

  static String? _trimmedOrNull(String? value) {
    final trimmed = value?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  Future<String> _getDeviceModel() async {
    if (_cachedDeviceModel != null && _cachedDeviceModel!.isNotEmpty) {
      return _cachedDeviceModel!;
    }
    if (Platform.isWindows) {
      final host = Platform.localHostname.trim();
      _cachedDeviceModel = host.isNotEmpty ? host : 'Windows PC';
      return _cachedDeviceModel!;
    }
    try {
      final model = await _platform.invokeMethod<String>('getDeviceModel');
      if (model != null && model.trim().isNotEmpty) {
        _cachedDeviceModel = model.trim();
        return _cachedDeviceModel!;
      }
    } on Object {
      // ниже запасное имя
    }
    _cachedDeviceModel = Platform.isAndroid
        ? 'Android Device'
        : Platform.isMacOS
        ? (Platform.localHostname.trim().isNotEmpty
              ? Platform.localHostname.trim()
              : 'Mac')
        : 'Unknown Device';
    return _cachedDeviceModel!;
  }

  static bool _isAccountStateRefusal(FormatException error) {
    final msg = error.message.toLowerCase();
    return msg.contains('device limit reached') ||
        msg.contains('traffic limit reached') ||
        msg.contains('subscription has expired') ||
        msg.contains('no hosts are configured');
  }

  static bool _hasHtmlMarkup(String body) {
    final trimmed = body.trimLeft();
    if (trimmed.isEmpty) return false;
    if (trimmed.startsWith('<')) return true;
    final lower = trimmed.toLowerCase();
    return lower.contains('<!doctype html') || lower.contains('<html');
  }

  static bool _headerEquals(Headers headers, String name, String expected) {
    final values = headers[name];
    if (values == null) return false;
    for (final v in values) {
      for (final part in v.split(',')) {
        if (part.trim().toLowerCase() == expected) return true;
      }
    }
    return false;
  }

  void _throwIfRemnawaveHwidHeadersIndicateError(
    Headers headers, {
    required String url,
    bool hwidEnabled = true,
  }) {
    if (_headerEquals(headers, 'x-device-error', 'limit_reached')) {
      throw SubscriptionFetchException(
        'Provider device limit reached for this subscription. Remove old device in panel or raise limit.',
        url: url,
      );
    }
    final maxReached =
        _headerEquals(headers, 'x-hwid-max-devices-reached', 'true') ||
        _headerEquals(headers, 'x-hwid-limit', 'true');
    if (maxReached) {
      throw SubscriptionFetchException(
        'Remnawave device limit reached for this subscription. Remove old device in panel or raise limit.',
        url: url,
      );
    }
    final active = _headerEquals(headers, 'x-hwid-active', 'true');
    if ((active || hwidEnabled) &&
        _headerEquals(headers, 'x-hwid-not-supported', 'true')) {
      throw SubscriptionFetchException(
        'Remnawave requires HWID, but server marked this client as not supported.',
        url: url,
      );
    }
  }

  @visibleForTesting
  static SubscriptionProfileHeaders parseProfileHeadersForTest(
    Headers headers,
  ) => _parseProfileHeaders(headers);

  static SubscriptionProfileHeaders _parseProfileHeaders(Headers headers) {
    String? pick(List<String> names) {
      for (final n in names) {
        final v = headers.value(n)?.trim();
        if (v != null && v.isNotEmpty) return v;
      }
      return null;
    }

    final interval = int.tryParse(
      pick(['profile-update-interval', 'update-interval']) ?? '',
    );

    return SubscriptionProfileHeaders(
      title: _decodeHeaderText(pick(['profile-title', 'profile_title'])),
      announce: _decodeHeaderText(pick(['announce', 'profile-announce'])),
      supportUrl: _sanitizeUrl(pick(['support-url', 'profile-support-url'])),
      webPageUrl: _sanitizeUrl(
        pick(['profile-web-page-url', 'profile-webpage-url']),
      ),
      updateIntervalHours: (interval != null && interval > 0) ? interval : null,
      newUrl: _sanitizeUrl(pick(['new-url'])),
      newDomain: pick(['new-domain']),
      fallbackUrl: _sanitizeUrl(pick(['fallback-url'])),
      remindExpiry: _isOn(pick(['notification-subs-expire'])),
    );
  }

  // у Happ включает true или 1, любое другое значение выключает
  static bool _isOn(String? raw) {
    final v = raw?.trim().toLowerCase();
    return v == '1' || v == 'true';
  }

  // голый base64 только если раскодировался в осмысленный текст: Announce тоже валидный base64
  static String? _decodeHeaderText(String? raw) {
    if (raw == null || raw.isEmpty) return null;

    String? tryDecode(String s) {
      var normalized = s
          .replaceAll(RegExp(r'\s'), '')
          .replaceAll('-', '+')
          .replaceAll('_', '/');
      if (normalized.isEmpty) return null;
      final pad = normalized.length % 4;
      if (pad != 0) {
        normalized = normalized.padRight(normalized.length + (4 - pad), '=');
      }
      try {
        final bytes = base64.decode(normalized);
        if (bytes.isEmpty) return null;
        final text = utf8.decode(bytes, allowMalformed: false).trim();
        if (text.isEmpty) return null;
        if (text.runes.any((r) => r < 0x20 && r != 0x0A && r != 0x09)) {
          return null;
        }
        return text;
      } catch (_) {
        return null;
      }
    }

    const prefix = 'base64:';
    if (raw.toLowerCase().startsWith(prefix)) {
      return tryDecode(raw.substring(prefix.length)) ??
          raw.substring(prefix.length);
    }
    if (raw.length >= 8 && RegExp(r'^[A-Za-z0-9+/_=-]+$').hasMatch(raw)) {
      final decoded = tryDecode(raw);
      if (decoded != null) return decoded;
    }
    if (raw.contains('%')) {
      final percentRun = RegExp(r'(?:%[0-9A-Fa-f]{2})+');
      if (percentRun.hasMatch(raw)) {
        return raw.replaceAllMapped(percentRun, (m) {
          try {
            final decoded = Uri.decodeComponent(m.group(0)!);
            final hasControl = decoded.runes.any(
              (r) => r < 0x20 && r != 0x09 && r != 0x0A,
            );
            return hasControl ? m.group(0)! : decoded;
          } catch (_) {
            return m.group(0)!;
          }
        });
      }
    }
    return raw;
  }

  // только http(s): ссылка приходит с чужого сервера и открывается в браузере
  static String? _sanitizeUrl(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) return null;
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    return uri.toString();
  }

  static bool _hasUserInfoHeader(Headers headers) {
    final userInfo =
        headers.value('x-subscription-userinfo') ??
        headers.value('subscription-userinfo') ??
        headers.value('userinfo') ??
        headers.value('x-userinfo');
    return userInfo != null && userInfo.trim().isNotEmpty;
  }

  static ({int? usedBytes, int? totalBytes, DateTime? expiresAt})
  _parseUserInfoHeader(Headers headers) {
    final userInfo =
        headers.value('x-subscription-userinfo') ??
        headers.value('subscription-userinfo') ??
        headers.value('userinfo') ??
        headers.value('x-userinfo');
    if (userInfo == null || userInfo.isEmpty) {
      return (usedBytes: null, totalBytes: null, expiresAt: null);
    }
    return SubscriptionBodyParser.parseUserInfoString(userInfo);
  }

  Future<Response<String>?> _retryWithSubscriptionUserAgents(
    String url, {
    CancelToken? cancelToken,
    required Map<String, String> hwidHeaders,
    Set<String> skipUserAgents = const {},
    String? pinnedUserAgent,
    bool filterMetadataNames = true,
  }) async {
    if (pinnedUserAgent != null) return null;
    final userAgents = <String>[
      await appUserAgent(),
      ...clientUserAgents,
      browserUserAgent,
    ];

    for (final ua in userAgents) {
      if (skipUserAgents.contains(ua)) continue;
      try {
        final resp = await _getSubscription(
          url,
          cancelToken: cancelToken,
          options: Options(
            headers: {
              'User-Agent': ua,
              'Accept': 'text/plain,*/*',
              ...hwidHeaders,
            },
          ),
        );
        _throwIfRemnawaveHwidHeadersIndicateError(resp.headers, url: url);
        if (resp.statusCode != 200) continue;
        final body = resp.data ?? '';
        _throwIfBodyTooLarge(body, url: url);
        if (_hasHtmlMarkup(body)) continue;
        final type = (resp.headers.value('content-type') ?? '').toLowerCase();
        if (type.contains('text/html')) {
          try {
            final parsed = await _parseBodyOffThread(
              body,
              filterMetadataNames: filterMetadataNames,
            );
            if (parsed.isEmpty) continue;
          } on Object {
            continue;
          }
        }
        return resp;
      } on _ResponseTooLargeException {
        rethrow;
      } on SubscriptionFetchException {
        rethrow;
      } on DioException catch (e) {
        if (e.response case final errResp?) {
          _throwIfRemnawaveHwidHeadersIndicateError(errResp.headers, url: url);
        }
        AppLogger.instance.debug(
          'Subscription fetch with UA $ua failed',
          error: e,
        );
      } on Object catch (e) {
        AppLogger.instance.debug(
          'Subscription fetch with UA $ua failed',
          error: e,
        );
      }
    }
    return null;
  }

  @visibleForTesting
  static String stableKeyForTest(String rawConfig) => _stableKey(rawConfig);

  static List<ServerItem> _mergeConcurrentMetadata({
    required Map<String, ServerItem> baselineById,
    required List<ServerItem> latestServers,
    required String subscriptionId,
    required Set<String> excludedProtocols,
    required List<ServerItem> reconciled,
  }) {
    final latestById = <String, ServerItem>{
      for (final s in latestServers)
        if (s.subscriptionId == subscriptionId) s.id: s,
    };
    if (latestById.isEmpty) return reconciled;
    final usedIds = <String>{};
    final out = <ServerItem>[];
    for (var item in reconciled) {
      usedIds.add(item.id);
      final base = baselineById[item.id];
      final live = latestById[item.id];
      if (live != null && live.configOverridden) {
        if (!excludedProtocols.contains(protocolFilterKey(live.protocol))) {
          out.add(live);
        }
        continue;
      }
      if (base != null && live != null && !identical(base, live)) {
        if (base.configOverridden && !live.configOverridden) {
          item = item.copyWith(configOverridden: false);
        }
        if (live.lastTestedAt != base.lastTestedAt ||
            live.pingMs != base.pingMs ||
            live.lastPingType != base.lastPingType) {
          item = item.copyWith(
            pingMs: live.pingMs,
            lastTestedAt: live.lastTestedAt,
            lastPingType: live.lastPingType,
            pingSamples: live.pingSamples,
          );
        }
        if (live.pinnedAt != base.pinnedAt) {
          item = item.copyWith(pinnedAt: live.pinnedAt);
        }
        if (live.customName != base.customName) {
          item = item.copyWith(customName: live.customName);
        }
        if (live.autoSkip != base.autoSkip) {
          item = item.copyWith(autoSkip: live.autoSkip);
        }
        if (live.pinnedExitTag != base.pinnedExitTag) {
          item = item.copyWith(
            pinnedExitTag: _retainedPinnedExit(live.pinnedExitTag, item.config),
          );
        }
        if (item.config == live.config &&
            (live.ipv6CheckedAt != base.ipv6CheckedAt ||
                live.ipv6Exit != base.ipv6Exit)) {
          item = item.copyWith(
            ipv6Exit: live.ipv6Exit,
            ipv6CheckedAt: live.ipv6CheckedAt,
          );
        }
        if (live.namesFallbackAt != base.namesFallbackAt &&
            item.config == live.config) {
          item = item.copyWith(namesFallbackAt: live.namesFallbackAt);
        }
      }
      out.add(item);
    }
    for (final live in latestById.values) {
      if (live.configOverridden &&
          !usedIds.contains(live.id) &&
          !excludedProtocols.contains(protocolFilterKey(live.protocol))) {
        out.add(live);
      }
    }
    return out;
  }

  static ({
    String net,
    String endpoint,
    String hostHeader,
    String sni,
    String derivedName,
  })
  _transportHint(String rawConfig, ServerItem probe) {
    final derivedName = probe.derivedName;
    final trimmed = rawConfig.trim();
    if (CustomClashConfig.looksLikeClash(trimmed)) {
      final clash = CustomClashConfig.tryParse(trimmed);
      final p = clash?.proxies.firstOrNull;
      if (p != null) {
        final net = (p['network'] ?? p['net'] ?? '')
            .toString()
            .trim()
            .toLowerCase();
        String endpoint = '';
        String hostHeader = '';
        final wsOpts = p['ws-opts'];
        final grpcOpts = p['grpc-opts'];
        final h2Opts = p['h2-opts'];
        if (wsOpts is Map) {
          endpoint = (wsOpts['path'] ?? '').toString().trim();
          final headers = wsOpts['headers'];
          if (headers is Map) {
            hostHeader = (headers['Host'] ?? headers['host'] ?? '')
                .toString()
                .trim()
                .toLowerCase();
          }
        } else if (grpcOpts is Map) {
          endpoint = (grpcOpts['grpc-service-name'] ?? '').toString().trim();
        } else if (h2Opts is Map) {
          final path = h2Opts['path'];
          endpoint = path is List
              ? (path.firstOrNull ?? '').toString().trim()
              : (path ?? '').toString().trim();
          final h = h2Opts['host'];
          hostHeader = (h is List ? (h.firstOrNull ?? '') : (h ?? ''))
              .toString()
              .trim()
              .toLowerCase();
        }
        final sni = (p['servername'] ?? p['sni'] ?? '')
            .toString()
            .trim()
            .toLowerCase();
        return (
          net: net,
          endpoint: endpoint,
          hostHeader: hostHeader,
          sni: sni,
          derivedName: derivedName,
        );
      }
    }
    if (trimmed.toLowerCase().startsWith('vmess://')) {
      final json = ProxyLink.tryDecodeVmessJson(trimmed);
      if (json != null) {
        final net = (json['net'] ?? '').toString().trim().toLowerCase();
        final endpoint = (json['path'] ?? json['serviceName'] ?? '')
            .toString()
            .trim();
        final hostHeader = (json['host'] ?? '').toString().trim().toLowerCase();
        final sni = (json['sni'] ?? '').toString().trim().toLowerCase();
        return (
          net: net,
          endpoint: endpoint,
          hostHeader: hostHeader,
          sni: sni,
          derivedName: derivedName,
        );
      }
    }
    final parsed = ProxyLink.parseStandardUri(
      SubscriptionBodyParser.parsableUri(trimmed),
    );
    if (parsed != null) {
      Map<String, String> qp;
      try {
        qp = parsed.uri.queryParameters;
      } catch (_) {
        qp = const {};
      }
      String pick(List<String> keys) {
        for (final k in keys) {
          final v = (qp[k] ?? '').trim();
          if (v.isNotEmpty) return v;
        }
        return '';
      }

      final net = pick(['type', 'net']).toLowerCase();
      final endpoint = pick(['path', 'serviceName', 'seed']);
      final hostHeader = pick(['host', 'authority']).toLowerCase();
      final sni = pick(['sni', 'peer']).toLowerCase();
      return (
        net: net,
        endpoint: endpoint,
        hostHeader: hostHeader,
        sni: sni,
        derivedName: derivedName,
      );
    }
    return (
      net: '',
      endpoint: '',
      hostHeader: '',
      sni: '',
      derivedName: derivedName,
    );
  }

  static String? _retainedPinnedExit(String? tag, String config) {
    final trimmed = tag?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    final parsed = CustomXrayConfig.tryParse(config);
    if (parsed == null || !parsed.proxyOutboundTags.contains(trimmed)) {
      return null;
    }
    return trimmed;
  }

  static ({
    List<ServerItem> servers,
    Map<String, int> protocolCounts,
    String? activeConfig,
  })
  _reconcileSubscriptionServers(
    ({
      String subscriptionId,
      Set<String> excludedProtocols,
      String? activeId,
      List<ServerItem> oldServers,
      List<String> rawConfigs,
    })
    input,
  ) {
    final oldServers = input.oldServers;
    final stableKeys = <String, String>{};
    String stableKeyOf(String raw) =>
        stableKeys.putIfAbsent(raw, () => _stableKey(raw));
    final probes = <String, ServerItem>{
      for (final s in oldServers) s.config: s,
    };
    ServerItem probeOf(String raw) =>
        probes.putIfAbsent(raw, () => ServerItem.fromRaw(raw));

    final oldByStableKey = <String, List<ServerItem>>{};
    for (final s in oldServers) {
      oldByStableKey.putIfAbsent(stableKeyOf(s.config), () => []).add(s);
    }

    // точный дубль давал два сервера с одним id и duplicate ValueKey в списке;
    // выбранная или помеченная копия остаётся вместо первой, иначе выбор слетал бы при обновлении
    final activeConfig = oldServers
        .where((s) => s.id == input.activeId)
        .firstOrNull
        ?.config;
    final marked = {
      for (final s in oldServers)
        if (s.isPinned ||
            s.customName != null ||
            s.autoSkip ||
            s.pinnedExitTag != null)
          s.config,
    };
    final deduped = withoutNameCopies(
      input.rawConfigs,
      rank: (c) => c == activeConfig ? 2 : (marked.contains(c) ? 1 : 0),
    );
    final counts = <String, int>{};
    final kept = <String>[];
    for (final config in deduped) {
      final key = protocolFilterKey(probeOf(config).protocol);
      counts[key] = (counts[key] ?? 0) + 1;
      if (!input.excludedProtocols.contains(key)) kept.add(config);
    }
    // провайдер прислал одни выключенные: пустая подписка хуже, чем лишние серверы
    final uniqueConfigs = kept.isEmpty ? deduped : kept;

    final oldByExactConfig = <String, List<ServerItem>>{};
    final oldBySameKey = <String, List<ServerItem>>{};
    for (final s in oldServers) {
      oldByExactConfig.putIfAbsent(s.config, () => []).add(s);
      oldBySameKey.putIfAbsent(sameServerKeyOf(s.config), () => []).add(s);
    }

    final usedOldIds = <String>{};
    final matched = List<ServerItem?>.filled(uniqueConfigs.length, null);

    // проход 1: сначала точные совпадения и копии с тем же sameServerKey резервируют свои id
    for (var i = 0; i < uniqueConfigs.length; i++) {
      final config = uniqueConfigs[i];
      final exactCandidates = oldByExactConfig[config];
      if (exactCandidates != null) {
        for (final candidate in exactCandidates) {
          if (usedOldIds.add(candidate.id)) {
            matched[i] = candidate;
            break;
          }
        }
      }
    }
    for (var i = 0; i < uniqueConfigs.length; i++) {
      if (matched[i] != null) continue;
      final config = uniqueConfigs[i];
      final sameCandidates = oldBySameKey[sameServerKeyOf(config)];
      if (sameCandidates != null) {
        for (final candidate in sameCandidates) {
          if (usedOldIds.add(candidate.id)) {
            matched[i] = candidate.configOverridden
                ? candidate
                : candidate.copyWith(
                    config: config,
                    pinnedExitTag: candidate.config == config
                        ? candidate.pinnedExitTag
                        : _retainedPinnedExit(candidate.pinnedExitTag, config),
                  );
            break;
          }
        }
      }
    }

    // проход 2: среди серверов с общим stableKey выбираем лучший по транспорту/пути/SNI/имени
    final hints =
        <
          String,
          ({
            String net,
            String endpoint,
            String hostHeader,
            String sni,
            String derivedName,
          })
        >{};
    ({
      String net,
      String endpoint,
      String hostHeader,
      String sni,
      String derivedName,
    })
    hintOf(String raw) =>
        hints.putIfAbsent(raw, () => _transportHint(raw, probeOf(raw)));

    for (var i = 0; i < uniqueConfigs.length; i++) {
      if (matched[i] != null) continue;
      final config = uniqueConfigs[i];
      final bucket = oldByStableKey[stableKeyOf(config)];
      if (bucket == null) continue;
      final available = [
        for (final cand in bucket)
          if (!usedOldIds.contains(cand.id)) cand,
      ];
      if (available.isEmpty) continue;
      ServerItem chosen;
      if (available.length == 1) {
        chosen = available.single;
      } else {
        final want = hintOf(config);
        final nameCounts = <String, int>{};
        for (final cand in available) {
          final n = hintOf(cand.config).derivedName;
          nameCounts[n] = (nameCounts[n] ?? 0) + 1;
        }
        var bestScore = -1;
        chosen = available.first;
        for (final cand in available) {
          final got = hintOf(cand.config);
          var score = 0;
          if (got.net == want.net &&
              got.endpoint == want.endpoint &&
              got.hostHeader == want.hostHeader &&
              got.sni == want.sni &&
              got.derivedName == want.derivedName) {
            score = 4;
          } else if (got.net == want.net &&
              got.endpoint == want.endpoint &&
              got.hostHeader == want.hostHeader &&
              (want.net.isNotEmpty ||
                  want.endpoint.isNotEmpty ||
                  want.hostHeader.isNotEmpty)) {
            score = 3;
          } else if ((got.net == want.net &&
                  want.sni.isNotEmpty &&
                  got.sni == want.sni) ||
              (want.derivedName.isNotEmpty &&
                  got.derivedName == want.derivedName &&
                  nameCounts[got.derivedName] == 1)) {
            score = 2;
          } else if (want.net.isNotEmpty && got.net == want.net) {
            score = 1;
          }
          if (score > bestScore) {
            bestScore = score;
            chosen = cand;
          }
        }
      }
      usedOldIds.add(chosen.id);
      matched[i] = chosen.configOverridden
          ? chosen
          : chosen.copyWith(
              config: config,
              namesFallbackAt: null,
              pinnedExitTag: chosen.config == config
                  ? chosen.pinnedExitTag
                  : _retainedPinnedExit(chosen.pinnedExitTag, config),
            );
    }

    // провайдер сменил адрес, uuid или первый выход json-сервера: узнаём по имени и протоколу,
    // иначе сервер приходил новым, без пинга и выбранным сервером переставал быть
    String nameKey(String config) {
      final probe = probeOf(config);
      return '${protocolFilterKey(probe.protocol)}|${probe.derivedName}';
    }

    final unmatchedOld = <String, List<ServerItem>>{};
    for (final s in oldServers) {
      if (usedOldIds.contains(s.id) || s.configOverridden) continue;
      unmatchedOld.putIfAbsent(nameKey(s.config), () => []).add(s);
    }
    final unmatchedNew = <String, int>{};
    for (var i = 0; i < matched.length; i++) {
      if (matched[i] != null) continue;
      final key = nameKey(uniqueConfigs[i]);
      unmatchedNew[key] = (unmatchedNew[key] ?? 0) + 1;
    }

    ServerItem byName(String config) {
      final key = nameKey(config);
      final same = unmatchedOld[key];
      // два сервера с одним именем по имени не различить
      if (same != null &&
          same.length == 1 &&
          unmatchedNew[key] == 1 &&
          usedOldIds.add(same.single.id)) {
        return same.single.copyWith(
          config: config,
          namesFallbackAt: null,
          pinnedExitTag: same.single.config == config
              ? same.single.pinnedExitTag
              : _retainedPinnedExit(same.single.pinnedExitTag, config),
        );
      }
      return ServerItem.fromRaw(config, subscriptionId: input.subscriptionId);
    }

    final servers = [
      for (var i = 0; i < matched.length; i++)
        matched[i] ?? byName(uniqueConfigs[i]),
    ];

    // правленные руками серверы, разошедшиеся по ключу, обновление не стирает
    servers.addAll(
      oldServers.where(
        (s) =>
            s.configOverridden &&
            !usedOldIds.contains(s.id) &&
            !input.excludedProtocols.contains(protocolFilterKey(s.protocol)),
      ),
    );

    return (
      servers: servers,
      protocolCounts: counts,
      activeConfig: activeConfig,
    );
  }

  static Future<List<String>> _parseBodyOffThread(
    String content, {
    bool filterMetadataNames = true,
  }) => OffUiIsolate.run(_parseBodySync, (
    content: content,
    filterMetadataNames: filterMetadataNames,
  ), debugName: 'parseSubscriptionBody');

  static List<String> _parseBodySync(
    ({String content, bool filterMetadataNames}) input,
  ) => SubscriptionBodyParser.parseBody(
    input.content,
    filterMetadataNames: input.filterMetadataNames,
  );

  static Future<_ParsedSubscriptionPayload> _parsePayloadOffThread(
    String body, {
    required SubscriptionProfileHeaders headerProfile,
    required bool needMeta,
    required bool includeSkippedSummary,
    bool filterMetadataNames = true,
  }) => OffUiIsolate.run(_parsePayloadSync, (
    body: body,
    headerProfile: headerProfile,
    needMeta: needMeta,
    includeSkippedSummary: includeSkippedSummary,
    filterMetadataNames: filterMetadataNames,
  ), debugName: 'parseSubscriptionPayload');

  static Future<_ParsedSubscriptionPayload> _enrichHtmlPayloadOffThread(
    String body, {
    required List<String> configs,
    required SubscriptionProfileHeaders headerProfile,
    required bool needMeta,
  }) => OffUiIsolate.run(_enrichHtmlPayloadSync, (
    body: body,
    configs: configs,
    headerProfile: headerProfile,
    needMeta: needMeta,
  ), debugName: 'enrichSubscriptionHtmlPayload');

  // один проход вне UI-изолята: иначе многомегабайтный YAML/JSON разбирался трижды в разных изолятах и на главном потоке
  static _ParsedSubscriptionPayload _parsePayloadSync(
    ({
      String body,
      SubscriptionProfileHeaders headerProfile,
      bool needMeta,
      bool includeSkippedSummary,
      bool filterMetadataNames,
    })
    input,
  ) {
    final body = input.body;
    final configs = SubscriptionBodyParser.parseBody(
      body,
      filterMetadataNames: input.filterMetadataNames,
    );
    final (:remaining, configs: _) =
        SubscriptionBodyParser.extractInlineAwgConfigs(body);
    final structuredBody = remaining.length == body.length
        ? body
        : remaining.trim();
    final isClash = CustomClashConfig.looksLikeClash(structuredBody);
    String? skippedSummary;
    if (input.includeSkippedSummary) {
      final isXrayCustom =
          structuredBody.trimLeft().startsWith('{') &&
          configs.isNotEmpty &&
          CustomXrayConfig.tryParse(configs.first) != null;
      skippedSummary = SubscriptionBodyParser.skippedNodesSummary(
        isClash
            ? SubscriptionBodyParser.unsupportedClashNodes(structuredBody)
            : (isXrayCustom
                  ? const <String, int>{}
                  : SingboxOutbounds.translate(structuredBody).skipped),
      );
    }
    String? clashTemplate;
    String? templateError;
    if (isClash) {
      try {
        clashTemplate = ClashTemplate.fromBody(structuredBody)?.encode();
      } catch (e) {
        templateError = e.toString();
      }
    }
    return (
      configs: configs,
      skippedSummary: skippedSummary,
      meta: input.needMeta
          ? SubscriptionBodyParser.extractMetaFromBody(structuredBody)
          : null,
      profile: input.headerProfile.withBody(structuredBody),
      bodyRouting: providerRoutingInBody(structuredBody),
      clashTemplate: clashTemplate,
      templateError: templateError,
    );
  }

  static _ParsedSubscriptionPayload _enrichHtmlPayloadSync(
    ({
      String body,
      List<String> configs,
      SubscriptionProfileHeaders headerProfile,
      bool needMeta,
    })
    input,
  ) {
    final body = input.body;
    final (:remaining, configs: _) =
        SubscriptionBodyParser.extractInlineAwgConfigs(body);
    final structuredBody = remaining.length == body.length
        ? body
        : remaining.trim();
    final isClash = CustomClashConfig.looksLikeClash(structuredBody);
    final skippedSummary = SubscriptionBodyParser.skippedNodesSummary(
      isClash
          ? SubscriptionBodyParser.unsupportedClashNodes(structuredBody)
          : SingboxOutbounds.translate(structuredBody).skipped,
    );
    String? clashTemplate;
    String? templateError;
    if (isClash) {
      try {
        clashTemplate = ClashTemplate.fromBody(structuredBody)?.encode();
      } catch (e) {
        templateError = e.toString();
      }
    }
    return (
      configs: input.configs,
      skippedSummary: skippedSummary,
      meta: input.needMeta
          ? SubscriptionBodyParser.extractMetaFromBody(structuredBody)
          : null,
      profile: input.headerProfile.withBody(structuredBody),
      bodyRouting: providerRoutingInBody(structuredBody),
      clashTemplate: clashTemplate,
      templateError: templateError,
    );
  }

  static bool _isSameOrSubdomainOf(String candidateHost, String baseHost) =>
      candidateHost == baseHost || candidateHost.endsWith('.$baseHost');

  Future<List<String>> _crawlHtmlForSubscriptionConfigs({
    required String html,
    required String pageUrl,
    required String userAgent,
    required Map<String, String> hwidHeaders,
    CancelToken? cancelToken,
    bool filterMetadataNames = true,
  }) async {
    final baseUri = Uri.tryParse(pageUrl);
    final baseHost = _normalizeSafeHost(baseUri?.host ?? '');
    if (baseUri == null || baseHost == null || baseHost.isEmpty) {
      return const [];
    }
    final baseScheme = baseUri.scheme.toLowerCase();
    final visited = <String>{pageUrl};
    var frontier = SubscriptionBodyParser.extractSubscriptionUrlsFromHtml(
      html,
      baseUrl: pageUrl,
    );
    const maxDepth = 2;
    const maxRequests = 12;
    var reqCount = 0;

    for (var depth = 0; depth < maxDepth && frontier.isNotEmpty; depth++) {
      final next = <String>[];
      for (final u in frontier) {
        if (reqCount >= maxRequests) break;
        if (!visited.add(u)) continue;
        final candUri = Uri.tryParse(u);
        final candHost = _normalizeSafeHost(candUri?.host ?? '');
        if (candUri == null ||
            candHost == null ||
            !_isSameOrSubdomainOf(candHost, baseHost)) {
          continue;
        }
        if (baseScheme == 'https' && candUri.scheme.toLowerCase() != 'https') {
          continue;
        }
        if (!isSafeUrl(u)) continue;
        reqCount++;
        try {
          final resp = await _getSubscription(
            u,
            cancelToken: cancelToken,
            options: _hwidOptions({'User-Agent': userAgent, ...hwidHeaders}),
          );
          if (resp.statusCode != 200) continue;
          final respHost = _normalizeSafeHost(resp.realUri.host);
          if (respHost != null &&
              respHost.isNotEmpty &&
              !_isSameOrSubdomainOf(respHost, baseHost)) {
            continue;
          }
          final rawBody = resp.data ?? '';
          _throwIfBodyTooLarge(rawBody, url: u);
          final body = rawBody.trim();
          if (body.isEmpty) continue;

          final looksHtml = _hasHtmlMarkup(body);
          if (!looksHtml) {
            try {
              final parsed = await _parseBodyOffThread(
                body,
                filterMetadataNames: filterMetadataNames,
              );
              if (parsed.isNotEmpty) return parsed;
            } on Object {
              final extracted = SubscriptionBodyParser.extractConfigsFromHtml(
                body,
                filterMetadataNames: filterMetadataNames,
              );
              if (extracted != null && extracted.isNotEmpty) return extracted;
            }
          } else {
            final extracted = SubscriptionBodyParser.extractConfigsFromHtml(
              body,
              filterMetadataNames: filterMetadataNames,
            );
            if (extracted != null && extracted.isNotEmpty) return extracted;
            next.addAll(
              SubscriptionBodyParser.extractSubscriptionUrlsFromHtml(
                body,
                baseUrl: u,
              ),
            );
          }
        } on Object catch (e) {
          AppLogger.instance.debug(
            'Subscription fallback address failed',
            error: e,
          );
        }
      }
      frontier = next;
    }
    return const [];
  }

  // окно из трея будит автообновление провайдера и DesktopBackgroundService разом, и подписку качали дважды
  static final _inFlight = <String, _InFlightUpdate>{};

  Future<UpdateResult> updateSubscription(
    Subscription sub, {
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) {
      return UpdateResult(
        success: false,
        error: cancelToken?.cancelError?.toString() ?? 'Cancelled',
        subscription: sub,
      );
    }
    final key = '${sub.id}\n${sub.url}\n${sub.userAgent}';
    var entry = _inFlight[key];
    if (entry == null || entry.sharedToken.isCancelled) {
      final created = _InFlightUpdate();
      _inFlight[key] = created;
      created.future = _update(sub, cancelToken: created.sharedToken)
          .whenComplete(() {
            if (identical(_inFlight[key], created)) {
              _inFlight.remove(key);
            }
          });
      entry = created;
    }
    final activeEntry = entry;
    activeEntry.waiters++;
    var released = false;
    void release({bool fromCancel = false}) {
      if (released) return;
      released = true;
      activeEntry.waiters--;
      if (fromCancel &&
          activeEntry.waiters <= 0 &&
          !activeEntry.sharedToken.isCancelled) {
        if (identical(_inFlight[key], activeEntry)) {
          _inFlight.remove(key);
        }
        activeEntry.sharedToken.cancel(cancelToken?.cancelError);
      }
    }

    if (cancelToken == null) {
      try {
        return await entry.future;
      } finally {
        release();
      }
    }

    final cancelled = Completer<UpdateResult>();
    unawaited(
      cancelToken.whenCancel.then((err) {
        release(fromCancel: true);
        if (!cancelled.isCompleted) {
          cancelled.complete(
            UpdateResult(
              success: false,
              error: err.toString(),
              subscription: sub,
            ),
          );
        }
      }),
    );
    try {
      return await Future.any([entry.future, cancelled.future]);
    } finally {
      release();
    }
  }

  // профиль Clash с группами из файла или вставки ложится той же подпиской, только без адреса;
  // null: групп нет, и текст идёт обычным импортом серверов
  Future<UpdateResult?> importProfile(
    String body, {
    required String name,
  }) async {
    // узлы AWG вне YAML шаблон не хранит, и повторный разбор их потерял бы
    if (SubscriptionBodyParser.extractInlineAwgConfigs(
      body,
    ).configs.isNotEmpty) {
      return null;
    }
    final SubscriptionFetchResult parsed;
    try {
      parsed = await _parseLocal(body, SubscriptionProfileHeaders.empty);
    } on FormatException {
      return null;
    }
    final template = parsed.clashTemplate;
    if (template == null || parsed.configs.isEmpty) return null;
    final sub = Subscription.create(
      name: name,
      url: '',
      nameIsAuto: true,
    ).copyWith(autoUpdate: false);
    final known = (await _storage.getSubscriptions()).any(
      (s) => s.isLocal && _storage.getClashTemplate(s.id) == template,
    );
    if (known) {
      return UpdateResult(
        success: false,
        subscription: sub,
        error: 'This config is already added',
      );
    }
    return _update(sub, ready: parsed);
  }

  Future<SubscriptionFetchResult> _parseLocal(
    String body,
    SubscriptionProfileHeaders headers,
  ) async {
    final filterMetadataNames =
        (await _storage.getSettings()).filterMetadataServers;
    final payload = await _parsePayloadOffThread(
      body,
      headerProfile: headers,
      needMeta: true,
      includeSkippedSummary: true,
      filterMetadataNames: filterMetadataNames,
    );
    if (payload.skippedSummary != null) {
      AppLogger.instance.warn(
        'Clash profile: skipped nodes this client cannot run: ${payload.skippedSummary}',
      );
    }
    if (payload.templateError != null) {
      AppLogger.instance.warn(
        'Clash template not parsed: ${payload.templateError}',
      );
    }
    final template = payload.clashTemplate;
    return SubscriptionFetchResult(
      configs: template == null
          ? const []
          : await OffUiIsolate.run(
              SubscriptionBodyParser.clashTemplateNodes,
              template,
              debugName: 'clashTemplateNodes',
            ),
      usedBytes: payload.meta?.usedBytes,
      totalBytes: payload.meta?.totalBytes,
      expiresAt: payload.meta?.expiresAt,
      usedUserAgent: null,
      profile: payload.profile,
      routing: payload.bodyRouting,
      clashTemplate: template,
    );
  }

  // без адреса узлы берём из сохранённого шаблона: так работают фильтр протоколов и возврат правленного сервера.
  // комментариев с метаданными в нём уже нет, поэтому прежние передаём сами
  Future<SubscriptionFetchResult> _reparseLocal(Subscription sub) {
    final template = _storage.getClashTemplate(sub.id);
    if (template == null) {
      throw const FormatException('Stored Clash profile is missing');
    }
    return _parseLocal(
      template,
      SubscriptionProfileHeaders(
        title: sub.providerTitle,
        announce: sub.announce,
        supportUrl: sub.supportUrl,
        webPageUrl: sub.webPageUrl,
        remindExpiry: sub.remindExpiry,
      ),
    );
  }

  Future<SubscriptionFetchResult> _fetchFor(
    Subscription sub,
    String url,
    CancelToken? cancelToken,
  ) => fetchRaw(
    url,
    cancelToken: cancelToken,
    userAgent: sub.userAgent,
    identity: sub.fetchIdentity,
  );

  // запасной адрес провайдера только читаем: основной остаётся прежним, вдруг он вернётся
  Future<SubscriptionFetchResult> _fetchOrFallback(
    Subscription sub,
    CancelToken? cancelToken,
  ) async {
    if (sub.isLocal) return _reparseLocal(sub);
    try {
      return await _fetchFor(sub, sub.url, cancelToken);
    } catch (e, st) {
      final fallback = sub.fallbackUrl;
      if (fallback == null ||
          fallback == sub.url ||
          (cancelToken?.isCancelled ?? false)) {
        rethrow;
      }
      AppLogger.instance.warn(
        'Subscription main address failed, trying the fallback one '
        '(${Uri.tryParse(fallback)?.host ?? '?'})',
      );
      try {
        return await _fetchFor(sub, fallback, cancelToken);
      } catch (fallbackErr) {
        AppLogger.instance.warn(
          'Subscription fallback address also failed',
          error: fallbackErr,
        );
        Error.throwWithStackTrace(e, st);
      }
    }
  }

  // Переезд по new-url и new-domain: та же подписка с тем же id, меняется только адрес, поэтому карточка,
  // серверы, профиль и HWID остаются. Новый адрес сперва проверяем, чтобы сломанный переезд не увёл подписку в никуда
  Future<({SubscriptionFetchResult result, String url})> _followMove(
    Subscription sub,
    SubscriptionFetchResult result,
    CancelToken? cancelToken,
  ) async {
    if (sub.isLocal) return (result: result, url: sub.url);
    final target = movedSubscriptionUrl(
      sub.url,
      newUrl: result.profile.newUrl,
      newDomain: result.profile.newDomain,
    );
    if (target == null) return (result: result, url: sub.url);
    final key = normalizeSubscriptionUrl(target);
    final taken = (await _storage.getSubscriptions()).any(
      (s) => s.id != sub.id && normalizeSubscriptionUrl(s.url) == key,
    );
    final host = Uri.tryParse(target)?.host ?? '?';
    if (taken) {
      AppLogger.instance.warn(
        'Subscription move to $host skipped: already added',
      );
      return (result: result, url: sub.url);
    }
    try {
      final moved = await _fetchFor(sub, target, cancelToken);
      AppLogger.instance.info('Subscription moved to $host');
      return (result: moved, url: target);
    } catch (e) {
      AppLogger.instance.warn('Subscription move to $host failed, staying: $e');
      return (result: result, url: sub.url);
    }
  }

  Future<UpdateResult> _update(
    Subscription sub, {
    CancelToken? cancelToken,
    SubscriptionFetchResult? ready,
  }) async {
    try {
      final isRealStorage = _storage.runtimeType == StorageService;
      final existedAtStart =
          isRealStorage &&
          (await _storage.getSubscriptions()).any((s) => s.id == sub.id);

      final fetched = ready ?? await _fetchOrFallback(sub, cancelToken);
      final move = await _followMove(sub, fetched, cancelToken);
      final result = move.result;

      var effectiveExcluded = sub.excludedProtocols;
      if (isRealStorage && existedAtStart) {
        final liveBeforeMerge = (await _storage.getSubscriptions())
            .where((s) => s.id == sub.id)
            .firstOrNull;
        if (liveBeforeMerge == null ||
            normalizeSubscriptionUrl(liveBeforeMerge.url) !=
                normalizeSubscriptionUrl(sub.url)) {
          return UpdateResult(
            success: false,
            subscription: liveBeforeMerge ?? sub,
            error: liveBeforeMerge == null
                ? 'Subscription removed'
                : 'Subscription URL changed',
          );
        }
        effectiveExcluded = liveBeforeMerge.excludedProtocols;
      }

      final activeId = _storage.getActiveServerId();
      final oldServers = (await _storage.getServers())
          .where((s) => s.subscriptionId == sub.id)
          .toList();

      final reconcileInput = (
        subscriptionId: sub.id,
        excludedProtocols: effectiveExcluded,
        activeId: activeId,
        oldServers: oldServers,
        rawConfigs: result.configs,
      );
      final useIsolate = oldServers.length + result.configs.length >= 60;
      final reconciled = useIsolate
          ? await OffUiIsolate.run(
              _reconcileSubscriptionServers,
              reconcileInput,
              debugName: 'reconcileSubscriptionServers',
            )
          : _reconcileSubscriptionServers(reconcileInput);
      var servers = reconciled.servers;
      final activeConfig = reconciled.activeConfig;

      if (isRealStorage) {
        final baselineById = {for (final s in oldServers) s.id: s};
        final merged = await _storage.mergeAndReplaceServersBySubscription(
          sub.id,
          servers,
          abortIfSubscriptionMissing: existedAtStart,
          merge: (liveAll, rec) {
            final liveSub = [
              for (final s in liveAll)
                if (s.subscriptionId == sub.id) s,
            ];
            final liveSubById = {for (final s in liveSub) s.id: s};
            final overrideRemovedOrReverted = oldServers.any((old) {
              if (!old.configOverridden) return false;
              final live = liveSubById[old.id];
              return live == null || !live.configOverridden;
            });
            if (overrideRemovedOrReverted) {
              return _reconcileSubscriptionServers((
                subscriptionId: sub.id,
                excludedProtocols: effectiveExcluded,
                activeId: _storage.getActiveServerId(),
                oldServers: liveSub,
                rawConfigs: result.configs,
              )).servers;
            }
            return _mergeConcurrentMetadata(
              baselineById: baselineById,
              latestServers: liveAll,
              subscriptionId: sub.id,
              excludedProtocols: effectiveExcluded,
              reconciled: rec,
            );
          },
        );
        if (merged == null) {
          return UpdateResult(
            success: false,
            subscription: sub,
            error: 'Subscription removed',
          );
        }
        servers = merged;
      } else {
        await _storage.replaceServersBySubscription(sub.id, servers);
      }

      if (activeId != null &&
          activeConfig != null &&
          _storage.getActiveServerId() == activeId) {
        final current = servers.where((s) => s.id == activeId).firstOrNull;
        if (current == null) {
          final replacement = await _autoSelectReplacement(
            sub,
            activeId,
            oldServers,
            servers,
          );
          if (_storage.getActiveServerId() == activeId) {
            await _storage.setActiveServerId(replacement);
          }
        } else if (!current.configOverridden &&
            current.sameServerKey != sameServerKeyOf(activeConfig) &&
            await _autoSelectionFor(sub.id, activeId) != null &&
            _storage.getActiveServerId() == activeId) {
          await AutoSelectFollowStore.save(activeId);
        }
      }

      Subscription applyNetworkUpdate(Subscription base) {
        final adoptInterval =
            base.lastUpdatedAt == null &&
            base.updateIntervalHours == sub.updateIntervalHours;
        final nextUserAgent = base.fetchIdentity.activeUserAgent != null
            ? base.userAgent
            : (result.usedUserAgent ?? base.userAgent);
        final nextExpiresAt =
            result.expiresAt ?? (result.hasUserInfo ? null : base.expiresAt);
        return Subscription(
          id: base.id,
          name: base.name,
          url: move.url,
          lastUpdatedAt: DateTime.now(),
          usedBytes: result.usedBytes ?? base.usedBytes,
          totalBytes: result.totalBytes ?? base.totalBytes,
          expiresAt: nextExpiresAt,
          autoUpdate: base.autoUpdate,
          serverCount: servers.length,
          updateIntervalHours: base.updateIntervalHours,
          userAgent: nextUserAgent,
          providerTitle: base.providerTitle,
          announce: base.announce,
          supportUrl: base.supportUrl,
          webPageUrl: base.webPageUrl,
          nameIsAuto: base.nameIsAuto,
          fetchIdentity: base.fetchIdentity,
          cardThemeId: base.cardThemeId,
          cardThemeInServers: base.cardThemeInServers,
          hiddenCardElements: base.hiddenCardElements,
          cardVeil: base.cardVeil,
          autoSelectVisible: base.autoSelectVisible,
          autoSelect: base.autoSelect,
          fallbackUrl: base.fallbackUrl,
          remindExpiry: base.remindExpiry,
          groupChoices: base.groupChoices,
          excludedProtocols: base.excludedProtocols,
          protocolCounts: reconciled.protocolCounts,
        ).withProfileHeaders(
          title: result.profile.title,
          announce: result.profile.announce,
          supportUrl: result.profile.supportUrl,
          webPageUrl: result.profile.webPageUrl,
          updateIntervalHours: adoptInterval
              ? result.profile.updateIntervalHours
              : null,
          fallbackUrl: result.profile.fallbackUrl,
          remindExpiry: result.profile.remindExpiry,
        );
      }

      late final Subscription updated;
      if (isRealStorage && existedAtStart) {
        final savedSub = await _storage.updateExistingSubscription(
          sub.id,
          (live) {
            if (normalizeSubscriptionUrl(live.url) !=
                normalizeSubscriptionUrl(sub.url)) {
              return null;
            }
            return applyNetworkUpdate(live);
          },
          clashTemplate: result.clashTemplate,
          syncClashTemplate: true,
        );
        if (savedSub == null) {
          final stillExists = (await _storage.getSubscriptions()).any(
            (s) => s.id == sub.id,
          );
          if (!stillExists) {
            await _storage.deleteServersBySubscription(sub.id);
          }
          return UpdateResult(
            success: false,
            subscription: sub,
            error: stillExists
                ? 'Subscription URL changed'
                : 'Subscription removed',
          );
        }
        updated = savedSub;
      } else {
        try {
          await _storage.setClashTemplate(sub.id, result.clashTemplate);
        } catch (e, st) {
          AppLogger.instance.warn(
            'Clash template not saved',
            error: e,
            stackTrace: st,
          );
        }
        updated = applyNetworkUpdate(sub);
        await _storage.upsertSubscription(updated);
      }
      final routingChanged = await _applyProviderRouting(
        updated,
        result.routing,
      );

      return UpdateResult(
        success: true,
        serverCount: servers.length,
        subscription: updated,
        routingChanged: routingChanged,
      );
    } catch (e, st) {
      // только хост: в полном URL секретный токен
      final host = Uri.tryParse(sub.url)?.host ?? '<unparsable url>';
      AppLogger.instance.error(
        'Subscription update failed for $host',
        error: e,
        stackTrace: st,
      );
      return UpdateResult(
        success: false,
        error: e.toString(),
        subscription: sub,
      );
    }
  }

  Future<({String ownerId, AutoSelectHome? home})?> _autoSelectionFor(
    String subscriptionId,
    String serverId,
  ) async {
    final owner = (await _storage.getSubscriptions())
        .where((s) => s.autoSelect)
        .firstOrNull;
    if (owner == null) return null;
    final home = await AutoSelectHomeStore.load();
    final held = home?.subscriptionId == owner.id && home?.pickedId == serverId;
    if (owner.id != subscriptionId && !held) return null;
    return (ownerId: owner.id, home: held ? home : null);
  }

  // в режиме авто пустой выбор выключил бы и сам автовыбор: сторож ведёт только выбранный сервер
  Future<String?> _autoSelectReplacement(
    Subscription sub,
    String goneId,
    List<ServerItem> oldServers,
    List<ServerItem> servers,
  ) async {
    try {
      final selection = await _autoSelectionFor(sub.id, goneId);
      if (selection == null || _storage.getActiveServerId() != goneId) {
        return null;
      }
      final currentNet = await NetworkTagService.current();
      final pick = AutoServerSelect.pick(
        servers,
        subscriptionId: sub.id,
        currentNetwork: currentNet,
      );
      if (pick == null) return null;
      if (selection.home != null) {
        await AutoSelectHomeStore.save(
          AutoSelectHome.afterNeighbourFailover(
            selection.home,
            subscriptionId: selection.ownerId,
            fromId: goneId,
            toId: pick.id,
          ),
        );
      }
      await AutoSelectFollowStore.save(pick.id);
      final gone = oldServers.firstWhere((s) => s.id == goneId);
      AppLogger.instance.info(
        'Auto select: ${gone.displayName} left the subscription, '
        'picked ${pick.displayName}',
      );
      return pick.id;
    } catch (e, st) {
      AppLogger.instance.warn(
        'Auto select replacement failed',
        error: e,
        stackTrace: st,
      );
      return null;
    }
  }

  Future<bool> _applyProviderRouting(
    Subscription sub,
    ProviderRouting? routing,
  ) async {
    if (routing == null) return false;
    // серверы уже записаны: сбой с профилем не должен выдать обновление за неудачное
    try {
      final settings = await _storage.getSettings();
      if (settings.ignoreProviderRules) return false;
      final profiles = await _storage.getRoutingProfiles();
      final next = withProviderRouting(
        profiles,
        subscriptionId: sub.id,
        fallbackName: sub.name,
        routing: routing,
      );
      if (jsonEncode(next) == jsonEncode(profiles)) return false;
      await _storage.saveRoutingProfiles(next);
      return true;
    } catch (e, st) {
      AppLogger.instance.warn(
        'Provider routing profile not saved',
        error: e,
        stackTrace: st,
      );
      return false;
    }
  }

  Future<List<UpdateResult>> updateAll() async {
    final subs = await _storage.getSubscriptions();
    final toUpdate = subs.where((s) => s.autoUpdate && !s.isLocal).toList();
    final results = <UpdateResult>[];

    for (var i = 0; i < toUpdate.length; i += 3) {
      final batch = toUpdate.skip(i).take(3).toList();
      final batchResults = await Future.wait(
        batch.map(updateSubscription),
        eagerError: false,
      );
      results.addAll(batchResults);
    }
    return results;
  }

  Future<List<Subscription>> getDueForUpdate({
    Duration defaultInterval = const Duration(hours: 12),
  }) async {
    final subs = await _storage.getSubscriptions();
    final now = DateTime.now();
    return subs.where((s) {
      if (!s.autoUpdate || s.isLocal) return false;
      final interval = s.updateIntervalHours > 0
          ? Duration(hours: s.updateIntervalHours)
          : defaultInterval;
      final last = s.lastUpdatedAt;
      if (last == null) return true;
      return now.difference(last) >= interval;
    }).toList();
  }
}

class _InFlightUpdate {
  final sharedToken = CancelToken();
  int waiters = 0;
  late Future<UpdateResult> future;
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/app_logger.dart';
import '../core/exceptions.dart';
import '../models/app_settings.dart';
import '../utils/local_vpn_proxy.dart';
import '../utils/off_ui_isolate.dart';
import '../utils/rule_lists.dart';
import '../utils/socks5_credentials.dart';
import 'prefs_recovery.dart';
import 'subscription_service.dart';

enum RuleListFailure {
  // подменённый по дороге список увёл бы сайты мимо VPN
  insecure,

  http,

  tooLarge,

  empty,

  network,
}

class RuleListStatus {
  const RuleListStatus({
    required this.url,
    this.domains = 0,
    this.updatedAt,
    this.failure,
    this.httpStatus,
    this.loading = false,
  });

  final String url;
  final int domains;

  final DateTime? updatedAt;

  final RuleListFailure? failure;
  final int? httpStatus;

  final bool loading;

  bool get loaded => updatedAt != null;

  RuleListStatus copyWith({bool? loading}) => RuleListStatus(
    url: url,
    domains: domains,
    updatedAt: updatedAt,
    failure: failure,
    httpStatus: httpStatus,
    loading: loading ?? this.loading,
  );

  Map<String, dynamic> toJson() => {
    'url': url,
    'domains': domains,
    if (updatedAt != null) 'updatedAt': updatedAt!.millisecondsSinceEpoch,
    if (failure != null) 'failure': failure!.name,
    if (httpStatus != null) 'httpStatus': httpStatus,
  };

  static RuleListStatus fromJson(String url, Map<String, dynamic> json) {
    final updated = json['updatedAt'];
    final failure = json['failure'];
    return RuleListStatus(
      url: url,
      domains: (json['domains'] as num?)?.toInt() ?? 0,
      updatedAt: updated is num
          ? DateTime.fromMillisecondsSinceEpoch(updated.toInt())
          : null,
      failure: RuleListFailure.values
          .where((f) => f.name == failure)
          .firstOrNull,
      httpStatus: (json['httpStatus'] as num?)?.toInt(),
    );
  }
}

class RuleListService {
  RuleListService({
    LocalProxyPortResolver? localProxyPort,
    AppSettings? Function()? settingsResolver,
    Future<Directory> Function()? root,
    @visibleForTesting HttpClient Function()? httpClientFactory,
    @visibleForTesting this.allowPlainHttp = false,
    @visibleForTesting this.maxBytes = defaultMaxBytes,
    @visibleForTesting this.downloadTimeout = defaultDownloadTimeout,
  }) : _localProxyPort = localProxyPort,
       _settingsResolver = settingsResolver,
       _root = root ?? getApplicationSupportDirectory,
       _httpClientFactory = httpClientFactory ?? HttpClient.new;

  final LocalProxyPortResolver? _localProxyPort;
  final AppSettings? Function()? _settingsResolver;
  final Future<Directory> Function() _root;
  final HttpClient Function() _httpClientFactory;
  final bool allowPlainHttp;
  final int maxBytes;
  final Duration downloadTimeout;
  final Map<String, Future<RuleListStatus>> _inFlight = {};
  final Map<String, ({String stamp, List<String> domains})> _mergedCache = {};
  int _cacheEpoch = 0;
  static const _maxCachedMergedEntries = 8;
  static const _maxCachedDomainsPerEntry = 50000;

  static const defaultMaxBytes = 30 * 1024 * 1024;
  static const defaultDownloadTimeout = Duration(seconds: 60);

  static const staleAfter = Duration(hours: 24);
  static int _tmpCounter = 0;

  Future<Directory> _dir() async {
    final dir = Directory(p.join((await _root()).path, 'rule_lists'));
    if (!dir.existsSync()) await dir.create(recursive: true);
    return dir;
  }

  static String fileId(String url) =>
      sha1.convert(utf8.encode(url)).toString().substring(0, 16);

  Future<RuleListStatus> status(String url) async {
    final meta = File(p.join((await _dir()).path, '${fileId(url)}.json'));
    try {
      if (!meta.existsSync()) return RuleListStatus(url: url);
      final json = jsonDecode(await meta.readAsString());
      if (json is Map<String, dynamic> && json['url'] == url) {
        return RuleListStatus.fromJson(url, json);
      }
    } catch (e) {
      AppLogger.instance.warn('Rule list meta unreadable for $url: $e');
    }
    return RuleListStatus(url: url);
  }

  bool _isAllowedRuleListUri(Uri? uri) {
    if (uri == null || uri.host.isEmpty) return false;
    if (allowPlainHttp) {
      return uri.scheme == 'https' || uri.scheme == 'http';
    }
    return SubscriptionService.isSafeUrl(uri.toString());
  }

  Future<RuleListStatus> refresh(String url) {
    final id = fileId(url);
    final existing = _inFlight[id];
    if (existing != null) return existing;
    late final Future<RuleListStatus> future;
    future = _refreshImpl(url).whenComplete(() {
      if (identical(_inFlight[id], future)) {
        _inFlight.remove(id);
      }
    });
    return _inFlight[id] = future;
  }

  Future<RuleListStatus> _refreshImpl(String url) async {
    final previous = await status(url);
    final initialUri = Uri.tryParse(url.trim());
    if (!_isAllowedRuleListUri(initialUri)) {
      return _saveFailure(previous, RuleListFailure.insecure);
    }

    final resolver = _localProxyPort;
    final usesRealClient = !allowPlainHttp;
    for (var authAttempt = 0; authAttempt < 2; authAttempt++) {
      final sentGen = Socks5Credentials().generation;
      final totalWatch = Stopwatch()..start();
      Duration remainingTotal() {
        final left = downloadTimeout - totalWatch.elapsed;
        if (left <= Duration.zero) {
          throw TimeoutException(
            'Rule list download timed out',
            downloadTimeout,
          );
        }
        return left;
      }

      Duration stepBudget(Duration cap) {
        final left = remainingTotal();
        return left < cap ? left : cap;
      }

      HttpClient? client = _httpClientFactory()
        ..connectionTimeout = const Duration(seconds: 15)
        ..userAgent = 'keqdroid';
      if (usesRealClient) {
        SubscriptionService.configureHttpClientWithSafePinning(
          client,
          localProxyPort: resolver,
          settingsResolver: _settingsResolver,
        );
      } else if (resolver != null) {
        configureHttpClientForLocalVpnProxy(client, resolver);
      }
      var currentUri = initialUri!;
      try {
        late HttpClientResponse response;
        const redirectCodes = {301, 302, 303, 307, 308};
        for (var hop = 0; ; hop++) {
          final request = await client
              .getUrl(currentUri)
              .timeout(stepBudget(const Duration(seconds: 20)));
          request.followRedirects = false;
          response = await request
              .close()
              .timeout(stepBudget(const Duration(seconds: 30)));
          if (!redirectCodes.contains(response.statusCode)) break;
          final location = response.headers
              .value(HttpHeaders.locationHeader)
              ?.trim();
          await SubscriptionService.discardResponseBody(response);
          if (location == null || location.isEmpty || hop >= 8) {
            return _saveFailure(
              previous,
              RuleListFailure.http,
              httpStatus: response.statusCode,
            );
          }
          final nextUri = currentUri.resolve(location);
          if (!_isAllowedRuleListUri(nextUri)) {
            return _saveFailure(previous, RuleListFailure.insecure);
          }
          currentUri = nextUri;
        }
        final uri = currentUri;
        if (response.statusCode == HttpStatus.proxyAuthenticationRequired &&
            authAttempt == 0 &&
            resolver?.call() != null &&
            localProxyCredentialsSync != null) {
          await SubscriptionService.discardResponseBody(response);
          client.close(force: true);
          client = null;
          await localProxyCredentialsSync!();
          if (Socks5Credentials().generation != sentGen) {
            continue;
          }
          return _saveFailure(
            previous,
            RuleListFailure.http,
            httpStatus: response.statusCode,
          );
        }
        if (response.statusCode != HttpStatus.ok) {
          await SubscriptionService.discardResponseBody(response);
          return _saveFailure(
            previous,
            RuleListFailure.http,
            httpStatus: response.statusCode,
          );
        }
        final declared = response.contentLength;
        if (declared > maxBytes) {
          unawaited(response.listen(null).cancel().catchError((_) {}));
          return _saveFailure(previous, RuleListFailure.tooLarge);
        }
        final encoding =
            (response.headers.value(HttpHeaders.contentEncodingHeader) ?? '')
                .trim()
                .toLowerCase();
        final needsDecompress =
            response.compressionState !=
                HttpClientResponseCompressionState.decompressed &&
            (encoding == 'deflate' ||
                encoding == 'gzip' ||
                encoding == 'x-gzip');
        late final Uint8List body;
        if (!needsDecompress) {
          final bytes = BytesBuilder(copy: false);
          final iter = StreamIterator<List<int>>(response);
          try {
            while (await iter.moveNext().timeout(remainingTotal())) {
              bytes.add(iter.current);
              if (bytes.length > maxBytes) {
                return _saveFailure(previous, RuleListFailure.tooLarge);
              }
              if (totalWatch.elapsed >= downloadTimeout) {
                throw TimeoutException(
                  'Rule list download timed out',
                  downloadTimeout,
                );
              }
            }
          } finally {
            unawaited(iter.cancel().catchError((_) {}));
          }
          body = bytes.takeBytes();
        } else {
          final decompressed = await _readAndDecompressResponse(
            response,
            encoding: encoding,
            maxBytes: maxBytes,
            remainingTotal: remainingTotal,
            totalWatch: totalWatch,
            downloadTimeout: downloadTimeout,
          );
          if (decompressed.tooLarge) {
            return _saveFailure(previous, RuleListFailure.tooLarge);
          }
          if (decompressed.corrupt) {
            return _saveFailure(previous, RuleListFailure.network);
          }
          body = decompressed.bytes!;
        }
        final domains = await OffUiIsolate.run(
          _parseSorted,
          body,
          debugName: 'parseRuleList',
        );
        if (domains.isEmpty) {
          return _saveFailure(previous, RuleListFailure.empty);
        }
        final dir = await _dir();
        final id = fileId(url);
        await _writeAtomically(
          File(p.join(dir.path, '$id.txt')),
          domains.join('\n'),
        );
        _cacheEpoch++;
        _mergedCache.clear();
        final next = RuleListStatus(
          url: url,
          domains: domains.length,
          updatedAt: DateTime.now(),
        );
        await _saveMeta(next);
        AppLogger.instance.info(
          'Rule list updated: ${uri.host} (${domains.length} domains)',
        );
        return next;
      } on SubscriptionFetchException catch (e) {
        AppLogger.instance.warn(
          'Rule list blocked as insecure: ${currentUri.host}: $e',
        );
        return _saveFailure(previous, RuleListFailure.insecure);
      } catch (e) {
        if (authAttempt == 0 &&
            isLocalProxyAuthRefusal(e) &&
            resolver?.call() != null &&
            localProxyCredentialsSync != null) {
          client?.close(force: true);
          client = null;
          await localProxyCredentialsSync!();
          if (Socks5Credentials().generation != sentGen) {
            continue;
          }
        }
        AppLogger.instance.warn(
          'Rule list download failed: ${currentUri.host}: $e',
        );
        return _saveFailure(previous, RuleListFailure.network);
      } finally {
        client?.close(force: true);
      }
    }
    return _saveFailure(previous, RuleListFailure.network);
  }

  Future<RuleListDomains> domainsFor(AppSettings settings) async {
    final direct = ruleListUrls(settings.directRules);
    final proxy = ruleListUrls(settings.proxyRules);
    final blocked = ruleListUrls(settings.blockedRules);
    if (direct.isEmpty && proxy.isEmpty && blocked.isEmpty) {
      return RuleListDomains.none;
    }
    final dir = (await _dir()).path;
    List<String> paths(List<String> urls) => [
      for (final url in urls) p.join(dir, '${fileId(url)}.txt'),
    ];
    final results = await Future.wait([
      _readCachedMerged(paths(direct), debugName: 'readDirectRuleLists'),
      _readCachedMerged(paths(proxy), debugName: 'readProxyRuleLists'),
      _readCachedMerged(paths(blocked), debugName: 'readBlockedRuleLists'),
    ]);
    return RuleListDomains(
      direct: results[0],
      proxy: results[1],
      blocked: results[2],
    );
  }

  // для маршрутов на другие серверы, у которых своих полей нет
  Future<List<String>> domainsForEntries(String entries) async {
    final urls = ruleListUrls(entries);
    if (urls.isEmpty) return const [];
    final dir = (await _dir()).path;
    final paths = [for (final url in urls) p.join(dir, '${fileId(url)}.txt')];
    return _readCachedMerged(paths, debugName: 'readRouteRuleLists');
  }

  static String _stampPaths(List<String> paths) {
    final stampBuf = StringBuffer();
    for (final path in paths) {
      try {
        final stat = File(path).statSync();
        if (stat.type == FileSystemEntityType.notFound) {
          stampBuf.write('missing;');
        } else {
          stampBuf.write('${stat.size}:${stat.modified.millisecondsSinceEpoch};');
        }
      } catch (_) {
        stampBuf.write('err;');
      }
    }
    return stampBuf.toString();
  }

  Future<List<String>> _readCachedMerged(
    List<String> paths, {
    required String debugName,
  }) async {
    if (paths.isEmpty) return const [];
    final key = paths.join('|');
    final stamp = _stampPaths(paths);
    final hit = _mergedCache[key];
    if (hit != null && hit.stamp == stamp) return hit.domains;

    final epochBefore = _cacheEpoch;
    final merged = List<String>.unmodifiable(
      await OffUiIsolate.run(
        _readMerged,
        paths,
        debugName: debugName,
        userInteractive: true,
      ),
    );
    if (_cacheEpoch == epochBefore &&
        merged.length <= _maxCachedDomainsPerEntry &&
        _stampPaths(paths) == stamp) {
      if (!_mergedCache.containsKey(key) &&
          _mergedCache.length >= _maxCachedMergedEntries) {
        _mergedCache.remove(_mergedCache.keys.first);
      }
      _mergedCache[key] = (stamp: stamp, domains: merged);
    } else if (merged.length > _maxCachedDomainsPerEntry) {
      _mergedCache.remove(key);
    }
    return merged;
  }

  Future<void> prune(Set<String> keepUrls) async {
    _cacheEpoch++;
    _mergedCache.clear();
    final keep = {for (final url in keepUrls) fileId(url)};
    try {
      await for (final entity in (await _dir()).list()) {
        if (entity is! File) continue;
        final id = p.basenameWithoutExtension(entity.path).split('.').first;
        if (!keep.contains(id)) await entity.delete();
      }
    } catch (e) {
      AppLogger.instance.warn('Rule list cleanup failed: $e');
    }
  }

  Future<RuleListStatus> _saveFailure(
    RuleListStatus previous,
    RuleListFailure failure, {
    int? httpStatus,
  }) async {
    final next = RuleListStatus(
      url: previous.url,
      domains: previous.domains,
      updatedAt: previous.updatedAt,
      failure: failure,
      httpStatus: httpStatus,
    );
    await _saveMeta(next);
    return next;
  }

  Future<void> _saveMeta(RuleListStatus status) async {
    try {
      final dir = await _dir();
      await _writeAtomically(
        File(p.join(dir.path, '${fileId(status.url)}.json')),
        jsonEncode(status.toJson()),
      );
    } catch (e) {
      AppLogger.instance.warn('Rule list meta not saved: $e');
    }
  }

  // через временный файл: ядро, запущенное посреди записи, получило бы обрезанный список
  static Future<void> _writeAtomically(File file, String content) async {
    final suffix =
        '.${DateTime.now().microsecondsSinceEpoch}.${++_tmpCounter}.tmp';
    final tmp = File('${file.path}$suffix');
    try {
      await PrefsRecovery.writeAtomicBytes(
        file,
        utf8.encode(content),
        tempSuffix: suffix,
      );
    } finally {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
    }
  }
}

List<String> _parseSorted(Uint8List body) {
  final text = utf8.decode(body, allowMalformed: true);
  return parseFilterList(text).toList()..sort();
}

class _RuleListTooLarge implements Exception {
  const _RuleListTooLarge();
}

class _BoundedRuleListSink extends ByteConversionSink {
  _BoundedRuleListSink(this.maxBytes);

  final int maxBytes;
  final BytesBuilder _builder = BytesBuilder(copy: false);

  Uint8List takeBytes() => _builder.takeBytes();

  @override
  void add(List<int> chunk) {
    if (_builder.length + chunk.length > maxBytes) {
      throw const _RuleListTooLarge();
    }
    _builder.add(chunk);
  }

  @override
  void close() {}
}

bool _hasZlibHeader(int b0, int b1) =>
    (b0 & 0x0f) == 8 && (b0 >> 4) <= 7 && (((b0 << 8) | b1) % 31) == 0;

Future<({Uint8List? bytes, bool tooLarge, bool corrupt})>
_readAndDecompressResponse(
  Stream<List<int>> response, {
  required String encoding,
  required int maxBytes,
  required Duration Function() remainingTotal,
  required Stopwatch totalWatch,
  required Duration downloadTimeout,
}) async {
  final isGzip = encoding == 'gzip' || encoding == 'x-gzip';
  final compressed = BytesBuilder(copy: false);
  var compressedLen = 0;
  final out = _BoundedRuleListSink(maxBytes);
  ByteConversionSink? sink = isGzip
      ? gzip.decoder.startChunkedConversion(out)
      : null;
  var triedWrappedZlib = false;
  final head = <int>[];

  final iter = StreamIterator<List<int>>(response);
  try {
    while (await iter.moveNext().timeout(remainingTotal())) {
      final chunk = iter.current;
      if (chunk.isEmpty) continue;
      compressedLen += chunk.length;
      if (compressedLen > maxBytes) {
        return (bytes: null, tooLarge: true, corrupt: false);
      }
      if (!isGzip) {
        compressed.add(chunk);
        if (sink == null) {
          for (var i = 0; i < chunk.length && head.length < 2; i++) {
            head.add(chunk[i]);
          }
          if (head.length < 2) {
            if (totalWatch.elapsed >= downloadTimeout) {
              throw TimeoutException(
                'Rule list download timed out',
                downloadTimeout,
              );
            }
            continue;
          }
          triedWrappedZlib = _hasZlibHeader(head[0], head[1]);
          sink = ZLibDecoder(
            raw: !triedWrappedZlib,
          ).startChunkedConversion(out);
          sink.add(compressed.toBytes());
        } else {
          sink.add(chunk);
        }
      } else {
        sink!.add(chunk);
      }
      if (totalWatch.elapsed >= downloadTimeout) {
        throw TimeoutException(
          'Rule list download timed out',
          downloadTimeout,
        );
      }
    }
    if (!isGzip && sink == null) {
      final rawBytes = compressed.takeBytes();
      if (rawBytes.isEmpty) {
        return (bytes: Uint8List(0), tooLarge: false, corrupt: false);
      }
      final rawOut = _BoundedRuleListSink(maxBytes);
      ZLibDecoder(raw: true).startChunkedConversion(rawOut)
        ..add(rawBytes)
        ..close();
      return (bytes: rawOut.takeBytes(), tooLarge: false, corrupt: false);
    }
    sink?.close();
    return (bytes: out.takeBytes(), tooLarge: false, corrupt: false);
  } on _RuleListTooLarge {
    return (bytes: null, tooLarge: true, corrupt: false);
  } on TimeoutException {
    rethrow;
  } catch (_) {
    if (!isGzip && triedWrappedZlib) {
      try {
        final rawOut = _BoundedRuleListSink(maxBytes);
        ZLibDecoder(raw: true).startChunkedConversion(rawOut)
          ..add(compressed.takeBytes())
          ..close();
        return (bytes: rawOut.takeBytes(), tooLarge: false, corrupt: false);
      } on _RuleListTooLarge {
        return (bytes: null, tooLarge: true, corrupt: false);
      } catch (_) {}
    }
    return (bytes: null, tooLarge: false, corrupt: true);
  } finally {
    unawaited(iter.cancel().catchError((_) {}));
  }
}

List<String> _readMerged(List<String> paths) {
  final out = <String>{};
  for (final path in paths) {
    final file = File(path);
    if (!file.existsSync()) continue;
    for (final line in file.readAsLinesSync()) {
      if (line.isNotEmpty) out.add(line);
    }
  }
  return out.toList();
}

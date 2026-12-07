import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/app_logger.dart';
import '../models/app_settings.dart';
import '../tunnel/linux_core_paths.dart';
import '../tunnel/macos_core_paths.dart';
import '../tunnel/windows_core_paths.dart';
import '../utils/geo_dat_reader.dart';
import '../utils/local_vpn_proxy.dart';
import 'storage_service.dart';

export '../utils/geo_dat_reader.dart' show GeoDatKind;

enum GeoCustomSource { file, url }

enum GeoCustomError implements Exception { invalidUrl, tooLarge }

class GeoCustomInfo {
  const GeoCustomInfo({
    required this.source,
    required this.installedAt,
    required this.size,
    this.url,
  });

  factory GeoCustomInfo.fromJson(Map<String, dynamic> json) => GeoCustomInfo(
    source: GeoCustomSource.values.byName(json['source'] as String),
    installedAt: DateTime.parse(json['installedAt'] as String).toUtc(),
    size: json['size'] as int,
    url: json['url'] as String?,
  );

  final GeoCustomSource source;
  final DateTime installedAt;
  final int size;
  final String? url;

  Map<String, Object> toJson() => {
    'source': source.name,
    'url': ?url,
    'installedAt': installedAt.toUtc().toIso8601String(),
    'size': size,
  };
}

class GeoCustomService {
  GeoCustomService({
    Future<Directory> Function()? directory,
    Future<String?> Function()? bundledDirectory,
    bool? inPlace,
    this.maxBytes = 128 * 1024 * 1024,
  }) : _directory = directory ?? _platformDirectory,
       _bundledDirectory = bundledDirectory ?? _platformBundledDirectory,
       _inPlace = inPlace ?? Platform.isAndroid;

  static final instance = GeoCustomService();
  static final _random = Random.secure();
  static const _timeout = Duration(seconds: 60);
  static const updateHours = [0, 6, 12, 24, 72, 168];

  final Future<Directory> Function() _directory;
  final Future<String?> Function() _bundledDirectory;
  final bool _inPlace;
  final int maxBytes;
  final _changes = StreamController<void>.broadcast();
  Future<void> _pending = Future.value();

  Stream<void> get changes => _changes.stream;

  static Future<Directory> _platformDirectory() async {
    final env = Platform.environment;
    if (Platform.isWindows) {
      final local = env['LOCALAPPDATA'];
      if (local != null && local.isNotEmpty) {
        return Directory(p.join(local, 'keqdroid', 'geo-custom'));
      }
    } else if (Platform.isLinux || Platform.isMacOS) {
      final home = env['HOME'];
      if (Platform.isLinux) {
        final xdg = env['XDG_DATA_HOME'];
        if (xdg != null && p.isAbsolute(xdg)) {
          return Directory(p.join(xdg, 'keqdroid', 'geo-custom'));
        }
        if (home != null && home.isNotEmpty) {
          return Directory(
            p.join(home, '.local', 'share', 'keqdroid', 'geo-custom'),
          );
        }
      } else if (home != null && home.isNotEmpty) {
        return Directory(
          p.join(
            home,
            'Library',
            'Application Support',
            'keqdroid',
            'geo-custom',
          ),
        );
      }
    }
    final support = await getApplicationSupportDirectory();
    return Platform.isAndroid
        ? support
        : Directory(p.join(support.path, 'geo-custom'));
  }

  static Future<String?> _platformBundledDirectory() {
    if (Platform.isWindows) return WindowsCorePaths.bundledGeoAssetDir();
    if (Platform.isLinux) return LinuxCorePaths.bundledGeoAssetDir();
    if (Platform.isMacOS) return MacosCorePaths.bundledGeoAssetDir();
    return Future.value(null);
  }

  static File _manifest(Directory dir) =>
      File(p.join(dir.path, 'geo_custom.json'));
  static File _base(Directory dir, GeoDatKind kind) =>
      File(p.join(dir.path, kind.fileName));

  Future<Map<GeoDatKind, GeoCustomInfo>> metadata() async =>
      _readMetadata(await _directory());

  static Future<Map<GeoDatKind, GeoCustomInfo>> _readMetadata(
    Directory dir,
  ) async {
    final manifest = _manifest(dir);
    if (!await manifest.exists()) return {};
    final entries =
        jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
    return {
      for (final kind in GeoDatKind.values)
        if (entries[kind.fileName] != null)
          kind: GeoCustomInfo.fromJson(
            entries[kind.fileName] as Map<String, dynamic>,
          ),
    };
  }

  Future<String?> resolveDesktopDir(Future<String?> Function() bundled) async {
    try {
      final dir = await _directory();
      if (await _manifest(dir).exists()) {
        final active = await _exclusive(dir, () async {
          final custom = await _readMetadata(dir);
          if (custom.isEmpty) return false;
          await _syncBundled(dir, custom.keys, bundled);
          for (final kind in GeoDatKind.values) {
            if (!await _base(dir, kind).exists()) return false;
          }
          return true;
        });
        if (active) return dir.path;
      }
    } catch (e) {
      AppLogger.instance.warn('Geo directory unavailable', error: e);
    }
    return bundled();
  }

  Future<void> _syncBundled(
    Directory dir,
    Iterable<GeoDatKind> custom,
    Future<String?> Function() bundled,
  ) async {
    for (final kind in GeoDatKind.values.where(
      (kind) => !custom.contains(kind),
    )) {
      final target = _base(dir, kind);
      final source = await _bundledFile(kind, bundled);
      final src = await source.stat();
      final dest = await target.stat();
      if (dest.type == FileSystemEntityType.file &&
          dest.size == src.size &&
          !src.modified.isAfter(dest.modified)) {
        continue;
      }
      final staged = await _temp(dir);
      try {
        await source.copy(staged.path);
        await staged.setLastModified(src.modified);
        await staged.rename(target.path);
      } finally {
        await _discard(staged);
      }
    }
  }

  static Future<void> copyToMihomo(File source, File target) async {
    final src = await source.stat();
    final dest = await target.stat();
    if (dest.size == src.size && src.modified == dest.modified) return;
    final staged = await _temp(target.parent);
    try {
      await source.copy(staged.path);
      await staged.setLastModified(src.modified);
      await staged.rename(target.path);
    } finally {
      await _discard(staged);
    }
  }

  static Future<File> _bundledFile(
    GeoDatKind kind,
    Future<String?> Function() bundled,
  ) async {
    final dir = await bundled();
    if (dir == null) {
      throw FileSystemException('Bundled geo database missing', kind.fileName);
    }
    return _base(Directory(dir), kind);
  }

  Future<void> installFile(
    GeoDatKind kind,
    Stream<List<int>> data, {
    int? size,
  }) => _install(
    kind,
    source: GeoCustomSource.file,
    prepare: (staged) => _writeStream(staged, data, total: size),
  );

  Future<void> download(
    GeoDatKind kind,
    String url, {
    Dio? client,
    int? httpPort,
    void Function(double?)? onProgress,
  }) => _download(
    kind,
    url,
    client: client,
    httpPort: httpPort,
    onProgress: onProgress,
  );

  Future<void> _download(
    GeoDatKind kind,
    String url, {
    Dio? client,
    int? httpPort,
    void Function(double?)? onProgress,
    Future<bool> Function(Map<GeoDatKind, GeoCustomInfo>)? canCommit,
  }) async {
    final uri = parseUrl(url);
    if (uri == null) throw GeoCustomError.invalidUrl;
    final dio =
        client ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 15)));
    if (client == null && httpPort != null) {
      configureDioForActiveVpn(dio, useLocalProxy: true, httpPort: httpPort);
    }
    final cancel = CancelToken();
    final timer = Timer(
      const Duration(minutes: 5),
      () => cancel.cancel('Geo download timed out'),
    );
    try {
      await _install(
        kind,
        source: GeoCustomSource.url,
        url: uri.toString(),
        prepare: (staged) => _fetch(dio, uri, cancel, staged, onProgress),
        canCommit: canCommit,
      );
    } on DioException catch (e) {
      if (e.error == GeoCustomError.tooLarge) throw GeoCustomError.tooLarge;
      rethrow;
    } finally {
      timer.cancel();
      if (!cancel.isCancelled) cancel.cancel();
      if (client == null) dio.close(force: true);
    }
  }

  static Uri? parseUrl(String text) {
    final uri = Uri.tryParse(text.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    return uri;
  }

  Future<void> _fetch(
    Dio dio,
    Uri uri,
    CancelToken cancel,
    File staged,
    void Function(double?)? onProgress,
  ) async {
    var redirects = 0;
    while (true) {
      final response = await dio.getUri<ResponseBody>(
        uri,
        cancelToken: cancel,
        onReceiveProgress: (received, total) {
          // Dio буферизует входящие чанки, лимит нужен до записи на диск.
          if (received > maxBytes || total > maxBytes) {
            cancel.cancel(GeoCustomError.tooLarge);
          }
        },
        options: Options(
          followRedirects: false,
          responseType: ResponseType.stream,
          receiveTimeout: _timeout,
          validateStatus: (_) => true,
        ),
      );
      final body = response.data!;
      final status = response.statusCode;
      if (status == HttpStatus.ok) {
        final total = int.tryParse(
          response.headers.value(HttpHeaders.contentLengthHeader) ?? '',
        );
        if (total != null && total > maxBytes) {
          await body.stream.listen(null).cancel();
          throw GeoCustomError.tooLarge;
        }
        final stream = body.stream.timeout(_timeout);
        await _writeStream(
          staged,
          stream,
          total: total,
          onProgress: onProgress,
        );
        if (cancel.isCancelled) throw cancel.cancelError!;
        return;
      }
      await body.stream.listen(null).cancel();
      if (const {301, 302, 303, 307, 308}.contains(status) && redirects < 5) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        final next = location == null
            ? null
            : parseUrl(uri.resolve(location).toString());
        if (next == null) throw GeoCustomError.invalidUrl;
        uri = next;
        redirects++;
        continue;
      }
      throw HttpException('Geo download returned HTTP $status');
    }
  }

  Future<void> _writeStream(
    File staged,
    Stream<List<int>> stream, {
    int? total,
    void Function(double?)? onProgress,
  }) async {
    if (total != null && total > maxBytes) throw GeoCustomError.tooLarge;
    final out = await staged.open(mode: FileMode.write);
    try {
      var received = 0;
      await for (final bytes in stream) {
        received += bytes.length;
        if (received > maxBytes) throw GeoCustomError.tooLarge;
        await out.writeFrom(bytes);
        onProgress?.call(
          total != null && total > 0
              ? (received / total).clamp(0, 1).toDouble()
              : null,
        );
      }
      await out.flush();
    } finally {
      await out.close();
    }
  }

  Future<void> installOfficialGeoip(Future<void> Function(File) prepare) =>
      _install(GeoDatKind.geoip, prepare: prepare);

  Future<void> _install(
    GeoDatKind kind, {
    required Future<void> Function(File) prepare,
    GeoCustomSource? source,
    String? url,
    Future<bool> Function(Map<GeoDatKind, GeoCustomInfo>)? canCommit,
  }) async {
    final dir = await _directory();
    await dir.create(recursive: true);
    final staged = await _temp(dir);
    try {
      await prepare(staged);
      await GeoDatReader.validate(staged, kind);
      final handle = await staged.open(mode: FileMode.append);
      try {
        await handle.flush();
      } finally {
        await handle.close();
      }
      final size = await staged.length();
      await _exclusive(dir, () async {
        final custom = await _readMetadata(dir);
        if (canCommit != null && !await canCommit(custom)) return;
        final now = DateTime.now().toUtc();
        if (source == null) {
          custom.remove(kind);
        } else {
          custom[kind] = GeoCustomInfo(
            source: source,
            url: url,
            installedAt: now,
            size: size,
          );
        }
        var previous = DateTime.fromMillisecondsSinceEpoch(0);
        final target = _base(dir, kind);
        if (await target.exists()) {
          previous = await target.lastModified();
        } else if (!_inPlace) {
          final bundled = await _bundledDirectory();
          if (bundled != null) {
            previous = (await _base(Directory(bundled), kind).stat()).modified;
          }
        }
        final minStamp = previous.add(const Duration(seconds: 1));
        await staged.setLastModified(now.isAfter(minStamp) ? now : minStamp);
        if (!_inPlace) await _syncBundled(dir, custom.keys, _bundledDirectory);
        await _commit(dir, kind, staged, custom);
      });
    } finally {
      await _discard(staged);
    }
  }

  Future<void> reset(GeoDatKind kind) async {
    final dir = await _directory();
    if (!await _manifest(dir).exists()) return;
    await _exclusive(dir, () async {
      final custom = await _readMetadata(dir);
      if (custom.remove(kind) == null) return;
      final staged = await _temp(dir);
      try {
        if (_inPlace) {
          final key = kind == GeoDatKind.geoip
              ? 'assets/geo/geoip-lite.dat'
              : 'assets/bin/windows/geosite.dat';
          final data = await rootBundle.load(key);
          await staged.writeAsBytes(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            flush: true,
          );
        } else {
          final source = await _bundledFile(kind, _bundledDirectory);
          await source.copy(staged.path);
          await staged.setLastModified(await source.lastModified());
        }
        await _commit(dir, kind, staged, custom);
      } finally {
        await _discard(staged);
      }
    });
  }

  Future<void> _commit(
    Directory dir,
    GeoDatKind kind,
    File staged,
    Map<GeoDatKind, GeoCustomInfo> custom,
  ) async {
    final target = _base(dir, kind);
    final manifest = await _temp(dir);
    File? backup;
    try {
      await manifest.writeAsString(
        jsonEncode({
          for (final entry in custom.entries)
            entry.key.fileName: entry.value.toJson(),
        }),
        flush: true,
      );
      if (await target.exists()) {
        backup = await _temp(dir);
        await target.copy(backup.path);
        await backup.setLastModified(await target.lastModified());
      }
      await staged.rename(target.path);
      try {
        await manifest.rename(_manifest(dir).path);
      } catch (_) {
        // Если штамп не удалось опубликовать, возвращаем прежние байты.
        if (backup == null) {
          await target.delete();
        } else {
          await backup.rename(target.path);
        }
        rethrow;
      }
      _changes.add(null);
    } finally {
      await _discard(manifest);
      if (backup != null) await _discard(backup);
    }
  }

  Future<T> _exclusive<T>(Directory dir, Future<T> Function() op) {
    final result = _pending.then((_) async {
      if (Platform.isAndroid) {
        // На Android файловая блокировка общая для изолятов одного процесса.
        final port = RawReceivePort();
        final name = 'keqdroid.geo:${dir.path}';
        final wait = Stopwatch()..start();
        try {
          while (!IsolateNameServer.registerPortWithName(port.sendPort, name)) {
            if (wait.elapsed >= _timeout) {
              throw TimeoutException('Geo files are busy');
            }
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
          try {
            return await op();
          } finally {
            IsolateNameServer.removePortNameMapping(name);
          }
        } finally {
          port.close();
        }
      }
      final lock = await File(
        p.join(dir.path, 'geo_custom.lock'),
      ).open(mode: FileMode.append);
      try {
        await lock.lock(FileLock.blockingExclusive);
        return await op();
      } finally {
        await lock.close();
      }
    });
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  static Future<File> _temp(Directory dir) => File(
    p.join(
      dir.path,
      '.geo-${DateTime.now().microsecondsSinceEpoch}-${_random.nextInt(1 << 32)}.part',
    ),
  ).create(exclusive: true);

  static Future<void> _discard(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException catch (e) {
      AppLogger.instance.warn('Geo temporary file not removed', error: e);
    }
  }

  static String urlFor(AppSettings settings, GeoDatKind kind) =>
      kind == GeoDatKind.geoip ? settings.geoipUrl : settings.geositeUrl;

  static bool isDue(
    String url,
    int hours,
    GeoCustomInfo? installed,
    DateTime now,
  ) =>
      hours > 0 &&
      url.trim().isNotEmpty &&
      installed != null &&
      installed.source == GeoCustomSource.url &&
      !now.isBefore(installed.installedAt.add(Duration(hours: hours)));

  Future<void> updateDue(
    StorageService storage, {
    int? httpPort,
    Dio? client,
  }) async {
    try {
      final settings = await storage.getSettings();
      if (settings.geoAutoUpdateHours <= 0 ||
          (settings.geoipUrl.isEmpty && settings.geositeUrl.isEmpty)) {
        return;
      }
      final custom = await metadata();
      for (final kind in GeoDatKind.values) {
        final url = urlFor(settings, kind);
        final installed = custom[kind];
        if (!isDue(
          url,
          settings.geoAutoUpdateHours,
          installed,
          DateTime.now(),
        )) {
          continue;
        }
        try {
          await _download(
            kind,
            url,
            client: client,
            httpPort: httpPort,
            canCommit: (current) async {
              if (Platform.isAndroid) await storage.reloadFromDisk();
              final latest = await storage.getSettings();
              final active = current[kind];
              return active?.installedAt == installed?.installedAt &&
                  urlFor(latest, kind) == url &&
                  isDue(url, latest.geoAutoUpdateHours, active, DateTime.now());
            },
          );
        } catch (_) {
          AppLogger.instance.warn('Automatic ${kind.fileName} update failed');
        }
      }
    } catch (e) {
      AppLogger.instance.warn('Could not check for geo updates', error: e);
    }
  }

  Future<void> updateDueOnDesktop(StorageService storage) async {
    try {
      final settings = await storage.getSettings();
      if (settings.geoAutoUpdateHours <= 0) return;
      final proxy = await resolveLocalProxyForBackground(
        storage.getActiveLocalHttpPort(),
      );
      await updateDue(storage, httpPort: proxy?.call());
    } catch (e) {
      AppLogger.instance.warn('Could not check for geo updates', error: e);
    }
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/services/geo_asset_service.dart';
import 'package:keqdroid/services/geo_custom_service.dart';
import 'package:keqdroid/services/storage_service.dart';
import 'package:path/path.dart' as p;

import '../helpers/test_storage.dart';

List<int> _entry(String code, List<int> value) {
  final body = [
    0x0a,
    code.length,
    ...code.codeUnits,
    0x12,
    value.length,
    ...value,
  ];
  return [0x0a, body.length, ...body];
}

List<int> _ip(String code) => _entry(code, [0x0a, 4, 192, 0, 2, 0, 0x10, 24]);
List<int> _site(String code) => _entry(code, [0x12, 3, 0x6f, 0x72, 0x67]);

class _Adapter implements HttpClientAdapter {
  _Adapter(this.respond);
  final FutureOr<ResponseBody> Function(Uri) respond;
  final requests = <Uri>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options.uri);
    expect(options.followRedirects, isFalse);
    return respond(options.uri);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const ip = GeoDatKind.geoip;
  const site = GeoDatKind.geosite;
  const url = 'https://example.com/db';
  late Directory root;
  late Directory bundled;
  late Directory custom;
  late GeoCustomService service;

  File database(Directory dir, GeoDatKind kind) =>
      File(p.join(dir.path, kind.fileName));
  Future<String?> fromBundle() async => bundled.path;
  Future<String?> active() => service.resolveDesktopDir(fromBundle);
  Future<void> put(GeoDatKind kind, List<int> bytes) =>
      service.installFile(kind, Stream.value(bytes), size: bytes.length);

  Dio dio(_Adapter adapter) {
    final client = Dio()..httpClientAdapter = adapter;
    addTearDown(() => client.close(force: true));
    return client;
  }

  Future<StorageService> autoUpdateSettings() => buildStorageService(
    initialValues: {
      'keqdis_settings': const AppSettings(
        geositeUrl: url,
        geoAutoUpdateHours: 24,
      ).toJsonString(),
    },
  );

  Future<void> makeGeositeDue() async {
    final metadata = await service.metadata();
    final stale = DateTime.now().toUtc().subtract(const Duration(days: 2));
    await File(p.join(custom.path, 'geo_custom.json')).writeAsString(
      jsonEncode({
        for (final entry in metadata.entries)
          entry.key.fileName: {
            ...entry.value.toJson(),
            if (entry.key == site) 'installedAt': stale.toIso8601String(),
          },
      }),
    );
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('keq_geo_custom_');
    bundled = await Directory(p.join(root.path, 'bundle')).create();
    custom = Directory(p.join(root.path, 'custom'));
    await database(bundled, ip).writeAsBytes(_ip('RU'));
    await database(bundled, site).writeAsBytes(_site('RU'));
    service = GeoCustomService(
      directory: () async => custom,
      bundledDirectory: fromBundle,
      inPlace: false,
      maxBytes: 64,
    );
    GeoAssetService.resetCacheForTests();
  });

  tearDown(() => root.delete(recursive: true));

  test(
    'single import fills the pair and reset returns to packaged lookup',
    () async {
      expect(await active(), bundled.path);
      expect(await custom.exists(), isFalse);
      await put(site, _site('DE'));
      expect(await active(), custom.path);
      final metadata = await service.metadata();
      expect(metadata.keys, [site]);
      expect(metadata[site]!.source, GeoCustomSource.file);
      expect(metadata[site]!.installedAt.isUtc, isTrue);
      expect(metadata[site]!.size, _site('DE').length);
      expect(await database(custom, ip).readAsBytes(), _ip('RU'));
      expect(await database(custom, site).readAsBytes(), _site('DE'));
      expect(
        await File(p.join(custom.path, 'geo_custom.json')).readAsString(),
        contains('"geosite.dat":{"source":"file","installedAt":"'),
      );

      await database(bundled, ip).writeAsBytes(_ip('CN'));
      await database(
        bundled,
        ip,
      ).setLastModified(DateTime.now().add(const Duration(minutes: 1)));
      expect(await active(), custom.path);
      expect(await database(custom, ip).readAsBytes(), _ip('CN'));

      await service.reset(site);
      expect(await database(custom, site).readAsBytes(), _site('RU'));
      expect(await service.metadata(), isEmpty);
      expect(await active(), bundled.path);
    },
  );

  test('reset of one custom file preserves the other', () async {
    await put(ip, _ip('CN'));
    await put(site, _site('DE'));
    await service.reset(ip);
    expect(await active(), custom.path);
    expect((await service.metadata()).keys, [site]);
    expect(await database(custom, ip).readAsBytes(), _ip('RU'));
    expect(await database(custom, site).readAsBytes(), _site('DE'));
  });

  test('index and mihomo copy notice a same-size import and reset', () async {
    final mihomo = File(p.join(root.path, site.fileName));
    await put(site, _site('DE'));
    final original = await GeoAssetService.indexInDirectory((await active())!);
    expect(original.geositeCodes, {'de'});
    await GeoCustomService.copyToMihomo(database(custom, site), mihomo);
    expect(await mihomo.readAsBytes(), _site('DE'));

    // Как если бы файл обновил другой изолят: кэш индекса не сбрасываем.
    await put(site, _site('CN'));
    expect(
      (await GeoAssetService.indexInDirectory((await active())!)).geositeCodes,
      {'cn'},
    );
    await GeoCustomService.copyToMihomo(database(custom, site), mihomo);
    expect(await mihomo.readAsBytes(), _site('CN'));

    await service.reset(site);
    expect(
      (await GeoAssetService.indexInDirectory((await active())!)).geositeCodes,
      {'ru'},
    );
    await GeoCustomService.copyToMihomo(database(bundled, site), mihomo);
    expect(await mihomo.readAsBytes(), _site('RU'));
  });

  test('metadata publication failure restores the previous file', () async {
    await custom.create();
    await database(custom, site).writeAsBytes(_site('RU'));
    final badManifest = await Directory(
      p.join(custom.path, 'geo_custom.json'),
    ).create();
    await expectLater(
      put(site, _site('CN')),
      throwsA(isA<FileSystemException>()),
    );
    expect(await database(custom, site).readAsBytes(), _site('RU'));
    expect(await badManifest.exists(), isTrue);
    expect(
      await custom.list().where((e) => e.path.endsWith('.part')).isEmpty,
      isTrue,
    );
  });

  test(
    'Android writes in place, reset restores the asset and official install clears metadata',
    () async {
      service = GeoCustomService(directory: () async => custom, inPlace: true);
      await put(ip, _ip('CN'));
      await put(site, _site('DE'));
      await service.installOfficialGeoip((file) async {
        await file.writeAsBytes(_ip('RU'));
      });
      expect((await service.metadata()).keys, [site]);
      expect(await database(custom, ip).readAsBytes(), _ip('RU'));
      await service.reset(site);
      expect(await service.metadata(), isEmpty);
      expect(await database(custom, site).length(), greaterThan(1024));
    },
  );

  test(
    'downloads over HTTPS with progress and records the configured source',
    () async {
      final payload = _site('DE');
      final adapter = _Adapter(
        (uri) => uri.path == '/db'
            ? ResponseBody.fromString(
                '',
                302,
                headers: {
                  'location': ['/latest'],
                },
              )
            : ResponseBody.fromBytes(
                payload,
                200,
                headers: {
                  'content-length': ['${payload.length}'],
                },
              ),
      );
      final progress = <double?>[];
      await service.download(
        site,
        url,
        client: dio(adapter),
        onProgress: progress.add,
      );
      expect(adapter.requests.map((v) => v.path), ['/db', '/latest']);
      expect(progress, [1]);
      final info = (await service.metadata())[site]!;
      expect(info.source, GeoCustomSource.url);
      expect(info.url, url);
      expect(await database(custom, site).readAsBytes(), payload);
    },
  );

  test(
    'rejects initial HTTP, HTTPS downgrades and more than five redirects',
    () async {
      final adapter = _Adapter(
        (uri) => ResponseBody.fromString(
          '',
          302,
          headers: {
            'location': [
              uri.path == '/to-http' ? 'http://example.org/file' : '/again',
            ],
          },
        ),
      );
      final client = dio(adapter);
      await expectLater(
        service.download(site, 'http://example.com/db', client: client),
        throwsA(GeoCustomError.invalidUrl),
      );
      expect(adapter.requests, isEmpty);
      await expectLater(
        service.download(site, 'https://example.com/to-http', client: client),
        throwsA(GeoCustomError.invalidUrl),
      );
      expect(adapter.requests.length, 1);
      adapter.requests.clear();
      await expectLater(
        service.download(site, url, client: client),
        throwsA(isA<HttpException>()),
      );
      expect(adapter.requests.length, 6);
    },
  );

  test(
    'rejects oversized headers and cuts off oversized chunked bodies',
    () async {
      ResponseBody tooBig(Uri uri) => ResponseBody.fromBytes(
        _site('RU'),
        200,
        headers: {
          'content-length': ['65'],
        },
      );
      await expectLater(
        service.download(site, url, client: dio(_Adapter(tooBig))),
        throwsA(GeoCustomError.tooLarge),
      );
      var sent = 0;
      Stream<Uint8List> chunks() async* {
        for (var i = 0; i < 10; i++) {
          sent++;
          yield Uint8List(40);
        }
      }

      final chunked = _Adapter((_) => ResponseBody(chunks(), 200));
      await expectLater(
        service.download(site, url, client: dio(chunked)),
        throwsA(GeoCustomError.tooLarge),
      );
      expect(sent, lessThan(10));
      expect(await service.metadata(), isEmpty);
      expect(
        await custom.list().where((e) => e.path.endsWith('.part')).isEmpty,
        isTrue,
      );
    },
  );

  test(
    'invalid HTTP response and invalid database leave the old file and metadata',
    () async {
      await put(site, _site('DE'));
      final stamp = File(p.join(custom.path, 'geo_custom.json'));
      final before = await stamp.readAsString();
      final adapter = _Adapter(
        (uri) =>
            ResponseBody.fromString('<html>', uri.path == '/db' ? 200 : 503),
      );
      final client = dio(adapter);
      await expectLater(
        service.download(site, url, client: client),
        throwsFormatException,
      );
      await expectLater(
        service.download(site, 'https://example.com/error', client: client),
        throwsA(isA<HttpException>()),
      );
      expect(await stamp.readAsString(), before);
      expect(await database(custom, site).readAsBytes(), _site('DE'));
      expect(
        await custom.list().where((e) => e.path.endsWith('.part')).isEmpty,
        isTrue,
      );
    },
  );

  test('auto-update requires a URL installation and an elapsed interval', () {
    final now = DateTime.utc(2026, 12, 7, 18);
    GeoCustomInfo installed(
      Duration age, {
      GeoCustomSource source = GeoCustomSource.url,
    }) =>
        GeoCustomInfo(source: source, installedAt: now.subtract(age), size: 1);
    final due = installed(const Duration(hours: 6));
    expect(GeoCustomService.isDue(url, 0, due, now), isFalse);
    expect(GeoCustomService.isDue('', 6, due, now), isFalse);
    expect(GeoCustomService.isDue(url, 6, null, now), isFalse);
    final imported = installed(
      const Duration(days: 1),
      source: GeoCustomSource.file,
    );
    expect(GeoCustomService.isDue(url, 6, imported, now), isFalse);
    final recent = installed(const Duration(hours: 5, minutes: 59));
    expect(GeoCustomService.isDue(url, 6, recent, now), isFalse);
    expect(GeoCustomService.isDue(url, 6, due, now), isTrue);
  });

  test('reset keeps the bundled database even with a configured URL', () async {
    final storage = await autoUpdateSettings();
    final adapter = _Adapter((_) => ResponseBody.fromBytes(_site('DE'), 200));
    final client = dio(adapter);
    await service.download(site, url, client: client);
    await service.reset(site);
    adapter.requests.clear();

    await service.updateDue(storage, client: client);

    expect(adapter.requests, isEmpty);
    expect(await active(), bundled.path);
    expect(await service.metadata(), isEmpty);
    expect((await storage.getSettings()).geositeUrl, url);
  });

  test('auto-update leaves an expired file import in place', () async {
    final storage = await autoUpdateSettings();
    final adapter = _Adapter((_) => ResponseBody.fromBytes(_site('CN'), 200));
    await put(site, _site('DE'));
    await makeGeositeDue();

    await service.updateDue(storage, client: dio(adapter));

    expect(adapter.requests, isEmpty);
    expect(await database(custom, site).readAsBytes(), _site('DE'));
    expect((await service.metadata())[site]!.source, GeoCustomSource.file);
  });

  test('auto-update replaces an expired URL installation', () async {
    final storage = await autoUpdateSettings();
    final adapter = _Adapter((_) => ResponseBody.fromBytes(_site('DE'), 200));
    await service.download(site, url, client: dio(adapter));
    await makeGeositeDue();
    final installedAt = (await service.metadata())[site]!.installedAt;
    final update = _Adapter((_) => ResponseBody.fromBytes(_site('CN'), 200));

    await service.updateDue(storage, client: dio(update));

    expect(update.requests, [Uri.parse(url)]);
    expect(await database(custom, site).readAsBytes(), _site('CN'));
    final info = (await service.metadata())[site]!;
    expect(info.source, GeoCustomSource.url);
    expect(info.installedAt.isAfter(installedAt), isTrue);
  });

  test('reset wins over a pending auto-update', () async {
    final storage = await autoUpdateSettings();
    final original = _Adapter((_) => ResponseBody.fromBytes(_site('DE'), 200));
    await service.download(site, url, client: dio(original));
    await makeGeositeDue();
    final requested = Completer<void>();
    final release = Completer<void>();
    final update = _Adapter((_) async {
      requested.complete();
      await release.future;
      return ResponseBody.fromBytes(_site('CN'), 200);
    });

    final pending = service.updateDue(storage, client: dio(update));
    try {
      await requested.future.timeout(const Duration(seconds: 5));
      await service.reset(site);
    } finally {
      release.complete();
      await pending;
    }

    expect(await active(), bundled.path);
    expect(await service.metadata(), isEmpty);
    expect(await database(custom, site).readAsBytes(), _site('RU'));
  });
}

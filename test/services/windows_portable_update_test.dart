import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/services/release_signature.dart';
import 'package:keqdroid/services/update_service.dart';
import 'package:path/path.dart' as p;

import '../helpers/zip_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  final keys = ReleaseSignature.publicKeys;
  final ed25519 = Ed25519();
  final common = randomBytes(450000, 1);
  late Directory temp;
  late Directory cacheRoot;
  late File cachedZip;
  late HttpServer server;
  late SimpleKeyPair key;
  late String manifest;
  late String signature;
  late Uint8List payload;
  var supportsRange = true;
  final ranges = <String?>[];

  Uint8List release(int seed) => buildZip([
    FixtureEntry('data/app.so', randomBytes(120000, seed)),
    FixtureEntry('mihomo.exe', common),
  ]);

  Future<UpdateInfo> prepare(String version, Uint8List zip) async {
    final name = 'keqdroid-windows-x64-$version.zip';
    payload = zip;
    manifest = '${sha256.convert(zip)}  $name\n';
    signature = base64Encode(
      (await ed25519.sign(utf8.encode(manifest), keyPair: key)).bytes,
    );
    ranges.clear();
    final root = 'http://127.0.0.1:${server.port}';
    return UpdateInfo(
      currentVersion: '0.41.3',
      latestVersion: version,
      downloadUrl: '$root/$name',
      apkSize: zip.length,
      assetName: name,
      checksumUrl: '$root/SHA256SUMS',
      signatureUrl: '$root/SHA256SUMS.sig',
    );
  }

  Future<bool> update(UpdateInfo info, {void Function()? onApplying}) =>
      HttpOverrides.runWithHttpOverrides(
        () => UpdateService.downloadAndInstall(info, onApplying: onApplying),
        _RealHttpOverrides(),
      );

  // без keqdroid.exe проверяем передачу архива распаковщику без замены приложения
  Future<void> expectInstallerReached(
    UpdateInfo info, {
    void Function()? onApplying,
  }) => expectLater(
    update(info, onApplying: onApplying),
    throwsA(
      isA<StateError>().having(
        (error) => error.message,
        'message',
        'Update archive does not contain keqdroid.exe',
      ),
    ),
  );

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('keqdroid_portable_test_');
    final downloads = await Directory(p.join(temp.path, 'downloads')).create();
    cacheRoot = await Directory(p.join(temp.path, 'cache')).create();
    cachedZip = File(p.join(cacheRoot.path, 'portable-update', 'latest.zip'));
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      pathProvider,
      (call) async => switch (call.method) {
        'getTemporaryDirectory' => downloads.path,
        'getApplicationCacheDirectory' => cacheRoot.path,
        _ => null,
      },
    );
    key = await ed25519.newKeyPair();
    ReleaseSignature.publicKeys = [
      base64Encode((await key.extractPublicKey()).bytes),
    ];
    supportsRange = true;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final response = request.response;
      switch (request.uri.path) {
        case '/SHA256SUMS':
          response.write(manifest);
        case '/SHA256SUMS.sig':
          response.write(signature);
        default:
          final range = request.headers.value(HttpHeaders.rangeHeader);
          ranges.add(range);
          final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range ?? '');
          if (supportsRange && match != null) {
            final start = int.parse(match[1]!);
            final end = int.parse(match[2]!);
            response
              ..statusCode = HttpStatus.partialContent
              ..headers.set(
                'content-range',
                'bytes $start-$end/${payload.length}',
              )
              ..add(Uint8List.sublistView(payload, start, end + 1));
          } else {
            response
              ..contentLength = payload.length
              ..add(payload);
          }
      }
      await response.close();
    });
  });

  tearDown(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(pathProvider, null);
    ReleaseSignature.publicKeys = keys;
    await server.close(force: true);
    await temp.delete(recursive: true);
  });

  group('Обновление портативной Windows', skip: !Platform.isWindows, () {
    test('первый ZIP целиком, следующий частями, в кэше один архив', () async {
      final old = release(2);
      final next = release(3);
      var applyingCount = 0;

      await expectInstallerReached(
        await prepare('0.41.4', old),
        onApplying: () => applyingCount++,
      );
      expect(applyingCount, 1);
      expect(ranges, [null]);
      expect(await cachedZip.readAsBytes(), old);

      await expectInstallerReached(await prepare('0.41.5', next));
      expect(ranges.first, 'bytes=0-0');
      expect(ranges, isNot(contains(null)));
      expect(await cachedZip.readAsBytes(), next);
      expect(cachedZip.parent.listSync().map((entry) => entry.path), [
        cachedZip.path,
      ]);
    });

    test('сервер без Range отдаёт полный ZIP, который заменяет кэш', () async {
      await cachedZip.parent.create(recursive: true);
      await cachedZip.writeAsBytes(release(2));
      final next = release(3);
      supportsRange = false;

      await expectInstallerReached(await prepare('0.41.5', next));
      expect(ranges, ['bytes=0-0', null]);
      expect(await cachedZip.readAsBytes(), next);
    });

    test('повреждённые данные кэша приводят к загрузке целого ZIP', () async {
      final old = release(2);
      old[dataOffset(old, readEntries(old).last) + 10] ^= 1;
      await cachedZip.parent.create(recursive: true);
      await cachedZip.writeAsBytes(old);
      final next = release(3);

      await expectInstallerReached(await prepare('0.41.5', next));
      expect(ranges.first, 'bytes=0-0');
      expect(ranges.where((range) => range == null), hasLength(1));
      expect(ranges.last, isNull);
      expect(await cachedZip.readAsBytes(), next);
    });

    test('ошибка подписи оставляет прежний кэш, без установки', () async {
      final old = release(2);
      await cachedZip.parent.create(recursive: true);
      await cachedZip.writeAsBytes(old);
      final info = await prepare('0.41.5', release(3));
      signature = 'invalid';
      var applyingCalled = false;

      await expectLater(
        update(info, onApplying: () => applyingCalled = true),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('is not signed'),
          ),
        ),
      );
      expect(applyingCalled, isFalse);
      expect(ranges, isNot(contains(null)));
      expect(await cachedZip.readAsBytes(), old);
    });

    test('ошибка записи в кэш не блокирует обычную установку', () async {
      await cachedZip.parent.create();
      await Directory(cachedZip.path).create();

      await expectInstallerReached(await prepare('0.41.4', release(2)));
      expect(ranges, [null]);
      expect(cachedZip.parent.listSync().map((entry) => entry.path), [
        cachedZip.path,
      ]);
    });

    test('отмена докачки по кускам не запускает скачивание целиком', () async {
      await cachedZip.parent.create(recursive: true);
      await cachedZip.writeAsBytes(release(2));
      final info = await prepare('0.41.5', release(3));
      final token = CancelToken();

      await expectLater(
        HttpOverrides.runWithHttpOverrides(
          () => UpdateService.downloadAndInstall(
            info,
            cancelToken: token,
            onProgress: (_, _) {
              if (!token.isCancelled) token.cancel('cancelled');
            },
          ),
          _RealHttpOverrides(),
        ),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      expect(ranges, isNot(contains(null)));
    });
  });
}

class _RealHttpOverrides extends HttpOverrides {}

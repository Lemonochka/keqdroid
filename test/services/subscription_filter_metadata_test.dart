import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/services/storage_service.dart';
import 'package:keqdroid/services/subscription_body_parser.dart';
import 'package:keqdroid/services/subscription_service.dart';
import 'package:mocktail/mocktail.dart';

class _MockStorageService extends Mock implements StorageService {}

class _StaticAdapter implements HttpClientAdapter {
  _StaticAdapter(this.body);

  final String body;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromBytes(
      utf8.encode(body),
      200,
      headers: {
        Headers.contentTypeHeader: ['text/plain; charset=utf-8'],
      },
    );
  }
}

void main() {
  const realTrafficNode =
      'vless://11111111-1111-1111-1111-111111111111@198.51.100.10:443'
      '?security=reality&type=tcp#🇷🇺 LTE | ∞ Зарубежный трафик  📱';
  const nullRouteStub =
      'vless://00000000-0000-0000-0000-000000000000@0.0.0.0:1'
      '?security=none&type=tcp#Info';
  const normalNode =
      'vless://22222222-2222-2222-2222-222222222222@198.51.100.11:443'
      '?security=reality&type=tcp#Frankfurt';

  test('AppSettings.filterMetadataServers defaults to true and roundtrips', () {
    const defaults = AppSettings();
    expect(defaults.filterMetadataServers, isTrue);

    final json = defaults.copyWith(filterMetadataServers: false).toJson();
    expect(json['filterMetadataServers'], isFalse);

    final restored = AppSettings.fromJson(json);
    expect(restored.filterMetadataServers, isFalse);
  });

  test(
    'parseBody filters metadata remarks by default but keeps null-route filtering when disabled',
    () {
      final payload = [realTrafficNode, nullRouteStub, normalNode].join('\n');

      final filtered = SubscriptionBodyParser.parseBody(payload);
      expect(filtered, [normalNode]);

      final unfiltered = SubscriptionBodyParser.parseBody(
        payload,
        filterMetadataNames: false,
      );
      expect(unfiltered, [realTrafficNode, normalNode]);
    },
  );

  test(
    'SubscriptionService respects AppSettings.filterMetadataServers',
    () async {
      final payload = [realTrafficNode, nullRouteStub, normalNode].join('\n');
      final storage = _MockStorageService();

      when(() => storage.getSettings()).thenAnswer(
        (_) async => const AppSettings(
          shareDeviceHwid: false,
          filterMetadataServers: false,
        ),
      );

      final dio = Dio()..httpClientAdapter = _StaticAdapter(payload);
      final service = SubscriptionService(storage, dio: dio);
      final result = await service.fetchRaw('https://example.com/sub');

      expect(result.configs, [realTrafficNode, normalNode]);
    },
  );
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/utils/geo_asset_index.dart';
import 'package:keqdroid/utils/geo_dat_reader.dart';
import 'package:keqdroid/utils/geo_rule_sanitizer.dart';
import 'package:keqdroid/utils/routing_presets.dart';

// Пресеты держатся на кодах geosite и geoip: неизвестный код санитайзер выбрасывает
// молча, и карточка в шторке перестаёт делать хоть что-то.
void main() {
  final geosite = File('assets/bin/windows/geosite.dat');

  test('каждый geosite-код пресетов есть во вшитой базе', () async {
    final present = await GeoDatReader.codes(geosite);
    final used = {
      for (final preset in RoutingPresets.all)
        for (final v in preset.values)
          if (v.toLowerCase().startsWith('geosite:'))
            v.substring('geosite:'.length).toLowerCase(),
    };
    expect(used.difference(present), isEmpty);
  });

  test(
    'встроенный реестр кодов знает все 337 geoip, 1648 geosite и готовые списки Игры и Мессенджеры',
    () {
      expect(GeoAssetIndex.builtin.geoipCodes.length, 337);
      expect(GeoAssetIndex.builtin.geositeCodes.length, 1648);
      for (final code in const [
        'geoip:aws',
        'geoip:discord',
        'geoip:whatsapp',
        'geoip:steam',
        'geoip:epic',
        'geoip:riot',
        'geosite:grok',
        'geosite:sber',
        'geosite:tbank',
      ]) {
        expect(isKnownGeoToken(code, GeoAssetIndex.builtin), isTrue, reason: code);
      }

      final games = RoutingPresets.all.where((p) => p.id == 'games').singleOrNull;
      expect(games, isNotNull);
      expect(games!.field, RoutingField.proxy);
      expect(
        games.values,
        containsAll([
          'geosite:category-games',
          'geoip:steam',
          'geoip:epic',
          'geoip:riot',
          'geoip:roblox',
          'geoip:blizzard',
          'geoip:ea',
          'geoip:ubisoft',
          'geoip:playstation',
          'geoip:xbox',
        ]),
      );
      expect(
        RoutingPresets.messengers,
        containsAll(['geoip:telegram', 'geoip:discord', 'geoip:whatsapp']),
      );

      for (final preset in RoutingPresets.all) {
        for (final v in preset.values) {
          expect(
            isKnownGeoToken(v, GeoAssetIndex.builtin),
            isTrue,
            reason: '${preset.id}: $v',
          );
        }
      }
    },
  );

  test('«Российские сайты» по-прежнему берут зоны .ru, .su и .рф', () async {
    // Прежний ручной пресет держался на этих трёх зонах, а банки целиком
    // лежали в .ru. Пропади они из category-ru, склейка потеряла бы главное.
    final domains = await GeoDatReader.domains(geosite, 'category-ru');
    final zones = {
      for (final d in domains)
        if (d.type == GeoDomainType.domain) d.value,
    };
    expect(zones, containsAll(['ru', 'su', 'xn--p1ai']));
  });

  // geosite:ir у Chocolate4U покрывает обе иранские зоны плюс иранские сайты на чужих, без него пресет держался бы на 190 доменах v2fly
  test(
    '«Иранские сайты» берут зоны .ir и .ایران и иранские CDN по адресам',
    () async {
      final domains = await GeoDatReader.domains(geosite, 'ir');
      final zones = {
        for (final d in domains)
          if (d.type == GeoDomainType.domain) d.value,
      };
      expect(zones, containsAll(['ir', 'xn--mgba3a4f16a']));
      expect(domains.length, greaterThan(10000));

      final geoip = File('assets/bin/windows/geoip.dat');
      for (final cdn in [
        'arvancloud',
        'derakcloud',
        'iranserver',
        'parspack',
      ]) {
        expect(await GeoDatReader.cidrs(geoip, cdn), isNotEmpty, reason: cdn);
      }
    },
  );
}

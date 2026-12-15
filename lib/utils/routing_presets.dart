// голое слово без точки (ru) задаёт суффикс домена и ловит все *.ru без geo-базы

enum RoutingField { direct, proxy, blocked }

class RoutingPreset {
  const RoutingPreset({
    required this.id,
    required this.field,
    required this.values,
    this.unmatched,
    this.offRunetDirect = false,
  });

  final String id;

  final RoutingField field;

  final List<String> values;

  // через VPN сам по себе ничего не меняет, пока остальное и так идёт в VPN
  final RoutingField? unmatched;

  // выключает маршруты, которые пускают напрямую весь рунет: с ними русский сайт не из списка ушёл бы мимо VPN
  final bool offRunetDirect;
}

class RoutingPresets {
  RoutingPresets._();

  // единственный источник значений по умолчанию: на них ссылаются AppSettings и сброс экрана
  static const String defaultDirectRules = 'ru, yandex.ru, vk.com';
  static const String defaultProxyRules = '';
  static const String defaultBlockedRules = '';

  // category-ru уже несёт зоны ru, su, рф и около тысячи российских сервисов на чужих доменах.
  // geoip:ru не входит намеренно: российскими по адресу выглядят и кэши у провайдера (TikTok через Akamai в Дом.ру)
  static const List<String> russia = ['geosite:category-ru'];

  // Chocolate4U/Iran-v2ray-rules, доклеен в базы через tool/fetch_xray_geo.ps1. geoip вместе с иранскими CDN,
  // как в их образце: часть иранских сайтов не пускает зарубежные адреса, а внутри страны иностранные CDN своих узлов не держат
  static const List<String> iran = [
    'geosite:ir',
    'geoip:ir',
    'geoip:arvancloud',
    'geoip:derakcloud',
    'geoip:iranserver',
    'geoip:parspack',
  ];

  // этих шести адресов во вшитой category-ads-all нет
  static const List<String> ads = [
    'geosite:category-ads-all',
    'scorecardresearch.com',
    'criteo.com',
    'criteo.net',
    'outbrain.com',
    'rubiconproject.com',
    'adsrvr.org',
  ];

  static const List<String> torrent = ['geosite:category-public-tracker'];

  static const List<String> banksGov = [
    'geosite:category-bank-ru',
    'geosite:category-gov-ru',
    'gosuslugi.ru',
    'mos.ru',
    'nalog.ru',
    'nspk.ru',
  ];

  static const List<String> ai = ['geosite:category-ai-!cn'];

  static const List<String> messengers = [
    'geosite:telegram',
    'geosite:discord',
    'geosite:whatsapp',
    'geosite:signal',
    'geoip:telegram',
    'geoip:discord',
    'geoip:whatsapp',
  ];

  static const List<String> streaming = [
    'geosite:youtube',
    'geosite:twitch',
    'geosite:netflix',
    'geosite:spotify',
    'geosite:soundcloud',
  ];

  static const List<String> games = [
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
  ];

  // Re-filter (1andrevich) доклеен в базы через tool/fetch_xray_geo.ps1; оба кода, потому что часть сервисов ходит по IP без домена
  static const List<String> reFilter = ['geosite:refilter', 'geoip:refilter'];

  // hxehex/russia-mobile-internet-whitelist, доклеен тем же скриптом. Подсети оттуда не берём: под TUN правило по подсети
  // пустит напрямую любой сайт в диапазоне, а на net4people в октябре 2026 их списки ошибались в обе стороны
  static const List<String> whitelist = ['geosite:ru-whitelist'];

  static const List<RoutingPreset> all = [
    RoutingPreset(id: 'ru', field: RoutingField.direct, values: russia),
    RoutingPreset(id: 'ir', field: RoutingField.direct, values: iran),
    RoutingPreset(id: 'ads', field: RoutingField.blocked, values: ads),
    RoutingPreset(id: 'torrent', field: RoutingField.direct, values: torrent),
    RoutingPreset(
      id: 'banks_gov',
      field: RoutingField.direct,
      values: banksGov,
    ),
    RoutingPreset(id: 'ai', field: RoutingField.proxy, values: ai),
    RoutingPreset(
      id: 'messengers',
      field: RoutingField.proxy,
      values: messengers,
    ),
    RoutingPreset(
      id: 'streaming',
      field: RoutingField.proxy,
      values: streaming,
    ),
    RoutingPreset(id: 'games', field: RoutingField.proxy, values: games),
    RoutingPreset(
      id: 'refilter',
      field: RoutingField.proxy,
      values: reFilter,
      unmatched: RoutingField.direct,
    ),
    RoutingPreset(
      id: 'whitelist',
      field: RoutingField.direct,
      values: whitelist,
      unmatched: RoutingField.proxy,
      offRunetDirect: true,
    ),
  ];

  static String mergeValues(String existing, List<String> additions) {
    final result = <String>[];
    final seen = <String>{};

    void addAll(Iterable<String> items) {
      for (final raw in items) {
        final v = raw.trim();
        if (v.isEmpty) continue;
        final key = v.toLowerCase();
        if (seen.add(key)) result.add(v);
      }
    }

    addAll(existing.split(RegExp(r'[\n,]')));
    addAll(additions);
    return result.join(', ');
  }
}

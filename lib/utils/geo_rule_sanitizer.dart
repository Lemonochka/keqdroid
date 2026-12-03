import '../models/app_settings.dart';
import 'geo_asset_index.dart';
import 'rule_lists.dart';

typedef GeoSanitizeResult = ({AppSettings settings, List<String> dropped});

// только для генераторов: сохранённые настройки не трогаем, с другой базой правило может работать
GeoSanitizeResult stripUnknownGeoTokens(
  AppSettings settings,
  GeoAssetIndex index,
) {
  final direct = stripUnknownGeoTokensText(settings.directRules, index);
  final proxy = stripUnknownGeoTokensText(settings.proxyRules, index);
  final blocked = stripUnknownGeoTokensText(settings.blockedRules, index);
  final dropped = [...direct.dropped, ...proxy.dropped, ...blocked.dropped];
  final unchanged =
      direct.text == settings.directRules &&
      proxy.text == settings.proxyRules &&
      blocked.text == settings.blockedRules;

  if (unchanged) return (settings: settings, dropped: const []);

  return (
    settings: settings.copyWith(
      directRules: direct.text,
      proxyRules: proxy.text,
      blockedRules: blocked.text,
    ),
    dropped: dropped,
  );
}

({String text, List<String> dropped}) stripUnknownGeoTokensText(
  String raw,
  GeoAssetIndex index,
) {
  if (index.isEmpty) return (text: raw, dropped: const []);
  final kept = <String>[];
  final dropped = <String>[];
  var replaced = false;
  for (final trimmed in routingEntries(raw)) {
    if (isKnownGeoToken(trimmed, index)) {
      kept.add(trimmed);
    } else if (geoSubstitutes(trimmed, index) case final subs?) {
      kept.addAll(subs);
      replaced = true;
    } else {
      dropped.add(trimmed);
    }
  }
  if (dropped.isEmpty && !replaced) return (text: raw, dropped: const []);
  return (text: kept.join(', '), dropped: dropped);
}

List<String> unknownGeoTokens(String raw, GeoAssetIndex index) {
  if (index.isEmpty) return const [];
  final seen = <String>{};
  final unknown = <String>[];
  for (final trimmed in routingEntries(raw)) {
    if (isKnownGeoToken(trimmed, index)) continue;
    if (geoSubstitutes(trimmed, index) != null) continue;
    if (seen.add(trimmed.toLowerCase())) unknown.add(trimmed);
  }
  return unknown;
}

// замены по составу категории, а не по похожему имени: ru-blocked тоже про ru, но по смыслу обратен ru-direct
const _geositeAliases = {
  // huzgnm/ru-direct: category-ru v2fly + ru-available-only-inside runetfreedom + зоны .ru .su .рф
  'ru-direct': ['category-ru', 'ru-available-only-inside', 'tld-ru'],
  // runetfreedom: 98% его доменов есть в нашем refilter, замер 12.11.2026
  'ru-blocked': ['refilter'],
  // Loyalsoldier: 97 и 99% доменов есть в google@cn и apple@cn v2fly, замер 12.11.2026
  'google-cn': ['google@cn'],
  'apple-cn': ['apple@cn'],
};

// незнакомый код на известные, если для него есть замена и вся она есть в базе, иначе null
List<String>? geoSubstitutes(String token, GeoAssetIndex index) {
  final trimmed = token.trim();
  if (trimmed.startsWith('!')) return null;
  final lower = trimmed.toLowerCase();
  String? rawCode;
  if (lower.startsWith('geosite:')) {
    rawCode = lower.substring('geosite:'.length).trim();
  } else {
    for (final prefix in const [
      'ext:geosite.dat:',
      'ext-domain:geosite.dat:',
      'ext-site:geosite.dat:',
    ]) {
      if (lower.startsWith(prefix)) {
        rawCode = lower.substring(prefix.length).trim();
        break;
      }
    }
  }
  if (rawCode == null) return null;
  final targets = _geositeAliases[rawCode];
  if (targets == null ||
      !targets.every((t) => index.geositeCodes.contains(t.split('@').first))) {
    return null;
  }
  return [for (final code in targets) 'geosite:$code'];
}

bool isKnownGeoToken(String token, GeoAssetIndex index) {
  var lower = token.trim().toLowerCase();
  while (lower.startsWith('!')) {
    lower = lower.substring(1).trimLeft();
  }
  final bool checkGeoip;
  final String rest;
  if (lower.startsWith('geoip:')) {
    checkGeoip = true;
    rest = lower.substring('geoip:'.length);
  } else if (lower.startsWith('geosite:')) {
    checkGeoip = false;
    rest = lower.substring('geosite:'.length);
  } else if (lower.startsWith('ext:') ||
      lower.startsWith('ext-ip:') ||
      lower.startsWith('ext-domain:') ||
      lower.startsWith('ext-site:')) {
    final firstColon = lower.indexOf(':');
    final prefix = lower.substring(0, firstColon + 1);
    final body = lower.substring(firstColon + 1);
    final secondColon = body.indexOf(':');
    if (secondColon <= 0) return false;
    final file = body.substring(0, secondColon).trim();
    if (file.isEmpty) return false;
    rest = body.substring(secondColon + 1);
    if (file == 'geoip.dat' &&
        prefix != 'ext-domain:' &&
        prefix != 'ext-site:') {
      checkGeoip = true;
    } else if (file == 'geosite.dat' && prefix != 'ext-ip:') {
      checkGeoip = false;
    } else {
      var customCode = rest.trim();
      while (customCode.startsWith('!')) {
        customCode = customCode.substring(1).trimLeft();
      }
      final attr = customCode.indexOf('@');
      if (attr >= 0) customCode = customCode.substring(0, attr).trim();
      return customCode.isNotEmpty;
    }
  } else {
    return true;
  }

  var code = rest.trim();
  while (code.startsWith('!')) {
    code = code.substring(1).trimLeft();
  }
  final attr = code.indexOf('@');
  if (attr >= 0) code = code.substring(0, attr).trim();
  if (code.isEmpty) return false;

  final known = checkGeoip ? index.geoipCodes : index.geositeCodes;
  // база не прочиталась, не нам решать, что код неверный
  if (known.isEmpty) return true;
  return known.contains(code);
}

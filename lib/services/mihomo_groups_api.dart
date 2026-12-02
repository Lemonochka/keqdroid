import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/app_logger.dart';
import 'connections_service.dart';

typedef MihomoGroupState = ({
  String type,
  String? now,
  List<String> all,
  String? fixed,
});

// API ядра на петле: локальный инбаунд тут не нужен, туннель петлю не трогает
class MihomoGroupsApi {
  static Future<Map<String, MihomoGroupState>?> fetch() async {
    final body = await _call('GET', '/proxies');
    if (body == null) return null;
    final json = jsonDecode(body);
    final proxies = json is Map ? json['proxies'] : null;
    if (proxies is! Map) return null;
    return {
      for (final MapEntry(:key, :value) in proxies.entries)
        if (value is Map && value['all'] is List)
          key.toString(): (
            type: value['type']?.toString().toLowerCase() ?? '',
            now: value['now']?.toString(),
            all: [for (final m in value['all'] as List) m.toString()],
            fixed: switch (value['fixed']?.toString()) {
              final f? when f.isNotEmpty => f,
              _ => null,
            },
          ),
    };
  }

  // узлы proxy-providers в /proxies не попадают (tunnel.Proxies), их пинги лежат в /providers/proxies
  static Future<Map<String, int?>> delays() async {
    final out = <String, int?>{};
    void take(Object? proxy) {
      if (proxy is! Map) return;
      final name = proxy['name']?.toString();
      if (name == null || name.isEmpty) return;
      out[name] = lastDelay(proxy);
    }

    Object? field(String? body, String key) {
      final json = body == null ? null : jsonDecode(body);
      return json is Map ? json[key] : null;
    }

    final own = field(await _call('GET', '/proxies'), 'proxies');
    if (own is Map) own.values.forEach(take);
    final providers = field(
      await _call('GET', '/providers/proxies'),
      'providers',
    );
    if (providers is Map) {
      for (final provider in providers.values) {
        final proxies = provider is Map ? provider['proxies'] : null;
        if (proxies is List) proxies.forEach(take);
      }
    }
    return out;
  }

  // неудачная проверка пишется в history с delay 0 (adapter.URLTest)
  static int? lastDelay(Map<dynamic, dynamic> proxy) {
    if (proxy['alive'] == false) return null;
    final history = proxy['history'];
    if (history is! List || history.isEmpty) return null;
    final last = history.last;
    final delay = last is Map ? last['delay'] : null;
    return delay is num && delay > 0 ? delay.toInt() : null;
  }

  // у url-test и fallback PUT закрепляет узел (URLTest.Set), у select просто выбирает
  static Future<bool> select(String group, String member) async =>
      await _call(
        'PUT',
        '/proxies/${Uri.encodeComponent(group)}',
        body: jsonEncode({'name': member}),
      ) !=
      null;

  static Future<bool> unfix(String group) async =>
      await _call('DELETE', '/proxies/${Uri.encodeComponent(group)}') != null;

  // снимок id берём до смены группы, иначе в закрытие попали бы уже открытые на новом узле соединения
  static Future<List<String>> connectionIdsThrough(String group) async {
    final target = group.trim();
    if (target.isEmpty) return const [];
    final body = await _call('GET', '/connections');
    if (body == null) return const [];
    final Object? json;
    try {
      json = jsonDecode(body);
    } on FormatException {
      return const [];
    }
    final list = json is Map ? json['connections'] : null;
    if (list is! List) return const [];
    final ids = <String>[];
    for (final item in list) {
      if (item is! Map) continue;
      final id = item['id']?.toString() ?? '';
      final chains = item['chains'];
      if (id.isEmpty || chains is! List) continue;
      if (chains.any((c) => c?.toString() == target)) ids.add(id);
    }
    return ids;
  }

  static Future<int> closeConnectionIds(Iterable<String> ids) async {
    var closed = 0;
    for (final id in ids) {
      if (id.isEmpty) continue;
      if (await _call('DELETE', '/connections/${Uri.encodeComponent(id)}') !=
          null) {
        closed++;
      }
    }
    return closed;
  }

  static Future<bool> switchGroupAndCloseStale(
    String group, {
    String? member,
  }) async {
    final staleIds = await connectionIdsThrough(group);
    final switched = member != null
        ? await select(group, member)
        : await unfix(group);
    if (switched && staleIds.isNotEmpty) {
      unawaited(closeConnectionIds(staleIds));
    }
    return switched;
  }

  // старые сокеты на прежнем узле группы иначе висели бы до своего закрытия
  static Future<int> closeConnectionsThrough(String group) async =>
      closeConnectionIds(await connectionIdsThrough(group));

  static Future<String?> _call(
    String method,
    String path, {
    String? body,
  }) async {
    final port = ConnectionsService.activeClashPort();
    if (port == null) return null;
    final client = HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = const Duration(seconds: 2);
    try {
      // parse, а не Uri.http: имя группы уже в процентах, а ядро снимает их с параметра (getEscapeParam)
      final req = await client
          .openUrl(method, Uri.parse('http://127.0.0.1:$port$path'))
          .timeout(const Duration(seconds: 3));
      final secret = ConnectionsService.activeClashSecret();
      if (secret.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $secret');
      }
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(body);
      }
      final resp = await req.close().timeout(const Duration(seconds: 3));
      final text = await resp
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 3));
      if (resp.statusCode >= 200 && resp.statusCode < 300) return text;
      AppLogger.instance.debug(
        'Mihomo groups API $method $path returned HTTP ${resp.statusCode}',
      );
      return null;
    } on Object catch (e) {
      AppLogger.instance.debug(
        'Mihomo groups API $method $path failed',
        error: e,
      );
      return null;
    } finally {
      client.close(force: true);
    }
  }
}

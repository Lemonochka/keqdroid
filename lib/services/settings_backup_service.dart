import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/app_logger.dart';
import '../models/app_settings.dart';
import '../models/ping_sample.dart';
import '../models/routing_profile.dart';
import '../models/server_item.dart';
import '../models/subscription.dart';
import '../models/traffic_route.dart';
import '../utils/traffic_routes.dart';
import 'backup_crypto.dart';
import 'card_image_service.dart';
import 'storage_service.dart';

enum BackupSection { splitTunneling, subscriptions, servers, appSettings }

class KeqdroidBackup {
  final int version;
  final DateTime exportedAt;
  final Map<String, dynamic> data;

  const KeqdroidBackup({
    required this.version,
    required this.exportedAt,
    required this.data,
  });

  Map<String, dynamic> toJson() => {
    'format': 'keqdis_backup',
    'version': version,
    'exportedAt': exportedAt.toIso8601String(),
    'data': data,
  };

  String toJsonString({bool pretty = true}) {
    final obj = toJson();
    return pretty
        ? const JsonEncoder.withIndent('  ').convert(obj)
        : jsonEncode(obj);
  }

  // после первого объекта бывает хвост старого файла, экспорт на Android раньше не обрезал файл;
  // режем до декодирования UTF-8, потому что граница хвоста бывает посреди буквы
  static KeqdroidBackup parse(List<int> bytes) {
    Object? parsed;
    try {
      parsed = jsonDecode(utf8.decode(bytes));
    } on FormatException catch (error, stackTrace) {
      final end = _leadingObjectEnd(bytes);
      if (end == null) rethrow;
      try {
        parsed = jsonDecode(utf8.decode(bytes.sublist(0, end)));
      } on FormatException {
        Error.throwWithStackTrace(error, stackTrace);
      }
      AppLogger.instance.warn(
        'Backup file has ${bytes.length - end} bytes after the JSON object; '
        'ignored as a leftover of an overwritten file',
      );
    }
    if (parsed is! Map<String, dynamic>) {
      throw const FormatException('Invalid JSON file');
    }
    return fromJson(parsed);
  }

  static const _quote = 0x22, _backslash = 0x5C, _braceOpen = 0x7B;
  static const _openers = {_braceOpen, 0x5B}, _closers = {0x7D, 0x5D};
  static const _whitespace = {0x20, 0x09, 0x0A, 0x0D};

  static int? _leadingObjectEnd(List<int> bytes) {
    var i = 0;
    while (i < bytes.length && _whitespace.contains(bytes[i])) {
      i++;
    }
    if (i == bytes.length || bytes[i] != _braceOpen) return null;
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (; i < bytes.length; i++) {
      final b = bytes[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (b == _backslash) {
          escaped = true;
        } else if (b == _quote) {
          inString = false;
        }
      } else if (b == _quote) {
        inString = true;
      } else if (_openers.contains(b)) {
        depth++;
      } else if (_closers.contains(b)) {
        depth--;
        if (depth == 0) return i + 1;
      }
    }
    return null;
  }

  static KeqdroidBackup fromJson(Map<String, dynamic> json) {
    final format = json['format'];
    if (format != 'keqdis_backup') {
      throw FormatException('Not a keqdroid backup file');
    }
    final version = (json['version'] as num?)?.toInt() ?? 0;
    if (version <= 0) {
      throw FormatException('Unsupported backup version: $version');
    }
    final exportedAt = DateTime.tryParse(json['exportedAt'] as String? ?? '');
    final data = json['data'];
    if (exportedAt == null || data is! Map<String, dynamic>) {
      throw FormatException('Invalid backup payload');
    }
    return KeqdroidBackup(version: version, exportedAt: exportedAt, data: data);
  }
}

class SettingsBackupService {
  static const int currentVersion = 1;

  static const fileExtension = 'keqdroid';

  static Future<Uint8List> encodeRouterFile(
    KeqdroidBackup backup,
    String password,
  ) => BackupCrypto.sealForRouter(
    utf8.encode(routerPayload(backup)),
    password,
  );

  @visibleForTesting
  static String routerPayload(KeqdroidBackup backup) {
    final data = backup.data;
    List<Map<String, dynamic>> selectedFields(
      String section,
      Set<String> keys,
    ) => [
      for (final item
          in (data[section] as List).whereType<Map<String, dynamic>>())
        {
          for (final k in keys)
            if (item.containsKey(k)) k: item[k],
        },
    ];

    final settings = data['appSettings'];
    final servers = data['servers'];
    // профилю из файла роутеру обновляться неоткуда: его серверы уходят отдельными
    final local = {
      for (final s in (data['subscriptions'] as List? ?? const []))
        if (s is Map && '${s['url'] ?? ''}'.trim().isEmpty) s['id'],
    };
    final payload = {
      ...backup.toJson(),
      'data': {
        if (data.containsKey('subscriptions'))
          'subscriptions': selectedFields('subscriptions', const {
            'id',
            'name',
            'url',
            'lastUpdatedAt',
            'usedBytes',
            'totalBytes',
            'expiresAt',
            'autoUpdate',
            'updateIntervalHours',
            'nameIsAuto',
            'autoSelect',
            'fetchIdentity',
          }).where((s) => !local.contains(s['id'])).toList(),
        if (servers is Map)
          'servers': {
            'activeServerId': servers['activeServerId'],
            'items': [
              for (final item
                  in (servers['items'] as List)
                      .whereType<Map<String, dynamic>>())
                {
                  for (final k in [
                    'id',
                    'type',
                    'config',
                    'subscriptionId',
                    'customName',
                  ])
                    if (item.containsKey(k) &&
                        !(k == 'subscriptionId' && local.contains(item[k])))
                      k: k == 'type' && local.contains(item['subscriptionId'])
                          ? ServerItemType.manual.name
                          : item[k],
                },
            ],
          },
        if (data.containsKey('routes'))
          'routes': selectedFields('routes', const {
            'id',
            'enabled',
            'apps',
            'content',
            'sites',
            'preset',
            'target',
            'server',
            'network',
            'ports',
          }),
        if (settings is Map)
          'appSettings': {
            for (final k in [
              'directRules',
              'proxyRules',
              'blockedRules',
              'finalOutbound',
            ])
              if (settings.containsKey(k)) k: settings[k],
          },
      },
    };
    return jsonEncode(payload);
  }

  static Future<Uint8List> encodeFile(KeqdroidBackup backup) =>
      BackupCrypto.seal(
        utf8.encode(backup.toJsonString(pretty: false)),
        keyId: BackupKeys.writeKeyId,
        key: BackupKeys.writeKey,
      );

  // файлы до шифрования (.json, .keqdis) открываются как раньше
  static Future<KeqdroidBackup> decodeFile(List<int> bytes) async {
    if (!BackupCrypto.isSealed(bytes)) return KeqdroidBackup.parse(bytes);
    return KeqdroidBackup.parse(
      await BackupCrypto.open(bytes, keyFor: BackupKeys.forReading),
    );
  }

  // белый список, остальное описывает машину и её сеть; тест требует разложить каждый ключ toJson()
  static const portableSettingKeys = <String>{
    'directRules',
    'proxyRules',
    'blockedRules',
    'finalOutbound',
    'ignoreProviderRules',
    'ignoreProviderDns',
    'bypassStalledDirect',
    'xrayCore',
    'vpnCore',
    'fakeIp',
    'autoConnectLastServer',
    'shareDeviceHwid',
    'filterMetadataServers',
    'notifySubscriptionUpdates',
    'pingType',
    'pingTestTarget',
    'pingTestUrlCustom',
    'pingKeepAlive',
    'pingTimeoutSeconds',
    'pingConcurrency',
    'pingBalancerDepth',
    'autoPing',
    'darkTheme',
    'followSystemBrightness',
    'followSystemTheme',
    'themePresetId',
    'customThemeSeed',
    'customThemeVariant',
    'iconShapeId',
    'fontId',
    'amoledBlack',
    'seasonalDecor',
    'serversTwoColumns',
    'serversColumns',
    'modernConnectPanel',
    'bottomBarStyle',
    'desktopRailExpanded',
    'subscriptionsOrderLocked',
    'serverIconThemeColors',
    'uiScale',
    'hapticFeedback',
    'showTrafficStats',
    'showConnectionTime',
    'showTrafficSplit',
    'waveLatencyColor',
    'showSpeedInNotification',
    'showUptimeInNotification',
    'updatePromptDays',
    'autoSelectSpeed',
    'autoSelectCustom',
    'autoSelectTimeoutSeconds',
    'autoSelectSilenceSeconds',
    'autoSelectProbeSeconds',
    'autoSelectQuietSeconds',
    'appLanguageCode',
  };

  static Future<KeqdroidBackup> buildBackup(
    StorageService storage, {
    required Set<BackupSection> sections,
  }) async {
    final data = <String, dynamic>{};

    if (sections.contains(BackupSection.splitTunneling)) {
      final included = storage.getIncludePackages();
      data['splitTunneling'] = {
        'excludePackages': included.isEmpty
            ? storage.getExcludePackages()
            : <String>[],
        'includePackages': included,
      };
    }

    if (sections.contains(BackupSection.subscriptions)) {
      final subs = await storage.getSubscriptions();
      data['subscriptions'] = subs.map((s) => s.toJson()).toList();
      final images = await CardImageService.exportForThemes(
        subs.map((s) => s.cardThemeId),
      );
      if (images.isNotEmpty) data['cardImages'] = images;
      final clashTemplates = <String, String>{};
      for (final s in subs) {
        final tpl = storage.getClashTemplate(s.id);
        if (tpl != null && tpl.isNotEmpty) {
          clashTemplates[s.id] = tpl;
        }
      }
      if (clashTemplates.isNotEmpty) data['clashTemplates'] = clashTemplates;
    }

    if (sections.contains(BackupSection.servers)) {
      final servers = await storage.getServers();
      data['servers'] = {
        'activeServerId': storage.getActiveServerId(),
        'items': [
          for (final s in servers)
            s
                .copyWith(
                  pingSamples: [
                    for (final p
                        in s.pingSamples.length > PingSample.keep
                            ? s.pingSamples.sublist(
                                s.pingSamples.length - PingSample.keep,
                              )
                            : s.pingSamples)
                      p.withoutNetwork(),
                  ],
                )
                .toJson(),
        ],
      };
    }

    if (sections.contains(BackupSection.appSettings)) {
      final json = (await storage.getSettings()).toJson();
      data['appSettings'] = {
        for (final key in portableSettingKeys)
          if (json.containsKey(key)) key: json[key],
      };
      data['routes'] = [for (final r in await storage.getRoutes()) r.toJson()];
      data['routingProfiles'] = [
        for (final p in await storage.getRoutingProfiles()) p.toJson(),
      ];
    }

    return KeqdroidBackup(
      version: currentVersion,
      exportedAt: DateTime.now(),
      data: data,
    );
  }

  static Set<BackupSection> detectSections(KeqdroidBackup backup) {
    final s = <BackupSection>{};
    if (backup.data['splitTunneling'] is Map) {
      s.add(BackupSection.splitTunneling);
    }
    if (backup.data['subscriptions'] is List) {
      s.add(BackupSection.subscriptions);
    }
    if (backup.data['servers'] is Map) s.add(BackupSection.servers);
    if (backup.data['appSettings'] is Map) s.add(BackupSection.appSettings);
    return s;
  }

  static Map<String, dynamic> _normalizeJsonMap(Map<Object?, Object?> raw) => {
    for (final entry in raw.entries)
      entry.key.toString(): _normalizeJsonValue(entry.value),
  };

  static Object? _normalizeJsonValue(Object? value) {
    if (value is Map) return _normalizeJsonMap(value);
    if (value is List) {
      return [for (final item in value) _normalizeJsonValue(item)];
    }
    return value;
  }

  static List<T> _parseListResilient<T>(
    List<Object?> raw,
    T Function(Map<String, dynamic>) parse,
    String label,
  ) {
    final out = <T>[];
    for (final item in raw) {
      try {
        if (item is! Map) {
          throw FormatException('Backup $label entry is not a JSON object');
        }
        out.add(parse(_normalizeJsonMap(item)));
      } catch (err, st) {
        AppLogger.instance.warn(
          'Skipping unreadable $label entry in backup',
          error: err,
          stackTrace: st,
        );
      }
    }
    return out;
  }

  static Future<void> applyBackup(
    StorageService storage, {
    required KeqdroidBackup backup,
    required Set<BackupSection> sections,
  }) async {
    List<String>? excludePackages;
    List<String>? includePackages;
    if (sections.contains(BackupSection.splitTunneling)) {
      final Object? raw = backup.data['splitTunneling'];
      if (raw is! Map) {
        throw const FormatException('Invalid splitTunneling section');
      }
      final Object? rawExclude = raw['excludePackages'];
      final Object? rawInclude = raw['includePackages'];
      if (rawExclude is List) {
        excludePackages = rawExclude.whereType<String>().toList();
      } else if (rawExclude == null) {
        excludePackages = <String>[];
      } else {
        throw const FormatException('Invalid splitTunneling.excludePackages');
      }
      if (rawInclude is List) {
        includePackages = rawInclude.whereType<String>().toList();
      } else if (rawInclude == null) {
        includePackages = <String>[];
      } else {
        throw const FormatException('Invalid splitTunneling.includePackages');
      }
    }

    List<Subscription>? parsedSubscriptions;
    Map<String, String>? parsedCardImages;
    Map<String, String>? parsedClashTemplates;
    if (sections.contains(BackupSection.subscriptions)) {
      final Object? raw = backup.data['subscriptions'];
      if (raw is! List) {
        throw const FormatException('Invalid subscriptions section');
      }
      parsedSubscriptions = _parseListResilient(
        raw,
        Subscription.fromJson,
        'subscription',
      );
      final Object? images = backup.data['cardImages'];
      if (images != null && images is! Map) {
        throw const FormatException('Invalid cardImages section');
      }
      if (images is Map) {
        parsedCardImages = {
          for (final e in images.entries)
            if (e.key is String && e.value is String)
              e.key as String: e.value as String,
        };
      }
      final Object? rawTemplates = backup.data['clashTemplates'];
      if (rawTemplates != null && rawTemplates is! Map) {
        throw const FormatException('Invalid clashTemplates section');
      }
      if (rawTemplates is Map) {
        const maxTemplateChars = 8 * 1024 * 1024;
        final validIds = {for (final s in parsedSubscriptions) s.id};
        parsedClashTemplates = {
          for (final e in rawTemplates.entries)
            if (e.key is String &&
                e.value is String &&
                validIds.contains(e.key) &&
                (e.value as String).length <= maxTemplateChars)
              e.key as String: e.value as String,
        };
      }
    }

    List<ServerItem>? parsedServers;
    String? nextActiveServerId;
    var clearActiveServerId = false;
    if (sections.contains(BackupSection.servers)) {
      final Object? raw = backup.data['servers'];
      if (raw is! Map) throw const FormatException('Invalid servers section');
      final Object? items = raw['items'];
      if (items is! List) {
        throw const FormatException('Invalid servers.items section');
      }
      final Object? rawActive = raw['activeServerId'];
      String? activeId;
      if (rawActive is String) {
        activeId = rawActive;
      } else if (rawActive != null) {
        throw const FormatException('Invalid servers.activeServerId');
      }
      parsedServers = _parseListResilient(items, ServerItem.fromJson, 'server');
      if (activeId != null && parsedServers.any((s) => s.id == activeId)) {
        nextActiveServerId = activeId;
      } else if (activeId == null) {
        clearActiveServerId = true;
      }
    }

    AppSettings? parsedSettings;
    List<TrafficRoute>? parsedRoutes;
    List<RoutingProfile>? parsedProfiles;
    if (sections.contains(BackupSection.appSettings)) {
      final Object? raw = backup.data['appSettings'];
      if (raw is! Map) {
        throw const FormatException('Invalid appSettings section');
      }
      final normalizedRaw = _normalizeJsonMap(raw);
      // поверх нынешних: порты, LAN, TUN и режим остаются от этой машины
      final merged = (await storage.getSettings()).toJson();
      for (final key in portableSettingKeys) {
        if (normalizedRaw.containsKey(key)) {
          merged[key] = normalizedRaw[key];
        }
      }
      if (normalizedRaw.containsKey('darkTheme') &&
          !normalizedRaw.containsKey('followSystemBrightness')) {
        merged.remove('followSystemBrightness');
      }
      merged.remove('systemBrightnessAtPin');
      // до 26.09.2026 fake-ip лежал под именем mihomoFakeIp
      if (!normalizedRaw.containsKey('fakeIp') &&
          normalizedRaw.containsKey('mihomoFakeIp')) {
        merged['fakeIp'] = normalizedRaw['mihomoFakeIp'];
      }
      try {
        parsedSettings = AppSettings.fromJson(merged);
      } on FormatException {
        rethrow;
      } on Object catch (e) {
        throw FormatException('Invalid appSettings section: $e');
      }
      final Object? rawRoutes = backup.data['routes'];
      if (rawRoutes != null && rawRoutes is! List) {
        throw const FormatException('Invalid routes section');
      }
      // копии до профилей их не несут, и заведённые на этой машине остаются
      final Object? profiles = backup.data['routingProfiles'];
      if (profiles != null && profiles is! List) {
        throw const FormatException('Invalid routingProfiles section');
      }
      if (profiles is List) {
        parsedProfiles = _parseListResilient(
          profiles,
          RoutingProfile.fromJson,
          'routing profile',
        );
      }
      parsedRoutes = await _prepareRoutes(storage, rawRoutes, normalizedRaw);
    }

    if (excludePackages != null && includePackages != null) {
      await storage.setExcludePackages(
        includePackages.isEmpty ? excludePackages : const [],
      );
      await storage.setIncludePackages(includePackages);
    }
    if (parsedSubscriptions != null) {
      // картинки раньше подписок, иначе первый кадр нарисует карточку без файла
      if (parsedCardImages != null) {
        await CardImageService.importAll(parsedCardImages);
      }
      await storage.saveSubscriptions(parsedSubscriptions);
      for (final s in parsedSubscriptions) {
        final tpl = parsedClashTemplates?[s.id];
        if (tpl != null && tpl.isNotEmpty) {
          await storage.setClashTemplate(s.id, tpl);
        } else if (storage.getClashTemplate(s.id) != null) {
          await storage.setClashTemplate(s.id, null);
        }
      }
    }
    if (parsedServers != null) {
      await storage.saveServers(parsedServers);
      if (nextActiveServerId != null) {
        await storage.setActiveServerId(nextActiveServerId);
      } else if (clearActiveServerId) {
        await storage.setActiveServerId(null);
      }
    }
    if (parsedSettings != null) {
      await storage.saveSettings(parsedSettings);
      if (parsedRoutes != null) {
        await storage.saveRoutes(parsedRoutes);
      }
      if (parsedProfiles != null) {
        await storage.saveRoutingProfiles(parsedProfiles);
      }
    }
  }

  // копии до маршрутов несут три списка и заменяют только общие маршруты:
  // маршрутов отдельных приложений и на другие серверы там быть не могло, и стирать их незачем
  static Future<List<TrafficRoute>?> _prepareRoutes(
    StorageService storage,
    Object? rawRoutes,
    Map<String, dynamic> appSettings,
  ) async {
    if (rawRoutes is List) {
      return _parseListResilient(rawRoutes, TrafficRoute.fromJson, 'route');
    }
    const legacyKeys = ['directRules', 'proxyRules', 'blockedRules'];
    if (!legacyKeys.any(appSettings.containsKey)) return null;
    String field(String key) => appSettings[key]?.toString() ?? '';
    final converted = routesFromLegacy(
      AppSettings(
        directRules: field('directRules'),
        proxyRules: field('proxyRules'),
        blockedRules: field('blockedRules'),
      ),
      const [],
    );
    final kept = [
      for (final r in await storage.getRoutes())
        if (!r.allApps || r.target == RouteTarget.server) r,
    ];
    return [...converted, ...kept];
  }
}

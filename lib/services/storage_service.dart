import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_logger.dart';
import '../core/exceptions.dart';
import '../models/app_settings.dart';
import '../models/ping_sample.dart';
import '../models/routing_profile.dart';
import '../models/routing_rule.dart';
import '../models/server_item.dart';
import '../models/subscription.dart';
import '../models/traffic_route.dart';
import '../utils/off_ui_isolate.dart';
import '../utils/traffic_routes.dart';

class StorageService {
  static const _kServers = 'keqdis_servers_v2';
  static const _kSubscriptions = 'keqdis_subscriptions';
  static const _kRules = 'keqdis_rules';
  static const _kRoutes = 'keqdis_routes';
  static const _kRoutesHint = 'keqdis_routes_hint';
  static const _kRoutingProfiles = 'keqdis_routing_profiles';
  static const _kActiveId = 'keqdis_active_server';
  static const _kExcludePkgs = 'keqdis_exclude_packages';
  static const _kIncludePkgs = 'keqdis_include_packages';
  static const _kSettings = 'keqdis_settings';
  static const _kSocksPort = 'keqdis_socks_port';
  static const _kActiveHttpPort = 'keqdis_active_http_port';
  static const _kActiveHttpUser = 'keqdis_active_http_user';
  static const _kActiveHttpPass = 'keqdis_active_http_pass';
  static const _kKeqtrisBest = 'keqdis_keqtris_best';
  static const _kHwid = 'keqdis_hwid';
  static const _kWindowBounds = 'keqdis_window_bounds';
  static const _kSortModes = 'keqdis_server_sort_modes';
  static const _kCollapsedServerGroups = 'keqdis_collapsed_server_groups';
  static const _kCollapsedSubscriptionCards =
      'keqdis_collapsed_subscription_cards';
  static const _kExpiryNotified = 'keqdis_subscription_expiry_notified';
  static const _kExpiryReminded = 'keqdis_subscription_expiry_reminded';
  // отдельным ключом: шаблон с правилами бывает в сотни КБ, а список подписок разбирается при каждом чтении
  static const _kClashTemplatePrefix = 'keqdis_clash_template_';

  final SharedPreferences _prefs;
  StorageService(this._prefs)
    : _persistedActiveId = _prefs.getString(_kActiveId);

  AppSettings? _settingsCache;
  String? _serversCacheRaw;
  List<ServerItem>? _serversCache;
  int _queuedSaveSeq = 0;
  List<ServerItem>? _queuedSaveSnapshot;
  List<ServerItem>? _inFlightWriteSnapshot;
  String? _subscriptionsCacheRaw;
  List<Subscription>? _subscriptionsCache;
  int _activeIdSeq = 0;
  String? _pendingActiveId;
  bool _hasPendingActiveId = false;
  String? _persistedActiveId;
  bool _activeIdPersistedOk = true;

  static String _encodeServersSync(List<ServerItem> servers) =>
      jsonEncode([for (final s in servers) s.toJson()]);

  // всё по одной очереди: reload() откатывал кэш поверх параллельного set*, а два цикла
  // чтение-правка-запись затирали друг друга. _serial не реентерабелен, внутри только сырые _write* и get*
  Future<void> _opChain = Future.value();

  Future<T> _serial<T>(Future<T> Function() op) {
    final run = _opChain.then((_) => op());
    _opChain = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  static List<T> _decodeListResilient<T>(
    String raw,
    T Function(Map<String, dynamic>) parse,
    String label,
  ) {
    final decoded = jsonDecode(raw);
    if (decoded is! List) {
      throw FormatException('$label store is not a JSON array');
    }
    final out = <T>[];
    for (final e in decoded) {
      try {
        out.add(parse(e as Map<String, dynamic>));
      } catch (err, st) {
        AppLogger.instance.warn(
          'Skipping unreadable $label entry while loading storage',
          error: err,
          stackTrace: st,
        );
      }
    }
    return out;
  }

  Future<void> reloadFromDisk() {
    final activeSeq = _activeIdSeq;
    final saveSeq = _queuedSaveSeq;
    return _serial(() async {
      await _prefs.reload();
      _settingsCache = null;
      _serversCacheRaw = null;
      _serversCache = null;
      if (saveSeq == _queuedSaveSeq) {
        _queuedSaveSnapshot = null;
      }
      _subscriptionsCacheRaw = null;
      _subscriptionsCache = null;
      if (activeSeq == _activeIdSeq) {
        _hasPendingActiveId = false;
        _persistedActiveId = _prefs.getString(_kActiveId);
        _activeIdPersistedOk = true;
      }
    });
  }

  Future<void> flush() async {
    while (true) {
      final current = _opChain;
      await current;
      if (identical(current, _opChain)) break;
    }
  }

  static Future<void> flushInstance() async {
    final existing = _instance;
    if (existing != null) await existing.flush();
  }

  // один экземпляр на изолят: вторая очередь поверх тех же prefs вернула бы гонки
  static StorageService? _instance;

  static Future<StorageService> init() async {
    final existing = _instance;
    if (existing != null) return existing;
    final prefs = await SharedPreferences.getInstance();
    return _instance = StorageService(prefs);
  }

  List<ServerItem> _readServersSync() {
    try {
      final raw = _prefs.getString(_kServers);
      if (raw == null) {
        _serversCacheRaw = null;
        _serversCache = null;
        return [];
      }
      if (identical(raw, _serversCacheRaw) && _serversCache != null) {
        return List<ServerItem>.of(_serversCache!);
      }
      final parsed = _decodeListResilient(raw, ServerItem.fromJson, 'server');
      _serversCacheRaw = raw;
      _serversCache = List<ServerItem>.unmodifiable(parsed);
      return parsed;
    } catch (e) {
      throw StorageException('Failed to load servers', cause: e);
    }
  }

  Future<List<ServerItem>> getServers() async {
    final pending = _queuedSaveSnapshot ?? _inFlightWriteSnapshot;
    if (pending != null) return List<ServerItem>.of(pending);
    return _readServersSync();
  }

  Future<void> _writeServers(List<ServerItem> servers) async {
    final snapshot = List<ServerItem>.unmodifiable(servers);
    _inFlightWriteSnapshot = snapshot;
    try {
      final raw = snapshot.length >= 80
          ? await OffUiIsolate.run(
              _encodeServersSync,
              snapshot,
              debugName: 'encodeServers',
            )
          : _encodeServersSync(snapshot);
      final ok = await _prefs.setString(_kServers, raw);
      if (!ok) {
        AppLogger.instance.warn('StorageService: servers write not persisted');
      }
      _serversCacheRaw = _prefs.getString(_kServers) ?? raw;
      _serversCache = snapshot;
    } catch (e) {
      throw StorageException('Failed to save servers', cause: e);
    } finally {
      _inFlightWriteSnapshot = null;
    }
  }

  Future<void> saveServers(List<ServerItem> servers) {
    final seq = ++_queuedSaveSeq;
    final snapshot = List<ServerItem>.unmodifiable(servers);
    _queuedSaveSnapshot = snapshot;
    return _serial(() async {
      try {
        await _writeServers(snapshot);
      } finally {
        if (seq == _queuedSaveSeq) {
          _queuedSaveSnapshot = null;
        }
      }
    });
  }

  Future<void> upsertServer(ServerItem server) => _serial(() async {
    final servers = _readServersSync();
    final idx = servers.indexWhere((s) => s.id == server.id);
    if (idx == -1) {
      servers.add(server);
    } else {
      servers[idx] = server;
    }
    await _writeServers(servers);
  });

  Future<void> upsertServers(Iterable<ServerItem> changed) => _serial(() async {
    final servers = _readServersSync();
    for (final server in changed) {
      final idx = servers.indexWhere((s) => s.id == server.id);
      if (idx == -1) {
        servers.add(server);
      } else {
        servers[idx] = server;
      }
    }
    await _writeServers(servers);
  });

  Future<void> deleteServer(String id) => _serial(() async {
    final servers = _readServersSync();
    servers.removeWhere((s) => s.id == id);
    await _writeServers(servers);
  });

  Future<void> replaceServersBySubscription(
    String subscriptionId,
    List<ServerItem> newServers,
  ) => _serial(() async {
    final all = _readServersSync();
    final kept = all.where((s) => s.subscriptionId != subscriptionId).toList();
    await _writeServers([...kept, ...newServers]);
  });

  Future<List<ServerItem>?> mergeAndReplaceServersBySubscription(
    String subscriptionId,
    List<ServerItem> reconciled, {
    required bool abortIfSubscriptionMissing,
    required List<ServerItem> Function(
      List<ServerItem> liveAll,
      List<ServerItem> reconciled,
    )
    merge,
  }) => _serial(() async {
    if (abortIfSubscriptionMissing) {
      final subs = _readSubscriptionsSync();
      if (!subs.any((s) => s.id == subscriptionId)) return null;
    }
    final all = _readServersSync();
    final merged = merge(all, reconciled);
    final kept = all.where((s) => s.subscriptionId != subscriptionId).toList();
    await _writeServers([...kept, ...merged]);
    return merged;
  });

  Future<void> deleteServersBySubscription(String subscriptionId) =>
      _serial(() async {
        final all = _readServersSync();
        await _writeServers(
          all.where((s) => s.subscriptionId != subscriptionId).toList(),
        );
      });

  Future<List<ServerItem>> applyPingUpdates(
    Map<String, ({int? pingMs, String? lastPingType})> updates,
    DateTime testedAt, {
    String? network,
    bool recordSamples = true,
  }) => _serial(() async {
    final cleanNet = (network != null && network.isNotEmpty) ? network : null;
    final servers = _readServersSync();
    var changed = false;
    final out = servers.map((s) {
      final u = updates[s.id];
      if (u == null) return s;
      if (!recordSamples && u.pingMs == null) return s;
      changed = true;
      var item = s.copyWith(pingMs: u.pingMs, lastTestedAt: testedAt);
      if (u.lastPingType != null) {
        item = item.copyWith(lastPingType: u.lastPingType);
      }
      final type = item.lastPingType;
      if (recordSamples &&
          type != null &&
          PingSample.latencyTypes.contains(type)) {
        item = item.copyWith(
          pingSamples: PingSample.append(
            item.pingSamples,
            PingSample(
              at: testedAt,
              ms: u.pingMs,
              type: type,
              network: cleanNet,
            ),
          ),
        );
      }
      return item;
    }).toList();
    if (changed) await _writeServers(out);
    return out;
  });

  Future<List<ServerItem>> applyIpv6Probe(
    Map<String, bool> results,
    DateTime checkedAt, {
    Map<String, String>? expectedConfigs,
  }) => _serial(() async {
    final servers = _readServersSync();
    var changed = false;
    final out = servers.map((s) {
      final hasIpv6 = results[s.id];
      if (hasIpv6 == null) return s;
      if (expectedConfigs != null && expectedConfigs[s.id] != s.config) {
        return s;
      }
      changed = true;
      return s.copyWith(ipv6Exit: hasIpv6, ipv6CheckedAt: checkedAt);
    }).toList();
    if (changed) await _writeServers(out);
    return out;
  });

  Future<List<ServerItem>> applyNamesFallback(String serverId, DateTime? at) =>
      _serial(() async {
        final servers = _readServersSync();
        var changed = false;
        final out = servers.map((s) {
          if (s.id != serverId || s.namesFallbackAt == at) return s;
          changed = true;
          return s.copyWith(namesFallbackAt: at);
        }).toList();
        if (changed) await _writeServers(out);
        return out;
      });

  Future<List<ServerItem>> applyPinnedExitTag(
    String serverId,
    String? exitTag,
  ) => _serial(() async {
    final normalized = exitTag?.trim().isEmpty == true ? null : exitTag?.trim();
    final servers = _readServersSync();
    var changed = false;
    final out = servers.map((s) {
      if (s.id != serverId || s.pinnedExitTag == normalized) return s;
      changed = true;
      return s.copyWith(pinnedExitTag: normalized);
    }).toList();
    if (changed) await _writeServers(out);
    return out;
  });

  List<Subscription> _readSubscriptionsSync() {
    try {
      final raw = _prefs.getString(_kSubscriptions);
      if (raw == null) {
        _subscriptionsCacheRaw = null;
        _subscriptionsCache = null;
        return [];
      }
      if (identical(raw, _subscriptionsCacheRaw) &&
          _subscriptionsCache != null) {
        return List<Subscription>.of(_subscriptionsCache!);
      }
      final parsed = _decodeListResilient(
        raw,
        Subscription.fromJson,
        'subscription',
      );
      _subscriptionsCacheRaw = raw;
      _subscriptionsCache = List<Subscription>.unmodifiable(parsed);
      return parsed;
    } catch (e) {
      throw StorageException('Failed to load subscriptions', cause: e);
    }
  }

  Future<List<Subscription>> getSubscriptions() async =>
      _readSubscriptionsSync();

  Future<void> _writeSubscriptions(List<Subscription> subs) async {
    try {
      final snapshot = List<Subscription>.unmodifiable(subs);
      final raw = jsonEncode([for (final s in snapshot) s.toJson()]);
      final ok = await _prefs.setString(_kSubscriptions, raw);
      if (!ok) {
        AppLogger.instance.warn(
          'StorageService: subscriptions write not persisted',
        );
      }
      _subscriptionsCacheRaw = _prefs.getString(_kSubscriptions) ?? raw;
      _subscriptionsCache = snapshot;
      final keepIds = {for (final s in snapshot) s.id};
      final keepGroupKeys = {...keepIds, '__manual__', '__chains__'};
      final orphanKeys = [
        for (final key in _prefs.getKeys())
          if (key.startsWith(_kClashTemplatePrefix) &&
              !keepIds.contains(key.substring(_kClashTemplatePrefix.length)))
            key,
      ];
      for (final key in orphanKeys) {
        await _prefs.remove(key);
      }
      await _retainMapKeys(_kCollapsedServerGroups, keepGroupKeys);
      await _retainMapKeys(_kCollapsedSubscriptionCards, keepIds);
      await _retainMapKeys(_kSortModes, keepGroupKeys);
    } catch (e) {
      throw StorageException('Failed to save subscriptions', cause: e);
    }
  }

  Future<void> saveSubscriptions(List<Subscription> subs) =>
      _serial(() => _writeSubscriptions(subs));

  Future<void> upsertSubscription(Subscription sub) => _serial(() async {
    final subs = _readSubscriptionsSync();
    final idx = subs.indexWhere((s) => s.id == sub.id);
    if (idx == -1) {
      subs.add(sub);
    } else {
      subs[idx] = sub;
    }
    await _writeSubscriptions(subs);
  });

  Future<Subscription?> updateExistingSubscription(
    String id,
    Subscription? Function(Subscription current) transform, {
    String? clashTemplate,
    bool syncClashTemplate = false,
  }) => _serial(() async {
    final subs = _readSubscriptionsSync();
    final idx = subs.indexWhere((s) => s.id == id);
    if (idx == -1) {
      await _prefs.remove('$_kClashTemplatePrefix$id');
      return null;
    }
    final updated = transform(subs[idx]);
    if (updated == null) return null;
    subs[idx] = updated;
    await _writeSubscriptions(subs);
    if (syncClashTemplate) {
      final key = '$_kClashTemplatePrefix$id';
      if (clashTemplate == null) {
        await _prefs.remove(key);
      } else {
        await _prefs.setString(key, clashTemplate);
      }
    }
    return updated;
  });

  String? getClashTemplate(String subscriptionId) =>
      _prefs.getString('$_kClashTemplatePrefix$subscriptionId');

  Future<void> setClashTemplate(String subscriptionId, String? template) =>
      _serial(() async {
        final key = '$_kClashTemplatePrefix$subscriptionId';
        if (template == null) {
          await _prefs.remove(key);
        } else {
          await _prefs.setString(key, template);
        }
      });

  Future<void> replaceClashTemplates(
    Map<String, String> templates, {
    required Iterable<String> subscriptionIds,
  }) => _serial(() async {
    for (final id in subscriptionIds) {
      final key = '$_kClashTemplatePrefix$id';
      final tpl = templates[id];
      if (tpl == null || tpl.isEmpty) {
        await _prefs.remove(key);
      } else {
        await _prefs.setString(key, tpl);
      }
    }
  });

  Future<void> deleteSubscription(String id) => _serial(() async {
    final subs = _readSubscriptionsSync();
    subs.removeWhere((s) => s.id == id);
    await _writeSubscriptions(subs);
    await _prefs.remove('$_kClashTemplatePrefix$id');
    await _pruneMapKey(_kCollapsedServerGroups, id);
    await _pruneMapKey(_kCollapsedSubscriptionCards, id);
    await _pruneMapKey(_kSortModes, id);
    final all = _readServersSync();
    await _writeServers(all.where((s) => s.subscriptionId != id).toList());
  });

  // читает только перенос в маршруты (getRoutes)
  Future<List<RoutingRule>> getRules() async {
    try {
      final raw = _prefs.getString(_kRules);
      if (raw == null) return const [];
      return _decodeListResilient(raw, RoutingRule.fromJson, 'routing rule');
    } catch (e) {
      throw StorageException('Failed to load routing rules', cause: e);
    }
  }

  Future<void> saveRules(List<RoutingRule> rules) async {
    try {
      final raw = jsonEncode(rules.map((r) => r.toJson()).toList());
      await _serial(() => _prefs.setString(_kRules, raw));
    } catch (e) {
      throw StorageException('Failed to save routing rules', cause: e);
    }
  }

  // перенос из трёх списков и своих правил ровно один раз: иначе удалённый маршрут возвращался бы из старого поля
  Future<List<TrafficRoute>> getRoutes() async {
    final raw = _prefs.getString(_kRoutes);
    if (raw != null) return _decodeRoutes(raw);
    return _serial(() async {
      // пока ждали очереди, перенос мог сделать другой вызов
      final again = _prefs.getString(_kRoutes);
      if (again != null) return _decodeRoutes(again);
      final settings = await getSettings();
      final rules = await getRules();
      final routes = routesFromLegacy(settings, rules);
      await _prefs.setString(_kRoutes, _encodeRoutes(routes));
      if (legacyRoutingCustomized(settings, rules)) {
        await _prefs.setBool(_kRoutesHint, true);
      }
      return routes;
    });
  }

  Future<void> saveRoutes(List<TrafficRoute> routes) => _serial(() async {
    final ok = await _prefs.setString(_kRoutes, _encodeRoutes(routes));
    if (!ok) {
      AppLogger.instance.warn('StorageService: routes write not persisted');
    }
  });

  Future<List<RoutingProfile>> getRoutingProfiles() async {
    final raw = _prefs.getString(_kRoutingProfiles);
    if (raw == null) return const [];
    try {
      return _decodeListResilient(
        raw,
        RoutingProfile.fromJson,
        'routing profile',
      );
    } catch (e) {
      throw StorageException('Failed to load routing profiles', cause: e);
    }
  }

  Future<void> saveRoutingProfiles(List<RoutingProfile> profiles) =>
      _serial(() async {
        final ok = await _prefs.setString(
          _kRoutingProfiles,
          jsonEncode([for (final p in profiles) p.toJson()]),
        );
        if (!ok) {
          AppLogger.instance.warn(
            'StorageService: routing profiles write not persisted',
          );
        }
      });

  bool get routesHintPending => _prefs.getBool(_kRoutesHint) ?? false;

  Future<void> dismissRoutesHint() =>
      _serial(() => _prefs.remove(_kRoutesHint));

  List<TrafficRoute> _decodeRoutes(String raw) {
    try {
      return _decodeListResilient(raw, TrafficRoute.fromJson, 'route');
    } catch (e) {
      throw StorageException('Failed to load routes', cause: e);
    }
  }

  static String _encodeRoutes(List<TrafficRoute> routes) =>
      jsonEncode([for (final r in routes) r.toJson()]);

  String? getActiveServerId() =>
      _hasPendingActiveId ? _pendingActiveId : _prefs.getString(_kActiveId);

  bool isActiveServerPersisted(String? id) =>
      !_hasPendingActiveId &&
      _activeIdPersistedOk &&
      _persistedActiveId == id &&
      _prefs.getString(_kActiveId) == id;

  Future<void> setActiveServerId(String? id) {
    final seq = ++_activeIdSeq;
    _pendingActiveId = id;
    _hasPendingActiveId = true;
    _activeIdPersistedOk = false;
    return _serial(() async {
      if (seq != _activeIdSeq) return;
      try {
        final ok = id == null
            ? await _prefs.remove(_kActiveId)
            : await _prefs.setString(_kActiveId, id);
        if (ok) {
          _persistedActiveId = id;
        }
        if (seq == _activeIdSeq) {
          _activeIdPersistedOk = ok;
        }
      } finally {
        if (seq == _activeIdSeq) {
          _hasPendingActiveId = false;
        }
      }
    });
  }

  List<String> getExcludePackages() =>
      _prefs.getStringList(_kExcludePkgs) ?? [];

  Future<void> setExcludePackages(List<String> packages) =>
      _serial(() => _prefs.setStringList(_kExcludePkgs, packages));

  List<String> getIncludePackages() =>
      _prefs.getStringList(_kIncludePkgs) ?? [];

  Future<void> setIncludePackages(List<String> packages) =>
      _serial(() => _prefs.setStringList(_kIncludePkgs, packages));

  AppSettings? get cachedSettings => _settingsCache;

  AppSettings getSettingsSync() {
    final cached = _settingsCache;
    if (cached != null) return cached;
    try {
      final raw = _prefs.getString(_kSettings);
      final settings = raw == null
          ? const AppSettings()
          : AppSettings.fromJsonString(raw);
      _settingsCache = settings;
      return settings;
    } catch (e) {
      AppLogger.instance.warn(
        'StorageService: settings JSON unreadable, falling back to defaults',
        error: e,
      );
      return const AppSettings();
    }
  }

  Future<AppSettings> getSettings() async => getSettingsSync();

  Future<void> saveSettings(AppSettings settings) => _serial(() async {
    final ok = await _prefs.setString(_kSettings, settings.toJsonString());
    if (!ok) {
      AppLogger.instance.warn('StorageService: settings write not persisted');
    }
    _settingsCache = settings;
  });

  int? getSocksPort() =>
      _prefs.containsKey(_kSocksPort) ? _prefs.getInt(_kSocksPort) : null;

  Future<void> setSocksPort(int port) =>
      _serial(() => _prefs.setInt(_kSocksPort, port));

  int getKeqtrisBest() => _prefs.getInt(_kKeqtrisBest) ?? 0;

  Future<void> setKeqtrisBest(int score) =>
      _serial(() => _prefs.setInt(_kKeqtrisBest, score));

  int? getActiveLocalHttpPort() => _prefs.getInt(_kActiveHttpPort);

  ({String username, String password}) getActiveLocalHttpCredentials() => (
    username: _prefs.getString(_kActiveHttpUser) ?? '',
    password: _prefs.getString(_kActiveHttpPass) ?? '',
  );

  Future<void> setActiveLocalHttpPort(
    int? port, {
    String username = '',
    String password = '',
  }) => _serial(() async {
    final clearCreds = port == null || username.isEmpty || password.isEmpty;
    // все три ключа ставим в один синхронный такт, чтобы WindowsPrefsStore сбросил файл один раз
    await Future.wait([
      port == null
          ? _prefs.remove(_kActiveHttpPort)
          : _prefs.setInt(_kActiveHttpPort, port),
      clearCreds
          ? _prefs.remove(_kActiveHttpUser)
          : _prefs.setString(_kActiveHttpUser, username),
      clearCreds
          ? _prefs.remove(_kActiveHttpPass)
          : _prefs.setString(_kActiveHttpPass, password),
    ]);
  });

  String? getHwid() => _prefs.getString(_kHwid);

  Future<void> setHwid(String hwid) =>
      _serial(() => _prefs.setString(_kHwid, hwid));

  String? getWindowBoundsJson() => _prefs.getString(_kWindowBounds);

  Future<void> setWindowBoundsJson(String json) =>
      _serial(() => _prefs.setString(_kWindowBounds, json));

  Map<String, String> getServerSortModes() {
    final raw = _prefs.getString(_kSortModes);
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
    } catch (_) {
      return {};
    }
  }

  Future<void> setServerSortModes(Map<String, String> modes) =>
      _serial(() => _prefs.setString(_kSortModes, jsonEncode(modes)));

  Map<String, bool> getCollapsedServerGroups() =>
      _boolMap(_kCollapsedServerGroups);

  Future<void> setCollapsedServerGroups(Map<String, bool> collapsed) =>
      _setBoolMap(_kCollapsedServerGroups, collapsed);

  Map<String, bool> getCollapsedSubscriptionCards() =>
      _boolMap(_kCollapsedSubscriptionCards);

  Future<void> setCollapsedSubscriptionCards(Map<String, bool> collapsed) =>
      _setBoolMap(_kCollapsedSubscriptionCards, collapsed);

  Map<String, String> getExpiryNotified() => _stringMap(_kExpiryNotified);

  Future<void> setExpiryNotified(Map<String, String> byId) =>
      _serial(() => _prefs.setString(_kExpiryNotified, jsonEncode(byId)));

  Map<String, String> getExpiryReminded() => _stringMap(_kExpiryReminded);

  Future<void> setExpiryReminded(Map<String, String> byId) =>
      _serial(() => _prefs.setString(_kExpiryReminded, jsonEncode(byId)));

  Map<String, String> _stringMap(String key) {
    final raw = _prefs.getString(key);
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
    } catch (_) {
      return {};
    }
  }

  Map<String, bool> _boolMap(String key) {
    final raw = _prefs.getString(key);
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return {
        for (final entry in decoded.entries)
          if (entry.value == true) entry.key.toString(): true,
      };
    } catch (_) {
      return {};
    }
  }

  Future<void> _setBoolMap(String key, Map<String, bool> values) =>
      _serial(() async {
        final active = <String, bool>{
          for (final entry in values.entries)
            if (entry.value) entry.key: true,
        };
        if (active.isEmpty) {
          await _prefs.remove(key);
        } else {
          await _prefs.setString(key, jsonEncode(active));
        }
      });

  Future<void> _pruneMapKey(String prefKey, String mapKey) async {
    final raw = _prefs.getString(prefKey);
    if (raw == null) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map || !decoded.containsKey(mapKey)) return;
      final copy = Map<String, dynamic>.of(decoded.cast<String, dynamic>())
        ..remove(mapKey);
      if (copy.isEmpty) {
        await _prefs.remove(prefKey);
      } else {
        await _prefs.setString(prefKey, jsonEncode(copy));
      }
    } catch (_) {}
  }

  Future<void> _retainMapKeys(String prefKey, Set<String> allowedKeys) async {
    final raw = _prefs.getString(prefKey);
    if (raw == null) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final filtered = <String, dynamic>{
        for (final entry in decoded.entries)
          if (allowedKeys.contains(entry.key.toString()))
            entry.key.toString(): entry.value,
      };
      if (filtered.length == decoded.length) return;
      if (filtered.isEmpty) {
        await _prefs.remove(prefKey);
      } else {
        await _prefs.setString(prefKey, jsonEncode(filtered));
      }
    } catch (_) {}
  }
}

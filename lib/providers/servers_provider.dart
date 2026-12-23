part of 'providers.dart';

class ServersState {
  final List<ServerItem> servers;
  final String? activeServerId;
  final bool isLoading;
  final String? error;

  final Map<String, ServerItem> byId;

  // новое на любую перемену, кроме пометки Авто: на ней список не перестраивается целиком,
  // на Pixel 6a перестройка стоила 17-36 мс на нажатие при бюджете кадра 16,7
  final int shape;

  // состав и данные списка без activeServerId: клик по серверу не сбрасывает группы и сортировку
  final int listShape;
  final int topology;

  static int _shapes = 0;

  static int _computeTopology(List<ServerItem> servers) => Object.hashAll(
    servers.map(
      (e) => Object.hash(e.id, e.subscriptionId, e.protocol == 'chain'),
    ),
  );

  ServersState({
    this.servers = const [],
    this.activeServerId,
    this.isLoading = false,
    this.error,
    Map<String, ServerItem>? byId,
    int? shape,
    int? listShape,
    int? topology,
  }) : byId = byId ?? {for (final s in servers) s.id: s},
       shape = shape ?? ++_shapes,
       listShape = listShape ?? (shape == null ? _shapes : ++_shapes),
       topology = topology ?? _computeTopology(servers);

  ServerItem? get activeServer => byId[activeServerId];

  static const _sentinel = Object();

  ServersState copyWith({
    List<ServerItem>? servers,
    Object? activeServerId = _sentinel,
    bool? isLoading,
    String? error,
    bool keepShape = false,
  }) {
    final nextLoading = isLoading ?? this.isLoading;
    final keepList =
        keepShape ||
        (servers == null &&
            nextLoading == this.isLoading &&
            error == this.error);
    return ServersState(
      servers: servers ?? this.servers,
      activeServerId: activeServerId == _sentinel
          ? this.activeServerId
          : activeServerId as String?,
      isLoading: nextLoading,
      error: error,
      byId: servers == null ? byId : null,
      shape: keepShape ? shape : null,
      listShape: keepList ? listShape : null,
      topology: servers == null ? topology : null,
    );
  }
}

class ServersNotifier extends Notifier<ServersState> {
  Future<void>? _initialLoad;
  DateTime? _lastAutoPing;
  Timer? _autoSkipSave;
  final _autoSkipBefore = <String, bool>{};
  final _autoSkipFlushing = <String, bool>{};
  int _setActiveSeq = 0;
  String? _persistedActiveId;

  @override
  ServersState build() {
    ref.onDispose(() => _autoSkipSave?.cancel());
    _initialLoad = _load();
    return ServersState(isLoading: true);
  }

  Future<void> autoPingAll() => _enqueueAutoPing(null);

  Future<void> autoPingSubscription(String subscriptionId) =>
      _enqueueAutoPing(subscriptionId);

  Future<void> _autoPingTail = Future<void>.value();
  final _pendingAutoPings = <String?>{};

  Future<void> _enqueueAutoPing(String? subscriptionId) {
    if (!_pendingAutoPings.add(subscriptionId)) return Future<void>.value();
    return _autoPingTail = _autoPingTail.then((_) async {
      try {
        if (!ref.mounted) return;
        final settings = await ref.read(storageProvider).getSettings();
        if (!ref.mounted || !settings.autoPing) return;
        if (subscriptionId == null) {
          await _autoPingOnStartup();
        } else if (!ref.read(pingingScopesProvider).contains(subscriptionId)) {
          await pingSubscription(subscriptionId);
        }
      } catch (e) {
        AppLogger.instance.debug('Auto ping failed', error: e);
      } finally {
        _pendingAutoPings.remove(subscriptionId);
      }
    });
  }

  // на возврат в приложение не чаще раза в 15 минут, иначе каждое переключение окон гоняло бы пинг
  Future<void> _autoPingOnStartup() async {
    final last = _lastAutoPing;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 15)) {
      return;
    }
    await _initialLoad;
    if (!ref.mounted ||
        state.servers.isEmpty ||
        ref.read(pingingServerIdsProvider).isNotEmpty) {
      return;
    }
    _lastAutoPing = DateTime.now();
    await pingAll();
  }

  List<ServerItem> _preserveUnflushedAutoSkip(List<ServerItem> incoming) {
    if (_autoSkipBefore.isEmpty && _autoSkipFlushing.isEmpty) return incoming;
    return [
      for (final s in incoming)
        if (_autoSkipBefore.containsKey(s.id) && state.byId[s.id] != null)
          s.autoSkip == state.byId[s.id]!.autoSkip
              ? s
              : s.copyWith(autoSkip: state.byId[s.id]!.autoSkip)
        else if (_autoSkipFlushing.containsKey(s.id))
          s.autoSkip == _autoSkipFlushing[s.id]!
              ? s
              : s.copyWith(autoSkip: _autoSkipFlushing[s.id]!)
        else
          s,
    ];
  }

  Future<void> _load() async {
    final storage = ref.read(storageProvider);
    final servers = await _syncChains(storage, await storage.getServers());
    if (!ref.mounted) return;
    _setActiveSeq++;
    final activeId = storage.getActiveServerId();
    _persistedActiveId = storage.isActiveServerPersisted(activeId)
        ? activeId
        : null;
    state = ServersState(
      servers: _preserveUnflushedAutoSkip(servers),
      activeServerId: activeId,
    );
  }

  Future<List<ServerItem>> _syncChains(
    StorageService storage,
    List<ServerItem> servers,
  ) async {
    if (!servers.any((s) => ProxyChainConfig.looksLikeChain(s.config))) {
      return servers;
    }
    final chains = servers
        .where(
          (s) =>
              ProxyChainConfig.looksLikeChain(s.config) &&
              s.protocol == 'chain',
        )
        .toList();
    if (chains.isEmpty) return servers;

    final live = <String, ({String config, String name})>{
      for (final s in servers)
        if (s.protocol != 'chain')
          s.id: (config: s.config, name: s.displayName),
    };

    var result = servers;
    for (final chain in chains) {
      final refreshed = chain.chainConfig!.refreshed(live);
      if (identical(refreshed, chain.chainConfig)) continue;
      final updated = chain.copyWith(config: refreshed.encode());
      try {
        await storage.upsertServer(updated);
      } catch (e, st) {
        AppLogger.instance.warn(
          'Failed to refresh proxy chain nodes',
          error: e,
          stackTrace: st,
        );
        continue;
      }
      result = [for (final s in result) s.id == updated.id ? updated : s];
    }
    return result;
  }

  Future<ServerItem> saveChain({
    String? id,
    required String name,
    required List<ServerItem> hops,
  }) async {
    if (hops.length < 2) {
      throw Exception('A proxy chain needs at least two nodes');
    }
    if (hops.length > ProxyChainConfig.maxHops) {
      throw Exception(
        'A proxy chain holds at most ${ProxyChainConfig.maxHops} nodes',
      );
    }
    for (final hop in hops) {
      if (chainHopBackends(hop.config).isEmpty) {
        throw Exception(
          '${hop.displayName}: ${hop.protocol.toUpperCase()} cannot be a chain node',
        );
      }
    }

    final chain = ProxyChainConfig(
      name: name.trim(),
      hops: [
        for (final hop in hops)
          ProxyChainHop(
            serverId: hop.id,
            name: hop.displayName,
            config: hop.config,
          ),
      ],
    );
    if (chainBackends(chain).isEmpty) {
      throw Exception('No single core can link all nodes of this chain');
    }
    final config = chain.encode();

    if (id == null) {
      final server = ServerItem.fromRaw(config);
      await ref.read(storageProvider).upsertServer(server);
      state = state.copyWith(servers: [...state.servers, server]);
      return server;
    }

    await _updateServer(id, (s) => s.copyWith(config: config));
    return state.servers.firstWhere((s) => s.id == id);
  }

  Future<void> reload() => _load();

  Future<void> reloadPreservingActive() => _load();

  Future<void> setActive(ServerItem server) async {
    final storage = ref.read(storageProvider);
    if (state.activeServerId == server.id &&
        _persistedActiveId == server.id &&
        storage.isActiveServerPersisted(server.id)) {
      return;
    }
    final seq = ++_setActiveSeq;
    if (state.activeServerId != server.id) {
      state = state.copyWith(activeServerId: server.id);
    }
    await storage.setActiveServerId(server.id);
    if (seq == _setActiveSeq && storage.isActiveServerPersisted(server.id)) {
      _persistedActiveId = server.id;
    }
  }

  Future<void> addManual(String rawConfig) async {
    final config = normalizeImportedConfig(rawConfig);
    final validationError = validateServerConfig(config);
    if (validationError != null) throw Exception(validationError);

    final configs = MieruLink.expand(config);
    final fresh = configs.where((c) {
      final key = sameServerKeyOf(c);
      return !state.servers.any((s) => s.sameServerKey == key);
    }).toList();
    if (fresh.isEmpty) throw Exception('This server is already added');

    final added = <ServerItem>[];
    for (final c in fresh) {
      final server = ServerItem.fromRaw(c);
      await ref.read(storageProvider).upsertServer(server);
      added.add(server);
    }
    state = state.copyWith(servers: [...state.servers, ...added]);
  }

  Future<void> rename(String id, String? name) async {
    final trimmed = name?.trim();
    await _updateServer(
      id,
      (s) => s.copyWith(
        customName: (trimmed == null || trimmed.isEmpty) ? null : trimmed,
      ),
    );
  }

  Future<void> togglePin(String id) async {
    await _updateServer(
      id,
      (s) => s.copyWith(pinnedAt: s.isPinned ? null : DateTime.now()),
    );
  }

  // пометка видна сразу, а на диск уходит одной записью, когда нажатия стихнут: запись
  // переписывает все серверы (у неё 156, 190 КБ JSON, на Pixel 6a 40–80 мс), и каждое
  // нажатие туда-обратно дёргало анимацию
  void toggleAutoSkip(String id) {
    final idx = state.servers.indexWhere((s) => s.id == id);
    if (idx == -1) return;
    final server = state.servers[idx];
    _autoSkipBefore.putIfAbsent(id, () => server.autoSkip);
    state = state.copyWith(
      servers: [...state.servers]
        ..[idx] = server.copyWith(autoSkip: !server.autoSkip),
      keepShape: true,
    );
    _autoSkipSave?.cancel();
    _autoSkipSave = Timer(
      const Duration(milliseconds: 600),
      () => unawaited(flushAutoSkip()),
    );
  }

  Future<void> flushAutoSkip() async {
    _autoSkipSave?.cancel();
    _autoSkipSave = null;
    if (_autoSkipBefore.isEmpty) return;
    final before = {..._autoSkipBefore};
    _autoSkipBefore.clear();
    final changed = [for (final id in before.keys) ?state.byId[id]];
    for (final item in changed) {
      _autoSkipFlushing[item.id] = item.autoSkip;
    }
    try {
      await ref.read(storageProvider).upsertServers(changed);
    } catch (_) {
      var list = state.servers;
      for (final saved in changed) {
        final i = list.indexWhere((s) => s.id == saved.id);
        if (i != -1 && identical(list[i], saved)) {
          list = [...list]..[i] = saved.copyWith(autoSkip: before[saved.id]);
        }
      }
      state = state.copyWith(servers: list);
      rethrow;
    } finally {
      for (final item in changed) {
        if (_autoSkipFlushing[item.id] == item.autoSkip) {
          _autoSkipFlushing.remove(item.id);
        }
      }
    }
  }

  Future<void> updateConfig(String id, String rawConfig) async {
    final config = normalizeImportedConfig(rawConfig);
    final validationError = validateServerConfig(config);
    if (validationError != null) throw Exception(validationError);
    if (state.servers.any((s) => s.id != id && s.config == config)) {
      throw Exception('This server is already added');
    }
    await _updateServer(
      id,
      (s) => s.copyWith(
        config: config,
        configOverridden:
            s.type == ServerItemType.subscription &&
            (s.configOverridden || config != s.config),
      ),
    );
  }

  Future<void> revertConfigOverride(ServerItem server) async {
    if (!server.configOverridden || server.subscriptionId == null) return;
    await _updateServer(server.id, (s) => s.copyWith(configOverridden: false));
    final subs = ref.read(subscriptionsProvider).value ?? [];
    final sub = subs.cast<Subscription?>().firstWhere(
      (s) => s?.id == server.subscriptionId,
      orElse: () => null,
    );
    if (sub != null) {
      await ref.read(subscriptionsProvider.notifier).refreshTracked(sub);
    }
  }

  Future<void> _updateServer(
    String id,
    ServerItem Function(ServerItem) change,
  ) async {
    final idx = state.servers.indexWhere((s) => s.id == id);
    if (idx == -1) return;
    final updated = change(state.servers[idx]);
    await ref.read(storageProvider).upsertServer(updated);
    final list = [...state.servers]..[idx] = updated;
    state = state.copyWith(servers: list);
  }

  static String normalizeImportedConfig(String rawConfig) {
    final trimmed = rawConfig.trim();
    if (!AwgUri.looksLikeUri(trimmed)) return trimmed;
    try {
      return AwgUri.toConf(trimmed);
    } on ArgumentError {
      return trimmed;
    }
  }

  static bool _isValidPortRangeList(String spec) {
    final trimmed = spec.trim();
    if (trimmed.isEmpty) return true;
    for (final raw in trimmed.split(',')) {
      final part = raw.trim();
      if (part.isEmpty) return false;
      final dash = part.indexOf('-');
      if (dash < 0) {
        final p = int.tryParse(part);
        if (p == null || p < 1 || p > 65535) return false;
      } else {
        final segments = part.split('-');
        if (segments.length != 2) return false;
        final a = int.tryParse(segments[0].trim());
        final b = int.tryParse(segments[1].trim());
        if (a == null || b == null || a < 1 || b > 65535 || a > b) {
          return false;
        }
      }
    }
    return true;
  }

  static ({int atCount, String rawPort}) _inspectAuthority(String uriText) {
    final schemeEnd = uriText.indexOf('://');
    if (schemeEnd < 0) return (atCount: 0, rawPort: '');
    final rest = uriText.substring(schemeEnd + 3);
    final cut = rest.indexOf(RegExp(r'[/?#]'));
    final authority = cut >= 0 ? rest.substring(0, cut) : rest;
    var atCount = 0;
    for (var i = 0; i < authority.length; i++) {
      if (authority.codeUnitAt(i) == 0x40) atCount++;
    }
    final atIdx = authority.lastIndexOf('@');
    final hostPort = atIdx >= 0 ? authority.substring(atIdx + 1) : authority;
    String rawPort = '';
    if (hostPort.startsWith('[')) {
      final closeIdx = hostPort.indexOf(']');
      if (closeIdx >= 0 && closeIdx + 1 < hostPort.length) {
        final tail = hostPort.substring(closeIdx + 1);
        if (tail.startsWith(':')) rawPort = tail.substring(1);
      }
    } else {
      final colonIdx = hostPort.lastIndexOf(':');
      if (colonIdx >= 0) rawPort = hostPort.substring(colonIdx + 1);
    }
    return (atCount: atCount, rawPort: rawPort);
  }

  static String? validateServerConfig(String rawConfig) {
    if (rawConfig.isEmpty) return 'Configuration is empty';

    if (ProxyChainConfig.looksLikeChain(rawConfig)) {
      return ProxyChainConfig.describeProblem(rawConfig);
    }

    if (AwgProfile.isAwgConfig(rawConfig)) {
      final AwgProfile profile;
      try {
        profile = AwgProfile.parse(rawConfig);
      } catch (e) {
        return 'Invalid AmneziaWG config: $e';
      }
      if (profile.endpointPort <= 0 || profile.endpointPort > 65535) {
        return 'Invalid AmneziaWG config: port out of range (1..65535)';
      }
      return null;
    }

    if (AwgUri.looksLikeUri(rawConfig)) {
      final AwgProfile profile;
      try {
        profile = AwgProfile.parse(AwgUri.toConf(rawConfig));
      } catch (e) {
        return 'Invalid AmneziaWG link: $e';
      }
      if (profile.endpointPort <= 0 || profile.endpointPort > 65535) {
        return 'Invalid AmneziaWG link: port out of range (1..65535)';
      }
      return null;
    }

    if (CustomClashConfig.looksLikeClash(rawConfig)) {
      final problem = CustomClashConfig.describeProblem(rawConfig);
      if (problem != null) return problem;
      final clash = CustomClashConfig.tryParse(rawConfig);
      if (clash != null && !clash.usesProviders) {
        final hasOutOfRange = clash.proxies.any((p) {
          final ep = CustomClashConfig.serverOf(p);
          return ep.address.isNotEmpty && (ep.port < 0 || ep.port > 65535);
        });
        final hasValidEndpoint = clash.proxies.any((p) {
          final ep = CustomClashConfig.serverOf(p);
          if (ep.address.isEmpty) return false;
          final range = (p['ports'] ?? p['port-range'] ?? '').toString().trim();
          if (range.isNotEmpty && ep.port == 0) {
            return _isValidPortRangeList(range);
          }
          return ep.port >= 1 && ep.port <= 65535;
        });
        if (hasOutOfRange || !hasValidEndpoint) {
          return 'Invalid Clash config: port out of range (1..65535)';
        }
      }
      return null;
    }
    if (SingboxOutbounds.looksLike(rawConfig)) {
      return SingboxOutbounds.describeProblem(rawConfig) ??
          'A sing-box config lists several servers: add it through import, '
              'not as the config of one server';
    }
    if (CustomXrayConfig.looksLikeJson(rawConfig)) {
      final problem = CustomXrayConfig.describeProblem(rawConfig);
      if (problem != null) return problem;
      final xray = CustomXrayConfig.tryParse(rawConfig);
      if (xray != null &&
          xray.address.isNotEmpty &&
          (xray.port <= 0 || xray.port > 65535)) {
        return 'Invalid Xray config: port out of range (1..65535)';
      }
      return null;
    }

    final lower = rawConfig.toLowerCase();
    if (!(lower.startsWith('vless://') ||
        lower.startsWith('vmess://') ||
        lower.startsWith('trojan://') ||
        lower.startsWith('ss://') ||
        lower.startsWith('ssr://') ||
        lower.startsWith('hysteria://') ||
        lower.startsWith('hysteria2://') ||
        lower.startsWith('hy2://') ||
        lower.startsWith('tuic://') ||
        lower.startsWith('anytls://') ||
        lower.startsWith('mierus://') ||
        SocksLink.isSocks(rawConfig))) {
      return 'Unsupported format. Use vless://, vmess://, trojan://, ss://, ssr://, hysteria://, hysteria2://, hy2://, tuic://, anytls://, mierus://, socks://, wg://, an Xray JSON config, a sing-box config, a Clash YAML config or an AmneziaWG .conf';
    }

    if (HysteriaLinkParams.isV1(rawConfig)) {
      return 'Hysteria v1 is not supported. Ask the provider for a hysteria2:// link';
    }

    if (lower.startsWith('ssr://')) {
      final ssr = SsrLink.tryParse(rawConfig);
      return ssr == null || ssr.port <= 0 || ssr.port > 65535
          ? 'Invalid SSR link: expected ssr:// with base64 of '
                'host:port:protocol:method:obfs:password'
          : null;
    }
    if (lower.startsWith('mierus://')) {
      return MieruLink.tryParse(rawConfig) == null
          ? 'Invalid Mieru link: it needs a host and port/protocol pairs'
          : null;
    }
    if (SocksLink.isSocks(rawConfig)) {
      return SocksLink.tryParse(rawConfig) == null
          ? 'Invalid SOCKS link: it needs a host and a port'
          : null;
    }

    if (lower.startsWith('vmess://')) {
      final json = ProxyLink.tryDecodeVmessJson(rawConfig);
      if (json != null) {
        final host = (json['add'] ?? '').toString().trim();
        final port = int.tryParse((json['port'] ?? '').toString()) ?? 0;
        if (host.isEmpty || port <= 0 || port > 65535) {
          return 'Invalid vmess config: host or port missing';
        }
        return null;
      }
      final aead = ProxyLink.tryParseVmessAead(rawConfig);
      if (aead != null) {
        if (aead.port <= 0 || aead.port > 65535) {
          return 'Invalid vmess config: host or port missing';
        }
        return null;
      }
      return 'Invalid vmess config';
    }

    final isHy = ProxyLink.isHysteriaScheme(rawConfig);
    final normalized = isHy
        ? HysteriaLinkParams.splitPorts(rawConfig).$1
        : ProxyLink.tryNormalizeShadowsocks(rawConfig.trim());
    final authInfo = _inspectAuthority(normalized);
    if (authInfo.atCount > 1) return 'Invalid server config';
    if (authInfo.rawPort.isNotEmpty && int.tryParse(authInfo.rawPort) == null) {
      return 'Invalid server config: host or port missing';
    }
    final parsed = ProxyLink.parseStandardUri(rawConfig);
    if (parsed == null) return 'Invalid server config';
    if (parsed.host.isEmpty || parsed.port <= 0 || parsed.port > 65535) {
      return 'Invalid server config: host or port missing';
    }
    if (isHy) {
      final hyParams = HysteriaLinkParams.fromConfig(rawConfig);
      if (!_isValidPortRangeList(hyParams.mport)) {
        return 'Invalid hysteria config: port out of range (1..65535)';
      }
      final uri = parsed.uri;
      Map<String, String> qp;
      try {
        qp = uri.queryParameters;
      } catch (_) {
        qp = const {};
      }
      final auth = (qp['auth'] ?? qp['password'] ?? '').trim();
      String fromUser = '';
      if (uri.userInfo.trim().isNotEmpty) {
        try {
          fromUser = Uri.decodeComponent(uri.userInfo).trim();
        } catch (_) {
          fromUser = uri.userInfo.trim();
        }
      }
      if (auth.isEmpty && fromUser.isEmpty) {
        return 'Invalid hysteria config: add auth (query auth= / password= or userInfo before @)';
      }
    }
    return null;
  }

  Future<void> delete(String id) async {
    final storage = ref.read(storageProvider);
    await storage.deleteServer(id);
    final wasActive =
        state.activeServerId == id ||
        _persistedActiveId == id ||
        storage.getActiveServerId() == id;
    if (wasActive) {
      _setActiveSeq++;
      _persistedActiveId = null;
      if (storage.getActiveServerId() == id) {
        try {
          await storage.setActiveServerId(null);
        } catch (_) {}
      }
    }
    if (!ref.mounted) return;
    state = state.copyWith(
      servers: state.servers.where((s) => s.id != id).toList(),
      activeServerId: state.activeServerId == id ? null : state.activeServerId,
    );
  }

  Future<void> updatePingResults(
    Map<String, ({int? pingMs, String? lastPingType})> updates, {
    String? network,
    bool recordSamples = true,
  }) async {
    if (updates.isEmpty || !ref.mounted) return;
    final netTag =
        network ?? (recordSamples ? await NetworkTagService.current() : null);
    if (!ref.mounted) return;
    // сливаем внутри очереди storage: запись старого снимка целиком затирала подписку, обновлённую параллельно
    final merged = await ref
        .read(storageProvider)
        .applyPingUpdates(
          updates,
          DateTime.now(),
          network: netTag,
          recordSamples: recordSamples,
        );
    if (!ref.mounted) return;
    state = state.copyWith(servers: _preserveUnflushedAutoSkip(merged));
  }

  static bool _isVpnActiveOrTransitioning(VpnState? vpnState) {
    final status = vpnState?.status;
    return status == VpnStatus.connected ||
        status == VpnStatus.connecting ||
        status == VpnStatus.disconnecting;
  }

  static bool _isTunMode(VpnState? vpnState, AppSettings settings) =>
      (vpnState?.activeMode ?? TunnelSessionBuilder.resolveMode(settings)) ==
      ConnectionMode.tun;

  static bool _isTunActiveOrTransitioning(
    VpnState? vpnState,
    AppSettings settings,
  ) => _isVpnActiveOrTransitioning(vpnState) && _isTunMode(vpnState, settings);

  static bool _isRawSocketPingType(PingType type) =>
      type == PingType.tcp || type == PingType.icmp;

  Future<List<PingResult>> _pingServersWithBatchedUpdates(
    List<ServerItem> servers,
  ) async {
    final results = <PingResult>[];
    final pending = <String, ({int? pingMs, String? lastPingType})>{};
    final pendingRawIds = <String>{};

    final buffered = <PingResult>[];
    String? netTag;
    var taintedByTun = false;

    final pingingIds = servers.map((s) => s.id).toSet();
    void stopPinging(Iterable<String> ids) {
      if (ids.isEmpty || !ref.mounted) return;
      ref
          .read(pingingServerIdsProvider.notifier)
          .update((set) => {...set}..removeAll(ids));
    }

    void flushBufferedToState() {
      if (buffered.isEmpty || !ref.mounted) return;
      final done = [for (final r in buffered) r.serverId];
      final toApply = [
        for (final r in buffered)
          if (!taintedByTun || !_isRawSocketPingType(r.pingType)) r,
      ];
      buffered.clear();
      if (toApply.isNotEmpty) {
        final newList = [...state.servers];
        final indexById = <String, int>{
          for (var i = 0; i < newList.length; i++) newList[i].id: i,
        };
        final now = DateTime.now();
        for (final r in toApply) {
          final idx = indexById[r.serverId];
          if (idx == null) continue;
          newList[idx] = newList[idx].copyWith(
            pingMs: r.success ? r.latencyMs : null,
            lastTestedAt: now,
            lastPingType: PingService.pingTypeToStored(r.pingType),
          );
        }
        state = state.copyWith(servers: newList);
      }
      pingingIds.removeAll(done);
      stopPinging(done);
    }

    if (!ref.mounted) return results;
    final storage = ref.read(storageProvider);
    final settings = await storage.getSettings();
    if (!ref.mounted) return results;
    netTag = await NetworkTagService.current();
    if (!ref.mounted) return results;
    final vpnState = await _vpnStateForPing();
    if (!ref.mounted) return results;
    final vpnConnected = vpnState?.status == VpnStatus.connected;
    final vpnActiveOrTransitioning = _isVpnActiveOrTransitioning(vpnState);
    final tunMode = _isTunMode(vpnState, settings);
    final pingType = PingService.pingTypeForConnectionState(
      PingService.pingTypeFromSettings(settings),
      vpnConnected: vpnActiveOrTransitioning,
      tunMode: tunMode,
    );
    final testUrl = PingTestConfig.resolveTestUrl(settings);

    final activeProxyPort = vpnConnected
        ? _activeLocalHttpProxyPort(ref, storage)
        : null;
    Future<String?> resolveServerIp(ServerItem server) => _resolveFirstAddress(
      PingService.unbracketHost(server.address),
      settings: settings,
      localHttpProxyPort: activeProxyPort,
      allowDirectFallback: activeProxyPort == null && !vpnActiveOrTransitioning,
    );

    final anySpeed = servers.any(
      (s) => PingService.effectivePingType(s, pingType) == PingType.speed,
    );
    final anyRawSocket = servers.any(
      (s) => _isRawSocketPingType(PingService.effectivePingType(s, pingType)),
    );

    ProviderSubscription<AsyncValue<VpnState>>? tunWatchSub;
    if (anyRawSocket) {
      tunWatchSub = ref.listen<AsyncValue<VpnState>>(vpnStateProvider, (
        _,
        next,
      ) {
        if (_isTunActiveOrTransitioning(next.value, settings)) {
          taintedByTun = true;
          for (final id in pendingRawIds) {
            pending.remove(id);
          }
          pendingRawIds.clear();
        }
      }, fireImmediately: true);
    }

    final flushTimer = Timer.periodic(
      const Duration(milliseconds: 200),
      (_) => flushBufferedToState(),
    );

    ref
        .read(pingingServerIdsProvider.notifier)
        .update((set) => {...set, ...pingingIds});

    try {
      final measured = await PingService.pingBatch(
        servers,
        pingType,
        settings: settings,
        proxyPort: settings.localPort,
        timeoutSeconds: anySpeed ? 20 : settings.pingTimeoutSeconds,
        batchSize: PingService.effectivePingConcurrency(settings),
        vpnConnected: vpnConnected,
        localHttpProxyPort: activeProxyPort,
        disallowSystemDns: vpnActiveOrTransitioning || activeProxyPort != null,
        testUrl: testUrl,
        resolveServerIp: resolveServerIp,
        templateServers: templateServerIds(
          servers,
          settings,
          storage.getClashTemplate,
        ),
        onResult: (result) {
          if (anyRawSocket &&
              !taintedByTun &&
              ref.mounted &&
              _isTunActiveOrTransitioning(
                ref.read(vpnStateProvider).value,
                settings,
              )) {
            taintedByTun = true;
            for (final id in pendingRawIds) {
              pending.remove(id);
            }
            pendingRawIds.clear();
          }
          if (taintedByTun && _isRawSocketPingType(result.pingType)) {
            pingingIds.remove(result.serverId);
            stopPinging([result.serverId]);
            return;
          }
          results.add(result);
          pending[result.serverId] = (
            pingMs: result.success ? result.latencyMs : null,
            lastPingType: PingService.pingTypeToStored(result.pingType),
          );
          if (_isRawSocketPingType(result.pingType)) {
            pendingRawIds.add(result.serverId);
          }
          buffered.add(result);
        },
      );
      final summary = PingService.failureSummary(pingType, measured);
      if (summary != null) AppLogger.instance.info(summary);
    } finally {
      tunWatchSub?.close();
      flushTimer.cancel();
      flushBufferedToState();
      stopPinging(pingingIds);
    }

    if (taintedByTun) {
      for (final id in pendingRawIds) {
        pending.remove(id);
      }
      pendingRawIds.clear();
    }

    if (pending.isNotEmpty && ref.mounted) {
      final afterTag = await NetworkTagService.current(forceRefresh: true);
      if (!ref.mounted) return results;
      final handedOver =
          netTag != null && afterTag != null && netTag != afterTag;
      // сливаем со списком из storage: снимок провайдера затёр бы подписку, обновлённую за время пинга
      final merged = await storage.applyPingUpdates(
        pending,
        DateTime.now(),
        network: afterTag ?? netTag,
        recordSamples: !handedOver,
      );
      if (ref.mounted) {
        state = state.copyWith(servers: _preserveUnflushedAutoSkip(merged));
      }
    }
    if (ref.mounted) {
      unawaited(
        refreshIpv6Exits(
          results,
          localHttpProxyPort: _activeLocalHttpProxyPort(ref, storage),
        ),
      );
    }
    return results;
  }

  Future<void> setNamesFallback(String serverId, DateTime? at) async {
    final merged = await ref
        .read(storageProvider)
        .applyNamesFallback(serverId, at);
    if (!ref.mounted) return;
    state = state.copyWith(servers: _preserveUnflushedAutoSkip(merged));
  }

  Future<void> setPinnedExitTag(String serverId, String? exitTag) async {
    final merged = await ref
        .read(storageProvider)
        .applyPinnedExitTag(serverId, exitTag);
    if (!ref.mounted) return;
    state = state.copyWith(servers: _preserveUnflushedAutoSkip(merged));
    final vpn = ref.read(vpnStateProvider).value;
    final active = state.activeServer;
    if (active?.id == serverId &&
        (vpn?.status == VpnStatus.connected ||
            vpn?.status == VpnStatus.connecting)) {
      unawaited(
        ref
            .read(vpnStateProvider.notifier)
            .reconnectToActiveServer(configChanged: true)
            .catchError((Object e, StackTrace st) {
              AppLogger.instance.warn(
                'Reconnect after pinning a route failed',
                error: e,
                stackTrace: st,
              );
            }),
      );
    }
  }

  bool _ipv6Probing = false;

  Future<void> refreshIpv6Exits(
    List<PingResult> results, {
    Map<String, String>? resolvedIps,
    int? localHttpProxyPort,
  }) async {
    if (_ipv6Probing || !ref.mounted) return;
    _ipv6Probing = true;
    try {
      final storage = ref.read(storageProvider);
      final settings = await storage.getSettings();
      if (!ref.mounted) return;
      final due = PingService.dueForIpv6Probe(
        state.servers,
        results,
        settings,
        DateTime.now(),
      );
      if (due.isEmpty) return;
      final activeProxyPort =
          localHttpProxyPort ?? _activeLocalHttpProxyPort(ref, storage);
      final probed = await PingService.probeIpv6Exits(
        due,
        settings,
        resolvedIps: resolvedIps,
        localHttpProxyPort: activeProxyPort,
        templateServers: templateServerIds(
          due,
          settings,
          storage.getClashTemplate,
        ),
      );
      if (probed.isEmpty || !ref.mounted) return;
      final merged = await storage.applyIpv6Probe(
        probed,
        DateTime.now(),
        expectedConfigs: {for (final s in due) s.id: s.config},
      );
      if (!ref.mounted) return;
      state = state.copyWith(servers: _preserveUnflushedAutoSkip(merged));
      final carrying = probed.values.where((v) => v).length;
      AppLogger.instance.info(
        'IPv6 check: $carrying of ${probed.length} server(s) carry IPv6',
      );
    } catch (e, st) {
      AppLogger.instance.debug('IPv6 check failed', error: e, stackTrace: st);
    } finally {
      _ipv6Probing = false;
    }
  }

  // снимок в loading даёт null, и сырой TCP-замер ушёл бы в туннель мерить локальный конец
  Future<VpnState?> _vpnStateForPing() async {
    final snapshot = ref.read(vpnStateProvider);
    if (snapshot.hasValue) return snapshot.value;
    try {
      return await ref
          .read(vpnStateProvider.future)
          .timeout(const Duration(milliseconds: 700));
    } catch (e) {
      AppLogger.instance.debug('Ping: VPN state read timed out', error: e);
      return null;
    }
  }

  Future<void> pingAll() async {
    await _pingServersWithBatchedUpdates(state.servers);
  }

  Future<void> pingSubscription(String? subscriptionId) {
    final servers = subscriptionId == null
        ? state.servers
              .where((s) => s.subscriptionId == null && s.protocol != 'chain')
              .toList()
        : state.servers
              .where((s) => s.subscriptionId == subscriptionId)
              .toList();
    return _pingScoped(subscriptionId ?? manualGroupKey, servers);
  }

  static const String chainsGroupKey = kChainsServerGroupKey;

  static const String manualGroupKey = kManualServerGroupKey;

  Future<void> pingChains() => _pingScoped(
    chainsGroupKey,
    state.servers.where((s) => s.protocol == 'chain').toList(),
  );

  Future<void> _pingScoped(String scopeKey, List<ServerItem> servers) async {
    ref
        .read(pingingScopesProvider.notifier)
        .update((set) => {...set, scopeKey});
    try {
      final results = await _pingServersWithBatchedUpdates(servers);
      if (results.isNotEmpty && results.every((r) => !r.success)) {
        final firstErr = results.first.error.isEmpty
            ? 'All pings failed'
            : results.first.error;
        throw Exception(firstErr);
      }
    } finally {
      if (ref.mounted) {
        ref
            .read(pingingScopesProvider.notifier)
            .update((set) => {...set}..remove(scopeKey));
      }
    }
  }

  Future<void> handleWidgetAction(String action) async {
    final separator = action.indexOf(':');
    if (separator <= 0 || separator == action.length - 1) return;
    final target = action.substring(separator + 1);
    await _initialLoad;
    if (!ref.mounted) return;
    switch (action.substring(0, separator)) {
      case 'widget_ping':
        final settings = await ref.read(settingsNotifierProvider.future);
        if (!ref.mounted ||
            settings.pingType == 'speed' ||
            state.activeServer?.id != target ||
            ref.read(pingingServerIdsProvider).contains(target)) {
          return;
        }
        await pingSingle(target);
      case 'widget_refresh':
        final subs = await ref.read(subscriptionsProvider.future);
        if (!ref.mounted ||
            state.activeServer?.subscriptionId != target ||
            ref.read(subscriptionRefreshingIdsProvider).contains(target)) {
          return;
        }
        final sub = subs.where((s) => s.id == target).firstOrNull;
        if (sub != null) {
          await ref.read(subscriptionsProvider.notifier).refreshTracked(sub);
        }
    }
  }

  Future<void> pingSingle(String serverId) async {
    if (!ref.mounted) return;
    ref
        .read(pingingServerIdsProvider.notifier)
        .update((set) => {...set, serverId});
    final server = state.servers.cast<ServerItem?>().firstWhere(
      (s) => s?.id == serverId,
      orElse: () => null,
    );
    if (server == null) {
      ref
          .read(pingingServerIdsProvider.notifier)
          .update((set) => {...set}..remove(serverId));
      return;
    }
    ProviderSubscription<AsyncValue<VpnState>>? tunWatchSub;
    try {
      final storage = ref.read(storageProvider);
      final settings = await storage.getSettings();
      if (!ref.mounted) return;
      final vpnState = await _vpnStateForPing();
      if (!ref.mounted) return;
      final vpnConnected = vpnState?.status == VpnStatus.connected;
      final vpnActiveOrTransitioning = _isVpnActiveOrTransitioning(vpnState);
      final tunMode = _isTunMode(vpnState, settings);
      final pingType = PingService.pingTypeForConnectionState(
        PingService.pingTypeFromSettings(settings),
        vpnConnected: vpnActiveOrTransitioning,
        tunMode: tunMode,
      );
      final effectiveType = PingService.effectivePingType(server, pingType);
      final activeProxyPort = vpnConnected
          ? _activeLocalHttpProxyPort(ref, storage)
          : null;
      final cleanAddress = PingService.unbracketHost(server.address);
      String? serverIp;
      if (cleanAddress.isNotEmpty &&
          !cleanAddress.startsWith('-') &&
          cleanAddress != '0.0.0.0' &&
          cleanAddress != '::') {
        serverIp = await _resolveFirstAddress(
          cleanAddress,
          settings: settings,
          localHttpProxyPort: activeProxyPort,
          allowDirectFallback:
              activeProxyPort == null && !vpnActiveOrTransitioning,
        );
        if (!ref.mounted) return;
      }
      var taintedByTun = false;
      if (_isRawSocketPingType(effectiveType)) {
        tunWatchSub = ref.listen<AsyncValue<VpnState>>(vpnStateProvider, (
          _,
          next,
        ) {
          if (_isTunActiveOrTransitioning(next.value, settings)) {
            taintedByTun = true;
          }
        }, fireImmediately: true);
      }
      final netBefore = await NetworkTagService.current();
      if (!ref.mounted) return;
      final result = await PingService.ping(
        server,
        pingType,
        settings: settings,
        proxyPort: settings.localPort,
        timeoutSeconds: effectiveType == PingType.speed
            ? 20
            : settings.pingTimeoutSeconds,
        testUrl: PingTestConfig.resolveTestUrl(settings),
        vpnConnected: vpnConnected,
        localHttpProxyPort: activeProxyPort,
        disallowSystemDns: vpnActiveOrTransitioning || activeProxyPort != null,
        resolvedServerIp: serverIp,
        templateServers: templateServerIds(
          [server],
          settings,
          storage.getClashTemplate,
        ),
      );
      if (!ref.mounted) return;
      if (_isRawSocketPingType(result.pingType) &&
          (taintedByTun ||
              _isTunActiveOrTransitioning(
                ref.read(vpnStateProvider).value,
                settings,
              ))) {
        return;
      }
      final netAfter = await NetworkTagService.current(forceRefresh: true);
      if (!ref.mounted) return;
      final handedOver =
          netBefore != null && netAfter != null && netBefore != netAfter;
      await updatePingResults(
        {
          serverId: (
            pingMs: result.success ? result.latencyMs : null,
            lastPingType: PingService.pingTypeToStored(result.pingType),
          ),
        },
        network: netAfter ?? netBefore,
        recordSamples: !handedOver,
      );
      if (ref.mounted) {
        unawaited(
          refreshIpv6Exits(
            [result],
            resolvedIps: serverIp != null ? {server.id: serverIp} : null,
            localHttpProxyPort: _activeLocalHttpProxyPort(ref, storage),
          ),
        );
      }
      if (!result.success) {
        throw Exception(result.error.isEmpty ? 'Ping failed' : result.error);
      }
    } finally {
      tunWatchSub?.close();
      if (ref.mounted) {
        ref
            .read(pingingServerIdsProvider.notifier)
            .update((set) => {...set}..remove(serverId));
      }
    }
  }
}

final serversProvider = NotifierProvider<ServersNotifier, ServersState>(
  ServersNotifier.new,
);

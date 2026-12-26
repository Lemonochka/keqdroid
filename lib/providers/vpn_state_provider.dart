part of 'providers.dart';

enum ConnectInFlightAction { ignore, apply, applyAndFinish }

// до старта сессии сервис ещё не поднят и честно отвечает disconnected, это не исход попытки
ConnectInFlightAction connectInFlightAction(
  VpnStatus status, {
  required bool awaitingSessionStart,
}) {
  if (awaitingSessionStart && status == VpnStatus.disconnected) {
    return ConnectInFlightAction.ignore;
  }
  return switch (status) {
    VpnStatus.connected ||
    VpnStatus.disconnected => ConnectInFlightAction.applyAndFinish,
    VpnStatus.error => ConnectInFlightAction.apply,
    _ => ConnectInFlightAction.ignore,
  };
}

class VpnStateNotifier extends AsyncNotifier<VpnState> {
  StreamSubscription<VpnState>? _sub;
  bool _connectInFlight = false;
  bool _awaitingSessionStart = false;
  bool _serverSwitchInProgress = false;
  bool _cancelRequested = false;
  // сервер выбрали посреди подключения или смены: раньше просьбу теряли, и на экране был новый, а туннель на старом
  bool _followSelection = false;
  bool _followConfigReconnect = false;
  // тело connect до возврата. _connectInFlight снимает уже событие ядра, и новая попытка шла поверх отменённой
  Future<void>? _attempt;
  // нажатия подключить, отменить, отключить: ждущий очереди connect уступает более позднему
  int _intent = 0;
  int _pinsRunId = 0;
  // стоп от отмены или отключения: доделываясь поверх нового старта, он выключал прокси и терял новое ядро
  Future<void>? _stopping;
  Future<void>? _switching;
  // сессия, которую поднял этот connect: смена сервера на mihomo берёт из неё порты, логин и пароль и API
  _LiveSession? _live;
  Completer<void>? _disconnectWaiter;
  Timer? _androidPollTimer;
  AppLifecycleListener? _androidLifecycle;
  bool _autoSelectInForeground = true;

  late final _autoSelect = _AutoSelectMonitor(
    ref: () => ref,
    vpnState: () => state.value,
    reconnect: reconnectToActiveServer,
    now: () => (debugAutoSelectClock ?? DateTime.now)(),
    platform: () => debugHostPlatform ?? HostPlatform.detect(),
    dialFailures: () => debugDialFailures != null
        ? debugDialFailures!()
        : ((debugHostPlatform ?? HostPlatform.detect()).isAndroid
              ? VpnNativeBridge.dialFailures()
              : Future.value(CoreDialFailures.count)),
  );

  @visibleForTesting
  static DateTime Function()? debugAutoSelectClock;

  @visibleForTesting
  static HostPlatform? debugHostPlatform;

  @visibleForTesting
  static Future<int?> Function()? debugDialFailures;

  @visibleForTesting
  Future<void> debugAutoSelectListen() => _autoSelect.listenOnce();

  @visibleForTesting
  Future<void> debugAutoSelectProbe() => _autoSelect.probe();

  @visibleForTesting
  Future<void> debugAutoSelectRecheck() => _autoSelect.recheckTick();

  @visibleForTesting
  void debugAutoSelectForeground(bool foreground) {
    _autoSelectInForeground = foreground;
    _syncAutoSelect();
  }

  @visibleForTesting
  void debugAppForeground(bool foreground) {
    _autoSelectInForeground = foreground;
    _syncAutoSelect();
    _syncNamesFallback();
  }

  @visibleForTesting
  bool get debugNamesFallbackRunning => _namesFallback.isRunning;

  late final _namesFallback = _NamesFallbackMonitor(
    ref: () => ref,
    live: () => _live,
    vpnState: () => state.value,
    reconnect: reconnectToActiveServer,
    now: () => (debugNamesFallbackClock ?? DateTime.now)(),
    probe: (port) => (debugNamesProbe ?? NamesFallback.probe)(port),
  );

  @visibleForTesting
  static DateTime Function()? debugNamesFallbackClock;

  @visibleForTesting
  static Future<NamesVerdict> Function(int httpPort)? debugNamesProbe;

  @visibleForTesting
  Future<void> debugNamesFallbackCheck() => _namesFallback.check();

  void _applyNativeState(VpnState s) {
    // отменённая попытка ещё доделывается, и её ошибка или подключение мигали на экране поверх отмены
    if (_cancelRequested &&
        _attempt != null &&
        (s.status == VpnStatus.error || s.status == VpnStatus.connected)) {
      return;
    }
    if (s.status == VpnStatus.connected) {
      unawaited(syncSocksCredentialsFromService());
    }
    _syncMihomoApiSession(s);
    _persistActiveLocalHttpPort(s.status);
    if (_serverSwitchInProgress && s.status == VpnStatus.error) return;
    if (_connectInFlight) {
      switch (connectInFlightAction(
        s.status,
        awaitingSessionStart: _awaitingSessionStart,
      )) {
        case ConnectInFlightAction.ignore:
          break;
        case ConnectInFlightAction.apply:
          state = AsyncData(s);
        case ConnectInFlightAction.applyAndFinish:
          state = AsyncData(s);
          _connectInFlight = false;
      }
      return;
    }
    final current = state.value;
    if (!_connectInFlight &&
        !_serverSwitchInProgress &&
        (s.status == VpnStatus.disconnected || s.status == VpnStatus.error)) {
      _live = null;
      _namesFallback.stop();
    }
    _syncActiveServerFromNative(current, s);
    if (current != null &&
        current.status == s.status &&
        current.telemetryEquals(s)) {
      return;
    }
    state = AsyncData(s);
  }

  void _syncActiveServerFromNative(VpnState? previous, VpnState next) {
    if (_connectInFlight ||
        _serverSwitchInProgress ||
        _attempt != null ||
        _switching != null ||
        _stopping != null) {
      return;
    }
    if (next.status != VpnStatus.connected &&
        next.status != VpnStatus.connecting) {
      return;
    }
    final nativeId = next.activeServerId;
    if (nativeId == null || nativeId.isEmpty) return;
    final becameActive =
        previous == null ||
        (previous.status != VpnStatus.connected &&
            previous.status != VpnStatus.connecting);
    if (!becameActive && previous.activeServerId == nativeId) return;
    final serversState = ref.read(serversProvider);
    if (serversState.activeServerId == nativeId) return;
    final match = serversState.servers
        .where((item) => item.id == nativeId)
        .firstOrNull;
    if (match != null) {
      unawaited(ref.read(serversProvider.notifier).setActive(match));
    }
  }

  // для фоновых изолятов: мимо туннеля им нельзя, а пробовать порт мало, на нём может слушать чужой клиент
  void _persistActiveLocalHttpPort(VpnStatus status) {
    final storage = ref.read(storageProvider);
    if (status != VpnStatus.connected) {
      // сброс без await, иначе зависшая запись подключения воскресит порт после отключения
      if (storage.getActiveLocalHttpPort() != null) {
        unawaited(storage.setActiveLocalHttpPort(null));
      }
      return;
    }
    unawaited(_writeActiveLocalHttpPort(storage));
  }

  Future<void> _writeActiveLocalHttpPort(StorageService storage) async {
    // на Android через getSettings: кэш может быть холодным, и на диск уехал бы порт по умолчанию
    final port =
        ActiveLocalPorts().httpPort ?? (await storage.getSettings()).httpPort;
    if (!ref.mounted) return;
    if (state.value?.status != VpnStatus.connected) return;
    // пароль сверяем тоже: после реконнекта порт прежний, а пароль новый
    final creds = Socks5Credentials();
    final stored = storage.getActiveLocalHttpCredentials();
    if (storage.getActiveLocalHttpPort() == port &&
        stored.username == creds.username &&
        stored.password == creds.password) {
      return;
    }
    await storage.setActiveLocalHttpPort(
      port,
      username: creds.username,
      password: creds.password,
    );
  }

  Future<void>? _credsSync;

  @visibleForTesting
  static bool? debugSyncsCredentials;

  // на ПК логин и пароль держит само приложение, сверять не с кем
  static bool get _syncsCredentials =>
      debugSyncsCredentials ?? Platform.isAndroid;

  // Логин и пароль приложения и ядра расходились: свежий изолят пуст, а старт поверх живой сессии ядро
  // не перезапускает. Тогда всё приложение до перезапуска получало 407 от своего же прокси (Pixel 6a, 12.11.2026)
  Future<void> syncSocksCredentialsFromService() {
    if (!_syncsCredentials || _connectInFlight) return Future<void>.value();
    return _credsSync ??= _takeSocksCredentialsFromService().whenComplete(
      () => _credsSync = null,
    );
  }

  Future<void> _takeSocksCredentialsFromService() async {
    final creds = await ref
        .read(vpnEngineProvider)
        .fetchActiveSocksCredentials();
    // connect() сверит сам, когда поднимет ядро
    if (creds == null || !ref.mounted || _connectInFlight) return;
    final current = Socks5Credentials();
    if (current.username == creds.username &&
        current.password == creds.password) {
      return;
    }
    final restored = !current.isInitialized;
    current.init(creds.username, creds.password);
    if (restored) {
      AppLogger.instance.info(
        'SOCKS5 credentials restored from the running VPN service',
      );
    } else {
      AppLogger.instance.warn(
        'Local proxy credentials of the app differed from the running VPN '
        'session; the session ones are used now',
      );
    }
    _persistActiveLocalHttpPort(state.value?.status ?? VpnStatus.disconnected);
  }

  bool _mihomoApiRestoreInFlight = false;

  void _syncMihomoApiSession(VpnState s) {
    final api = MihomoApiSession();
    if (s.status == VpnStatus.disconnected || s.status == VpnStatus.error) {
      api.clear();
      return;
    }
    if (!Platform.isAndroid) return;
    if (s.status != VpnStatus.connected) return;
    if (api.isActive || _mihomoApiRestoreInFlight) return;
    _mihomoApiRestoreInFlight = true;
    unawaited(() async {
      try {
        final restored = await VpnNativeBridge.getMihomoApi();
        if (restored != null) {
          api.restore(port: restored.port, secret: restored.secret);
          AppLogger.instance.info(
            'mihomo API restored from the running VPN service',
          );
        }
      } finally {
        _mihomoApiRestoreInFlight = false;
      }
    }());
  }

  void _startAndroidPolling() {
    if (!Platform.isAndroid) return;
    _androidPollTimer?.cancel();
    _androidPollTimer = Timer.periodic(
      const Duration(milliseconds: 1500),
      (_) => unawaited(syncFromNative()),
    );
  }

  void _stopAndroidPolling() {
    _androidPollTimer?.cancel();
    _androidPollTimer = null;
  }

  void _onAutoSelectSubscriptions(AsyncValue<List<Subscription>> next) {
    final subs = next.value;
    if (subs != null && !subs.any((s) => s.autoSelect)) {
      unawaited(_autoSelect.clearUnusedHome());
    }
    _syncAutoSelect();
  }

  void _syncAutoSelect([VpnState? current]) {
    final connected = (current ?? state.value)?.status == VpnStatus.connected;
    final enabled =
        ref.read(subscriptionsProvider).value?.any((s) => s.autoSelect) ??
        false;
    if (connected && enabled) {
      _autoSelect.start(foreground: _autoSelectInForeground);
    } else {
      _autoSelect.stop();
    }
  }

  void _syncNamesFallback([VpnState? current]) {
    final status = (current ?? state.value)?.status;
    final live = _live;
    final shouldRun =
        status == VpnStatus.connected &&
        _autoSelectInForeground &&
        live != null &&
        live.namesCheck &&
        !live.resolvesTargets;
    _namesFallback.sync(shouldRun: shouldRun);
  }

  void _onAndroidBackground() {
    _autoSelectInForeground = false;
    _syncAutoSelect();
    _syncNamesFallback();
    _stopAndroidPolling();
  }

  void _onAndroidResumed() {
    if (!Platform.isAndroid) return;
    _autoSelectInForeground = true;
    ref.read(vpnEngineProvider).refreshStateStream();
    unawaited(syncFromNative());
    _startAndroidPolling();
    _syncAutoSelect();
    _syncNamesFallback();
    unawaited(_autoSelect.probe());
  }

  @override
  Future<VpnState> build() async {
    final engine = ref.read(vpnEngineProvider);
    unawaited(_sub?.cancel());
    _sub = engine.stateStream.listen((s) {
      if (s.status == VpnStatus.disconnected) {
        final waiter = _disconnectWaiter;
        if (waiter != null && !waiter.isCompleted) waiter.complete();
      }
      _applyNativeState(s);
    });
    listenSelf((previous, next) {
      if (previous?.value?.status != VpnStatus.connected &&
          next.value?.status == VpnStatus.connected) {
        unawaited(_applyTemplatePins());
      }
      _syncAutoSelect(next.value);
      _syncNamesFallback(next.value);
    });
    // подписки могут переподключить VPN: ref.listen здесь дал бы цикл зависимостей
    final autoSelectSubscriptions = ref.container.listen(
      subscriptionsProvider,
      (_, next) => _onAutoSelectSubscriptions(next),
      fireImmediately: true,
    );
    final autoSelectPace = ref.container.listen<AutoSelectPace?>(
      settingsNotifierProvider.select((a) {
        final s = a.value;
        return s == null ? null : AutoSelectPace.fromSettings(s);
      }),
      (_, next) => _autoSelect.setPace(next ?? AutoSelectPace.normal),
      fireImmediately: true,
    );
    ProviderSubscription<bool>? desktopTraySub;
    ProviderSubscription<bool>? desktopLifecycleSub;
    if (!Platform.isAndroid) {
      void syncDesktopForeground() {
        final next =
            ref.read(desktopWindowVisibleProvider) &&
            ref.read(appLifecycleVisibleProvider);
        if (_autoSelectInForeground == next) return;
        _autoSelectInForeground = next;
        _syncAutoSelect();
        _syncNamesFallback();
        if (next) unawaited(_autoSelect.probe());
      }

      desktopTraySub = ref.container.listen<bool>(
        desktopWindowVisibleProvider,
        (_, _) => syncDesktopForeground(),
      );
      desktopLifecycleSub = ref.container.listen<bool>(
        appLifecycleVisibleProvider,
        (_, _) => syncDesktopForeground(),
      );
      syncDesktopForeground();
    }
    if (_syncsCredentials) {
      localProxyCredentialsSync = syncSocksCredentialsFromService;
    }
    ref.onDispose(() {
      autoSelectSubscriptions.close();
      autoSelectPace.close();
      desktopTraySub?.close();
      desktopLifecycleSub?.close();
      if (localProxyCredentialsSync == syncSocksCredentialsFromService) {
        localProxyCredentialsSync = null;
      }
      _autoSelect.stop();
      _namesFallback.stop();
      _sub?.cancel();
      _stopAndroidPolling();
      _androidLifecycle?.dispose();
      _androidLifecycle = null;
    });

    if (Platform.isAndroid) {
      _androidLifecycle?.dispose();
      _androidLifecycle = AppLifecycleListener(
        onResume: _onAndroidResumed,
        onPause: _onAndroidBackground,
        onHide: _onAndroidBackground,
      );
      _onAndroidResumed();
    }

    try {
      final current = await engine.getCurrentState();
      _syncActiveServerFromNative(null, current);
      _syncAutoSelect(current);
      _syncNamesFallback(current);
      return current;
    } catch (e) {
      AppLogger.instance.warn(
        'VpnStateNotifier: initial state unavailable',
        error: e,
      );
      _autoSelect.stop();
      return VpnState.disconnected;
    }
  }

  // в конфиге mihomo закрепить узел в url-test нечем, а store-selected выключен, поэтому шлём после каждого
  // подключения; список proxy-providers ядро может ещё качать, тогда Set отвечает proxy not exist
  Future<void> _applyTemplatePins() async {
    final runId = ++_pinsRunId;
    final server = ref.read(serversProvider).activeServer;
    final subId = server?.subscriptionId;
    if (server == null || subId == null) return;
    final storage = ref.read(storageProvider);
    final settings = await storage.getSettings();
    if (!ref.mounted ||
        runId != _pinsRunId ||
        !clashTemplateApplies(settings)) {
      return;
    }
    final raw = storage.getClashTemplate(subId);
    final template = raw == null ? null : ClashTemplate.fromBody(raw);
    if (template == null || template.nodeFor(server) == null) return;
    final subs = await storage.getSubscriptions();
    if (!ref.mounted || runId != _pinsRunId) return;
    final choices =
        subs.where((s) => s.id == subId).firstOrNull?.groupChoices ??
        const <String, String>{};
    final pins = {
      for (final MapEntry(:key, :value) in choices.entries)
        if (template.pinnable(key)) key: value,
    };
    for (var attempt = 0; pins.isNotEmpty && attempt < 5; attempt++) {
      if (attempt > 0) await Future<void>.delayed(const Duration(seconds: 2));
      if (!ref.mounted ||
          runId != _pinsRunId ||
          state.value?.status != VpnStatus.connected) {
        return;
      }
      for (final group in [...pins.keys]) {
        if (await MihomoGroupsApi.select(group, pins[group]!)) {
          pins.remove(group);
        }
        if (!ref.mounted || runId != _pinsRunId) return;
      }
    }
    if (pins.isNotEmpty) {
      AppLogger.instance.warn(
        'Template pins not applied: ${pins.keys.join(', ')}',
      );
    }
    if (ref.mounted && runId == _pinsRunId) {
      ref.invalidate(liveTemplateGroupsProvider(subId));
    }
  }

  Future<void> syncFromNative() async {
    try {
      final s = await ref.read(vpnEngineProvider).getCurrentState();
      _applyNativeState(s);
    } catch (e, st) {
      AppLogger.instance.debug(
        'syncFromNative failed',
        error: e,
        stackTrace: st,
      );
    }
  }

  Future<VpnState> _awaitNativeConnectOutcome(VpnEngine engine) async {
    for (var i = 0; i < 150; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if (_cancelRequested) {
        return const VpnState(status: VpnStatus.disconnected);
      }
      final s = await engine.getCurrentState();
      if (s.status == VpnStatus.connected ||
          s.status == VpnStatus.error ||
          s.status == VpnStatus.disconnected) {
        return s;
      }
    }
    return engine.getCurrentState();
  }

  Future<RuleListDomains> _cachedRuleLists(AppSettings settings) async {
    try {
      final lists = await ref
          .read(ruleListServiceProvider)
          .domainsFor(settings);
      if (!lists.isEmpty) {
        AppLogger.instance.info(
          'Rule lists: block ${lists.blocked.length}, '
          'direct ${lists.direct.length}, proxy ${lists.proxy.length} domains',
        );
      }
      return lists;
    } catch (e, st) {
      AppLogger.instance.warn(
        'Rule lists unreadable, connecting without them',
        error: e,
        stackTrace: st,
      );
      return RuleListDomains.none;
    }
  }

  // на диск только правка поверх сохранённых настроек: в settings из connect() правила уже
  // сложены в списки, и так они приклеились бы к полям навсегда
  Future<void> _saveDuringConnect(
    AppSettings Function(AppSettings saved) change,
  ) async {
    final saved = await ref.read(settingsNotifierProvider.future);
    await ref.read(settingsNotifierProvider.notifier).save(change(saved));
  }

  // неизвестные geo-коды выбрасываем, xray на таком коде роняет весь конфиг; нечитаемый кэш списков подключению не мешает
  Future<({String entries, List<String> listDomains})> _prepareRouteEntries(
    String entries,
    GeoAssetIndex index,
  ) async {
    final clean = stripUnknownGeoTokensText(entries, index);
    if (clean.dropped.isNotEmpty) {
      AppLogger.instance.warn(
        'Route: geo code(s) not in the bundled bases dropped: '
        '${clean.dropped.join(', ')}',
      );
    }
    var listed = const <String>[];
    try {
      listed = await ref
          .read(ruleListServiceProvider)
          .domainsForEntries(entries);
    } catch (e) {
      AppLogger.instance.warn('Rule lists for a route unreadable: $e');
    }
    return (entries: clean.text, listDomains: listed);
  }

  Future<List<RouteServerOutbound>> _prepareRouteServers(
    List<RouteServerOutbound> servers,
  ) async {
    if (servers.isEmpty) return servers;
    final index = await GeoAssetService.index();
    final out = <RouteServerOutbound>[];
    for (final server in servers) {
      final p = await _prepareRouteEntries(server.entries, index);
      out.add(server.copyWith(entries: p.entries, listDomains: p.listDomains));
    }
    return out;
  }

  Future<List<RouteAppRules>> _prepareAppRoutes(
    List<RouteAppRules> routes, {
    bool resolveMacosBundles = false,
  }) async {
    if (routes.isEmpty) return routes;
    final index = await GeoAssetService.index();
    final out = <RouteAppRules>[];
    for (final route in routes) {
      final p = await _prepareRouteEntries(route.entries, index);
      final apps = resolveMacosBundles && route.apps.isNotEmpty
          ? await MacosAppBundle.resolveBundleAliases(route.apps, isMacOS: true)
          : route.apps;
      out.add(
        route.copyWith(
          apps: apps,
          entries: p.entries,
          listDomains: p.listDomains,
        ),
      );
    }
    return out;
  }

  Future<void> connect({bool autostartTunFallback = false}) async {
    final previous = _attempt;
    if (previous != null && !_cancelRequested) {
      AppLogger.instance.debug(
        'VPN connect() ignored: connect already in progress',
      );
      return;
    }
    final intent = ++_intent;
    if (previous != null || _stopping != null || _switching != null) {
      // отменённая попытка ещё не вернулась и после своего старта подняла бы прежний сервер поверх нового
      await previous?.catchError((Object _) {});
      for (var sw = _switching; sw != null; sw = _switching) {
        await sw;
      }
      for (var stop = _stopping; stop != null; stop = _stopping) {
        await stop;
      }
      if (intent != _intent || _attempt != null) return;
    }
    final attempt = _connectOnce(
      autostartTunFallback: autostartTunFallback,
    ).whenComplete(_drainCancelledAttempt);
    _attempt = attempt;
    try {
      await attempt;
    } finally {
      if (identical(_attempt, attempt)) _attempt = null;
    }
    await _followSelectionIfMoved();
  }

  // ошибку старта бэкенд шлёт в поток перед тем, как бросить, и у отменённой попытки она доходила уже после её конца
  Future<void> _drainCancelledAttempt() async {
    if (_cancelRequested) await Future<void>.delayed(Duration.zero);
  }

  Future<void> _followSelectionIfMoved() async {
    if (!_followSelection || _serverSwitchInProgress || _attempt != null) {
      return;
    }
    final configChanged = _followConfigReconnect;
    _followSelection = false;
    _followConfigReconnect = false;
    if (state.value?.status != VpnStatus.connected) return;
    final picked = ref.read(serversProvider).activeServerId;
    if (picked == null) return;
    if (!configChanged && picked == _live?.serverId) return;
    AppLogger.instance.info(
      configChanged && picked == _live?.serverId
          ? 'Settings changed while connecting, reconnecting the tunnel'
          : 'A server was picked while connecting, moving the tunnel to it',
    );
    try {
      await reconnectToActiveServer();
    } catch (e, st) {
      AppLogger.instance.warn(
        configChanged && picked == _live?.serverId
            ? 'Reconnecting after settings change failed'
            : 'Moving to the server picked while connecting failed',
        error: e,
        stackTrace: st,
      );
    }
  }

  Future<void> _connectOnce({required bool autostartTunFallback}) async {
    if (_connectInFlight) {
      AppLogger.instance.debug(
        'VPN connect() ignored: connect already in progress',
      );
      return;
    }

    final server = ref.read(serversProvider).activeServer;
    if (server == null) {
      state = AsyncData(
        VpnState(
          status: VpnStatus.error,
          errorMessage: 'No active server selected',
        ),
      );
      return;
    }

    _connectInFlight = true;
    _live = null;
    _cancelRequested = false;
    _awaitingSessionStart = true;

    try {
      try {
        await ref.read(serversProvider.notifier).setActive(server);
      } catch (e, st) {
        AppLogger.instance.warn(
          'Active server not persisted before connect',
          error: e,
          stackTrace: st,
        );
      }

      final engine = ref.read(vpnEngineProvider);

      final native = await engine.getCurrentState();
      if (native.status == VpnStatus.connected) {
        state = AsyncData(native);
        return;
      }
      if (native.status == VpnStatus.connecting) {
        // сервис уже поднят плиткой или уведомлением, отсечка больше не нужна
        _awaitingSessionStart = false;
        state = AsyncData(native);
        final settled = await _awaitNativeConnectOutcome(engine);
        state = AsyncData(settled);
        if (_cancelRequested ||
            settled.status == VpnStatus.connected ||
            settled.status == VpnStatus.error) {
          return;
        }
      } else {
        final currentSettings =
            ref.read(settingsNotifierProvider).value ??
            ref.read(storageProvider).cachedSettings ??
            const AppSettings();
        final host = debugHostPlatform ?? HostPlatform.detect();
        state = AsyncData(
          VpnState(
            status: VpnStatus.connecting,
            activeMode: TunnelSessionBuilder.resolveMode(
              currentSettings,
              isAndroid: host.isAndroid,
            ),
          ),
        );
      }
      final built = await _buildSession(
        server,
        engine,
        autostartTunFallback: autostartTunFallback,
        expectedIntent: _intent,
      );
      // отменили, пока собирался конфиг: запущенное ядро вернуло бы экран в подключение
      if (built == null || _cancelRequested) {
        state = const AsyncData(VpnState(status: VpnStatus.disconnected));
        return;
      }
      final session = built.request;
      if (state.value?.status == VpnStatus.connecting &&
          state.value?.activeMode != session.mode) {
        state = AsyncData(
          VpnState(status: VpnStatus.connecting, activeMode: session.mode),
        );
      }
      await engine.startSession(session);
      _awaitingSessionStart = false;

      if (_cancelRequested) {
        try {
          await engine.stopVpn();
        } catch (e) {
          AppLogger.instance.debug('stopVpn after cancel failed', error: e);
        }
        state = const AsyncData(VpnState(status: VpnStatus.disconnected));
        return;
      }

      var sessionState = await engine.getCurrentState();
      if (sessionState.status == VpnStatus.connecting) {
        sessionState = await _awaitNativeConnectOutcome(engine);
      }
      if (_cancelRequested) {
        state = const AsyncData(VpnState(status: VpnStatus.disconnected));
        return;
      }
      if (sessionState.status == VpnStatus.connected) {
        final connectedState = sessionState.activeMode != null
            ? sessionState
            : VpnState(
                status: sessionState.status,
                errorMessage: sessionState.errorMessage,
                uploadSpeed: sessionState.uploadSpeed,
                downloadSpeed: sessionState.downloadSpeed,
                totalUpload: sessionState.totalUpload,
                totalDownload: sessionState.totalDownload,
                duration: sessionState.duration,
                activeMode: session.mode,
                activeServerId: sessionState.activeServerId ?? server.id,
              );
        _live = built;
        state = AsyncData(connectedState);
        _syncNamesFallback(connectedState);
      } else if (sessionState.status == VpnStatus.error) {
        // явно: при смене сервера ошибки из стрима отбрасываются, и без поллинга на десктопе UI застревал в подключении
        state = AsyncData(sessionState);
      } else {
        final connectedState = VpnState(
          status: VpnStatus.connected,
          activeMode: sessionState.activeMode ?? session.mode,
          activeServerId: sessionState.activeServerId ?? server.id,
        );
        _live = built;
        state = AsyncData(connectedState);
        _syncNamesFallback(connectedState);
      }
    } catch (e, st) {
      if (_cancelRequested) {
        state = const AsyncData(VpnState(status: VpnStatus.disconnected));
        return;
      }
      AppLogger.instance.error(
        'VPN connect failed in VpnStateNotifier.connect()',
        error: e,
        stackTrace: st,
      );
      state = AsyncData(
        VpnState(status: VpnStatus.error, errorMessage: e.toString()),
      );
      Error.throwWithStackTrace(e, st);
    } finally {
      _connectInFlight = false;
      _awaitingSessionStart = false;
      // ветки выше пишут state мимо _applyNativeState, поэтому порт сохраняем здесь
      _persistActiveLocalHttpPort(
        state.value?.status ?? VpnStatus.disconnected,
      );
      if (state.value?.status == VpnStatus.connected) {
        unawaited(syncSocksCredentialsFromService());
      }
    }
  }

  Future<({String? templated, VpnBackendChoice choice})> _prepareRunConfig(
    ServerItem server,
    AppSettings stored,
  ) async {
    final storage = ref.read(storageProvider);
    final subId = server.subscriptionId;
    final template = subId == null ? null : storage.getClashTemplate(subId);
    String? templated;
    if (template != null) {
      final choices =
          (await storage.getSubscriptions())
              .where((s) => s.id == subId)
              .firstOrNull
              ?.groupChoices ??
          const <String, String>{};
      // кривой шаблон не повод не подключаться: сервер работает узлом, как без шаблона
      try {
        templated = templatedSessionConfig(
          server: server,
          template: template,
          settings: stored,
          choices: choices,
        );
      } catch (e, st) {
        AppLogger.instance.warn(
          'Provider template skipped',
          error: e,
          stackTrace: st,
        );
      }
    }
    if (templated != null) {
      AppLogger.instance.info('Provider template: mihomo runs it whole');
    }
    final runConfig = templated ?? server.config;

    // готовый конфиг исполняет ядро его языка, настройка решает только для обычной ссылки; выбираем до свёртки
    // маршрутов, потому что от ядра зависит, какие другие серверы встанут в конфиг
    final resolved = resolveVpnBackend(
      config: runConfig,
      preference: stored.vpnCore,
      mihomoAvailable: mihomoShipsHere,
    );
    final choice = templated != null && resolved.skip == VpnCoreSkip.clashConfig
        ? (
            backend: resolved.backend,
            format: resolved.format,
            skip: VpnCoreSkip.clashTemplate,
          )
        : resolved;
    return (templated: templated, choice: choice);
  }

  Future<
    ({
      TunnelSessionRequest request,
      String socksUsername,
      String socksPassword,
    })?
  >
  buildIdleAndroidSnapshot() async {
    if (_connectInFlight || _serverSwitchInProgress || _attempt != null) {
      return null;
    }
    final status = state.value?.status;
    if (status == VpnStatus.connected ||
        status == VpnStatus.connecting ||
        status == VpnStatus.disconnecting) {
      return null;
    }
    final server = ref.read(serversProvider).activeServer;
    if (server == null) return null;
    final engine = ref.read(vpnEngineProvider);
    final built = await _buildSession(
      server,
      engine,
      idleSnapshot: true,
      expectedIntent: _intent,
    );
    if (built == null) return null;
    return (
      request: built.request,
      socksUsername: built.creds.username,
      socksPassword: built.creds.password,
    );
  }

  // сборка сессии для connect и для смены сервера на ходу; в reuse порты, логин и пароль и API работающего ядра,
  // а null возвращается, когда на ходу эту сессию не поднять
  Future<_LiveSession?> _buildSession(
    ServerItem server,
    VpnEngine engine, {
    _LiveSession? reuse,
    bool autostartTunFallback = false,
    bool idleSnapshot = false,
    int? expectedIntent,
  }) async {
    final host = debugHostPlatform ?? HostPlatform.detect();
    final isAndroid = host.isAndroid;
    final desktop = host.isDesktop;
    final storage = ref.read(storageProvider);
    final profile = profileForServer(
      await storage.getRoutingProfiles(),
      server,
    );
    final saved = await storage.getSettings();
    // "Всё остальное" профиля только в эту сессию: на диск настройки пишет лишь _saveDuringConnect
    final stored = profile == null
        ? saved
        : saved.copyWith(finalOutbound: profile.finalOutbound);
    final routes = profile?.routes ?? await storage.getRoutes();
    if (profile != null) {
      AppLogger.instance.info('Routing profile: ${profile.name}');
    }

    final prepared = await _prepareRunConfig(server, stored);
    final templated = prepared.templated;
    final runConfig = templated ?? server.config;
    final choice = prepared.choice;
    // на ходу меняется только конфиг mihomo, для другого ядра нужны стоп и старт
    if (reuse != null && choice.backend != VpnBackend.mihomo) return null;
    // режим сохранённый: если автозапуск откатится в прокси, генератор без туннеля правил по процессам и так не напишет
    final appsRun = appRoutesRun(
      TunnelSessionBuilder.resolveMode(stored, isAndroid: isAndroid),
    );
    final routeServers = await _prepareRouteServers(
      routeServerOutbounds(
        routes: routes,
        servers: ref.read(serversProvider).servers,
        activeServerId: server.id,
        core: choice.backend,
        withApps: appsRun,
      ),
    );
    final appRoutes = [
      if (appsRun)
        ...await _prepareAppRoutes(
          routeAppRules(routes: routes, outbounds: routeServers),
          resolveMacosBundles: host.isMacOS,
        ),
      ...await _prepareAppRoutes(
        routeProtocolRules(routes: routes, outbounds: routeServers),
      ),
    ];

    // маршрут на сервер без своего выхода (пропал, совпал с активным, не встаёт в ядро) уходит через VPN.
    // неизвестные geo-коды выбрасываем: xray на них падает целиком (SOCKS port not ready)
    final usableServerIds = {for (final o in routeServers) o.serverId};
    var settings = await GeoAssetService.sanitizeFoldedRoutes(
      stored,
      routes,
      usableServerIds: usableServerIds,
    );
    if (settings.xrayCore.dnsUseCustom) {
      final onMihomo = choice.backend == VpnBackend.mihomo;
      final dropped = onMihomo
          ? MihomoConfigGen.droppedDnsServers(settings.xrayCore.dnsServers)
          : XrayCoreSettings.xrayDnsServers(
              settings.xrayCore.dnsServers,
            ).dropped;
      if (dropped.isNotEmpty) {
        AppLogger.instance.warn(
          'Custom DNS: ${dropped.length} address(es) dropped — the core '
          'cannot run them: ${dropped.join(', ')}. Supported: '
          '${onMihomo ? 'plain ip[:port], udp://, tcp://, https://, tls://, '
                    'quic://, dhcp://, localhost' : 'plain ip[:port], '
                    'https+local://, https://, h2c://, tcp://, quic+local://, '
                    'localhost, fakedns'}.',
        );
      }
    }
    final ruleLists = await _cachedRuleLists(settings);

    final split = ref.read(splitTunnelingProvider);
    final excludePkgs = split.excludePackages.toList();
    final includePkgs = split.includePackages.toList();
    final routingMode = routingModeFromSplit(
      includePackages: split.includePackages,
      excludePackages: split.excludePackages,
    );
    final rawProcessNames = desktop
        ? processNamesForSplit(
            includePackages: split.includePackages,
            excludePackages: split.excludePackages,
          )
        : const <String>[];
    final processNames = host.isMacOS
        ? await MacosAppBundle.resolveBundleAliases(
            rawProcessNames,
            isMacOS: true,
          )
        : rawProcessNames;

    var connectionMode = TunnelSessionBuilder.resolveMode(
      settings,
      isAndroid: isAndroid,
    );

    if (!idleSnapshot && isAndroid && connectionMode != ConnectionMode.proxy) {
      final permitted = await engine.requestVpnPermission();
      if (!permitted) throw const VpnPermissionDeniedException();
    }
    if (!idleSnapshot &&
        desktop &&
        connectionMode == ConnectionMode.proxy &&
        routingMode != AppRoutingMode.allProxy) {
      AppLogger.instance.warn(
        'Split tunneling rules are ignored in Proxy mode on desktop: without '
        'a tunnel the core cannot tell which process a connection belongs '
        'to. The session runs as "all traffic" instead — switch to TUN mode '
        'to apply per-process rules.',
      );
    }
    // на ходу права проверены ещё при подключении; без прав TUN поднимает служба keqdroid
    if (reuse == null &&
        !idleSnapshot &&
        (host.isWindows || host.isMacOS) &&
        connectionMode == ConnectionMode.tun) {
      final serviceReady = host.isMacOS
          ? await MacosTunService.state() == TunServiceState.ready
          : await WindowsTunService.state() == TunServiceState.ready;
      final elevated = await engine.requestVpnPermission() || serviceReady;
      if (!elevated) {
        if (autostartTunFallback) {
          connectionMode = ConnectionMode.proxy;
          AppLogger.instance.warn(
            'Autostart: TUN requires admin rights, falling back to Proxy',
          );
          // иначе интерфейс остаётся в TUN, и повторный выбор TUN не срабатывает (next == current)
          await _saveDuringConnect(
            (saved) => saved.copyWith(
              connectionMode: ConnectionMode.proxy.storageValue,
            ),
          );
        } else {
          AppLogger.instance.warn(
            'TUN mode: app is not elevated. The core may fail to create routes.',
          );
        }
      }
    }

    // настроенный порт может держать сосед, а на Windows диапазоны изымают Hyper-V и WSL,
    // поэтому подбираем рабочий и настройки не переписываем
    LocalPortPlan? portPlan;
    if (expectedIntent != null && _intent != expectedIntent) return null;
    if (desktop && !idleSnapshot) {
      // на ходу порты держит работающее ядро, и подбор принял бы их за чужие
      final plan = reuse?.ports ?? await LocalPortResolver.resolve(settings);
      if (expectedIntent != null && _intent != expectedIntent) return null;
      if (reuse == null) {
        for (final change in plan.changes) {
          AppLogger.instance.warn(change.describe());
        }
        ActiveLocalPorts().set(
          socksPort: plan.socksPort,
          httpPort: plan.httpPort,
        );
      }
      settings = plan.applyTo(settings);
      portPlan = plan;
    }

    final ({String username, String password}) rawCreds;
    if (idleSnapshot) {
      rawCreds = (
        username: randomProxyToken(16),
        password: randomProxyToken(24),
      );
    } else {
      rawCreds = reuse?.creds ?? await engine.fetchSocksCredentials();
    }
    if (expectedIntent != null && _intent != expectedIntent) return null;
    final String socksUser;
    final String socksPass;
    // в режиме прокси логин и пароль вписывают руками в чужое приложение, а сессионные устаревали бы при каждом переподключении
    if (isAndroid &&
        connectionMode == ConnectionMode.proxy &&
        settings.proxyModeAuth) {
      var user = settings.proxyModeUser;
      var pass = settings.proxyModePass;
      if (user.isEmpty || pass.isEmpty) {
        user = randomProxyToken(12);
        pass = randomProxyToken(20);
        settings = settings.copyWith(proxyModeUser: user, proxyModePass: pass);
        if (!idleSnapshot) {
          await _saveDuringConnect(
            (saved) => saved.copyWith(proxyModeUser: user, proxyModePass: pass),
          );
        }
      }
      socksUser = user;
      socksPass = pass;
    } else {
      socksUser = rawCreds.username;
      socksPass = rawCreds.password;
    }
    final effectiveCreds = (username: socksUser, password: socksPass);
    if (!idleSnapshot) {
      Socks5Credentials().init(socksUser, socksPass);
    }

    final serverIp =
        await _resolveFirstAddress(
          server.address,
          settings: settings,
          localHttpProxyPort: reuse != null
              ? (reuse.ports?.httpPort ??
                    ActiveLocalPorts().httpPort ??
                    reuse.request.httpPort)
              : null,
        ) ??
        server.address;

    // системный прокси Windows/GNOME и поле прокси у Wi-Fi не умеют пароль: с auth браузеры
    // спрашивают его без конца, а на Android ядро отбивает каждое соединение
    final proxyModeNoAuth =
        connectionMode == ConnectionMode.proxy &&
        (!isAndroid || !settings.proxyModeAuth);

    // несовпадение ядра с выбором пишем в лог: раньше это выглядело как настройка не работает
    if (!idleSnapshot && choice.skip != null) {
      AppLogger.instance.warn(
        'Core preference "${settings.vpnCore}" is not used for this server: '
        '${vpnCoreSkipLogReason(choice.skip!)}. Running it on '
        '${choice.backend.wireValue}.',
      );
    }

    final vpnBackend = choice.backend;
    final mihomoPicked = vpnBackend == VpnBackend.mihomo;

    final ownerGuard = ownerGuardFor(
      android: isAndroid,
      tun: connectionMode == ConnectionMode.tun,
      routingMode: routingMode,
      sdkInt: isAndroid ? await ref.read(androidSdkIntProvider.future) : null,
    );

    int? apiPort;
    var apiSecret = '';
    if (expectedIntent != null && _intent != expectedIntent) return null;
    if (idleSnapshot) {
      if (mihomoPicked) {
        final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        apiPort = socket.port;
        await socket.close();
        apiSecret = randomProxyToken(32);
      }
    } else {
      final mihomoApi = MihomoApiSession();
      if (mihomoPicked) {
        // external-controller ядро на ходу не перечитывает, поэтому API прежний
        if (reuse == null) await mihomoApi.renew();
      } else {
        mihomoApi.clear();
      }
      apiPort = mihomoApi.port;
      apiSecret = mihomoApi.secret;
    }

    final tunSession = connectionMode == ConnectionMode.tun;
    final strictRoute = settings.tun.strictRoute;
    // IPv6-адрес на TUN при выключенном в системе IPv6 роняет ядро; строгий маршрут на Linux закрывал IPv6
    // без маршрута (sing-tun, unreachable), теперь так же: захват и блок
    final desktopTunIpv6Check =
        desktop &&
        tunSession &&
        (settings.tun.ipv6 != TunSettings.ipv6Bypass ||
            (host.isLinux && strictRoute));
    final hasGlobalIpv6 = desktopTunIpv6Check
        ? await hostHasGlobalIpv6(
            excludeInterfaceName: desktopTunInterfaceName(),
          )
        : false;
    final ipv6ViaVpn =
        tunSession &&
        settings.tun.ipv6 == TunSettings.ipv6Vpn &&
        server.ipv6Exit == true &&
        (!desktop || hasGlobalIpv6);
    final captureIpv6 =
        desktopTunIpv6Check &&
        (hasGlobalIpv6 ||
            (!ipv6ViaVpn &&
                await hostHasIpv6Stack(
                  excludeInterfaceName: desktopTunInterfaceName(),
                )));
    if (!idleSnapshot &&
        tunSession &&
        settings.tun.ipv6 == TunSettings.ipv6Vpn) {
      AppLogger.instance.info(switch ((ipv6ViaVpn, server.ipv6Exit)) {
        (true, _) => 'IPv6 goes through the server: its check found IPv6.',
        (false, true) =>
          'IPv6 stays closed: this machine has no global IPv6 address.',
        (false, false) =>
          'IPv6 stays closed: the last check found no IPv6 at this server.',
        (false, null) =>
          'IPv6 stays closed until a ping checks this server '
              'for IPv6.',
      });
    }

    final MihomoTunOptions? mihomoTun;
    if (!mihomoPicked) {
      mihomoTun = null;
    } else if (isAndroid && tunSession) {
      mihomoTun = MihomoTunOptions(
        fromFileDescriptor: true,
        // на Android без root работает только gvisor
        stack: TunSettings.stackGvisor,
        autoRoute: false,
        ipv6: ipv6ViaVpn ? TunSettings.ipv6Vpn : null,
      );
    } else if (desktop && tunSession) {
      final picked = host.isLinux
          ? await LinuxFirewalls.tunStack(settings.tun.stack)
          : (stack: settings.tun.stack, blockedBy: null);
      if (picked.blockedBy != null) {
        AppLogger.instance.warn(
          '${picked.blockedBy!.name} is on and drops the connections the '
          '"${settings.tun.stack}" TUN stack accepts, so TCP would not go '
          'through. This session uses the gvisor stack instead.',
        );
      }
      mihomoTun = MihomoTunOptions(
        device: desktopTunInterfaceName(),
        stack: picked.stack,
        mtu: settings.tun.mtu,
        macos: host.isMacOS,
        autoRoute: settings.tun.autoRoute,
        strictRoute: strictRoute,
        ipv6: ipv6ViaVpn
            ? TunSettings.ipv6Vpn
            : (captureIpv6 ? TunSettings.ipv6Close : TunSettings.ipv6Bypass),
      );
    } else {
      mihomoTun = null;
    }

    final clashGeoIndex =
        mihomoPicked && (server.protocol == 'clash' || templated != null)
        ? await GeoAssetService.index()
        : null;
    if (clashGeoIndex != null) {
      final rawClash = CustomClashConfig.tryParse(runConfig);
      final effectiveClash = stored.ignoreProviderRules
          ? rawClash?.withoutProviderRules()
          : rawClash;
      final dropped =
          effectiveClash?.withKnownGeo(clashGeoIndex).dropped ??
          const <String>[];
      if (dropped.isNotEmpty) {
        AppLogger.instance.warn(
          'Provider config: ${dropped.length} rule(s) were dropped — their '
          'geo codes are not in the bundled databases: '
          '${dropped.toSet().join(', ')}. mihomo refuses the whole config on '
          'an unknown code. Their traffic now follows the next rules.',
        );
      }
    }

    final customGeoIndex = server.protocol == 'custom'
        ? await GeoAssetService.index()
        : null;
    if (server.protocol == 'custom') {
      final rawParsed = CustomXrayConfig.tryParse(server.config);
      final parsed = stored.ignoreProviderRules
          ? rawParsed?.withoutProviderRules()
          : rawParsed;
      final dead = parsed == null
          ? (rules: 0, tags: const <String>[])
          : previewDeadInboundRules(
              parsed.json,
              ConfigGeneratorV2.appInboundTags,
            );
      if (dead.rules > 0) {
        AppLogger.instance.warn(
          'Provider config: ${dead.rules} routing rule(s) are bound to '
          'inbound tags this app does not create '
          '(${dead.tags.toSet().join(', ')}). The app replaces the config '
          'inbounds with its own — those rules will never match, and their '
          'traffic follows "unmatched traffic" in Settings → Routing.',
        );
      }
    }
    if (customGeoIndex != null && !customGeoIndex.isEmpty) {
      final rawParsed = CustomXrayConfig.tryParse(server.config);
      final parsed = stored.ignoreProviderRules
          ? rawParsed?.withoutProviderRules()
          : rawParsed;
      final lost = parsed == null
          ? (tokens: const <String>[], removedRules: 0)
          : previewUnknownGeo(parsed.json, customGeoIndex);
      if (lost.removedRules > 0) {
        final blocked =
            settings.finalOutbound == AppSettings.finalOutboundBlock;
        AppLogger.instance.warn(
          'Provider config: ${lost.removedRules} routing rule(s) were '
          'dropped — their geo codes are not in the bundled databases: '
          '${lost.tokens.toSet().join(', ')}. The core exits on an unknown '
          'code, so the rules cannot be kept. Their traffic now falls '
          'through to "unmatched traffic" in Settings → Routing'
          '${blocked ? ', which is set to BLOCK — that traffic will not '
                    'connect at all. Set it to Proxy or Bypass, or replace the '
                    'codes in the config.' : '.'}',
        );
      }
    }

    final xrayDesktopTun = desktop && tunSession && !mihomoPicked;

    // проверка ходит через локальный вход и смотрит именно сервер, поэтому только там, где всё остальное через VPN
    final namesCheck =
        !mihomoPicked &&
        settings.finalOutbound == AppSettings.finalOutboundProxy;
    final resolveTargets =
        !mihomoPicked &&
        NamesFallback.active(
          server,
          (debugNamesFallbackClock ?? DateTime.now)(),
        );
    if (!idleSnapshot && resolveTargets) {
      AppLogger.instance.info(
        'This server did not open sites by name lately, so the core finds '
        'their addresses itself and sends the server addresses.',
      );
    }

    final appProcessName = isAndroid
        ? ''
        : p.basename(Platform.resolvedExecutable);
    final generated = await OffUiIsolate.run(
      _generateSessionConfigsSync,
      (
        mihomoPicked: mihomoPicked,
        runConfig: runConfig,
        serverConfig: server.config,
        pinnedExitTag: server.pinnedExitTag,
        settings: settings,
        serverIp: serverIp,
        proxyModeNoAuth: proxyModeNoAuth,
        socksUser: socksUser,
        socksPass: socksPass,
        apiPort: apiPort,
        apiSecret: apiSecret,
        mihomoTun: mihomoTun,
        routingMode: routingMode,
        processNames: processNames,
        appProcessName: appProcessName,
        ruleLists: ruleLists,
        routeServers: routeServers,
        appRoutes: appRoutes,
        ownerGuard: ownerGuard,
        clashGeoIndex: clashGeoIndex,
        customGeoIndex: customGeoIndex,
        nativeTunInbound:
            isAndroid && connectionMode == ConnectionMode.tun && !mihomoPicked,
        nativeTunIpv6: isAndroid && ipv6ViaVpn,
        desktopTun: xrayDesktopTun
            ? DesktopTunOptions(
                windows: host.isWindows,
                macos: host.isMacOS,
                mtu: settings.tun.mtu,
                autoRoute: settings.tun.autoRoute,
                strictRoute: strictRoute,
                captureIpv6: captureIpv6,
                passIpv6: ipv6ViaVpn,
                udpTimeoutSec: settings.tun.udpTimeoutSec,
                routingMode: routingMode,
                managedProcessNames: routingMode == AppRoutingMode.allProxy
                    ? const []
                    : processNames,
                appProcessName: appProcessName,
              )
            : null,
        resolveTargets: resolveTargets,
        releaseKey: BackupKeys.release,
      ),
      debugName: 'generateSessionConfig',
      userInteractive: !idleSnapshot,
    );
    if (expectedIntent != null && _intent != expectedIntent) return null;
    final listedSettings = generated.listedSettings;
    final mihomoConfig = generated.mihomoConfig;
    final xrayConfig = generated.xrayConfig;

    final session = TunnelSessionBuilder.build(
      settings: listedSettings,
      xrayConfig: xrayConfig,
      vpnBackend: vpnBackend,
      mihomoConfig: mihomoConfig,
      excludePackages: excludePkgs,
      includePackages: includePkgs,
      excludeProcesses: routingMode == AppRoutingMode.allExceptSelected
          ? processNames
          : const [],
      includeProcesses: routingMode == AppRoutingMode.onlySelected
          ? processNames
          : const [],
      serverName: server.displayName,
      modeOverride: connectionMode,
    ).copyWith(serverId: server.id);
    return (
      request: session,
      ports: portPlan,
      creds: effectiveCreds,
      serverId: server.id,
      namesCheck: namesCheck,
      resolvesTargets: resolveTargets,
    );
  }

  Future<void> cancelConnect() async {
    _intent++;
    _followConfigReconnect = false;
    _followSelection = false;
    _namesFallback.stop();
    if (!_connectInFlight) {
      await disconnect();
      return;
    }
    final prevMode = state.value?.activeMode ?? _live?.request.mode;
    _cancelRequested = true;
    _awaitingSessionStart = false;
    state = AsyncData(
      VpnState(status: VpnStatus.disconnecting, activeMode: prevMode),
    );
    try {
      await _stopWatched();
    } catch (e, st) {
      AppLogger.instance.warn(
        'cancelConnect: stopVpn failed',
        error: e,
        stackTrace: st,
      );
    }
  }

  Future<void> disconnect() async {
    _intent++;
    _pinsRunId++;
    _followConfigReconnect = false;
    _followSelection = false;
    final prevMode = state.value?.activeMode ?? _live?.request.mode;
    _live = null;
    _namesFallback.stop();
    // посреди подключения это отмена: смена режима на ПК гасила прокси под попыткой, та падала с ошибкой,
    // а connect в новом режиме выкидывался как уже идущий
    if (_connectInFlight || _attempt != null) {
      _cancelRequested = true;
      _awaitingSessionStart = false;
    }
    state = AsyncData(
      VpnState(status: VpnStatus.disconnecting, activeMode: prevMode),
    );
    ActiveLocalPorts().clear();
    _persistActiveLocalHttpPort(VpnStatus.disconnecting);
    try {
      await _stopWatched();
    } catch (e, st) {
      AppLogger.instance.error(
        'VPN disconnect failed in VpnStateNotifier.disconnect()',
        error: e,
        stackTrace: st,
      );
      state = AsyncData(
        VpnState(status: VpnStatus.error, errorMessage: e.toString()),
      );
      Error.throwWithStackTrace(e, st);
    }
  }

  Future<void> _stopWatched() {
    final stop = ref.read(vpnEngineProvider).stopVpn();
    final settled = stop.then<void>((_) {}, onError: (Object _) {});
    final before = _stopping;
    final all = before == null
        ? settled
        : Future.wait([before, settled]).then<void>((_) {});
    _stopping = all;
    unawaited(
      all.whenComplete(() {
        if (identical(_stopping, all)) _stopping = null;
      }),
    );
    return stop;
  }

  // configChanged: сервер тот же, а конфиг другой, идущее подключение его уже не подхватит
  Future<void> reconnectToActiveServer({bool configChanged = false}) async {
    if (_serverSwitchInProgress || _connectInFlight || _attempt != null) {
      _followSelection = true;
      if (configChanged) _followConfigReconnect = true;
      return;
    }

    final status = state.value?.status;
    if (status != VpnStatus.connected && status != VpnStatus.connecting) {
      await connect();
      return;
    }

    final switchIntent = _intent;
    _serverSwitchInProgress = true;
    ref.read(vpnServerSwitchInProgressProvider.notifier).set(true);
    try {
      final bool switchedInPlace;
      if (status == VpnStatus.connected) {
        final inPlace = _switchInPlace(switchIntent);
        _switching = inPlace.then<void>((_) {}, onError: (Object _) {});
        try {
          switchedInPlace = await inPlace;
        } finally {
          _switching = null;
        }
      } else {
        switchedInPlace = false;
      }
      if (!switchedInPlace) {
        if (_intent != switchIntent) return;
        final prevMode = state.value?.activeMode ?? _live?.request.mode;
        state = AsyncData(
          VpnState(status: VpnStatus.disconnecting, activeMode: prevMode),
        );
        await _stopWatched();
        await _waitForDisconnected();
        if (_intent != switchIntent) return;
        await connect();
      }
    } finally {
      _serverSwitchInProgress = false;
      if (ref.mounted) {
        ref.read(vpnServerSwitchInProgressProvider.notifier).set(false);
      }
    }
    if (!ref.mounted) return;
    await _followSelectionIfMoved();
  }

  Future<void> setTunIpv6(String mode) async {
    final current = ref.read(settingsNotifierProvider).value;
    if (current == null || current.tun.ipv6 == mode) return;
    final next = current.copyWith(tun: current.tun.copyWith(ipv6: mode));
    await ref.read(settingsNotifierProvider.notifier).save(next);
    if (!ref.mounted ||
        ref.read(settingsNotifierProvider).value?.tun.ipv6 != mode) {
      return;
    }
    final vpn = state.value;
    final active = vpn?.activeMode ?? _live?.request.mode;
    if (active != ConnectionMode.tun || _cancelRequested) return;
    if (_serverSwitchInProgress ||
        _connectInFlight ||
        _attempt != null ||
        vpn?.status == VpnStatus.connected ||
        vpn?.status == VpnStatus.connecting) {
      await reconnectToActiveServer(configChanged: true);
    }
  }

  // туннель не снимается, и на время смены трафику некуда уйти мимо него; всё, что задаёт сам туннель
  // и входы, обязано совпасть с работающей сессией, иначе стоп и старт
  Future<bool> _switchInPlace(int switchIntent) async {
    final live = _live;
    final server = ref.read(serversProvider).activeServer;
    if (live == null ||
        server == null ||
        live.request.vpnBackend != VpnBackend.mihomo) {
      return false;
    }
    final engine = ref.read(vpnEngineProvider);
    try {
      final built = await _buildSession(
        server,
        engine,
        reuse: live,
        expectedIntent: switchIntent,
      );
      if (_intent != switchIntent || !identical(_live, live)) return false;
      if (built == null || !sameTunnelShell(live.request, built.request)) {
        AppLogger.instance.info(
          'Server switch: the tunnel changes too, reconnecting',
        );
        return false;
      }
      if (!await engine.reloadMihomoConfig(built.request)) return false;
      if (_intent != switchIntent || !identical(_live, live)) return false;
      _live = built;
      _syncNamesFallback(state.value);
      unawaited(_applyTemplatePins());
      AppLogger.instance.info('Server switched in place, the tunnel stayed up');
      return true;
    } catch (e, st) {
      AppLogger.instance.warn(
        'Server switch in place failed, reconnecting',
        error: e,
        stackTrace: st,
      );
      return false;
    }
  }

  Future<void> _waitForDisconnected() async {
    final status = state.value?.status;
    if (status != null && status != VpnStatus.disconnected) {
      final waiter = _disconnectWaiter = Completer<void>();
      try {
        await waiter.future.timeout(const Duration(seconds: 4));
      } on TimeoutException {
        AppLogger.instance.info(
          'No disconnected state within 4 s, reconnecting anyway',
        );
      } finally {
        if (identical(_disconnectWaiter, waiter)) _disconnectWaiter = null;
      }
    }
    // ядру и туннелю нужно осесть перед новым connect
    await Future<void>.delayed(const Duration(milliseconds: 350));
  }

  Future<void> toggle() async {
    final status = state.value?.status ?? VpnStatus.disconnected;
    if (status == VpnStatus.connected || status == VpnStatus.connecting) {
      await disconnect();
    } else {
      await connect();
    }
  }
}

final vpnStateProvider = AsyncNotifierProvider<VpnStateNotifier, VpnState>(
  VpnStateNotifier.new,
);

typedef _LiveSession = ({
  TunnelSessionRequest request,
  LocalPortPlan? ports,
  ({String username, String password}) creds,
  String serverId,
  bool namesCheck,
  bool resolvesTargets,
});

typedef _SessionGenInput = ({
  bool mihomoPicked,
  String runConfig,
  String serverConfig,
  String? pinnedExitTag,
  AppSettings settings,
  String serverIp,
  bool proxyModeNoAuth,
  String socksUser,
  String socksPass,
  int? apiPort,
  String apiSecret,
  MihomoTunOptions? mihomoTun,
  AppRoutingMode routingMode,
  List<String> processNames,
  String appProcessName,
  RuleListDomains ruleLists,
  List<RouteServerOutbound> routeServers,
  List<RouteAppRules> appRoutes,
  OwnerGuard ownerGuard,
  GeoAssetIndex? clashGeoIndex,
  GeoAssetIndex? customGeoIndex,
  bool nativeTunInbound,
  bool nativeTunIpv6,
  DesktopTunOptions? desktopTun,
  bool resolveTargets,
  List<int>? releaseKey,
});

({AppSettings listedSettings, String? mihomoConfig, String xrayConfig})
_generateSessionConfigsSync(_SessionGenInput input) {
  Socks5Credentials().init(input.socksUser, input.socksPass);
  if (input.mihomoPicked) {
    final mihomoConfig = MihomoConfigGen.generate(
      input.runConfig,
      input.settings,
      socksPort: input.settings.localPort,
      // Dart HttpClient не умеет SOCKS, а пакет приложения исключён из TUN, так что http-порт нужен и тут
      httpPort: input.settings.httpPort,
      resolvedServerIp: input.serverIp,
      localInboundsNoAuth: input.proxyModeNoAuth,
      apiPort: input.apiPort,
      apiSecret: input.apiSecret,
      tun: input.mihomoTun,
      routingMode: input.routingMode,
      managedProcessNames: switch (input.routingMode) {
        AppRoutingMode.onlySelected ||
        AppRoutingMode.allExceptSelected => input.processNames,
        AppRoutingMode.allProxy => const <String>[],
      },
      appProcessName: input.appProcessName,
      ruleLists: input.ruleLists,
      routeServers: input.routeServers,
      appRoutes: input.appRoutes,
      ownerGuard: input.ownerGuard,
      geoIndex: input.clashGeoIndex,
      releaseKey: input.releaseKey,
    );
    return (
      listedSettings: input.settings,
      mihomoConfig: mihomoConfig,
      xrayConfig: '',
    );
  }
  final listedSettings = input.ruleLists.expand(input.settings);
  final xrayConfig = ConfigGeneratorV2.generateConfig(
    input.serverConfig,
    listedSettings,
    resolvedServerIp: input.serverIp,
    localInboundsNoAuth: input.proxyModeNoAuth,
    geoIndex: input.customGeoIndex,
    nativeTunInbound: input.nativeTunInbound,
    nativeTunIpv6: input.nativeTunIpv6,
    desktopTun: input.desktopTun,
    routeServers: input.routeServers,
    appRoutes: input.appRoutes,
    ownerGuard: input.ownerGuard,
    resolveTargets: input.resolveTargets,
    releaseKey: input.releaseKey,
    pinnedExitTag: input.pinnedExitTag,
  );
  return (
    listedSettings: listedSettings,
    mihomoConfig: null,
    xrayConfig: xrayConfig,
  );
}

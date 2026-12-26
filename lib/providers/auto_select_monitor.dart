part of 'providers.dart';

typedef _AutoTarget = ({ServerItem server, String subId, String ownerId});

class _AutoSelectMonitor {
  _AutoSelectMonitor({
    required Ref Function() ref,
    required VpnState? Function() vpnState,
    required Future<void> Function() reconnect,
    required DateTime Function() now,
    required HostPlatform Function() platform,
    required Future<int?> Function() dialFailures,
  }) : _readRef = ref,
       _readVpnState = vpnState,
       _reconnect = reconnect,
       _now = now,
       _platform = platform,
       _dialFailures = dialFailures;

  // ref спрашиваем у уведомителя каждый раз: Riverpod 3 создаёт новый на каждой сборке, а уведомитель остаётся прежним
  final Ref Function() _readRef;
  final VpnState? Function() _readVpnState;
  final Future<void> Function() _reconnect;
  final DateTime Function() _now;
  final HostPlatform Function() _platform;
  final Future<int?> Function() _dialFailures;

  bool get _isAndroid => _platform().isAndroid;

  Ref get ref => _readRef();

  VpnState? get _vpnState => _readVpnState();

  Timer? _probeTimer;
  Duration? _probeTimerEvery;
  Timer? _listenTimer;
  AutoSelectPace _pace = AutoSelectPace.normal;
  bool _foreground = true;
  int _generation = 0;
  DateTime? _lastHealthCheck;
  int _seenReceived = 0;
  int _seenSent = 0;
  int? _seenFailures;
  SilenceStreak _silence = const SilenceStreak();
  ({int down, int up})? _counters;
  final _switches = <DateTime>[];
  DateTime? _quietUntil;
  DateTime? _dialQuietUntil;
  DateTime? _ignoreRxUntil;
  DateTime? _wokeTrafficAt;
  bool _dialFailedInQuiet = false;
  bool _trafficWakeFailed = false;
  bool _sawRxWhileDead = false;
  int _savedDeadRounds = 0;
  String? _lastTargetServerId;
  bool _busy = false;

  Timer? _recheckTimer;
  DateTime? _recheckAt;
  NeighbourHomePace _homePace = const NeighbourHomePace();
  int? _recheckSeenBytes;
  SubscriptionOutage _outage = const SubscriptionOutage();
  int _deadRounds = 0;
  int? _networkMark;
  String? _currentNetTag;
  String? _searchServerId;
  final _checkedBackups = <String>{};

  void setPace(AutoSelectPace pace) {
    if (_pace == pace) return;
    _pace = pace;
    if (_probeTimer != null && _probeTimerEvery != pace.probeEvery) {
      _probeTimer?.cancel();
      _probeTimerEvery = pace.probeEvery;
      _probeTimer = Timer.periodic(
        pace.probeEvery,
        (_) => unawaited(probe()),
      );
    }
    final quietUntil = _quietUntil;
    if (_deadRounds == 0 && quietUntil != null) {
      final cap = _now().add(pace.quietAfterCheck);
      if (quietUntil.isAfter(cap)) _quietUntil = cap;
    }
  }

  void start({required bool foreground}) {
    _foreground = foreground;
    _lastHealthCheck ??= _now();
    if (_probeTimer == null || _probeTimerEvery != _pace.probeEvery) {
      _probeTimer?.cancel();
      _probeTimerEvery = _pace.probeEvery;
      _probeTimer = Timer.periodic(
        _pace.probeEvery,
        (_) => unawaited(probe()),
      );
    }
    if (!foreground) {
      _stopForegroundTimers();
      return;
    }
    _listenTimer ??= Timer.periodic(
      AutoSelectWatchdog.listenEvery,
      (_) => unawaited(listenOnce()),
    );
    _recheckTimer ??= Timer.periodic(
      NeighbourHomePace.every,
      (_) => unawaited(recheckTick()),
    );
  }

  void stop() {
    if (_probeTimer != null) _generation++;
    _probeTimer?.cancel();
    _probeTimer = null;
    _probeTimerEvery = null;
    _lastHealthCheck = null;
    _seenReceived = 0;
    _seenSent = 0;
    _seenFailures = null;
    _silence = const SilenceStreak();
    _counters = null;
    _quietUntil = null;
    _dialQuietUntil = null;
    _ignoreRxUntil = null;
    _wokeTrafficAt = null;
    _dialFailedInQuiet = false;
    _trafficWakeFailed = false;
    _sawRxWhileDead = false;
    _savedDeadRounds = 0;
    _lastTargetServerId = null;
    _recheckAt = null;
    _recheckSeenBytes = null;
    _homePace = const NeighbourHomePace();
    _outage = const SubscriptionOutage();
    _deadRounds = 0;
    _networkMark = null;
    _currentNetTag = null;
    _searchServerId = null;
    _checkedBackups.clear();
    _stopForegroundTimers();
  }

  void _syncTargetServer(String? id) {
    if (id == _lastTargetServerId) return;
    if (_lastTargetServerId != null && id != null) {
      _seenFailures = null;
      _silence = const SilenceStreak();
      _counters = null;
      _quietUntil = null;
      _dialQuietUntil = null;
      _ignoreRxUntil = null;
      _wokeTrafficAt = null;
      _dialFailedInQuiet = false;
      _trafficWakeFailed = false;
      _sawRxWhileDead = false;
      _savedDeadRounds = 0;
      _deadRounds = 0;
      _networkMark = null;
    }
    _lastTargetServerId = id;
  }

  void _stopForegroundTimers() {
    if (_listenTimer != null) {
      _seenFailures = null;
      _silence = const SilenceStreak();
      _counters = null;
      _dialFailedInQuiet = false;
    }
    _listenTimer?.cancel();
    _listenTimer = null;
    _recheckTimer?.cancel();
    _recheckTimer = null;
  }

  Future<void> clearUnusedHome() async {
    await _clearUnusedHome(await AutoSelectHomeStore.load());
  }

  Future<void> _clearUnusedHome(AutoSelectHome? home) async {
    if (home == null || !ref.mounted) return;
    final subs =
        ref.read(subscriptionsProvider).value ?? const <Subscription>[];
    if (!subs.any((s) => s.id == home.subscriptionId && s.autoSelect)) {
      await AutoSelectHomeStore.save(null);
    }
  }

  Future<_AutoTarget?> _target() async {
    if (!ref.mounted || _vpnState?.status != VpnStatus.connected) return null;
    final server = ref.read(serversProvider).activeServer;
    final subId = server?.subscriptionId;
    if (server == null || subId == null) return null;
    final subs =
        ref.read(subscriptionsProvider).value ?? const <Subscription>[];
    final own = subs.where((s) => s.id == subId).firstOrNull;
    if (own != null && own.autoSelect) {
      return (server: server, subId: subId, ownerId: subId);
    }
    final owner = subs.where((s) => s.autoSelect).firstOrNull;
    if (owner == null) return null;
    // в соседней подписке ведём только сервер, куда увёз сам автовыбор: выбранный из трея или горячей клавишей не наш
    final home = await AutoSelectHomeStore.load();
    if (!ref.mounted ||
        home == null ||
        home.subscriptionId != owner.id ||
        home.pickedId != server.id ||
        !_family(owner.id).contains(subId)) {
      return null;
    }
    return (server: server, subId: subId, ownerId: owner.id);
  }

  bool _validRound(int generation) => ref.mounted && generation == _generation;

  Future<bool> _stillCurrent(_AutoTarget target, int generation) async {
    if (!_validRound(generation)) return false;
    final current = await _target();
    return _validRound(generation) &&
        current?.server.id == target.server.id &&
        current?.ownerId == target.ownerId;
  }

  bool _selectionUnchanged(
    _AutoTarget target,
    int generation,
    String serverId,
  ) =>
      _validRound(generation) &&
      _vpnState?.status == VpnStatus.connected &&
      ref.read(serversProvider).activeServerId == serverId &&
      (ref
              .read(subscriptionsProvider)
              .value
              ?.any((s) => s.id == target.ownerId && s.autoSelect) ??
          false);

  Future<void> _run(Future<void> Function(int generation) action) async {
    if (_busy || _probeTimer == null) return;
    _busy = true;
    try {
      await action(_generation);
    } catch (e, st) {
      AppLogger.instance.debug(
        'Auto select check failed',
        error: e,
        stackTrace: st,
      );
    } finally {
      _busy = false;
    }
  }

  List<String> _family(String ownerId) {
    final subs =
        ref.read(subscriptionsProvider).value ?? const <Subscription>[];
    return [
      ownerId,
      ...AutoServerSelect.neighbourSubscriptions(
        [for (final s in subs) s.id],
        ownerId: ownerId,
        withServers: {
          for (final s in ref.read(serversProvider).servers) ?s.subscriptionId,
        },
      ),
    ];
  }

  int _limit(_AutoTarget target) => _outage.suspects(target.subId)
      ? AutoSelectWatchdog.suspectLimit
      : AutoSelectWatchdog.candidateLimit;

  int _score(String id, int latencyMs) => AutoServerSelect.switchScore(
    ref.read(serversProvider).servers.where((s) => s.id == id).firstOrNull,
    latencyMs,
    _now(),
    currentNetwork: _currentNetTag,
  );

  void _setNetTag(String? next) {
    if (next == _currentNetTag) return;
    _currentNetTag = next;
    _checkedBackups.clear();
  }

  ServerItem? _eligibleServer(ServersState state, String id) {
    final server = state.byId[id];
    if (server == null ||
        (server.autoSkip && !AutoServerSelect.canPick(state.servers, id))) {
      return null;
    }
    return server;
  }

  Iterable<ServerLatency> _eligibleResults(
    String currentId,
    Iterable<ServerLatency> results,
  ) {
    final state = ref.read(serversProvider);
    return results.where(
      (r) => r.id == currentId || _eligibleServer(state, r.id) != null,
    );
  }

  // Android знает, есть ли под туннелем сеть вообще: без неё замер только жжёт батарею
  Future<bool> _offline() async {
    final net = await VpnNativeBridge.physicalNetworks();
    if (net == null || net.count > 0) return false;
    AppLogger.instance.info(
      'Auto select: no network under the tunnel, not measuring',
    );
    _rest(net.changes);
    return true;
  }

  void _rest(int? networkMark) {
    _deadRounds++;
    _networkMark = networkMark;
    final until = _now().add(_pace.quietAfterRound(deadRounds: _deadRounds));
    _quietUntil = until;
    _dialQuietUntil = until;
    _dialFailedInQuiet = false;
  }

  // паузу мёртвой зоны кончает и новая сеть, а не только таймер
  Future<bool> _quiet() => _stillQuiet(_quietUntil);

  Future<bool> _dialQuiet() => _stillQuiet(_dialQuietUntil);

  Future<bool> _stillQuiet(DateTime? until) async {
    if (until == null || !_now().isBefore(until)) return false;
    final mark = _networkMark;
    if (_deadRounds == 0 || mark == null) return true;
    final net = await VpnNativeBridge.physicalNetworks();
    if (net == null || net.count == 0 || net.changes == mark) return true;
    AppLogger.instance.info(
      'Auto select: the network changed, checking right away',
    );
    NetworkTagService.invalidate();
    _quietUntil = null;
    _dialQuietUntil = null;
    _wokeTrafficAt = null;
    _dialFailedInQuiet = false;
    _trafficWakeFailed = false;
    _sawRxWhileDead = false;
    _savedDeadRounds = 0;
    _deadRounds = 0;
    _networkMark = null;
    return false;
  }

  _AutoSelectMeasure _startMeasure(
    ServerItem current,
    String subId, {
    int limit = AutoSelectWatchdog.candidateLimit,
    Set<String> include = const {},
    bool recovery = false,
  }) {
    final servers = ref.read(serversProvider).servers;
    if (_searchServerId != current.id) {
      _searchServerId = current.id;
      _checkedBackups.clear();
    }
    List<ServerItem> candidates(Set<String> skip) =>
        AutoServerSelect.candidatesToMeasure(
          servers,
          subscriptionId: subId,
          current: current,
          limit: limit,
          include: include,
          skip: skip,
          currentNetwork: _currentNetTag,
        );

    var batch = candidates(recovery ? _checkedBackups : const {});
    if (recovery && batch.length == 1 && _checkedBackups.isNotEmpty) {
      _checkedBackups.clear();
      batch = candidates(const {});
    }
    return _measure(batch);
  }

  Future<void> _record(List<PingResult> results, {String? network}) =>
      ref.read(serversProvider.notifier).updatePingResults({
        for (final r in results)
          r.serverId: (
            pingMs: r.success ? r.latencyMs : null,
            lastPingType: PingService.pingTypeToStored(r.pingType),
          ),
      }, network: network);

  _AutoSelectMeasure _measure(List<ServerItem> servers, {bool record = true}) {
    final generation = _generation;
    final measure = _AutoSelectMeasure();
    ServerLatency entry(PingResult r) =>
        (id: r.serverId, success: r.success, latencyMs: r.latencyMs);
    measure.done = () async {
      try {
        final netTag = record
            ? await NetworkTagService.current(forceRefresh: true)
            : null;
        if (!_validRound(generation)) return;
        final storage = ref.read(storageProvider);
        final settings = await storage.getSettings();
        if (!_validRound(generation)) return;
        final activeProxyPort = _vpnState?.status == VpnStatus.connected
            ? (ActiveLocalPorts().httpPort ?? settings.httpPort)
            : null;
        final results = await PingService.pingUrlBatch(
          servers,
          settings,
          testUrl: PingTestConfig.resolveTestUrl(settings),
          timeoutSeconds: AutoSelectPace.fromSettings(
            settings,
          ).judgeTimeoutSeconds,
          localHttpProxyPort: activeProxyPort,
          onResult: (r) => measure.add(entry(r)),
          templateServers: templateServerIds(
            servers,
            settings,
            storage.getClashTemplate,
          ),
        );
        for (final r in results) {
          measure.results[r.serverId] = entry(r);
        }
        measure.pings = results;
        if (!record || !_validRound(generation)) return;
        final afterTag = await NetworkTagService.current(forceRefresh: true);
        if (!_validRound(generation)) return;
        final handedOver =
            netTag != null && afterTag != null && netTag != afterTag;
        final currentProxyPort = _vpnState?.status == VpnStatus.connected
            ? (ActiveLocalPorts().httpPort ?? settings.httpPort)
            : null;
        unawaited(
          ref
              .read(serversProvider.notifier)
              .refreshIpv6Exits(results, localHttpProxyPort: currentProxyPort),
        );
        if (!handedOver &&
            AutoServerSelect.worthRecording(measure.results.values)) {
          unawaited(_record(results, network: afterTag ?? netTag));
        }
      } catch (e, st) {
        AppLogger.instance.debug(
          'Auto select measure failed',
          error: e,
          stackTrace: st,
        );
      } finally {
        measure.finish();
      }
    }();
    return measure;
  }

  // замер только после вызова судьи: трафик замера считается ответом сервера и сбивает счёт тишины
  Future<void> listenOnce() => _run(_listen);

  Future<void> _listen(int generation) async {
    if (!_foreground) return;
    final target = await _target();
    if (target == null) {
      _syncTargetServer(null);
      _seenFailures = null;
      _silence = const SilenceStreak();
      _counters = null;
      _outage = const SubscriptionOutage();
      _deadRounds = 0;
      _savedDeadRounds = 0;
      _dialQuietUntil = null;
      _ignoreRxUntil = null;
      _wokeTrafficAt = null;
      _dialFailedInQuiet = false;
      _trafficWakeFailed = false;
      _sawRxWhileDead = false;
      return;
    }
    _syncTargetServer(target.server.id);
    if (_wokeTrafficAt != null &&
        !_now().isBefore(_wokeTrafficAt!.add(_pace.quietAfterCheck))) {
      _wokeTrafficAt = null;
      _savedDeadRounds = 0;
    }
    final quietUntil = _quietUntil;
    final deadZone = _deadRounds > 0;
    if (!deadZone && quietUntil != null && _now().isBefore(quietUntil)) {
      return;
    }

    final second = await _second();
    if (!_validRound(generation)) return;
    final failures = await _dialFailures();
    if (!_validRound(generation)) return;
    var newFailures = 0;
    if (failures != null) {
      final previous = _seenFailures;
      _seenFailures = failures;
      // первое чтение только точка отсчёта: счётчик копится с запуска процесса
      if (previous != null) newFailures = failures - previous;
    }
    final rxReady = _ignoreRxUntil == null || !_now().isBefore(_ignoreRxUntil!);
    final gotRx = rxReady && (second?.received ?? 0) > 0;
    if (deadZone && gotRx) _sawRxWhileDead = true;
    if (newFailures > 0) {
      _dialFailedInQuiet = true;
    } else if (deadZone &&
        !_dialFailedInQuiet &&
        !_trafficWakeFailed &&
        gotRx) {
      // один шанс проверить оживление: при белых списках прямой трафик идёт и на мёртвом прокси
      _savedDeadRounds = _deadRounds;
      _wokeTrafficAt = _now();
      _deadRounds = 0;
      _networkMark = null;
      _quietUntil = null;
      _dialQuietUntil = null;
    }
    if (second != null) {
      _silence = _silence.next(sent: second.sent, received: second.received);
    }

    final stalled =
        !(await _quiet()) &&
        _pace.trafficStalled(_silence.silent, desktop: !_isAndroid);
    final failed =
        AutoSelectWatchdog.dialFailuresSuggestDeadServer(newFailures) &&
        !(await _dialQuiet());
    if (!stalled && !failed) {
      return;
    }
    if (await _offline()) return;
    _setNetTag(await NetworkTagService.current(forceRefresh: true));
    if (!await _stillCurrent(target, generation)) return;
    await _decide(
      target,
      _startMeasure(
        target.server,
        target.subId,
        limit: _limit(target),
        recovery: true,
      ),
      generation,
      reason: stalled
          ? 'nothing came back for ${_silence.silent} s'
          : '$newFailures failed dial(s) in the core log',
    );
  }

  Future<({int sent, int received})?> _second() async {
    final engine = ref.read(vpnEngineProvider);
    final ({int down, int up})? counters;
    if (_isAndroid) {
      final now = await engine.getCurrentState();
      if (now.totalDownload == null && now.totalUpload == null) {
        return (sent: now.uploadSpeed ?? 0, received: now.downloadSpeed ?? 0);
      }
      counters = (down: now.totalDownload ?? 0, up: now.totalUpload ?? 0);
    } else {
      counters = await engine.sessionTrafficCounters();
    }
    final previous = _counters;
    _counters = counters;
    if (counters == null || previous == null) return null;
    if (counters.up < previous.up || counters.down < previous.down) return null;
    return (
      sent: counters.up - previous.up,
      received: counters.down - previous.down,
    );
  }

  Future<void> probe() => _run(_probe);

  Future<void> _probe(int generation) async {
    final target = await _target();
    if (target == null) {
      _syncTargetServer(null);
      return;
    }
    _syncTargetServer(target.server.id);
    final received = _vpnState?.totalDownload ?? 0;
    final sent = _vpnState?.totalUpload ?? 0;
    // меньше прошлого бывает только у новой сессии, раньше такой сброс будил судью зря
    final newSession = received < _seenReceived || sent < _seenSent;
    final moved = newSession || received > _seenReceived;
    final wentOut = !newSession && sent > _seenSent;
    _seenReceived = received;
    _seenSent = sent;
    if (await _quiet()) return;
    final trafficStalled =
        _foreground &&
        AutoSelectWatchdog.shouldProbe(
          connected: true,
          autoSelectOn: true,
          trafficMoved: moved,
          trafficSent: wentOut,
        );
    final lastHealthCheck = _lastHealthCheck;
    final healthDue =
        lastHealthCheck != null &&
        _now().difference(lastHealthCheck) >=
            AutoSelectWatchdog.healthCheckEvery;
    if (!trafficStalled && !healthDue) return;
    if (await _offline()) return;
    if (!await _stillCurrent(target, generation)) return;
    if (!trafficStalled) {
      _lastHealthCheck = _now();
      final current = _measure([target.server], record: false);
      await current.done;
      if (!await _stillCurrent(target, generation)) return;
      final answered = current.results[target.server.id]?.success;
      if (answered != false) {
        if (answered == true) {
          _checkedBackups.clear();
          _deadRounds = 0;
          _savedDeadRounds = 0;
          _wokeTrafficAt = null;
          _trafficWakeFailed = false;
        }
        return;
      }
    }
    _setNetTag(await NetworkTagService.current(forceRefresh: true));
    if (!await _stillCurrent(target, generation)) return;
    await _decide(
      target,
      _startMeasure(
        target.server,
        target.subId,
        limit: _limit(target),
        recovery: true,
      ),
      generation,
      reason: trafficStalled
          ? 'nothing received for ${_pace.probeEvery.inSeconds} s'
          : 'the periodic check did not get a response',
    );
  }

  Future<void> _decide(
    _AutoTarget target,
    _AutoSelectMeasure measure,
    int generation, {
    required String reason,
  }) async {
    _lastHealthCheck = _now();
    final server = target.server;
    var switched = false;
    var dead = false;
    AppLogger.instance.info(
      'Auto select: checking ${server.displayName} — $reason',
    );
    try {
      var verdict = AutoServerSelect.judge(
        currentId: server.id,
        results: _eligibleResults(server.id, measure.results.values),
        batchComplete: measure.complete,
        score: _score,
      );
      while (!verdict.decided) {
        await measure.changed;
        if (!_validRound(generation)) return;
        verdict = AutoServerSelect.judge(
          currentId: server.id,
          results: _eligibleResults(server.id, measure.results.values),
          batchComplete: measure.complete,
          score: _score,
        );
      }
      if (!await _stillCurrent(target, generation)) return;
      var nextId = verdict.nextId;
      if (nextId == null) {
        if (measure.results[server.id]?.success == true) {
          _checkedBackups.clear();
          _outage = const SubscriptionOutage();
          AppLogger.instance.info(
            'Auto select: ${server.displayName} answered, staying',
          );
          return;
        }
        if (measure.results[server.id]?.success == false) {
          _checkedBackups.addAll(
            measure.results.keys.where((id) => id != server.id),
          );
        }
        final across = await _across(target, measure, generation);
        dead = !across.answered;
        nextId = across.nextId;
        if (nextId == null) return;
      } else {
        _outage = const SubscriptionOutage();
      }
      if (!await _stillCurrent(target, generation)) return;

      final now = _now();
      _switches.removeWhere(
        (t) => now.difference(t) >= AutoSelectWatchdog.switchWindow,
      );
      if (!AutoSelectWatchdog.switchAllowed(_switches, now)) {
        AppLogger.instance.warn(
          'Auto select: ${AutoSelectWatchdog.maxSwitchesPerWindow} switches '
          'in ${AutoSelectWatchdog.switchWindow.inMinutes} min already, '
          'leaving ${server.displayName} alone for now',
        );
        return;
      }
      final previous = await AutoSelectHomeStore.load();
      if (!await _stillCurrent(target, generation) ||
          _eligibleServer(ref.read(serversProvider), nextId) == null) {
        return;
      }
      await AutoSelectHomeStore.save(
        target.subId == target.ownerId
            ? AutoSelectHome.afterFailover(
                previous,
                subscriptionId: target.ownerId,
                fromId: server.id,
                toId: nextId,
              )
            : AutoSelectHome.afterNeighbourFailover(
                previous,
                subscriptionId: target.ownerId,
                fromId: server.id,
                toId: nextId,
              ),
      );
      if (!_selectionUnchanged(target, generation, server.id)) {
        await AutoSelectHomeStore.save(previous);
        return;
      }
      final next = _eligibleServer(ref.read(serversProvider), nextId);
      if (next == null) {
        await AutoSelectHomeStore.save(previous);
        return;
      }
      AppLogger.instance.info(
        'Auto select: ${server.displayName} did not answer, '
        '${next.displayName} did — switching',
      );
      switched = true;
      _switches.add(now);
      _lastTargetServerId = next.id;
      try {
        await ref.read(serversProvider.notifier).setActive(next);
      } catch (e, st) {
        AppLogger.instance.warn(
          'Auto select: active server not persisted',
          error: e,
          stackTrace: st,
        );
      }
      if (_selectionUnchanged(target, generation, next.id)) {
        await _reconnect();
      }
    } catch (e, st) {
      AppLogger.instance.debug(
        'Auto select decision failed',
        error: e,
        stackTrace: st,
      );
    } finally {
      // после переезда считаем заново: само переподключение даёт отказы и тихие секунды
      _seenFailures = null;
      _silence = const SilenceStreak();
      _counters = null;
      _ignoreRxUntil = _isAndroid
          ? _now().add(const Duration(seconds: 2))
          : null;
      if (switched) _outage = const SubscriptionOutage();
      if (dead) {
        if (_wokeTrafficAt != null &&
            _now().isBefore(_wokeTrafficAt!.add(_pace.quietAfterCheck))) {
          _deadRounds = _savedDeadRounds;
          _trafficWakeFailed = true;
        } else if (_sawRxWhileDead) {
          _trafficWakeFailed = true;
        }
        _sawRxWhileDead = false;
        _wokeTrafficAt = null;
        _savedDeadRounds = 0;
        _rest((await VpnNativeBridge.physicalNetworks())?.changes);
      } else {
        _deadRounds = 0;
        _savedDeadRounds = 0;
        _dialQuietUntil = null;
        _wokeTrafficAt = null;
        _dialFailedInQuiet = false;
        _trafficWakeFailed = false;
        _sawRxWhileDead = false;
        // подписка под подозрением, а сеть жива: второй раунд нужен скоро, пользователь сидит без связи
        final soon = switched || _outage.suspects(target.subId);
        _quietUntil = _now().add(
          soon ? AutoSelectWatchdog.quietAfterSwitch : _pace.quietAfterCheck,
        );
      }
    }
  }

  // вся своя подписка молчит, и соседние по экрану служат контролем; если молчат и они, виновата сеть, а не серверы
  Future<({String? nextId, bool answered})> _across(
    _AutoTarget target,
    _AutoSelectMeasure own,
    int generation,
  ) async {
    final server = target.server;
    if (!own.results.containsKey(server.id)) {
      return (nextId: null, answered: true);
    }
    final controls = AutoServerSelect.controls(
      ref.read(serversProvider).servers,
      subscriptionIds: [
        for (final id in _family(target.ownerId))
          if (id != target.subId) id,
      ],
      perSubscription: AutoSelectWatchdog.controlsPerSubscription,
      skip: own.results.keys.toSet(),
      currentNetwork: _currentNetTag,
    );
    if (controls.isEmpty) {
      AppLogger.instance.info(
        'Auto select: nobody answered, staying on ${server.displayName}',
      );
      return (nextId: null, answered: false);
    }
    AppLogger.instance.info(
      'Auto select: nobody in the subscription answered, '
      'asking ${controls.length} servers of the neighbouring ones',
    );
    final control = _measure(controls);
    await control.done;
    if (!await _stillCurrent(target, generation)) {
      return (nextId: null, answered: true);
    }
    final results = _eligibleResults(server.id, control.results.values);
    final answered = AutoServerSelect.worthRecording(results);
    _outage = _outage.afterRound(
      subscriptionId: target.subId,
      ownAnswered: false,
      othersAnswered: answered,
      now: _now(),
    );
    if (!answered) {
      AppLogger.instance.info(
        'Auto select: the neighbours are silent too, it is the network; '
        'staying on ${server.displayName}',
      );
      return (nextId: null, answered: false);
    }
    // сеть жива, поэтому отказы своей подписки настоящие, если сеть за время замера не сменилась
    final afterControlNet = await NetworkTagService.current(forceRefresh: true);
    if (!await _stillCurrent(target, generation)) {
      return (nextId: null, answered: true);
    }
    final controlHandedOver =
        _currentNetTag != null &&
        afterControlNet != null &&
        _currentNetTag != afterControlNet;
    if (!controlHandedOver) {
      unawaited(_record(own.pings, network: afterControlNet ?? _currentNetTag));
    }
    if (!_outage.shouldJump) {
      AppLogger.instance.info(
        'Auto select: the subscription is silent while a neighbour answers '
        '(${_outage.rounds} of ${SubscriptionOutage.roundsBeforeJump}), '
        'staying on ${server.displayName} for now',
      );
      return (nextId: null, answered: true);
    }
    final verdict = AutoServerSelect.judge(
      currentId: server.id,
      results: [(id: server.id, success: false, latencyMs: null), ...results],
      batchComplete: true,
      score: _score,
    );
    AppLogger.instance.info(
      'Auto select: the subscription stayed silent '
      '${_outage.rounds} rounds while a neighbour answered, moving there',
    );
    return (nextId: verdict.nextId, answered: true);
  }

  // один таймер на обе: два одновременных накладывали бы замеры каждые 5 минут
  Future<void> recheckTick() => _run(_recheckTick);

  Future<void> _recheckTick(int generation) async {
    if (!_foreground) return;
    final now = _now();
    final last = _recheckAt ??= now;
    final scheduled =
        now.difference(last) >=
        AutoSelectWatchdog.recheckEvery - NeighbourHomePace.every ~/ 2;
    if (scheduled) _recheckAt = now;
    await _recheck(generation, homeOnly: !scheduled);
  }

  Future<void> _recheck(int generation, {required bool homeOnly}) async {
    final target = await _target();
    var home = await AutoSelectHomeStore.load();
    if (!_validRound(generation)) return;
    if (target == null) {
      await _clearUnusedHome(home);
      _recheckSeenBytes = null;
      _homePace = const NeighbourHomePace();
      return;
    }
    _setNetTag(await NetworkTagService.current(forceRefresh: true));
    if (!_validRound(generation)) return;
    final away = target.subId != target.ownerId;
    String? homeId;
    if (home != null) {
      home = home.stillWaiting(
        activeId: target.server.id,
        autoSubscriptionId: target.ownerId,
      );
      if (home != null) {
        final servers = ref.read(serversProvider).servers;
        if (AutoServerSelect.canPick(servers, home.homeId)) {
          homeId = home.homeId;
        } else if (away) {
          homeId = AutoServerSelect.pick(
            servers,
            subscriptionId: target.ownerId,
            currentNetwork: _currentNetTag,
            now: _now(),
          )?.id;
          if (homeId != null) {
            home = home.withReturnTarget(homeId);
            _homePace = const NeighbourHomePace();
            await AutoSelectHomeStore.save(home);
          } else if (home.aliveStreak > 0) {
            home = home.afterCheck(homeAnswered: false);
            await AutoSelectHomeStore.save(home);
          }
        } else {
          home = null;
        }
      }
      if (home == null) await AutoSelectHomeStore.save(null);
    }
    if (!away) _homePace = const NeighbourHomePace();
    if (homeOnly && (!away || homeId == null || !_homePace.due(_now()))) {
      return;
    }

    final bytes = await _totalBytes();
    final seen = _recheckSeenBytes;
    _recheckSeenBytes = bytes;
    if (bytes != null && (seen == null || bytes <= seen)) return;

    final quietUntil = _quietUntil;
    if (quietUntil != null && _now().isBefore(quietUntil)) return;
    if (!await _stillCurrent(target, generation)) return;

    final measure = _startMeasure(
      target.server,
      target.subId,
      limit: homeOnly
          ? NeighbourHomePace.measureLimit
          : AutoSelectWatchdog.recheckLimit,
      include: {?homeId},
    );
    await _decide(
      target,
      measure,
      generation,
      reason: homeOnly ? 'checking the own subscription' : 'scheduled check',
    );
    if (home == null || homeId == null) return;

    await measure.done;
    if (!await _stillCurrent(target, generation)) return;
    final homeResult = measure.results[homeId];
    final homeLatency = homeResult?.latencyMs;
    final currentLatency = measure.results[target.server.id]?.latencyMs;
    final homeReady =
        homeResult?.success == true &&
        _eligibleServer(ref.read(serversProvider), homeId) != null &&
        (away ||
            (homeLatency != null &&
                currentLatency != null &&
                homeLatency <= currentLatency));
    if (homeOnly) {
      _homePace = _homePace.afterCheck(homeAnswered: homeReady, now: _now());
      if (_homePace.pausedUntil != null) {
        AppLogger.instance.info(
          'Auto select: the own subscription did not answer '
          '${NeighbourHomePace.missesBeforePause} checks in a row, '
          'next tries in ${NeighbourHomePace.pause.inMinutes} min',
        );
      }
    }
    home = home.afterCheck(homeAnswered: homeReady);
    if (!home.shouldReturn) {
      await AutoSelectHomeStore.save(home);
      return;
    }
    await _returnHome(target, home, generation);
  }

  Future<void> _returnHome(
    _AutoTarget target,
    AutoSelectHome home,
    int generation,
  ) async {
    final now = _now();
    _switches.removeWhere(
      (t) => now.difference(t) >= AutoSelectWatchdog.switchWindow,
    );
    if (!AutoSelectWatchdog.switchAllowed(_switches, now)) {
      await AutoSelectHomeStore.save(home);
      return;
    }
    if (!_selectionUnchanged(target, generation, target.server.id)) return;
    await AutoSelectHomeStore.save(null);
    if (!_selectionUnchanged(target, generation, target.server.id)) {
      await AutoSelectHomeStore.save(home);
      return;
    }
    final back = _eligibleServer(ref.read(serversProvider), home.homeId);
    if (back == null) {
      await AutoSelectHomeStore.save(home.afterCheck(homeAnswered: false));
      return;
    }
    AppLogger.instance.info(
      'Auto select: ${back.displayName} answered ${home.aliveStreak} checks '
      'in a row — returning from ${target.server.displayName}',
    );
    _switches.add(now);
    _lastTargetServerId = back.id;
    try {
      try {
        await ref.read(serversProvider.notifier).setActive(back);
      } catch (e, st) {
        AppLogger.instance.warn(
          'Auto select: home server not persisted',
          error: e,
          stackTrace: st,
        );
      }
      if (_selectionUnchanged(target, generation, back.id)) {
        await _reconnect();
      }
    } catch (e, st) {
      AppLogger.instance.debug(
        'Auto select return failed',
        error: e,
        stackTrace: st,
      );
    } finally {
      _seenFailures = null;
      _silence = const SilenceStreak();
      _counters = null;
      _quietUntil = _now().add(AutoSelectWatchdog.quietAfterSwitch);
    }
  }

  Future<int?> _totalBytes() async {
    final engine = ref.read(vpnEngineProvider);
    try {
      if (_isAndroid) {
        final now = await engine.getCurrentState();
        final down = now.totalDownload;
        final up = now.totalUpload;
        if (down == null && up == null) return null;
        return (down ?? 0) + (up ?? 0);
      }
      final counters = await engine.sessionTrafficCounters();
      return counters == null ? null : counters.down + counters.up;
    } catch (_) {
      return null;
    }
  }
}

class _AutoSelectMeasure {
  final results = <String, ServerLatency>{};
  List<PingResult> pings = const [];
  bool complete = false;
  Future<void> done = Future<void>.value();
  var _changed = Completer<void>();

  Future<void> get changed => complete ? Future<void>.value() : _changed.future;

  void add(ServerLatency result) {
    results[result.id] = result;
    _signal();
  }

  void finish() {
    complete = true;
    _signal();
  }

  void _signal() {
    final fired = _changed;
    _changed = Completer<void>();
    fired.complete();
  }
}

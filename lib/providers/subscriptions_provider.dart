part of 'providers.dart';

class SubscriptionsNotifier extends AsyncNotifier<List<Subscription>> {
  static final bool _isTest = Platform.environment.containsKey('FLUTTER_TEST');
  static final bool _isDesktop =
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  Timer? _syncTimer;
  Timer? _resumeTimer;
  bool _autoUpdateRunning = false;
  DateTime _lastAutoUpdateCheck = DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> _handleResumeSync({int attempt = 0}) async {
    if (!ref.mounted) return;
    if (_isDesktop && !_isTest && !ref.read(desktopUiVisibleProvider)) return;
    if (Platform.isAndroid && attempt == 0) {
      await _syncSubscriptionsFromStorage();
      if (!ref.mounted) return;
    }
    final vpnStatus = ref.read(vpnStateProvider).value?.status;
    if (vpnStatus == VpnStatus.connecting ||
        vpnStatus == VpnStatus.disconnecting) {
      if (!_isTest && attempt < 5) {
        _resumeTimer?.cancel();
        _resumeTimer = Timer(const Duration(seconds: 2), () {
          _resumeTimer = null;
          unawaited(_handleResumeSync(attempt: attempt + 1));
        });
      }
      return;
    }
    if (!Platform.isAndroid) {
      await _syncSubscriptionsFromStorage();
      if (!ref.mounted) return;
    }
    await _runInAppAutoUpdateTick(force: true);
    if (!ref.mounted) return;
    await _syncSubscriptionsFromStorage();
  }

  @override
  Future<List<Subscription>> build() async {
    // WorkManager пишет в SharedPreferences из другого изолята, без reloadFromDisk кэш устаревший
    final listener = AppLifecycleListener(
      onResume: () {
        _resumeTimer?.cancel();
        if (_isDesktop && !_isTest) {
          _resumeTimer = Timer(const Duration(milliseconds: 2500), () {
            _resumeTimer = null;
            unawaited(_handleResumeSync());
          });
          return;
        }
        Future(_handleResumeSync);
      },
      onHide: () {
        _resumeTimer?.cancel();
        _resumeTimer = null;
      },
      onPause: () {
        _resumeTimer?.cancel();
        _resumeTimer = null;
      },
      onDetach: () {
        _resumeTimer?.cancel();
        _resumeTimer = null;
      },
    );
    ref.onDispose(listener.dispose);
    if (_isDesktop) {
      ref.listen<bool>(desktopUiVisibleProvider, (_, visible) {
        if (!visible) {
          _resumeTimer?.cancel();
          _resumeTimer = null;
        }
      });
    }
    _syncTimer ??= Timer.periodic(const Duration(seconds: 60), (_) async {
      if (!ref.mounted) return;
      final ls = WidgetsBinding.instance.lifecycleState;
      if (ls == AppLifecycleState.hidden ||
          ls == AppLifecycleState.paused ||
          ls == AppLifecycleState.detached) {
        return;
      }
      await _syncSubscriptionsFromStorage();
    });
    ref.onDispose(() {
      _syncTimer?.cancel();
      _syncTimer = null;
      _resumeTimer?.cancel();
      _resumeTimer = null;
    });

    final subs = await ref.read(storageProvider).getSubscriptions();
    if (!ref.mounted) return subs;
    unawaited(notifyExpired(subs));
    // на Android подписка могла обновиться в фоне, пока интерфейс был выгружен, а туннель работал
    unawaited(Future(_followAutoSelect));
    if (Platform.isAndroid) unawaited(Future(_migrateCardGifs));
    return subs;
  }

  // гифки шапок, выбранные до перехода на видео, перекодируются один раз в фоне
  Future<void> _migrateCardGifs() async {
    if (!ref.mounted) return;
    for (final sub in [...?state.value]) {
      if (!sub.cardThemeId.toLowerCase().endsWith('.gif')) continue;
      try {
        final id = await CardImageService.migrateGif(sub.cardThemeId, sub.id);
        if (!ref.mounted) return;
        if (id != null) await editMeta(sub.id, cardThemeId: id);
        if (!ref.mounted) return;
      } catch (e) {
        AppLogger.instance.warn('Card GIF not migrated', error: e);
      }
    }
  }

  Future<void> _syncSubscriptionsFromStorage() async {
    if (!ref.mounted || ref.read(subscriptionReorderInProgressProvider)) return;
    if (Platform.isAndroid) {
      try {
        await ref.read(storageProvider).reloadFromDisk();
      } catch (e, st) {
        AppLogger.instance.warn(
          'Failed to reload subscriptions from storage',
          error: e,
          stackTrace: st,
        );
      }
    }
    if (!ref.mounted) return;
    final latest = await ref.read(storageProvider).getSubscriptions();
    if (!ref.mounted) return;
    final current = state.value;
    if (current == null) return;
    if (_hasSubscriptionsChanged(current, latest)) {
      state = AsyncData(latest);
      await _reloadServers();
      if (!ref.mounted) return;
      // фоновый воркер мог записать и профиль провайдера
      ref.invalidate(routingProfilesProvider);
      // обновил фоновый воркер: пингуем то, что он принёс
      final before = {for (final s in current) s.id: s.lastUpdatedAt};
      for (final s in latest) {
        if (s.lastUpdatedAt != null && s.lastUpdatedAt != before[s.id]) {
          _autoPing(s.id);
        }
      }
    }
    if (!ref.mounted) return;
    await notifyExpired(latest);
  }

  Future<void> notifyExpired(List<Subscription> subs) async {
    if (!ref.mounted) return;
    final storage = ref.read(storageProvider);
    await remindExpiringSubscriptions(
      storage,
      subs,
      now: DateTime.now(),
      show: (sub, title, body) => NotificationService.showSubscriptionExpired(
        subscriptionId: sub.id,
        title: title,
        body: body,
      ),
    );
    if (!ref.mounted) return;
    final expired = subs
        .where((s) => s.expiresAt != null && s.isExpired)
        .toList();
    if (expired.isEmpty) return;

    final notified = storage.getExpiryNotified();
    final pending = expired
        .where((s) => notified[s.id] != s.expiresAt!.toIso8601String())
        .toList();
    if (pending.isEmpty) return;

    final l10n = await _resolveLocalizations();
    if (!ref.mounted) return;
    for (final sub in pending) {
      final expiredAt = sub.expiresAt!;
      await NotificationService.showSubscriptionExpired(
        subscriptionId: sub.id,
        title: l10n.subscriptionsExpiredNotifTitle,
        body: l10n.subscriptionsExpiredNotifBody(
          sub.name,
          '${expiredAt.day.toString().padLeft(2, '0')}.'
          '${expiredAt.month.toString().padLeft(2, '0')}.'
          '${expiredAt.year}',
        ),
      );
      notified[sub.id] = expiredAt.toIso8601String();
      AppLogger.instance.info(
        'Subscription "${sub.name}" expired at $expiredAt — user notified',
      );
    }
    await storage.setExpiryNotified(notified);
  }

  Future<AppLocalizations> _resolveLocalizations() async {
    final settings = ref.mounted
        ? await ref.read(storageProvider).getSettings()
        : const AppSettings();
    final candidates = <Locale>[
      if (localeFromSettings(settings) != null) localeFromSettings(settings)!,
      WidgetsBinding.instance.platformDispatcher.locale,
      const Locale('en'),
    ];
    for (final locale in candidates) {
      if (AppLocalizations.delegate.isSupported(locale)) {
        return AppLocalizations.delegate.load(locale);
      }
    }
    return AppLocalizations.delegate.load(const Locale('en'));
  }

  Future<void> _runInAppAutoUpdateTick({bool force = false}) async {
    if (!ref.mounted || ref.read(subscriptionReorderInProgressProvider)) return;
    final now = DateTime.now();
    if (_autoUpdateRunning) return;
    if (!force &&
        now.difference(_lastAutoUpdateCheck) < const Duration(minutes: 1)) {
      return;
    }
    _lastAutoUpdateCheck = now;
    _autoUpdateRunning = true;
    try {
      final storage = ref.read(storageProvider);
      final service = ref.read(subscriptionServiceProvider);
      final due = await service.getDueForUpdate();
      if (due.isEmpty || !ref.mounted) return;

      final results = <UpdateResult>[];
      for (var i = 0; i < due.length; i += 3) {
        if (!ref.mounted) return;
        final batch = due.skip(i).take(3).toList();
        results.addAll(
          await Future.wait(
            batch.map(service.updateSubscription),
            eagerError: false,
          ),
        );
      }
      if (!ref.mounted) return;
      final hasSuccess = results.any((r) => r.success);
      if (!hasSuccess) return;

      final latest = await storage.getSubscriptions();
      if (!ref.mounted) return;
      state = AsyncData(latest);
      await _reloadServers();
      if (!ref.mounted) return;
      if (results.any((r) => r.routingChanged)) {
        ref.invalidate(routingProfilesProvider);
      }
      for (final r in results) {
        if (r.success) _autoPing(r.subscription.id);
      }
      await notifyExpired(latest);
    } finally {
      _autoUpdateRunning = false;
    }
  }

  Future<void> _reloadServers() async {
    if (!ref.mounted) return;
    await ref.read(serversProvider.notifier).reloadPreservingActive();
    if (!ref.mounted) return;
    unawaited(_followAutoSelect());
  }

  // список уже обновился, а ядро ещё работает с прежним конфигом
  Future<void> _followAutoSelect() async {
    try {
      final id = await AutoSelectFollowStore.take();
      if (id == null || !ref.mounted) return;
      await ref.read(serversProvider.notifier)._initialLoad;
      if (!ref.mounted) return;
      final vpn = await ref.read(vpnStateProvider.future);
      if (!ref.mounted || vpn.status != VpnStatus.connected) return;
      if (ref.read(serversProvider).activeServerId != id) return;
      AppLogger.instance.info(
        'Auto select: applying the active server from the subscription update',
      );
      await ref
          .read(vpnStateProvider.notifier)
          .reconnectToActiveServer(configChanged: true);
    } catch (e, st) {
      AppLogger.instance.warn(
        'Auto select: following the subscription update failed',
        error: e,
        stackTrace: st,
      );
    }
  }

  void _autoPing(String subscriptionId) => unawaited(
    ref.read(serversProvider.notifier).autoPingSubscription(subscriptionId),
  );

  bool _hasSubscriptionsChanged(List<Subscription> a, List<Subscription> b) =>
      subscriptionsDiffer(a, b);

  Future<void> add(Subscription sub) async {
    final existing =
        state.value ?? await ref.read(storageProvider).getSubscriptions();
    final newUrl = _normalizeSubscriptionUrl(sub.url);
    final duplicate = existing.any(
      (s) => _normalizeSubscriptionUrl(s.url) == newUrl,
    );
    if (duplicate) {
      throw Exception('Subscription with this URL is already added');
    }

    await ref.read(storageProvider).upsertSubscription(sub);
    state = AsyncData([...?state.value, sub]);
    try {
      await refresh(sub);
    } catch (e) {
      await ref.read(storageProvider).deleteSubscription(sub.id);
      state = AsyncData(
        (state.value ?? []).where((s) => s.id != sub.id).toList(),
      );
      await ref.read(serversProvider.notifier).reloadPreservingActive();
      rethrow;
    }
  }

  // имя добавленного профиля, null: групп mihomo в тексте нет, это обычный импорт серверов
  Future<String?> importProfile(String raw, {required String name}) async {
    if (!CustomClashConfig.looksLikeClash(raw)) return null;
    final result = await ref
        .read(subscriptionServiceProvider)
        .importProfile(raw, name: name);
    if (result == null) return null;
    final sub = result.subscription;
    if (!result.success) {
      await ref.read(storageProvider).deleteSubscription(sub.id);
      throw Exception(result.error ?? 'Unknown error');
    }
    if (!ref.mounted) return sub.name;
    state = AsyncData([
      for (final s in state.value ?? const <Subscription>[])
        if (s.id != sub.id) s,
      sub,
    ]);
    await _reloadServers();
    if (!ref.mounted) return sub.name;
    if (result.routingChanged) ref.invalidate(routingProfilesProvider);
    _autoPing(sub.id);
    return sub.name;
  }

  static String _normalizeSubscriptionUrl(String url) =>
      normalizeSubscriptionUrl(url);

  Future<void> remove(String id) async {
    await ref.read(storageProvider).deleteSubscription(id);
    if (ref.read(collapsedServerGroupsProvider).containsKey(id)) {
      ref
          .read(collapsedServerGroupsProvider.notifier)
          .update((m) => {...m}..remove(id));
    }
    if (ref.read(collapsedSubscriptionCardsProvider).containsKey(id)) {
      ref
          .read(collapsedSubscriptionCardsProvider.notifier)
          .update((m) => {...m}..remove(id));
    }
    if (ref.read(serverSortModesProvider).containsKey(id)) {
      ref
          .read(serverSortModesProvider.notifier)
          .update((m) => {...m}..remove(id));
    }
    await ref.read(routingProfilesProvider.notifier).dropProviderProfileOf(id);
    unawaited(CardImageService.remove(id).catchError((_) {}));
    state = AsyncData((state.value ?? []).where((s) => s.id != id).toList());
    await ref.read(serversProvider.notifier).reloadPreservingActive();
  }

  Future<void> refresh(Subscription sub) async {
    final result = await ref
        .read(subscriptionServiceProvider)
        .updateSubscription(sub);

    if (result.success) {
      if (!ref.mounted) return;
      final current = state.value ?? [];
      if (!current.any((s) => s.id == sub.id)) return;
      final subs = [
        for (final s in current)
          if (s.id == sub.id) result.subscription else s,
      ];
      state = AsyncData(subs);
      await _reloadServers();
      if (!ref.mounted) return;
      if (result.routingChanged) ref.invalidate(routingProfilesProvider);
      _autoPing(sub.id);
      await notifyExpired(subs);
    } else {
      throw SubscriptionFetchException(
        result.error ?? 'Unknown error',
        url: sub.url,
      );
    }
  }

  Future<void> refreshTracked(Subscription sub) async {
    if (!ref.mounted) return;
    final id = sub.id;
    ref
        .read(subscriptionRefreshingIdsProvider.notifier)
        .update((set) => {...set, id});
    ref.read(subscriptionRefreshErrorsProvider.notifier).update((m) {
      final next = <String, Object>{...m};
      next.remove(id);
      return next;
    });

    try {
      await refresh(sub);
    } catch (e) {
      if (ref.mounted) {
        ref
            .read(subscriptionRefreshErrorsProvider.notifier)
            .update((m) => {...m, id: e});
      }
      rethrow;
    } finally {
      if (ref.mounted) {
        ref
            .read(subscriptionRefreshingIdsProvider.notifier)
            .update((set) => {...set}..remove(id));
      }
    }
  }

  Future<void> updateInterval(String id, int hours) async {
    final subs = state.value ?? [];
    final idx = subs.indexWhere((s) => s.id == id);
    if (idx == -1) return;
    final updated = subs[idx].copyWith(updateIntervalHours: hours);
    await ref.read(storageProvider).upsertSubscription(updated);
    final newList = [...subs]..[idx] = updated;
    state = AsyncData(newList);
  }

  // одной записью: парой toggleAutoUpdate и updateInterval второй затирал первый
  Future<void> setUpdateSchedule(
    String id, {
    required bool autoUpdate,
    int? hours,
  }) async {
    final subs = state.value ?? [];
    final idx = subs.indexWhere((s) => s.id == id);
    if (idx == -1) return;
    final updated = subs[idx].copyWith(
      autoUpdate: autoUpdate,
      updateIntervalHours: hours,
    );
    await ref.read(storageProvider).upsertSubscription(updated);
    final newList = [...subs]..[idx] = updated;
    state = AsyncData(newList);
  }

  Future<void> toggleAutoUpdate(String id) async {
    final subs = state.value ?? [];
    final idx = subs.indexWhere((s) => s.id == id);
    if (idx == -1) return;
    final updated = subs[idx].copyWith(autoUpdate: !subs[idx].autoUpdate);
    await ref.read(storageProvider).upsertSubscription(updated);
    final newList = [...subs]..[idx] = updated;
    state = AsyncData(newList);
  }

  Future<void> reorder(
    int oldIndex,
    int newIndex, {
    bool fromReorderableList = true,
  }) async {
    final subs = <Subscription>[...(state.value ?? [])];
    if (oldIndex < 0 || oldIndex >= subs.length) return;

    if (fromReorderableList && newIndex > oldIndex) newIndex -= 1;

    final item = subs.removeAt(oldIndex);
    final clampedNew = newIndex.clamp(0, subs.length);
    subs.insert(clampedNew, item);
    state = AsyncData(subs);

    await ref.read(storageProvider).saveSubscriptions(subs);
  }

  Future<void> swap(String firstId, String secondId) async {
    if (firstId == secondId) return;
    final subs = <Subscription>[...(state.value ?? [])];
    final firstIdx = subs.indexWhere((s) => s.id == firstId);
    final secondIdx = subs.indexWhere((s) => s.id == secondId);
    if (firstIdx < 0 || secondIdx < 0) return;
    final tmp = subs[firstIdx];
    subs[firstIdx] = subs[secondIdx];
    subs[secondIdx] = tmp;
    state = AsyncData(subs);
    await ref.read(storageProvider).saveSubscriptions(subs);
  }

  Future<void> handAutoSelectTo(String? ownerId) async {
    await AutoSelectHomeStore.save(null);
    final subs = state.value ?? [];
    bool owns(Subscription s) => s.id == ownerId && s.autoSelectVisible;
    final next = [
      for (final s in subs)
        s.autoSelect == owns(s) ? s : s.copyWith(autoSelect: owns(s)),
    ];
    state = AsyncData(next);
    final storage = ref.read(storageProvider);
    for (var i = 0; i < next.length; i++) {
      if (!identical(next[i], subs[i])) {
        await storage.upsertSubscription(next[i]);
      }
    }
  }

  Future<void> editMeta(
    String id, {
    String? name,
    String? url,
    bool resetName = false,
    SubscriptionFetchIdentity? fetchIdentity,
    String? cardThemeId,
    bool? cardThemeInServers,
    Set<SubscriptionCardElement>? hiddenCardElements,
    CardVeil? cardVeil,
    bool? autoSelectVisible,
    bool? autoSelect,
    Set<String>? excludedProtocols,
  }) async {
    final subs = state.value ?? [];
    final idx = subs.indexWhere((s) => s.id == id);
    if (idx == -1) return;
    var urlChanged = false;
    if (url != null) {
      final newUrl = _normalizeSubscriptionUrl(url);
      final duplicate = subs.any(
        (s) => s.id != id && _normalizeSubscriptionUrl(s.url) == newUrl,
      );
      if (duplicate) {
        throw Exception('Subscription with this URL is already added');
      }
      urlChanged = newUrl != _normalizeSubscriptionUrl(subs[idx].url);
    }
    final current = subs[idx];
    final host = Uri.tryParse(url ?? current.url)?.host ?? '';
    final autoName = current.providerTitle?.trim().isNotEmpty == true
        ? current.providerTitle!.trim()
        : (host.isEmpty ? current.name : host);
    final identityChanged =
        fetchIdentity != null && fetchIdentity != current.fetchIdentity;
    final protocolsChanged =
        excludedProtocols != null &&
        (excludedProtocols.length != current.excludedProtocols.length ||
            !excludedProtocols.containsAll(current.excludedProtocols));
    final updated = current.copyWith(
      name: resetName ? autoName : (name ?? current.name),
      url: url ?? current.url,
      nameIsAuto: resetName ? true : (name != null ? false : null),
      fetchIdentity: fetchIdentity,
      cardThemeId: cardThemeId,
      cardThemeInServers: cardThemeInServers,
      hiddenCardElements: hiddenCardElements,
      cardVeil: cardVeil,
      autoSelectVisible: autoSelectVisible,
      autoSelect: autoSelectVisible == false ? false : autoSelect,
      excludedProtocols: excludedProtocols,
    );
    await ref.read(storageProvider).upsertSubscription(updated);
    final newList = [...subs]..[idx] = updated;
    state = AsyncData(newList);

    unawaited(
      CardImageService.prune(id, updated.cardThemeId).catchError((_) {}),
    );

    if (urlChanged || identityChanged || protocolsChanged) {
      unawaited(refreshTracked(updated).catchError((_) {}));
    }
  }

  // выбор ложится в конфиг при каждом подключении, а в идущую сессию уходит через API ядра
  Future<void> chooseInGroup(String id, String group, String member) async {
    if (!await _saveGroupChoice(id, group, member) || !ref.mounted) return;
    if (!_templateRunsLive(id)) return;
    if (!await MihomoGroupsApi.switchGroupAndCloseStale(
      group,
      member: member,
    )) {
      AppLogger.instance.warn('Template group switch not applied live: $group');
    }
    if (ref.mounted) ref.invalidate(liveTemplateGroupsProvider(id));
  }

  // "Automatically" в url-test: закрепление снимается и в ядре, иначе оно держалось бы до переподключения
  Future<void> unpinGroup(String id, String group) async {
    if (!await _saveGroupChoice(id, group, null) || !ref.mounted) return;
    if (!_templateRunsLive(id)) return;
    if (!await MihomoGroupsApi.switchGroupAndCloseStale(group)) {
      AppLogger.instance.warn('Template group unpin not applied live: $group');
    }
    if (ref.mounted) ref.invalidate(liveTemplateGroupsProvider(id));
  }

  // нажатый сервер снова ведёт главную группу: Public и прочие группы в ней отпускаем
  Future<bool> releaseMainGroup(ServerItem server) async {
    final id = server.subscriptionId;
    if (id == null) return false;
    final sub = state.value?.where((s) => s.id == id).firstOrNull;
    if (sub == null || sub.groupChoices.isEmpty) return false;
    // subscriptionTemplateProvider следит за этим же провайдером: через него было бы кольцо
    final settings = ref.read(settingsNotifierProvider).value;
    if (settings == null || !clashTemplateApplies(settings)) return false;
    final raw = ref.read(storageProvider).getClashTemplate(id);
    final template = raw == null ? null : ClashTemplate.fromBody(raw);
    if (template == null || template.mainChoice(sub.groupChoices) == null) {
      return false;
    }
    await _saveGroupChoice(id, template.mainGroup, null);
    if (!ref.mounted) return true;
    final node = template.nodeFor(server);
    if (node != null &&
        _templateRunsLive(id) &&
        ref.read(serversProvider).activeServer?.id == server.id) {
      await MihomoGroupsApi.switchGroupAndCloseStale(
        template.mainGroup,
        member: node,
      );
      if (ref.mounted) ref.invalidate(liveTemplateGroupsProvider(id));
    }
    return true;
  }

  Future<bool> _saveGroupChoice(String id, String group, String? member) async {
    final subs = state.value ?? [];
    final idx = subs.indexWhere((s) => s.id == id);
    if (idx == -1) return false;
    final choices = {...subs[idx].groupChoices};
    if (member == null) {
      choices.remove(group);
    } else {
      choices[group] = member;
    }
    final updated = subs[idx].copyWith(groupChoices: choices);
    state = AsyncData([...subs]..[idx] = updated);
    await ref.read(storageProvider).upsertSubscription(updated);
    return true;
  }

  bool _templateRunsLive(String id) =>
      ref.read(vpnStateProvider).value?.status == VpnStatus.connected &&
      ref.read(serversProvider).activeServer?.subscriptionId == id;
}

final subscriptionsProvider =
    AsyncNotifierProvider<SubscriptionsNotifier, List<Subscription>>(
      SubscriptionsNotifier.new,
    );

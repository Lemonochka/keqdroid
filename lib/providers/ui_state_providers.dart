import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/storage_service.dart';

final storageProvider = Provider<StorageService>((ref) {
  throw UnimplementedError('Override storageProvider before runApp');
});

StorageService? _tryStorage(Ref ref) {
  try {
    return ref.read(storageProvider);
  } on Object {
    return null;
  }
}

abstract class StringSetNotifier extends Notifier<Set<String>> {
  @override
  Set<String> build() => {};

  void update(Set<String> Function(Set<String> state) fn) => state = fn(state);
}

abstract class StringBoolMapNotifier extends Notifier<Map<String, bool>> {
  @override
  Map<String, bool> build() => {};

  void update(Map<String, bool> Function(Map<String, bool> state) fn) =>
      state = fn(state);
}

class SubscriptionRefreshingIdsNotifier extends StringSetNotifier {}

class PingingScopesNotifier extends StringSetNotifier {}

class PingingServerIdsNotifier extends StringSetNotifier {}

// сама ошибка, а не текст: переводится при показе, готовой строкой в карточке оставался английский
class SubscriptionRefreshErrorsNotifier extends Notifier<Map<String, Object>> {
  @override
  Map<String, Object> build() => {};

  void update(Map<String, Object> Function(Map<String, Object> state) fn) =>
      state = fn(state);
}

class CollapsedServerGroupsNotifier extends StringBoolMapNotifier {
  @override
  Map<String, bool> build() =>
      _tryStorage(ref)?.getCollapsedServerGroups() ?? {};

  @override
  void update(Map<String, bool> Function(Map<String, bool> state) fn) {
    state = fn(state);
    final storage = _tryStorage(ref);
    if (storage != null) {
      unawaited(storage.setCollapsedServerGroups(state));
    }
  }
}

class CollapsedSubscriptionCardsNotifier extends StringBoolMapNotifier {
  @override
  Map<String, bool> build() =>
      _tryStorage(ref)?.getCollapsedSubscriptionCards() ?? {};

  @override
  void update(Map<String, bool> Function(Map<String, bool> state) fn) {
    state = fn(state);
    final storage = _tryStorage(ref);
    if (storage != null) {
      unawaited(storage.setCollapsedSubscriptionCards(state));
    }
  }
}

class ExpandedRoutingProfilesNotifier extends StringBoolMapNotifier {}

class ServerGroupsTabNotifier extends StringBoolMapNotifier {}

class AutoSkipPickingNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  void set(String? subscriptionId) => state = subscriptionId;
}

class SubscriptionReorderInProgressNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) => state = value;
}

class HomeTabIndexNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void set(int value) => state = value;
}

class HomeTabPageNotifier extends Notifier<double> {
  @override
  double build() => 0.0;

  void set(double value) => state = value;
}

class VpnServerSwitchInProgressNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) => state = value;
}

class DesktopWindowVisibleNotifier extends Notifier<bool> {
  static bool initialValue = true;
  static bool initialSurfaceValue = true;

  bool _trayVisible = true;
  bool _surfaceVisible = true;

  bool get isTrayVisible => _trayVisible;
  bool get isSurfaceVisible => _surfaceVisible;

  @override
  bool build() {
    _trayVisible = initialValue;
    _surfaceVisible = initialSurfaceValue;
    return _trayVisible && _surfaceVisible;
  }

  void set(bool value) {
    _trayVisible = value;
    state = _trayVisible && _surfaceVisible;
  }

  void setSurfaceVisible(bool value) {
    _surfaceVisible = value;
    state = _trayVisible && _surfaceVisible;
  }
}

final subscriptionRefreshingIdsProvider =
    NotifierProvider<SubscriptionRefreshingIdsNotifier, Set<String>>(
      SubscriptionRefreshingIdsNotifier.new,
    );

final subscriptionRefreshErrorsProvider =
    NotifierProvider<SubscriptionRefreshErrorsNotifier, Map<String, Object>>(
      SubscriptionRefreshErrorsNotifier.new,
    );

final pingingScopesProvider =
    NotifierProvider<PingingScopesNotifier, Set<String>>(
      PingingScopesNotifier.new,
    );

final pingingServerIdsProvider =
    NotifierProvider<PingingServerIdsNotifier, Set<String>>(
      PingingServerIdsNotifier.new,
    );

final collapsedServerGroupsProvider =
    NotifierProvider<CollapsedServerGroupsNotifier, Map<String, bool>>(
      CollapsedServerGroupsNotifier.new,
    );

final collapsedSubscriptionCardsProvider =
    NotifierProvider<CollapsedSubscriptionCardsNotifier, Map<String, bool>>(
      CollapsedSubscriptionCardsNotifier.new,
    );

final serverGroupsTabProvider =
    NotifierProvider<ServerGroupsTabNotifier, Map<String, bool>>(
      ServerGroupsTabNotifier.new,
    );

final autoSkipPickingProvider =
    NotifierProvider<AutoSkipPickingNotifier, String?>(
      AutoSkipPickingNotifier.new,
    );

final expandedRoutingProfilesProvider =
    NotifierProvider<ExpandedRoutingProfilesNotifier, Map<String, bool>>(
      ExpandedRoutingProfilesNotifier.new,
    );

final subscriptionReorderInProgressProvider =
    NotifierProvider<SubscriptionReorderInProgressNotifier, bool>(
      SubscriptionReorderInProgressNotifier.new,
    );

final homeTabIndexProvider = NotifierProvider<HomeTabIndexNotifier, int>(
  HomeTabIndexNotifier.new,
);

final homeTabPageProvider = NotifierProvider<HomeTabPageNotifier, double>(
  HomeTabPageNotifier.new,
);

final vpnServerSwitchInProgressProvider =
    NotifierProvider<VpnServerSwitchInProgressNotifier, bool>(
      VpnServerSwitchInProgressNotifier.new,
    );

bool _isLifecycleVisible(AppLifecycleState? state) =>
    state != AppLifecycleState.hidden &&
    state != AppLifecycleState.paused &&
    state != AppLifecycleState.detached;

class AppLifecycleVisibleNotifier extends Notifier<bool>
    with WidgetsBindingObserver {
  @override
  bool build() {
    final WidgetsBinding binding;
    try {
      binding = WidgetsBinding.instance;
    } on Object {
      return true;
    }
    binding.addObserver(this);
    ref.onDispose(() => binding.removeObserver(this));
    return _isLifecycleVisible(binding.lifecycleState);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    this.state = _isLifecycleVisible(state);
  }
}

final appLifecycleVisibleProvider =
    NotifierProvider<AppLifecycleVisibleNotifier, bool>(
      AppLifecycleVisibleNotifier.new,
    );

final desktopWindowVisibleProvider =
    NotifierProvider<DesktopWindowVisibleNotifier, bool>(
      DesktopWindowVisibleNotifier.new,
    );

// трей прячет окно через SW_HIDE (inactive), а сворачивание на панель шлёт hidden без сигнала трея
final desktopUiVisibleProvider = Provider<bool>((ref) {
  return ref.watch(desktopWindowVisibleProvider) &&
      ref.watch(appLifecycleVisibleProvider);
});

class ConnectRehearsalNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) => state = value;
}

final connectRehearsalProvider =
    NotifierProvider<ConnectRehearsalNotifier, bool>(
      ConnectRehearsalNotifier.new,
    );

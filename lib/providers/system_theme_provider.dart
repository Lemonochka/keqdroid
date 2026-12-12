import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/app_logger.dart';
import '../models/app_settings.dart';
import '../platform/platform_bootstrap.dart';
import '../platform/system_theme_source.dart';
import '../utils/system_theme.dart';
import 'providers.dart';

final systemThemeSourceProvider = Provider<SystemThemeSource>(
  (ref) => createSystemThemeSource(),
);

// читаем до runApp, чтобы не мелькала дефолтная схема, и не переиспользуем при повторном включении
class InitialSystemThemeHolder {
  SystemThemeSnapshot? _value;

  InitialSystemThemeHolder([this._value]);

  SystemThemeSnapshot? take() {
    final v = _value;
    _value = null;
    return v;
  }
}

final initialSystemThemeHolderProvider = Provider<InitialSystemThemeHolder>(
  (ref) => InitialSystemThemeHolder(),
);

final platformBrightnessProvider =
    NotifierProvider<PlatformBrightnessNotifier, Brightness>(
      PlatformBrightnessNotifier.new,
    );

class PlatformBrightnessNotifier extends Notifier<Brightness>
    with WidgetsBindingObserver {
  @override
  Brightness build() {
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    ref.onDispose(() => binding.removeObserver(this));
    return binding.platformDispatcher.platformBrightness;
  }

  @override
  void didChangePlatformBrightness() {
    final next = WidgetsBinding.instance.platformDispatcher.platformBrightness;
    if (next != state) {
      state = next;
    }
  }
}

final _systemThemeReadEpochProvider =
    NotifierProvider<_SystemThemeReadEpochNotifier, int>(
      _SystemThemeReadEpochNotifier.new,
    );

class _SystemThemeReadEpochNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final systemThemeProvider =
    NotifierProvider.autoDispose<SystemThemeNotifier, SystemThemeSnapshot?>(
      SystemThemeNotifier.new,
    );

class SystemThemeNotifier extends Notifier<SystemThemeSnapshot?> {
  static const _coalesceDelay = Duration(milliseconds: 50);

  late SystemThemeSource _source;
  Timer? _debounce;
  bool _disposed = false;
  bool _dirty = false;
  bool _reading = false;
  bool _pendingRead = false;
  bool _settled = false;

  bool get isSettled => _settled;

  @override
  SystemThemeSnapshot? build() {
    _source = ref.read(systemThemeSourceProvider);
    _disposed = false;
    _dirty = false;
    _reading = false;
    _pendingRead = false;
    _debounce?.cancel();
    _debounce = null;

    final initial = ref.read(initialSystemThemeHolderProvider).take();
    // яркость в снимке бывает только у GTK CSS; канальные и пустые источники не меняют режим
    _settled =
        initial != null ||
        _source is NoopSystemThemeSource ||
        _source is ChannelSystemThemeSource;
    if (initial != null) {
      _logSnapshot(initial);
    }

    ref.listen<bool>(desktopUiVisibleProvider, (_, visible) {
      if (!visible) return;
      if (_dirty || state == null || _source.shouldRefreshOnVisible) {
        _dirty = false;
        _scheduleRefresh();
      }
    });

    final lifecycle = AppLifecycleListener(onResume: _onResume);
    unawaited(_source.startWatch(_onSourceChanged));

    if (initial == null) {
      if (ref.read(desktopUiVisibleProvider)) {
        Future.microtask(_refresh);
      } else {
        _dirty = true;
      }
    }

    ref.onDispose(() {
      _disposed = true;
      _debounce?.cancel();
      _debounce = null;
      lifecycle.dispose();
      unawaited(_source.stopWatch());
    });

    return initial;
  }

  void _onResume() {
    if (_disposed) return;
    if (!ref.read(desktopUiVisibleProvider)) {
      _dirty = true;
      return;
    }
    _scheduleRefresh();
  }

  void _onSourceChanged() {
    if (_disposed) return;
    // на Linux/macOS видимость доезжает после старта, читаем её в момент события
    if (!ref.read(desktopUiVisibleProvider)) {
      _dirty = true;
      return;
    }
    _scheduleRefresh();
  }

  void _scheduleRefresh() {
    if (_disposed) return;
    _debounce?.cancel();
    _debounce = Timer(_coalesceDelay, () {
      _debounce = null;
      unawaited(_refresh());
    });
  }

  Future<void> _refresh() async {
    if (_disposed) return;
    if (_reading) {
      _pendingRead = true;
      return;
    }
    _reading = true;
    try {
      do {
        _pendingRead = false;
        final next = await _source.read();
        if (_disposed) return;
        final firstSettle = !_settled;
        _settled = true;
        if (next != state) {
          _logSnapshot(next);
          state = next;
        } else if (firstSettle) {
          ref.read(_systemThemeReadEpochProvider.notifier).bump();
        }
      } while (_pendingRead && !_disposed);
    } catch (e, st) {
      AppLogger.instance.warn(
        'Failed to read system theme',
        error: e,
        stackTrace: st,
      );
    } finally {
      _reading = false;
    }
  }

  void _logSnapshot(SystemThemeSnapshot? snap) {
    AppLogger.instance.debug(
      snap == null
          ? 'System theme: fallback'
          : 'System theme: ${snap.source}, ${snap.brightness?.name ?? 'system'}',
    );
  }
}

final systemBrightnessSyncProvider =
    NotifierProvider<SystemBrightnessSyncNotifier, void>(
      SystemBrightnessSyncNotifier.new,
    );

class SystemBrightnessSyncNotifier extends Notifier<void> {
  bool? _lastUseSystem;
  bool _reanchorOnSourceSwitch = false;

  @override
  void build() {
    final useSystem = ref.watch(
      settingsNotifierProvider.select((a) => a.value?.followSystemTheme ?? true),
    );
    if (_lastUseSystem != null && _lastUseSystem != useSystem) {
      final current = ref.read(settingsNotifierProvider).value;
      if (current != null && !current.followSystemBrightness) {
        _reanchorOnSourceSwitch = true;
      }
    }
    _lastUseSystem = useSystem;
    ref.listen<AsyncValue<AppSettings>>(
      settingsNotifierProvider,
      (_, next) {
        if (next.value?.followSystemBrightness ?? false) {
          _reanchorOnSourceSwitch = false;
        }
        _evaluate();
      },
    );
    ref.listen<Brightness>(platformBrightnessProvider, (_, _) => _evaluate());
    if (useSystem) {
      ref.listen<SystemThemeSnapshot?>(
        systemThemeProvider,
        (_, _) => _evaluate(),
      );
      ref.listen<int>(_systemThemeReadEpochProvider, (_, _) => _evaluate());
    }
    _evaluate();
  }

  void _evaluate() {
    final settings = ref.read(settingsNotifierProvider).value;
    if (settings == null || settings.followSystemBrightness) return;

    final useSystem = settings.followSystemTheme;
    final snapshot = useSystem ? ref.read(systemThemeProvider) : null;
    if (useSystem && !ref.read(systemThemeProvider.notifier).isSettled) {
      return;
    }

    final effective = resolveSystemBrightness(
      platformBrightness: ref.read(platformBrightnessProvider),
      snapshot: snapshot,
      isWatch: PlatformBootstrap.isWatch,
    );

    final pin = settings.systemBrightnessAtPin;
    if (_reanchorOnSourceSwitch) {
      if (pin == effective.name) {
        _reanchorOnSourceSwitch = false;
        return;
      }
      final next = settings.copyWith(systemBrightnessAtPin: effective.name);
      Future.microtask(() {
        if (!ref.mounted) return;
        if (ref.read(settingsNotifierProvider).value != settings) return;
        _reanchorOnSourceSwitch = false;
        unawaited(ref.read(settingsNotifierProvider.notifier).save(next));
      });
      return;
    }

    final AppSettings next;
    if (pin == null) {
      final matchesSystem =
          settings.darkTheme == (effective == Brightness.dark);
      next = matchesSystem
          ? settings.copyWith(followSystemBrightness: true)
          : settings.copyWith(systemBrightnessAtPin: effective.name);
    } else if (pin != effective.name) {
      next = settings.copyWith(
        darkTheme: effective == Brightness.dark,
        followSystemBrightness: true,
      );
    } else {
      return;
    }

    Future.microtask(() {
      if (!ref.mounted) return;
      if (ref.read(settingsNotifierProvider).value != settings) return;
      unawaited(ref.read(settingsNotifierProvider.notifier).save(next));
    });
  }
}

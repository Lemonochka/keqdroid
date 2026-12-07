import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/app_logger.dart';
import '../platform/system_theme_source.dart';
import '../utils/system_theme.dart';
import 'ui_state_providers.dart';

/// Источник системных цветов текущей платформы (подменяется в тестах и из `main()`).
final systemThemeSourceProvider = Provider<SystemThemeSource>(
  (ref) => createSystemThemeSource(),
);

/// Одноразовый держатель снимка, прочитанного до `runApp`: убирает вспышку
/// фирменной схемы на первом кадре и не переиспользует устаревшее значение
/// при повторном включении галочки позже.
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

/// Живой снимок системной темы. Держится через `autoDispose`: когда галочка
/// «Цвета системы» выключена, `KeqdroidApp` перестаёт на него смотреть, и все
/// наблюдатели (inotify, D-Bus, нативные слушатели) останавливаются.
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
        if (next != state) {
          _logSnapshot(next);
          state = next;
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

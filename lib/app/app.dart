import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' as ui show DisplayFeature;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:material_color_utilities/material_color_utilities.dart' as mcu;

import '../models/app_font.dart';
import '../models/app_settings.dart';
import '../models/icon_shape.dart';
import '../platform/home_widget_sync.dart';
import '../platform/platform_bootstrap.dart';
import '../platform/vpn_native_bridge.dart';
import '../providers/providers.dart';
import '../providers/system_theme_provider.dart';
import '../services/hotkey_service.dart';
import '../services/windows_desktop_service.dart';
import '../shared/ui/expressive.dart';
import '../shared/ui/expressive_elements.dart';
import '../shared/ui/haptics.dart';
import '../shared/ui/kawaii_decorations.dart';
import '../shared/ui/liquid_toast.dart';
import '../shared/ui/server_avatar.dart';
import '../shared/ui/tv_focus.dart';
import '../utils/app_locale.dart';
import '../utils/system_theme.dart';

const kSeedFallback = Color(0xFFFFAEBC);

final rootNavigatorKey = GlobalKey<NavigatorState>();

KeyEventResult _onEscapeBackKey(FocusNode node, KeyEvent event) {
  if (event is! KeyDownEvent) return KeyEventResult.ignored;
  if (event.logicalKey != LogicalKeyboardKey.escape) {
    return KeyEventResult.ignored;
  }
  if (HotkeyService.captureMode) return KeyEventResult.ignored;
  final hk = HardwareKeyboard.instance;
  if (hk.isAltPressed ||
      hk.isControlPressed ||
      hk.isMetaPressed ||
      hk.isShiftPressed) {
    return KeyEventResult.ignored;
  }
  if (RawTooltip.dismissAllToolTips()) return KeyEventResult.handled;
  final navigator = rootNavigatorKey.currentState;
  if (navigator != null && navigator.mounted) {
    // maybePop, а не pop: так срабатывают PopScope и закрытие меню, а корневой экран остаётся
    unawaited(navigator.maybePop());
  }
  return KeyEventResult.handled;
}

class ThemePreset {
  final String id;
  final String name;
  final Color seed;

  final ColorScheme Function(Brightness)? schemeBuilder;

  final bool flair;

  final KawaiiFlavor? kawaii;

  final DynamicSchemeVariant variant;

  const ThemePreset({
    required this.id,
    required this.name,
    required this.seed,
    this.schemeBuilder,
    this.flair = false,
    this.kawaii,
    this.variant = DynamicSchemeVariant.tonalSpot,
  });
}

ColorScheme _schemeFromDynamic(
  mcu.DynamicScheme d,
  Color seed,
  Brightness brightness,
) {
  Color c(mcu.DynamicColor role) => Color(role.getArgb(d));
  return ColorScheme.fromSeed(seedColor: seed, brightness: brightness).copyWith(
    primary: c(mcu.MaterialDynamicColors.primary),
    onPrimary: c(mcu.MaterialDynamicColors.onPrimary),
    primaryContainer: c(mcu.MaterialDynamicColors.primaryContainer),
    onPrimaryContainer: c(mcu.MaterialDynamicColors.onPrimaryContainer),
    secondary: c(mcu.MaterialDynamicColors.secondary),
    onSecondary: c(mcu.MaterialDynamicColors.onSecondary),
    secondaryContainer: c(mcu.MaterialDynamicColors.secondaryContainer),
    onSecondaryContainer: c(mcu.MaterialDynamicColors.onSecondaryContainer),
    tertiary: c(mcu.MaterialDynamicColors.tertiary),
    onTertiary: c(mcu.MaterialDynamicColors.onTertiary),
    tertiaryContainer: c(mcu.MaterialDynamicColors.tertiaryContainer),
    onTertiaryContainer: c(mcu.MaterialDynamicColors.onTertiaryContainer),
    surface: c(mcu.MaterialDynamicColors.surface),
    onSurface: c(mcu.MaterialDynamicColors.onSurface),
    onSurfaceVariant: c(mcu.MaterialDynamicColors.onSurfaceVariant),
    surfaceDim: c(mcu.MaterialDynamicColors.surfaceDim),
    surfaceBright: c(mcu.MaterialDynamicColors.surfaceBright),
    surfaceContainerLowest: c(mcu.MaterialDynamicColors.surfaceContainerLowest),
    surfaceContainerLow: c(mcu.MaterialDynamicColors.surfaceContainerLow),
    surfaceContainer: c(mcu.MaterialDynamicColors.surfaceContainer),
    surfaceContainerHigh: c(mcu.MaterialDynamicColors.surfaceContainerHigh),
    surfaceContainerHighest: c(
      mcu.MaterialDynamicColors.surfaceContainerHighest,
    ),
    outline: c(mcu.MaterialDynamicColors.outline),
    outlineVariant: c(mcu.MaterialDynamicColors.outlineVariant),
    inverseSurface: c(mcu.MaterialDynamicColors.inverseSurface),
    inversePrimary: c(mcu.MaterialDynamicColors.inversePrimary),
    surfaceTint: c(mcu.MaterialDynamicColors.surfaceTint),
    onInverseSurface: c(mcu.MaterialDynamicColors.inverseOnSurface),
  );
}

ColorScheme _sakuraScheme(Brightness brightness) {
  const seed = Color(0xFFE974A4);
  return _schemeFromDynamic(
    mcu.DynamicScheme(
      sourceColorHct: mcu.Hct.fromInt(seed.toARGB32()),
      variant: mcu.Variant.tonalSpot,
      isDark: brightness == Brightness.dark,
      primaryPalette: mcu.TonalPalette.of(348, 48),
      secondaryPalette: mcu.TonalPalette.of(338, 24),
      tertiaryPalette: mcu.TonalPalette.of(26, 32),
      neutralPalette: mcu.TonalPalette.of(346, 10),
      neutralVariantPalette: mcu.TonalPalette.of(346, 14),
    ),
    seed,
    brightness,
  );
}

ColorScheme _lavenderMilkScheme(Brightness brightness) {
  const seed = Color(0xFFB39DF2);
  return _schemeFromDynamic(
    mcu.DynamicScheme(
      sourceColorHct: mcu.Hct.fromInt(seed.toARGB32()),
      variant: mcu.Variant.tonalSpot,
      isDark: brightness == Brightness.dark,
      primaryPalette: mcu.TonalPalette.of(282, 48),
      secondaryPalette: mcu.TonalPalette.of(300, 24),
      tertiaryPalette: mcu.TonalPalette.of(334, 32),
      neutralPalette: mcu.TonalPalette.of(280, 10),
      neutralVariantPalette: mcu.TonalPalette.of(280, 14),
    ),
    seed,
    brightness,
  );
}

// одна тыквенная палитра дала бы близнеца Amber, а такие пары убраны (см. _kRetiredPresets):
// отличие держит фиолетовая; насыщенность фона 14 вместо 6 у простых тем, иначе фиолетовый не читается
ColorScheme _pumpkinNightScheme(Brightness brightness) {
  const seed = Color(0xFFFF7518);
  final pumpkin = mcu.Hct.fromInt(seed.toARGB32());
  return _schemeFromDynamic(
    mcu.DynamicScheme(
      sourceColorHct: pumpkin,
      variant: mcu.Variant.tonalSpot,
      isDark: brightness == Brightness.dark,
      primaryPalette: mcu.TonalPalette.of(pumpkin.hue, 48),
      secondaryPalette: mcu.TonalPalette.of(300, 24),
      tertiaryPalette: mcu.TonalPalette.of(290, 40),
      neutralPalette: mcu.TonalPalette.of(295, 14),
      neutralVariantPalette: mcu.TonalPalette.of(295, 16),
    ),
    seed,
    brightness,
  );
}

const kThemePresets = <ThemePreset>[
  ThemePreset(id: 'ocean', name: 'Ocean', seed: Color(0xFF3A86FF)),
  ThemePreset(id: 'sunset', name: 'Sunset', seed: Color(0xFFEF476F)),
  ThemePreset(id: 'violet', name: 'Violet', seed: Color(0xFF7B2CBF)),
  ThemePreset(id: 'amber', name: 'Amber', seed: Color(0xFFFB8500)),
  ThemePreset(id: 'mono', name: 'Monochrome', seed: Color(0xFF607D8B)),
  ThemePreset(id: 'mint', name: 'Mint', seed: Color(0xFF2EC4B6)),
  ThemePreset(id: 'rose', name: 'Rose', seed: Color(0xFFE76FAD)),
  // id остался с двухцветной версии, он сохранён в настройках у пользователей
  ThemePreset(
    id: 'sakura_sky',
    name: 'Sakura ✿',
    seed: Color(0xFFE974A4),
    schemeBuilder: _sakuraScheme,
    flair: true,
    kawaii: KawaiiFlavor.sakura,
  ),
  ThemePreset(
    id: 'lavender_milk',
    name: 'Milky Lavender ☁',
    seed: Color(0xFFB39DF2),
    schemeBuilder: _lavenderMilkScheme,
    flair: true,
    kawaii: KawaiiFlavor.lavender,
  ),
  ThemePreset(
    id: 'pumpkin_night',
    name: 'Pumpkin Night',
    seed: Color(0xFFFF7518),
    schemeBuilder: _pumpkinNightScheme,
  ),
];

// удалённые темы живут в настройках и бэкапах, таблицу не трогать
const _kRetiredPresets = <String, String>{
  'forest': 'mint',
  'ruby': 'sunset',
  'cobalt': 'ocean',
};

ThemePreset resolveThemePreset(String id) {
  final live = _kRetiredPresets[id] ?? id;
  return kThemePresets.firstWhere(
    (p) => p.id == live,
    orElse: () => kThemePresets.first,
  );
}

const String kCustomThemePresetId = 'custom';

const Color kCustomThemeDefaultSeed = Color(0xFF7B2CBF);

const kCustomThemeVariants = <String, DynamicSchemeVariant>{
  'tonalSpot': DynamicSchemeVariant.tonalSpot,
  'vibrant': DynamicSchemeVariant.vibrant,
  'fidelity': DynamicSchemeVariant.fidelity,
};

DynamicSchemeVariant parseThemeVariant(String raw) =>
    kCustomThemeVariants[raw.trim()] ?? DynamicSchemeVariant.tonalSpot;

Color? parseThemeSeed(String raw) {
  var hex = raw.trim();
  if (hex.startsWith('#')) hex = hex.substring(1);
  if (hex.length != 6 && hex.length != 8) return null;
  final value = int.tryParse(hex, radix: 16);
  if (value == null) return null;
  return Color(hex.length == 6 ? 0xFF000000 | value : value | 0xFF000000);
}

String formatThemeSeed(Color color) => (color.toARGB32() & 0xFFFFFF)
    .toRadixString(16)
    .padLeft(6, '0')
    .toUpperCase();

// по id кешируются схемы, поэтому цвет и вариант зашиты в него
ThemePreset customThemePreset(
  Color seed, {
  DynamicSchemeVariant variant = DynamicSchemeVariant.tonalSpot,
}) => ThemePreset(
  id: '$kCustomThemePresetId:${formatThemeSeed(seed)}:${variant.name}',
  name: '#${formatThemeSeed(seed)}',
  seed: seed,
  variant: variant,
);

ThemePreset themePresetFor(AppSettings settings) {
  if (settings.themePresetId == kCustomThemePresetId) {
    return customThemePreset(
      parseThemeSeed(settings.customThemeSeed) ?? kCustomThemeDefaultSeed,
      variant: parseThemeVariant(settings.customThemeVariant),
    );
  }
  return resolveThemePreset(settings.themePresetId);
}

final Map<(String, Brightness), ColorScheme> _presetSchemeCache = {};

const int _presetSchemeCacheLimit = 48;

ColorScheme buildPresetScheme(ThemePreset preset, Brightness brightness) {
  if (_presetSchemeCache.length >= _presetSchemeCacheLimit) {
    _presetSchemeCache.clear();
  }
  return _presetSchemeCache.putIfAbsent((preset.id, brightness), () {
    final custom = preset.schemeBuilder;
    if (custom != null) return custom(brightness);
    return ColorScheme.fromSeed(
      seedColor: preset.seed,
      brightness: brightness,
      dynamicSchemeVariant: preset.variant,
    );
  });
}

ColorScheme applyAmoledBlack(ColorScheme scheme) {
  if (scheme.brightness != Brightness.dark) return scheme;
  return scheme.copyWith(surface: Colors.black, surfaceDim: Colors.black);
}

typedef _AppThemeKey = ({
  ColorScheme scheme,
  bool flair,
  String? fontFamily,
  IconShape iconShape,
  ServerIconPalette iconPalette,
});

final Map<_AppThemeKey, ThemeData> _appThemeCache = {};
const int _appThemeCacheLimit = 8;

ThemeData buildAppTheme(
  ColorScheme scheme, {
  bool flair = false,
  String? fontFamily,
  IconShape iconShape = IconShape.circle,
  ServerIconPalette iconPalette = ServerIconPalette.themed,
}) {
  final key = (
    scheme: scheme,
    flair: flair,
    fontFamily: fontFamily,
    iconShape: iconShape,
    iconPalette: iconPalette,
  );
  final cached = _appThemeCache[key];
  if (cached != null) return cached;
  final built = _buildAppTheme(
    scheme,
    flair,
    fontFamily,
    iconShape,
    iconPalette,
  );
  if (_appThemeCache.length >= _appThemeCacheLimit) _appThemeCache.clear();
  return _appThemeCache[key] = built;
}

ThemeData _buildAppTheme(
  ColorScheme scheme,
  bool flair,
  String? fontFamily,
  IconShape iconShape,
  ServerIconPalette iconPalette,
) {
  final components = buildExpressiveComponentThemes(scheme);
  final expressiveText = buildExpressiveTextTheme(scheme.brightness);
  final textTheme = fontFamily == null
      ? expressiveText
      : expressiveText.apply(fontFamily: fontFamily);

  final tv = TvFocus.enabled;
  ButtonStyle? tvButtons(ButtonStyle? base) =>
      tv ? TvFocus.buttonStyle(scheme, base) : base;

  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    iconButtonTheme: tv
        ? IconButtonThemeData(style: TvFocus.buttonStyle(scheme))
        : null,
    extensions: [
      ExpressiveIconShapeTheme(shape: iconShape),
      ServerIconPaletteTheme(palette: iconPalette),
    ],
    textTheme: textTheme,
    chipTheme: components.chip,
    filledButtonTheme: FilledButtonThemeData(
      style: tvButtons(components.filledButton.style),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: tvButtons(components.outlinedButton.style),
    ),
    textButtonTheme: TextButtonThemeData(
      style: tvButtons(components.textButton.style),
    ),
    floatingActionButtonTheme: components.fab.copyWith(
      extendedTextStyle: textTheme.titleMedium,
    ),
    listTileTheme: components.listTile,
    inputDecorationTheme: components.inputDecoration,
    fontFamily: fontFamily,
    cardTheme: flair
        ? components.card.copyWith(
            shape: ExpressiveShape.border(ExpressiveShape.largeIncreased),
          )
        : components.card,
    appBarTheme: components.appBar,
    navigationBarTheme: components.navigationBar,
    popupMenuTheme: components.popupMenu,
    segmentedButtonTheme: components.segmentedButton,
    progressIndicatorTheme: components.progressIndicator,
    sliderTheme: components.slider,
    bottomSheetTheme: components.sheet,
    dialogTheme: flair
        ? components.dialog.copyWith(
            shape: ExpressiveShape.border(ExpressiveShape.extraLargeIncreased),
          )
        : components.dialog,
    snackBarTheme: components.snackBar,
  );
}

final SystemThemeSnapshot _fallbackSystemSnapshot = snapshotFromSeed(
  kSeedFallback,
  source: 'fallback',
);

// фон окна Android идёт от системной темы, и на HyperOS под навигацией была белая полоса
Color? _lastWindowBackground;

void _syncAndroidWindowBackground(Color surface) {
  if (!Platform.isAndroid || surface == _lastWindowBackground) return;
  _lastWindowBackground = surface;
  scheduleMicrotask(
    () => VpnNativeBridge.setWindowBackgroundColor(surface.toARGB32()),
  );
}

final bool _isFlutterTest = Platform.environment.containsKey('FLUTTER_TEST');
bool? _lastWindowsDarkMode;

void _syncWindowsWindowBrightness(bool dark) {
  if (!Platform.isWindows || _isFlutterTest || dark == _lastWindowsDarkMode) {
    return;
  }
  _lastWindowsDarkMode = dark;
  scheduleMicrotask(() => WindowsDesktopService.setWindowDarkMode(dark));
}

(ColorScheme, ColorScheme, ColorScheme)? _lastHomeWidgetSchemes;

@visibleForTesting
void resetHomeWidgetPaletteCacheForTest() {
  _lastHomeWidgetSchemes = null;
}

void _syncHomeWidgetPalette({
  required ThemeMode mode,
  required ColorScheme light,
  required ColorScheme dark,
  required ColorScheme active,
}) {
  if (!VpnNativeBridge.isAndroid) return;
  final pair = homeWidgetSchemePair(mode: mode, light: light, dark: dark);
  final key = (pair.light, pair.dark, active);
  if (key == _lastHomeWidgetSchemes) return;
  _lastHomeWidgetSchemes = key;
  scheduleMicrotask(
    () => VpnNativeBridge.updateHomeWidget(
      colors: homeWidgetColors(active),
      lightColors: homeWidgetColors(pair.light),
      darkColors: homeWidgetColors(pair.dark),
    ),
  );
}

// прямые ref.listen на NotifierProvider без промежуточного ref.watch: в фоне при paused
// планировщик Riverpod ждёт vsync кадра, а прямой слушатель отправляет цвета виджету сразу
final homeWidgetPaletteSyncProvider =
    NotifierProvider<_HomeWidgetPaletteSyncNotifier, void>(
      _HomeWidgetPaletteSyncNotifier.new,
    );

class _HomeWidgetPaletteSyncNotifier extends Notifier<void> {
  @override
  void build() {
    if (!VpnNativeBridge.isAndroid) return;
    final useSystem = ref.watch(
      settingsNotifierProvider.select(
        (a) => a.value?.followSystemTheme ?? true,
      ),
    );
    ref.listen<AsyncValue<AppSettings>>(
      settingsNotifierProvider,
      (_, _) => _push(),
    );
    ref.listen<Brightness>(platformBrightnessProvider, (_, _) => _push());
    if (useSystem) {
      ref.listen<SystemThemeSnapshot?>(systemThemeProvider, (_, _) => _push());
    }
    _push();
  }

  void _push() {
    if (!VpnNativeBridge.isAndroid) return;
    final settings =
        ref.read(settingsNotifierProvider).value ?? const AppSettings();
    final useSystem = settings.followSystemTheme;
    final snapshot = useSystem ? ref.read(systemThemeProvider) : null;
    final platformBrightness = ref.read(platformBrightnessProvider);
    final snapshotSettled =
        !useSystem || ref.read(systemThemeProvider.notifier).isSettled;
    final mode = resolveThemeMode(
      settings,
      snapshot,
      platformBrightness: platformBrightness,
      isWatch: PlatformBootstrap.isWatch,
      snapshotSettled: snapshotSettled,
    );
    final preset = themePresetFor(settings);
    final light = useSystem
        ? (snapshot?.light ?? _fallbackSystemSnapshot.light)
        : buildPresetScheme(preset, Brightness.light);
    final rawDark = useSystem
        ? (snapshot?.dark ?? _fallbackSystemSnapshot.dark)
        : buildPresetScheme(preset, Brightness.dark);
    final dark = settings.amoledBlack ? applyAmoledBlack(rawDark) : rawDark;
    final activeIsDark =
        mode == ThemeMode.dark ||
        (mode == ThemeMode.system && platformBrightness == Brightness.dark);
    _syncHomeWidgetPalette(
      mode: mode,
      light: light,
      dark: dark,
      active: activeIsDark ? dark : light,
    );
  }
}

class KeqdroidApp extends ConsumerWidget {
  final Widget home;
  const KeqdroidApp({super.key, required this.home});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // держит провайдер живым: списки по ссылкам обновляются раз в сутки и без открытого экрана
    ref.listen(ruleListsProvider, (_, _) {});
    ref.listen(homeWidgetSyncProvider, (_, _) {});
    ref.listen(homeWidgetPaletteSyncProvider, (_, _) {});
    ref.watch(androidSnapshotSyncProvider);
    ref.watch(systemBrightnessSyncProvider);

    final settings =
        ref.watch(settingsNotifierProvider).value ?? const AppSettings();
    final useSystem = settings.followSystemTheme;
    // при выключенной галочке провайдер не смотрится -> autoDispose снимает все наблюдатели
    final snapshot = useSystem ? ref.watch(systemThemeProvider) : null;
    final lightScheme = snapshot?.light ?? _fallbackSystemSnapshot.light;
    final darkScheme = snapshot?.dark ?? _fallbackSystemSnapshot.dark;

    AppHaptics.enabled = settings.hapticFeedback;
    final preset = themePresetFor(settings);
    final customLight = buildPresetScheme(preset, Brightness.light);
    final customDark = buildPresetScheme(preset, Brightness.dark);
    ColorScheme dark(ColorScheme scheme) =>
        settings.amoledBlack ? applyAmoledBlack(scheme) : scheme;
    final flair = !useSystem && preset.flair;

    final font = resolveAppFont(settings.fontId);
    final fontFamily = font.family ?? (flair ? 'Comfortaa' : null);
    final iconShape = IconShape.fromId(settings.iconShapeId);
    final iconPalette = settings.serverIconThemeColors
        ? ServerIconPalette.themed
        : ServerIconPalette.protocol;

    final locale = localeFromSettings(settings);
    final platformBrightness = ref.watch(platformBrightnessProvider);
    final snapshotSettled =
        !useSystem || ref.read(systemThemeProvider.notifier).isSettled;
    final themeMode = resolveThemeMode(
      settings,
      snapshot,
      platformBrightness: platformBrightness,
      isWatch: PlatformBootstrap.isWatch,
      snapshotSettled: snapshotSettled,
    );
    final effectiveLight = useSystem ? lightScheme : customLight;
    final effectiveDark = dark(useSystem ? darkScheme : customDark);

    return Focus(
      canRequestFocus: false,
      onKeyEvent: _onEscapeBackKey,
      child: MaterialApp(
        onGenerateTitle: (context) => AppLocalizations.of(context)!.appTitle,
        debugShowCheckedModeBanner: false,
        themeMode: themeMode,
        // анимация темы пересобирает всё дерево на каждом кадре, на Pixel 6a по 55 мс
        themeAnimationDuration: Duration.zero,
        theme: buildAppTheme(
          effectiveLight,
          flair: flair,
          fontFamily: fontFamily,
          iconShape: iconShape,
          iconPalette: iconPalette,
        ),
        darkTheme: buildAppTheme(
          effectiveDark,
          flair: flair,
          fontFamily: fontFamily,
          iconShape: iconShape,
          iconPalette: iconPalette,
        ),
        builder: (context, child) {
          final base = (!flair || child == null)
              ? (child ?? const SizedBox.shrink())
              : KawaiiOverlay(
                  flavor: preset.kawaii ?? KawaiiFlavor.sakura,
                  child: child,
                );
          final content = TvFocus.enabled
              ? Actions(
                  actions: <Type, Action<Intent>>{
                    DirectionalFocusIntent: TvDirectionalFocusAction(),
                  },
                  child: base,
                )
              : base;
          final theme = Theme.of(context);
          _syncAndroidWindowBackground(theme.colorScheme.surface);
          _syncWindowsWindowBrightness(theme.brightness == Brightness.dark);
          final icons = theme.brightness == Brightness.dark
              ? Brightness.light
              : Brightness.dark;
          // Панель навигации по теме приложения: без этого её красит прошивка по теме системы, и на HyperOS после
          // обновления под кнопками оставалась белая полоса до перезагрузки. Строку состояния тоже: стоит задать одну
          // панель, и Pixel 6a в тёмной теме перекрасил значки сверху в тёмные (apr=LIGHT_STATUS_BARS)
          return AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle(
              statusBarIconBrightness: icons,
              statusBarBrightness: theme.brightness,
              systemNavigationBarColor: theme.colorScheme.surface,
              systemNavigationBarIconBrightness: icons,
            ),
            child: _UiZoom(
              scale: settings.uiScale * _baseUiScale,
              child: _VisibilityTickerGate(
                child: LiquidToastHost(child: content),
              ),
            ),
          );
        },
        locale: locale,
        localeResolutionCallback: (deviceLocale, supported) =>
            resolveAppLocale(locale, deviceLocale, supported),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        navigatorKey: rootNavigatorKey,
        navigatorObservers: [LiquidToast.navigatorObserver],
        home: home,
      ),
    );
  }
}

// на телефоне 100% ползунка рисуются как 0.85: системный масштаб у многих и так крупный
double get _baseUiScale =>
    PlatformBootstrap.isDesktop || PlatformBootstrap.isTelevision ? 1.0 : 0.85;

class _UiZoom extends StatelessWidget {
  final double scale;
  final Widget child;
  const _UiZoom({required this.scale, required this.child});

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest / scale;
        return FittedBox(
          fit: BoxFit.fill,
          alignment: Alignment.topLeft,
          child: SizedBox.fromSize(
            size: size,
            child: MediaQuery(
              data: mq.copyWith(
                size: size,
                devicePixelRatio: mq.devicePixelRatio * scale,
                padding: mq.padding / scale,
                viewPadding: mq.viewPadding / scale,
                viewInsets: mq.viewInsets / scale,
                systemGestureInsets: mq.systemGestureInsets / scale,
                displayFeatures: [
                  for (final f in mq.displayFeatures)
                    ui.DisplayFeature(
                      bounds: Rect.fromPoints(
                        f.bounds.topLeft / scale,
                        f.bounds.bottomRight / scale,
                      ),
                      type: f.type,
                      state: f.state,
                    ),
                ],
              ),
              child: child,
            ),
          ),
        );
      },
    );
  }
}

@visibleForTesting
const int kDesktopImageCacheMaxBytes = 40 << 20;

@visibleForTesting
const int kDesktopImageCacheMaxCount = 250;

@visibleForTesting
const int kDesktopSkiaResourceCacheMaxBytes = 48 * 1024 * 1024;

@visibleForTesting
bool debugUseRealEvictTimer = false;

class _VisibilityTickerGate extends ConsumerStatefulWidget {
  final Widget child;
  const _VisibilityTickerGate({required this.child});

  @override
  ConsumerState<_VisibilityTickerGate> createState() =>
      _VisibilityTickerGateState();
}

class _VisibilityTickerGateState extends ConsumerState<_VisibilityTickerGate>
    with WidgetsBindingObserver {
  static final bool _isTest = Platform.environment.containsKey('FLUTTER_TEST');
  Timer? _evictTimer;
  bool _skiaCachePurged = false;

  Future<void> _setSkiaResourceCacheMaxBytes(int bytes) async {
    if (!PlatformBootstrap.isDesktop) return;
    try {
      await SystemChannels.skia.invokeMethod<void>(
        'Skia.setResourceCacheMaxBytes',
        bytes,
      );
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  Future<void> _purgeAndRestoreSkiaCache({required bool restoreActive}) async {
    await _setSkiaResourceCacheMaxBytes(0);
    if (!mounted) return;
    if (restoreActive && ref.read(desktopUiVisibleProvider)) {
      _skiaCachePurged = false;
      await _setSkiaResourceCacheMaxBytes(kDesktopSkiaResourceCacheMaxBytes);
    } else {
      _skiaCachePurged = true;
    }
  }

  void _onSurfaceVisibilityChanged(bool surfaceVisible) {
    if (!mounted) return;
    ref
        .read(desktopWindowVisibleProvider.notifier)
        .setSurfaceVisible(surfaceVisible);
  }

  void _onDisplayWake() {
    if (!mounted) return;
    PaintingBinding.instance.imageCache.clear();
    final uiVisible = ref.read(desktopUiVisibleProvider);
    unawaited(_purgeAndRestoreSkiaCache(restoreActive: uiVisible));
    if (uiVisible) {
      SchedulerBinding.instance.scheduleFrame();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (PlatformBootstrap.isDesktop) {
      final imageCache = PaintingBinding.instance.imageCache;
      imageCache.maximumSizeBytes = kDesktopImageCacheMaxBytes;
      imageCache.maximumSize = kDesktopImageCacheMaxCount;
      final initiallyVisible = ref.read(desktopUiVisibleProvider);
      _skiaCachePurged = !initiallyVisible;
      unawaited(
        _setSkiaResourceCacheMaxBytes(
          initiallyVisible ? kDesktopSkiaResourceCacheMaxBytes : 0,
        ),
      );
    }
    WindowsDesktopService.registerWindowSurfaceHandlers(
      onSurfaceVisibilityChanged: _onSurfaceVisibilityChanged,
      onDisplayWake: _onDisplayWake,
    );
    unawaited(
      WindowsDesktopService.isSurfaceVisible().then((visible) {
        if (!mounted) return;
        _onSurfaceVisibilityChanged(visible);
      }),
    );
  }

  @override
  void dispose() {
    _evictTimer?.cancel();
    _evictTimer = null;
    WindowsDesktopService.registerWindowSurfaceHandlers();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didHaveMemoryPressure() {
    PaintingBinding.instance.imageCache.clear();
    if (!PlatformBootstrap.isDesktop || !mounted) return;
    unawaited(
      _purgeAndRestoreSkiaCache(
        restoreActive: ref.read(desktopUiVisibleProvider),
      ),
    );
  }

  void _onUiVisibilityChanged(bool uiVisible) {
    _evictTimer?.cancel();
    _evictTimer = null;
    if (uiVisible) {
      if (_skiaCachePurged) {
        _skiaCachePurged = false;
        unawaited(
          _setSkiaResourceCacheMaxBytes(kDesktopSkiaResourceCacheMaxBytes),
        );
      }
      return;
    }
    if (_isTest && !debugUseRealEvictTimer) {
      PaintingBinding.instance.imageCache.clear();
      _skiaCachePurged = true;
      unawaited(_setSkiaResourceCacheMaxBytes(0));
      return;
    }
    // короткое сворачивание оставляет текстуры в кэше, чтобы разворот окна не декодировал их заново;
    // одиночный кадр после паузы запускает Dart_NotifyIdle в движке и отдаёт пустые страницы OldSpace в трее
    _evictTimer = Timer(const Duration(minutes: 2), () {
      _evictTimer = null;
      if (!mounted) return;
      PaintingBinding.instance.imageCache.clear();
      _skiaCachePurged = true;
      unawaited(_setSkiaResourceCacheMaxBytes(0));
      SchedulerBinding.instance.scheduleFrame();
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(
      desktopUiVisibleProvider,
      (_, uiVisible) => _onUiVisibilityChanged(uiVisible),
    );
    // в трее размер окна прежний и репетиция собирает шейдеры, а у свёрнутого на панель окно 0x0
    final lifecycleVisible = ref.watch(appLifecycleVisibleProvider);
    final windowVisible = ref.watch(desktopWindowVisibleProvider);
    final surfaceVisible = ref
        .read(desktopWindowVisibleProvider.notifier)
        .isSurfaceVisible;
    final visible =
        lifecycleVisible &&
        (windowVisible ||
            (surfaceVisible && ref.watch(connectRehearsalProvider)));
    return TickerMode(enabled: visible, child: widget.child);
  }
}

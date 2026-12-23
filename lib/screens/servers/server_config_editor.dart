import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:keqdroid/l10n/app_localizations.dart';
import 'package:keqdroid/shared/ui/app_theme.dart';
import 'package:keqdroid/shared/ui/expressive.dart';
import 'package:keqdroid/shared/ui/expressive_button_group.dart';
import 'package:keqdroid/shared/ui/expressive_elements.dart';
import 'package:keqdroid/shared/ui/expressive_group.dart';
import 'package:keqdroid/shared/ui/haptics.dart';
import 'package:keqdroid/shared/ui/shape_loading_indicator.dart';
import 'package:keqdroid/shared/ui/scrolled_under.dart';

import '../../models/server_item.dart';
import '../../models/server_name_utils.dart';
import '../../providers/providers.dart';
import '../../services/vpn_engine.dart';
import '../../utils/custom_clash_config.dart';
import '../../utils/custom_xray_config.dart';
import '../../utils/bidi.dart';
import '../../utils/error_messages.dart';
import '../../utils/server_config_form.dart';
import '../../utils/server_field_rules.dart';
import 'clash_node_fields.dart';
import 'editor_layers.dart';
import 'xhttp_extra_fields.dart';
import 'package:keqdroid/shared/ui/liquid_toast.dart';
import 'package:keqdroid/shared/ui/smooth_scroll.dart';
import 'package:keqdroid/shared/ui/tv_focus.dart';

class ServerConfigEditorScreen extends ConsumerStatefulWidget {
  final String serverId;

  const ServerConfigEditorScreen({super.key, required this.serverId});

  @override
  ConsumerState<ServerConfigEditorScreen> createState() =>
      _ServerConfigEditorScreenState();
}

class _ServerConfigEditorScreenState
    extends ConsumerState<ServerConfigEditorScreen> {
  ServerItem? _server;
  final ServerConfigForm _form = ServerConfigForm();
  String get _protocol => _form.protocol;
  Map<String, String> get _drop => _form.drop;
  Map<String, bool> get _toggle => _form.toggle;

  final Map<String, TextEditingController> _text = {};

  bool _rawMode = false;
  bool _rawOnly = false;
  late final _RawConfigTextController _rawCtrl = _RawConfigTextController();
  late final ScrollController _rawScrollCtrl = ScrollController();
  late final TextEditingController _rawSearchCtrl = TextEditingController();
  late final FocusNode _rawSearchFocus = FocusNode();
  final GlobalKey _rawSearchTvKey = GlobalKey();
  final GlobalKey _rawFieldKey = GlobalKey();
  String? _cachedDiagRaw;
  ({bool clash, bool isJson, bool canFormatJson, String? problem})? _cachedDiag;

  String? _error;
  bool _saving = false;
  // без правок ссылку не пересобираем: пересборка меняет percent-encoding и зря взводит override
  late String _initialSnapshot;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onRawFindShortcut);
    final server = ref.read(serversProvider).byId[widget.serverId];
    _server = server;
    if (server != null) {
      final parseError = _initFromConfig(server.config);
      if (parseError != null) {
        _rawOnly = true;
        _rawMode = true;
        _rawCtrl.text = server.config;
      }
    }
    _initialSnapshot = _snapshot();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onRawFindShortcut);
    for (final c in _text.values) {
      c.dispose();
    }
    _rawCtrl.dispose();
    _rawScrollCtrl.dispose();
    _rawSearchCtrl.dispose();
    _rawSearchFocus.dispose();
    super.dispose();
  }

  TextEditingController _ctrl(String id, [String initial = '']) =>
      _text.putIfAbsent(id, () => TextEditingController(text: initial));

  String? _initFromConfig(String rawConfig) {
    final error = _form.parse(rawConfig);
    _form.parsedText.forEach((id, value) => _ctrl(id, value));
    return error;
  }

  String _buildConfig() {
    if (_rawMode) return _rawCtrl.text.trim();
    return _form.build(_v);
  }

  String _v(String id) => _text[id]?.text.trim() ?? '';

  String _snapshot() {
    if (_rawMode) return 'raw:${_rawCtrl.text}';
    final sb = StringBuffer();
    final textKeys = _text.keys.toList()..sort();
    for (final k in textKeys) {
      sb.write('$k=${_text[k]!.text}|');
    }
    final dropKeys = _drop.keys.toList()..sort();
    for (final k in dropKeys) {
      sb.write('$k=${_drop[k]}|');
    }
    final togKeys = _toggle.keys.toList()..sort();
    for (final k in togKeys) {
      sb.write('$k=${_toggle[k]}|');
    }
    return sb.toString();
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context)!;
    final server = _server;
    if (server == null) return;

    if (_snapshot() == _initialSnapshot) {
      Navigator.of(context).pop();
      return;
    }

    if (!_rawMode && _protocol != 'clash') {
      final port = int.tryParse(_v('port'));
      if (port == null || port <= 0 || port > 65535) {
        setState(() => _error = l10n.serverEditorInvalidPort);
        return;
      }
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final config = _buildConfig();
      await ref
          .read(serversProvider.notifier)
          .updateConfig(widget.serverId, config);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = friendlyError(e, context);
      });
      return;
    }

    if (!mounted) return;

    final isActive =
        ref.read(serversProvider).activeServerId == widget.serverId;
    final status = ref.read(vpnStateProvider).value?.status;
    final reconnect =
        isActive &&
        (status == VpnStatus.connected || status == VpnStatus.connecting);
    if (reconnect) {
      unawaited(
        ref
            .read(vpnStateProvider.notifier)
            .reconnectToActiveServer(configChanged: true)
            .catchError((_) {}),
      );
    }

    final messenger = AppSnack.of(context);
    final msg = reconnect
        ? l10n.serverEditorReconnecting
        : l10n.serverEditorSaved;
    Navigator.of(context).pop();
    messenger.showSnackBar(
      SnackBar(
        content: Text(msg),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(ExpressiveShape.medium),
        ),
      ),
    );
  }

  void _toggleRawMode() {
    if (_rawOnly) return;
    final wasClean = _snapshot() == _initialSnapshot;
    setState(() {
      if (_rawMode) {
        final err = _reparse(_rawCtrl.text.trim());
        if (err != null) {
          _error = err;
          return;
        }
        _error = null;
        _rawMode = false;
      } else {
        String built;
        try {
          built = _buildConfig();
        } catch (_) {
          built = _server?.config ?? '';
        }
        _rawCtrl.text = wasClean ? (_server?.config ?? built) : built;
        _rawMode = true;
      }
      if (wasClean) _initialSnapshot = _snapshot();
    });
  }

  String? _reparse(String config) {
    final l10n = AppLocalizations.of(context)!;
    final validation = ServersNotifier.validateServerConfig(config);
    if (validation != null) return validation;

    for (final c in _text.values) {
      c.dispose();
    }
    _text.clear();
    _form.reset();
    final err = _initFromConfig(config);
    if (err != null) {
      _rawOnly = true;
      _rawMode = true;
      return l10n.serverEditorRawOnlyNote;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final server = _server;

    if (server == null) {
      return Scaffold(
        backgroundColor: AppTheme.bg(context),
        appBar: AppBar(),
        body: Center(
          child: Text(
            l10n.serverEditorServerMissing,
            style: TextStyle(color: AppTheme.textLight(context)),
          ),
        ),
      );
    }

    final name = ServerNameUtils.formatForDisplay(
      ServerNameUtils.cleanDisplayName(server.displayName),
    );

    Widget saveButton() => SizedBox(
      height: 52,
      child: ElevatedButton(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppTheme.accentContainer(context),
          foregroundColor: AppTheme.onAccentContainer(context),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(ExpressiveShape.large),
          ),
          elevation: 0,
        ),
        onPressed: _saving ? null : _save,
        child: _saving
            ? ShapeLoadingIndicator(
                size: 20,
                color: AppTheme.onAccentContainer(context),
              )
            : Text(
                l10n.subscriptionsSave,
                style: Theme.of(
                  context,
                ).textTheme.emphasized(Theme.of(context).textTheme.labelLarge),
              ),
      ),
    );

    final bottomPad = math.max(
      16.0,
      MediaQuery.paddingOf(context).bottom + 12.0,
    );

    Widget body;
    if (_rawMode) {
      body = LayoutBuilder(
        builder: (context, viewport) => SmoothScroll(
          builder: (_, controller) => SingleChildScrollView(
            controller: controller,
            padding: EdgeInsets.fromLTRB(16, 8, 16, bottomPad),
            child: _FillOrScrollColumn(
              viewportHeight: math.max(
                0.0,
                viewport.maxHeight - 8 - bottomPad,
              ),
              minFillHeight: 260,
              top: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _identity(server, name, l10n),
                  if (!_rawOnly) _modeSwitch(l10n),
                  if (server.type == ServerItemType.subscription)
                    _subscriptionBanner(server, l10n),
                  if (_error != null) _errorBanner(),
                ],
              ),
              fill: _rawCard(l10n),
              bottom: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: saveButton(),
              ),
            ),
          ),
        ),
      );
    } else {
      body = SmoothScroll(
        builder: (_, controller) => SingleChildScrollView(
          controller: controller,
          padding: EdgeInsets.fromLTRB(16, 8, 16, math.max(24.0, bottomPad)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _identity(server, name, l10n),
              if (!_rawOnly) _modeSwitch(l10n),
              if (server.type == ServerItemType.subscription)
                _subscriptionBanner(server, l10n),
              if (_error != null) _errorBanner(),
              ?_issuesNotice(l10n),
              if (_protocol == 'clash')
                ClashNodeFields(
                  json: _v('clashNode'),
                  decoration: _inputDecoration,
                  onChanged: (json) =>
                      setState(() => _ctrl('clashNode').text = json),
                )
              else
                EditorLayers(_formSections(l10n)),
              const SizedBox(height: 16),
              saveButton(),
            ],
          ),
        ),
      );
    }

    body = Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: body,
      ),
    );

    return Scaffold(
      backgroundColor: AppTheme.bg(context),
      appBar: ExpressiveScrolledUnderBar(
        builder: (context, background) => AppBar(
          backgroundColor: background,
          title: Text(
            l10n.serverEditorTitle,
            style: Theme.of(context).textTheme
                .emphasized(Theme.of(context).textTheme.titleMedium)
                ?.copyWith(color: AppTheme.text(context)),
          ),
        ),
      ),
      body: body,
    );
  }

  Widget? _issuesNotice(AppLocalizations l10n) {
    if (_rawMode) return null;
    final issues = serverRuleIssues(
      protocol: _protocol,
      transport: _drop['type'] ?? 'tcp',
      security: _drop['security'] ?? (_protocol == 'trojan' ? 'tls' : 'none'),
      flow: _drop['flow'] ?? '',
      encryption: _v('encryption'),
      publicKey: _v('pbk'),
    );
    if (issues.isEmpty) return null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: ExpressiveNotice(
        color: AppTheme.orange(context),
        icon: Icons.error_outline_rounded,
        text: [for (final issue in issues) _issueText(l10n, issue)].join('\n'),
      ),
    );
  }

  String _issueText(AppLocalizations l10n, ServerRuleIssue issue) =>
      switch (issue) {
        ServerRuleIssue.visionNeedsRawTls => l10n.serverEditorIssueVision,
        ServerRuleIssue.flowUnknown => l10n.serverEditorIssueFlow,
        ServerRuleIssue.realityNeedsOwnTransport =>
          l10n.serverEditorIssueRealityTransport,
        ServerRuleIssue.realityNeedsPublicKey =>
          l10n.serverEditorIssueRealityKey,
        ServerRuleIssue.encryptionMalformed => l10n.serverEditorIssueEncryption,
        ServerRuleIssue.noSecurityAtAll => l10n.serverEditorIssueNoSecurity,
      };

  Widget _subscriptionBanner(ServerItem server, AppLocalizations l10n) {
    final overridden = server.configOverridden;
    final color = overridden
        ? AppTheme.orange(context)
        : AppTheme.accent(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(ExpressiveShape.medium),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                overridden
                    ? Icons.edit_note_rounded
                    : Icons.info_outline_rounded,
                size: 18,
                color: color,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  overridden
                      ? l10n.serverEditorOverriddenNote
                      : l10n.serverEditorSubscriptionNote,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppTheme.text(context),
                  ),
                ),
              ),
            ],
          ),
          if (overridden)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton.icon(
                onPressed: () {
                  final srv = _server!;
                  Navigator.of(context).pop();
                  unawaited(
                    ref
                        .read(serversProvider.notifier)
                        .revertConfigOverride(srv)
                        .catchError((_) {}),
                  );
                },
                icon: Icon(Icons.restore_rounded, size: 16, color: color),
                label: Text(
                  l10n.serverEditorRevert,
                  style: Theme.of(
                    context,
                  ).textTheme.labelMedium?.copyWith(color: color),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _errorBanner() {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppTheme.red(context).withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(ExpressiveShape.medium),
      ),
      child: Text(
        _error!,
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: AppTheme.red(context)),
      ),
    );
  }

  void _formatRawJson() {
    final text = _rawCtrl.text.trim();
    try {
      final decoded = jsonDecode(text);
      final pretty = const JsonEncoder.withIndent('  ').convert(decoded);
      setState(() {
        _rawCtrl.value = TextEditingValue(
          text: pretty,
          selection: TextSelection.collapsed(offset: pretty.length),
        );
      });
    } on Object {
      // кнопка гаснет на битом JSON, но между кадром и нажатием он мог смениться
    }
  }

  // физическая клавиша F работает и на русской раскладке ЙЦУКЕН, и на Linux/GTK до первого клика в поле
  bool _onRawFindShortcut(KeyEvent event) {
    if (event is! KeyDownEvent || !mounted || !_rawMode) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    final hk = HardwareKeyboard.instance;
    final primaryMod = defaultTargetPlatform == TargetPlatform.macOS
        ? hk.isMetaPressed && !hk.isControlPressed
        : hk.isControlPressed && !hk.isMetaPressed;
    if (!primaryMod ||
        hk.isAltPressed ||
        hk.isShiftPressed ||
        hk.isLogicalKeyPressed(LogicalKeyboardKey.altGraph)) {
      return false;
    }
    if (event.physicalKey != PhysicalKeyboardKey.keyF &&
        event.logicalKey != LogicalKeyboardKey.keyF) {
      return false;
    }
    _focusRawSearch();
    return true;
  }

  void _focusRawSearch() {
    void selectExisting() {
      final len = _rawSearchCtrl.text.length;
      if (len > 0) {
        _rawSearchCtrl.selection = TextSelection(
          baseOffset: 0,
          extentOffset: len,
        );
      }
    }

    if (_rawSearchFocus.canRequestFocus) {
      _rawSearchFocus.requestFocus();
      selectExisting();
      return;
    }
    final tvCtx = _rawSearchTvKey.currentContext;
    if (tvCtx == null) return;
    FocusNode? navNode;
    void findNav(Element el) {
      if (navNode != null) return;
      final w = el.widget;
      if (w is Focus && w.focusNode != null && w.canRequestFocus) {
        navNode = w.focusNode;
        return;
      }
      el.visitChildren(findNav);
    }

    (tvCtx as Element).visitChildren(findNav);
    final target = navNode;
    if (target == null) return;
    target.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = target.context ?? _rawSearchTvKey.currentContext;
      if (ctx != null) {
        Actions.maybeInvoke(ctx, const ActivateIntent());
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) selectExisting();
      });
    });
  }

  void _onRawSearchChanged(String query) {
    setState(() {
      _rawCtrl.setQuery(query);
    });
    _revealActiveRawMatch();
  }

  void _clearRawSearch() {
    _rawSearchCtrl.clear();
    setState(() {
      _rawCtrl.setQuery('');
    });
  }

  void _stepRawMatch(int delta) {
    final matches = _rawCtrl.matches;
    if (matches.isEmpty) return;
    setState(() {
      _rawCtrl.stepMatch(delta);
    });
    _revealActiveRawMatch();
  }

  void _revealActiveRawMatch() {
    final active = _rawCtrl.activeMatch;
    if (active == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_rawScrollCtrl.hasClients) return;
      final current = _rawCtrl.activeMatch;
      if (current == null) return;
      final editable = _findRawEditableText();
      if (editable == null) return;
      // крутим только внутренний скролл поля: bringIntoView зовёт showOnScreen и под клавиатурой уводит строку поиска за верх
      final render = editable.renderEditable;
      if (!render.hasSize) return;
      final rect = render.getLocalRectForCaret(
        TextPosition(offset: current.start),
      );
      final lineH = math.max(rect.height, render.preferredLineHeight);
      final expanded = Rect.fromCenter(
        center: rect.center,
        width: rect.width,
        height: lineH,
      );
      final viewH = render.size.height;
      if (expanded.top >= 0 && expanded.bottom <= viewH) return;
      final pos = _rawScrollCtrl.position;
      final target = (_rawScrollCtrl.offset + expanded.center.dy - viewH * 0.35)
          .clamp(pos.minScrollExtent, pos.maxScrollExtent);
      _rawScrollCtrl.jumpTo(target);
    });
  }

  EditableTextState? _findRawEditableText() {
    final root = _rawFieldKey.currentContext;
    if (root == null) return null;
    EditableTextState? found;
    void visit(Element el) {
      if (found != null) return;
      if (el is StatefulElement && el.state is EditableTextState) {
        found = el.state as EditableTextState;
        return;
      }
      el.visitChildren(visit);
    }

    (root as Element).visitChildren(visit);
    return found;
  }

  Widget _rawSearchBar(AppLocalizations l10n) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final matches = _rawCtrl.matches;
    final hasQuery = _rawCtrl.query.isNotEmpty;

    Widget navBtn({
      required Key key,
      required IconData icon,
      required String tooltip,
      required VoidCallback? onPressed,
      required double side,
    }) => SizedBox(
      width: side,
      height: side,
      child: IconButton(
        key: key,
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        tooltip: tooltip,
        style: TvFocus.iconButtonStyle(
          context,
          color: onPressed != null ? AppTheme.text(context) : null,
        ),
        onPressed: onPressed,
        icon: Icon(icon, size: 18),
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: LayoutBuilder(
        builder: (context, barBox) {
          final compact = barBox.maxWidth < 280;
          final btnSide = compact ? 26.0 : 30.0;
          final counterLabel = !hasQuery
              ? null
              : matches.isEmpty
              ? (compact ? '0/0' : '0 / 0')
              : compact
              ? '${_rawCtrl.activeIndex + 1}/${matches.length}'
              : '${_rawCtrl.activeIndex + 1} / ${matches.length}';
          return Container(
            constraints: const BoxConstraints(minHeight: 40),
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 8 : 10,
              vertical: 4,
            ),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: ExpressiveShape.radius(ExpressiveShape.medium),
              border: hasQuery
                  ? Border.all(
                      color: matches.isEmpty
                          ? AppTheme.red(context).withValues(alpha: 0.6)
                          : AppTheme.accent(context).withValues(alpha: 0.55),
                      width: 1.5,
                    )
                  : null,
            ),
            child: Row(
              children: [
                Icon(
                  Icons.search_rounded,
                  size: 18,
                  color: AppTheme.textLight(context),
                ),
                SizedBox(width: compact ? 6 : 8),
                Expanded(
                  child: TvTextField(
                    key: _rawSearchTvKey,
                    builder: (ctx, canRequestFocus) {
                      final fieldDir = contentDirection(
                        _rawSearchCtrl.text,
                        fallback: hasQuery
                            ? technicalInputDirection
                            : Directionality.of(ctx),
                      );
                      return TextField(
                        key: const ValueKey('raw-config-search'),
                        controller: _rawSearchCtrl,
                        focusNode: _rawSearchFocus,
                        canRequestFocus: canRequestFocus,
                        textDirection: fieldDir,
                        maxLines: 1,
                        textInputAction: TextInputAction.search,
                        onChanged: _onRawSearchChanged,
                        onSubmitted: (_) => _stepRawMatch(1),
                        style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
                          color: AppTheme.text(ctx),
                          fontFamily: hasQuery ? 'monospace' : null,
                        ),
                        decoration: InputDecoration(
                          isCollapsed: true,
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          disabledBorder: InputBorder.none,
                          contentPadding: EdgeInsets.zero,
                          hintText: l10n.serverEditorSearchHint,
                          hintTextDirection: Directionality.of(ctx),
                          hintStyle: Theme.of(ctx).textTheme.bodyMedium
                              ?.copyWith(
                                color: AppTheme.textLight(
                                  ctx,
                                ).withValues(alpha: 0.6),
                              ),
                        ),
                      );
                    },
                  ),
                ),
                if (counterLabel != null) ...[
                  const SizedBox(width: 4),
                  Container(
                    key: const ValueKey('raw-config-search-count'),
                    padding: EdgeInsets.symmetric(
                      horizontal: compact ? 5 : 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: matches.isEmpty
                          ? AppTheme.red(context).withValues(alpha: 0.14)
                          : scheme.secondaryContainer,
                      borderRadius: ExpressiveShape.radius(
                        ExpressiveShape.small,
                      ),
                    ),
                    child: LtrBlock(
                      child: Text(
                        counterLabel,
                        maxLines: 1,
                        style: textTheme.labelSmall?.copyWith(
                          color: matches.isEmpty
                              ? AppTheme.red(context)
                              : scheme.onSecondaryContainer,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                  navBtn(
                    key: const ValueKey('raw-config-search-prev'),
                    icon: Icons.keyboard_arrow_up_rounded,
                    tooltip: l10n.serverEditorSearchPrev,
                    onPressed: matches.isEmpty ? null : () => _stepRawMatch(-1),
                    side: btnSide,
                  ),
                  navBtn(
                    key: const ValueKey('raw-config-search-next'),
                    icon: Icons.keyboard_arrow_down_rounded,
                    tooltip: l10n.serverEditorSearchNext,
                    onPressed: matches.isEmpty ? null : () => _stepRawMatch(1),
                    side: btnSide,
                  ),
                  navBtn(
                    key: const ValueKey('raw-config-search-clear'),
                    icon: Icons.close_rounded,
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).deleteButtonTooltip,
                    onPressed: _clearRawSearch,
                    side: btnSide,
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  ({bool clash, bool isJson, bool canFormatJson, String? problem})
  _diagnoseRaw(String raw) {
    if (_cachedDiagRaw == raw && _cachedDiag != null) return _cachedDiag!;
    // Clash хранится тем же JSON, но без outbounds, и проверка Xray называла его неверным
    final clash = CustomClashConfig.looksLikeClash(raw);
    final isJson = clash || CustomXrayConfig.looksLikeJson(raw);
    final problem = !isJson
        ? null
        : clash
        ? CustomClashConfig.describeProblem(raw)
        : CustomXrayConfig.describeProblem(raw);
    final canFormatJson = isJson && _rawJsonParses(raw);
    final diag = (
      clash: clash,
      isJson: isJson,
      canFormatJson: canFormatJson,
      problem: problem,
    );
    _cachedDiagRaw = raw;
    _cachedDiag = diag;
    return diag;
  }

  Widget _rawCard(AppLocalizations l10n) {
    final raw = _rawCtrl.text;
    final (:clash, :isJson, :canFormatJson, :problem) = _diagnoseRaw(raw);
    final green = AppTheme.green(context);
    final red = AppTheme.red(context);
    final textTheme = Theme.of(context).textTheme;

    return ExpressiveCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              children: [
                const ExpressiveIconBadge(
                  icon: Icons.code_rounded,
                  size: 32,
                  iconSize: 18,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    l10n.serverEditorRawConfig,
                    style: textTheme
                        .emphasized(textTheme.titleSmall)
                        ?.copyWith(color: AppTheme.text(context)),
                  ),
                ),
              ],
            ),
          ),
          _rawSearchBar(l10n),
          Expanded(
            child: TvTextField(
              key: _rawFieldKey,
              builder: (ctx, canRequestFocus) => TextField(
                key: const ValueKey('raw-config-input'),
                controller: _rawCtrl,
                scrollController: _rawScrollCtrl,
                canRequestFocus: canRequestFocus,
                textDirection: technicalInputDirection,
                expands: true,
                maxLines: null,
                minLines: null,
                textAlignVertical: TextAlignVertical.top,
                style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                  color: AppTheme.text(ctx),
                  fontFamily: 'monospace',
                ),
                onChanged: (_) => setState(() => _rawCtrl.clampActiveIndex()),
                decoration: _inputDecoration(context: ctx),
              ),
            ),
          ),
          if (isJson) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(
                  problem == null
                      ? Icons.check_circle_outline_rounded
                      : Icons.error_outline_rounded,
                  size: 16,
                  color: problem == null ? green : red,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    problem ??
                        (clash
                            ? l10n.serverEditorClashValid
                            : l10n.serverEditorJsonValid),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodySmall?.copyWith(
                      color: problem == null ? green : red,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: TextButton.icon(
                    onPressed: canFormatJson ? _formatRawJson : null,
                    icon: const Icon(Icons.format_align_left_rounded, size: 16),
                    label: Text(
                      l10n.serverEditorJsonFormat,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  static bool _rawJsonParses(String raw) {
    try {
      jsonDecode(raw.trim());
      return true;
    } on Object {
      return false;
    }
  }

  EditorLayer? _xhttpDetailsSection(AppLocalizations l10n) {
    if (normalizeTransport(_drop['type'] ?? 'tcp') != 'xhttp') return null;
    if (XhttpExtraFields.parse(_v('extra')) == null) return null;
    return _section(icon: Icons.tune_rounded, l10n.serverEditorXhttpDetails, [
      XhttpExtraFields(
        json: _v('extra'),
        decoration: _inputDecoration,
        onChanged: (json) => setState(() => _ctrl('extra').text = json),
      ),
    ]);
  }

  List<EditorLayer> _formSections(AppLocalizations l10n) {
    switch (_protocol) {
      case 'vless':
        return [
          _generalSection(l10n, credLabel: 'UUID'),
          _vlessSecuritySection(l10n),
          _transportSection(l10n),
          ?_xhttpDetailsSection(l10n),
        ];
      case 'trojan':
        return [
          _generalSection(l10n, credLabel: l10n.serverEditorPassword),
          _tlsSection(l10n),
          _transportSection(l10n),
          ?_xhttpDetailsSection(l10n),
        ];
      case 'vmess':
        return [
          _generalSection(l10n, credLabel: 'UUID'),
          _vmessSecuritySection(l10n),
          _transportSection(l10n),
          ?_xhttpDetailsSection(l10n),
        ];
      case 'ss':
        return [_ssSection(l10n)];
      case 'hysteria':
        return [
          _hysteriaGeneralSection(l10n),
          _hysteriaTlsSection(l10n),
          _hysteriaExtrasSection(l10n),
        ];
      default:
        return [];
    }
  }

  EditorLayer _generalSection(
    AppLocalizations l10n, {
    required String credLabel,
  }) {
    return _section(icon: Icons.dns_rounded, l10n.serverEditorSectionGeneral, [
      _addressPortRow(l10n),
      _textField('userInfo', credLabel, obscurable: true),
      if (_protocol == 'vless')
        _textField('encryption', l10n.serverEditorEncryption, hint: 'none'),
      // vision на xhttp и ws ядро отвергает: XTLS only supports TLS and REALITY directly
      if (_protocol == 'vless')
        _dropdown(
          'flow',
          'Flow',
          flowOptionsFor(
            protocol: _protocol,
            transport: _drop['type'] ?? 'tcp',
            security: _drop['security'] ?? 'none',
            encryption: _v('encryption'),
          ),
        ),
    ]);
  }

  EditorLayer _vlessSecuritySection(AppLocalizations l10n) => _section(
    icon: Icons.shield_rounded,
    l10n.serverEditorSectionSecurity,
    _securityFields(l10n, reality: true),
  );

  List<Widget> _securityFields(AppLocalizations l10n, {required bool reality}) {
    final transport = _drop['type'] ?? 'tcp';
    final security = _drop['security'] ?? 'none';
    final allowed = reality
        ? securityOptionsFor(transport)
        : const ['none', 'tls'];
    final options = [...allowed, if (!allowed.contains(security)) security];
    return [
      _segmented('security', l10n.serverEditorSecurityMode, [
        for (final o in options) (o, o == 'none' ? '—' : o.toUpperCase()),
      ]),
      if (security == 'tls' || security == 'reality') ...[
        _textField('sni', 'SNI'),
        _fpDropdown(l10n),
      ],
      if (security == 'tls') ...[
        _textField('alpn', l10n.serverEditorAlpn, hint: 'h2,http/1.1'),
        _textField('ech', 'ECH'),
        _textField('pcs', l10n.serverEditorPinnedCert),
        _textField('vcn', l10n.serverEditorVerifyCertName),
        _insecureToggle(l10n),
      ],
      if (security == 'reality') ...[
        _textField('pbk', l10n.serverEditorPbk),
        _textField('sid', l10n.serverEditorSid),
        _textField('spx', l10n.serverEditorSpx, hint: '/'),
        _textField('pqv', l10n.serverEditorPqv),
      ],
    ];
  }

  EditorLayer _tlsSection(AppLocalizations l10n) => _section(
    icon: Icons.shield_rounded,
    l10n.serverEditorSectionSecurity,
    _securityFields(l10n, reality: true),
  );

  EditorLayer _transportSection(AppLocalizations l10n) {
    final type = normalizeTransport(_drop['type'] ?? 'tcp');
    return _section(
      icon: Icons.alt_route_rounded,
      l10n.serverEditorSectionTransport,
      [
        _choicePills('type', l10n.serverEditorTransportType, kServerTransports),
        if (type == 'ws' || type == 'httpupgrade') ...[
          _textField('path', l10n.serverEditorPath, hint: '/'),
          _textField('host', 'Host'),
          _textField(
            'ed',
            l10n.serverEditorEarlyData,
            hint: '2048',
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          ),
        ],
        if (type == 'xhttp') ...[
          _textField('path', l10n.serverEditorPath, hint: '/'),
          _textField('host', 'Host'),
          _dropdown('mode', l10n.serverEditorMode, const [
            '',
            'auto',
            'packet-up',
            'stream-up',
            'stream-one',
          ]),
          // битый extra полями не показать, его чинят строкой
          if (XhttpExtraFields.parse(_v('extra')) == null) ...[
            _textField(
              'x_padding_bytes',
              l10n.serverEditorPadding,
              hint: '100-1000',
            ),
            _textField('extra', l10n.serverEditorExtra, hint: '{ }'),
          ],
        ],
        if (type == 'grpc') ...[
          _textField('serviceName', l10n.serverEditorServiceName),
          _segmented('mode', l10n.serverEditorMode, const [
            ('', 'gun'),
            ('multi', 'multi'),
          ]),
          _textField('authority', l10n.serverEditorAuthority),
        ],
        if (type == 'kcp') ...[
          // других имён заголовков mkcp ядро не знает и роняет конфиг
          _dropdown('headerType', l10n.serverEditorHeaderType, const [
            '',
            'none',
            'srtp',
            'utp',
            'wechat-video',
            'dtls',
            'wireguard',
            'dns',
          ]),
          _textField('seed', l10n.serverEditorSeed),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _textField(
                  'mtu',
                  'MTU',
                  hint: '1350',
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _textField(
                  'tti',
                  'TTI',
                  hint: '50',
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                ),
              ),
            ],
          ),
        ],
        if (type == 'tcp') ...[
          _segmented('headerType', l10n.serverEditorHeaderType, const [
            ('', '—'),
            ('http', 'http'),
          ]),
          if ((_drop['headerType'] ?? '') == 'http') ...[
            _textField('host', 'Host'),
            _textField('path', l10n.serverEditorPath, hint: '/'),
            _textField('method', l10n.serverEditorHttpMethod, hint: 'GET'),
          ],
        ],
      ],
    );
  }

  EditorLayer _vmessSecuritySection(AppLocalizations l10n) =>
      _section(icon: Icons.shield_rounded, l10n.serverEditorSectionSecurity, [
        _dropdown('scy', l10n.serverEditorMethod, const [
          '',
          'auto',
          'none',
          'zero',
          'aes-128-gcm',
          'chacha20-poly1305',
        ]),
        // в vmess-ссылке REALITY передать нечем
        ..._securityFields(l10n, reality: false),
      ]);

  EditorLayer _ssSection(AppLocalizations l10n) {
    return _section(icon: Icons.dns_rounded, l10n.serverEditorSectionGeneral, [
      _addressPortRow(l10n),
      _dropdown(
        'ss-method-unused',
        l10n.serverEditorMethod,
        const [],
        textFallbackId: 'method',
      ),
      _textField('password', l10n.serverEditorPassword, obscurable: true),
    ]);
  }

  EditorLayer _hysteriaGeneralSection(AppLocalizations l10n) {
    return _section(icon: Icons.dns_rounded, l10n.serverEditorSectionGeneral, [
      _addressPortRow(l10n),
      _textField('auth', l10n.serverEditorAuth, obscurable: true),
    ]);
  }

  EditorLayer _hysteriaTlsSection(AppLocalizations l10n) {
    return _section(
      icon: Icons.shield_rounded,
      l10n.serverEditorSectionSecurity,
      [
        _textField('sni', 'SNI'),
        _fpDropdown(l10n),
        _textField('alpn', l10n.serverEditorAlpn, hint: 'h3'),
        _textField('ech', 'ECH'),
        _textField('pinSHA256', l10n.serverEditorPinSha256),
        _insecureToggle(l10n),
      ],
    );
  }

  EditorLayer _hysteriaExtrasSection(AppLocalizations l10n) {
    final obfs = _drop['obfs'] ?? '';
    return _section(
      icon: Icons.speed_rounded,
      l10n.serverEditorSectionProtocol,
      [
        _dropdown('obfs', l10n.serverEditorObfs, const ['', 'salamander']),
        if (obfs.isNotEmpty)
          _textField(
            'obfs-password',
            l10n.serverEditorObfsPassword,
            obscurable: true,
          ),
        Row(
          children: [
            Expanded(child: _textField('up', l10n.serverEditorUp, hint: '50')),
            const SizedBox(width: 10),
            Expanded(
              child: _textField('down', l10n.serverEditorDown, hint: '200'),
            ),
          ],
        ),
        _textField('mport', l10n.serverEditorMport, hint: '20000-30000'),
        if (_v('mport').isNotEmpty)
          _textField('hop-interval', l10n.serverEditorHopInterval, hint: '30'),
      ],
    );
  }

  Widget _addressPortRow(AppLocalizations l10n) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 3,
          child: _textField('address', l10n.serverEditorAddress),
        ),
        const SizedBox(width: 10),
        Expanded(
          flex: 1,
          child: _textField(
            'port',
            l10n.serverEditorPort,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          ),
        ),
      ],
    );
  }

  Widget _fpDropdown(AppLocalizations l10n) {
    return _dropdown('fp', l10n.serverEditorFingerprint, const [
      '',
      'chrome',
      'firefox',
      'safari',
      'ios',
      'android',
      'edge',
      '360',
      'qq',
      'random',
      'randomized',
    ]);
  }

  Widget _insecureToggle(AppLocalizations l10n) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: SwitchListTile(
        value: _toggle['insecure'] ?? false,
        dense: true,
        contentPadding: EdgeInsets.zero,
        activeThumbColor: AppTheme.accent(context),
        activeTrackColor: AppTheme.accent(context).withValues(alpha: 0.32),
        title: Text(
          l10n.serverEditorAllowInsecure,
          style: Theme.of(
            context,
          ).textTheme.bodyMedium?.copyWith(color: AppTheme.text(context)),
        ),
        onChanged: (v) => setState(() => _toggle['insecure'] = v),
      ),
    );
  }

  static String _protocolLabel(ServerItem server) {
    final clash = server.clashConfig;
    if (clash != null) {
      final proxies = clash.proxies;
      return proxies.length == 1
          ? 'Clash · ${proxies.single['type']}'
          : 'Clash';
    }
    return server.protocol.toUpperCase();
  }

  Widget _identity(ServerItem server, String name, AppLocalizations l10n) {
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 0, 12),
      child: Row(
        children: [
          const ExpressiveIconBadge(icon: Icons.dns_rounded, size: 44),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textDirection: contentDirection(
                    name,
                    fallback: Directionality.of(context),
                  ),
                  textAlign: uiStartAlign(context),
                  style: textTheme
                      .emphasized(textTheme.titleMedium)
                      ?.copyWith(color: AppTheme.text(context)),
                ),
                Text(
                  _protocolLabel(server),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodySmall?.copyWith(
                    color: AppTheme.textLight(context),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: l10n.serversCopyConfig,
            icon: Icon(Icons.copy_rounded, color: AppTheme.textLight(context)),
            onPressed: () => _copyConfig(l10n),
          ),
        ],
      ),
    );
  }

  void _copyConfig(AppLocalizations l10n) {
    String text;
    try {
      text = _rawMode ? _rawCtrl.text.trim() : _buildConfig();
    } catch (_) {
      text = _server?.config ?? '';
    }
    Clipboard.setData(ClipboardData(text: text));
    AppSnack.of(context).showSnackBar(
      SnackBar(
        content: Text(l10n.serversConfigCopied),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(ExpressiveShape.medium),
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Widget _modeSwitch(AppLocalizations l10n) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: ExpressiveConnectedButtons<bool>(
      segments: [
        ExpressiveSegment(
          value: false,
          label: l10n.serverEditorModeFields,
          icon: Icons.tune_rounded,
        ),
        ExpressiveSegment(
          value: true,
          label: l10n.serverEditorModeText,
          icon: Icons.code_rounded,
        ),
      ],
      selected: _rawMode,
      onChanged: (raw) {
        if (raw != _rawMode) _toggleRawMode();
      },
    ),
  );

  EditorLayer _section(
    String title,
    List<Widget> children, {
    required IconData icon,
  }) => EditorLayer(icon, title, children);

  InputDecoration _inputDecoration({
    String? label,
    String? hint,
    BuildContext? context,
  }) {
    final ctx = context ?? this.context;
    final scheme = Theme.of(ctx).colorScheme;
    return InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: Theme.of(
        ctx,
      ).textTheme.bodySmall?.copyWith(color: AppTheme.textLight(ctx)),
      hintStyle: Theme.of(ctx).textTheme.bodySmall?.copyWith(
        color: AppTheme.textLight(ctx).withValues(alpha: 0.4),
      ),
      isDense: true,
      filled: true,
      fillColor: scheme.surfaceContainerHighest,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: ExpressiveShape.radius(ExpressiveShape.medium),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: ExpressiveShape.radius(ExpressiveShape.medium),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: ExpressiveShape.radius(ExpressiveShape.medium),
        borderSide: BorderSide(color: AppTheme.accent(ctx), width: 2),
      ),
    );
  }

  Widget _segmented(
    String id,
    String label,
    List<(String value, String text)> options,
  ) {
    final current = _drop[id] ?? options.first.$1;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 6),
            child: Text(
              label,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: AppTheme.textLight(context),
              ),
            ),
          ),
          ExpressiveConnectedButtons<String>(
            segments: [
              for (final (value, text) in options)
                ExpressiveSegment(value: value, label: text),
            ],
            selected: options.any((o) => o.$1 == current)
                ? current
                : options.first.$1,
            onChanged: (v) => setState(() => _drop[id] = v),
          ),
        ],
      ),
    );
  }

  Widget _textField(
    String id,
    String label, {
    String? hint,
    bool obscurable = false,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TvTextField(
        builder: (ctx, canRequestFocus) => TextField(
          controller: _ctrl(id),
          canRequestFocus: canRequestFocus,
          textDirection: technicalInputDirection,
          style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
            color: AppTheme.text(ctx),
            fontFamily: obscurable ? 'monospace' : null,
          ),
          keyboardType: keyboardType,
          inputFormatters: inputFormatters,
          onChanged: (_) => setState(() {}),
          decoration: _inputDecoration(label: label, hint: hint, context: ctx),
        ),
      ),
    );
  }

  Widget _dropdown(
    String id,
    String label,
    List<String> options, {
    String? textFallbackId,
  }) {
    final isText = textFallbackId != null;
    final current = isText ? _v(textFallbackId) : (_drop[id] ?? '');

    Widget dropdownRow(
      BuildContext ctx,
      String text, {
      required bool selected,
    }) {
      final scheme = Theme.of(ctx).colorScheme;
      final textTheme = Theme.of(ctx).textTheme;
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: selected
            ? BoxDecoration(
                color: scheme.secondaryContainer,
                borderRadius: ExpressiveShape.radius(ExpressiveShape.small),
              )
            : null,
        child: Row(
          children: [
            Expanded(
              child: Text(
                text,
                overflow: TextOverflow.ellipsis,
                style:
                    (selected
                            ? textTheme.emphasized(textTheme.bodyMedium)
                            : textTheme.bodyMedium)
                        ?.copyWith(
                          color: selected
                              ? scheme.onSecondaryContainer
                              : AppTheme.text(ctx),
                        ),
              ),
            ),
            if (selected)
              Icon(
                Icons.check_rounded,
                size: 16,
                color: scheme.onSecondaryContainer,
              ),
          ],
        ),
      );
    }

    var opts = options;
    if (isText) {
      opts = const [
        'aes-256-gcm',
        'aes-128-gcm',
        'chacha20-ietf-poly1305',
        'xchacha20-ietf-poly1305',
        '2022-blake3-aes-128-gcm',
        '2022-blake3-aes-256-gcm',
        '2022-blake3-chacha20-poly1305',
        'none',
      ];
    }
    if (!opts.contains(current)) {
      opts = [current, ...opts];
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: DropdownButtonFormField<String>(
        // ключ от значения: initialValue сам не обновляется после повторного разбора
        key: ValueKey('dd-$id-$current'),
        initialValue: current,
        isExpanded: true,
        dropdownColor: AppTheme.card(context),
        style: Theme.of(
          context,
        ).textTheme.bodyMedium?.copyWith(color: AppTheme.text(context)),
        icon: Icon(
          Icons.expand_more_rounded,
          size: 18,
          color: AppTheme.textLight(context),
        ),
        decoration: _inputDecoration(label: label),
        selectedItemBuilder: (context) => [
          for (final o in opts)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                o.isEmpty ? '—' : o,
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              ),
            ),
        ],
        items: [
          for (final o in opts)
            DropdownMenuItem(
              value: o,
              child: dropdownRow(
                context,
                o.isEmpty ? '—' : o,
                selected: o == current,
              ),
            ),
        ],
        onChanged: (v) {
          if (v == null) return;
          setState(() {
            if (isText) {
              _ctrl(textFallbackId).text = v;
            } else {
              _drop[id] = v;
            }
          });
        },
      ),
    );
  }

  // выбор из нескольких коротких значений: всё видно сразу, текущее с галочкой, а не спрятано в выпадающий список
  Widget _choicePills(String id, String label, List<String> options) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final current = _drop[id] ?? '';
    final all = [...options, if (!options.contains(current)) current];
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 4, bottom: 6),
            child: Text(
              label,
              style: textTheme.bodySmall?.copyWith(
                color: AppTheme.textLight(context),
              ),
            ),
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final o in all)
                Material(
                  // те же цвета, что у ExpressiveConnectedButtons: выбор на экране выглядит одинаково
                  color: o == current
                      ? scheme.primary
                      : scheme.surfaceContainerHighest,
                  shape: const StadiumBorder(),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: o == current
                        ? null
                        : () {
                            AppHaptics.selection();
                            setState(() => _drop[id] = o);
                          },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (o == current) ...[
                            Icon(
                              Icons.check_rounded,
                              size: 16,
                              color: scheme.onPrimary,
                            ),
                            const SizedBox(width: 6),
                          ],
                          Text(
                            o.isEmpty ? '—' : o,
                            style:
                                (o == current
                                        ? textTheme.emphasized(
                                            textTheme.labelLarge,
                                          )
                                        : textTheme.labelLarge)
                                    ?.copyWith(
                                      color: o == current
                                          ? scheme.onPrimary
                                          : scheme.onSurfaceVariant,
                                    ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RawConfigTextController extends TextEditingController {
  // на сотнях килобайт Clash YAML однобуквенный запрос даёт тысячи совпадений: подсвечиваем окно вокруг текущего
  static const int _maxHighlightedMatches = 400;

  String _query = '';
  int _activeIndex = 0;
  String? _cachedText;
  String? _cachedQuery;
  List<TextRange> _cachedMatches = const [];

  String get query => _query;
  int get activeIndex => _activeIndex;

  List<TextRange> get matches {
    final currentText = text;
    if (_cachedText == currentText && _cachedQuery == _query) {
      return _cachedMatches;
    }
    _cachedText = currentText;
    _cachedQuery = _query;
    if (_query.isEmpty || currentText.isEmpty) {
      _cachedMatches = const [];
      _activeIndex = 0;
      return _cachedMatches;
    }
    final pattern = RegExp(RegExp.escape(_query), caseSensitive: false);
    final found = <TextRange>[
      for (final m in pattern.allMatches(currentText))
        if (m.end > m.start) TextRange(start: m.start, end: m.end),
    ];
    _cachedMatches = found;
    if (_activeIndex >= found.length) {
      _activeIndex = found.isEmpty ? 0 : found.length - 1;
    }
    return found;
  }

  TextRange? get activeMatch {
    final list = matches;
    if (list.isEmpty) return null;
    final idx = _activeIndex.clamp(0, list.length - 1);
    return list[idx];
  }

  void setQuery(String next) {
    if (_query == next) return;
    _query = next;
    _activeIndex = 0;
    notifyListeners();
  }

  void stepMatch(int delta) {
    final list = matches;
    if (list.isEmpty) return;
    _activeIndex = (_activeIndex + delta) % list.length;
    if (_activeIndex < 0) _activeIndex += list.length;
    notifyListeners();
  }

  void clampActiveIndex() {
    final list = matches;
    if (list.isEmpty) {
      _activeIndex = 0;
    } else if (_activeIndex >= list.length) {
      _activeIndex = list.length - 1;
    }
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final all = matches;
    if (all.isEmpty) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }

    final src = text;
    final activeIdx = _activeIndex.clamp(0, all.length - 1);
    final half = _maxHighlightedMatches ~/ 2;
    final winStart = math.max(
      0,
      math.min(activeIdx - half, all.length - _maxHighlightedMatches),
    );
    final winEnd = math.min(all.length, winStart + _maxHighlightedMatches);

    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final passiveBg = dark
        ? scheme.tertiaryContainer.withValues(alpha: 0.55)
        : scheme.primaryContainer.withValues(alpha: 0.85);
    final passiveFg = dark
        ? scheme.onTertiaryContainer
        : scheme.onPrimaryContainer;
    final activeBg = dark ? scheme.primary : scheme.tertiaryContainer;
    final activeFg = dark ? scheme.onPrimary : scheme.onTertiaryContainer;

    final hasComposing =
        withComposing &&
        value.isComposingRangeValid &&
        !value.composing.isCollapsed;
    final composing = value.composing;

    final cuts = <int>{0, src.length};
    for (var i = winStart; i < winEnd; i++) {
      cuts.add(all[i].start);
      cuts.add(all[i].end);
    }
    if (hasComposing) {
      cuts.add(composing.start);
      cuts.add(composing.end);
    }
    final points = cuts.toList()..sort();

    final spans = <TextSpan>[];
    var matchPtr = winStart;
    for (var i = 0; i + 1 < points.length; i++) {
      final a = points[i];
      final b = points[i + 1];
      if (a >= b) continue;
      while (matchPtr < winEnd && all[matchPtr].end <= a) {
        matchPtr++;
      }
      final inMatch =
          matchPtr < winEnd &&
          all[matchPtr].start <= a &&
          all[matchPtr].end >= b;
      final isActive = inMatch && matchPtr == activeIdx;
      final inComposing =
          hasComposing && composing.start <= a && composing.end >= b;

      TextStyle? segStyle;
      if (inMatch) {
        segStyle = TextStyle(
          backgroundColor: isActive ? activeBg : passiveBg,
          color: isActive ? activeFg : passiveFg,
          fontWeight: isActive ? FontWeight.w700 : null,
          decoration: inComposing ? TextDecoration.underline : null,
        );
      } else if (inComposing) {
        segStyle = const TextStyle(decoration: TextDecoration.underline);
      }
      spans.add(TextSpan(text: src.substring(a, b), style: segStyle));
    }

    return TextSpan(style: style, children: spans);
  }
}

class _FillOrScrollColumn extends MultiChildRenderObjectWidget {
  _FillOrScrollColumn({
    required this.viewportHeight,
    required this.minFillHeight,
    required Widget top,
    required Widget fill,
    required Widget bottom,
  }) : super(children: [top, fill, bottom]);

  final double viewportHeight;
  final double minFillHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFillOrScrollColumn(
        viewportHeight: viewportHeight,
        minFillHeight: minFillHeight,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFillOrScrollColumn renderObject,
  ) {
    renderObject
      ..viewportHeight = viewportHeight
      ..minFillHeight = minFillHeight;
  }
}

class _FillOrScrollParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderFillOrScrollColumn extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _FillOrScrollParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _FillOrScrollParentData> {
  _RenderFillOrScrollColumn({
    required double viewportHeight,
    required double minFillHeight,
  }) : _viewportHeight = viewportHeight,
       _minFillHeight = minFillHeight;

  double _viewportHeight;
  double get viewportHeight => _viewportHeight;
  set viewportHeight(double value) {
    if (_viewportHeight == value) return;
    _viewportHeight = value;
    markNeedsLayout();
  }

  double _minFillHeight;
  double get minFillHeight => _minFillHeight;
  set minFillHeight(double value) {
    if (_minFillHeight == value) return;
    _minFillHeight = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _FillOrScrollParentData) {
      child.parentData = _FillOrScrollParentData();
    }
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    var width = 0.0;
    var child = firstChild;
    while (child != null) {
      width = math.max(width, child.getMinIntrinsicWidth(height));
      child = childAfter(child);
    }
    return width;
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    var width = 0.0;
    var child = firstChild;
    while (child != null) {
      width = math.max(width, child.getMaxIntrinsicWidth(height));
      child = childAfter(child);
    }
    return width;
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    final top = firstChild!;
    final fill = childAfter(top)!;
    final bottom = childAfter(fill)!;
    final topH = top.getMinIntrinsicHeight(width);
    final botH = bottom.getMinIntrinsicHeight(width);
    final fillMinH = math.max(_minFillHeight, fill.getMinIntrinsicHeight(width));
    final fillH = math.max(fillMinH, _viewportHeight - topH - botH);
    return topH + fillH + botH;
  }

  @override
  double computeMaxIntrinsicHeight(double width) =>
      computeMinIntrinsicHeight(width);

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      defaultComputeDistanceToFirstActualBaseline(baseline);

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final top = firstChild!;
    final fill = childAfter(top)!;
    final bottom = childAfter(fill)!;
    final w = constraints.maxWidth;
    final loose = BoxConstraints(minWidth: w, maxWidth: w);
    final topBase = top.getDryBaseline(loose, baseline);
    if (topBase != null) return topBase;
    final topSize = top.getDryLayout(loose);
    final bottomSize = bottom.getDryLayout(loose);
    final fillH = math.max(
      _minFillHeight,
      _viewportHeight - topSize.height - bottomSize.height,
    );
    final fillTight = BoxConstraints.tightFor(width: w, height: fillH);
    final fillBase = fill.getDryBaseline(fillTight, baseline);
    if (fillBase != null) return topSize.height + fillBase;
    final botBase = bottom.getDryBaseline(loose, baseline);
    if (botBase != null) return topSize.height + fillH + botBase;
    return null;
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final top = firstChild!;
    final fill = childAfter(top)!;
    final bottom = childAfter(fill)!;
    final w = constraints.maxWidth;
    final loose = BoxConstraints(minWidth: w, maxWidth: w);
    final topSize = top.getDryLayout(loose);
    final bottomSize = bottom.getDryLayout(loose);
    final fillH = math.max(
      _minFillHeight,
      _viewportHeight - topSize.height - bottomSize.height,
    );
    final fillSize = fill.getDryLayout(
      BoxConstraints.tightFor(width: w, height: fillH),
    );
    return constraints.constrain(
      Size(w, topSize.height + fillSize.height + bottomSize.height),
    );
  }

  @override
  void performLayout() {
    final top = firstChild!;
    final fill = childAfter(top)!;
    final bottom = childAfter(fill)!;
    final w = constraints.maxWidth;
    final loose = BoxConstraints(minWidth: w, maxWidth: w);
    top.layout(loose, parentUsesSize: true);
    bottom.layout(loose, parentUsesSize: true);
    final fillH = math.max(
      _minFillHeight,
      _viewportHeight - top.size.height - bottom.size.height,
    );
    fill.layout(
      BoxConstraints.tightFor(width: w, height: fillH),
      parentUsesSize: true,
    );
    (top.parentData! as _FillOrScrollParentData).offset = Offset.zero;
    (fill.parentData! as _FillOrScrollParentData).offset = Offset(
      0,
      top.size.height,
    );
    (bottom.parentData! as _FillOrScrollParentData).offset = Offset(
      0,
      top.size.height + fill.size.height,
    );
    size = constraints.constrain(
      Size(w, top.size.height + fill.size.height + bottom.size.height),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

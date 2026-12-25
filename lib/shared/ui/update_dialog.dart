import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:dio/dio.dart' show CancelToken;
import 'package:keqdroid/shared/ui/expressive.dart';

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:keqdroid/shared/extensions/build_context_l10n.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../providers/providers.dart';
import '../../services/resume_after_update.dart';
import '../../services/update_download_notice.dart';
import '../../services/update_service.dart';
import '../../tunnel/local_port_plan.dart';
import '../../tunnel/tunnel_state.dart';
import 'package:keqdroid/shared/ui/liquid_toast.dart';

class UpdatePrompt {
  UpdatePrompt._();

  static String? promptedVersionThisSession;

  static void markShown(String version) => promptedVersionThisSession = version;

  static const _prefAutoPromptedAt = 'update_auto_prompted_at';

  // проверка обновлений идёт как раньше, реже только окно, иначе карточка версии называла бы старую версию
  // актуальной; если часы ушли назад, отметке верить нельзя
  static Future<bool> autoPromptDue(int days) async {
    final prefs = await SharedPreferences.getInstance();
    final last = prefs.getInt(_prefAutoPromptedAt);
    if (last == null) return true;
    final since = DateTime.now().difference(
      DateTime.fromMillisecondsSinceEpoch(last),
    );
    return since.isNegative || since >= Duration(days: days);
  }

  static Future<void> markAutoPrompted() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(
      _prefAutoPromptedAt,
      DateTime.now().millisecondsSinceEpoch,
    );
  }
}

Future<void> autoPromptForUpdate(
  BuildContext context,
  UpdateInfo info, {
  required int days,
}) async {
  if (await UpdateService.isSkipped(info.latestVersion)) return;
  if (!await UpdatePrompt.autoPromptDue(days)) return;
  if (!context.mounted) return;
  await UpdatePrompt.markAutoPrompted();
  if (!context.mounted) return;
  await showUpdateDialog(context, info);
}

bool shouldAutoPromptForUpdate(
  AsyncValue<UpdateInfo?>? prev,
  AsyncValue<UpdateInfo?> next,
) {
  final info = next.value;
  if (info == null) return false;
  if (UpdatePrompt.promptedVersionThisSession == info.latestVersion) {
    return false;
  }

  final prevInfo = prev?.value;
  if (prevInfo?.latestVersion == info.latestVersion) return false;

  if (prevInfo != null && prev?.isLoading != true) return false;

  return true;
}

// в шапке релиза лежат плитки скачивания, а без разметки их пробелы и &nbsp; превращались в блок кода
String sanitizeReleaseNotes(String raw) {
  var text = raw.replaceAll('\r\n', '\n');
  final codeSpans = <String>[];
  text = text.replaceAllMapped(RegExp(r'```[\s\S]*?```|`[^`\n]+`'), (m) {
    final index = codeSpans.length;
    codeSpans.add(m.group(0)!);
    return '\u0000CODE$index\u0000';
  });

  text = text
      .replaceAll(RegExp(r'<!--[\s\S]*?-->'), '')
      .replaceAll(
        RegExp(
          r'<div\b[^>]*\balign\s*=\s*["\x27]?center["\x27]?[^>]*>[\s\S]*?</div>',
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(
        RegExp(r'<table\b[^>]*>[\s\S]*?</table>', caseSensitive: false),
        '',
      )
      .replaceAll(
        RegExp(r'<picture\b[^>]*>[\s\S]*?</picture>', caseSensitive: false),
        '',
      )
      .replaceAll(
        RegExp(r'<a\b[^>]*>\s*(?:<img\b[^>]*>\s*)+</a>', caseSensitive: false),
        '',
      )
      .replaceAll(RegExp(r'\[!\[[^\]]*\]\([^)]*\)\]\([^)]*\)'), '')
      .replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), '')
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'</?p\b[^>]*>', caseSensitive: false), '\n')
      .replaceAll(
        RegExp(r'</?(?:details|summary)\b[^>]*>', caseSensitive: false),
        '\n',
      )
      .replaceAll(RegExp(r'<h[1-6]\b[^>]*>', caseSensitive: false), '\n## ')
      .replaceAll(RegExp(r'</h[1-6]>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[a-zA-Z!/][^>]*>'), '')
      .replaceAll(RegExp(r'&nbsp;|&#160;|&#xa0;', caseSensitive: false), ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll(RegExp(r'&#39;|&apos;', caseSensitive: false), "'")
      .replaceAll('&amp;', '&')
      .replaceAll(RegExp(r'^[ \t]+$', multiLine: true), '')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();

  return text.replaceAllMapped(
    RegExp(r'\u0000CODE(\d+)\u0000'),
    (m) => codeSpans[int.parse(m.group(1)!)],
  );
}

bool _updateDialogOpen = false;

Future<void> showUpdateDialog(BuildContext context, UpdateInfo info) async {
  if (_updateDialogOpen) return;
  _updateDialogOpen = true;
  UpdatePrompt.markShown(info.latestVersion);
  try {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _UpdateDialog(info: info),
    );
  } finally {
    _updateDialogOpen = false;
  }
}

class _UpdateDialog extends ConsumerStatefulWidget {
  final UpdateInfo info;

  const _UpdateDialog({required this.info});

  @override
  ConsumerState<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends ConsumerState<_UpdateDialog> {
  bool _downloading = false;
  bool _applying = false;
  double _progress = 0;
  int _runId = 0;
  CancelToken? _cancelToken;
  UpdateDownloadNotice? _notice;

  @override
  void dispose() {
    if (_downloading && !_applying) {
      _cancelToken?.cancel('disposed');
      final notice = _notice;
      if (notice != null) unawaited(notice.cancelled());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final accent = cs.primary;
    final textColor = cs.onSurface;
    final subtitleColor = cs.onSurfaceVariant;
    final primaryLabel = widget.info.openInBrowser
        ? context.l10n.updateOpenDownload
        : context.l10n.updateActionNow;
    final cancelLabel = context.l10n.updateActionCancel;
    final showCancel = _downloading && !widget.info.openInBrowser;
    final notes = widget.info.releaseNotes;
    final sanitizedNotes = notes != null && notes.isNotEmpty
        ? sanitizeReleaseNotes(notes)
        : null;

    return PopScope<void>(
      canPop: !_downloading,
      child: AlertDialog(
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.15),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.system_update_rounded, color: accent, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(child: Text(context.l10n.updateTitle)),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'v${widget.info.displayCurrentVersion} → v${widget.info.displayLatestVersion}',
                style: TextStyle(fontWeight: FontWeight.w600, color: textColor),
              ),
              const SizedBox(height: 4),
              Text(
                context.l10n.updateSizeLabel(widget.info.formattedSize),
                style: Theme.of(
                  context,
                ).textTheme.bodyMedium?.copyWith(color: subtitleColor),
              ),
              if (sanitizedNotes != null && sanitizedNotes.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  context.l10n.updateWhatsNew,
                  style: Theme.of(
                    context,
                  ).textTheme.titleSmall?.copyWith(color: textColor),
                ),
                const SizedBox(height: 6),
                Container(
                  constraints: const BoxConstraints(maxHeight: 140),
                  decoration: BoxDecoration(
                    color: Theme.of(
                      context,
                    ).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(ExpressiveShape.medium),
                  ),
                  padding: const EdgeInsets.all(10),
                  child: SingleChildScrollView(
                    child: MarkdownBody(
                      data: sanitizedNotes,
                      shrinkWrap: true,
                      softLineBreak: true,
                      selectable: true,
                      imageBuilder: (_, _, _) => const SizedBox.shrink(),
                      styleSheet: MarkdownStyleSheet(
                        p: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: subtitleColor,
                          height: 1.4,
                        ),
                        h1: Theme.of(
                          context,
                        ).textTheme.titleSmall?.copyWith(color: textColor),
                        h2: Theme.of(
                          context,
                        ).textTheme.titleSmall?.copyWith(color: textColor),
                        h3: Theme.of(
                          context,
                        ).textTheme.labelMedium?.copyWith(color: textColor),
                        listBullet: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(color: subtitleColor, height: 1.4),
                        listIndent: 16,
                        strong: Theme.of(
                          context,
                        ).textTheme.labelMedium?.copyWith(color: subtitleColor),
                        em: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: subtitleColor,
                          fontStyle: FontStyle.italic,
                        ),
                        a: TextStyle(color: accent),
                        code: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: subtitleColor,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                  ),
                ),
              ],
              if (_downloading) ...[
                const SizedBox(height: 16),
                LinearProgressIndicator(
                  value: _applying || _progress <= 0 ? null : _progress,
                  borderRadius: BorderRadius.circular(
                    ExpressiveShape.extraSmall,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  _statusLabel(context),
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: subtitleColor),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _downloading
                ? null
                : () async {
                    await UpdateService.skipVersion(widget.info.latestVersion);
                    if (context.mounted) Navigator.pop(context);
                  },
            child: Text(
              context.l10n.updateActionSkip,
              style: TextStyle(color: subtitleColor),
            ),
          ),
          TextButton(
            onPressed: _downloading ? null : () => Navigator.pop(context),
            child: Text(context.l10n.updateActionLater),
          ),
          FilledButton(
            onPressed: showCancel
                ? (_applying ? null : _cancelDownload)
                : (_downloading ? null : _downloadAndInstall),
            style: FilledButton.styleFrom(
              backgroundColor: showCancel ? cs.secondaryContainer : accent,
              foregroundColor: showCancel
                  ? cs.onSecondaryContainer
                  : cs.onPrimary,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(ExpressiveShape.medium),
              ),
            ),
            // процент живёт под полосой, а ширина кнопки держит обе подписи: при крупном
            // шрифте и смене "Обновить" на "Отмена" ряд кнопок не прыгает
            child: _StableActionLabel(
              active: showCancel ? cancelLabel : primaryLabel,
              other: showCancel ? primaryLabel : cancelLabel,
            ),
          ),
        ],
      ),
    );
  }

  String _statusLabel(BuildContext context) {
    if (_applying) return context.l10n.updateApplying;
    if (_progress > 0) return '${(_progress * 100).toInt()}%';
    return context.l10n.settingsDownloading;
  }

  void _cancelDownload() {
    if (!_downloading || _applying) return;
    _runId++;
    final token = _cancelToken;
    final notice = _notice;
    _cancelToken = null;
    _notice = null;
    token?.cancel('cancelled');
    if (notice != null) unawaited(notice.cancelled());
    setState(() {
      _downloading = false;
      _applying = false;
      _progress = 0;
    });
  }

  Future<void> _downloadAndInstall() async {
    final runId = ++_runId;
    final token = CancelToken();
    final container = ProviderScope.containerOf(context, listen: false);
    final notice = UpdateDownloadNotice.supported && !widget.info.openInBrowser
        ? UpdateDownloadNotice(context.l10n, widget.info.displayLatestVersion)
        : null;
    setState(() {
      _downloading = true;
      _applying = false;
      _progress = 0;
      _cancelToken = token;
      _notice = notice;
    });
    if (notice != null) unawaited(notice.started());

    try {
      final vpn = container.read(vpnStateProvider).value;
      final settings = await container.read(storageProvider).getSettings();
      if (!mounted || _runId != runId || token.isCancelled) return;
      final restarting = await UpdateService.downloadAndInstall(
        widget.info,
        viaLocalProxy: vpn?.status == VpnStatus.connected,
        // порт сессии: если настроенный был занят, ядро слушает другой
        httpPort: ActiveLocalPorts().httpPortOr(settings.httpPort),
        cancelToken: token,
        onProgress: (received, total) {
          if (total <= 0 || _runId != runId || token.isCancelled) return;
          notice?.progress(received / total);
          if (mounted) setState(() => _progress = received / total);
        },
        onApplying: () {
          if (!mounted || _runId != runId || token.isCancelled) return;
          setState(() => _applying = true);
        },
        beforeInstaller: notice?.downloaded,
        // только перед самым выходом: путь через браузер этот колбэк не зовёт
        beforeRestart:
            Platform.isWindows || Platform.isLinux || Platform.isMacOS
            ? () async {
                if (mounted && _runId == runId) {
                  setState(() => _applying = true);
                }
                final status = container.read(vpnStateProvider).value?.status;
                if (status == VpnStatus.connected ||
                    status == VpnStatus.connecting) {
                  await ResumeAfterUpdate.mark();
                }
                await container.read(vpnStateProvider.notifier).disconnect();
              }
            : null,
      );
      if (!mounted || _runId != runId) return;
      if (restarting) return;
      setState(() {
        _downloading = false;
        _cancelToken = null;
        _notice = null;
      });
      Navigator.pop(context);
    } catch (e) {
      if (UpdateService.isCancelled(e, token) || _runId != runId) {
        await notice?.cancelled();
        if (mounted && _runId == runId) {
          setState(() {
            _downloading = false;
            _applying = false;
            _progress = 0;
            _cancelToken = null;
            _notice = null;
          });
        }
        return;
      }
      await notice?.failed();
      if (mounted && _runId == runId) {
        setState(() {
          _downloading = false;
          _applying = false;
          _cancelToken = null;
          _notice = null;
        });
        AppSnack.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.settingsDownloadFailed('$e'))),
        );
      }
    }
  }
}

class _StableActionLabel extends StatelessWidget {
  final String active;
  final String other;

  const _StableActionLabel({required this.active, required this.other});

  static double _measure(
    String text,
    TextStyle style,
    TextDirection direction,
    TextScaler scaler,
    Locale? locale,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: direction,
      textScaler: scaler,
      locale: locale,
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style;
    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    final minWidth = math.max(
      _measure(active, style, direction, scaler, locale),
      _measure(other, style, direction, scaler, locale),
    );
    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: minWidth),
      child: Text(active, textAlign: TextAlign.center),
    );
  }
}

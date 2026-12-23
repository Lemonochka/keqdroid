part of '../subscriptions_tab.dart';

void showSubscriptionEditSheet(
  BuildContext context,
  WidgetRef ref,
  Subscription sub,
) => _showSubscriptionEditSheet(context, ref, sub);

void _showSubscriptionEditSheet(
  BuildContext context,
  WidgetRef ref,
  Subscription sub,
) {
  final snack = AppSnack.of(context);
  unawaited(
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _SubscriptionEditSheet(sub: sub, snack: snack),
    ),
  );
}

class _SubscriptionEditSheet extends ConsumerStatefulWidget {
  const _SubscriptionEditSheet({required this.sub, required this.snack});

  final Subscription sub;
  final AppSnack snack;

  @override
  ConsumerState<_SubscriptionEditSheet> createState() =>
      _SubscriptionEditSheetState();
}

class _SubscriptionEditSheetState
    extends ConsumerState<_SubscriptionEditSheet> {
  late final _nameCtrl = TextEditingController(text: widget.sub.name);
  late final _urlCtrl = TextEditingController(text: widget.sub.url);
  late var _identity = widget.sub.fetchIdentity;
  late var _excludedProtocols = widget.sub.excludedProtocols;
  String? _editError;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }

  Widget _inputField(
    TextEditingController ctrl,
    String label,
    String hint, {
    int maxLines = 1,
    Widget? suffix,
    bool technical = false,
  }) {
    return TvTextField(
      radius: BorderRadius.circular(ExpressiveShape.large),
      builder: (fieldCtx, canRequestFocus) {
        final fieldText = AppTheme.text(fieldCtx);
        final fieldLight = AppTheme.textLight(fieldCtx);
        final fieldCard = AppTheme.card(fieldCtx);
        final fieldAccent = AppTheme.accent(fieldCtx);
        return TextField(
          controller: ctrl,
          canRequestFocus: canRequestFocus,
          maxLines: maxLines,
          textDirection: technical ? technicalInputDirection : null,
          style: Theme.of(
            fieldCtx,
          ).textTheme.bodyMedium?.copyWith(color: fieldText),
          decoration: InputDecoration(
            labelText: label,
            hintText: hint,
            suffixIcon: suffix,
            labelStyle: TextStyle(color: fieldLight),
            hintStyle: Theme.of(fieldCtx).textTheme.bodySmall?.copyWith(
              color: fieldLight.withValues(alpha: 0.5),
            ),
            filled: true,
            fillColor: fieldCard,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 14,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(ExpressiveShape.large),
              borderSide: BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(ExpressiveShape.large),
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(ExpressiveShape.large),
              borderSide: BorderSide(color: fieldAccent, width: 2),
            ),
          ),
        );
      },
    );
  }

  Future<void> _save() async {
    final newName = _nameCtrl.text.trim();
    final newUrl = _urlCtrl.text.trim();
    if (newUrl.isEmpty && !widget.sub.isLocal) return;
    try {
      await ref
          .read(subscriptionsProvider.notifier)
          .editMeta(
            widget.sub.id,
            name: newName.isNotEmpty ? newName : null,
            resetName: newName.isEmpty,
            url: widget.sub.isLocal ? null : newUrl,
            fetchIdentity: _identity,
            excludedProtocols: _excludedProtocols,
          );
    } catch (e) {
      // без catch ошибка уходит в zone, и Save молча ничего не делает
      if (mounted) {
        setState(() => _editError = friendlyError(e, context));
      }
      return;
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final sub = widget.sub;
    final textColor = AppTheme.text(context);
    final accentContainerColor = AppTheme.accentContainer(context);
    final onAccentContainerColor = AppTheme.onAccentContainer(context);
    final counts = _protocolCountsOf(sub, ref);

    return ScrollableSheetBody(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: double.infinity,
            child: Text(
              l10n.subscriptionsEditSubscription,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme
                  .emphasized(Theme.of(context).textTheme.titleLarge)
                  ?.copyWith(color: textColor),
            ),
          ),
          const SizedBox(height: 20),
          _inputField(_nameCtrl, l10n.subscriptionNameLabel, sub.name),
          if (!sub.isLocal) ...[
            const SizedBox(height: 10),
            _inputField(
              _urlCtrl,
              l10n.subscriptionUrlLabel,
              sub.url,
              maxLines: 2,
              technical: true,
              suffix: Builder(
                builder: (btnCtx) => IconButton(
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  tooltip: l10n.subscriptionsCopyUrl,
                  style: TvFocus.iconButtonStyle(
                    btnCtx,
                    color: AppTheme.textLight(btnCtx),
                  ),
                  onPressed: () {
                    unawaited(Clipboard.setData(ClipboardData(text: _urlCtrl.text)));
                    widget.snack.showSnackBar(
                      SnackBar(
                        content: Text(l10n.subscriptionsUrlCopied),
                        backgroundColor: textColor,
                        behavior: SnackBarBehavior.floating,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            ExpressiveShape.medium,
                          ),
                        ),
                        duration: const Duration(seconds: 2),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 12),
            _IdentityTile(
              identity: _identity,
              onTap: () async {
                final picked = await _showIdentitySheet(
                  context,
                  initial: _identity,
                );
                if (picked == null || !mounted) return;
                setState(() => _identity = picked);
              },
            ),
          ],
          if (counts.length >= 2)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: _ProtocolsTile(
                counts: counts,
                excluded: _excludedProtocols,
                onTap: () async {
                  final picked = await _showProtocolsSheet(
                    context,
                    counts: counts,
                    excluded: _excludedProtocols,
                  );
                  if (picked == null || !mounted) return;
                  setState(() => _excludedProtocols = picked);
                },
              ),
            ),
          if (_editError != null) ...[
            const SizedBox(height: 8),
            Text(
              _editError!,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: AppTheme.red(context)),
            ),
          ],
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            height: 56,
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: accentContainerColor,
                foregroundColor: onAccentContainerColor,
              ),
              onPressed: _save,
              child: Text(
                l10n.subscriptionsSave,
                style: Theme.of(
                  context,
                ).textTheme.emphasized(Theme.of(context).textTheme.labelLarge),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

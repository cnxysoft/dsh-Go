// Reusable UI for interrupted prior-process phone/shell tasks:
// - [PhoneTaskInterruptionCard]: shown on both PhoneControlScreen and AndroidShellPage
//   with human-readable timestamp, session title, and tool/command context.
// - [PhoneInterruptionHost]: quiet glass capsule under the chat header so the user
//   sees the lock right away and can inspect + acknowledge in place without hunting Settings.

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../runtime/background_net.dart' show backgroundNetProvider;
import '../../state/phone_state.dart';
import '../../state/sessions_state.dart';
import '../chat/chat_header.dart';
import '../common/app_dialog.dart';
import '../common/brief_notice.dart';
import '../common/list_page_row.dart';
import '../notify/background_net_host.dart' show BackgroundLinePill;
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'phone_widgets.dart';

String _two(int n) => n.toString().padLeft(2, '0');

String? _formatTimestamp(int? millis) {
  if (millis == null || millis <= 0) return null;
  final dt = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
  return '${_two(dt.month)}-${_two(dt.day)} ${_two(dt.hour)}:${_two(dt.minute)}';
}

String? _sessionTitle(WidgetRef ref, String? sessionId) {
  if (sessionId == null || sessionId.isEmpty) return null;
  // Never start the global sessions watcher solely to decorate an interruption banner.
  final list = ref.exists(sessionsProvider) ? ref.read(sessionsProvider).value : null;
  if (list == null) return null;
  for (final SessionSummary s in list) {
    if (s.sessionId == sessionId) {
      final title = s.title?.trim();
      return (title != null && title.isNotEmpty) ? title : null;
    }
  }
  return null;
}

/// One concise line describing an interrupted task for human inspection.
String formatInterruptionDetail(WidgetRef ref, PhoneTaskInterruptionDetail detail, {bool chinese = true}) {
  final time = _formatTimestamp(detail.startedAt);
  final session = _sessionTitle(ref, detail.sessionId);
  final tool = detail.tool;
  final summary = detail.summary;
  final action = switch ((tool, summary)) {
    (final t?, final s?) => chinese ? '$t（$s）' : '$t ($s)',
    (final t?, null) => t,
    (null, final s?) => s,
    _ => null,
  };
  return [?time, ?session, ?action].join(' · ');
}

/// Short label for the chat-header capsule.
String _pillLabel(WidgetRef ref, L10n l10n, PhoneTaskInterruption interruption) {
  final first = interruption.details.firstOrNull;
  if (first == null) return l10n.phoneInterruptionBannerShort;
  final time = _formatTimestamp(first.startedAt);
  final parts = [?time, ?first.tool];
  if (parts.isEmpty) return l10n.phoneInterruptionBannerShort;
  return l10n.phoneInterruptionBanner(parts.join(' · '));
}

String _subtitleFor(WidgetRef ref, L10n l10n, PhoneTaskInterruption interruption) {
  final base = switch (interruption.state) {
    'loading' => l10n.phoneInterruptionLoading,
    'corrupt' => l10n.phoneInterruptionCorrupt,
    'error' => l10n.phoneInterruptionStorageError,
    _ => l10n.phoneInterruptionHint(interruption.count),
  };
  if (interruption.state != 'ready' || interruption.details.isEmpty) return base;
  final chinese = l10n.localeName.startsWith('zh');
  final lines = interruption.details
      .take(3)
      .map((d) => formatInterruptionDetail(ref, d, chinese: chinese))
      .where((line) => line.isNotEmpty)
      .map((line) => '• $line')
      .toList(growable: false);
  if (lines.isEmpty) return base;
  return '$base\n\n${l10n.phoneInterruptionDetailsHeading}\n${lines.join('\n')}';
}

String _actionLabelFor(L10n l10n, PhoneTaskInterruption interruption) => interruption.state == 'corrupt'
    ? l10n.phoneInterruptionRebuild
    : interruption.canAcknowledge
    ? l10n.phoneInterruptionAcknowledge
    : l10n.phoneInterruptionRetry;

/// Shared card for [PhoneControlScreen] and [AndroidShellPage].
class PhoneTaskInterruptionCard extends ConsumerWidget {
  const PhoneTaskInterruptionCard({
    super.key,
    required this.interruption,
    required this.ready,
    required this.busy,
    required this.onAction,
    this.margin = const EdgeInsets.fromLTRB(16, 0, 16, 0),
  });

  final PhoneTaskInterruption interruption;
  final bool ready;
  final bool busy;
  final VoidCallback onAction;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    return ListPageCard(
      margin: margin,
      children: [
        ListPageRow(
          key: const ValueKey('phone-task-interruption'),
          icon: AppIcons.paused,
          title: l10n.phoneInterruptionTitle,
          subtitle: _subtitleFor(ref, l10n, interruption),
          subtitleMaxLines: 12,
          trailing: interruption.state == 'loading'
              ? null
              : FixButton(
                  key: const ValueKey('phone-task-interruption-action'),
                  label: _actionLabelFor(l10n, interruption),
                  onPressed: !ready || busy ? null : onAction,
                ),
        ),
      ],
    );
  }
}

/// Runs the native acknowledge / retry action for [interruption] and shows a brief
/// failure toast if the native write did not succeed.
Future<bool> runPhoneInterruptionAction(
  BuildContext context,
  WidgetRef ref,
  PhoneTaskInterruption interruption,
) async {
  final phone = ref.read(phoneProvider.notifier);
  final token = interruption.batchToken;
  final ok = token == null
      ? await phone.retryTaskInterruptionStorage()
      : await phone.acknowledgeTaskInterruption(token);
  if (!ok && context.mounted) {
    showBriefNotice(context, context.l10n.phoneInterruptionActionFailed);
  }
  return ok;
}

/// Mounted inside [HomeShell] on Android: surfaces an unacknowledged prior-process
/// interruption right under the chat header so the user doesn't have to guess why
/// phone control or android_shell is blocked.
class PhoneInterruptionHost extends ConsumerStatefulWidget {
  const PhoneInterruptionHost({super.key});

  @override
  ConsumerState<PhoneInterruptionHost> createState() => _PhoneInterruptionHostState();
}

class _PhoneInterruptionHostState extends ConsumerState<PhoneInterruptionHost> {
  final _chatOnScreen = ValueNotifier<bool>(true);
  OverlayEntry? _entry;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _entry != null) return;
      _entry = OverlayEntry(builder: (_) => _PhoneInterruptionLayer(onScreen: _chatOnScreen));
      Overlay.of(context, rootOverlay: true).insert(_entry!);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final current = ModalRoute.of(context)?.isCurrent ?? true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _chatOnScreen.value = current;
    });
  }

  @override
  void dispose() {
    _entry?.remove();
    _entry?.dispose();
    _chatOnScreen.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class _PhoneInterruptionLayer extends ConsumerStatefulWidget {
  const _PhoneInterruptionLayer({required this.onScreen});

  final ValueListenable<bool> onScreen;

  @override
  ConsumerState<_PhoneInterruptionLayer> createState() => _PhoneInterruptionLayerState();
}

class _PhoneInterruptionLayerState extends ConsumerState<_PhoneInterruptionLayer> {
  String? _dismissedKey;
  bool _dialogOpen = false;
  bool _busy = false;

  String _keyOf(PhoneTaskInterruption interruption) =>
      '${interruption.state}|${interruption.batchToken ?? ''}|${interruption.count}|${interruption.error ?? ''}';

  Future<void> _openDialog(PhoneTaskInterruption interruption) async {
    if (_dialogOpen || _busy || !mounted) return;
    _dialogOpen = true;
    String? choice;
    final sessionId = interruption.details.map((d) => d.sessionId).whereType<String>().firstOrNull;
    try {
      final l10n = context.l10n;
      final hasSession = sessionId != null && _sessionTitle(ref, sessionId) != null;
      choice = await showAppDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(l10n.phoneInterruptionTitle),
          content: SingleChildScrollView(
            child: Text(_subtitleFor(ref, l10n, interruption)),
          ),
          actions: [
            if (hasSession)
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop('session'),
                child: Text(l10n.phoneInterruptionOpenSession),
              ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(l10n.commonCancel),
            ),
            FilledButton(
              key: const ValueKey('phone-interruption-dialog-confirm'),
              onPressed: () => Navigator.of(dialogContext).pop('confirm'),
              child: Text(_actionLabelFor(l10n, interruption)),
            ),
          ],
        ),
      );
    } finally {
      _dialogOpen = false;
    }
    if (!mounted || choice == null) return;
    if (choice == 'session' && sessionId != null) {
      ref.read(currentSessionProvider.notifier).select(sessionId);
      return;
    }
    if (choice == 'confirm') {
      // Bail out cleanly if the batch was already acknowledged or replaced while the dialog was open.
      final latest = ref.read(phoneProvider).status.taskInterruption;
      if (!latest.visible || latest.batchToken != interruption.batchToken) return;
      setState(() => _busy = true);
      try {
        await runPhoneInterruptionAction(context, ref, latest);
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final interruption = ref.watch(phoneProvider.select((p) => p.status.taskInterruption));
    final ready = ref.watch(phoneProvider.select((p) => p.status.ready));
    final hasBackgroundNet = ref.exists(backgroundNetProvider) && ref.watch(backgroundNetProvider) != null;
    final key = _keyOf(interruption);
    if (!interruption.visible || interruption.state == 'loading' || _dismissedKey == key) {
      return const SizedBox.shrink();
    }
    return ValueListenableBuilder<bool>(
      valueListenable: widget.onScreen,
      builder: (context, current, _) {
        if (!current) return const SizedBox.shrink();
        final l10n = context.l10n;
        final topOffset = ChatHeader.heightOf(context) + (hasBackgroundNet ? BackgroundLinePill.minHeight + AppSpace.xs : 0.0);
        return Positioned(
          top: topOffset,
          left: AppSpace.md,
          right: AppSpace.md,
          child: Align(
            alignment: Alignment.topCenter,
            child: _PhoneInterruptionPill(
              key: const ValueKey('phone-interruption-pill'),
              text: _pillLabel(ref, l10n, interruption),
              onDismiss: () => setState(() => _dismissedKey = key),
              action: ready ? l10n.phoneInterruptionBannerAction : null,
              onAction: ready ? () => unawaited(_openDialog(interruption)) : null,
            ),
          ),
        );
      },
    );
  }
}

/// Glass capsule matching [BackgroundLinePill] visually while keeping distinct widget keys.
class _PhoneInterruptionPill extends StatelessWidget {
  const _PhoneInterruptionPill({
    super.key,
    required this.text,
    required this.onDismiss,
    this.action,
    this.onAction,
  });

  final String text;
  final VoidCallback onDismiss;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final style = theme.textTheme.bodyMedium?.copyWith(height: 1.3);
    return Semantics(
      container: true,
      liveRegion: true,
      onDismiss: onDismiss,
      child: GlassSurface(
        tier: GlassTier.chrome,
        stadium: true,
        onTap: onDismiss,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: BackgroundLinePill.minHeight),
          child: Padding(
            padding: EdgeInsets.only(
              left: BackgroundLinePill.inset,
              right: action == null ? BackgroundLinePill.inset : BackgroundLinePill.inset - BackgroundLinePill.actionPad,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  key: const ValueKey('phone-interruption-glyph'),
                  AppIcons.paused,
                  size: 16,
                  color: colors.textTertiary,
                ),
                const SizedBox(width: AppSpace.sm),
                Flexible(
                  child: Semantics(
                    onTapHint: l10n.commonClose,
                    child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
                  ),
                ),
                if (action case final label?) ...[
                  const SizedBox(width: AppSpace.xs),
                  Semantics(
                    button: true,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: onAction,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: BackgroundLinePill.actionPad, vertical: 10),
                        child: Text(
                          label,
                          key: const ValueKey('phone-interruption-action'),
                          style: style?.copyWith(color: theme.colorScheme.primary, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// 快捷入口: the panel a left swipe over the chat pulls in from the right, the
// sessions drawer's mirror. It lists destinations the drawer already has and
// opens them the way the drawer does; what each page requires stays with the
// page. Which ones and in what order: 设置 › 界面 (quick_panel_items_sheet.dart).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/chat_reveal.dart';
import '../../state/chat_state.dart' show chatProvider;
import '../../state/quick_panel_state.dart';
import '../common/pressable.dart';
import '../plugins/native/native_drawer_seams.dart' show nativeQuickPanelEntries;
import '../session/agent_conversation_panel.dart';
import '../session/conversation_overview.dart' show ConversationPanelActivity, ConversationPanelClose;
import '../session/conversation_panel.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'drawer/drawer_destination.dart';

/// A destination as 快捷入口 and its settings show it, by the name and the
/// glyph its other ways in use.
extension DrawerDestinationLook on DrawerDestination {
  IconData get icon => switch (this) {
    DrawerDestination.web => AppIcons.webApp,
    DrawerDestination.remote => AppIcons.remoteHosts,
    DrawerDestination.plugins => AppIcons.plugin,
    DrawerDestination.engine => AppIcons.engine,
    DrawerDestination.settings => AppIcons.settings,
    DrawerDestination.settingsSearch => AppIcons.search,
    DrawerDestination.features => AppIcons.allFeatures,
  };

  String label(L10n l10n) => switch (this) {
    DrawerDestination.web => l10n.commonWeb,
    DrawerDestination.remote => l10n.commonRemoteHost,
    DrawerDestination.plugins => l10n.hubPlugins,
    DrawerDestination.engine => l10n.hubSettingsEngine,
    DrawerDestination.settings => l10n.commonSettings,
    DrawerDestination.settingsSearch => l10n.searchSettingsHint,
    DrawerDestination.features => l10n.hubSettingsAllFeatures,
  };
}

class QuickPanel extends ConsumerWidget {
  const QuickPanel({
    super.key,
    required this.motion,
    required this.onOpen,
    this.onClose,
    this.sessionId,
    this.agent = false,
  });

  /// The conversation open behind it: the panel is about that one, the shortcuts become
  /// its foot. Null: just the shortcuts.
  final String? sessionId;

  /// An external agent's conversation is open behind it instead ([AgentConversationPanel]).
  final bool agent;

  /// The panel's 0 → 1 animation, for its glass ([SlidingGlass]).
  final Animation<double> motion;
  final ValueChanged<DrawerDestination> onOpen;

  /// Slides the panel away (it moves out of the way of what it opened in the window).
  final VoidCallback? onClose;

  /// Short labels need less than the drawer's 320.
  static const width = 260.0;

  /// With a conversation, as wide as what it shows wants: its panes are the page's tabs.
  static const conversationWidth = 360.0;

  static const _radius = BorderRadius.only(
    topLeft: Radius.circular(AppShape.xl),
    bottomLeft: Radius.circular(AppShape.xl),
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final items = ref.watch(quickPanelProvider.select((p) => p.items));
    // A turn picked in its trajectory (here, or on the page opened over it):
    // the chat is where it is read.
    ref.listen(chatRevealProvider, (_, reveal) {
      if (reveal != null && reveal.toTurn && reveal.sessionId == sessionId) onClose?.call();
    });
    final content = Material(
      type: MaterialType.transparency,
      child: SafeArea(
        left: false,
        child: switch (sessionId) {
          _ when agent => ConversationPanelClose(
            onClose: onClose,
            child: AgentConversationPanel(onOpen: onOpen),
          ),
          final sessionId? => _ConversationPanelHost(
            sessionId: sessionId,
            motion: motion,
            onOpen: onOpen,
            onClose: onClose,
          ),
          null => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
                child: Semantics(
                  header: true,
                  child: Text(
                    l10n.shellQuickPanel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleLarge,
                  ),
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  children: [
                    for (final destination in items) _Row(destination: destination, onTap: () => onOpen(destination)),
                    ...nativeQuickPanelEntries(context, ref, onClose: onClose),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 13),
                child: Text(
                  l10n.shellQuickPanelHint('${l10n.commonSettings} › ${l10n.hubSettingsInterface}'),
                  style: theme.textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
                ),
              ),
            ],
          ),
        },
      ),
    );
    return SlidingGlass(motion: motion, tier: GlassTier.sheet, borderRadius: _radius, child: content);
  }
}

/// Hosts [ConversationPanel] for [sessionId]:
/// - While closed (`motion.value == 0`), only pre-warms the panel once
///   [chatProvider] is already active for [sessionId], so an offstage panel
///   never starts a [ChatController] or socket on its own (e.g. shells with a
///   stand-in chat body).
/// - Publishes [ConversationPanelActivity] from [motion] so live RPC / polling /
///   plugin subtrees stay idle while closed or sliding, and only activate once
///   the panel has landed open.
class _ConversationPanelHost extends ConsumerStatefulWidget {
  const _ConversationPanelHost({required this.sessionId, required this.motion, required this.onOpen, this.onClose});

  final String sessionId;
  final Animation<double> motion;
  final ValueChanged<DrawerDestination> onOpen;
  final VoidCallback? onClose;

  @override
  ConsumerState<_ConversationPanelHost> createState() => _ConversationPanelHostState();
}

class _ConversationPanelHostState extends ConsumerState<_ConversationPanelHost> {
  late bool _settled = _isSettled(widget.motion);
  late bool _active = widget.motion.value > 0 || _settled;
  bool _warm = false;
  bool _postFrameScheduled = false;
  bool _closeDeferScheduled = false;

  static bool _isSettled(Animation<double> motion) =>
      motion.value == 1 && (motion.status == AnimationStatus.completed || motion is AlwaysStoppedAnimation);

  bool _canMount() => widget.motion.value > 0 || ref.exists(chatProvider(widget.sessionId));

  @override
  void initState() {
    super.initState();
    widget.motion.addListener(_sync);
    widget.motion.addStatusListener(_syncStatus);
    _warm = _canMount();
    if (!_warm) _schedulePrewarmCheck();
  }

  @override
  void didUpdateWidget(_ConversationPanelHost old) {
    super.didUpdateWidget(old);
    if (!identical(old.motion, widget.motion)) {
      old.motion.removeListener(_sync);
      old.motion.removeStatusListener(_syncStatus);
      widget.motion.addListener(_sync);
      widget.motion.addStatusListener(_syncStatus);
    }
    if (old.sessionId != widget.sessionId) {
      _settled = _isSettled(widget.motion);
      _active = widget.motion.value > 0 || _settled;
      _warm = _canMount();
      if (!_warm) _schedulePrewarmCheck();
    } else {
      if (_isSettled(widget.motion)) {
        _settled = true;
        _active = true;
      } else if (widget.motion.value == 0 && !_closeDeferScheduled) {
        _settled = false;
        _active = false;
      } else if (widget.motion.value > 0) {
        _active = true;
      }
      if (!_warm && _canMount()) _warm = true;
    }
  }

  @override
  void dispose() {
    widget.motion.removeListener(_sync);
    widget.motion.removeStatusListener(_syncStatus);
    super.dispose();
  }

  void _schedulePrewarmCheck() {
    if (_postFrameScheduled) return;
    _postFrameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _postFrameScheduled = false;
      if (!mounted || _warm) return;
      if (_canMount()) setState(() => _warm = true);
    });
  }

  void _scheduleCloseTeardown() {
    if (_closeDeferScheduled) return;
    _closeDeferScheduled = true;
    // Defer provider teardown off the closing animation's landing frame so
    // dismissing the panel doesn't stutter as autoDispose subtrees dispose.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _closeDeferScheduled = false;
      if (!mounted || widget.motion.value > 0) return;
      if (_settled || _active) {
        setState(() {
          _settled = false;
          _active = false;
        });
      }
    });
  }

  void _syncStatus(AnimationStatus _) => _sync();

  void _sync() {
    // Latch settled while closing or nudging an already-open panel so live
    // sections (Plugins, PR, Progress, Jobs) don't flash blank mid-slide or
    // tear down autoDispose providers on a small nudge; defer reset once closed.
    if (widget.motion.value == 0) {
      if (_settled || _active) _scheduleCloseTeardown();
      return;
    }
    final nextSettled = _isSettled(widget.motion) ? true : _settled;
    const nextActive = true;
    final nextWarm = _warm || widget.motion.value > 0;
    if (nextSettled != _settled || nextActive != _active || nextWarm != _warm) {
      setState(() {
        _settled = nextSettled;
        _active = nextActive;
        _warm = nextWarm;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_warm) return const SizedBox.shrink();
    return ConversationPanelActivity(
      settled: _settled,
      active: _active,
      child: ConversationPanelClose(
        onClose: widget.onClose,
        child: ConversationPanel(sessionId: widget.sessionId, onOpen: widget.onOpen),
      ),
    );
  }
}

/// A row on the drawer's grid: the highlight's edge at 10, the glyph at 20.
class _Row extends StatelessWidget {
  const _Row({required this.destination, required this.onTap});

  final DrawerDestination destination;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = destination.label(context.l10n);
    return Semantics(
      button: true,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: Pressable(
        scale: 0.985,
        behavior: HitTestBehavior.translucent,
        child: InkWell(
          key: ValueKey('quick-panel-${destination.name}'),
          onTap: onTap,
          splashFactory: rowSplash(context),
          customBorder: Squircle.border(AppShape.md),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                children: [
                  Icon(destination.icon, size: 20, color: theme.colorScheme.onSurfaceVariant),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(fontSize: 15, height: 1.4),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

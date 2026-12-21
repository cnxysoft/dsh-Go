import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../phone/android_shell_channel.dart';
import '../../state/phone_state.dart';
import '../../state/root_state.dart';
import '../common/app_dialog.dart';
import '../common/list_page_row.dart';
import '../common/risk_notice.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import 'phone_interruption_banner.dart';
import 'phone_widgets.dart';

String androidShellErrorText(L10n l10n, String code) => switch (code) {
  'disabled' => l10n.androidShellErrorDisabled,
  'stopped' => l10n.androidShellErrorStopped,
  'notConnected' => l10n.androidShellErrorNotConnected,
  'shizukuMissing' => l10n.androidShellErrorShizukuMissing,
  'shizukuStopped' => l10n.androidShellErrorShizukuStopped,
  'permissionRequired' => l10n.androidShellErrorPermissionRequired,
  'adbNotPaired' => l10n.androidShellErrorAdbNotPaired,
  'rootNotConnected' => l10n.androidShellRootNotConnected,
  'rootUnavailable' => l10n.androidShellRootUnavailable,
  'rootStartFailed' => l10n.androidShellRootStartFailed,
  'rootTimeout' => l10n.androidShellRootTimeout,
  'connectFailed' => l10n.androidShellErrorConnectFailed,
  'identityChanged' => l10n.androidShellErrorIdentityChanged,
  'helperStartFailed' => l10n.androidShellErrorHelperStartFailed,
  'busy' => l10n.androidShellErrorBusy,
  'invalidArguments' => l10n.androidShellErrorInvalidArguments,
  'cancelled' => l10n.androidShellErrorCancelled,
  'timeout' => l10n.androidShellErrorTimeout,
  'confirmationDenied' => l10n.androidShellErrorConfirmationDenied,
  'cleanupFailed' => l10n.androidShellErrorCleanupFailed,
  'locked' => l10n.androidShellErrorLocked,
  'confirmationUnavailable' => l10n.androidShellErrorConfirmationUnavailable,
  'transportLost' => l10n.androidShellErrorTransportLost,
  'protocolMismatch' => l10n.androidShellErrorProtocolMismatch,
  'nativeUnavailable' => l10n.androidShellErrorNativeUnavailable,
  'invalidResponse' => l10n.androidShellErrorInvalidResponse,
  'stopFailed' => l10n.androidShellErrorStopFailed,
  'rootPluginRequired' => l10n.androidShellErrorRootPluginRequired,
  'rootCancelled' => l10n.androidShellErrorRootCancelled,
  _ => l10n.androidShellErrorUnknown,
};

/// Setup is separate from screen control; only its master switch gates enabling.
class AndroidShellPage extends ConsumerStatefulWidget {
  const AndroidShellPage({super.key});

  @override
  ConsumerState<AndroidShellPage> createState() => _AndroidShellPageState();
}

class _AndroidShellPageState extends ConsumerState<AndroidShellPage> {
  static const _channel = AndroidShellChannel();
  static const _margin = EdgeInsets.fromLTRB(16, 12, 16, 12);

  late final AppLifecycleListener _lifecycle;
  AndroidShellStatus _status = const AndroidShellStatus();
  bool _loading = true;
  bool _busy = false;
  bool _stopping = false;
  bool _interruptionBusy = false;
  String? _errorCode;
  int _read = 0;
  int _operation = 0;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        unawaited(ref.read(phoneProvider.notifier).refreshStatus());
        unawaited(_refresh());
      },
    );
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final read = ++_read;
    final status = await _channel.status();
    if (!mounted || read != _read) return;
    setState(() {
      _status = status;
      _loading = false;
    });
  }

  Future<void> _run(Future<AndroidShellResult> Function() action) async {
    if (_busy || _stopping || !_status.supported) return;
    final operation = ++_operation;
    setState(() {
      _busy = true;
      _errorCode = null;
    });
    try {
      final result = await action();
      if (!mounted || operation != _operation) return;
      setState(() => _errorCode = result.ok ? null : result.errorCode ?? 'invalidResponse');
      await _refresh();
    } finally {
      if (mounted && operation == _operation) setState(() => _busy = false);
    }
  }

  Future<void> _toggle(bool enabled) => _run(() async {
    if (enabled) {
      final l10n = context.l10n;
      final accepted = await confirmRisk(
        context,
        _status.backend == AndroidShellBackend.root
            ? RiskNotices.androidShellRoot
            : RiskNotice(
                id: 'phone.android-shell.enable',
                level: RiskLevel.high,
                title: l10n.androidShellRiskTitle,
                body: l10n.androidShellRiskBody,
                action: l10n.androidShellRiskAction,
              ),
      );
      if (!accepted || !mounted) return const AndroidShellResult(true);
      final phone = ref.read(phoneProvider);
      if (!phone.loaded || !phone.status.ready || !phone.status.enabled) {
        return const AndroidShellResult(false, errorCode: 'disabled');
      }
    }
    return _channel.configure(enabled: enabled, backend: _status.backend);
  });

  Future<void> _authorize() =>
      _run(() async => AndroidShellResult(await _channel.requestPermission(), errorCode: 'permissionRequired'));

  Future<void> _connectRoot() => _run(() async {
    final operation = _operation;
    final l10n = context.l10n;
    final accepted = await confirmRisk(
      context,
      RiskNotice(
        id: 'phone.android-shell.root',
        level: RiskLevel.high,
        title: l10n.androidShellRootRiskTitle,
        body: l10n.androidShellRootRiskBody,
        action: l10n.androidShellRootConnect,
      ),
    );
    if (!accepted || !mounted || operation != _operation) return const AndroidShellResult(true);
    return _channel.connect();
  });

  Future<void> _adbInput({required bool pairing}) async {
    if (_busy || _stopping) return;
    final input = await showAppDialog<_AdbInput>(
      context: context,
      builder: (_) => _AdbInputDialog(pairing: pairing),
    );
    if (input == null || !mounted) return;
    await _run(() => pairing ? _channel.pair(input.code!, port: input.port) : _channel.connect(port: input.port));
  }

  String _approvalSummary(L10n l10n) => switch (_status.approvalMode) {
    AndroidShellApprovalMode.every => l10n.androidShellApprovalEvery,
    AndroidShellApprovalMode.turn => l10n.androidShellApprovalTurn,
    AndroidShellApprovalMode.always => l10n.androidShellApprovalAlways,
    AndroidShellApprovalMode.temporary => _status.approvalUntilRestart
        ? l10n.androidShellApprovalUntilRestart
        : l10n.androidShellApprovalTimedRemaining(
            (((_status.approvalExpiresInMs ?? 0) + 59999) ~/ 60000).clamp(1, 1440),
          ),
  };

  String _confirmationBanner(L10n l10n) => switch (_status.approvalMode) {
    AndroidShellApprovalMode.every => l10n.androidShellConfirmationNote,
    AndroidShellApprovalMode.turn => l10n.androidShellConfirmationTurnNote,
    AndroidShellApprovalMode.temporary => l10n.androidShellConfirmationTemporaryNote(_approvalSummary(l10n)),
    AndroidShellApprovalMode.always => l10n.androidShellConfirmationAlwaysNote,
  };

  Future<void> _pickApproval({required bool allowRelax}) async {
    if (_busy || _stopping) return;
    final choice = await showAppDialog<_ApprovalChoice>(
      context: context,
      builder: (_) => _ApprovalChoiceDialog(
        current: _status.approvalMode,
        untilRestart: _status.approvalUntilRestart,
        allowRelax: allowRelax,
      ),
    );
    if (choice == null || !mounted) return;
    await _run(() async {
      final operation = _operation;
      if (choice.mode == AndroidShellApprovalMode.temporary || choice.mode == AndroidShellApprovalMode.always) {
        final l10n = context.l10n;
        final isAlways = choice.mode == AndroidShellApprovalMode.always;
        final accepted = await confirmRisk(
          context,
          RiskNotice(
            id: isAlways ? 'phone.android-shell.approval.always' : 'phone.android-shell.approval.temporary',
            level: RiskLevel.high,
            title: isAlways ? l10n.androidShellApprovalAlwaysRiskTitle : l10n.androidShellApprovalTempRiskTitle,
            body: isAlways ? l10n.androidShellApprovalAlwaysRiskBody : l10n.androidShellApprovalTempRiskBody,
            action: isAlways ? l10n.androidShellApprovalAlwaysRiskAction : l10n.androidShellApprovalTempRiskAction,
          ),
        );
        if (!accepted || !mounted || operation != _operation) return const AndroidShellResult(true);
      }
      return _channel.setApproval(choice.mode, durationMs: choice.durationMs);
    });
  }

  String _formatTimeout(L10n l10n, int ms) {
    final seconds = ms ~/ 1000;
    if (seconds >= 120 && seconds % 60 == 0) return l10n.androidShellLimitMinutes(seconds ~/ 60);
    return l10n.androidShellLimitSeconds(seconds);
  }

  Future<void> _toggleAllowWhenLocked(bool allow) => _run(() async {
    final operation = _operation;
    if (allow) {
      final l10n = context.l10n;
      final accepted = await confirmRisk(
        context,
        RiskNotice(
          id: 'phone.android-shell.allow-when-locked',
          level: RiskLevel.high,
          title: l10n.androidShellAllowWhenLockedRiskTitle,
          body: l10n.androidShellAllowWhenLockedRiskBody,
          action: l10n.androidShellAllowWhenLockedRiskAction,
        ),
      );
      if (!accepted || !mounted || operation != _operation) return const AndroidShellResult(true);
    }
    return _channel.setLimits(allowWhenLocked: allow);
  });

  Future<void> _pickLimit({
    required String title,
    required List<int> options,
    required int current,
    required String Function(int value) labelOf,
    String? hint,
    required Future<AndroidShellResult> Function(int selected) onSelected,
  }) async {
    if (_busy || _stopping) return;
    final picked = await showAppDialog<int>(
      context: context,
      builder: (_) => _LimitChoiceDialog(
        title: title,
        options: options,
        current: current,
        labelOf: labelOf,
        hint: hint,
      ),
    );
    if (picked == null || picked == current || !mounted) return;
    await _run(() => onSelected(picked));
  }

  Future<void> _acknowledgeInterruption(PhoneTaskInterruption interruption) async {
    if (_interruptionBusy) return;
    setState(() => _interruptionBusy = true);
    try {
      await runPhoneInterruptionAction(context, ref, interruption);
    } finally {
      if (mounted) setState(() => _interruptionBusy = false);
    }
  }

  /// Stop remains available while a pairing/connection request is pending.
  Future<void> _stop() async {
    if (_stopping) return;
    final operation = ++_operation;
    setState(() {
      _stopping = true;
      _errorCode = null;
    });
    try {
      final stopped = await _channel.stop();
      if (!mounted || operation != _operation) return;
      setState(() => _errorCode = stopped ? null : 'stopFailed');
      await _refresh();
    } finally {
      if (mounted && operation == _operation) {
        setState(() {
          _stopping = false;
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(phoneSettingsObservingProvider);
    // A Root plugin enabled, disabled or removed: the native side changed
    // what it offers (and may have dropped a Root link) — read it again.
    ref.listen(localRootUnlockedProvider, (_, _) => unawaited(_refresh()));
    final l10n = context.l10n;
    final phone = ref.watch(phoneProvider);
    ref.listen(phoneProvider, (_, _) {
      if (!_busy && !_stopping) unawaited(_refresh());
    });
    final canSetup = !_loading && _status.supported && !_busy && !_stopping;
    final canEnable = canSetup && phone.loaded && phone.status.ready && phone.status.enabled;
    final reasonCode = _status.reasonCode;
    final timeout = _status.limits['maxTimeoutMs'];
    final output = _status.limits['maxOutputBytes'];
    final maxCommandBytes = _status.limits['maxCommandBytes'] ?? 2048;
    final maxTimeoutMs = timeout ?? 60000;
    final maxOutputBytes = output ?? 65536;
    final backend = _status.backend;
    final shizuku = backend == AndroidShellBackend.shizuku;
    final adb = backend == AndroidShellBackend.adb;
    final root = backend == AndroidShellBackend.root;
    const backends = AndroidShellBackend.values;
    final setUp = switch (backend) {
      AndroidShellBackend.shizuku => _status.shizuku.granted,
      AndroidShellBackend.adb => _status.adb.paired,
      AndroidShellBackend.root => true,
    };
    final authorize = ListPageRow(
      key: const ValueKey('android-shell-authorize'),
      title: l10n.androidShellAuthorize,
      titleMaxLines: 2,
      subtitle: !_status.shizuku.installed
          ? l10n.androidShellErrorShizukuMissing
          : !_status.shizuku.running
          ? l10n.androidShellErrorShizukuStopped
          : null,
      subtitleMaxLines: 3,
      onTap: canSetup ? () => unawaited(_authorize()) : null,
    );
    final pairing = [
      ListPageRow(
        key: const ValueKey('android-shell-start-pairing'),
        title: l10n.androidShellStartPairing,
        titleMaxLines: 2,
        onTap: canSetup ? () => unawaited(_run(_channel.startPairing)) : null,
      ),
      ListPageRow(
        key: const ValueKey('android-shell-pair'),
        title: l10n.androidShellPair,
        onTap: canSetup ? () => unawaited(_adbInput(pairing: true)) : null,
      ),
    ];
    return AppPage.list(
      title: l10n.androidShellTitle,
      children: [
        PhoneNote(tone: NoteTone.warn, text: _confirmationBanner(l10n)),
        if (!phone.status.enabled) PhoneNote(text: l10n.androidShellMasterOff),
        if (phone.status.taskInterruption.visible)
          PhoneTaskInterruptionCard(
            margin: _margin,
            interruption: phone.status.taskInterruption,
            ready: phone.loaded && phone.status.ready,
            busy: _interruptionBusy,
            onAction: () => unawaited(_acknowledgeInterruption(phone.status.taskInterruption)),
          ),
        ListPageCard(
          margin: _margin,
          children: [
            ListPageRow(
              icon: AppIcons.terminal,
              title: l10n.androidShellEnable,
              titleMaxLines: 2,
              trailing: Switch(
                key: const ValueKey('android-shell-enable'),
                value: _status.enabled,
                onChanged: feelToggle(
                  canEnable || (canSetup && _status.enabled) ? (value) => unawaited(_toggle(value)) : null,
                ),
              ),
            ),
            ListPageRow(
              title: l10n.androidShellStatus,
              subtitle: _loading
                  ? l10n.phoneNotReadyYet
                  : !_status.supported
                  ? androidShellErrorText(l10n, reasonCode ?? 'invalidResponse')
                  : reasonCode != null
                  ? androidShellErrorText(l10n, reasonCode)
                  : !_status.enabled
                  ? l10n.androidShellErrorDisabled
                  : _status.ready
                  ? l10n.androidShellReady
                  : l10n.androidShellErrorNotConnected,
              subtitleMaxLines: 6,
            ),
            ListPageRow(title: l10n.androidShellRefresh, onTap: _loading ? null : () => unawaited(_refresh())),
          ],
        ),
        if (_errorCode case final code?)
          PhoneNote(
            key: const ValueKey('android-shell-operation-error'),
            tone: NoteTone.warn,
            text: androidShellErrorText(l10n, code),
          ),
        ListPageCard(
          margin: _margin,
          title: l10n.androidShellBackend,
          children: [
            for (final option in backends)
              Semantics(
                selected: backend == option,
                inMutuallyExclusiveGroup: true,
                child: ListPageRow(
                  key: ValueKey('android-shell-backend-${option.name}'),
                  leading: Icon(backend == option ? AppIcons.radioOn : AppIcons.radioOff),
                  title: switch (option) {
                    AndroidShellBackend.shizuku => 'Shizuku',
                    AndroidShellBackend.adb => l10n.androidShellAdb,
                    AndroidShellBackend.root => l10n.androidShellRoot,
                  },
                  onTap: !canSetup || backend == option
                      ? null
                      : () => unawaited(_run(() => _channel.configure(enabled: _status.enabled, backend: option))),
                ),
              ),
          ],
        ),
        if (shizuku && !_status.shizuku.granted)
          ListPageCard(margin: _margin, children: [authorize])
        else if (adb && !_status.adb.paired)
          ListPageCard(margin: _margin, children: pairing),
        if (!_status.ready && setUp)
          ListPageCard(
            margin: _margin,
            children: [
              ListPageRow(
                key: ValueKey(switch (backend) {
                  AndroidShellBackend.shizuku => 'android-shell-connect-shizuku',
                  AndroidShellBackend.adb => 'android-shell-connect',
                  AndroidShellBackend.root => 'android-shell-connect-root',
                }),
                title: root
                    ? l10n.androidShellRootConnect
                    : shizuku
                    ? l10n.androidShellConnectChannel
                    : l10n.androidShellConnect,
                titleMaxLines: 2,
                subtitle: !_status.enabled ? l10n.androidShellErrorDisabled : null,
                onTap: canEnable && _status.enabled
                    ? () => unawaited(
                        root
                            ? _connectRoot()
                            : shizuku
                            ? _run(_channel.connect)
                            : _adbInput(pairing: false),
                      )
                    : null,
              ),
            ],
          ),
        ListPageCard(
          margin: _margin,
          children: [
            ListPageRow(
              title: l10n.androidShellRestoreOnOpen,
              subtitle: l10n.androidShellRestoreOnOpenHint,
              subtitleMaxLines: 4,
              trailing: Switch(
                key: const ValueKey('android-shell-restore-on-open'),
                value: _status.restoreOnOpen,
                onChanged: canSetup && (_status.restoreOnOpen || (canEnable && _status.ready))
                    ? (value) => unawaited(_run(() => _channel.setRestoreOnOpen(value)))
                    : null,
              ),
            ),
            ListPageRow(
              key: const ValueKey('android-shell-approval'),
              title: l10n.androidShellApprovalTitle,
              value: _approvalSummary(l10n),
              onTap: canSetup && (_status.approvalMode != AndroidShellApprovalMode.every || (canEnable && _status.enabled))
                  ? () => unawaited(_pickApproval(allowRelax: canEnable && _status.enabled))
                  : null,
            ),
          ],
        ),
        ListPageCard(
          margin: _margin,
          children: [
            ListPageRow(
              key: const ValueKey('android-shell-stop'),
              icon: AppIcons.stop,
              title: l10n.androidShellStop,
              titleMaxLines: 2,
              danger: true,
              onTap: _loading || _stopping ? null : () => unawaited(_stop()),
            ),
          ],
        ),
        ListPageCard(
          margin: _margin,
          title: l10n.androidShellExecutionSection,
          children: [
            ListPageRow(
              title: l10n.androidShellAllowWhenLocked,
              subtitle: l10n.androidShellAllowWhenLockedHint,
              subtitleMaxLines: 4,
              trailing: Switch(
                key: const ValueKey('android-shell-allow-when-locked'),
                value: _status.allowWhenLocked,
                onChanged: canSetup ? (value) => unawaited(_toggleAllowWhenLocked(value)) : null,
              ),
            ),
            ListPageRow(
              key: const ValueKey('android-shell-max-command'),
              title: l10n.androidShellMaxCommandTitle,
              value: l10n.androidShellLimitKb(maxCommandBytes ~/ 1024),
              onTap: canSetup
                  ? () => unawaited(
                      _pickLimit(
                        title: l10n.androidShellMaxCommandTitle,
                        options: AndroidShellChannel.commandByteOptions,
                        current: maxCommandBytes,
                        labelOf: (v) => l10n.androidShellLimitKb(v ~/ 1024),
                        onSelected: (v) => _channel.setLimits(maxCommandBytes: v),
                      ),
                    )
                  : null,
            ),
            ListPageRow(
              key: const ValueKey('android-shell-max-timeout'),
              title: l10n.androidShellMaxTimeoutTitle,
              value: _formatTimeout(l10n, maxTimeoutMs),
              onTap: canSetup
                  ? () => unawaited(
                      _pickLimit(
                        title: l10n.androidShellMaxTimeoutTitle,
                        options: AndroidShellChannel.maxTimeoutMsOptions,
                        current: maxTimeoutMs,
                        labelOf: (v) => _formatTimeout(l10n, v),
                        onSelected: (v) => _channel.setLimits(maxTimeoutMs: v),
                      ),
                    )
                  : null,
            ),
            ListPageRow(
              key: const ValueKey('android-shell-max-output'),
              title: l10n.androidShellMaxOutputTitle,
              subtitle: shizuku && maxOutputBytes > 262144 ? l10n.androidShellMaxOutputShizukuHint : null,
              subtitleMaxLines: 3,
              value: l10n.androidShellLimitKb(maxOutputBytes ~/ 1024),
              onTap: canSetup
                  ? () => unawaited(
                      _pickLimit(
                        title: l10n.androidShellMaxOutputTitle,
                        options: AndroidShellChannel.maxOutputByteOptions,
                        current: maxOutputBytes,
                        labelOf: (v) => l10n.androidShellLimitKb(v ~/ 1024),
                        hint: shizuku ? l10n.androidShellMaxOutputShizukuHint : null,
                        onSelected: (v) => _channel.setLimits(maxOutputBytes: v),
                      ),
                    )
                  : null,
            ),
          ],
        ),
        PhoneOptionsFold(
          key: const ValueKey('android-shell-details'),
          title: l10n.androidShellDetails,
          children: [
            PhoneNote(text: l10n.androidShellSubtitle),
            PhoneNote(text: l10n.androidShellEnableHint),
            PhoneNote(
              text: switch (backend) {
                AndroidShellBackend.shizuku => l10n.androidShellShizukuHint,
                AndroidShellBackend.adb => l10n.androidShellAdbHint,
                AndroidShellBackend.root => l10n.androidShellRootHint,
              },
            ),
            ListPageCard(
              margin: _margin,
              children: [
                ListPageRow(
                  key: const ValueKey('android-shell-uid'),
                  title: l10n.androidShellUid,
                  value: _status.uid?.toString() ?? l10n.androidShellUidUnknown,
                ),
                if (timeout != null && output != null)
                  ListPageRow(title: l10n.androidShellLimits(timeout ~/ 1000, output), titleMaxLines: 3),
                if (reasonCode != null)
                  ListPageRow(
                    key: const ValueKey('android-shell-reason'),
                    title: l10n.androidShellErrorCode(reasonCode),
                    titleMaxLines: 3,
                  ),
                if (_errorCode case final code?) ListPageRow(title: l10n.androidShellErrorCode(code), titleMaxLines: 3),
                ...switch (backend) {
                  AndroidShellBackend.shizuku => [
                    _fact(l10n.androidShellInstalled, _status.shizuku.installed),
                    _fact(l10n.androidShellRunning, _status.shizuku.running),
                    _fact(l10n.androidShellGranted, _status.shizuku.granted),
                    if (_status.shizuku.granted) authorize,
                  ],
                  AndroidShellBackend.adb => [
                    _fact(l10n.androidShellPaired, _status.adb.paired),
                    _fact(l10n.androidShellConnected, _status.adb.connected),
                    if (_status.adb.paired) ...pairing,
                  ],
                  AndroidShellBackend.root => [
                    _fact(l10n.androidShellRootAvailable, _status.root.available),
                    _fact(l10n.androidShellConnected, _status.root.connected),
                  ],
                },
              ],
            ),
            if (backend != AndroidShellBackend.root)
              PhoneNote(text: shizuku ? l10n.androidShellAuthorizeHint : l10n.androidShellPairingGuide),
            PhoneNote(text: l10n.androidShellStopHint),
          ],
        ),
      ],
    );
  }

  Widget _fact(String title, bool ready) => ListPageRow(
    title: title,
    titleMaxLines: 2,
    value: ready ? context.l10n.phoneReady : context.l10n.phoneNotReadyYet,
  );
}

class _ApprovalChoice {
  const _ApprovalChoice(this.mode, {this.durationMs});

  final AndroidShellApprovalMode mode;
  final int? durationMs;
}

class _ApprovalChoiceDialog extends StatelessWidget {
  const _ApprovalChoiceDialog({required this.current, required this.untilRestart, required this.allowRelax});

  final AndroidShellApprovalMode current;
  final bool untilRestart;
  final bool allowRelax;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    Widget item({
      required String key,
      required String title,
      required String subtitle,
      required bool selected,
      required bool enabled,
      required _ApprovalChoice choice,
    }) => ListTile(
      key: ValueKey(key),
      contentPadding: EdgeInsets.zero,
      leading: Icon(selected ? AppIcons.radioOn : AppIcons.radioOff),
      title: Text(title),
      subtitle: Text(subtitle),
      enabled: enabled,
      onTap: enabled ? () => Navigator.pop(context, choice) : null,
    );
    return AlertDialog(
      title: Text(l10n.androidShellApprovalTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            item(
              key: 'android-shell-approval-every',
              title: l10n.androidShellApprovalEvery,
              subtitle: l10n.androidShellApprovalEveryHint,
              selected: current == AndroidShellApprovalMode.every,
              enabled: true,
              choice: const _ApprovalChoice(AndroidShellApprovalMode.every),
            ),
            item(
              key: 'android-shell-approval-turn',
              title: l10n.androidShellApprovalTurn,
              subtitle: l10n.androidShellApprovalTurnHint,
              selected: current == AndroidShellApprovalMode.turn,
              enabled: allowRelax,
              choice: const _ApprovalChoice(AndroidShellApprovalMode.turn),
            ),
            item(
              key: 'android-shell-approval-temp-10m',
              title: l10n.androidShellApprovalTimedMinutes(10),
              subtitle: l10n.androidShellApprovalTempHint,
              selected: false,
              enabled: allowRelax,
              choice: const _ApprovalChoice(AndroidShellApprovalMode.temporary, durationMs: 10 * 60 * 1000),
            ),
            item(
              key: 'android-shell-approval-temp-30m',
              title: l10n.androidShellApprovalTimedMinutes(30),
              subtitle: l10n.androidShellApprovalTempHint,
              selected: false,
              enabled: allowRelax,
              choice: const _ApprovalChoice(AndroidShellApprovalMode.temporary, durationMs: 30 * 60 * 1000),
            ),
            item(
              key: 'android-shell-approval-temp-60m',
              title: l10n.androidShellApprovalTimedMinutes(60),
              subtitle: l10n.androidShellApprovalTempHint,
              selected: false,
              enabled: allowRelax,
              choice: const _ApprovalChoice(AndroidShellApprovalMode.temporary, durationMs: 60 * 60 * 1000),
            ),
            item(
              key: 'android-shell-approval-temp-restart',
              title: l10n.androidShellApprovalUntilRestart,
              subtitle: l10n.androidShellApprovalUntilRestartHint,
              selected: current == AndroidShellApprovalMode.temporary && untilRestart,
              enabled: allowRelax,
              choice: const _ApprovalChoice(AndroidShellApprovalMode.temporary),
            ),
            item(
              key: 'android-shell-approval-always',
              title: l10n.androidShellApprovalAlways,
              subtitle: l10n.androidShellApprovalAlwaysHint,
              selected: current == AndroidShellApprovalMode.always,
              enabled: allowRelax,
              choice: const _ApprovalChoice(AndroidShellApprovalMode.always),
            ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonCancel))],
    );
  }
}

class _LimitChoiceDialog extends StatelessWidget {
  const _LimitChoiceDialog({
    required this.title,
    required this.options,
    required this.current,
    required this.labelOf,
    this.hint,
  });

  final String title;
  final List<int> options;
  final int current;
  final String Function(int value) labelOf;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (hint case final note?)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(note, style: Theme.of(context).textTheme.bodySmall),
              ),
            for (final option in options)
              ListTile(
                key: ValueKey('android-shell-limit-opt-$option'),
                contentPadding: EdgeInsets.zero,
                leading: Icon(option == current ? AppIcons.radioOn : AppIcons.radioOff),
                title: Text(labelOf(option)),
                onTap: () => Navigator.pop(context, option),
              ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonCancel))],
    );
  }
}

class _AdbInput {
  const _AdbInput({this.code, this.port});

  final String? code;
  final int? port;
}

/// Pairing and connection use separate short-lived forms and port controllers.
class _AdbInputDialog extends StatefulWidget {
  const _AdbInputDialog({required this.pairing});

  final bool pairing;

  @override
  State<_AdbInputDialog> createState() => _AdbInputDialogState();
}

class _AdbInputDialogState extends State<_AdbInputDialog> {
  final _code = TextEditingController();
  final _port = TextEditingController();

  @override
  void dispose() {
    _code.clear();
    _code.dispose();
    _port.dispose();
    super.dispose();
  }

  _AdbInput? _readInput() {
    final portText = _port.text.trim();
    final port = int.tryParse(portText);
    if (portText.isNotEmpty && (port == null || port < 1 || port > 65535)) return null;
    if (widget.pairing && !RegExp(r'^[0-9]{6}$').hasMatch(_code.text)) return null;
    return _AdbInput(code: widget.pairing ? _code.text : null, port: port);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(widget.pairing ? l10n.androidShellPair : l10n.androidShellConnect),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.pairing ? l10n.androidShellPairPortHint : l10n.androidShellConnectPortHint),
            if (widget.pairing)
              TextField(
                key: const ValueKey('android-shell-pair-code'),
                controller: _code,
                autofocus: true,
                keyboardType: TextInputType.number,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                maxLength: 6,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: InputDecoration(labelText: l10n.androidShellPairCode),
                onChanged: (_) => setState(() {}),
              ),
            TextField(
              key: ValueKey(widget.pairing ? 'android-shell-pair-port' : 'android-shell-connect-port'),
              controller: _port,
              autofocus: !widget.pairing,
              keyboardType: TextInputType.number,
              maxLength: 5,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(
                labelText: widget.pairing ? l10n.androidShellPairPort : l10n.androidShellConnectPort,
              ),
              onChanged: (_) => setState(() {}),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonCancel)),
        FilledButton(
          key: const ValueKey('android-shell-adb-submit'),
          onPressed: _readInput() == null
              ? null
              : () {
                  // Input may change after this button was built but before the next frame.
                  final input = _readInput();
                  if (input == null) return;
                  _code.clear();
                  Navigator.pop(context, input);
                },
          child: Text(widget.pairing ? l10n.androidShellPairSubmit : l10n.androidShellConnect),
        ),
      ],
    );
  }
}

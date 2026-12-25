part of 'companion_tasks_page.dart';

// SheetGroup lays out every child. Split expensive histories into small sliver
// children so scrolling, rather than the page length, drives receipt reads.
Iterable<List<MemoryRow>> _taskGroups(List<MemoryRow> rows, Map<MemoryRow, _ReminderStatus> reminders) sync* {
  var first = 0;
  var histories = 0;
  for (var i = 0; i < rows.length; i++) {
    if (reminders[rows[i]]?.needsReceipts != true) continue;
    if (histories == 12) {
      yield rows.sublist(first, i);
      first = i;
      histories = 0;
    }
    histories++;
  }
  if (first < rows.length) yield rows.sublist(first);
}

// Alarm registration and posting the notification are separate native effects.
enum _Delivery { none, claimed, submitted, active, opened, failed, blocked, skipped }

class _ReminderEvidence {
  const _ReminderEvidence(this.delivery, this.silent, this.earlierUnknown);

  final _Delivery delivery;
  final bool silent;
  final bool earlierUnknown;

  factory _ReminderEvidence.read(MemoryRow task, List<MemoryRow> receipts) {
    final byRevision = <int, List<MemoryRow>>{};
    for (final receipt in receipts) {
      if (receipt['step_key'] != 'notification') continue;
      (byRevision[receipt['task_rev']! as int] ??= []).add(receipt);
    }
    final events = byRevision.remove(task['task_rev']) ?? const <MemoryRow>[];
    final current = _readAttempt(events, task['notification_claim_id']);
    final earlierUnknown = byRevision.values.any((previous) {
      if (!previous.any((r) => r['event_kind'] == 'claimed')) return false;
      final result = _readAttempt(previous, null).delivery;
      return result == _Delivery.claimed || result == _Delivery.failed;
    });
    return _ReminderEvidence(current.delivery, current.silent, earlierUnknown);
  }

  static ({_Delivery delivery, bool silent}) _readAttempt(List<MemoryRow> events, Object? claimId) {
    final claim = events.where((r) => r['event_kind'] == 'claimed').lastOrNull;
    final attempt = claimId ?? claim?['attempt_id'];
    final matching = events.where((r) => attempt == null || r['attempt_id'] == attempt);
    final posted = matching.where((r) => r['event_kind'] == 'returned' && r['outcome'] == 'succeeded').lastOrNull;
    final detail = posted?['detail'];
    final silent = detail is Map && detail['reason'] == 'notification_channel_silent';
    if (matching.any((r) => r['event_kind'] == 'opened')) {
      return (delivery: _Delivery.opened, silent: silent);
    }
    // The observation has its own attempt ID but the same notification tag.
    if (events.any(
      (r) =>
          r['event_kind'] == 'active_observed' &&
          (claim == null || (claim['effect_id'] != null && claim['effect_id'] == r['effect_id'])),
    )) {
      return (delivery: _Delivery.active, silent: silent);
    }
    if (posted != null) return (delivery: _Delivery.submitted, silent: silent);
    if (matching.any((r) => r['event_kind'] == 'failed')) return (delivery: _Delivery.failed, silent: false);
    if (matching.any((r) => r['event_kind'] == 'blocked' && r['outcome'] == 'not_performed')) {
      return (delivery: _Delivery.blocked, silent: false);
    }
    if (matching.any((r) => r['event_kind'] == 'skipped' && r['outcome'] == 'not_performed')) {
      return (delivery: _Delivery.skipped, silent: false);
    }
    return (delivery: attempt == null ? _Delivery.none : _Delivery.claimed, silent: false);
  }
}

class _ReminderStatus {
  const _ReminderStatus(this.row, this.evidence, this.device, this.now);

  final MemoryRow row;
  final _ReminderEvidence evidence;
  final MemoryRow? device;
  final int now;

  int? get at => row['epoch_ms'] as int?;
  bool get _here => device != null && device!['executorId'] == row['executor_id'];
  bool get _cancelled =>
      row['cancel_requested'] == 1 || row['state'] == 'cancelled' || row['wait_reason'] == 'cancellation_unconfirmed';
  bool get _due => at != null && at! <= now;
  bool get _registered => row['state'] == 'done' && at != null;
  bool get _live =>
      _here &&
      !_cancelled &&
      const ['waiting', 'queued', 'running', 'done', 'unknown'].contains(row['state']) &&
      row['wait_reason'] != 'time_passed' &&
      row['wait_reason'] != 'invalid_time';
  bool get canChange =>
      _live &&
      row['state'] != 'unknown' &&
      !_due &&
      (at != null || row['state'] == 'waiting') &&
      row['notification_claim_id'] == null &&
      evidence.delivery == _Delivery.none;
  // Old versions also wrote blocked notification receipts without claiming.
  bool get needsReceipts =>
      _here && !_cancelled && row['runner_receipt_seq'] != 0 && (_due || row['notification_claim_id'] != null);
  DateTime? get upcoming => canChange && _registered ? DateTime.fromMillisecondsSinceEpoch(at!) : null;

  // The aggregate conflates three switches. A saved registration warning
  // only describes a switch when the executor cannot report it live.
  String? get _disabledReason {
    final app = device?['appNotifications'];
    final channel = device?['channelNotifications'];
    final group = device?['groupNotifications'];
    if (app == false) return 'notifications_disabled';
    if (channel == false) return 'notification_channel_disabled';
    if (group == false) return 'notification_group_disabled';
    return switch (row['wait_reason']) {
      'notifications_disabled' when app == null => 'notifications_disabled',
      'notification_channel_disabled' when channel == null => 'notification_channel_disabled',
      'notification_group_disabled' when group == null => 'notification_group_disabled',
      _ => app == null && device?['notifications'] == false ? 'notifications_disabled' : null,
    };
  }

  bool get _silent => device?['channelSound'] == null
      ? row['wait_reason'] == 'notification_channel_silent'
      : device!['channelSound'] == false;
  bool get _inexact => row['wait_reason'] == 'alarm_inexact' || device?['exactAlarms'] == false;
  bool get notificationSettings =>
      _here &&
      !_cancelled &&
      (evidence.delivery == _Delivery.blocked ||
          evidence.silent ||
          _disabledReason != null ||
          _silent ||
          device?['channelVibration'] == false);
  bool get exactSettings => canChange && _inexact;

  // The native writer does not notify the Dart owner. Re-read near the deadline
  // and back off while waiting for a delayed Android alarm.
  int? get nextRead {
    if (!_live || at == null || evidence.delivery == _Delivery.opened) return null;
    if (!_due) return evidence.delivery == _Delivery.none ? at : null;
    if (evidence.delivery == _Delivery.blocked || evidence.delivery == _Delivery.skipped) return null;
    for (final seconds in const [1, 5, 15, 30, 60]) {
      final check = at! + seconds * 1000;
      if (check > now) return check;
    }
    if (evidence.delivery == _Delivery.none || evidence.delivery == _Delivery.claimed) {
      // Allow for a delayed, inexact alarm. Do not keep polling history.
      final elapsed = now - at!;
      if (elapsed < Duration.millisecondsPerHour) {
        return at! + (elapsed ~/ Duration.millisecondsPerMinute + 1) * Duration.millisecondsPerMinute;
      }
    }
    return null;
  }

  String? line(L10n l10n, {bool list = false}) {
    if (device == null) return l10n.companionReminderPlatformUnavailable;
    if (!_here) return l10n.companionReminderNotHere;
    if (_cancelled) {
      return row['state'] == 'cancelled' ? l10n.companionReminderCancelled : l10n.companionReminderCancelUnknown;
    }
    final result = switch (evidence.delivery) {
      _Delivery.opened => l10n.companionReminderNotificationOpened,
      _Delivery.active => l10n.companionReminderNotificationActive,
      _Delivery.submitted => l10n.companionReminderNotificationSubmitted,
      _Delivery.failed => l10n.companionReminderNotificationFailed,
      _Delivery.blocked => l10n.companionReminderNotificationBlocked,
      _Delivery.skipped => l10n.companionReminderNotificationSkipped,
      _ => null,
    };
    if (result != null) {
      return evidence.silent ? '$result ${l10n.companionReminderNotificationChannelSilent}' : result;
    }
    if (row['wait_reason'] == 'time_passed') return l10n.companionReminderTimePassed;
    if (row['wait_reason'] == 'invalid_time') return l10n.companionReminderInvalidTime;
    if (row['state'] == 'failed') return l10n.companionReminderFailed;
    if (_due && now - at! < 30000) return l10n.companionReminderDuePending;
    if (evidence.delivery == _Delivery.claimed) return l10n.companionReminderUnknownNotification;
    if (_due) return l10n.companionReminderDeliveryUnconfirmed;
    if (row['state'] == 'unknown') return l10n.companionReminderUnknown;
    if (_registered) {
      final disabled = _disabledReason;
      final warnings = [
        if (disabled != null)
          switch (disabled) {
            'notification_channel_disabled' => l10n.companionReminderChannelMissing,
            'notification_group_disabled' => l10n.companionReminderGroupMissing,
            _ => l10n.companionReminderNotificationsMissing,
          }
        else ...[
          if (_silent) l10n.companionReminderNotificationChannelSilent,
          if (device?['channelVibration'] == false) l10n.companionReminderVibrationOff,
        ],
        if (_inexact) l10n.companionReminderAlarmInexact,
      ];
      if (warnings.isNotEmpty) return warnings.join(' ');
      return list ? null : l10n.companionReminderDone;
    }
    return switch (row['wait_reason']) {
      'text_missing' => l10n.companionReminderTextMissing,
      'date_missing' => l10n.companionReminderDateMissing,
      'time_missing' => l10n.companionReminderTimeMissing,
      'zone_missing' => l10n.companionReminderZoneMissing,
      'time_gap' => l10n.companionReminderGap,
      'time_overlap' => l10n.companionReminderOverlap,
      _ => switch (row['state']) {
        'done' => l10n.companionReminderPastRegistration,
        'queued' || 'running' || 'waiting' => l10n.companionReminderQueued,
        _ => l10n.companionReminderFailed,
      },
    };
  }
}

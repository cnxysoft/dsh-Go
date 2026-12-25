import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/companion/companion_local.dart';
import 'package:dsh_app/companion/companion_memory.dart';
import 'package:dsh_app/l10n/gen/app_localizations.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/ui/companion/companion_tasks_page.dart';
import 'package:dsh_app/ui/settings/settings_widgets.dart';
import 'package:dsh_app/ui/theme/app_theme.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

const _channel = MethodChannel('dsh/companion_reminders');

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Database db;
  late CompanionMemoryStore store;
  late CompanionMemoryOwner owner;
  late DateTime start;
  late int savedAt;
  late Map<String, Object?> device;
  final calls = <MethodCall>[];
  Completer<void>? readingClock;

  void prepare({bool resumed = true}) {
    SharedPreferences.setMockInitialValues({});
    if (resumed) {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    } else {
      binding.resetInternalState();
    }
    final root = Directory.systemTemp.createTempSync('companion-delivery');
    start = DateTime.fromMillisecondsSinceEpoch(binding.clock.now().millisecondsSinceEpoch ~/ 1000 * 1000, isUtc: true);
    savedAt = start.subtract(const Duration(days: 1)).millisecondsSinceEpoch;
    db = sqlite3.open('${root.path}/memory.sqlite');
    store = CompanionMemoryStore(db, nowMilliseconds: () => savedAt);
    owner = CompanionMemoryOwner(store, CompanionLocal.at(root));
    device = {'executorId': 'phone'};
    calls.clear();
    readingClock = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'capabilities':
          return device;
        case 'clock':
          await readingClock?.future;
          return {'utcMs': binding.clock.now().millisecondsSinceEpoch, 'zoneId': 'UTC', 'offsetSeconds': 0};
        case 'resolve':
          final args = call.arguments as Map;
          final utc = DateTime.parse("${args['localDate']}T${args['localTime']}Z");
          return {
            'kind': 'unique',
            'moments': [
              {'epochMs': utc.millisecondsSinceEpoch, 'offsetSeconds': 0},
            ],
          };
        case 'openSettings':
          return null;
        default:
          throw StateError('Unexpected ${call.method}');
      }
    });
    addTearDown(() {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, null);
      owner.dispose();
      root.deleteSync(recursive: true);
    });
  }

  CompanionReminderSpec spec(String title, int seconds) {
    final at = start.add(Duration(seconds: seconds));
    return CompanionReminderSpec(
      text: title,
      localDate: at.toIso8601String().substring(0, 10),
      localTime: at.toIso8601String().substring(11, 19),
      zoneId: 'UTC',
      epochMs: at.millisecondsSinceEpoch,
      offsetSeconds: 0,
    );
  }

  String create(String title, int seconds, {String state = 'done', String? reason}) {
    final source = store.submitMessage(
      id: 'source-$title',
      sessionId: store.lightSessionId,
      text: title,
      saidAtUtc: savedAt,
      offsetMinutes: 0,
      offsetSeconds: 0,
      zoneId: 'UTC',
    );
    final task = store.createReminderFromMessage(
      messageId: source['id']! as String,
      expectedSourceRev: 1,
      itemNo: 0,
      roomMode: 'light',
      executorId: 'phone',
      reminder: spec(title, seconds),
    );
    final id = task['task_id']! as String;
    db.execute('UPDATE companion_task_revisions SET state=?, wait_reason=? WHERE task_id=?', [state, reason, id]);
    return id;
  }

  // Like the independent native writer, commit without calling owner.changed().
  void event(String id, String kind, {String? outcome, String? reason, String step = 'notification'}) {
    final now = binding.clock.now().millisecondsSinceEpoch;
    if (kind == 'claimed' && step == 'notification') {
      db.execute(
        "UPDATE companion_task_revisions SET notification_claim_id='attempt', notification_claimed_at_ms=? WHERE task_id=?",
        [now, id],
      );
    }
    db.execute(
      '''
      INSERT INTO companion_task_receipts(task_id,task_rev,step_key,attempt_id,event_kind,
        executor_id,occurred_at_ms,effect_id,outcome,detail_json)
      VALUES(?,1,?,?,?,'phone',?,'tag',?,?)
    ''',
      [
        id,
        step,
        kind == 'active_observed' ? 'observation' : 'attempt',
        kind,
        now,
        outcome,
        if (reason == null) null else jsonEncode({'reason': reason}),
      ],
    );
  }

  Future<L10n> show(WidgetTester tester, [String? id]) async {
    savedAt = binding.clock.now().millisecondsSinceEpoch;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [activeConnectionProvider.overrideWithValue(const AsyncData<HostConnection?>(null))],
        child: MaterialApp(
          theme: buildDarkTheme(),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          home: CompanionTasksPage(memory: owner, taskId: id, allSessions: id == null),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return L10n.of(tester.element(find.byType(CompanionTasksPage)));
  }

  testWidgets('detail follows posted, observed and opened evidence across the deadline without a wake', (tester) async {
    prepare();
    final id = create('起床', 60);
    create('出门', 3600);
    event(id, 'returned', step: 'alarm.register', outcome: 'succeeded');
    final l10n = await show(tester);
    await tester.tap(find.text('起床'));
    await tester.pumpAndSettle();
    expect(find.text(l10n.companionReminderCancel), findsOneWidget);
    final due = start.add(const Duration(minutes: 1));
    await tester.pump(due.difference(binding.clock.now()) - const Duration(milliseconds: 1));
    expect(find.text(l10n.companionReminderCancel), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1));
    expect(binding.clock.now().isAtSameMomentAs(due), isTrue);
    expect(find.text(l10n.companionReminderDuePending), findsOneWidget);
    expect(find.text(l10n.companionReminderCancel), findsNothing);
    expect(find.text(l10n.companionReminderDone), findsNothing);

    event(id, 'received');
    event(id, 'claimed');
    event(id, 'returned', outcome: 'succeeded');
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(l10n.companionReminderNotificationSubmitted), findsOneWidget);
    event(id, 'active_observed');
    await tester.pump(const Duration(seconds: 4));
    expect(find.text(l10n.companionReminderNotificationActive), findsOneWidget);
    event(id, 'opened');
    await tester.pump(const Duration(seconds: 25));
    expect(find.text(l10n.companionReminderNotificationOpened), findsOneWidget);
    Navigator.of(tester.element(find.text('起床'))).pop();
    await tester.pumpAndSettle();
    expect(find.text(l10n.companionReminderNotificationOpened), findsOneWidget);
    expect(tester.getTopLeft(find.text('出门')).dy, lessThan(tester.getTopLeft(find.text('起床')).dy));
    expect(calls.every((call) => call.method == 'capabilities'), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('list retires a due time and still sees a late silent notification without a Dart event', (tester) async {
    prepare(resumed: false);
    final id = create('带伞', 60);
    final l10n = await show(tester);
    SettingsTile tile() => tester.widget(find.widgetWithText(SettingsTile, '带伞'));
    expect(tile().value, isNotNull);
    await tester.pump(start.add(const Duration(minutes: 1)).difference(binding.clock.now()));
    expect(binding.clock.now().millisecondsSinceEpoch, store.task(id)!['epoch_ms']);
    expect(tile().value, isNull);
    expect(tile().subtitle, l10n.companionReminderDuePending);
    event(id, 'received');
    await tester.pump(const Duration(seconds: 49));
    expect(tile().subtitle, l10n.companionReminderDeliveryUnconfirmed);
    event(id, 'claimed');
    event(id, 'returned', outcome: 'succeeded', reason: 'notification_channel_silent');
    await tester.pump(const Duration(minutes: 1));
    expect(tile().subtitle, contains(l10n.companionReminderNotificationSubmitted));
    expect(tile().subtitle, contains(l10n.companionReminderNotificationChannelSilent));
    expect(calls.every((call) => call.method == 'capabilities'), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('old history reads only visible receipt groups and schedules no more polls', (tester) async {
    prepare();
    for (var i = 0; i < 60; i++) {
      final id = create('旧提醒$i', -7200);
      event(id, 'returned', step: 'alarm.register', outcome: 'succeeded');
    }
    var reads = 0;
    db.trace = SqliteTraceCallback(
      (trace) {
        if (trace is SqliteTraceStatement && (trace.sql?.contains('FROM companion_task_receipts') ?? false)) reads++;
        return 0;
      },
      row: false,
      profile: false,
    );
    final l10n = await show(tester);
    expect(find.text(l10n.companionReminderDeliveryUnconfirmed), findsWidgets);
    expect(reads, inExclusiveRange(0, 60));
    final settled = reads;
    await tester.pump(const Duration(minutes: 5));
    expect(reads, settled);
    await tester.drag(find.byType(CustomScrollView).first, const Offset(0, -1500));
    await tester.pumpAndSettle();
    expect(reads, greaterThan(settled));
    db.trace = null;
    await tester.pumpWidget(const SizedBox());
  });

  for (final kind in ['blocked', 'failed', 'skipped', 'registration_failed', 'legacy']) {
    testWidgets('$kind reminder cannot be withdrawn or mistaken for a delivered notification', (tester) async {
      prepare();
      final id = kind == 'registration_failed'
          ? create('喝水', 60, state: 'failed', reason: 'invalid_time')
          : create('喝水', -49);
      if (kind == 'blocked') {
        // Older executors could block before writing a notification claim.
        event(id, kind, outcome: 'not_performed', reason: 'notification_group_disabled');
      } else if (kind == 'failed' || kind == 'skipped') {
        event(id, 'claimed');
        event(id, kind, outcome: kind == 'failed' ? 'unknown' : 'not_performed');
      }
      final l10n = await show(tester, id);
      final expected = switch (kind) {
        'blocked' => l10n.companionReminderNotificationBlocked,
        'failed' => l10n.companionReminderNotificationFailed,
        'skipped' => l10n.companionReminderNotificationSkipped,
        'registration_failed' => l10n.companionReminderInvalidTime,
        _ => l10n.companionReminderDeliveryUnconfirmed,
      };
      expect(find.text(expected), findsOneWidget);
      expect(find.text(l10n.companionReminderCancel), findsNothing);
      expect(find.text(l10n.companionReminderDone), findsNothing);
      if (kind == 'blocked') {
        await tester.tap(find.text(l10n.companionReminderSettings));
        await tester.pump();
        expect(calls.last.arguments, {'kind': 'notifications'});
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('live switches distinguish channel, group and app blocks and clear stale registration warnings', (
    tester,
  ) async {
    prepare();
    final id = create('出门', 3600, reason: 'notifications_disabled');
    final l10n = await show(tester);
    Future<void> resume({bool app = true, bool channel = true, bool group = true}) async {
      device.addAll({
        'notifications': app && channel && group,
        'appNotifications': app,
        'channelNotifications': channel,
        'groupNotifications': group,
      });
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
    }

    // A legacy executor provided only its identity.
    expect(find.text(l10n.companionReminderNotificationsMissing), findsOneWidget);
    await resume(channel: false);
    expect(find.text(l10n.companionReminderChannelMissing), findsOneWidget);
    expect(find.text(l10n.companionReminderNotificationsMissing), findsNothing);
    await resume(group: false);
    expect(find.text(l10n.companionReminderGroupMissing), findsOneWidget);
    expect(find.text(l10n.companionReminderNotificationsMissing), findsNothing);
    await resume(app: false, channel: false);
    expect(find.text(l10n.companionReminderNotificationsMissing), findsOneWidget);
    expect(find.text(l10n.companionReminderChannelMissing), findsNothing);
    await resume();
    expect(tester.widget<SettingsTile>(find.widgetWithText(SettingsTile, '出门')).subtitle, isNull);
    await tester.tap(find.text('出门'));
    await tester.pumpAndSettle();
    expect(find.text(l10n.companionReminderDone), findsOneWidget);
    expect(find.text(l10n.companionReminderSettings), findsNothing);
    expect(store.task(id)!['wait_reason'], 'notifications_disabled');
    expect(calls.every((call) => call.method == 'capabilities'), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('legacy capabilities preserve a specific channel warning', (tester) async {
    prepare();
    final id = create('出门', 3600, reason: 'notification_channel_disabled');
    device['notifications'] = false;
    final l10n = await show(tester, id);
    expect(find.text(l10n.companionReminderChannelMissing), findsOneWidget);
    expect(find.text(l10n.companionReminderNotificationsMissing), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('silent and inexact settings keep the future alarm actionable', (tester) async {
    prepare();
    final id = create('出门', 3600, reason: 'notification_channel_silent');
    device.addAll({'channelSound': false, 'channelVibration': false, 'exactAlarms': false});
    final l10n = await show(tester, id);
    expect(find.textContaining(l10n.companionReminderNotificationChannelSilent), findsOneWidget);
    expect(find.textContaining(l10n.companionReminderVibrationOff), findsOneWidget);
    expect(find.textContaining(l10n.companionReminderAlarmInexact), findsOneWidget);
    expect(find.text(l10n.companionReminderCancel), findsOneWidget);
    await tester.tap(find.text(l10n.companionReminderExactSettings));
    await tester.pump();
    expect(calls.last.arguments, {'kind': 'exactAlarms'});
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('opening a previous revision cannot settle or disable the new reminder', (tester) async {
    prepare();
    final id = create('起床', -49);
    event(id, 'claimed');
    event(id, 'opened');
    savedAt = start.millisecondsSinceEpoch;
    store.submitMessage(
      id: 'change',
      sessionId: store.lightSessionId,
      text: '改到九点',
      saidAtUtc: savedAt,
      offsetMinutes: 0,
    );
    store.amendReminder(
      taskId: id,
      expectedTaskRev: 1,
      messageId: 'change',
      expectedSourceRev: 1,
      itemNo: 0,
      reminder: spec('起床', 3600),
    );
    final l10n = await show(tester, id);
    expect(find.text(l10n.companionReminderQueued), findsOneWidget);
    expect(find.text(l10n.companionReminderNotificationOpened), findsNothing);
    expect(find.text(l10n.companionReminderCancel), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a cancellation that crossed the deadline never creates a new revision', (tester) async {
    prepare();
    final id = create('起床', 60);
    final l10n = await show(tester, id);
    readingClock = Completer<void>();
    await tester.tap(find.text(l10n.companionReminderCancel));
    await tester.pump();
    expect(calls.last.method, 'clock');
    await tester.pump(const Duration(minutes: 1));
    readingClock!.complete();
    await tester.pumpAndSettle();
    expect(store.task(id)!['task_rev'], 1);
    expect(store.messages(), hasLength(1));
    expect(find.text(l10n.companionReminderCancel), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an expired amendment keeps the original alarm and explains the error in the editor', (tester) async {
    prepare();
    final id = create('带伞', 3600);
    final l10n = await show(tester, id);
    await tester.tap(find.text(l10n.companionReminderEdit));
    await tester.pumpAndSettle();
    final past = start.subtract(const Duration(days: 1)).toIso8601String().substring(0, 10);
    await tester.enterText(find.byType(TextFormField).at(1), '$past 03:00');
    await tester.tap(find.text(l10n.commonSave));
    await tester.pumpAndSettle();
    expect(find.text(l10n.companionReminderTimePassedEdit), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(store.task(id)!['task_rev'], 1);
    expect(calls.where((call) => call.method == 'wake'), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
}

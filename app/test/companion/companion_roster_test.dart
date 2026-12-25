import 'dart:io';

import 'package:dsh_app/companion/companion_keeper.dart';
import 'package:dsh_app/companion/companion_pack.dart';
import 'package:dsh_app/companion/companion_roster.dart';
import 'package:dsh_app/companion/companion_state.dart';
import 'package:dsh_app/l10n/gen/app_localizations.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/ui/companion/companion_page.dart';
import 'package:dsh_app/ui/companion/companion_room_panel.dart';
import 'package:dsh_app/ui/companion/companion_stage.dart';
import 'package:dsh_app/ui/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../workshop/support.dart' show workshopCharacter, workshopRuntime, workshopRuntimeDigest, workshopZip;
import 'companion_test_settle.dart';
import 'phone_keeper_fake.dart';

class _Settings extends SettingsController {
  @override
  AppSettings build() => const AppSettings(loaded: true);
}

Future<void> _until(WidgetTester tester, bool Function() done) async {
  final wait = Stopwatch()..start();
  while (!done() && wait.elapsed < const Duration(seconds: 15)) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
  }
  expect(done(), isTrue);
}

void main() {
  test('shelf names are scoped to requested keys and invalid names fall back per pack', () async {
    SharedPreferences.setMockInitialValues({
      'companion_name': 'Current',
      'companion_identity_v1:one': '{"name":"  Alice  ","custom":"not a name"}',
      'companion_identity_v1:two': '{"name":"Bob"}',
      'companion_identity_v1:blank': '{"name":"  "}',
      'companion_identity_v1:bad': '{',
      'companion_identity_v1:wrong': '{"name":42}',
      'companion_identity_v1:other': '{"name":"Unrelated"}',
    });
    expect(await companionShelvedNames(['two', 'bad', 'blank', 'wrong', 'missing', 'one']), {
      'one': 'Alice',
      'two': 'Bob',
    });
  });

  testWidgets('shelf reads wait for handoffs, renames and removals', (tester) async {
    SharedPreferences.setMockInitialValues({});
    late WidgetRef ref;
    await tester.pumpWidget(
      ProviderScope(
        child: Consumer(
          builder: (context, r, _) {
            ref = r;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    await companionAdoptIdentity(ref, 'A');
    await ref.read(companionNameProvider.notifier).set('Alice');
    final switchToB = companionAdoptIdentity(ref, 'B');
    expect(await companionShelvedNames(['A']), {'A': 'Alice'});
    expect(await switchToB, isTrue);
    await ref.read(companionNameProvider.notifier).set('Bob');
    final switchToA = companionAdoptIdentity(ref, 'A');
    expect(await companionShelvedNames(['B']), {'B': 'Bob'});
    expect(await switchToA, isTrue);
    expect(ref.read(companionNameProvider), 'Alice');

    await ref.read(companionNameProvider.notifier).set('Alice 2');
    await companionAdoptIdentity(ref, 'B');
    expect(await companionShelvedNames(['A']), {'A': 'Alice 2'});
    final removal = companionForgetIdentity(ref, 'A');
    expect(await companionShelvedNames(['A']), isEmpty);
    await removal;
    expect(ref.read(companionNameProvider), 'Bob');
  });

  testWidgets('same-name packs show their own nicknames in the roster and removal dialog', (tester) async {
    tester.view.physicalSize = const Size(1080, 3200);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final root = Directory.systemTemp.createTempSync('companion-roster-names');
    addTearDown(() => root.deleteSync(recursive: true));
    final pack = CompanionPackStore(root, expectedRuntime: workshopRuntimeDigest());
    for (final moc in [5, 6]) {
      final zip = workshopZip(root, {...workshopRuntime(), ...workshopCharacter(name: 'Companion', moc: moc)});
      await settleMixed(tester, pack.install(zip.path));
    }
    final roster = await settleMixed(tester, pack.roster());
    final active = roster.singleWhere((entry) => entry.active).key;
    final other = roster.singleWhere((entry) => !entry.active).key;
    SharedPreferences.setMockInitialValues({
      'companion_touch_hint_done': true,
      'companion_home_hint_done': true,
      'companion_identity_owner': active,
      'companion_name': '小白',
      'companion_identity_v1:$active': '{"name":"旧名字"}',
      'companion_identity_v1:$other': '{"name":"小蓝"}',
    });
    CompanionStageEvents? stage;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          activeConnectionProvider.overrideWithValue(const AsyncData(null)),
          companionPhoneKeeperProvider.overrideWithValue((_) => FakePhoneKeeper()),
          settingsProvider.overrideWith(_Settings.new),
        ],
        child: MaterialApp(
          theme: buildDarkTheme(),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          home: CompanionPage(
            storeOverride: pack,
            sections: true,
            stageBuilder: (_, events) {
              stage = events;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 20));
    });
    await _until(tester, () => stage != null);
    stage!.onReady();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 8));
    await tester.tap(find.text('她').last);
    await tester.pumpAndSettle();
    final rows = find.byType(CompanionRosterRow);
    await _until(tester, () => rows.evaluate().length == 2);
    final entries = tester.widgetList<CompanionRosterRow>(rows);
    expect(entries.singleWhere((row) => row.active).name, '小白');
    final shelved = entries.singleWhere((row) => !row.active);
    expect(shelved.name, '小蓝');
    expect(shelved.subtitle, 'Author');
    shelved.onMore!();
    await tester.pumpAndSettle();
    await tester.tap(find.text('从手机上移除'));
    await tester.pumpAndSettle();
    expect(find.textContaining('把「小蓝」从这台手机上移除'), findsOneWidget);
  });
}

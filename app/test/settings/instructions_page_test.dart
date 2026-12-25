import 'dart:convert';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/share_code/guest_fs.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/state/workspaces_state.dart';
import 'package:dsh_app/ui/settings/index/settings_pages.dart';
import 'package:dsh_app/ui/settings/instructions_page.dart';
import 'package:dsh_app/ui/settings/personalization_page.dart';
import 'package:dsh_app/ui/settings/settings_widgets.dart';
import 'package:dsh_client/dsh_client.dart' hide SettingsSection;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../phone/support.dart' show FixedActiveHost;
import '../share_code/support/fake_engine.dart' show tempGuest, writeGuest;
import '../shell/golden_harness.dart';
import '../workspace/support.dart' show FixedWorkspacePrefs;

class _Registry extends WorkspacesController {
  @override
  WorkspacesState build() => const WorkspacesState(
    status: WorkspacesStatus.ready,
    workspaces: [
      Workspace(workspaceId: 'a', title: 'Alpha', path: '/a', sessionIds: []),
      Workspace(workspaceId: 'b', title: 'Beta', path: '/b', sessionIds: []),
    ],
  );
}

// Exercise the client codecs without a socket or a live engine.
class _Engine extends DshConnection {
  _Engine() : super(Uri.parse('http://127.0.0.1'));

  final reads = <String>[];
  final writes = <Map<String, Object?>>[];
  final previews = <Map<String, Object?>>[];
  final files = <String, String>{'a': 'original A'};
  bool unsupported = false;

  String? version(String id) => files.containsKey(id) ? 'v:${files[id]}' : null;

  @override
  Future<DshHttpResponse> postJson(String path, Object? body, {Duration? timeout}) async {
    final args = body as Map<String, Object?>;
    DshHttpResponse reply(Map<String, Object?> json, [int status = 200]) =>
        DshHttpResponse(status, 'application/json', utf8.encode(jsonEncode(json)));
    if (path == '/dsh-go/v1/instructions/preview') {
      previews.add(args);
      return reply({
        'text': '# engine\n\n<!-- exact -->\n',
        'sources': ['global', 'local'],
        'omitted': ['excluded'],
        'truncated': ['shortened'],
      });
    }
    final id = args['workspaceId'] as String;
    if (path == '/dsh-go/v1/instructions/read') {
      reads.add(id);
      if (unsupported) return reply({}, 404);
    } else if (path == '/dsh-go/v1/instructions/write') {
      writes.add(args);
      if (args['version'] != version(id)) {
        return reply({
          'error': {'code': 'instructions/conflict'},
        }, 409);
      }
      files[id] = args['text'] as String;
    } else {
      throw StateError(path);
    }
    return reply({'text': files[id] ?? '', 'version': version(id)});
  }
}

void main() {
  late GuestFs fs;
  late _Engine engine;
  late DshClient client;
  HostConnection? connection;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fs = tempGuest();
    writeGuest(fs, GuestFs.importedAgentsMd, 'original global');
    engine = _Engine();
    client = DshClient(engine);
    connection = HostConnection(client: client, isLocal: true);
  });

  tearDown(() async {
    await client.close();
    fs.root.parent.deleteSync(recursive: true);
  });

  Finder key(String name) => find.byKey(ValueKey('instructions-$name'));
  Finder entry() => find.widgetWithText(SettingsTile, appL10n.hubInstructions);
  String text(WidgetTester tester, String name) => tester.widget<TextField>(key(name)).controller!.text;

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  Future<ProviderContainer> pump(
    WidgetTester tester, {
    HostRef host = HostRef.local,
    String os = 'android',
    String? selected = 'a',
    bool open = true,
  }) async {
    usePhoneSurface(tester);
    tester.view.physicalSize = const Size(390 * 2, 1300 * 2);
    await tester.pumpWidget(
      goldenApp(
        home: const PersonalizationPage(),
        brightness: Brightness.light,
        overrides: [
          operatingSystemProvider.overrideWithValue(os),
          activeHostProvider.overrideWith(() => FixedActiveHost(host)),
          activeConnectionProvider.overrideWith((_) => AsyncData(connection)),
          workspacesProvider.overrideWith(_Registry.new),
          workspacePrefsProvider.overrideWith(
            () => FixedWorkspacePrefs(WorkspacePrefs(loaded: true, selected: selected)),
          ),
          guestFsProvider.overrideWith((_) async => fs),
          settingsProvider.overrideWith(() => FakeSettings(const AppSettings(loaded: true))),
        ],
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(tester.element(find.byType(PersonalizationPage)));
    if (open) await tap(tester, entry());
    return container;
  }

  test('settings search opens the local Android editor under personalization', () {
    final spot = SettingsIndex.entry(SettingsPageId.customInstructions);
    expect(spot.page, SettingsPageId.personalization);
    expect(spot.condition, SpotCondition.localHost);
    expect(SettingsIndex.androidOnly(spot), isTrue);
    expect(spotPage(spot), isA<InstructionsPage>());
  });

  for (final (os, host) in [
    ('ios', HostRef.local),
    ('ohos', HostRef.local),
    ('windows', HostRef.local),
    ('android', const HostRef.ssh('pc')),
    ('android', const HostRef.relay('pc')),
  ]) {
    testWidgets('no instructions entry on $os / $host', (tester) async {
      await pump(tester, os: os, host: host, open: false);
      expect(entry(), findsNothing);
      expect(find.text(appL10n.hubSettingsPreferences), host.isLocal ? findsOneWidget : findsNothing);
    });
  }

  testWidgets('offline: raw preview, restore, save and delete use the same personal preferences file', (tester) async {
    connection = null;
    await pump(tester);
    expect(find.text(appL10n.hubInstructionsOffline), findsOneWidget);
    expect(tester.widget<FilledButton>(key('preview')).onPressed, isNull);
    expect(key('workspace'), findsNothing);
    expect(text(tester, 'global'), 'original global');
    await tester.enterText(key('global'), 'draft\n  # literal');
    await tester.pump();
    await tap(tester, find.text(appL10n.hubInstructionsRaw));
    expect(tester.widget<SelectableText>(find.byType(SelectableText)).data, 'draft\n  # literal');
    await back(tester);
    await tap(tester, key('restore-global'));
    expect(text(tester, 'global'), 'original global');
    await tester.enterText(key('global'), 'new preferences\nsecond line');
    await tester.pump();
    await tap(tester, key('save-global'));
    expect(await fs.readImportedAgentsMd(), 'new preferences\nsecond line');
    await back(tester);
    expect(find.text('new preferences'), findsOneWidget);
    await tap(tester, entry());
    await tester.enterText(key('global'), '  \n');
    await tester.pump();
    await tap(tester, key('save-global'));
    expect(fs.file(GuestFs.importedAgentsMd).existsSync(), isFalse);
    expect(engine.reads, isEmpty);
    expect(engine.previews, isEmpty);
  });

  testWidgets('merged preview passes both drafts as-is and displays the literal engine result without saving', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('/a/AGENTS.md'), findsOneWidget);
    expect(text(tester, 'workspace'), 'original A');
    await tester.enterText(key('global'), 'new global\n');
    await tester.enterText(key('workspace'), '');
    await tester.pump();
    await tap(tester, key('preview'));
    expect(engine.previews.single, {'workspaceId': 'a', 'globalDraft': 'new global\n', 'workspaceDraft': ''});
    expect(engine.writes, isEmpty);
    expect(await fs.readImportedAgentsMd(), 'original global');
    expect(tester.widgetList<SelectableText>(find.byType(SelectableText)).map((t) => t.data), [
      'global\nlocal',
      'excluded',
      'shortened',
      '# engine\n\n<!-- exact -->\n',
    ]);
    expect(find.text(appL10n.hubInstructionsOmitted), findsOneWidget);
    expect(find.text(appL10n.hubInstructionsTruncated), findsOneWidget);
    await back(tester);
    expect(text(tester, 'global'), 'new global\n');
    await tap(tester, key('restore-workspace'));
    expect(text(tester, 'workspace'), 'original A');
    await tester.enterText(key('global'), ' \n');
    await tester.pump();
    await tap(tester, key('preview'));
    expect(engine.previews.last, {'workspaceId': 'a', 'globalDraft': ''});
  });

  testWidgets('global-only preview needs no workspace, and does not synthesize a draft', (tester) async {
    await pump(tester, selected: null);
    await tap(tester, key('preview'));
    expect(engine.reads, isEmpty);
    expect(engine.previews.single, isEmpty);
  });

  testWidgets('workspace switch and back protect drafts without changing the drawer selection', (tester) async {
    final container = await pump(tester);
    await tester.enterText(key('global'), 'keep this');
    await tester.enterText(key('workspace'), 'draft A');
    await tester.pump();
    for (final discard in [false, true]) {
      await tap(tester, key('picker'));
      await tap(tester, find.text('Beta'));
      await tap(tester, find.text(discard ? appL10n.botsDiscard : appL10n.botsKeepEditing));
      expect(text(tester, 'workspace'), discard ? '' : 'draft A');
      expect(text(tester, 'global'), 'keep this');
    }
    expect(engine.reads, ['a', 'b']);
    expect(container.read(workspacePrefsProvider).selected, 'a');
    await tester.enterText(key('workspace'), 'draft B');
    await tester.pump();
    await tap(tester, key('save-workspace'));
    expect(engine.writes.single, {'workspaceId': 'b', 'text': 'draft B', 'version': null});
    expect(await fs.readImportedAgentsMd(), 'original global');
    await tester.enterText(key('workspace'), '');
    await tester.pump();
    await tap(tester, key('save-workspace'));
    expect(engine.writes.last, {'workspaceId': 'b', 'text': '', 'version': 'v:draft B'});
    await back(tester);
    await tap(tester, find.text(appL10n.botsKeepEditing));
    expect(text(tester, 'global'), 'keep this');
    await back(tester);
    await tap(tester, find.text(appL10n.botsDiscard));
    expect(find.byType(InstructionsPage), findsNothing);
    expect(await fs.readImportedAgentsMd(), 'original global');
  });

  for (final scope in ['workspace', 'global']) {
    testWidgets('a conflicting $scope save keeps the draft until an explicit reload', (tester) async {
      await pump(tester);
      await tester.enterText(key(scope), 'mine');
      await tester.pump();
      if (scope == 'workspace') {
        engine.files['a'] = 'theirs';
      } else {
        writeGuest(fs, GuestFs.importedAgentsMd, 'theirs');
      }
      await tap(tester, key('save-$scope'));
      expect(text(tester, scope), 'mine');
      expect(find.text(appL10n.hubInstructionsConflict), findsOneWidget);
      expect(key('save-$scope'), findsNothing);
      await tap(tester, find.text(appL10n.hubInstructionsReload));
      await tap(tester, find.text(appL10n.botsKeepEditing));
      expect(text(tester, scope), 'mine');
      await tap(tester, find.text(appL10n.hubInstructionsReload));
      await tap(tester, find.text(appL10n.botsDiscard));
      expect(text(tester, scope), 'theirs');
      expect(engine.writes.length, scope == 'workspace' ? 1 : 0);
    });
  }

  testWidgets('a remote replacement connection cannot receive the local draft', (tester) async {
    final container = await pump(tester);
    await tester.enterText(key('workspace'), 'local only');
    connection = HostConnection(client: client, isLocal: false);
    container.invalidate(activeConnectionProvider);
    await tester.pumpAndSettle();
    expect(text(tester, 'workspace'), 'local only');
    expect(tester.widget<TextField>(key('workspace')).readOnly, isTrue);
    expect(tester.widget<FilledButton>(key('save-workspace')).onPressed, isNull);
    expect(tester.widget<FilledButton>(key('preview')).onPressed, isNull);
    expect(engine.writes, isEmpty);
    expect(engine.previews, isEmpty);
    connection = HostConnection(client: client, isLocal: true);
    container.invalidate(activeConnectionProvider);
    await tester.pumpAndSettle();
    expect(text(tester, 'workspace'), 'local only');
    expect(tester.widget<TextField>(key('workspace')).readOnly, isFalse);
  });

  testWidgets('an unsupported instruction endpoint never redirects workspace edits to preferences', (tester) async {
    engine.unsupported = true;
    await pump(tester);
    expect(find.text(appL10n.hubInstructionsUnsupported), findsOneWidget);
    expect(key('workspace'), findsNothing);
    expect(text(tester, 'global'), 'original global');
    expect(engine.writes, isEmpty);
  });
}

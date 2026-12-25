import 'dart:async';

import 'package:dsh_app/companion/companion_voice.dart';
import 'package:dsh_app/companion/companion_voice_source.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/ui/companion/companion_voice_page.dart';
import 'package:dsh_app/ui/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dsh/companion_voice');
  const system = CompanionVoiceSettings(on: true);
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  ProviderContainer container(String os) {
    final scope = ProviderContainer(overrides: [operatingSystemProvider.overrideWithValue(os)]);
    addTearDown(scope.dispose);
    return scope;
  }

  for (final os in ['android', 'ios', 'ohos']) {
    test('legacy boolean preview on $os keeps one admission and no cross-platform flags', () async {
      final calls = <MethodCall>[];
      var ready = false;
      var accepted = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'stop') return null;
        calls.add(call);
        return call.method == 'ready' ? ready : accepted;
      });
      final speaker = container(os).read(companionSpeakerProvider);
      final unavailable = os == 'android' ? 'tts-service-unavailable' : 'no-phone-voice';
      expect(await speaker.preview(system, '一。'), unavailable);
      ready = true;
      expect(await speaker.preview(system, '二。'), unavailable);
      accepted = true;
      expect(await speaker.preview(system, '三。'), isNull);
      expect(calls.map((c) => c.method), ['ready', 'ready', 'speak', 'ready', 'speak']);
      for (final call in calls) {
        final args = call.arguments as Map;
        expect(args['reportFailure'], os == 'android' ? true : null);
        if (call.method == 'ready') {
          expect(args['language'], 'zh-CN');
        } else {
          expect(args['flush'], isTrue);
          expect(args.containsKey('call'), isFalse);
        }
      }
    });
  }

  test('a failed Android warm-up terminates the line without a second native attempt', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return false;
    });
    final speaker = container('android').read(companionSpeakerProvider);
    final event = speaker.events.first;
    speaker.speak('failed', '不应换语言朗读。');
    final failed = await event;
    expect((failed.id, failed.type), ('failed', CompanionVoiceEventType.error));
    expect(calls.map((c) => c.method), ['ready']);
    expect(calls.single.arguments, {'language': 'zh-CN'});
  });

  test('only the current Android generation updates readiness after reconnect', () async {
    final old = Completer<bool>();
    final submitted = Completer<void>();
    var probes = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready' && ++probes == 1) return old.future;
      if (call.method == 'speak') submitted.complete();
      return true;
    });
    final speaker = container('android').read(companionSpeakerProvider);
    final warming = speaker.warmPhone();
    speaker.stop();
    expect(await speaker.ready(system), isTrue);
    old.complete(false);
    expect(await warming, isFalse);
    speaker.speak('new', '新句。');
    await submitted.future;
    expect(probes, 2);
  });

  test('a late Android admission error cannot replace the newer preview or replay a line', () async {
    final entered = Completer<void>();
    final pending = Completer<bool>();
    final lines = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'speak') {
        lines.add((call.arguments as Map)['text'] as String);
        if (lines.length == 1) {
          entered.complete();
          return pending.future;
        }
      }
      return true;
    });
    final speaker = container('android').read(companionSpeakerProvider);
    final old = speaker.preview(system, '旧。');
    await entered.future;
    expect(await speaker.preview(system, '新。'), isNull);
    pending.completeError(PlatformException(code: 'tts-language-unavailable'));
    expect(await old, 'cancelled');
    expect(lines, ['旧。', '新。']);
  });

  testWidgets('Android preview distinguishes a lost service from confirmed missing Chinese', (tester) async {
    tester.view.physicalSize = const Size(1080, 3200);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'companion_voice_v1': '{"source":"system"}'});
    final scope = container('android');
    await tester.runAsync(() => scope.read(companionVoiceSettingsProvider.notifier).ready());
    var failure = 'tts-service-unavailable';
    var stage = 'ready';
    final lines = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'speak') lines.add((call.arguments as Map)['text'] as String);
      if (call.method == stage) throw PlatformException(code: failure);
      return true;
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          theme: buildDarkTheme(),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          home: const CompanionVoicePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final strings = tester.element(find.byType(CompanionVoicePage)).l10n;
    Future<void> preview(String expected) async {
      await tester.tap(find.text(strings.companionVoicePreview));
      await tester.pumpAndSettle();
      expect(find.text(expected), findsOneWidget);
      expect(find.text(strings.companionVoiceUnavailable), findsNothing);
    }

    await preview(strings.companionVoiceServiceUnavailable);
    failure = 'tts-language-unavailable';
    await preview(strings.companionVoiceLanguageUnavailable);
    expect(lines, isEmpty);
    stage = 'speak';
    failure = 'tts-service-unavailable';
    await preview(strings.companionVoiceServiceUnavailable);
    stage = '';
    await preview(strings.companionVoicePreviewOk);
    expect(lines, [strings.companionVoiceHello, strings.companionVoiceHello]);

    final reconnecting = Completer<bool>();
    final controls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      controls.add(call.method);
      if (call.method == 'ready') return reconnecting.future;
      if (call.method == 'speak') lines.add((call.arguments as Map)['text'] as String);
      return true;
    });
    await tester.tap(find.text(strings.companionVoicePreview));
    await tester.pump();
    expect(find.text(strings.companionVoicePreviewing), findsOneWidget);
    expect(controls.last, 'ready');
    await tester.tap(find.byKey(const ValueKey('voice-source-deepseek')));
    await tester.pumpAndSettle();
    expect(scope.read(companionVoiceSettingsProvider)!.source, CompanionVoiceSource.deepseek);
    expect(controls, containsAllInOrder(['ready', 'stop']));
    reconnecting.complete(true);
    await tester.pumpAndSettle();
    expect(lines, hasLength(2), reason: 'the old phone preview must not speak after a source change');
    expect(find.text(strings.companionVoicePreviewOk), findsNothing);
    expect(find.textContaining('cancelled'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}

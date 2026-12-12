import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
// ignore: depend_on_referenced_packages
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_app/state/provider_keys.dart';
import 'package:dsh_app/state/settings_state.dart';

import '../providers/support.dart';

/// A keystore that no longer decrypts anything, as after a key/algorithm change
/// the plugin cannot migrate.
class _UnreadableStorage extends TestFlutterSecureStoragePlatform {
  _UnreadableStorage() : super({});

  @override
  Future<String?> read({required String key, required Map<String, String> options}) async =>
      throw PlatformException(code: 'BadPaddingException');

  @override
  Future<Map<String, String>> readAll({required Map<String, String> options}) async =>
      throw PlatformException(code: 'BadPaddingException');
}

class _HeldWrite extends TestFlutterSecureStoragePlatform {
  _HeldWrite() : super({});

  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> write({required String key, required String value, required Map<String, String> options}) async {
    if (!entered.isCompleted) {
      entered.complete();
      await release.future;
    }
    await super.write(key: key, value: value, options: options);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  ProviderContainer container() {
    final container = ProviderContainer(
      overrides: [providerKeyVaultProvider.overrideWithValue(MemoryProviderKeyVault())],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('a key whose keystore entry vanished is reported lost, not a first run', () async {
    SharedPreferences.setMockInitialValues({SettingsController.apiKeySavedKey: true});
    final c = container();

    await c.read(settingsProvider.notifier).reloadCredentials();

    final settings = c.read(settingsProvider);
    expect(settings.hasApiKey, isFalse);
    expect(settings.apiKeyLost, isTrue);
  });

  test('a key the keystore still returns is not lost', () async {
    FlutterSecureStorage.setMockInitialValues({'deepseek_api_key': 'sk-test-0000000000000000'});
    SharedPreferences.setMockInitialValues({SettingsController.apiKeySavedKey: true});
    final c = container();

    await c.read(settingsProvider.notifier).reloadCredentials();

    final settings = c.read(settingsProvider);
    expect(settings.apiKey, 'sk-test-0000000000000000');
    expect(settings.apiKeyLost, isFalse);
  });

  test('no key and no saved hint is a first run', () async {
    final c = container();

    await c.read(settingsProvider.notifier).reloadCredentials();

    expect(c.read(settingsProvider).apiKeyLost, isFalse);
  });

  test('a keystore read failure counts as lost when a key was saved', () async {
    SharedPreferences.setMockInitialValues({SettingsController.apiKeySavedKey: true});
    FlutterSecureStoragePlatform.instance = _UnreadableStorage();
    addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
    final c = container();

    await c.read(settingsProvider.notifier).reloadCredentials();

    expect(c.read(settingsProvider).apiKeyLost, isTrue);
  });

  test('setApiKey keeps the saved hint and clears it when the key is cleared', () async {
    final c = container();
    final prefs = await SharedPreferences.getInstance();

    await c.read(settingsProvider.notifier).setApiKey(' sk-test-1234567890123456 ');
    expect(prefs.getBool(SettingsController.apiKeySavedKey), isTrue);
    expect(c.read(settingsProvider).apiKeyLost, isFalse);

    await c.read(settingsProvider.notifier).setApiKey('');
    expect(prefs.containsKey(SettingsController.apiKeySavedKey), isFalse);
    expect(c.read(settingsProvider).apiKeyLost, isFalse);
  });

  test('an existing install gains a saved hint before the next empty read', () async {
    FlutterSecureStorage.setMockInitialValues({'deepseek_api_key': 'legacy'});
    final c = container();
    final settings = c.read(settingsProvider.notifier);
    await settings.settled;
    expect(c.read(settingsProvider).hasApiKey, isTrue);
    FlutterSecureStorage.setMockInitialValues({});
    await settings.reloadCredentials();
    expect(c.read(settingsProvider).apiKeyLost, isTrue);
  });

  test('migration cannot race a clear requested during startup', () async {
    FlutterSecureStorage.setMockInitialValues({'deepseek_api_key': 'legacy'});
    final c = container();
    await c.read(settingsProvider.notifier).setApiKey('');
    expect((await SharedPreferences.getInstance()).containsKey(SettingsController.apiKeySavedKey), isFalse);
    expect(c.read(settingsProvider).hasApiKey, isFalse);
  });

  test('a first run never reads the engine', () async {
    final settings = container().read(settingsProvider.notifier);
    var reads = 0;
    await settings.recoverLostApiKey(
      read: () async {
        reads++;
        return null;
      },
      current: () => true,
    );
    expect(reads, 0);
  });

  group('engine recovery', () {
    setUp(() => SharedPreferences.setMockInitialValues({SettingsController.apiKeySavedKey: true}));

    test('waits for the first settings read and restores a lost item', () async {
      final c = container();
      final settings = c.read(settingsProvider.notifier);
      expect(await settings.recoverLostApiKey(read: () async => 'restored', current: () => true), isTrue);
      expect(c.read(settingsProvider).apiKeyLost, isFalse);
      expect(c.read(settingsProvider).apiKey, 'restored');
      expect(c.read(settingsProvider).apiKeyFromEngine, isTrue);
      await settings.reloadCredentials();
      expect(c.read(settingsProvider).apiKey, 'restored');
    });

    for (final edit in ['replace', 'clear', 'reset', 'disconnect']) {
      test('a late engine read cannot undo $edit', () async {
        final c = container();
        final settings = c.read(settingsProvider.notifier);
        final entered = Completer<void>();
        final result = Completer<String?>();
        var current = true;
        final recovery = settings.recoverLostApiKey(
          read: () {
            entered.complete();
            return result.future;
          },
          current: () => current,
        );
        await entered.future;
        switch (edit) {
          case 'replace':
            await settings.setApiKey('replacement');
          case 'clear':
            await settings.setApiKey('');
          case 'reset':
            await settings.resetCredentials(() async {});
          case 'disconnect':
            current = false;
        }
        result.complete('stale');
        expect(await recovery, isFalse);
        await settings.reloadCredentials();
        expect(c.read(settingsProvider).apiKey, edit == 'replace' ? 'replacement' : '');
        expect(c.read(settingsProvider).apiKeyLost, edit == 'disconnect');
      });
    }

    test('disconnect during the vault write retires the recovery before the next connection', () async {
      final storage = _HeldWrite();
      FlutterSecureStoragePlatform.instance = storage;
      addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
      final c = container();
      final settings = c.read(settingsProvider.notifier);
      var current = true;
      final recovery = settings.recoverLostApiKey(read: () async => 'old', current: () => current);
      await storage.entered.future;
      current = false;
      storage.release.complete();
      expect(await recovery, isFalse);
      expect(storage.data, isEmpty);
      expect(c.read(settingsProvider).apiKeyLost, isTrue);
      expect(await settings.recoverLostApiKey(read: () async => 'new', current: () => true), isTrue);
      expect(storage.data['deepseek_api_key'], 'new');
    });

    test('reset stays deliberate even if the vault still cannot be read', () async {
      final c = container();
      final settings = c.read(settingsProvider.notifier);
      addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
      await settings.resetCredentials(() async => FlutterSecureStoragePlatform.instance = _UnreadableStorage());
      expect(c.read(settingsProvider).apiKeyLost, isFalse);
      expect(await settings.recoverLostApiKey(read: () async => 'old', current: () => true), isFalse);
    });

    test('an edit during the storage write is durable and wins', () async {
      final storage = _HeldWrite();
      FlutterSecureStoragePlatform.instance = storage;
      addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
      final c = container();
      final settings = c.read(settingsProvider.notifier);
      final recovery = settings.recoverLostApiKey(read: () async => 'old', current: () => true);
      await storage.entered.future;
      final edit = settings.setApiKey('new');
      storage.release.complete();
      await recovery;
      await edit;
      expect(storage.data['deepseek_api_key'], 'new');
      expect(c.read(settingsProvider).apiKey, 'new');
      expect(c.read(settingsProvider).apiKeyFromEngine, isFalse);
    });

    test('missing copies and read failures preserve the loss notice', () async {
      final c = container();
      final settings = c.read(settingsProvider.notifier);
      expect(await settings.recoverLostApiKey(read: () async => null, current: () => true), isFalse);
      expect(
        await settings.recoverLostApiKey(read: () async => throw const FormatException(), current: () => true),
        isFalse,
      );
      expect(c.read(settingsProvider).apiKeyLost, isTrue);
    });

    test('a failed write does not block the next edit', () async {
      final storage = _HeldWrite();
      FlutterSecureStoragePlatform.instance = storage;
      addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
      final c = container();
      final settings = c.read(settingsProvider.notifier);
      final recovery = settings.recoverLostApiKey(read: () async => 'old', current: () => true);
      await storage.entered.future;
      storage.release.completeError(PlatformException(code: 'unavailable'));
      expect(await recovery, isFalse);
      expect(c.read(settingsProvider).apiKeyLost, isTrue);
      await settings.setApiKey('new');
      expect(storage.data['deepseek_api_key'], 'new');
    });
  });
}

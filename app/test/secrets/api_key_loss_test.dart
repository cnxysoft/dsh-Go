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
}

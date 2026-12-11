import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
// ignore: depend_on_referenced_packages
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_app/secrets/secure_storage.dart';

class _RecordingStorage extends TestFlutterSecureStoragePlatform {
  _RecordingStorage() : super({});

  Map<String, String>? lastOptions;

  @override
  Future<String?> read({required String key, required Map<String, String> options}) async {
    lastOptions = options;
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Android storage never erases the key on a failed decrypt but still migrates', () async {
    final platform = _RecordingStorage();
    FlutterSecureStoragePlatform.instance = platform;
    addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));

    await const AppSecureStorage.forPlatform('android').read(key: 'deepseek_api_key');

    expect(platform.lastOptions, isNotNull);
    expect(platform.lastOptions!['resetOnError'], 'false');
    expect(platform.lastOptions!['migrateOnAlgorithmChange'], 'true');
  });
}

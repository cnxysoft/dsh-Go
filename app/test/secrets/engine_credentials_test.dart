import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_app/secrets/engine_credentials.dart';

void main() {
  group('engineApiKeyFromYaml', () {
    test('reads the version-1 refs block the current engine writes', () {
      expect(
        engineApiKeyFromYaml('version: 1\nrefs:\n  DEEPSEEK_API_KEY: sk-abc123\nrecords: {}\n'),
        'sk-abc123',
      );
    });

    test('reads the pre-release flat layout', () {
      expect(engineApiKeyFromYaml('DEEPSEEK_API_KEY: sk-flat\n'), 'sk-flat');
    });

    test('unquotes single and double quoted scalars', () {
      expect(engineApiKeyFromYaml('refs:\n  DEEPSEEK_API_KEY: "sk-double"\n'), 'sk-double');
      expect(engineApiKeyFromYaml("refs:\n  DEEPSEEK_API_KEY: 'sk-single'\n"), 'sk-single');
    });

    test('ignores other refs and files without the key', () {
      expect(engineApiKeyFromYaml('version: 1\nrefs:\n  OTHER: x\n'), isNull);
      expect(engineApiKeyFromYaml(''), isNull);
      expect(engineApiKeyFromYaml('not yaml at all'), isNull);
    });

    test('rejects containers and block scalars instead of returning YAML syntax', () {
      expect(engineApiKeyFromYaml('refs:\n  DEEPSEEK_API_KEY: {}\n'), isNull);
      expect(engineApiKeyFromYaml('refs:\n  DEEPSEEK_API_KEY: |\n    sk-block\n'), isNull);
      expect(engineApiKeyFromYaml('refs:\n  DEEPSEEK_API_KEY: "unterminated\n'), isNull);
    });

    test('drops a trailing comment', () {
      expect(engineApiKeyFromYaml('refs:\n  DEEPSEEK_API_KEY: sk-tail # old\n'), 'sk-tail');
    });
  });

  group('recoverLostApiKey', () {
    test('does nothing when the key is not lost', () async {
      final saved = <String>[];
      final recovered = await recoverLostApiKey(
        lost: false,
        read: () async => 'sk-engine',
        save: (key) async => saved.add(key),
      );
      expect(recovered, isFalse);
      expect(saved, isEmpty);
    });

    test('saves the engine copy when the phone copy is lost', () async {
      final saved = <String>[];
      final recovered = await recoverLostApiKey(
        lost: true,
        read: () async => 'sk-engine',
        save: (key) async => saved.add(key),
      );
      expect(recovered, isTrue);
      expect(saved, ['sk-engine']);
    });

    test('leaves the lost state alone when the engine has no copy', () async {
      final saved = <String>[];
      final recovered = await recoverLostApiKey(
        lost: true,
        read: () async => null,
        save: (key) async => saved.add(key),
      );
      expect(recovered, isFalse);
      expect(saved, isEmpty);
    });

    test('never throws when reading or saving fails', () async {
      expect(
        await recoverLostApiKey(lost: true, read: () async => throw const FormatException('bad'), save: (_) async {}),
        isFalse,
      );
      expect(
        await recoverLostApiKey(lost: true, read: () async => 'sk-engine', save: (_) async => throw StateError('keystore')),
        isFalse,
      );
    });
  });
}

import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_app/secrets/engine_credentials.dart';

void main() {
  group('engineApiKeyFromYaml', () {
    test('reads the version-1 refs block the current engine writes', () {
      expect(engineApiKeyFromYaml('version: 1\nrefs:\n  DEEPSEEK_API_KEY: sk-abc123\nrecords: {}\n'), 'sk-abc123');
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

    test('versioned documents never recover an ignored field', () {
      expect(engineApiKeyFromYaml('version: 1\nDEEPSEEK_API_KEY: obsolete\nrefs: {}'), isNull);
      expect(engineApiKeyFromYaml('version: 1\nrecords:\n  example:\n    DEEPSEEK_API_KEY: obsolete'), isNull);
      expect(engineApiKeyFromYaml('version: 2\nrefs:\n  DEEPSEEK_API_KEY: unsupported'), isNull);
      expect(engineApiKeyFromYaml('version: 1\nextra:\n  DEEPSEEK_API_KEY: old\nrefs: {DEEPSEEK_API_KEY: new}'), 'new');
    });

    test('only plain or quoted string scalars are usable', () {
      for (final value in ['null', 'false', '123', '"  "', '>-\n    text']) {
        expect(engineApiKeyFromYaml('version: 1\nrefs:\n  DEEPSEEK_API_KEY: $value'), isNull);
      }
      expect(engineApiKeyFromYaml("version: 1\nrefs:\n  DEEPSEEK_API_KEY: 'one''two'"), "one'two");
    });
  });
}

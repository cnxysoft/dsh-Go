import 'dart:io';

import 'package:yaml/yaml.dart';

import '../share_code/guest_fs.dart';

/// The official DeepSeek API key the local engine saved, or null.
///
/// `credentials/set` keeps the key in `$DSH_HOME/.credentials.yaml`: plaintext
/// YAML with a `refs:` block under a `version: 1` header (pre-release builds
/// kept the same key at the top level). The engine has no RPC that reads a value
/// back, so this file is the only way home once the keystore has lost the
/// phone's copy.
Future<String?> readEngineApiKey() async {
  final fs = await GuestFs.local();
  if (fs == null) return null;
  final file = fs.file('${GuestFs.dshHome}/.credentials.yaml');
  if (!file.existsSync()) return null;
  try {
    return engineApiKeyFromYaml(await file.readAsString());
  } on FileSystemException {
    return null;
  }
}

/// Reads `refs.DEEPSEEK_API_KEY` out of [yaml]; null when absent or unreadable.
///
/// A versioned document can contain unrelated sections and ignored top-level
/// keys. Only a legacy flat document resolves the reference at the root.
String? engineApiKeyFromYaml(String yaml) {
  try {
    final document = loadYamlNode(yaml);
    if (document is! YamlMap) return null;
    if (document.containsKey('version') && document['version'] != 1) return null;
    final refs = document.containsKey('version') || document.containsKey('refs') ? document['refs'] : document;
    if (refs is! YamlMap) return null;
    final entry = refs.nodes['DEEPSEEK_API_KEY'];
    if (entry is! YamlScalar || !(entry.style.isQuoted || entry.style == ScalarStyle.PLAIN)) return null;
    final value = entry.value;
    return value is String && value.trim().isNotEmpty ? value.trim() : null;
  } on YamlException {
    return null;
  }
}

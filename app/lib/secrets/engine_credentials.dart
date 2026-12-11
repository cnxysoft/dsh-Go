import 'dart:io';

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
/// Deliberately narrow: the file also holds credential records, and a real YAML
/// parser would be a new dependency for one scalar the engine writes itself.
String? engineApiKeyFromYaml(String yaml) {
  for (final line in yaml.split('\n')) {
    final match = RegExp(r'^\s*DEEPSEEK_API_KEY\s*:\s*(.*)$').firstMatch(line);
    if (match == null) continue;
    final value = _scalar(match.group(1)!);
    if (value != null) return value;
  }
  return null;
}

String? _scalar(String raw) {
  var value = raw.trim();
  if (value.isEmpty) return null;
  if (value.startsWith('"') || value.startsWith("'")) {
    final end = value.indexOf(value[0], 1);
    if (end < 1) return null;
    value = value.substring(1, end);
    return value.isEmpty ? null : value;
  }
  final comment = value.indexOf(' #');
  if (comment >= 0) value = value.substring(0, comment).trimRight();
  // A container or block scalar is not a key; the engine never writes one.
  if (value.startsWith('{') || value.startsWith('[') || const {'|', '>', '|-', '|+'}.contains(value)) return null;
  return value.isEmpty ? null : value;
}

/// Puts the engine's copy of the official key back into app settings once the
/// phone's saved copy is gone. [read] and [save] are seams for tests.
///
/// Never throws: the keystore that lost the key may still refuse the write, and
/// a connection must not fail over a recovery attempt.
Future<bool> recoverLostApiKey({
  required bool lost,
  required Future<String?> Function() read,
  required Future<void> Function(String key) save,
}) async {
  if (!lost) return false;
  try {
    final key = await read();
    if (key == null) return false;
    await save(key);
    return true;
  } catch (_) {
    return false;
  }
}

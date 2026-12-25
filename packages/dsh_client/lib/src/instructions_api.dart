import 'dart:io' show InternetAddress;

import 'carrier.dart';
import 'errors.dart';
import 'json.dart';
import 'session_api.dart';

/// A missing file is distinct from an empty file: only the former can be
/// created without an existing version.
class InstructionFile {
  const InstructionFile({required this.text, required this.version});

  final String text;
  final String? version;

  factory InstructionFile._decode(JsonMap data) {
    if (data case {'text': final String text, 'version': final String? version}) {
      return InstructionFile(text: text, version: version);
    }
    throw const DshProtocolException('Invalid workspace instruction file');
  }
}

class InstructionPreview {
  const InstructionPreview({required this.text, required this.sources, required this.omitted, required this.truncated});

  final String text;
  final List<String> sources;
  final List<String> omitted;
  final List<String> truncated;
}

/// This route uses the local engine's guest paths, never a remote workspace
/// or an arbitrary client-supplied filename. Drafts can include personal data.
extension InstructionsApi on DshClient {
  Future<InstructionFile> readWorkspaceInstructions(String workspaceId) async =>
      InstructionFile._decode(await _instructions('read', {'workspaceId': workspaceId}));

  /// Null means create only. A failed write is not retried: refresh before
  /// deciding whether another edit is needed.
  Future<InstructionFile> writeWorkspaceInstructions(
    String workspaceId, {
    required String text,
    required String? version,
  }) async => InstructionFile._decode(
    await _instructions('write', {'workspaceId': workspaceId, 'text': text, 'version': version}),
  );

  /// Absent drafts use disk contents. A blank global draft models removing
  /// personal preferences; a blank workspace draft models an empty file.
  Future<InstructionPreview> previewInstructions({
    String? workspaceId,
    String? globalDraft,
    String? workspaceDraft,
  }) async {
    final data = await _instructions('preview', {
      'workspaceId': ?workspaceId,
      'globalDraft': ?globalDraft,
      'workspaceDraft': ?workspaceDraft,
    });
    const malformed = DshProtocolException('Invalid instruction preview');
    List<String> paths(String field) {
      final entries = asList(data[field]);
      if (entries == null || entries.any((entry) => entry is! String)) throw malformed;
      return entries.cast<String>();
    }

    return InstructionPreview(
      text: asString(data['text']) ?? (throw malformed),
      sources: paths('sources'),
      omitted: paths('omitted'),
      truncated: paths('truncated'),
    );
  }

  Future<JsonMap> _instructions(String action, JsonMap body) async {
    const unsupported = DshRemoteException('instructions/unsupported', 'Local instructions unavailable');
    final transport = carrier;
    if (transport is! DshHttpCarrier) throw unsupported;
    final connection = transport.connection;
    final host = connection.baseUri.host;
    if (host != 'localhost' && InternetAddress.tryParse(host)?.isLoopback != true) throw unsupported;
    final response = await connection.postJson(
      '/dsh-go/v1/instructions/$action',
      body,
      timeout: const Duration(seconds: 15),
    );
    final data = asMap(tryDecodeJson(response.text));
    if (response.statusCode != 200) {
      final code = asString(asMap(data?['error'])?['code']);
      if (code != null && code.startsWith('instructions/')) {
        throw DshRemoteException(code, 'Local instruction operation refused');
      }
      if (response.statusCode == 404) throw unsupported;
      if (response.statusCode == 413) {
        throw const DshRemoteException('instructions/too-large', 'Instruction file too large');
      }
      throw const DshRemoteException('instructions/unavailable', 'Local instruction operation failed');
    }
    return data ?? (throw const DshProtocolException('Invalid instruction response'));
  }
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_app/state/artifact_files.dart';
import 'package:dsh_app/state/artifacts.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _filesChannel = MethodChannel('dsh/files');

class _LocalFallbackCarrier extends DshCarrier {
  _LocalFallbackCarrier({this.content, this.error});

  final Uint8List? content;
  final Object? error;
  final calls = <String>[];

  @override
  String get kind => 'memory';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async {
    calls.add(endpoint);
    final err = error;
    if (err is DshRemoteException) return RpcError(err);
    if (err != null) throw err;
    final bytes = content!;
    final stat = {'absolutePath': args['path'], 'version': 'v1', 'bytes': bytes.length};
    return switch (endpoint) {
      'workspaceFiles/stat' => RpcOk(stat),
      'workspaceFiles/readBytes' => RpcOk({...stat, 'offset': 0, 'data': base64Encode(bytes), 'eof': true}),
      _ => const RpcError(DshRemoteException('gateway/not-found', 'missing')),
    };
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) => throw UnsupportedError('no streams');

  @override
  Future<void> close() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('local Android artifact falls back to local engine client when resolveGuest returns null (chroot root:root)', () async {
    final cache = Directory.systemTemp.createTempSync('artifact-local-fallback-');
    addTearDown(() => cache.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _filesChannel,
      (call) async => call.method == 'resolveGuest' ? null : null,
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        _filesChannel,
        null,
      ),
    );

    final payload = Uint8List.fromList(utf8.encode('# 验收报告\nOK\n'));
    final carrier = _LocalFallbackCarrier(content: payload);
    final conn = HostConnection(client: DshClient.withCarrier(carrier), label: '本机', isLocal: true);
    final files = ArtifactFiles(
      connection: conn,
      channel: const FilesChannel(),
      cacheRoot: () async => cache,
      operatingSystem: 'android',
      chrootEngineActive: true,
    );
    const artifact = Artifact(
      path: '/root/.dsh/workspaces/incoming/wk/report.md',
      origin: ArtifactOrigin.written,
      turn: 1,
    );

    final materialized = await files.materialize('s1', artifact);
    expect(materialized.path, startsWith('${cache.path}/artifacts/'));
    expect(materialized.readAsBytesSync(), payload);
    expect(carrier.calls, contains('workspaceFiles/readBytes'));
  });

  test('local Android artifact does not fall back to engine client when chroot is inactive', () async {
    final cache = Directory.systemTemp.createTempSync('artifact-local-no-chroot-');
    addTearDown(() => cache.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _filesChannel,
      (call) async => null,
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        _filesChannel,
        null,
      ),
    );

    final carrier = _LocalFallbackCarrier(content: Uint8List.fromList(utf8.encode('secret')));
    final conn = HostConnection(client: DshClient.withCarrier(carrier), label: '本机', isLocal: true);
    final files = ArtifactFiles(
      connection: conn,
      channel: const FilesChannel(),
      cacheRoot: () async => cache,
      operatingSystem: 'android',
      chrootEngineActive: false,
    );
    const artifact = Artifact(path: '/root/workspace/report.md', origin: ArtifactOrigin.written, turn: 1);

    await expectLater(
      files.materialize('s1', artifact),
      throwsA(isA<ArtifactError>().having((e) => e.code, 'code', 'missing')),
    );
    expect(carrier.calls, isEmpty);
  });

  test('local Android artifact still reports missing when fallback engine also cannot find the file', () async {
    final cache = Directory.systemTemp.createTempSync('artifact-local-missing-');
    addTearDown(() => cache.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _filesChannel,
      (call) async => null,
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        _filesChannel,
        null,
      ),
    );

    final carrier = _LocalFallbackCarrier(
      error: const DshRemoteException('workspace-file/not-found', 'not found'),
    );
    final conn = HostConnection(client: DshClient.withCarrier(carrier), label: '本机', isLocal: true);
    final files = ArtifactFiles(
      connection: conn,
      channel: const FilesChannel(),
      cacheRoot: () async => cache,
      operatingSystem: 'android',
      chrootEngineActive: true,
    );
    const artifact = Artifact(path: '/root/workspace/gone.md', origin: ArtifactOrigin.written, turn: 1);

    await expectLater(
      files.materialize('s1', artifact),
      throwsA(isA<ArtifactError>().having((e) => e.code, 'code', 'missing')),
    );
  });

  test('local chroot fallback preserves non-missing errors instead of masking them as missing', () async {
    final cache = Directory.systemTemp.createTempSync('artifact-local-errors-');
    addTearDown(() => cache.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      _filesChannel,
      (call) async => null,
    );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        _filesChannel,
        null,
      ),
    );

    for (final err in <Object>[
      const DshRemoteException('workspace-file/not-allowed', 'denied'),
      const DshTransportException('offline'),
    ]) {
      final carrier = _LocalFallbackCarrier(error: err);
      final conn = HostConnection(client: DshClient.withCarrier(carrier), label: '本机', isLocal: true);
      final files = ArtifactFiles(
        connection: conn,
        channel: const FilesChannel(),
        cacheRoot: () async => cache,
        operatingSystem: 'android',
        chrootEngineActive: true,
      );
      const artifact = Artifact(path: '/root/workspace/report.md', origin: ArtifactOrigin.written, turn: 1);

      await expectLater(files.materialize('s1', artifact), throwsA(same(err)));
    }
  });
}

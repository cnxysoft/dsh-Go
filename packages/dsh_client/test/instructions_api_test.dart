import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late DshClient client;
  final requests = <(String, Object?)>[];
  var status = 200;
  Object? reply;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    client = DshClient(DshConnection(Uri.parse('http://127.0.0.1:${server.port}')));
    requests.clear();
    status = 200;
    server.listen((request) async {
      expect(request.method, 'POST');
      requests.add((request.uri.toString(), jsonDecode(await utf8.decodeStream(request))));
      request.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(reply));
      await request.response.close();
    });
  });

  tearDown(() async {
    await client.close();
    await server.close(force: true);
  });

  Matcher refusal(String code) => throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', code));

  test('explicit create precondition; a stale edit cannot turn into an overwrite', () async {
    reply = {'text': '', 'version': null};
    final absent = await client.readWorkspaceInstructions('work');
    expect(absent.version, isNull);
    expect(requests.single.$1, '/dsh-go/v1/instructions/read');
    expect(requests.single.$2, {'workspaceId': 'work'});
    reply = {'text': '文档', 'version': 'rev1'};
    final saved = await client.writeWorkspaceInstructions('work', text: '文档', version: absent.version);
    expect(saved.text, '文档');
    expect(requests.last.$1, '/dsh-go/v1/instructions/write');
    expect(requests.last.$2, {'workspaceId': 'work', 'text': '文档', 'version': null});
    status = 409;
    reply = {
      'error': {'code': 'instructions/conflict'},
    };
    await expectLater(
      client.writeWorkspaceInstructions('work', text: 'updated', version: saved.version),
      refusal('instructions/conflict'),
    );
    expect(requests.last.$2, {'workspaceId': 'work', 'text': 'updated', 'version': 'rev1'});
    expect(requests, hasLength(3));
  });

  test('preview distinguishes an absent global draft from clearing preferences', () async {
    reply = {
      'text': '合并',
      'sources': ['global', 'project'],
      'omitted': ['global'],
      'truncated': ['project'],
    };
    await client.previewInstructions();
    expect(requests.single.$1, '/dsh-go/v1/instructions/preview');
    expect(requests.single.$2, isEmpty);
    final result = await client.previewInstructions(workspaceId: 'w', globalDraft: '', workspaceDraft: '编辑');
    expect(requests.last.$2, {'workspaceId': 'w', 'globalDraft': '', 'workspaceDraft': '编辑'});
    expect(result.text, '合并');
    expect(result.sources, ['global', 'project']);
    expect(result.omitted, ['global']);
    expect(result.truncated, ['project']);
  });

  test('missing version is not permission to create; malformed preview is not empty', () async {
    reply = {'text': ''};
    await expectLater(client.readWorkspaceInstructions('w'), throwsA(isA<DshProtocolException>()));
    await expectLater(client.previewInstructions(), throwsA(isA<DshProtocolException>()));
  });

  test('old bridges do not silently fall back to a different file', () async {
    status = 404;
    reply = 'not found';
    await expectLater(client.previewInstructions(), refusal('instructions/unsupported'));
    reply = {
      'error': {'code': 'instructions/workspace-not-found'},
    };
    await expectLater(client.readWorkspaceInstructions('w'), refusal('instructions/workspace-not-found'));
  });

  test('a nonlocal HTTP host never receives the draft', () async {
    final remote = DshClient(DshConnection(Uri.parse('https://test.invalid')));
    addTearDown(remote.close);
    await expectLater(remote.previewInstructions(globalDraft: 'private'), refusal('instructions/unsupported'));
  });
}

// Граница ACP удалённой папки, add-client-remote-workspace D3.
// Один и тот же путь и id сессии намеренно встречаются у обоих агентов.
import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

const _session = SessionId('s1');
const _file = {'sessionId': 's1', 'path': '/work/main.dart'};
const _terminal = {'sessionId': 's1', 'terminalId': 't1'};

void main() {
  late _Files files;
  late FakeTerminalProcessRunner runner;
  late AcpClientApplication client;
  late FakeAcpTransport remote;

  setUp(() {
    files = _Files();
    runner = FakeTerminalProcessRunner();
    remote = FakeAcpTransport();
    client = AcpClientApplication(
      transport: FakeAcpTransport(),
      textFileReader: files,
      textFileWriter: files,
      terminalProcessRunner: runner,
      showBackgroundOutput: true,
    );
    addTearDown(client.dispose);
  });

  test('смена цели очищает сессии до открытия следующего транспорта', () async {
    final first = FakeAcpTransport();
    await client.connect(first);
    await _create(client, first);
    final generation = client.generation;
    expect(client.sessionById(_session), isNotNull);

    await client.disconnectWorkspace();
    expect(client.generation, greaterThan(generation));
    expect(client.connectionState, isA<ClientConnectionDisconnected>());
    expect(client.sessionById(_session), isNull);

    await client.connect(remote, remoteWorkspace: true);
    expect(client.sessionById(_session), isNull);
    await _create(client, remote);
    expect(client.sessionById(_session)!.status, SessionLifecycleStatus.active);
  });

  test('до завершения initialize уже отключены локальные операции', () async {
    remote.autoRespondToInitialize = false;
    final sent = remote.sent.first;
    final connecting = client.connect(remote, remoteWorkspace: true);
    final init = await sent as JsonRpcRequest;
    // sent синхронный. Нельзя отправлять второй кадр во время рассылки
    // initialize, но ответ на initialize намеренно ещё не отдаём.
    await Future<void>.delayed(Duration.zero);
    _expectCapabilities(remote, local: false);
    final response = await _ask(remote, fsReadTextFileMethod, _file);
    expect(response.error?.code, jsonRpcInternalErrorCode);
    expect(files.reads, 0);
    remote.emitInbound(
      JsonRpcMessage.response(
        id: init.id,
        result: InitializeResponse(
          protocolVersion: remote.initializeProtocolVersion,
          agentCapabilities: const AgentCapabilities(),
        ).toJson(),
      ),
    );
    await connecting;
  });

  test('все семь запросов отклоняются даже с явно заданным раннером', () async {
    final override = FakeTerminalProcessRunner();
    await client.connect(
      remote,
      remoteWorkspace: true,
      terminal: ConnectionTerminalRunner(override),
    );
    await _create(client, remote);
    const requests = {
      fsReadTextFileMethod: _file,
      fsWriteTextFileMethod: {..._file, 'content': 'new'},
      terminalCreateMethod: {'sessionId': 's1', 'command': 'dart'},
      terminalOutputMethod: _terminal,
      terminalWaitForExitMethod: _terminal,
      terminalKillMethod: _terminal,
      terminalReleaseMethod: _terminal,
    };
    for (final entry in requests.entries) {
      final response = await _ask(remote, entry.key, entry.value);
      expect(response.error?.code, jsonRpcInternalErrorCode, reason: entry.key);
    }
    expect((files.reads, files.writes), (0, 0));
    expect(runner.started, isEmpty);
    expect(override.started, isEmpty);
    expect(client.sessionById(_session)!.status, SessionLifecycleStatus.active);
  });

  test(
    'reconnect отбрасывает старые ответы и восстанавливает адаптеры',
    () async {
      final first = FakeAcpTransport();
      await client.connect(first);
      await _create(client, first);
      files.pending = Completer<String>();
      first.emitInbound(
        JsonRpcMessage.request(
          id: const JsonRpcId.integer(1),
          method: fsReadTextFileMethod,
          params: _file,
        ),
      );
      await files.started.future;
      await client.reconnect(
        ReconnectCommand(
          transportFactory: () async => remote,
          remoteWorkspace: true,
        ),
      );
      _expectCapabilities(remote, local: false);
      files.pending!.complete('private');
      await _create(client, remote);
      expect(remote.sentMessages.whereType<JsonRpcResponse>(), isEmpty);
      expect(
        (await _ask(remote, fsReadTextFileMethod, _file)).error,
        isNotNull,
      );
      expect(files.reads, 1);

      final last = FakeAcpTransport();
      await client.reconnect(
        ReconnectCommand(transportFactory: () async => last),
      );
      _expectCapabilities(last, local: true);
      await _create(client, last);
      expect((await _ask(last, fsReadTextFileMethod, _file)).error, isNull);
      expect(files.reads, 2);
    },
  );

  test(
    'удалённый агент получает решение, клиент получает вывод задачи',
    () async {
      remote.initializeAgentCapabilities = const AgentCapabilities(
        meta: {
          'codelab': {
            'background': {'version': 1},
          },
        },
      );
      await client.connect(remote, remoteWorkspace: true);
      await _create(client, remote);
      final request = remote.sent.first;
      final turn = client.sendPrompt(
        const SendPromptCommand(
          sessionId: _session,
          prompt: [ContentBlock.text(text: 'go')],
        ),
      );
      final prompt = await request as JsonRpcRequest;
      final pending = client.sessionChanges.firstWhere(
        (s) => s.activeTurn?.approvals.isNotEmpty ?? false,
      );
      remote.emitInbound(
        JsonRpcMessage.request(
          id: const JsonRpcId.integer(42),
          method: sessionRequestPermissionMethod,
          params: const RequestPermissionRequest(
            sessionId: _session,
            toolCall: ToolCallUpdate(
              toolCallId: ToolCallId('call'),
              title: 'Run',
            ),
            options: [
              PermissionOption(
                optionId: PermissionOptionId('once'),
                name: 'Allow once',
                kind: PermissionOptionKind.allowOnce,
              ),
            ],
          ).toJson(),
        ),
      );
      await pending;
      await client.respondToPermission(
        const RespondToPermissionCommand.selected(
          sessionId: _session,
          approvalId: ApprovalRequestId('permission-1-n-42'),
          optionId: PermissionOptionId('once'),
        ),
      );
      final reply = remote.sentMessages.whereType<JsonRpcResponse>().single;
      expect(reply.id, const JsonRpcId.integer(42));
      expect(
        RequestPermissionResponse.fromJson(reply.result).outcome,
        const RequestPermissionOutcome.selected(
          optionId: PermissionOptionId('once'),
        ),
      );
      final output = client.backgroundNotifications.first;
      remote.emitInbound(
        JsonRpcMessage.notification(
          method: '_codelab/background/output',
          params: const {
            'sessionId': 's1',
            'toolCallId': 'call',
            'jobId': 'j1',
            'offset': 0,
            'text': 'hello',
          },
        ),
      );
      expect((await output).params, containsPair('text', 'hello'));
      remote.emitInbound(
        JsonRpcMessage.response(
          id: prompt.id,
          result: const PromptResponse(stopReason: StopReason.endTurn).toJson(),
        ),
      );
      await turn;
      expect(runner.started, isEmpty);
    },
  );
}

void _expectCapabilities(FakeAcpTransport transport, {required bool local}) {
  final init = transport.sentMessages.first as JsonRpcRequest;
  final caps = (init.params! as Map)['clientCapabilities'] as Map;
  expect(caps['fs'], {'readTextFile': local, 'writeTextFile': local});
  expect(caps['terminal'], local);
  final extensions = (caps['_meta'] as Map)['codelab'] as Map;
  expect(extensions.containsKey('terminalEvents'), local);
  expect(extensions['background'], {'version': 1});
}

Future<void> _create(
  AcpClientApplication client,
  FakeAcpTransport transport,
) async {
  final sent = transport.sent.first;
  final creating = client.createSession(
    const CreateSessionCommand(cwd: '/work'),
  );
  final request = await sent as JsonRpcRequest;
  transport.emitInbound(
    JsonRpcMessage.response(
      id: request.id,
      result: const NewSessionResponse(sessionId: _session).toJson(),
    ),
  );
  await creating;
}

Future<JsonRpcResponse> _ask(
  FakeAcpTransport transport,
  String method,
  Map<String, Object?> params,
) async {
  final sent = transport.sent.first;
  final id = JsonRpcId.integer(transport.sentMessages.length + 100);
  transport.emitInbound(
    JsonRpcMessage.request(id: id, method: method, params: params),
  );
  final response = await sent as JsonRpcResponse;
  expect(response.id, id);
  return response;
}

final class _Files implements TextFileReader, TextFileWriter {
  int reads = 0;
  int writes = 0;
  final started = Completer<void>();
  Completer<String>? pending;

  @override
  Future<String> readText({required String path, int? line, int? limit}) {
    reads++;
    if (!started.isCompleted) started.complete();
    return pending?.future ?? Future.value('local');
  }

  @override
  Future<void> writeText({
    required String path,
    required String content,
  }) async {
    writes++;
  }
}

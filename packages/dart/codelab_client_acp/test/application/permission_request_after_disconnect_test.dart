// Запрос `session/request_permission`, дошедший до обработчика после обрыва
// соединения без переподключения (§9, §10 AGENTS.md; approval-safety «Запрос
// разрешения после обрыва соединения»). Обрыв сразу снимает ждущие одобрения,
// а ход закрывает позже: запрос в этом промежутке оставлял одобрение, на
// которое нельзя ответить.

import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

import 'terminal_output_harness.dart';

void main() {
  const firstId = ApprovalRequestId('permission-1-n-7');
  const nextId = ApprovalRequestId('permission-2-n-7');
  late RecordingLogger log;
  late FakeAcpTransport transport;
  late AcpClientApplication client;

  setUp(() {
    log = RecordingLogger();
    transport = FakeAcpTransport();
    // Заглушка: `connect` на уже привязанном транспорте закрыл бы его.
    client = AcpClientApplication(transport: FakeAcpTransport(), logger: log);
  });

  tearDown(() async {
    await client.dispose();
    await transport.close();
  });

  /// Подключает [via], создаёт сессию и начинает ход.
  Future<void> startTurn(FakeAcpTransport via) async {
    via.drainSentMessages();
    final created = client.createSession(
      const CreateSessionCommand(cwd: '/workspace'),
    );
    await pumpEventQueue();
    via.emitInbound(
      JsonRpcMessage.response(
        id: (via.drainSentMessages().single as JsonRpcRequest).id,
        result: const NewSessionResponse(sessionId: harnessSession).toJson(),
      ),
    );
    await created;
    // Ответа на `session/prompt` не будет: обрыв проваливает запрос.
    unawaited(
      client
          .sendPrompt(
            const SendPromptCommand(
              sessionId: harnessSession,
              prompt: [ContentBlock.text(text: 'go')],
            ),
          )
          .then<void>((_) {}, onError: (Object _) {}),
    );
    await pumpEventQueue();
    via.drainSentMessages();
  }

  // `emitEvent`, а не `fail`: после `fail` фейк не принимает входящие кадры,
  // а настоящие транспорты после `protocolViolation` продолжают их доставлять.
  void loseConnection() => transport.emitEvent(
    const AcpTransportEvent.failure(
      AcpTransportException(
        code: AcpTransportErrorCode.protocolViolation,
        message: 'нарушение',
      ),
    ),
  );

  PromptTurn turn() => client.sessionById(harnessSession)!.turns.last;

  Iterable<LogRecord> ignored() =>
      log.records.where((r) => r.event == 'event_ignored');

  void expectRequestIgnored() {
    expect(client.connectionState, isA<ClientConnectionFailed>());
    expect(transport.sentMessages, isEmpty, reason: 'ответа нет');
    expect(
      client.diagnostics.where((d) => d.source == 'application.permission'),
      isEmpty,
    );
    final context = ignored().single.context;
    expect(context['kind'], 'permission_request');
    expect(context['reason'], 'connection_lost');
    expect(context['method'], sessionRequestPermissionMethod);
    expect(context['request_id'], '7');
    expect(context['connection_generation'], 1);
    expect('$context', isNot(contains('secret')));
  }

  test(
    'запрос сразу после обрыва, пока ход ещё не закрыт, отбрасывается',
    () async {
      await client.connect(transport);
      await startTurn(transport);
      // Подряд, без ожидания: так stdio выдаёт две строки одного куска.
      loseConnection();
      expect(turn().status, PromptTurnStatus.running, reason: 'ход ещё открыт');
      transport.emitInbound(_permissionRequest());
      await pumpEventQueue();

      expect(turn().status, PromptTurnStatus.failed);
      expect(turn().approvals, isEmpty);
      expectRequestIgnored();
    },
  );

  test('запрос после закрытия хода отбрасывается без ответа', () async {
    await client.connect(transport);
    await startTurn(transport);
    loseConnection();
    await pumpEventQueue();
    expect(turn().status, PromptTurnStatus.failed);
    transport.emitInbound(_permissionRequest());
    await pumpEventQueue();

    expect(turn().approvals, isEmpty);
    expectRequestIgnored();
  });

  test('неверные параметры после обрыва не разбираются', () async {
    await client.connect(transport);
    await startTurn(transport);
    loseConnection();
    transport.emitInbound(_permissionRequest(params: const {'sessionId': 1}));
    await pumpEventQueue();

    expectRequestIgnored();
  });

  test('запрос после ошибки initialize отбрасывается', () async {
    transport.autoRespondToInitialize = false;
    final connected = expectLater(client.connect(transport), throwsA(anything));
    await pumpEventQueue();
    transport.emitInbound(
      JsonRpcMessage.response(
        id: (transport.drainSentMessages().single as JsonRpcRequest).id,
        error: const JsonRpcError(code: -32603, message: 'Internal error'),
      ),
    );
    await connected;
    transport.emitInbound(_permissionRequest());
    await pumpEventQueue();

    expectRequestIgnored();
  });

  test('контроль: без обрыва запрос создаёт одобрение', () async {
    await client.connect(transport);
    await startTurn(transport);
    transport.emitInbound(_permissionRequest());
    await pumpEventQueue();

    expect(turn().approvals[firstId]!.status, ApprovalStatus.pending);
    expect(ignored(), isEmpty);
  });

  test(
    'запрос нового соединения с id отброшенного обрабатывается как новый',
    () async {
      await client.connect(transport);
      await startTurn(transport);
      loseConnection();
      transport.emitInbound(_permissionRequest());
      await pumpEventQueue();
      log.records.clear();

      final next = FakeAcpTransport();
      addTearDown(next.close);
      await client.reconnect(ReconnectCommand(transportFactory: () => next));
      await startTurn(next);
      next.emitInbound(_permissionRequest());
      await pumpEventQueue();
      expect(turn().approvals.keys, [nextId]);
      await client.respondToPermission(
        const RespondToPermissionCommand.selected(
          sessionId: harnessSession,
          approvalId: nextId,
          optionId: PermissionOptionId('allow-once'),
        ),
      );

      final answer = next.sentMessages.single as JsonRpcResponse;
      expect(answer.id, const JsonRpcId.integer(7));
      expect(ignored(), isEmpty);
    },
  );
}

JsonRpcMessage _permissionRequest({Map<String, Object?>? params}) =>
    JsonRpcMessage.request(
      id: const JsonRpcId.integer(7),
      method: sessionRequestPermissionMethod,
      params:
          params ??
          const RequestPermissionRequest(
            sessionId: harnessSession,
            toolCall: ToolCallUpdate(
              toolCallId: ToolCallId('call_1'),
              title: 'secret-title',
              kind: ToolKind.execute,
              rawInput: {'command': 'secret-command'},
            ),
            options: [
              PermissionOption(
                optionId: PermissionOptionId('allow-once'),
                name: 'secret-option',
                kind: PermissionOptionKind.allowOnce,
              ),
            ],
          ).toJson(),
    );

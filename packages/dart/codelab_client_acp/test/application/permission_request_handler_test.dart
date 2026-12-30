// Связи запроса разрешения с ходом, отключением и сменой соединения, которые
// не держат остальные тесты разрешений: ровно один ответ на запрос, решение
// только в своё соединение и корреляция записей (§10, §16 AGENTS.md).

import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

import 'terminal_output_harness.dart';

const _approvalId = ApprovalRequestId('permission-7');
const _allow = RespondToPermissionCommand.selected(
  sessionId: harnessSession,
  approvalId: _approvalId,
  optionId: PermissionOptionId('allow-once'),
);

void main() {
  late RecordingLogger log;
  late FakeAcpTransport transport;
  late _GatedTransport gated;
  late AcpClientApplication client;

  setUp(() async {
    log = RecordingLogger();
    transport = FakeAcpTransport();
    gated = _GatedTransport(transport);
    await transport.start();
    client = AcpClientApplication(transport: gated, logger: log);
    final created = client.createSession(
      const CreateSessionCommand(cwd: '/workspace'),
    );
    await pumpEventQueue();
    transport.emitInbound(
      JsonRpcMessage.response(
        id: (transport.drainSentMessages().single as JsonRpcRequest).id,
        result: const NewSessionResponse(sessionId: harnessSession).toJson(),
      ),
    );
    await created;
  });

  tearDown(() async {
    await client.dispose();
    await transport.close();
  });

  Future<void> startTurn() async {
    // Ответа на `session/prompt` не будет: ход закрывает сам тест.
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
    transport.drainSentMessages();
  }

  ApprovalRequest approval() =>
      client.sessionById(harnessSession)!.turns.last.approvals[_approvalId]!;

  Iterable<DiagnosticEntry> diagnostics() =>
      client.diagnostics.where((d) => d.source == 'application.permission');

  test(
    'запрос без хода получает один cancelled, повтор id — ни одного',
    () async {
      transport.emitInbound(_permissionRequest());
      transport.emitInbound(_permissionRequest());
      await pumpEventQueue();

      final response = transport.sentMessages.single as JsonRpcResponse;
      expect(response.id, const JsonRpcId.integer(7));
      expect(
        response.result,
        const RequestPermissionResponse(
          outcome: RequestPermissionOutcome.cancelled(),
        ).toJson(),
      );
      expect(client.sessionById(harnessSession)!.turns, isEmpty);
    },
  );

  test('сбой отправки cancelled попадает в диагностику', () async {
    transport.failNextSend(_sendFailure);
    transport.emitInbound(_permissionRequest());
    await pumpEventQueue();

    final entry = diagnostics().single;
    expect(
      entry.message,
      'Failed to send cancelled ACP response session/request_permission.',
    );
    expect(entry.severity, DiagnosticSeverity.error);
    expect(entry.context['requestId'], 7);
    final record = log.records.singleWhere((r) => r.event == entry.message);
    expect(record.context['request_id'], '7');
  });

  test('после сбоя отправки решение можно повторить', () async {
    await startTurn();
    transport.emitInbound(_permissionRequest());
    transport.failNextSend(_sendFailure);

    await expectLater(
      client.respondToPermission(_allow),
      throwsA(isA<AcpClientApplicationException>()),
    );
    expect(approval().status, ApprovalStatus.pending);
    final entry = diagnostics().single;
    expect(entry.context['approvalId'], _approvalId.value);
    final record = log.records.singleWhere((r) => r.event == entry.message);
    expect(record.context['request_id'], '7');

    final resolved = await client.respondToPermission(_allow);
    expect(resolved.status, ApprovalStatus.selected);
    expect(transport.sentMessages.whereType<JsonRpcResponse>(), hasLength(1));
  });

  test('решённый запрос не отвечается второй раз', () async {
    await startTurn();
    transport.emitInbound(_permissionRequest());
    await client.respondToPermission(_allow);

    await expectLater(
      client.respondToPermission(_allow),
      throwsA(isA<StateTransitionException>()),
    );
    transport.emitInbound(_permissionRequest());
    await pumpEventQueue();
    expect(transport.sentMessages.whereType<JsonRpcResponse>(), hasLength(1));
    expect(approval().status, ApprovalStatus.selected);
  });

  test('отключение снимает одобрение, решение никуда не уходит', () async {
    await startTurn();
    transport.emitInbound(_permissionRequest());
    // Сессии при отключении удаляются: снятие видят подписчики.
    final published = <AcpSession>[];
    final subscription = client.sessionChanges.listen(published.add);
    addTearDown(subscription.cancel);
    final disconnected = client.disconnectWorkspace();

    // В том же такте, до первого `await` отключения.
    await expectLater(
      client.respondToPermission(_allow),
      throwsA(isA<MissingAcpSessionException>()),
    );
    await disconnected;
    await pumpEventQueue();
    expect(
      published.first.turns.last.approvals[_approvalId]!.status,
      ApprovalStatus.cancelled,
    );
    expect(transport.sentMessages.whereType<JsonRpcResponse>(), isEmpty);

    final entry = diagnostics().single;
    expect(
      entry.message,
      'Pending permission request dropped: ACP workspace was disconnected.',
    );
    expect(entry.context, {
      'sessionId': harnessSession.value,
      'approvalId': _approvalId.value,
      'toolCallId': 'call_1',
    });
    final record = log.records.singleWhere((r) => r.event == entry.message);
    expect(record.context['session_id'], harnessSession.value);
    expect(record.context['tool_call_id'], 'call_1');
  });

  test('решение, не успевшее уйти до смены соединения, устаревает', () async {
    await startTurn();
    transport.emitInbound(_permissionRequest());
    final gate = gated.gate = Completer<void>();
    final decision = expectLater(
      client.respondToPermission(_allow),
      throwsA(
        isA<StateTransitionException>().having(
          (error) => error.message,
          'message',
          contains('operation is stale'),
        ),
      ),
    );

    final next = FakeAcpTransport();
    addTearDown(next.close);
    final connected = client.connect(next);
    gate.complete();
    await decision;
    await connected;

    expect(approval().status, ApprovalStatus.cancelled);
    expect(next.sentMessages.whereType<JsonRpcResponse>(), isEmpty);
  });
}

const _sendFailure = AcpTransportException(
  code: AcpTransportErrorCode.sendFailed,
  message: 'send failed',
);

JsonRpcMessage _permissionRequest() => JsonRpcMessage.request(
  id: const JsonRpcId.integer(7),
  method: sessionRequestPermissionMethod,
  params: const RequestPermissionRequest(
    sessionId: harnessSession,
    toolCall: ToolCallUpdate(
      toolCallId: ToolCallId('call_1'),
      title: 'Run call_1',
      kind: ToolKind.execute,
    ),
    options: [
      PermissionOption(
        optionId: PermissionOptionId('allow-once'),
        name: 'Allow once',
        kind: PermissionOptionKind.allowOnce,
      ),
    ],
  ).toJson(),
);

/// Задерживает завершение `send`, пока не открыт [gate].
///
/// Почему: у `FakeAcpTransport` отправка завершается сразу, а проверить нужно
/// смену соединения, пока ответ ещё уходит.
final class _GatedTransport implements AcpTransport {
  _GatedTransport(this._inner);

  final FakeAcpTransport _inner;
  Completer<void>? gate;

  @override
  Stream<JsonRpcMessage> get inbound => _inner.inbound;

  @override
  Stream<AcpTransportEvent> get events => _inner.events;

  @override
  AcpTransportState get state => _inner.state;

  @override
  Future<void> start() => _inner.start();

  @override
  Future<void> send(JsonRpcMessage message) async {
    await _inner.send(message);
    await gate?.future;
  }

  @override
  Future<void> close({Duration? timeout}) => _inner.close();
}

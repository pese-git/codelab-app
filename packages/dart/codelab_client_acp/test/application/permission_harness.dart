import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

import 'gated_transport.dart';
import 'terminal_output_harness.dart';

/// Клиент с одной сессией на [GatedTransport] для тестов разрешений и отмены.
///
/// Как использовать: `await PermissionHarness.create()` в `setUp`; закрытие
/// регистрируется само.
final class PermissionHarness {
  PermissionHarness._(this.transport, this.gated, this.client, this.log);

  static Future<PermissionHarness> create() async {
    final log = RecordingLogger();
    final transport = FakeAcpTransport();
    final gated = GatedTransport(transport);
    await transport.start();
    final client = AcpClientApplication(transport: gated, logger: log);
    addTearDown(() async {
      await client.dispose();
      await transport.close();
    });
    final harness = PermissionHarness._(transport, gated, client, log);
    await harness.openSession(transport);
    return harness;
  }

  final FakeAcpTransport transport;
  final GatedTransport gated;
  final AcpClientApplication client;
  final RecordingLogger log;

  /// Итог последнего `session/prompt`; ошибка не считается необработанной.
  late Future<PromptTurn> prompt;
  late JsonRpcId _promptId;

  AcpSession get session => client.sessionById(harnessSession)!;

  PromptTurn get turn => session.turns.last;

  Future<void> openSession(FakeAcpTransport via) async {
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
  }

  Future<void> startTurn([FakeAcpTransport? via]) async {
    prompt = client.sendPrompt(
      const SendPromptCommand(
        sessionId: harnessSession,
        prompt: [ContentBlock.text(text: 'go')],
      ),
    )..ignore();
    await pumpEventQueue();
    final sent = (via ?? transport).drainSentMessages();
    _promptId = (sent.single as JsonRpcRequest).id;
  }

  /// Агент отвечает на `session/prompt`.
  Future<void> finishTurn(StopReason reason) async {
    transport.emitInbound(
      JsonRpcMessage.response(
        id: _promptId,
        result: PromptResponse(stopReason: reason).toJson(),
      ),
    );
    await pumpEventQueue();
  }

  void askPermission({int id = 7, FakeAcpTransport? via}) =>
      (via ?? transport).emitInbound(permissionRequest(id: id));

  ApprovalRequestId _id(int id) =>
      ApprovalRequestId('permission-${client.generation}-n-$id');

  ApprovalRequest approval([int id = 7]) => turn.approvals[_id(id)]!;

  Future<ApprovalRequest> allow([int id = 7]) => client.respondToPermission(
    RespondToPermissionCommand.selected(
      sessionId: harnessSession,
      approvalId: _id(id),
      optionId: const PermissionOptionId('allow-once'),
    ),
  );

  Future<ApprovalRequest> dismiss([int id = 7]) => client.respondToPermission(
    RespondToPermissionCommand.cancelled(
      sessionId: harnessSession,
      approvalId: _id(id),
    ),
  );

  Future<PromptTurn> cancelTurn() =>
      client.cancelTurn(const CancelTurnCommand(sessionId: harnessSession));

  Iterable<DiagnosticEntry> get permissionDiagnostics =>
      client.diagnostics.where((d) => d.source == 'application.permission');

  /// Сообщения, дошедшие до агента: `<id>:<исход>` для ответов, метод — для
  /// уведомлений и запросов.
  List<String> sent([FakeAcpTransport? via]) => [
    for (final message in (via ?? transport).sentMessages)
      switch (message) {
        JsonRpcResponse(:final id, :final result) =>
          '${id.toJsonValue()}:'
              '${((result! as Map)['outcome'] as Map)['outcome']}',
        JsonRpcNotification(:final method) => method,
        JsonRpcRequest(:final method) => method,
      },
  ];
}

JsonRpcMessage permissionRequest({int id = 7, String? tool}) =>
    JsonRpcMessage.request(
      id: JsonRpcId.integer(id),
      method: sessionRequestPermissionMethod,
      params: RequestPermissionRequest(
        sessionId: harnessSession,
        toolCall: ToolCallUpdate(
          toolCallId: ToolCallId(tool ?? 'call_$id'),
          title: 'Run call_$id',
          kind: ToolKind.execute,
        ),
        options: const [
          PermissionOption(
            optionId: PermissionOptionId('allow-once'),
            name: 'Allow once',
            kind: PermissionOptionKind.allowOnce,
          ),
        ],
      ).toJson(),
    );

/// Матчер отказа «запрос не ждёт решения».
final throwsNotPending = throwsA(
  isA<StateTransitionException>().having(
    (error) => error.message,
    'message',
    'permission request is not pending',
  ),
);

/// Матчер отказа «соединение сменилось».
final throwsStale = throwsA(
  isA<StateTransitionException>().having(
    (error) => error.message,
    'message',
    contains('operation is stale'),
  ),
);

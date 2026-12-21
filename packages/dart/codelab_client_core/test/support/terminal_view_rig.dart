// Обвязка тестов отображения вывода терминала в kit (change
// `show-terminal-output-in-tool-call`, раздел 3): клиент на
// `FakeAcpTransport` с сессией и ходом, живые кадры с блоком терминала и
// сборка `AcpSession` с заданными снимками.
//
// Почему снимки задаются напрямую, а не через `terminal/create`: тест kit
// проверяет проекцию «вызов + снимок → ToolCallView», а как снимок
// получается из процесса, проверяют тесты `codelab_client_acp` (раздел 2).
// Так проекция не зависит от склейки публикаций и от времени.

import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart' show pumpEventQueue;

const rigSession = SessionId('s-1');

/// Клиент с сессией `s-1` и идущим ходом.
final class TerminalViewRig {
  TerminalViewRig._(this.transport, this.app, this._promptId, this._done);

  final FakeAcpTransport transport;
  final AcpClientApplication app;
  JsonRpcId _promptId;
  Future<PromptTurn> _done;

  static Future<TerminalViewRig> start() async {
    final transport = FakeAcpTransport();
    final app = AcpClientApplication(transport: FakeAcpTransport());
    await app.connect(transport);
    // Подписка на `sent` (broadcast) раньше действия: иначе кадр потеряется.
    final newSent = _next(transport, sessionNewMethod);
    final created = app.createSession(const CreateSessionCommand(cwd: '/work'));
    final newRequest = await newSent;
    transport.emitInbound(
      JsonRpcMessage.response(
        id: newRequest.id,
        result: {'sessionId': rigSession.value},
      ),
    );
    await created;
    final promptSent = _next(transport, sessionPromptMethod);
    final done = app.sendPrompt(
      SendPromptCommand(
        sessionId: rigSession,
        prompt: [ContentBlock.text(text: 'go')],
      ),
    );
    final promptRequest = await promptSent;
    return TerminalViewRig._(transport, app, promptRequest.id, done);
  }

  static Future<JsonRpcRequest> _next(
    FakeAcpTransport transport,
    String method,
  ) async =>
      await transport.sent.firstWhere(
            (message) => message is JsonRpcRequest && message.method == method,
          )
          as JsonRpcRequest;

  /// Живой кадр `tool_call` с блоками [content].
  ///
  /// [meta] — `_meta` кадра (метка `codelab.background` фоновых задач).
  void toolCall(
    String id,
    List<ToolCallContent> content, {
    Map<String, Object?>? meta,
  }) => _frame(
    SessionUpdate.toolCall(
      toolCall: ToolCall(
        toolCallId: ToolCallId(id),
        title: 'exec',
        kind: ToolKind.execute,
        status: ToolCallStatus.inProgress,
        content: content,
        meta: meta,
      ),
    ),
  );

  /// Кадр `tool_call_update`: [content] заменяет коллекцию вызова целиком.
  void toolCallUpdate(
    String id, {
    List<ToolCallContent>? content,
    ToolCallStatus? status,
  }) => _frame(
    SessionUpdate.toolCallUpdate(
      toolCallUpdate: ToolCallUpdate(
        toolCallId: ToolCallId(id),
        content: content,
        status: status,
      ),
    ),
  );

  /// Запрос `session/request_permission` для вызова [id], о котором агент
  /// `tool_call` не объявлял: в ленте он встаёт «вызовом без `tool_call`».
  Future<void> permissionRequest(
    String id,
    List<ToolCallContent> content, {
    int requestId = 900,
  }) async {
    transport.emitInbound(
      JsonRpcMessage.request(
        id: JsonRpcId.integer(requestId),
        method: sessionRequestPermissionMethod,
        params: RequestPermissionRequest(
          sessionId: rigSession,
          toolCall: ToolCallUpdate(
            toolCallId: ToolCallId(id),
            title: 'exec',
            kind: ToolKind.execute,
            status: ToolCallStatus.pending,
            content: content,
          ),
          options: const [
            PermissionOption(
              optionId: PermissionOptionId('allow-once'),
              name: 'Allow once',
              kind: PermissionOptionKind.allowOnce,
            ),
          ],
        ).toJson(),
      ),
    );
    await pumpEventQueue();
  }

  void _frame(SessionUpdate update) => transport.emitInbound(
    JsonRpcMessage.notification(
      method: sessionUpdateMethod,
      params: SessionNotification(
        sessionId: rigSession,
        update: update,
      ).toJson(),
    ),
  );

  /// Завершает идущий ход и начинает следующий; кадры дальше идут в него.
  Future<void> nextTurn() async {
    await finishTurn();
    final promptSent = _next(transport, sessionPromptMethod);
    _done = app.sendPrompt(
      SendPromptCommand(
        sessionId: rigSession,
        prompt: [ContentBlock.text(text: 'again')],
      ),
    );
    _promptId = (await promptSent).id;
  }

  Future<void> finishTurn() async {
    transport.emitInbound(
      JsonRpcMessage.response(
        id: _promptId,
        result: const PromptResponse(stopReason: StopReason.endTurn).toJson(),
      ),
    );
    await _done;
  }

  AcpSession get session => app.sessionById(rigSession)!;

  /// Сессия с подставленными снимками терминалов (по одному на `terminalId`).
  AcpSession withTerminals(Iterable<TerminalOutput> snapshots) =>
      session.copyWith(terminals: {for (final s in snapshots) s.terminalId: s});

  /// Ход, не завершённый тестом, при `dispose` падает с ошибкой «disposed»;
  /// для стенда это ожидаемо, поэтому ошибка гасится до освобождения.
  Future<void> dispose() {
    unawaited(_done.then((_) {}, onError: (Object _) {}));
    return app.dispose();
  }
}

/// Единственный [ToolCallItem] ленты с [toolCallId].
ToolCallItem toolItem(List<TranscriptItem> items, String toolCallId) => items
    .whereType<ToolCallItem>()
    .singleWhere((item) => item.toolCallId == ToolCallId(toolCallId));

/// Снимок терминала [id], привязанный к вызовам [shownIn] хода [turnId]
/// (по умолчанию первый ход стенда, `turn-1`; D4).
TerminalOutput snapshot(
  String id, {
  String text = '',
  bool truncated = false,
  TerminalProcessState state = const TerminalProcessState.running(),
  bool released = false,
  Set<String> shownIn = const {},
  String turnId = 'turn-1',
}) => TerminalOutput(
  terminalId: TerminalId(id),
  text: text,
  truncated: truncated,
  state: state,
  released: released,
  shownIn: {for (final call in shownIn) ToolCallId(call): PromptTurnId(turnId)},
);

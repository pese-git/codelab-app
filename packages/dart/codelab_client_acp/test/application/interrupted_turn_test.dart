// Ход, прерванный заменой транспорта (tasks 1.2 change
// `cancel-turn-on-ws-disconnect`; spec acp-protocol-client «Ход, прерванный
// заменой транспорта»; design D2, D3).
//
// Для MVP обрыв соединения отменяет ход и у stdio, и у WebSocket: агент не
// держит ход до переподключения. После `session/load` клиент показывает
// прерванный ход отменённым, а не завершённым без `stopReason`.

import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

const _session = SessionId('session-1');

void main() {
  late FakeAcpTransport transport;
  late AcpClientApplication client;

  setUp(() async {
    transport = FakeAcpTransport();
    await transport.start();
    client = AcpClientApplication(transport: transport);
  });

  tearDown(() async {
    await client.dispose();
    await transport.close();
  });

  AcpSession current() => client.sessionById(_session)!;

  /// Сессия с идущим ходом `long task`, транспорт которой заменён
  /// переподключением; возвращает новый транспорт.
  Future<FakeAcpTransport> interruptTurn() async {
    await _createSession(client, transport);
    transport.drainSentMessages();
    final prompt = client.sendPrompt(
      const SendPromptCommand(
        sessionId: _session,
        prompt: [ContentBlock.text(text: 'long task')],
      ),
    );
    // Ответ на `session/prompt` старого соединения не придёт: замена
    // транспорта проваливает запрос.
    unawaited(
      expectLater(prompt, throwsA(isA<AcpClientApplicationException>())),
    );
    await _pump();
    expect(current().activeTurn?.status, PromptTurnStatus.running);

    final replacement = FakeAcpTransport();
    addTearDown(replacement.close);
    await client.reconnect(
      ReconnectCommand(transportFactory: () => replacement),
    );
    replacement.drainSentMessages();
    return replacement;
  }

  /// `session/load` через [via] с реплеем реплики `long task`; ответ — после
  /// реплея.
  Future<AcpSession> load(
    FakeAcpTransport via, {
    String cwd = '/workspace',
    List<String> prompts = const ['long task'],
    String? answer,
  }) async {
    final future = client.loadSession(
      LoadSessionCommand(sessionId: _session, cwd: cwd),
    );
    await _pump();
    final request = via.drainSentMessages().single as JsonRpcRequest;
    expect(request.method, sessionLoadMethod);
    for (final text in prompts) {
      via.emitInbound(
        _sessionUpdate(
          SessionUpdate.userMessageChunk(
            content: ContentBlock.text(text: text),
          ),
        ),
      );
    }
    if (answer != null) {
      via.emitInbound(
        _sessionUpdate(
          SessionUpdate.agentMessageChunk(
            content: ContentBlock.text(text: answer),
          ),
        ),
      );
    }
    via.emitInbound(
      JsonRpcMessage.response(
        id: request.id,
        result: const LoadSessionResponse().toJson(),
      ),
    );
    return future;
  }

  test('the interrupted turn is shown cancelled after session/load', () async {
    final replacement = await interruptTurn();

    final session = await load(replacement);

    expect(session.activeTurn, isNull);
    expect(session.status, SessionLifecycleStatus.active);
    final turn = session.turns.single;
    expect(turn.prompt, const [ContentBlock.text(text: 'long task')]);
    expect(turn.status, PromptTurnStatus.cancelled);
    expect(turn.stopReason, StopReason.cancelled);
    expect(current(), session);
  });

  test('a late update after session/load does not reopen the turn', () async {
    final replacement = await interruptTurn();
    await load(replacement);

    replacement.emitInbound(
      _sessionUpdate(
        const SessionUpdate.agentMessageChunk(
          content: ContentBlock.text(text: 'stray'),
        ),
      ),
    );
    await _pump();

    expect(current().activeTurn, isNull);
    expect(current().turns.single.status, PromptTurnStatus.cancelled);
    expect(current().turns.single.updates, isEmpty);
  });

  test('a session that was not interrupted keeps completed turns', () async {
    final session = await load(transport);

    expect(session.turns.single.status, PromptTurnStatus.completed);
    expect(session.turns.single.stopReason, isNull);
  });

  test('a failed session/load keeps the mark for the next load', () async {
    final replacement = await interruptTurn();
    final failed = client.loadSession(
      const LoadSessionCommand(sessionId: _session, cwd: '/workspace'),
    );
    unawaited(expectLater(failed, throwsA(anything)));
    await _pump();
    final request = replacement.drainSentMessages().single as JsonRpcRequest;
    replacement.emitInbound(
      JsonRpcMessage.response(
        id: request.id,
        error: const JsonRpcError(code: -32603, message: 'busy'),
      ),
    );
    await _pump();

    final session = await load(replacement);

    expect(session.turns.single.status, PromptTurnStatus.cancelled);
  });

  test(
    'the mark is used once: a second load shows the history as is',
    () async {
      final replacement = await interruptTurn();
      await load(replacement);

      final again = await load(replacement);

      expect(again.turns.single.status, PromptTurnStatus.completed);
    },
  );

  group('replay after commands', () {
    setUp(() async {
      await _createSession(client, transport);
      transport.drainSentMessages();
      transport.emitInbound(
        _sessionUpdate(
          const SessionUpdate.availableCommandsUpdate(
            availableCommands: [
              AvailableCommand(name: 'config', description: 'Config'),
              AvailableCommand(name: 'status', description: 'Status'),
            ],
          ),
        ),
      );
      await _pump();
    });

    Future<void> send(List<String> blocks, {bool cancelled = false}) async {
      final sent = client.sendPrompt(
        SendPromptCommand(
          sessionId: _session,
          prompt: [for (final text in blocks) ContentBlock.text(text: text)],
        ),
      );
      await _pump();
      final request = transport.drainSentMessages().single as JsonRpcRequest;
      transport.emitInbound(
        JsonRpcMessage.response(
          id: request.id,
          result: {'stopReason': cancelled ? 'cancelled' : 'end_turn'},
        ),
      );
      await sent;
    }

    test(
      'omitted commands preserve cancelled turn across two reconnects',
      () async {
        await send(['/config reload'], cancelled: true);
        await send(['/config reload']);
        await send(['/status']);
        await send(['cancel me'], cancelled: true);
        await send(['/status']);
        await send(['final', 'part two']);
        for (var i = 0; i < 2; i++) {
          final next = FakeAcpTransport();
          addTearDown(next.close);
          await client.reconnect(
            ReconnectCommand(transportFactory: () => next),
          );
          next.drainSentMessages();
          final session = await load(
            next,
            prompts: ['cancel me', 'final', 'part two'],
            answer: 'OK',
          );
          expect(session.turns, hasLength(2));
          expect(session.turns.first.prompt, const [
            ContentBlock.text(text: 'cancel me'),
          ]);
          expect(session.turns.first.stopReason, StopReason.cancelled);
          expect(session.turns.last.prompt, const [
            ContentBlock.text(text: 'final'),
            ContentBlock.text(text: 'part two'),
          ]);
          expect(session.turns.last.updates, const [
            SessionUpdate.agentMessageChunk(
              content: ContentBlock.text(text: 'OK'),
            ),
          ]);
        }
      },
    );

    test('a command present in replay keeps its own boundary', () async {
      await send(['/status'], cancelled: true);
      await send(['final']);
      final session = await load(transport, prompts: ['/status', 'final']);
      expect(session.turns, hasLength(2));
      expect(session.turns.first.stopReason, StopReason.cancelled);
    });

    test('partial replay of identical commands is ambiguous', () async {
      await send(['/status']);
      await send(['/status'], cancelled: true);
      await send(['final']);
      final session = await load(transport, prompts: ['/status', 'final']);
      expect(session.turns.single.stopReason, isNull);
    });

    test(
      'an omitted cancelled command cannot mark an ordinary prompt',
      () async {
        await send(['first']);
        await send(['/status'], cancelled: true);
        await send(['final']);
        final session = await load(transport, prompts: ['first', 'final']);
        expect(session.turns.single.stopReason, isNull);
      },
    );

    for (final missing in [
      ['ordinary'],
      ['/statusExtra'],
      ['/status', 'attachment'],
    ]) {
      test('missing $missing invalidates the previous boundaries', () async {
        await send(['/config reload']);
        await send(missing);
        await send(['cancel me'], cancelled: true);
        await send(['final']);
        final session = await load(transport, prompts: ['cancel me', 'final']);
        expect(session.turns.single.stopReason, isNull);
      });
    }
  });

  Future<FakeAcpTransport> interruptThenSend(List<String> blocks) async {
    final via = await interruptTurn();
    await load(via);
    final sent = client.sendPrompt(
      SendPromptCommand(
        sessionId: _session,
        prompt: [for (final block in blocks) ContentBlock.text(text: block)],
      ),
    );
    await _pump();
    final request = via.drainSentMessages().single as JsonRpcRequest;
    via.emitInbound(
      JsonRpcMessage.response(
        id: request.id,
        result: const {'stopReason': 'end_turn'},
      ),
    );
    await sent;
    return via;
  }

  test(
    'repeated replay keeps an empty cancelled turn before a later answer',
    () async {
      final via = await interruptThenSend(['final']);
      for (var i = 0; i < 2; i++) {
        final session = await load(
          via,
          prompts: ['long task', 'final'],
          answer: 'FINAL_OK',
        );
        expect(session.activeTurn, isNull);
        expect(session.turns, hasLength(2));
        final first = session.turns.first;
        expect(first.prompt, const [ContentBlock.text(text: 'long task')]);
        expect(first.status, PromptTurnStatus.cancelled);
        expect(first.stopReason, StopReason.cancelled);
        expect(first.updates, isEmpty);
        final last = session.turns.last;
        expect(last.id, isNot(first.id));
        expect(last.status, PromptTurnStatus.completed);
        expect(last.stopReason, isNull);
        expect(last.prompt, const [ContentBlock.text(text: 'final')]);
        expect(last.updates, const [
          SessionUpdate.agentMessageChunk(
            content: ContentBlock.text(text: 'FINAL_OK'),
          ),
        ]);
      }
    },
  );

  test('replay keeps identical blocks of the next prompt together', () async {
    final via = await interruptThenSend(['long task', 'long task']);
    final session = await load(via, prompts: List.filled(3, 'long task'));
    expect(session.turns.map((t) => t.prompt.length), [1, 2]);
    expect(session.turns.first.stopReason, StopReason.cancelled);
    expect(session.turns.last.stopReason, isNull);
  });

  for (final (name, cwd, prompts) in [
    ('changed prompt', '/workspace', ['long task', 'different']),
    ('extra block', '/workspace', ['long task', 'final', 'extra']),
    ('different workspace', '/other', ['long task', 'final']),
  ]) {
    test('replay cannot inherit a cancelled boundary ($name)', () async {
      final via = await interruptThenSend(['final']);
      final session = await load(via, cwd: cwd, prompts: prompts);
      expect(session.turns.single.prompt, hasLength(prompts.length));
      expect(session.turns.single.stopReason, isNull);
    });
  }

  group('the old agent ends the turn while the new transport is opening', () {
    // Встроенный агент: резолвер освобождает прежнего агента внутри фабрики
    // транспорта, то есть до замены транспорта в клиенте. Выгрузка агента
    // отменяет ход, и ответ `session/prompt` успевает прийти (D22 change
    // `require-project-folder`).
    Future<FakeAcpTransport> reconnectEndingTurnWith(
      Map<String, Object?> promptResult,
    ) async {
      await _createSession(client, transport);
      transport.drainSentMessages();
      final prompt = client.sendPrompt(
        const SendPromptCommand(
          sessionId: _session,
          prompt: [ContentBlock.text(text: 'long task')],
        ),
      );
      await _pump();
      final promptRequest =
          transport.drainSentMessages().single as JsonRpcRequest;

      final replacement = FakeAcpTransport();
      addTearDown(replacement.close);
      final opening = Completer<FakeAcpTransport>();
      final reconnecting = client.reconnect(
        ReconnectCommand(transportFactory: () => opening.future),
      );
      await _pump();
      // Старый агент закончил ход, пока открывался новый.
      transport.emitInbound(
        JsonRpcMessage.response(id: promptRequest.id, result: promptResult),
      );
      await prompt;
      expect(current().activeTurn, isNull);

      opening.complete(replacement);
      await reconnecting;
      replacement.drainSentMessages();
      return replacement;
    }

    test('a turn the old agent cancelled is shown cancelled after '
        'session/load', () async {
      final replacement = await reconnectEndingTurnWith({
        'stopReason': 'cancelled',
      });

      final session = await load(replacement);

      expect(session.turns.single.status, PromptTurnStatus.cancelled);
      expect(session.turns.single.stopReason, StopReason.cancelled);
    });

    test('a turn the old agent completed normally is not marked', () async {
      final replacement = await reconnectEndingTurnWith({
        'stopReason': 'end_turn',
      });

      final session = await load(replacement);

      expect(session.turns.single.status, PromptTurnStatus.completed);
      expect(session.turns.single.stopReason, isNull);
    });

    // Фабрика встроенного агента может упасть уже после выгрузки старого.
    Future<void> failedReconnectThenEnd(Map<String, Object?> result) async {
      await _createSession(client, transport);
      transport.drainSentMessages();
      final prompt = client.sendPrompt(
        const SendPromptCommand(
          sessionId: _session,
          prompt: [ContentBlock.text(text: 'long task')],
        ),
      );
      await _pump();
      final promptRequest =
          transport.drainSentMessages().single as JsonRpcRequest;
      final opening = Completer<FakeAcpTransport>();
      final failed = client.reconnect(
        ReconnectCommand(transportFactory: () => opening.future),
      );
      unawaited(expectLater(failed, throwsA(isA<StateError>())));
      await _pump();
      transport.emitInbound(
        JsonRpcMessage.response(id: promptRequest.id, result: result),
      );
      await prompt;
      opening.completeError(StateError('open failed'));
      await _pump();
    }

    test('a turn cancelled in the window of a failed factory keeps the mark '
        'for the next reconnect', () async {
      await failedReconnectThenEnd({'stopReason': 'cancelled'});
      final replacement = FakeAcpTransport();
      addTearDown(replacement.close);
      await client.reconnect(
        ReconnectCommand(transportFactory: () => replacement),
      );
      replacement.drainSentMessages();

      final session = await load(replacement);

      expect(session.turns.single.status, PromptTurnStatus.cancelled);
    });

    test('a turn still running at a failed factory is not marked once it '
        'completes', () async {
      await _createSession(client, transport);
      transport.drainSentMessages();
      final prompt = client.sendPrompt(
        const SendPromptCommand(
          sessionId: _session,
          prompt: [ContentBlock.text(text: 'long task')],
        ),
      );
      await _pump();
      final promptRequest =
          transport.drainSentMessages().single as JsonRpcRequest;
      final failed = client.reconnect(
        ReconnectCommand(transportFactory: () => throw StateError('no')),
      );
      await expectLater(failed, throwsA(isA<StateError>()));
      transport.emitInbound(
        JsonRpcMessage.response(
          id: promptRequest.id,
          result: const {'stopReason': 'end_turn'},
        ),
      );
      await prompt;
      transport.drainSentMessages();

      final session = await load(transport);

      expect(session.turns.single.status, PromptTurnStatus.completed);
    });
  });
}

Future<void> _createSession(
  AcpClientApplication client,
  FakeAcpTransport transport,
) async {
  final future = client.createSession(
    const CreateSessionCommand(cwd: '/workspace'),
  );
  await _pump();
  final request = transport.sentMessages.single as JsonRpcRequest;
  transport.emitInbound(
    JsonRpcMessage.response(
      id: request.id,
      result: const NewSessionResponse(sessionId: _session).toJson(),
    ),
  );
  await future;
}

Future<void> _pump() => Future<void>.delayed(Duration.zero);

JsonRpcNotification _sessionUpdate(SessionUpdate update) =>
    JsonRpcMessage.notification(
          method: sessionUpdateMethod,
          params: SessionNotification(
            sessionId: _session,
            update: update,
          ).toJson(),
        )
        as JsonRpcNotification;

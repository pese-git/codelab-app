// Тесты проекции транскрипта (tasks 3.1; spec acp-client-kit
// «Инкрементальная проекция транскрипта», design D5).
//
// Эталон — `projectTranscript`: пересчёт транскрипта сессии с нуля, перенос
// алгоритма `CodeLabShellCubit` до change. `TranscriptProjector` строит тот
// же результат по шагам и обязан совпадать с эталоном на каждом изменении
// сессии.

import 'dart:async';

import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:codelab_client_core/src/transcript/transcript_projector.dart';
import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:test/test.dart';

void main() {
  group('incremental projection equals full rebuild for every fixture', () {
    for (final fixture in loadFixtureCorpus()) {
      test(fixture.id, () async {
        final projectors = <SessionId, TranscriptProjector>{};
        var compared = 0;
        late ClientFixtureUser user;
        StreamSubscription<AcpSession>? subscription;
        final result = await runClientFixture<AcpClientApplication>(fixture, (
          env,
        ) {
          user = ClientFixtureUser(env);
          subscription = user.app.sessionChanges.listen((session) {
            final projector = projectors.putIfAbsent(
              session.id,
              TranscriptProjector.new,
            );
            projector.apply(session);
            expect(
              projector.items,
              projectTranscript(session),
              reason: 'change ${compared + 1} of ${session.id.value}',
            );
            compared++;
          });
          return user.app;
        }, onBeforeExpect: (step) => user.act(step));
        await subscription?.cancel();
        if (result.skipped) {
          markTestSkipped(result.skipReason!);
          return;
        }
        addTearDown(user.app.dispose);

        if (user.app.sessions.any((session) => session.turns.isNotEmpty)) {
          expect(compared, greaterThan(0));
        }
      });
    }
  });

  group('algorithm', () {
    late _Agent agent;

    setUp(() async {
      agent = _Agent();
      await agent.start();
    });
    tearDown(() => agent.dispose());

    test('the prompt becomes a user item; consecutive chunks of one kind '
        'grow one item with a stable id', () async {
      final turn = await agent.prompt('hello');
      agent.update(_message('Hel'));
      final first = agent.items.last;
      agent.update(_message('lo there'));

      expect(agent.items, hasLength(2));
      expect(agent.items.first, isA<UserItem>());
      expect((agent.items.first as UserItem).text, 'hello');
      expect(agent.items.last, isA<AgentTextItem>());
      expect((agent.items.last as AgentTextItem).text, 'Hello there');
      expect(agent.items.last.id, first.id);

      await agent.end(turn);
    });

    test('a thought chunk and a tool call each start a new item', () async {
      final turn = await agent.prompt('go');
      agent
        ..update(_message('one'))
        ..update(_thought('thinking'))
        ..update(_toolCall('call-1', 'Read file'))
        ..update(_message('two'));

      expect(agent.items.skip(1).map((item) => item.runtimeType), [
        AgentTextItem,
        ThoughtItem,
        ToolCallItem,
        AgentTextItem,
      ]);

      await agent.end(turn);
    });

    test('whitespace-only chunks produce no item until text arrives', () async {
      final turn = await agent.prompt('go');
      agent.update(_message('  '));
      expect(agent.items, hasLength(1));

      agent.update(_message('text'));
      expect((agent.items.last as AgentTextItem).text, 'text');

      await agent.end(turn);
    });

    test('a repeated tool_call keeps one item at its position with the '
        'fields of the second frame', () async {
      final turn = await agent.prompt('go');
      agent
        ..update(_toolCall('call-1', 'Read file'))
        ..update(_message('between'))
        ..update(_toolCall('call-1', 'Read README.md'));

      final tools = agent.items.whereType<ToolCallItem>().toList();
      expect(tools, hasLength(1));
      expect(agent.items[1], same(tools.single));
      expect(tools.single.title, 'Read README.md');

      await agent.end(turn);
    });

    test('tool_call_update changes the status of the existing item', () async {
      final turn = await agent.prompt('go');
      agent
        ..update(_toolCall('call-1', 'Run tests'))
        ..update({
          'sessionUpdate': 'tool_call_update',
          'toolCallId': 'call-1',
          'status': 'completed',
        });

      final tool = agent.items.whereType<ToolCallItem>().single;
      expect(tool.details?.status, ToolCallStatusView.succeeded);
      expect(tool.details?.kind, ToolKind.execute);

      await agent.end(turn);
    });

    test('a permission request binds to its tool call; the answer resolves '
        'it in place', () async {
      final turn = await agent.prompt('go');
      agent
        ..update(_toolCall('call-1', 'Run tests'))
        ..requestPermission(id: 1, toolCallId: 'call-1');

      final pending =
          agent.items.whereType<ToolCallItem>().single.approval!
              as PendingApprovalView;
      expect(pending.focused, isTrue);
      expect(pending.command, 'dart test');
      expect(pending.options.map((option) => option.optionId.value), [
        'allow-once',
        'reject-once',
      ]);

      await agent.application.respondToPermission(
        RespondToPermissionCommand.selected(
          sessionId: agent.sessionId,
          approvalId: const ApprovalRequestId('permission-1-n-1'),
          optionId: const PermissionOptionId('allow-once'),
        ),
      );

      final tools = agent.items.whereType<ToolCallItem>().toList();
      expect(tools, hasLength(1));
      expect(
        tools.single.approval,
        const ApprovalStateView.resolved(
          label: 'Allow once',
          outcome: ApprovalOutcomeView.allowed,
          agentLabel: 'Allow once',
        ),
      );

      await agent.end(turn);
    });

    test('a rejected permission resolves with the rejected outcome, so the '
        'client does not mark it as allowed', () async {
      final turn = await agent.prompt('go');
      agent
        ..update(_toolCall('call-1', 'Run tests'))
        ..requestPermission(id: 1, toolCallId: 'call-1');

      await agent.application.respondToPermission(
        RespondToPermissionCommand.selected(
          sessionId: agent.sessionId,
          approvalId: const ApprovalRequestId('permission-1-n-1'),
          optionId: const PermissionOptionId('reject-once'),
        ),
      );

      final approval =
          agent.items.whereType<ToolCallItem>().single.approval!
              as ResolvedApprovalView;
      expect(approval.outcome, ApprovalOutcomeView.rejected);

      await agent.end(turn);
    });

    test('only the earliest pending approval is focused', () async {
      final turn = await agent.prompt('go');
      agent
        ..update(_toolCall('call-1', 'First'))
        ..update(_toolCall('call-2', 'Second'))
        ..requestPermission(id: 1, toolCallId: 'call-1')
        ..requestPermission(id: 2, toolCallId: 'call-2');

      final focused = [
        for (final tool in agent.items.whereType<ToolCallItem>())
          (tool.approval! as PendingApprovalView).focused,
      ];
      expect(focused, [true, false]);

      await agent.application.respondToPermission(
        RespondToPermissionCommand.selected(
          sessionId: agent.sessionId,
          approvalId: const ApprovalRequestId('permission-1-n-1'),
          optionId: const PermissionOptionId('allow-once'),
        ),
      );
      final second = agent.items.whereType<ToolCallItem>().last.approval;
      expect((second! as PendingApprovalView).focused, isTrue);

      await agent.application.respondToPermission(
        RespondToPermissionCommand.selected(
          sessionId: agent.sessionId,
          approvalId: const ApprovalRequestId('permission-1-n-2'),
          optionId: const PermissionOptionId('allow-once'),
        ),
      );
      await agent.end(turn);
    });

    test('an approval for an unannounced tool call stays at the end of its '
        'turn', () async {
      final turn = await agent.prompt('go');
      agent
        ..update(_message('before'))
        ..requestPermission(id: 1, toolCallId: 'ghost')
        ..update(_thought('after'));

      expect(agent.items.skip(1).map((item) => item.runtimeType), [
        AgentTextItem,
        ThoughtItem,
        ToolCallItem,
      ]);

      await agent.application.respondToPermission(
        RespondToPermissionCommand.selected(
          sessionId: agent.sessionId,
          approvalId: const ApprovalRequestId('permission-1-n-1'),
          optionId: const PermissionOptionId('reject-once'),
        ),
      );
      await agent.end(turn);
    });

    test('a turn that ends without output gets an empty-turn notice', () async {
      final turn = await agent.prompt('go');
      expect(agent.items, hasLength(1));

      await agent.end(turn);

      final notice = agent.items.last as NoticeItem;
      expect(notice.kind, NoticeKind.emptyTurn);
      expect(notice.text, 'Completed with stopReason endTurn.');
    });

    test('a failed prompt gets an error notice without the exception '
        'type', () async {
      final turn = await agent.prompt('go');
      agent.transport.emitInbound(
        JsonRpcMessage.response(
          id: turn.request.id,
          error: const JsonRpcError(code: -32603, message: 'agent crashed'),
        ),
      );
      await turn.done.then<void>((_) {}, onError: (_) {});

      final notice = agent.items.last as NoticeItem;
      expect(notice.kind, NoticeKind.error);
      expect(notice.text, startsWith('Failed to send prompt: '));
      expect(notice.text, isNot(contains('Exception:')));
    });

    test('a failed prompt without agent output gets only the error notice, '
        'not an emptyTurn one', () async {
      final turn = await agent.prompt('go');
      agent.transport.emitInbound(
        JsonRpcMessage.response(
          id: turn.request.id,
          error: const JsonRpcError(code: -32603, message: 'agent crashed'),
        ),
      );
      await turn.done.then<void>((_) {}, onError: (_) {});

      final notices = agent.items.whereType<NoticeItem>().toList();
      expect(notices.map((n) => n.kind), [NoticeKind.error]);
    });

    test('applying the same session again changes nothing', () async {
      final turn = await agent.prompt('go');
      agent.update(_message('text'));
      final session = agent.application.sessionById(agent.sessionId)!;
      final items = agent.items;

      expect(agent.projector.apply(session), isFalse);
      expect(agent.projector.items, same(items));

      await agent.end(turn);
    });
  });

  // Заметка исхода хода (design D27, решение Q33; spec acp-client-kit
  // «Инкрементальная проекция транскрипта», сценарии «Ход упёрся в лимит
  // токенов после размышлений» и «Отказ агента после текста»). Тексты — по
  // смыслу `StopReason` из `docs/protocols/acp/protocol/05-Prompt Turn.md`.
  group('turn stopped notice', () {
    late _Agent agent;

    setUp(() async {
      agent = _Agent();
      await agent.start();
    });
    tearDown(() => agent.dispose());

    List<NoticeItem> notices() => agent.items.whereType<NoticeItem>().toList();

    test('max_tokens after thoughts only: one turnStopped notice and no '
        'emptyTurn one', () async {
      final turn = await agent.prompt('go');
      agent.update(_thought('thinking'));
      await agent.end(turn, stopReason: 'max_tokens');

      final found = notices();
      expect(found.map((n) => n.kind), [NoticeKind.turnStopped]);
      expect(found.single.id, endsWith('/stopped'));
      expect(
        found.single.text,
        'The model reached its token limit, so the turn ended.',
      );
      expect(agent.items.last, same(found.single));
    });

    test('the notice id is "<turnId>/stopped"', () async {
      final turn = await agent.prompt('go');
      await agent.end(turn, stopReason: 'max_tokens');

      final session = agent.application.sessionById(agent.sessionId)!;
      final turnId = session.turns.single.id.value;
      expect(notices().single.id, '$turnId/stopped');
    });

    test(
      'max_tokens with no output at all: only turnStopped, no emptyTurn',
      () async {
        final turn = await agent.prompt('go');
        await agent.end(turn, stopReason: 'max_tokens');

        expect(notices().map((n) => n.kind), [NoticeKind.turnStopped]);
      },
    );

    test(
      'refusal after agent text keeps the text and adds the notice',
      () async {
        final turn = await agent.prompt('go');
        agent.update(_message('I cannot help with that'));
        await agent.end(turn, stopReason: 'refusal');

        expect(agent.items.whereType<AgentTextItem>(), hasLength(1));
        final found = notices();
        expect(found.map((n) => n.kind), [NoticeKind.turnStopped]);
        expect(found.single.text, 'The agent refused to continue.');
        expect(agent.items.last, same(found.single));
      },
    );

    test('max_turn_requests gives its own text', () async {
      final turn = await agent.prompt('go');
      agent.update(_message('partial'));
      await agent.end(turn, stopReason: 'max_turn_requests');

      expect(notices().single.kind, NoticeKind.turnStopped);
      expect(
        notices().single.text,
        'The turn reached the limit of model requests.',
      );
    });

    test('end_turn with output has no notice', () async {
      final turn = await agent.prompt('go');
      agent.update(_message('done'));
      await agent.end(turn);

      expect(notices(), isEmpty);
    });

    test('cancelled with output has no turnStopped notice', () async {
      final turn = await agent.prompt('go');
      agent.update(_message('half'));
      await agent.end(turn, stopReason: 'cancelled');

      expect(notices().where((n) => n.kind == NoticeKind.turnStopped), isEmpty);
    });

    test(
      'cancelled without output keeps emptyTurn and has no turnStopped',
      () async {
        final turn = await agent.prompt('go');
        await agent.end(turn, stopReason: 'cancelled');

        expect(notices().map((n) => n.kind), [NoticeKind.emptyTurn]);
      },
    );

    test(
      'incremental projection equals a full rebuild after a stopped turn',
      () async {
        final turn = await agent.prompt('go');
        agent.update(_thought('thinking'));
        await agent.end(turn, stopReason: 'max_tokens');

        final session = agent.application.sessionById(agent.sessionId)!;
        expect(agent.items, projectTranscript(session));
      },
    );
  });

  // Реплей `session/load` (spec acp-client-kit «Реплей session/load без
  // заметки исхода»; D27, Q36): ACP не передаёт `stopReason` реплея, исход
  // хода клиент не хранит, поэтому у ходов реплея нет заметок `turnStopped` и
  // `emptyTurn`; живой ход после загрузки получает заметку как обычно.
  // Характеризационный тест: зелёный сразу, фиксирует принятое ограничение.
  group('turn stopped notice after session/load', () {
    late _Agent agent;

    setUp(() async {
      agent = _Agent();
      await agent.start();
    });
    tearDown(() => agent.dispose());

    test('a replayed thought-only turn has no notice, a live max_tokens turn '
        'of the loaded session has turnStopped', () async {
      final loaded = await agent.loadReplayed('s-2', [
        {
          'sessionUpdate': 'user_message_chunk',
          'content': {'type': 'text', 'text': 'think about it'},
        },
        _thought('thinking'),
      ]);
      final replayItems = agent.items;
      expect(replayItems.whereType<ThoughtItem>(), hasLength(1));
      expect(replayItems.whereType<NoticeItem>(), isEmpty);

      final request = agent._next(sessionPromptMethod);
      final done = agent.application.sendPrompt(
        SendPromptCommand(
          sessionId: loaded,
          prompt: [ContentBlock.text(text: 'go on')],
        ),
      );
      agent.transport.emitInbound(
        JsonRpcMessage.response(
          id: (await request).id,
          result: {'stopReason': 'max_tokens'},
        ),
      );
      await done;

      final notices = agent.items.whereType<NoticeItem>();
      expect(notices.map((n) => n.kind), [NoticeKind.turnStopped]);
      expect(agent.items.whereType<ThoughtItem>(), hasLength(1));
    });
  });

  // Отмена хода с ожидающим approval вызова без `tool_call` (6.1j-1; spec
  // agent-workbench-ui «Отмена хода»; D27, Q38): вызов получает статус
  // `cancelled`, а не `queued`.
  group('cancelled approval for an unannounced tool call', () {
    late _Agent agent;

    setUp(() async {
      agent = _Agent();
      await agent.start();
    });
    tearDown(() => agent.dispose());

    ToolCallItem ghost() => agent.items.whereType<ToolCallItem>().single;

    test('a pending approval cancelled by the turn cancellation: status is '
        'cancelled, not queued', () async {
      final turn = await agent.prompt('go');
      agent.requestPermission(
        id: 1,
        toolCallId: 'ghost',
        status: ToolCallStatus.pending,
      );
      expect(ghost().details?.status, ToolCallStatusView.queued);

      await agent.application.cancelTurn(
        CancelTurnCommand(sessionId: agent.sessionId),
      );

      expect(
        (ghost().approval! as ResolvedApprovalView).outcome,
        ApprovalOutcomeView.cancelled,
      );
      expect(ghost().details?.status, ToolCallStatusView.cancelled);

      // Ответ агента переводит ход из `cancelling` в `cancelled`: статус
      // вызова и совпадение с проекцией с нуля не меняются.
      await agent.end(turn, stopReason: 'cancelled');
      final session = agent.application.sessionById(agent.sessionId)!;
      expect(session.turns.single.status, PromptTurnStatus.cancelled);
      expect(ghost().details?.status, ToolCallStatusView.cancelled);
      expect(agent.items, projectTranscript(session));
    });

    test('an in_progress call with a cancelled approval becomes cancelled, '
        'not running', () async {
      final turn = await agent.prompt('go');
      agent.requestPermission(id: 1, toolCallId: 'ghost');
      expect(ghost().details?.status, ToolCallStatusView.running);

      await agent.application.cancelTurn(
        CancelTurnCommand(sessionId: agent.sessionId),
      );

      expect(ghost().details?.status, ToolCallStatusView.cancelled);

      await agent.end(turn, stopReason: 'cancelled');
    });

    test('a late completed update after the cancellation wins over the '
        'cancelled approval', () async {
      final turn = await agent.prompt('go');
      agent.requestPermission(
        id: 1,
        toolCallId: 'ghost',
        status: ToolCallStatus.pending,
      );
      await agent.application.cancelTurn(
        CancelTurnCommand(sessionId: agent.sessionId),
      );
      agent.update({
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'ghost',
        'status': 'completed',
      });

      expect(ghost().details?.status, ToolCallStatusView.succeeded);
      expect(
        (ghost().approval! as ResolvedApprovalView).outcome,
        ApprovalOutcomeView.cancelled,
      );
      final session = agent.application.sessionById(agent.sessionId)!;
      expect(agent.items, projectTranscript(session));

      await agent.end(turn, stopReason: 'cancelled');
    });

    test('a turn cancelled by the client but closed by a prompt error keeps '
        'the call cancelled', () async {
      final turn = await agent.prompt('go');
      agent.requestPermission(
        id: 1,
        toolCallId: 'ghost',
        status: ToolCallStatus.pending,
      );
      await agent.application.cancelTurn(
        CancelTurnCommand(sessionId: agent.sessionId),
      );
      agent.transport.emitInbound(
        JsonRpcMessage.response(
          id: turn.request.id,
          error: const JsonRpcError(code: -32603, message: 'agent crashed'),
        ),
      );
      await turn.done.then<void>((_) {}, onError: (_) {});

      final session = agent.application.sessionById(agent.sessionId)!;
      expect(ghost().details?.status, ToolCallStatusView.cancelled);
      expect(agent.items, projectTranscript(session));
    });

    test('a turn cancelled by the client but closed with end_turn keeps the '
        'call cancelled', () async {
      final turn = await agent.prompt('go');
      agent.requestPermission(
        id: 1,
        toolCallId: 'ghost',
        status: ToolCallStatus.pending,
      );
      await agent.application.cancelTurn(
        CancelTurnCommand(sessionId: agent.sessionId),
      );
      await agent.end(turn);

      final session = agent.application.sessionById(agent.sessionId)!;
      expect(ghost().details?.status, ToolCallStatusView.cancelled);
      expect(agent.items, projectTranscript(session));
    });

    test('an approval cancelled on its own while the turn goes on keeps '
        'the call status', () async {
      final turn = await agent.prompt('go');
      agent.requestPermission(
        id: 1,
        toolCallId: 'ghost',
        status: ToolCallStatus.pending,
      );
      await agent.application.respondToPermission(
        RespondToPermissionCommand.cancelled(
          sessionId: agent.sessionId,
          approvalId: const ApprovalRequestId('permission-1-n-1'),
        ),
      );

      expect(
        (ghost().approval! as ResolvedApprovalView).outcome,
        ApprovalOutcomeView.cancelled,
      );
      expect(ghost().details?.status, ToolCallStatusView.queued);

      await agent.end(turn);
    });

    test('a terminal status of an unannounced call survives a cancelled '
        'approval', () async {
      final turn = await agent.prompt('go');
      agent.requestPermission(
        id: 1,
        toolCallId: 'ghost',
        status: ToolCallStatus.completed,
      );
      await agent.application.cancelTurn(
        CancelTurnCommand(sessionId: agent.sessionId),
      );

      expect(ghost().details?.status, ToolCallStatusView.succeeded);

      await agent.end(turn, stopReason: 'cancelled');
    });

    test('an approval selected before the cancellation keeps the previous '
        'status', () async {
      final turn = await agent.prompt('go');
      agent.requestPermission(
        id: 1,
        toolCallId: 'ghost',
        status: ToolCallStatus.pending,
      );
      await agent.application.respondToPermission(
        RespondToPermissionCommand.selected(
          sessionId: agent.sessionId,
          approvalId: const ApprovalRequestId('permission-1-n-1'),
          optionId: const PermissionOptionId('allow-once'),
        ),
      );
      final before = ghost().details?.status;

      await agent.application.cancelTurn(
        CancelTurnCommand(sessionId: agent.sessionId),
      );

      expect(
        (ghost().approval! as ResolvedApprovalView).outcome,
        ApprovalOutcomeView.allowed,
      );
      expect(ghost().details?.status, before);

      await agent.end(turn, stopReason: 'cancelled');
    });
  });
}

Map<String, Object?> _message(String text) => {
  'sessionUpdate': 'agent_message_chunk',
  'content': {'type': 'text', 'text': text},
};

Map<String, Object?> _thought(String text) => {
  'sessionUpdate': 'agent_thought_chunk',
  'content': {'type': 'text', 'text': text},
};

Map<String, Object?> _toolCall(String id, String title) => {
  'sessionUpdate': 'tool_call',
  'toolCallId': id,
  'title': title,
  'kind': 'execute',
  'status': 'in_progress',
  'rawInput': {'command': 'dart test'},
};

typedef _Turn = ({JsonRpcRequest request, Future<PromptTurn> done});

/// Агент на `FakeAcpTransport` и проектор, применяемый к каждому изменению
/// сессии в ядре клиента.
final class _Agent {
  final transport = FakeAcpTransport();
  final application = AcpClientApplication(transport: FakeAcpTransport());
  final projector = TranscriptProjector();
  final sessionId = const SessionId('s-1');
  StreamSubscription<AcpSession>? _subscription;

  List<TranscriptItem> get items => projector.items;

  Future<void> start() async {
    await application.connect(transport);
    _subscription = application.sessionChanges.listen(projector.apply);
    final request = _next(sessionNewMethod);
    final created = application.createSession(
      const CreateSessionCommand(cwd: '/work'),
    );
    transport.emitInbound(
      JsonRpcMessage.response(
        id: (await request).id,
        result: {'sessionId': sessionId.value},
      ),
    );
    await created;
  }

  /// Загружает вторую сессию `session/load` с реплеем [replay] (ACP не
  /// передаёт `stopReason` реплея — `03-Session Setup.md`) и возвращает её id.
  Future<SessionId> loadReplayed(
    String id,
    List<Map<String, Object?>> replay,
  ) async {
    final request = _next(sessionLoadMethod);
    final loading = application.loadSession(
      LoadSessionCommand(sessionId: SessionId(id), cwd: '/work'),
    );
    final sent = await request;
    for (final update in replay) {
      transport.emitInbound(
        JsonRpcMessage.notification(
          method: sessionUpdateMethod,
          params: {'sessionId': id, 'update': update},
        ),
      );
    }
    transport.emitInbound(
      JsonRpcMessage.response(id: sent.id, result: const <String, Object?>{}),
    );
    await loading;
    return SessionId(id);
  }

  Future<_Turn> prompt(String text) async {
    final request = _next(sessionPromptMethod);
    final done = application.sendPrompt(
      SendPromptCommand(
        sessionId: sessionId,
        prompt: [ContentBlock.text(text: text)],
      ),
    );
    return (request: await request, done: done);
  }

  void update(Map<String, Object?> update) => transport.emitInbound(
    JsonRpcMessage.notification(
      method: sessionUpdateMethod,
      params: {'sessionId': sessionId.value, 'update': update},
    ),
  );

  void requestPermission({
    required int id,
    required String toolCallId,
    ToolCallStatus status = ToolCallStatus.inProgress,
  }) {
    transport.emitInbound(
      JsonRpcMessage.request(
        id: JsonRpcId.integer(id),
        method: sessionRequestPermissionMethod,
        params: RequestPermissionRequest(
          sessionId: sessionId,
          toolCall: ToolCallUpdate(
            toolCallId: ToolCallId(toolCallId),
            title: 'Run $toolCallId',
            kind: ToolKind.execute,
            status: status,
            rawInput: const {'command': 'dart test'},
          ),
          options: const [
            PermissionOption(
              optionId: PermissionOptionId('allow-once'),
              name: 'Allow once',
              kind: PermissionOptionKind.allowOnce,
            ),
            PermissionOption(
              optionId: PermissionOptionId('reject-once'),
              name: 'Reject',
              kind: PermissionOptionKind.rejectOnce,
            ),
          ],
        ).toJson(),
      ),
    );
  }

  Future<void> end(_Turn turn, {String stopReason = 'end_turn'}) async {
    transport.emitInbound(
      JsonRpcMessage.response(
        id: turn.request.id,
        result: {'stopReason': stopReason},
      ),
    );
    await turn.done;
  }

  Future<JsonRpcRequest> _next(String method) async =>
      await transport.sent.firstWhere(
            (message) => message is JsonRpcRequest && message.method == method,
          )
          as JsonRpcRequest;

  Future<void> dispose() async {
    await _subscription?.cancel();
    await application.dispose();
  }
}

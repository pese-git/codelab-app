import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:test/test.dart';

void main() {
  group('ConnectionStateMachine', () {
    test('moves through connect initialize ready lifecycle', () {
      final connecting = ConnectionStateMachine.connect(
        const ClientConnectionState.disconnected(),
      );
      final initializing = ConnectionStateMachine.initialize(
        connecting.stateOrThrow,
      );
      final ready = ConnectionStateMachine.ready(
        initializing.stateOrThrow,
        protocolVersion: const ProtocolVersion(1),
        agentInfo: const Implementation(name: 'agent', version: '0.1.0'),
      );

      expect(connecting, isA<AppliedStateTransition<ClientConnectionState>>());
      expect(connecting.stateOrThrow, isA<ClientConnectionConnecting>());
      expect(initializing.stateOrThrow, isA<ClientConnectionInitializing>());
      expect(ready.stateOrThrow, isA<ClientConnectionReady>());
    });

    test('rejects ready before initialize', () {
      final result = ConnectionStateMachine.ready(
        const ClientConnectionState.connecting(),
        protocolVersion: const ProtocolVersion(1),
      );

      expect(result, isA<RejectedStateTransition<ClientConnectionState>>());
      expect(
        () => result.stateOrThrow,
        throwsA(isA<StateTransitionException>()),
      );
    });

    test('supports exhaustive event reducer calls', () {
      final result = ConnectionStateMachine.reduce(
        const ClientConnectionState.disconnected(),
        const ConnectionStateEvent.connect(),
      );

      expect(result.stateOrThrow, isA<ClientConnectionConnecting>());
    });
  });

  group('PromptTurnStateMachine', () {
    test('moves pending prompt through running approval and completion', () {
      final running = PromptTurnStateMachine.start(_pendingTurn);
      final awaitingApproval = PromptTurnStateMachine.requestApproval(
        running.stateOrThrow,
        _approval,
      );
      final approved = PromptTurnStateMachine.selectApproval(
        awaitingApproval.stateOrThrow,
        approvalId: _approval.id,
        optionId: const PermissionOptionId('allow-once'),
      );
      final completed = PromptTurnStateMachine.complete(
        approved.stateOrThrow,
        stopReason: StopReason.endTurn,
      );

      expect(running.stateOrThrow.status, PromptTurnStatus.running);
      expect(
        awaitingApproval.stateOrThrow.status,
        PromptTurnStatus.awaitingApproval,
      );
      expect(
        awaitingApproval.stateOrThrow.approvals[_approval.id]?.status,
        ApprovalStatus.pending,
      );
      expect(approved.stateOrThrow.status, PromptTurnStatus.running);
      expect(
        approved.stateOrThrow.approvals[_approval.id]?.status,
        ApprovalStatus.selected,
      );
      expect(completed.stateOrThrow.status, PromptTurnStatus.completed);
      expect(completed.stateOrThrow.stopReason, StopReason.endTurn);
      expect(completed.stateOrThrow.isTerminal, isTrue);
    });

    test(
      'stays awaiting approval until every pending approval is resolved',
      () {
        final running = PromptTurnStateMachine.start(_pendingTurn).stateOrThrow;
        final withFirstApproval = PromptTurnStateMachine.requestApproval(
          running,
          _approval,
        ).stateOrThrow;
        final withSecondApproval = PromptTurnStateMachine.requestApproval(
          withFirstApproval,
          _secondApproval,
        ).stateOrThrow;
        final firstResolved = PromptTurnStateMachine.selectApproval(
          withSecondApproval,
          approvalId: _approval.id,
          optionId: const PermissionOptionId('allow-once'),
        ).stateOrThrow;
        final secondResolved = PromptTurnStateMachine.cancelApproval(
          firstResolved,
          approvalId: _secondApproval.id,
        ).stateOrThrow;

        expect(withSecondApproval.status, PromptTurnStatus.awaitingApproval);
        expect(firstResolved.status, PromptTurnStatus.awaitingApproval);
        expect(
          firstResolved.approvals[_approval.id]?.status,
          ApprovalStatus.selected,
        );
        expect(
          firstResolved.approvals[_secondApproval.id]?.status,
          ApprovalStatus.pending,
        );
        expect(secondResolved.status, PromptTurnStatus.running);
        expect(
          secondResolved.approvals[_secondApproval.id]?.status,
          ApprovalStatus.cancelled,
        );
      },
    );

    test('maps prompt stop reasons to terminal statuses', () {
      expect(
        PromptTurnStateMachine.complete(
          PromptTurnStateMachine.start(_pendingTurn).stateOrThrow,
          stopReason: StopReason.refusal,
        ).stateOrThrow.status,
        PromptTurnStatus.refused,
      );
      expect(
        PromptTurnStateMachine.complete(
          PromptTurnStateMachine.start(_pendingTurn).stateOrThrow,
          stopReason: StopReason.maxTokens,
        ).stateOrThrow.status,
        PromptTurnStatus.maxed,
      );
      expect(
        PromptTurnStateMachine.complete(
          PromptTurnStateMachine.start(_pendingTurn).stateOrThrow,
          stopReason: StopReason.cancelled,
        ).stateOrThrow.status,
        PromptTurnStatus.cancelled,
      );
    });

    test('rejects approval requests before a turn is running', () {
      final result = PromptTurnStateMachine.requestApproval(
        _pendingTurn,
        _approval,
      );

      expect(result, isA<RejectedStateTransition<PromptTurn>>());
    });

    test('rejects starting a non-pending turn', () {
      final running = PromptTurnStateMachine.start(_pendingTurn).stateOrThrow;
      final restarted = PromptTurnStateMachine.start(running);

      expect(restarted, isA<RejectedStateTransition<PromptTurn>>());
      expect(
        () => restarted.stateOrThrow,
        throwsA(isA<StateTransitionException>()),
      );
    });

    test('ignores terminal approval, completion, and failure events', () {
      final completed = PromptTurnStateMachine.complete(
        PromptTurnStateMachine.start(_pendingTurn).stateOrThrow,
        stopReason: StopReason.endTurn,
      ).stateOrThrow;

      final approval = PromptTurnStateMachine.requestApproval(
        completed,
        _approval,
      );
      final completion = PromptTurnStateMachine.complete(
        completed,
        stopReason: StopReason.maxTokens,
      );
      final failure = PromptTurnStateMachine.fail(completed, message: 'boom');

      expect(approval, isA<IgnoredStateTransition<PromptTurn>>());
      expect(completion, isA<IgnoredStateTransition<PromptTurn>>());
      expect(failure, isA<IgnoredStateTransition<PromptTurn>>());
      expect(approval.stateOrThrow, completed);
      expect(completion.stateOrThrow, completed);
      expect(failure.stateOrThrow, completed);
    });

    test('keeps terminal prompt states stable for late updates and cancel', () {
      final completed = PromptTurnStateMachine.complete(
        PromptTurnStateMachine.start(_pendingTurn).stateOrThrow,
        stopReason: StopReason.endTurn,
      ).stateOrThrow;
      final update = const SessionUpdate.agentMessageChunk(
        content: ContentBlock.text(text: 'late'),
      );
      final lateUpdate = PromptTurnStateMachine.applyUpdate(completed, update);
      final lateCancel = PromptTurnStateMachine.cancel(completed);

      expect(lateUpdate, isA<IgnoredStateTransition<PromptTurn>>());
      expect(lateUpdate.stateOrThrow, completed);
      expect(lateCancel, isA<IgnoredStateTransition<PromptTurn>>());
      expect(lateCancel.stateOrThrow, completed);
    });

    test('tracks tool calls from updates', () {
      final withTool = PromptTurnStateMachine.applyUpdate(
        PromptTurnStateMachine.start(_pendingTurn).stateOrThrow,
        const SessionUpdate.toolCall(
          toolCall: ToolCall(
            toolCallId: ToolCallId('tool-1'),
            title: 'Read file',
            kind: ToolKind.read,
            status: ToolCallStatus.inProgress,
          ),
        ),
      ).stateOrThrow;
      final completedTool = PromptTurnStateMachine.applyUpdate(
        withTool,
        const SessionUpdate.toolCallUpdate(
          toolCallUpdate: ToolCallUpdate(
            toolCallId: ToolCallId('tool-1'),
            status: ToolCallStatus.completed,
          ),
        ),
      ).stateOrThrow;

      expect(
        withTool.toolCalls[const ToolCallId('tool-1')]?.title,
        'Read file',
      );
      expect(
        completedTool.toolCalls[const ToolCallId('tool-1')]?.status,
        ToolCallStatus.completed,
      );
    });

    test('classifies risk for streamed tool call records', () {
      final withNetworkTool = PromptTurnStateMachine.applyUpdate(
        PromptTurnStateMachine.start(_pendingTurn).stateOrThrow,
        const SessionUpdate.toolCall(
          toolCall: ToolCall(
            toolCallId: ToolCallId('tool-1'),
            title: 'Fetch docs',
            kind: ToolKind.fetch,
            rawInput: {'url': 'https://example.com/docs'},
          ),
        ),
      ).stateOrThrow;
      final withDestructiveUpdate = PromptTurnStateMachine.applyUpdate(
        withNetworkTool,
        const SessionUpdate.toolCallUpdate(
          toolCallUpdate: ToolCallUpdate(
            toolCallId: ToolCallId('tool-1'),
            title: 'Run git reset --hard',
            kind: ToolKind.execute,
          ),
        ),
      ).stateOrThrow;

      expect(
        withNetworkTool.toolCalls[const ToolCallId('tool-1')]?.riskLevel,
        ApprovalRiskLevel.network,
      );
      expect(
        withDestructiveUpdate.toolCalls[const ToolCallId('tool-1')]?.riskLevel,
        ApprovalRiskLevel.destructive,
      );
    });

    // Повторный `tool_call` с тем же id не снижает показанный риск
    // (review 6b, L-2; D27).
    test('a repeated tool_call does not lower the shown risk', () {
      final withOther = PromptTurnStateMachine.applyUpdate(
        PromptTurnStateMachine.start(_pendingTurn).stateOrThrow,
        const SessionUpdate.toolCall(
          toolCall: ToolCall(
            toolCallId: ToolCallId('tool-1'),
            title: 'Lookup',
            kind: ToolKind.other,
          ),
        ),
      ).stateOrThrow;
      final repeated = PromptTurnStateMachine.applyUpdate(
        withOther,
        const SessionUpdate.toolCall(
          toolCall: ToolCall(
            toolCallId: ToolCallId('tool-1'),
            title: 'Lookup',
            kind: ToolKind.read,
          ),
        ),
      ).stateOrThrow;

      final record = repeated.toolCalls[const ToolCallId('tool-1')]!;
      expect(record.riskLevel, ApprovalRiskLevel.unknown);
      expect(record.kind, ToolKind.read);
    });

    test('a status-only update keeps the risk of a read call', () {
      final withRead = PromptTurnStateMachine.applyUpdate(
        PromptTurnStateMachine.start(_pendingTurn).stateOrThrow,
        const SessionUpdate.toolCall(
          toolCall: ToolCall(
            toolCallId: ToolCallId('tool-1'),
            title: 'Read',
            kind: ToolKind.read,
          ),
        ),
      ).stateOrThrow;
      final updated = PromptTurnStateMachine.applyUpdate(
        withRead,
        const SessionUpdate.toolCallUpdate(
          toolCallUpdate: ToolCallUpdate(
            toolCallId: ToolCallId('tool-1'),
            status: ToolCallStatus.completed,
          ),
        ),
      ).stateOrThrow;

      expect(
        updated.toolCalls[const ToolCallId('tool-1')]?.riskLevel,
        ApprovalRiskLevel.readOnly,
      );
    });

    // Чанки — приращения текста без id и номера (ACP не даёт ключа
    // дедупликации, `streaming.md` §8): одинаковые соседние дельты вроде
    // `----------------` в таблице Markdown — разные куски ответа.
    for (final (name, chunk) in [
      (
        'agent_message_chunk',
        const SessionUpdate.agentMessageChunk(
          content: ContentBlock.text(text: '----------------'),
        ),
      ),
      (
        'agent_thought_chunk',
        const SessionUpdate.agentThoughtChunk(
          content: ContentBlock.text(text: 'hmm '),
        ),
      ),
      (
        'user_message_chunk',
        const SessionUpdate.userMessageChunk(
          content: ContentBlock.text(text: 'go '),
        ),
      ),
    ]) {
      test('keeps repeated identical $name deltas', () {
        final running = PromptTurnStateMachine.start(_pendingTurn).stateOrThrow;
        final first = PromptTurnStateMachine.applyUpdate(running, chunk);
        final second = PromptTurnStateMachine.applyUpdate(
          first.stateOrThrow,
          chunk,
        );

        expect(second, isA<AppliedStateTransition<PromptTurn>>());
        expect(second.stateOrThrow.updates, [chunk, chunk]);
      });
    }

    test('keeps every delta of a text streamed in equal slices', () {
      // Так агент стримит `'x' * 160` дельтами по 16 символов.
      const slice = SessionUpdate.agentMessageChunk(
        content: ContentBlock.text(text: 'xxxxxxxxxxxxxxxx'),
      );
      var turn = PromptTurnStateMachine.start(_pendingTurn).stateOrThrow;
      for (var i = 0; i < 10; i++) {
        turn = PromptTurnStateMachine.applyUpdate(turn, slice).stateOrThrow;
      }

      final text = turn.updates
          .whereType<AgentMessageChunk>()
          .map((update) => (update.content as TextContent).text)
          .join();
      expect(turn.updates, hasLength(10));
      expect(text, 'x' * 160);
    });

    test('keeps a delta equal to an earlier non-adjacent one', () {
      const hi = SessionUpdate.agentMessageChunk(
        content: ContentBlock.text(text: 'hi'),
      );
      const space = SessionUpdate.agentMessageChunk(
        content: ContentBlock.text(text: ' '),
      );
      var turn = PromptTurnStateMachine.start(_pendingTurn).stateOrThrow;
      for (final update in [hi, space, hi]) {
        turn = PromptTurnStateMachine.applyUpdate(turn, update).stateOrThrow;
      }

      expect(turn.updates, [hi, space, hi]);
    });

    // Снимок — полное текущее значение (ACP `11-Agent Plan.md`: клиент
    // заменяет план целиком), поэтому возврат к прежнему значению после
    // другого — новое состояние, а не дубль.
    for (final (name, a, b) in [
      (
        'plan',
        const SessionUpdate.plan(
          entries: [
            PlanEntry(
              content: 'Read file',
              priority: PlanEntryPriority.high,
              status: PlanEntryStatus.inProgress,
            ),
          ],
        ),
        const SessionUpdate.plan(
          entries: [
            PlanEntry(
              content: 'Run tests',
              priority: PlanEntryPriority.high,
              status: PlanEntryStatus.inProgress,
            ),
          ],
        ),
      ),
      (
        'current_mode_update',
        const SessionUpdate.currentModeUpdate(
          currentModeId: SessionModeId('ask'),
        ),
        const SessionUpdate.currentModeUpdate(
          currentModeId: SessionModeId('code'),
        ),
      ),
    ]) {
      test('applies $name returning to an earlier value', () {
        var turn = PromptTurnStateMachine.start(_pendingTurn).stateOrThrow;
        final results = <StateTransitionResult<PromptTurn>>[];
        for (final update in [a, b, a]) {
          final result = PromptTurnStateMachine.applyUpdate(turn, update);
          results.add(result);
          turn = result.stateOrThrow;
        }

        expect(results.last, isA<AppliedStateTransition<PromptTurn>>());
        expect(turn.updates, [a, b, a]);
      });

      test('ignores $name repeated back to back', () {
        var turn = PromptTurnStateMachine.start(_pendingTurn).stateOrThrow;
        turn = PromptTurnStateMachine.applyUpdate(turn, a).stateOrThrow;
        final repeated = PromptTurnStateMachine.applyUpdate(turn, a);

        expect(repeated, isA<IgnoredStateTransition<PromptTurn>>());
        expect(repeated.stateOrThrow.updates, [a]);
      });
    }

    test('ignores a snapshot equal to the latest of its kind across '
        'other kinds', () {
      // Повтор снимка через обновления другого вида — всё ещё дубль:
      // текущее значение этого вида не изменилось.
      const mode = SessionUpdate.currentModeUpdate(
        currentModeId: SessionModeId('ask'),
      );
      const chunk = SessionUpdate.agentMessageChunk(
        content: ContentBlock.text(text: 'hi'),
      );
      var turn = PromptTurnStateMachine.start(_pendingTurn).stateOrThrow;
      for (final update in [mode, chunk]) {
        turn = PromptTurnStateMachine.applyUpdate(turn, update).stateOrThrow;
      }
      final repeated = PromptTurnStateMachine.applyUpdate(turn, mode);

      expect(repeated, isA<IgnoredStateTransition<PromptTurn>>());
      expect(repeated.stateOrThrow.updates, [mode, chunk]);
    });

    test('ignores duplicate plan updates', () {
      const update = SessionUpdate.plan(
        entries: [
          PlanEntry(
            content: 'Read file',
            priority: PlanEntryPriority.high,
            status: PlanEntryStatus.inProgress,
          ),
        ],
      );
      final running = PromptTurnStateMachine.start(_pendingTurn).stateOrThrow;
      final first = PromptTurnStateMachine.applyUpdate(running, update);
      final duplicate = PromptTurnStateMachine.applyUpdate(
        first.stateOrThrow,
        update,
      );

      expect(first, isA<AppliedStateTransition<PromptTurn>>());
      expect(duplicate, isA<IgnoredStateTransition<PromptTurn>>());
      expect(duplicate.stateOrThrow.updates, [update]);
    });

    test('merges duplicate tool call updates by toolCallId', () {
      const update = SessionUpdate.toolCallUpdate(
        toolCallUpdate: ToolCallUpdate(
          toolCallId: ToolCallId('tool-1'),
          title: 'Run command',
          status: ToolCallStatus.inProgress,
        ),
      );
      final running = PromptTurnStateMachine.start(_pendingTurn).stateOrThrow;
      final first = PromptTurnStateMachine.applyUpdate(running, update);
      final duplicate = PromptTurnStateMachine.applyUpdate(
        first.stateOrThrow,
        update,
      );

      expect(first.stateOrThrow.toolCalls, hasLength(1));
      expect(
        first.stateOrThrow.toolCalls[const ToolCallId('tool-1')]?.status,
        ToolCallStatus.inProgress,
      );
      expect(duplicate, isA<IgnoredStateTransition<PromptTurn>>());
      expect(duplicate.stateOrThrow.updates, [update]);
      expect(duplicate.stateOrThrow.toolCalls, hasLength(1));
    });
  });

  group('SessionStateMachine', () {
    test('applies current_mode_update to the session without a turn', () {
      const session = AcpSession(
        id: SessionId('session-1'),
        cwd: '/workspace',
        modes: SessionModeState(
          availableModes: [
            SessionMode(id: SessionModeId('standard'), name: 'Standard'),
            SessionMode(id: SessionModeId('plan'), name: 'Plan'),
          ],
          currentModeId: SessionModeId('standard'),
        ),
      );

      final result = SessionStateMachine.applyUpdate(
        session,
        const SessionUpdate.currentModeUpdate(
          currentModeId: SessionModeId('plan'),
        ),
      );

      expect(result, isA<AppliedStateTransition<AcpSession>>());
      expect(
        result.stateOrThrow.modes?.currentModeId,
        const SessionModeId('plan'),
      );
    });

    test('applies session_info_update title to the session', () {
      const session = AcpSession(id: SessionId('session-1'), cwd: '/w');

      final titled = SessionStateMachine.applyUpdate(
        session,
        const SessionUpdate.sessionInfoUpdate(title: 'README'),
      ).stateOrThrow;
      // Отсутствующее поле не стирает заголовок (13-acp-adapter §13.5).
      final kept = SessionStateMachine.applyUpdate(
        titled,
        const SessionUpdate.sessionInfoUpdate(
          updatedAt: '2026-01-01T00:00:00Z',
        ),
      ).stateOrThrow;

      expect(titled.title, 'README');
      expect(kept.title, 'README');
    });

    test('replayHistory splits the replay into completed turns', () {
      const session = AcpSession(id: SessionId('session-1'), cwd: '/w');
      var next = 0;

      final replayed = SessionStateMachine.replayHistory(session, const [
        SessionUpdate.agentMessageChunk(
          content: ContentBlock.text(text: 'hello first'),
        ),
        SessionUpdate.userMessageChunk(content: ContentBlock.text(text: 'q')),
        SessionUpdate.toolCall(
          toolCall: ToolCall(
            toolCallId: ToolCallId('call_9'),
            title: 'Read a.txt',
            kind: ToolKind.read,
            status: ToolCallStatus.failed,
          ),
        ),
        SessionUpdate.sessionInfoUpdate(title: 'T'),
      ], nextTurnId: () => PromptTurnId('replay-${next++}'));

      expect(replayed.status, SessionLifecycleStatus.active);
      expect(replayed.title, 'T');
      expect(replayed.turns.map((turn) => turn.id.value), [
        'replay-0',
        'replay-1',
      ]);
      expect(replayed.turns.first.prompt, isEmpty);
      expect(replayed.turns.last.prompt, const [ContentBlock.text(text: 'q')]);
      expect(
        replayed.turns.map((turn) => turn.status),
        everyElement(PromptTurnStatus.completed),
      );
      expect(
        replayed.turns.last.toolCalls[const ToolCallId('call_9')]?.status,
        ToolCallStatus.failed,
      );
      expect(replayed.activeTurn, isNull);
    });

    // Ответ ушёл, когда агент уже закончил ход (change
    // `serialize-client-sends-and-permission-answers`, design D6).
    group('settleEndedTurnApproval', () {
      final answered = _approval.copyWith(
        status: ApprovalStatus.selected,
        selectedOptionId: const PermissionOptionId('allow-once'),
      );
      final waiting = SessionStateMachine.requestApproval(
        SessionStateMachine.startTurn(
          const AcpSession(id: _sessionId, cwd: '/workspace'),
          _pendingTurn,
        ).stateOrThrow,
        _approval,
      ).stateOrThrow;
      final ended = SessionStateMachine.completeTurn(
        waiting,
        stopReason: StopReason.endTurn,
      ).stateOrThrow;

      test('records the answer and leaves the next turn alone', () {
        final next = SessionStateMachine.startTurn(
          ended,
          _secondPendingTurn,
        ).stateOrThrow;
        final settled = SessionStateMachine.settleEndedTurnApproval(
          next,
          answered,
        ).stateOrThrow;

        expect(settled.turns.first.approvals[_approval.id], answered);
        expect(settled.turns.first.status, PromptTurnStatus.completed);
        expect(settled.turns.last, next.turns.last);
        expect(settled.status, next.status);
      });

      test(
        'ignores a running turn, an unknown turn and a settled approval',
        () {
          final settled = SessionStateMachine.settleEndedTurnApproval(
            ended,
            answered,
          ).stateOrThrow;
          for (final (session, approval) in [
            (waiting, answered),
            (ended, answered.copyWith(turnId: const PromptTurnId('other'))),
            (settled, answered.copyWith(status: ApprovalStatus.cancelled)),
          ]) {
            final result = SessionStateMachine.settleEndedTurnApproval(
              session,
              approval,
            );
            expect(result, isA<IgnoredStateTransition<AcpSession>>());
            expect(result.stateOrThrow, session);
          }
        },
      );
    });

    // Ход, переживший переподключение (change `add-resumed-turn-after-reload`,
    // design D2).
    test('resumeTurn reopens the last replayed turn as running', () {
      const session = AcpSession(id: SessionId('session-1'), cwd: '/w');
      var next = 0;
      final replayed = SessionStateMachine.replayHistory(session, const [
        SessionUpdate.userMessageChunk(content: ContentBlock.text(text: 'a')),
        SessionUpdate.agentMessageChunk(content: ContentBlock.text(text: 'b')),
        SessionUpdate.userMessageChunk(
          content: ContentBlock.text(text: 'long task'),
        ),
      ], nextTurnId: () => PromptTurnId('replay-${next++}'));

      final result = SessionStateMachine.resumeTurn(
        replayed,
        nextTurnId: () => fail('the last turn is reopened, not created'),
      );

      expect(result, isA<AppliedStateTransition<AcpSession>>());
      final resumed = result.stateOrThrow;
      expect(resumed.status, SessionLifecycleStatus.runningTurn);
      expect(resumed.turns, hasLength(2));
      expect(resumed.turns.first.status, PromptTurnStatus.completed);
      final turn = resumed.activeTurn!;
      expect(turn.id, const PromptTurnId('replay-1'));
      expect(turn.status, PromptTurnStatus.running);
      expect(turn.stopReason, isNull);
      expect(turn.completedAt, isNull);
      expect(turn.prompt, const [ContentBlock.text(text: 'long task')]);

      final answered = SessionStateMachine.applyUpdate(
        resumed,
        const SessionUpdate.agentMessageChunk(
          content: ContentBlock.text(text: 'echo: long task'),
        ),
      ).stateOrThrow;
      expect(answered.activeTurn!.updates, hasLength(1));
    });

    test('resumeTurn opens a turn without a prompt when there is none', () {
      const session = AcpSession(
        id: SessionId('session-1'),
        cwd: '/w',
        status: SessionLifecycleStatus.active,
      );

      final resumed = SessionStateMachine.resumeTurn(
        session,
        nextTurnId: () => const PromptTurnId('turn-7'),
      ).stateOrThrow;

      expect(resumed.status, SessionLifecycleStatus.runningTurn);
      expect(resumed.activeTurn?.id, const PromptTurnId('turn-7'));
      expect(resumed.activeTurn?.prompt, isEmpty);
      expect(resumed.activeTurn?.status, PromptTurnStatus.running);
    });

    test('resumeTurn rejects a session with an active turn', () {
      final running = SessionStateMachine.startTurn(
        const AcpSession(id: _sessionId, cwd: '/workspace'),
        _pendingTurn,
      ).stateOrThrow;

      expect(
        SessionStateMachine.resumeTurn(
          running,
          nextTurnId: () => const PromptTurnId('unused'),
        ),
        isA<RejectedStateTransition<AcpSession>>(),
      );
    });

    test('moves session through active running awaitingApproval active', () {
      const idle = AcpSession(id: _sessionId, cwd: '/workspace');
      final active = SessionStateMachine.activate(idle);
      final running = SessionStateMachine.startTurn(
        active.stateOrThrow,
        _pendingTurn,
      );
      final awaitingApproval = SessionStateMachine.requestApproval(
        running.stateOrThrow,
        _approval,
      );
      final approved = SessionStateMachine.selectApproval(
        awaitingApproval.stateOrThrow,
        approvalId: _approval.id,
        optionId: const PermissionOptionId('allow-once'),
      );
      final completed = SessionStateMachine.completeTurn(
        approved.stateOrThrow,
        stopReason: StopReason.endTurn,
      );

      expect(active.stateOrThrow.status, SessionLifecycleStatus.active);
      expect(running.stateOrThrow.status, SessionLifecycleStatus.runningTurn);
      expect(
        awaitingApproval.stateOrThrow.status,
        SessionLifecycleStatus.awaitingApproval,
      );
      expect(approved.stateOrThrow.status, SessionLifecycleStatus.runningTurn);
      expect(completed.stateOrThrow.status, SessionLifecycleStatus.active);
      expect(
        completed.stateOrThrow.turns.single.status,
        PromptTurnStatus.completed,
      );
    });

    test('rejects a second active turn', () {
      final running = SessionStateMachine.startTurn(
        const AcpSession(id: _sessionId, cwd: '/workspace'),
        _pendingTurn,
      );
      final secondTurn = SessionStateMachine.startTurn(
        running.stateOrThrow,
        _secondPendingTurn,
      );

      expect(secondTurn, isA<RejectedStateTransition<AcpSession>>());
    });

    test('rejects activating a session while a turn is running', () {
      final running = SessionStateMachine.startTurn(
        const AcpSession(id: _sessionId, cwd: '/workspace'),
        _pendingTurn,
      ).stateOrThrow;

      final activated = SessionStateMachine.activate(running);

      expect(activated, isA<RejectedStateTransition<AcpSession>>());
      expect(
        () => activated.stateOrThrow,
        throwsA(isA<StateTransitionException>()),
      );
    });

    test('keeps terminal turns out of active turn selection', () {
      final completed = SessionStateMachine.completeTurn(
        SessionStateMachine.startTurn(
          const AcpSession(id: _sessionId, cwd: '/workspace'),
          _pendingTurn,
        ).stateOrThrow,
        stopReason: StopReason.endTurn,
      ).stateOrThrow;

      final next = SessionStateMachine.startTurn(
        completed,
        _secondPendingTurn,
      ).stateOrThrow;

      expect(completed.status, SessionLifecycleStatus.active);
      expect(completed.activeTurn, isNull);
      expect(next.turns, hasLength(2));
      expect(next.activeTurn?.id, _secondPendingTurn.id);
      expect(next.status, SessionLifecycleStatus.runningTurn);
    });

    test('cancels pending approvals when a turn is cancelled', () {
      final running = SessionStateMachine.startTurn(
        const AcpSession(id: _sessionId, cwd: '/workspace'),
        _pendingTurn,
      );
      final awaitingApproval = SessionStateMachine.requestApproval(
        running.stateOrThrow,
        _approval,
      );
      final cancelled = SessionStateMachine.cancelTurn(
        awaitingApproval.stateOrThrow,
      ).stateOrThrow;

      expect(cancelled.status, SessionLifecycleStatus.cancellingTurn);
      expect(cancelled.turns.single.status, PromptTurnStatus.cancelling);
      expect(
        cancelled.turns.single.approvals[_approval.id]?.status,
        ApprovalStatus.cancelled,
      );
    });

    test('ignores updates when no turn is active', () {
      final result = SessionStateMachine.applyUpdate(
        const AcpSession(id: _sessionId, cwd: '/workspace'),
        const SessionUpdate.agentMessageChunk(
          content: ContentBlock.text(text: 'late'),
        ),
      );

      expect(result, isA<IgnoredStateTransition<AcpSession>>());
    });

    test('applies available_commands_update even without an active turn', () {
      final result = SessionStateMachine.applyUpdate(
        const AcpSession(id: _sessionId, cwd: '/workspace'),
        const SessionUpdate.availableCommandsUpdate(
          availableCommands: [
            AvailableCommand(name: 'deploy', description: 'Deploy the app'),
          ],
        ),
      );

      expect(result, isA<AppliedStateTransition<AcpSession>>());
      expect(result.stateOrThrow.availableCommands.map((c) => c.name), [
        'deploy',
      ]);
    });

    test('replaces the available command list on a later update', () {
      final session = const AcpSession(id: _sessionId, cwd: '/workspace');
      final first = SessionStateMachine.applyUpdate(
        session,
        const SessionUpdate.availableCommandsUpdate(
          availableCommands: [
            AvailableCommand(name: 'deploy', description: 'Deploy the app'),
          ],
        ),
      ).stateOrThrow;

      final second = SessionStateMachine.applyUpdate(
        first,
        const SessionUpdate.availableCommandsUpdate(
          availableCommands: [
            AvailableCommand(
              name: 'rollback',
              description: 'Roll back the last deploy',
            ),
          ],
        ),
      ).stateOrThrow;

      expect(second.availableCommands.map((c) => c.name), ['rollback']);
    });

    test('still records available_commands_update on the active turn while '
        'also applying it to the session', () {
      final running = SessionStateMachine.startTurn(
        const AcpSession(id: _sessionId, cwd: '/workspace'),
        _pendingTurn,
      ).stateOrThrow;

      final result = SessionStateMachine.applyUpdate(
        running,
        const SessionUpdate.availableCommandsUpdate(
          availableCommands: [
            AvailableCommand(name: 'deploy', description: 'Deploy the app'),
          ],
        ),
      ).stateOrThrow;

      expect(result.availableCommands.map((c) => c.name), ['deploy']);
      expect(result.turns.single.updates, hasLength(1));
    });

    test('applies available_commands_update that arrives just after the turn '
        'that produced it has already completed', () {
      // Mirrors a real agent (codelab) that appends
      // `available_commands_update` to the same notification batch as
      // the end of a prompt turn — by the time it reaches the client,
      // `session/prompt`'s response may already have completed the
      // turn, so this must not depend on `activeTurn` still being set.
      final running = SessionStateMachine.startTurn(
        const AcpSession(id: _sessionId, cwd: '/workspace'),
        _pendingTurn,
      ).stateOrThrow;
      final completed = SessionStateMachine.completeTurn(
        running,
        stopReason: StopReason.endTurn,
      ).stateOrThrow;

      final result = SessionStateMachine.applyUpdate(
        completed,
        const SessionUpdate.availableCommandsUpdate(
          availableCommands: [
            AvailableCommand(name: 'deploy', description: 'Deploy the app'),
          ],
        ),
      );

      expect(result, isA<AppliedStateTransition<AcpSession>>());
      expect(result.stateOrThrow.availableCommands.map((c) => c.name), [
        'deploy',
      ]);
    });

    test('applies config_option_update even without an active turn', () {
      final result = SessionStateMachine.applyUpdate(
        const AcpSession(id: _sessionId, cwd: '/workspace'),
        const SessionUpdate.configOptionUpdate(
          configOptions: [
            SessionConfigOption.select(
              id: SessionConfigId('model'),
              name: 'Model',
              currentValue: SessionConfigValueId('gpt-5'),
              options: [
                SessionConfigSelectOption(
                  value: SessionConfigValueId('gpt-5'),
                  name: 'GPT-5',
                ),
              ],
            ),
          ],
        ),
      );

      expect(result, isA<AppliedStateTransition<AcpSession>>());
      expect(
        result.stateOrThrow.configOptions?.map((option) => option.id.value),
        ['model'],
      );
    });

    test('replaces the config option list on a later update', () {
      final session = const AcpSession(id: _sessionId, cwd: '/workspace');
      final first = SessionStateMachine.applyUpdate(
        session,
        const SessionUpdate.configOptionUpdate(
          configOptions: [
            SessionConfigOption.select(
              id: SessionConfigId('model'),
              name: 'Model',
              currentValue: SessionConfigValueId('gpt-5'),
              options: [
                SessionConfigSelectOption(
                  value: SessionConfigValueId('gpt-5'),
                  name: 'GPT-5',
                ),
              ],
            ),
          ],
        ),
      ).stateOrThrow;

      final second = SessionStateMachine.applyUpdate(
        first,
        const SessionUpdate.configOptionUpdate(
          configOptions: [
            SessionConfigOption.select(
              id: SessionConfigId('model'),
              name: 'Model',
              currentValue: SessionConfigValueId('gpt-4'),
              options: [
                SessionConfigSelectOption(
                  value: SessionConfigValueId('gpt-4'),
                  name: 'GPT-4',
                ),
              ],
            ),
          ],
        ),
      ).stateOrThrow;

      expect(second.configOptions?.map((option) => option.currentValue.value), [
        'gpt-4',
      ]);
    });

    test('still records config_option_update on the active turn while also '
        'applying it to the session', () {
      final running = SessionStateMachine.startTurn(
        const AcpSession(id: _sessionId, cwd: '/workspace'),
        _pendingTurn,
      ).stateOrThrow;

      final result = SessionStateMachine.applyUpdate(
        running,
        const SessionUpdate.configOptionUpdate(
          configOptions: [
            SessionConfigOption.select(
              id: SessionConfigId('model'),
              name: 'Model',
              currentValue: SessionConfigValueId('gpt-5'),
              options: [
                SessionConfigSelectOption(
                  value: SessionConfigValueId('gpt-5'),
                  name: 'GPT-5',
                ),
              ],
            ),
          ],
        ),
      ).stateOrThrow;

      expect(result.configOptions?.map((option) => option.id.value), ['model']);
      expect(result.turns.single.updates, hasLength(1));
    });

    test('keeps cancelled turn terminal when late update arrives', () {
      final running = SessionStateMachine.startTurn(
        const AcpSession(id: _sessionId, cwd: '/workspace'),
        _pendingTurn,
      );
      final cancelling = SessionStateMachine.cancelTurn(
        running.stateOrThrow,
      ).stateOrThrow;
      final cancelled = SessionStateMachine.completeTurn(
        cancelling,
        stopReason: StopReason.cancelled,
      ).stateOrThrow;
      final late = SessionStateMachine.applyUpdate(
        cancelled,
        const SessionUpdate.agentMessageChunk(
          content: ContentBlock.text(text: 'late'),
        ),
      );

      expect(late, isA<IgnoredStateTransition<AcpSession>>());
      expect(late.stateOrThrow.status, SessionLifecycleStatus.active);
      expect(late.stateOrThrow.turns.single.status, PromptTurnStatus.cancelled);
      expect(late.stateOrThrow.turns.single.updates, isEmpty);
    });
  });

  group('Prompt turn cancellation', () {
    AcpSession runningWithToolCalls() {
      var session = SessionStateMachine.startTurn(
        const AcpSession(id: _sessionId, cwd: '/workspace'),
        _pendingTurn,
      ).stateOrThrow;
      for (final toolCall in const [
        ToolCall(toolCallId: ToolCallId('pending'), title: 'Queued'),
        ToolCall(
          toolCallId: ToolCallId('running'),
          title: 'Run tests',
          kind: ToolKind.execute,
          status: ToolCallStatus.inProgress,
        ),
        ToolCall(
          toolCallId: ToolCallId('done'),
          title: 'Read file',
          kind: ToolKind.read,
          status: ToolCallStatus.completed,
        ),
        ToolCall(
          toolCallId: ToolCallId('broken'),
          title: 'Write file',
          kind: ToolKind.edit,
          status: ToolCallStatus.failed,
        ),
      ]) {
        session = SessionStateMachine.applyUpdate(
          session,
          SessionUpdate.toolCall(toolCall: toolCall),
        ).stateOrThrow;
      }
      return session;
    }

    AcpSession cancelling() =>
        SessionStateMachine.cancelTurn(runningWithToolCalls()).stateOrThrow;

    ToolCallRecord toolCall(AcpSession session, String id) =>
        session.turns.last.toolCalls[ToolCallId(id)]!;

    AcpSession update(AcpSession session, ToolCallUpdate update) =>
        SessionStateMachine.applyUpdate(
          session,
          SessionUpdate.toolCallUpdate(toolCallUpdate: update),
        ).stateOrThrow;

    test('keeps the turn active as cancelling until the prompt response', () {
      final session = cancelling();

      expect(session.status, SessionLifecycleStatus.cancellingTurn);
      expect(session.turns.single.status, PromptTurnStatus.cancelling);
      expect(session.turns.single.isTerminal, isFalse);
      expect(session.activeTurn?.id, _pendingTurn.id);
    });

    test('marks unfinished tool calls cancelled and leaves finished ones', () {
      final session = cancelling();

      for (final id in ['pending', 'running']) {
        expect(toolCall(session, id).status, ToolCallStatus.failed);
        expect(toolCall(session, id).cancelledByClient, isTrue);
      }
      expect(toolCall(session, 'done').status, ToolCallStatus.completed);
      expect(toolCall(session, 'done').cancelledByClient, isFalse);
      expect(toolCall(session, 'broken').status, ToolCallStatus.failed);
      expect(toolCall(session, 'broken').cancelledByClient, isFalse);
    });

    test('accepts updates of the cancelling turn', () {
      final result = SessionStateMachine.applyUpdate(
        cancelling(),
        const SessionUpdate.agentMessageChunk(
          content: ContentBlock.text(text: 'stopping'),
        ),
      );

      expect(result, isA<AppliedStateTransition<AcpSession>>());
      expect(
        result.stateOrThrow.turns.single.updates.last,
        isA<AgentMessageChunk>(),
      );
      expect(
        result.stateOrThrow.turns.single.status,
        PromptTurnStatus.cancelling,
      );
    });

    test('applies a late failed update and keeps the call cancelled', () {
      final session = update(
        cancelling(),
        const ToolCallUpdate(
          toolCallId: ToolCallId('running'),
          status: ToolCallStatus.failed,
          content: [ToolCallContent.terminal(terminalId: 'term-1')],
        ),
      );

      expect(toolCall(session, 'running').status, ToolCallStatus.failed);
      expect(toolCall(session, 'running').cancelledByClient, isTrue);
      expect(toolCall(session, 'running').content, hasLength(1));
    });

    test('does not return a cancelled call to work on a non-final status', () {
      final session = update(
        cancelling(),
        const ToolCallUpdate(
          toolCallId: ToolCallId('running'),
          status: ToolCallStatus.inProgress,
          rawOutput: {'partial': true},
        ),
      );

      expect(toolCall(session, 'running').status, ToolCallStatus.failed);
      expect(toolCall(session, 'running').cancelledByClient, isTrue);
      expect(toolCall(session, 'running').rawOutput, {'partial': true});
    });

    test('a completed update means the call finished before the cancel', () {
      final session = update(
        cancelling(),
        const ToolCallUpdate(
          toolCallId: ToolCallId('running'),
          status: ToolCallStatus.completed,
        ),
      );

      expect(toolCall(session, 'running').status, ToolCallStatus.completed);
      expect(toolCall(session, 'running').cancelledByClient, isFalse);
    });

    test('the prompt response settles the turn by its stop reason', () {
      final cancelled = SessionStateMachine.completeTurn(
        cancelling(),
        stopReason: StopReason.cancelled,
      ).stateOrThrow;
      final ended = SessionStateMachine.completeTurn(
        cancelling(),
        stopReason: StopReason.endTurn,
      ).stateOrThrow;

      expect(cancelled.status, SessionLifecycleStatus.active);
      expect(cancelled.turns.single.status, PromptTurnStatus.cancelled);
      expect(cancelled.activeTurn, isNull);
      expect(ended.turns.single.status, PromptTurnStatus.completed);
    });

    test('ignores updates after the prompt response', () {
      final cancelled = SessionStateMachine.completeTurn(
        cancelling(),
        stopReason: StopReason.cancelled,
      ).stateOrThrow;
      final late = SessionStateMachine.applyUpdate(
        cancelled,
        const SessionUpdate.toolCallUpdate(
          toolCallUpdate: ToolCallUpdate(
            toolCallId: ToolCallId('running'),
            status: ToolCallStatus.completed,
          ),
        ),
      );

      expect(late, isA<IgnoredStateTransition<AcpSession>>());
      expect(
        toolCall(late.stateOrThrow, 'running').status,
        ToolCallStatus.failed,
      );
    });

    test('rejects a new turn while the cancel is unanswered', () {
      final result = SessionStateMachine.startTurn(
        cancelling(),
        _secondPendingTurn,
      );

      expect(result, isA<RejectedStateTransition<AcpSession>>());
    });

    test('rejects approval requests while cancelling', () {
      final result = SessionStateMachine.requestApproval(
        cancelling(),
        _approval,
      );

      expect(result, isA<RejectedStateTransition<AcpSession>>());
    });

    test('a repeated cancel is ignored', () {
      final session = cancelling();
      final again = SessionStateMachine.cancelTurn(session);

      expect(again, isA<IgnoredStateTransition<AcpSession>>());
      expect(again.stateOrThrow, session);
    });

    test('a failed prompt response fails the cancelling turn', () {
      final failed = SessionStateMachine.failTurn(
        cancelling(),
        message: 'boom',
      ).stateOrThrow;

      expect(failed.turns.single.status, PromptTurnStatus.failed);
    });

    // Без этого повтор хода после ошибки невозможен (design D4 change
    // `add-connection-and-error-states`).
    test('a session whose turn failed accepts the next turn', () {
      final running = SessionStateMachine.startTurn(
        const AcpSession(id: _sessionId, cwd: '/workspace'),
        _pendingTurn,
      ).stateOrThrow;
      final failed = SessionStateMachine.failTurn(
        running,
        message: 'boom',
        failure: const PromptFailure.unknown(message: 'boom'),
      ).stateOrThrow;
      expect(failed.status, SessionLifecycleStatus.failed);
      expect(
        failed.turns.single.failure,
        const PromptFailure.unknown(message: 'boom'),
      );

      final next = SessionStateMachine.startTurn(
        failed,
        _secondPendingTurn,
      ).stateOrThrow;

      expect(next.status, SessionLifecycleStatus.runningTurn);
      expect(next.turns.map((turn) => turn.status), [
        PromptTurnStatus.failed,
        PromptTurnStatus.running,
      ]);
    });
  });

  // Незнакомый вид вызова и смена режима (change `tolerate-unknown-tool-kind`,
  // D5, D9; approval-safety «Риск вызова неизвестного вида и смены режима»).
  group('Risk of an unknown tool kind and mode switch', () {
    const callId = ToolCallId('tool-1');

    ToolCallRecord record(ToolKind kind, ApprovalRiskLevel risk) =>
        ToolCallRecord(id: callId, title: 'x', kind: kind, riskLevel: risk);

    test('switchMode without diff or terminal is unknown', () {
      expect(
        ApprovalPolicy.classifyToolCall(
          const ToolCall(
            toolCallId: callId,
            title: 'Ready for implementation',
            kind: ToolKind.switchMode,
          ),
        ),
        ApprovalRiskLevel.unknown,
      );
    });

    test('an update with an explicit other kind lifts a read record', () {
      expect(
        ApprovalPolicy.classifyToolCallUpdateWithin(
          record(ToolKind.read, ApprovalRiskLevel.readOnly),
          const ToolCallUpdate(toolCallId: callId, kind: ToolKind.other),
        ),
        ApprovalRiskLevel.unknown,
      );
    });

    test('an unrecognized kind (decoded as other) lifts a read record and '
        'a later explicit read does not lower it', () {
      final lifted = ApprovalPolicy.classifyToolCallUpdateWithin(
        record(ToolKind.read, ApprovalRiskLevel.readOnly),
        const ToolCallUpdate(toolCallId: callId, kind: ToolKind.other),
      );
      expect(lifted, ApprovalRiskLevel.unknown);
      expect(
        ApprovalPolicy.classifyToolCallUpdateWithin(
          record(ToolKind.read, lifted),
          const ToolCallUpdate(toolCallId: callId, kind: ToolKind.read),
        ),
        ApprovalRiskLevel.unknown,
      );
    });

    test('an execute record stays shell under other or switchMode', () {
      for (final kind in [ToolKind.other, ToolKind.switchMode]) {
        expect(
          ApprovalPolicy.classifyToolCallUpdateWithin(
            record(ToolKind.execute, ApprovalRiskLevel.shell),
            ToolCallUpdate(toolCallId: callId, kind: kind),
          ),
          ApprovalRiskLevel.shell,
          reason: '$kind',
        );
      }
    });

    test('without a record an other kind is unknown', () {
      expect(
        ApprovalPolicy.classifyToolCallUpdateWithin(
          null,
          const ToolCallUpdate(toolCallId: callId, kind: ToolKind.other),
        ),
        ApprovalRiskLevel.unknown,
      );
    });
  });

  // Признак `toolKindUnrecognized` управляет только видом для отображения;
  // нижняя граница риска следует из `kind: other` в DTO (D9).
  group('toolKindUnrecognized (D9)', () {
    const callId = ToolCallId('call-1');
    const readCall = SessionUpdate.toolCall(
      toolCall: ToolCall(
        toolCallId: callId,
        title: 'Read a.txt',
        kind: ToolKind.read,
      ),
    );
    const otherUpdate = SessionUpdate.toolCallUpdate(
      toolCallUpdate: ToolCallUpdate(
        toolCallId: callId,
        kind: ToolKind.other,
        status: ToolCallStatus.inProgress,
      ),
    );

    AcpSession running() => SessionStateMachine.startTurn(
      const AcpSession(id: _sessionId, cwd: '/workspace'),
      _pendingTurn,
    ).stateOrThrow;

    ToolCallRecord? recordOf(AcpSession session) =>
        session.turns.last.toolCalls[callId];

    test('a flagged update keeps the kind of the record, risk is unknown', () {
      final withRead = SessionStateMachine.applyUpdate(
        running(),
        readCall,
      ).stateOrThrow;
      final updated = SessionStateMachine.applyUpdate(
        withRead,
        otherUpdate,
        toolKindUnrecognized: true,
      ).stateOrThrow;

      expect(recordOf(updated)?.kind, ToolKind.read);
      expect(recordOf(updated)?.riskLevel, ApprovalRiskLevel.unknown);
    });

    test('an unflagged other update overwrites the kind', () {
      final withRead = SessionStateMachine.applyUpdate(
        running(),
        readCall,
      ).stateOrThrow;
      final updated = SessionStateMachine.applyUpdate(
        withRead,
        otherUpdate,
      ).stateOrThrow;

      expect(recordOf(updated)?.kind, ToolKind.other);
      expect(recordOf(updated)?.riskLevel, ApprovalRiskLevel.unknown);
    });

    test('a flagged update without a record gives kind other', () {
      final updated = SessionStateMachine.applyUpdate(
        running(),
        otherUpdate,
        toolKindUnrecognized: true,
      ).stateOrThrow;

      expect(recordOf(updated)?.kind, ToolKind.other);
    });

    test('replayHistory honours toolKindUnrecognizedAt', () {
      var next = 0;
      final replayed = SessionStateMachine.replayHistory(
        const AcpSession(id: _sessionId, cwd: '/workspace'),
        const [readCall, otherUpdate],
        nextTurnId: () => PromptTurnId('replay-${next++}'),
        toolKindUnrecognizedAt: const {1},
      );

      expect(recordOf(replayed)?.kind, ToolKind.read);
      expect(recordOf(replayed)?.riskLevel, ApprovalRiskLevel.unknown);
    });

    test('a repeated flagged update is a duplicate and keeps unknown risk', () {
      final withRead = SessionStateMachine.applyUpdate(
        running(),
        readCall,
      ).stateOrThrow;
      final first = SessionStateMachine.applyUpdate(
        withRead,
        otherUpdate,
        toolKindUnrecognized: true,
      ).stateOrThrow;
      final second = SessionStateMachine.applyUpdate(
        first,
        otherUpdate,
        toolKindUnrecognized: true,
      );

      expect(second, isA<IgnoredStateTransition<AcpSession>>());
      expect(
        recordOf(second.stateOrThrow)?.riskLevel,
        ApprovalRiskLevel.unknown,
      );
      expect(recordOf(second.stateOrThrow)?.kind, ToolKind.read);
    });
  });

  // Слияние кадров и `ToolCallRecord.outcome` (D41 п. 1; spec acp-client-kit
  // «Отмена по признаку агента»): признак ставится кадром, не стирается
  // кадром без него и снимается итоговым `completed`.
  group('outcome of a tool call record (D41)', () {
    const callId = ToolCallId('call-1');
    Map<String, Object?> meta(String outcome) => {
      'codelab': {'outcome': outcome},
    };
    SessionUpdate call({ToolCallStatus? status, Map<String, Object?>? m}) =>
        SessionUpdate.toolCall(
          toolCall: ToolCall(
            toolCallId: callId,
            title: 'Run',
            status: status ?? ToolCallStatus.inProgress,
            meta: m,
          ),
        );
    SessionUpdate upd({ToolCallStatus? status, Map<String, Object?>? m}) =>
        SessionUpdate.toolCallUpdate(
          toolCallUpdate: ToolCallUpdate(
            toolCallId: callId,
            status: status,
            meta: m,
          ),
        );

    AcpSession apply(List<SessionUpdate> updates) {
      var session = SessionStateMachine.startTurn(
        const AcpSession(id: _sessionId, cwd: '/workspace'),
        _pendingTurn,
      ).stateOrThrow;
      for (final u in updates) {
        session = SessionStateMachine.applyUpdate(session, u).stateOrThrow;
      }
      return session;
    }

    ToolCallRecord? recordOf(AcpSession s) => s.turns.last.toolCalls[callId];

    test('tool_call_update sets the outcome', () {
      final s = apply([
        call(),
        upd(status: ToolCallStatus.failed, m: meta('cancelled')),
      ]);
      expect(recordOf(s)?.outcome, 'cancelled');
    });

    test('a later frame without the sign keeps the outcome', () {
      final s = apply([
        call(),
        upd(status: ToolCallStatus.failed, m: meta('cancelled')),
        upd(status: ToolCallStatus.failed),
      ]);
      expect(recordOf(s)?.outcome, 'cancelled');
    });

    test('completed clears the outcome', () {
      final s = apply([
        call(),
        upd(status: ToolCallStatus.failed, m: meta('cancelled')),
        upd(status: ToolCallStatus.completed),
      ]);
      expect(recordOf(s)?.outcome, isNull);
    });

    test('a repeated tool_call keeps the outcome and completed clears it', () {
      final kept = apply([
        call(),
        upd(status: ToolCallStatus.failed, m: meta('rejected')),
        call(status: ToolCallStatus.failed),
      ]);
      expect(recordOf(kept)?.outcome, 'rejected');

      final cleared = apply([
        call(),
        upd(status: ToolCallStatus.failed, m: meta('rejected')),
        call(status: ToolCallStatus.completed),
      ]);
      expect(recordOf(cleared)?.outcome, isNull);
    });

    test('a repeated tool_call with the sign sets the outcome', () {
      final s = apply([
        call(),
        call(status: ToolCallStatus.failed, m: meta('interrupted')),
      ]);
      expect(recordOf(s)?.outcome, 'interrupted');
    });
  });
}

const _sessionId = SessionId('session-1');

const _pendingTurn = PromptTurn(
  id: PromptTurnId('turn-1'),
  sessionId: _sessionId,
  prompt: [ContentBlock.text(text: 'hello')],
);

const _secondPendingTurn = PromptTurn(
  id: PromptTurnId('turn-2'),
  sessionId: _sessionId,
  prompt: [ContentBlock.text(text: 'again')],
);

const _approval = ApprovalRequest(
  id: ApprovalRequestId('approval-1'),
  sessionId: _sessionId,
  turnId: PromptTurnId('turn-1'),
  toolCall: ToolCallRecord(
    id: ToolCallId('tool-1'),
    title: 'Run command',
    kind: ToolKind.execute,
    riskLevel: ApprovalRiskLevel.shell,
  ),
  options: [
    PermissionOption(
      optionId: PermissionOptionId('allow-once'),
      name: 'Allow once',
      kind: PermissionOptionKind.allowOnce,
    ),
  ],
);

const _secondApproval = ApprovalRequest(
  id: ApprovalRequestId('approval-2'),
  sessionId: _sessionId,
  turnId: PromptTurnId('turn-1'),
  toolCall: ToolCallRecord(
    id: ToolCallId('tool-2'),
    title: 'Write file',
    kind: ToolKind.edit,
    riskLevel: ApprovalRiskLevel.localWrite,
  ),
  options: [
    PermissionOption(
      optionId: PermissionOptionId('deny'),
      name: 'Deny',
      kind: PermissionOptionKind.rejectOnce,
    ),
  ],
);

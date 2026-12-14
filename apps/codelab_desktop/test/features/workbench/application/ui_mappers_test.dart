// Тесты мапперов представлений kit в модели `codelab_ui` (tasks 7.1, design D10
// change `extract-acp-client-kit`): значения совпадают с теми, что
// `CodeLabShellCubit` строил до разделения на Cubit-ы.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:codelab_desktop/features/workbench/application/ui_mappers.dart';
import 'package:codelab_desktop/l10n/app_localizations_en.dart';
import 'package:codelab_ui/codelab_ui.dart';
import 'package:fluent_ui/fluent_ui.dart' show FluentIcons;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/transcript_rows.dart';

const _allowOnce = PermissionOption(
  optionId: PermissionOptionId('allow-once'),
  name: 'Allow once',
  kind: PermissionOptionKind.allowOnce,
);
const _rejectOnce = PermissionOption(
  optionId: PermissionOptionId('reject-once'),
  name: 'Reject',
  kind: PermissionOptionKind.rejectOnce,
);

// Три варианта, которые агент присылает для смены режима (switch_mode).
const _autoAccept = PermissionOption(
  optionId: PermissionOptionId('auto-accept'),
  name: 'Yes, and auto-accept all actions',
  kind: PermissionOptionKind.allowAlways,
);
const _manualAccept = PermissionOption(
  optionId: PermissionOptionId('manual-accept'),
  name: 'Yes, and manually accept actions',
  kind: PermissionOptionKind.allowOnce,
);
const _stay = PermissionOption(
  optionId: PermissionOptionId('stay'),
  name: 'No, stay in architect mode',
  kind: PermissionOptionKind.rejectOnce,
);

/// Строка ленты для вызова заданного вида с запросом разрешения и риском
/// `unknown` (change `tolerate-unknown-tool-kind`, D5).
CodeLabToolCallRow _rowOf(ToolKind kind, String title) {
  final rows = transcriptRowsOf(
    [
      TranscriptItem.toolCall(
        id: 't1/tool-call-1',
        toolCallId: const ToolCallId('call-1'),
        title: title,
        details: ToolCallView(kind: kind, status: ToolCallStatusView.queued),
        approval: const PendingApprovalView(
          approvalId: ApprovalRequestId('permission-1'),
          sessionId: SessionId('session-1'),
          risk: ApprovalRiskLevel.unknown,
          options: [_autoAccept, _manualAccept, _stay],
          focused: true,
        ),
      ),
    ],
    cwd: '/work',
    approvalsEnabled: true,
    onApprovalSelected: (_, _) {},
    l10n: AppLocalizationsEn(),
  );
  return rows.single as CodeLabToolCallRow;
}

void main() {
  test('connection views map to the connection status badge', () {
    expect(
      [
        const ConnectionView.disconnected(),
        const ConnectionView.connecting(),
        const ConnectionView.reconnecting(attempt: 1),
        const ConnectionView.connected(),
        ConnectionView.failed(
          reason: ConnectionFailureReason.values.first,
          message: 'boom',
        ),
      ].map(connectionStatusOf),
      [
        CodeLabConnectionStatus.disconnected,
        CodeLabConnectionStatus.connecting,
        CodeLabConnectionStatus.reconnecting,
        CodeLabConnectionStatus.connected,
        CodeLabConnectionStatus.failed,
      ],
    );
  });

  group('sessionListItemOf', () {
    test('an untitled session without prompts is "New session", not its '
        'id', () {
      final item = sessionListItemOf(
        const AcpSession(id: SessionId('session-1'), cwd: '/work'),
        l10n: AppLocalizationsEn(),
      );

      expect(item.id, 'session-1');
      expect(item.title, 'New session');
      expect(item.subtitle, '/work');
      expect(item.updatedLabel, 'Active');
      expect(item.status, CodeLabSessionStatus.idle);
    });

    test('an untitled session is named by its first prompt, collapsed to one '
        'line and shortened', () {
      AcpSession withPrompt(String text) => AcpSession(
        id: const SessionId('s'),
        cwd: '/work',
        turns: [
          PromptTurn(
            id: const PromptTurnId('t1'),
            sessionId: const SessionId('s'),
            prompt: [ContentBlock.text(text: text)],
          ),
        ],
      );

      expect(
        sessionListItemOf(
          withPrompt('  Fix the\n failing   tests '),
          l10n: AppLocalizationsEn(),
        ).title,
        'Fix the failing tests',
      );
      final long = sessionListItemOf(
        withPrompt('a' * 80),
        l10n: AppLocalizationsEn(),
      ).title;
      expect(long, '${'a' * 60}…');
    });

    test('a title is trimmed; lifecycle maps to the sidebar badge', () {
      CodeLabSessionListItem of(SessionLifecycleStatus status) =>
          sessionListItemOf(
            AcpSession(
              id: const SessionId('s'),
              cwd: '/work',
              title: '  Fix tests  ',
              status: status,
            ),
            l10n: AppLocalizationsEn(),
          );

      expect(of(SessionLifecycleStatus.active).title, 'Fix tests');
      expect(
        SessionLifecycleStatus.values.map((status) => of(status).status),
        SessionLifecycleStatus.values.map(
          (status) => switch (status) {
            SessionLifecycleStatus.idle ||
            SessionLifecycleStatus.active => CodeLabSessionStatus.idle,
            SessionLifecycleStatus.runningTurn ||
            SessionLifecycleStatus.cancellingTurn =>
              CodeLabSessionStatus.running,
            SessionLifecycleStatus.awaitingApproval =>
              CodeLabSessionStatus.awaitingApproval,
            SessionLifecycleStatus.failed => CodeLabSessionStatus.failed,
          },
        ),
      );
    });
  });

  test('an agent session that is not open is a not loaded row', () {
    final row = sessionListItemOfSummary(
      SessionSummaryView(
        id: const SessionId('s-old'),
        cwd: '/work',
        status: SessionStatusView.notLoaded,
        title: '  Fix tests  ',
        updatedAt: DateTime(2026, 10, 26, 9, 5),
      ),
      l10n: AppLocalizationsEn(),
    );

    expect(row.id, 's-old');
    expect(row.title, 'Fix tests');
    expect(row.status, CodeLabSessionStatus.notLoaded);
    expect(row.subtitle, '/work');
    expect(row.updatedLabel, 'Updated 2026-10-26 09:05');
    expect(
      sessionListItemOfSummary(
        const SessionSummaryView(
          id: SessionId('s-x'),
          cwd: '/work',
          status: SessionStatusView.notLoaded,
        ),
        l10n: AppLocalizationsEn(),
      ).title,
      'Session s-x',
    );
  });

  group('transcriptRowsOf', () {
    test('items get positional ids and their own row kinds', () {
      final rows = transcriptRowsOf(
        const [
          TranscriptItem.user(id: 't1/user', text: 'hello'),
          TranscriptItem.agentText(id: 't1/text-0', text: 'hi'),
          TranscriptItem.thought(id: 't1/thought-0', text: 'thinking'),
          TranscriptItem.notice(
            id: 't1/notice',
            kind: NoticeKind.emptyTurn,
            text: 'Completed with stopReason end_turn',
          ),
          TranscriptItem.notice(
            id: 't2/notice',
            kind: NoticeKind.error,
            text: 'Failed to send prompt: agent crashed',
          ),
          TranscriptItem.toolCall(
            id: 't3/tool-call-1',
            toolCallId: ToolCallId('call-1'),
            title: 'Run tests',
            details: ToolCallView(
              kind: ToolKind.execute,
              status: ToolCallStatusView.running,
              command: 'dart test',
              rawInput: {'command': 'dart test'},
            ),
          ),
        ],
        cwd: '/work',
        approvalsEnabled: true,
        onApprovalSelected: (_, _) {},
        l10n: AppLocalizationsEn(),
      );

      expect(rows.map((row) => row.id), [
        'prompt-1',
        'agent-2',
        'thought-3',
        'notice-4',
        'prompt-error-5',
        'tool-6',
      ]);
      expect(rows.map((row) => row.kind), [
        'user',
        'agent',
        'thought',
        'notice',
        'notice',
        'tool',
      ]);
      final error = rows[4] as CodeLabNoticeRow;
      expect(error.severity, CodeLabNoticeSeverity.error);
      expect(error.title, 'The agent could not complete the turn');
      expect(error.body, 'Failed to send prompt: agent crashed');
      expect(
        (rows[3] as CodeLabNoticeRow).severity,
        CodeLabNoticeSeverity.info,
      );
      final tool = rows.last as CodeLabToolCallRow;
      expect(tool.label, 'Run');
      expect(tool.detail, 'dart test');
      expect(tool.status, CodeLabToolCallStatus.running);
    });

    // unify-client-host-paths, задача 2.1: «Место вызова Windows в детали
    // строки» — деталь относительна cwd в стиле Windows.
    test('read with Windows path shows detail relative to cwd', () {
      final rows = transcriptRowsOf(
        const [
          TranscriptItem.toolCall(
            id: 't1/tool-call-1',
            toolCallId: ToolCallId('call-1'),
            title: 'Read',
            details: ToolCallView(
              kind: ToolKind.read,
              status: ToolCallStatusView.succeeded,
              rawInput: {'path': r'C:\proj\src\a.dart'},
            ),
          ),
        ],
        cwd: r'C:\proj',
        approvalsEnabled: true,
        onApprovalSelected: (_, _) {},
        l10n: AppLocalizationsEn(),
      );

      expect((rows.single as CodeLabToolCallRow).detail, r'src\a.dart');
    });

    // unify-client-host-paths: путь приходит только в `ToolCallView.paths`
    // (локации вызова), без `rawInput` — деталь всё равно относительна cwd.
    test('Windows path from ToolCallView.paths gives relative detail', () {
      final rows = transcriptRowsOf(
        const [
          TranscriptItem.toolCall(
            id: 't1/tool-call-1',
            toolCallId: ToolCallId('call-1'),
            title: 'Read',
            details: ToolCallView(
              kind: ToolKind.read,
              status: ToolCallStatusView.succeeded,
              paths: [r'C:\proj\src\a.dart'],
            ),
          ),
        ],
        cwd: r'C:\proj',
        approvalsEnabled: true,
        onApprovalSelected: (_, _) {},
        l10n: AppLocalizationsEn(),
      );

      expect((rows.single as CodeLabToolCallRow).detail, r'src\a.dart');
    });

    test('only the last thought of a running turn is streaming', () {
      List<CodeLabTranscriptRow> rows({
        required bool isRunning,
        bool last = true,
      }) => transcriptRowsOf(
        [
          const TranscriptItem.thought(id: 't1/thought-0', text: 'hm'),
          if (!last)
            const TranscriptItem.agentText(id: 't1/text-1', text: 'ok'),
        ],
        cwd: '/work',
        isRunning: isRunning,
        approvalsEnabled: true,
        onApprovalSelected: (_, _) {},
        l10n: AppLocalizationsEn(),
      );

      expect(
        (rows(isRunning: true).first as CodeLabThoughtRow).streaming,
        isTrue,
      );
      expect(
        (rows(isRunning: true, last: false).first as CodeLabThoughtRow)
            .streaming,
        isFalse,
      );
      expect(
        (rows(isRunning: false).first as CodeLabThoughtRow).streaming,
        isFalse,
      );
    });

    // Задача 6.1c-3 change `add-provider-setup-ui` (Q32; design.md D27):
    // неизвестный уровень риска клиента — тег «Unknown risk» в ленте.
    test('an unknown risk level maps to the unknown tag, not to read-only', () {
      const pending = PendingApprovalView(
        approvalId: ApprovalRequestId('permission-1'),
        sessionId: SessionId('session-1'),
        risk: ApprovalRiskLevel.unknown,
        options: [_allowOnce, _rejectOnce],
        focused: true,
      );

      final entries = transcriptRowsOf(
        const [
          TranscriptItem.toolCall(
            id: 't1/tool-call-1',
            toolCallId: ToolCallId('call-1'),
            title: 'Query',
            details: ToolCallView(
              kind: ToolKind.other,
              status: ToolCallStatusView.queued,
            ),
            approval: pending,
          ),
        ],
        cwd: '/work',
        approvalsEnabled: true,
        onApprovalSelected: (_, _) {},
        l10n: AppLocalizationsEn(),
      );

      final approval =
          entries.single.approval! as CodeLabTranscriptApprovalPending;
      expect(approval.risk, CodeLabApprovalRisk.unknown);
    });

    // Задача 6.1d-2 (Q33; D27): заметка исхода хода — строка ленты по образцу
    // `emptyTurn`, информационная.
    test('a turn-stopped notice becomes an info notice row', () {
      final rows = transcriptRowsOf(
        const [
          TranscriptItem.notice(
            id: 't1/stopped',
            kind: NoticeKind.turnStopped,
            text: 'The model reached its token limit, so the turn ended.',
          ),
        ],
        cwd: '/work',
        approvalsEnabled: true,
        onApprovalSelected: (_, _) {},
        l10n: AppLocalizationsEn(),
      );

      final notice = rows.single as CodeLabNoticeRow;
      expect(rows.single.kind, 'notice');
      expect(notice.id, 'notice-1');
      expect(notice.severity, CodeLabNoticeSeverity.info);
      expect(
        notice.body,
        'The model reached its token limit, so the turn ended.',
      );
    });

    test('a pending approval is interactive and answers through the '
        'callback with its own identity', () {
      const pending = PendingApprovalView(
        approvalId: ApprovalRequestId('permission-1'),
        sessionId: SessionId('session-1'),
        risk: ApprovalRiskLevel.shell,
        command: 'rm -rf build',
        rawInput: {'command': 'rm -rf build', 'api_key': 'sk-123'},
        options: [_allowOnce, _rejectOnce],
        focused: true,
      );
      final chosen = <(ApprovalRequestId, SessionId, String)>[];

      final entries = transcriptRowsOf(
        const [
          TranscriptItem.toolCall(
            id: 't1/tool-call-1',
            toolCallId: ToolCallId('call-1'),
            title: 'Clean',
            details: ToolCallView(
              kind: ToolKind.execute,
              status: ToolCallStatusView.queued,
            ),
            approval: pending,
          ),
        ],
        cwd: '/work',
        approvalsEnabled: false,
        onApprovalSelected: (approval, optionId) =>
            chosen.add((approval.approvalId, approval.sessionId, optionId)),
        l10n: AppLocalizationsEn(),
      );

      final approval =
          entries.single.approval! as CodeLabTranscriptApprovalPending;
      expect(approval.risk, CodeLabApprovalRisk.shell);
      expect(approval.command, 'rm -rf build');
      expect(approval.rawInput, contains('rm -rf build'));
      expect(approval.rawInput, isNot(contains('sk-123')));
      expect(approval.enabled, isFalse);
      expect(approval.shortcutsEnabled, isTrue);
      expect(approval.options.map((option) => option.id), [
        'allow-once',
        'reject-once',
      ]);
      expect(approval.options.map((option) => option.kind), [
        CodeLabApprovalOptionKind.allowOnce,
        CodeLabApprovalOptionKind.rejectOnce,
      ]);
      expect(approval.options.map((option) => option.tone), [
        CodeLabTone.success,
        CodeLabTone.danger,
      ]);

      approval.onOptionSelected('reject-once');
      expect(chosen, [
        (
          const ApprovalRequestId('permission-1'),
          const SessionId('session-1'),
          'reject-once',
        ),
      ]);
    });

    test('a detached session is a warning, a new session a neutral note', () {
      final rows = transcriptRowsOf(
        const [
          TranscriptItem.notice(
            id: 's/detached',
            kind: NoticeKind.detached,
            text: 'The agent cannot restore sessions after reconnecting.',
          ),
          TranscriptItem.notice(
            id: 's/reconnected',
            kind: NoticeKind.reconnected,
            text:
                'The agent cannot restore sessions; a new session was started.',
          ),
        ],
        cwd: '/work',
        approvalsEnabled: true,
        onApprovalSelected: (_, _) {},
        l10n: AppLocalizationsEn(),
      ).cast<CodeLabNoticeRow>();

      expect(rows.map((row) => row.id), [
        'session-notice-1',
        'session-notice-2',
      ]);
      expect(rows.map((row) => row.severity), [
        CodeLabNoticeSeverity.warning,
        CodeLabNoticeSeverity.info,
      ]);
      expect(
        rows.first.body,
        'The agent cannot restore sessions after reconnecting.',
      );
    });

    // Ответ агента — одна строка с текстом как есть; разбор markdown и
    // огороженного блока делает `codelab_ui` (change `add-desktop-markdown`,
    // D3, D11). Маппер `unfenceSingleBlock` не вызывает: функция остаётся
    // только у панели «Agent status» (SETUP-11).
    group('agent reply is one row with the text as is (D3, D11)', () {
      List<CodeLabTranscriptRow> rowsOf(
        String text, {
        bool isRunning = false,
        List<TranscriptItem> before = const [],
      }) => transcriptRowsOf(
        [...before, TranscriptItem.agentText(id: 'a1', text: text)],
        cwd: '/work',
        approvalsEnabled: true,
        onApprovalSelected: (_, _) {},
        isRunning: isRunning,
        l10n: AppLocalizationsEn(),
      );

      test('a /mcp list reply keeps its text and fences for the kit '
          '(scenario «Ответ /mcp list в ленте»)', () {
        const text = '```text\nMCP servers (1)\n  a  ok\n```';
        final row = rowsOf(text).single as CodeLabAgentTextRow;

        expect(row.id, 'agent-1');
        expect(row.text, text);
        expect(row.streaming, isFalse);
      });

      test('prose around a fenced block and two blocks stay one row with '
          'the original text (scenario «Текст вокруг блока»)', () {
        const around = 'Here:\n\n```text\nbody\n```\n\nDone.';
        const two = '```text\na\n```\n\n```text\nb\n```';

        expect((rowsOf(around).single as CodeLabAgentTextRow).text, around);
        expect((rowsOf(two).single as CodeLabAgentTextRow).text, two);
      });

      test('an opening fence of a running turn stays in the text and the '
          'row is streaming (scenario «Открывающая строка во время хода»)', () {
        const text = '```text\nMCP servers (1)';
        final row = rowsOf(text, isRunning: true).single as CodeLabAgentTextRow;

        expect(row.text, text);
        expect(row.streaming, isTrue);
      });

      test('prose stays as is', () {
        final row = rowsOf('Hello there.').single as CodeLabAgentTextRow;

        expect(row.text, 'Hello there.');
        expect(row.streaming, isFalse);
      });

      test('only the last item of a running turn is streaming', () {
        final rows = transcriptRowsOf(
          const [
            TranscriptItem.user(id: 'u1', text: 'go'),
            TranscriptItem.agentText(id: 'a1', text: 'first'),
            TranscriptItem.toolCall(
              id: 't1/tool-call-1',
              toolCallId: ToolCallId('call-1'),
              title: 'Read',
              details: ToolCallView(
                kind: ToolKind.read,
                status: ToolCallStatusView.succeeded,
              ),
            ),
            TranscriptItem.agentText(id: 'a2', text: 'second'),
          ],
          cwd: '/work',
          approvalsEnabled: true,
          onApprovalSelected: (_, _) {},
          isRunning: true,
          l10n: AppLocalizationsEn(),
        );

        final replies = rows.whereType<CodeLabAgentTextRow>().toList();
        expect(replies.map((row) => row.id), ['agent-2', 'agent-4']);
        expect(replies.map((row) => row.streaming), [false, true]);
      });

      test('after the turn ends the last reply stops streaming', () {
        final row = rowsOf('answer').single as CodeLabAgentTextRow;

        expect(row.streaming, isFalse);
      });
    });

    group('one tag for a cancelled call (6.1j-2)', () {
      CodeLabToolCallRow rowOf(
        ToolCallStatusView status,
        ApprovalStateView? approval,
      ) =>
          transcriptRowsOf(
                [
                  TranscriptItem.toolCall(
                    id: 't1/tool-call-1',
                    toolCallId: const ToolCallId('call-1'),
                    title: 'Clean',
                    details: ToolCallView(
                      kind: ToolKind.execute,
                      status: status,
                    ),
                    approval: approval,
                  ),
                ],
                cwd: '/work',
                approvalsEnabled: true,
                onApprovalSelected: (_, _) {},
                l10n: AppLocalizationsEn(),
              ).single
              as CodeLabToolCallRow;

      ResolvedApprovalView resolved(ApprovalOutcomeView outcome) =>
          ResolvedApprovalView(
            label: outcome.name,
            outcome: outcome,
            agentLabel: outcome.name,
          );

      test('a cancelled approval on a cancelled call has no outcome tag', () {
        final row = rowOf(
          ToolCallStatusView.cancelled,
          resolved(ApprovalOutcomeView.cancelled),
        );

        expect(row.status, CodeLabToolCallStatus.cancelled);
        expect(row.approval, isNull);
      });

      test('allowed, rejected and unknown outcomes keep their tag', () {
        for (final outcome in [
          ApprovalOutcomeView.allowed,
          ApprovalOutcomeView.rejected,
          ApprovalOutcomeView.unknown,
        ]) {
          final row = rowOf(ToolCallStatusView.cancelled, resolved(outcome));

          expect(
            (row.approval! as CodeLabTranscriptApprovalResolved).label,
            outcome.name,
            reason: outcome.name,
          );
        }
      });

      test('a cancelled approval with a late completed call keeps both', () {
        final row = rowOf(
          ToolCallStatusView.succeeded,
          resolved(ApprovalOutcomeView.cancelled),
        );

        expect(row.status, CodeLabToolCallStatus.succeeded);
        expect(
          (row.approval! as CodeLabTranscriptApprovalResolved).outcome,
          CodeLabApprovalOutcome.cancelled,
        );
      });
    });

    test('a resolved approval is a compact label', () {
      final entries = transcriptRowsOf(
        const [
          TranscriptItem.toolCall(
            id: 't1/tool-call-1',
            toolCallId: ToolCallId('call-1'),
            title: 'Clean',
            approval: ResolvedApprovalView(
              label: 'Allowed once',
              outcome: ApprovalOutcomeView.allowed,
              agentLabel: 'Allowed once',
            ),
          ),
        ],
        cwd: '/work',
        approvalsEnabled: true,
        onApprovalSelected: (_, _) {},
        l10n: AppLocalizationsEn(),
      );

      final resolved =
          entries.single.approval! as CodeLabTranscriptApprovalResolved;
      expect(resolved.label, 'Allowed once');
      expect(resolved.outcome, CodeLabApprovalOutcome.allowed);
    });

    test('a cancelled approval keeps its cancelled outcome', () {
      final entries = transcriptRowsOf(
        const [
          TranscriptItem.toolCall(
            id: 't1/tool-call-1',
            toolCallId: ToolCallId('call-1'),
            title: 'Clean',
            approval: ResolvedApprovalView(
              label: 'Cancelled',
              outcome: ApprovalOutcomeView.cancelled,
            ),
          ),
        ],
        cwd: '/work',
        approvalsEnabled: true,
        onApprovalSelected: (_, _) {},
        l10n: AppLocalizationsEn(),
      );

      expect(
        (entries.single.approval! as CodeLabTranscriptApprovalResolved).outcome,
        CodeLabApprovalOutcome.cancelled,
      );
    });
  });

  test('config options keep their ids, names and values', () {
    final options = configOptionsOf(const [
      ConfigOptionView(
        id: 'model',
        name: 'Model',
        description: 'Which model answers',
        currentValue: 'gpt-5',
        values: [
          ConfigOptionValueView(value: 'gpt-5', name: 'GPT-5'),
          ConfigOptionValueView(
            value: 'gpt-4',
            name: 'GPT-4',
            description: 'Older',
          ),
        ],
      ),
    ]);

    expect(options, const [
      CodeLabConfigOption(
        id: 'model',
        name: 'Model',
        description: 'Which model answers',
        currentValue: 'gpt-5',
        values: [
          CodeLabConfigOptionValue(value: 'gpt-5', name: 'GPT-5'),
          CodeLabConfigOptionValue(
            value: 'gpt-4',
            name: 'GPT-4',
            description: 'Older',
          ),
        ],
      ),
    ]);
  });

  test('agent commands become agent palette actions', () {
    expect(
      agentCommandsOf(const [
        AgentCommandView(
          name: 'plan',
          description: 'Plan first',
          hint: 'what to plan',
        ),
      ]),
      const [
        CodeLabCommandAction(
          id: 'agent-plan',
          label: 'plan',
          slashCommand: '/plan',
          description: 'Plan first',
          icon: FluentIcons.robot,
          source: CodeLabCommandSource.agent,
          hint: 'what to plan',
        ),
      ],
    );
  });

  // Вызов смены режима и вызова без известного вида в ленте (задача 1.10
  // change `tolerate-unknown-tool-kind`; agent-workbench-ui «Вызов смены режима
  // и неизвестного вида в ленте»; design.md D5, D7).
  group('transcriptRowsOf switch_mode and other calls', () {
    test('a switch_mode call reads "Mode <title>" with the unknown-risk tag '
        'and the three agent options', () {
      final row = _rowOf(ToolKind.switchMode, 'Ready for implementation');

      expect(row.label, 'Mode');
      expect(row.detail, 'Ready for implementation');
      final approval = row.approval! as CodeLabTranscriptApprovalPending;
      expect(approval.risk, CodeLabApprovalRisk.unknown);
      expect(approval.options.map((option) => option.id), [
        'auto-accept',
        'manual-accept',
        'stay',
      ]);
      expect(row.text, isNot(contains('switch_mode')));
    });

    test('an other call shows its title and the unknown-risk tag', () {
      final row = _rowOf(ToolKind.other, 'Plan sync');

      expect(row.label, 'Plan sync');
      expect(
        (row.approval! as CodeLabTranscriptApprovalPending).risk,
        CodeLabApprovalRisk.unknown,
      );
      expect(row.text, isNot(contains('future_kind')));
    });
  });

  group('planEntriesOf', () {
    test('an empty plan is null', () {
      expect(planEntriesOf(const []), isNull);
    });

    test('entries keep their order, status and priority', () {
      final plan = planEntriesOf(const [
        PlanEntryView(
          content: 'write tests',
          status: PlanEntryStatus.inProgress,
          priority: PlanEntryPriority.high,
        ),
        PlanEntryView(
          content: 'ship',
          status: PlanEntryStatus.completed,
          priority: PlanEntryPriority.medium,
        ),
      ])!;

      expect(plan.map((entry) => entry.content), ['write tests', 'ship']);
      expect(plan.map((entry) => entry.status), [
        CodeLabPlanEntryStatus.inProgress,
        CodeLabPlanEntryStatus.completed,
      ]);
      expect(plan.map((entry) => entry.priority), [
        CodeLabPlanEntryPriority.high,
        CodeLabPlanEntryPriority.medium,
      ]);
    });
  });

  group('task list (add-subagents-and-tasks, 1.8)', () {
    test('plan entries carry task id, owner label and open blockers', () {
      final plan = planEntriesOf(const [
        PlanEntryView(
          content: 'Check callers',
          status: PlanEntryStatus.inProgress,
          priority: PlanEntryPriority.medium,
          taskId: '2',
          owner: 'sub_a1',
          ownerLabel: 'explore',
          blockedBy: ['1'],
          openBlockers: ['1'],
        ),
        PlanEntryView(
          content: 'Third party',
          status: PlanEntryStatus.pending,
          priority: PlanEntryPriority.low,
        ),
      ])!;

      expect(plan[0].taskId, '2');
      expect(plan[0].ownerLabel, 'explore');
      expect(plan[0].blockedBy, ['1']);
      expect(plan[1].taskId, isNull);
      expect(plan[1].ownerLabel, isNull);
      expect(plan[1].blockedBy, isEmpty);
    });

    test('TaskOpsItem becomes a quiet CodeLabTaskOpsRow with the kit text', () {
      final rows = transcriptRowsOf(
        const [
          TranscriptItem.taskOps(
            id: 't1/task-ops-1',
            added: ['1', '2', '3', '4'],
          ),
        ],
        cwd: '/workspace',
        approvalsEnabled: true,
        onApprovalSelected: (_, _) {},
        l10n: AppLocalizationsEn(),
      );

      expect(rows.single, isA<CodeLabTaskOpsRow>());
      expect(
        (rows.single as CodeLabTaskOpsRow).text,
        'Tasks #1–#4 added to the plan',
      );
    });
  });

  test('queued prompts keep their ids and texts', () {
    final queued = queuedPromptsOf(const [
      QueuedPrompt(id: 'queued-1', text: 'first'),
      QueuedPrompt(id: 'queued-2', text: 'second'),
    ]);

    expect(queued.map((prompt) => (prompt.id, prompt.content)), [
      ('queued-1', 'first'),
      ('queued-2', 'second'),
    ]);
  });

  test('recent projects are sorted most recently opened first', () {
    final recents = recentProjectsOf([
      RecentProject(path: '/old', lastOpenedAt: DateTime.utc(2026)),
      RecentProject(path: '/new', lastOpenedAt: DateTime.utc(2026, 3)),
      RecentProject(path: '/mid', lastOpenedAt: DateTime.utc(2026, 2)),
    ]);

    expect(recents.map((project) => project.path), ['/new', '/mid', '/old']);
  });

  group(
    'palette catalog (change add-command-palette-agent-commands, D2–D5)',
    () {
      final catalog = paletteCatalogOf(const [
        AgentCommandView(
          name: 'compact',
          description: 'Compact the conversation',
        ),
        AgentCommandView(
          name: 'plan',
          description: 'Create a plan',
          hint: 'what to plan',
        ),
      ], l10n: AppLocalizationsEn());

      test('the six app commands are the host commands of the catalog', () {
        expect(
          paletteActionsOf(
            paletteCatalogOf(const [], l10n: AppLocalizationsEn()),
          ),
          CodeLabCommandAction.defaults,
        );
      });

      test('agent commands replace the client stubs of the same name; the '
          'remaining stub stays unavailable', () {
        final ids = [for (final action in paletteActionsOf(catalog)) action.id];

        expect(ids, [
          'new',
          'permissions',
          'logs',
          'reconnect',
          'agent-compact',
          'agent-plan',
        ]);
        expect(
          paletteActionsOf(
            catalog,
          ).firstWhere((action) => action.id == 'permissions').isAvailable,
          isFalse,
        );
        expect(
          paletteActionsOf(catalog).last,
          isA<CodeLabCommandAction>()
              .having((a) => a.source, 'source', CodeLabCommandSource.agent)
              .having((a) => a.hint, 'hint', 'what to plan'),
        );
      });

      test('search maps the catalog ranking to palette actions', () {
        expect(
          [
            for (final action in searchPaletteActions(catalog, '/cpt'))
              action.id,
          ],
          ['agent-compact'],
        );
        expect(searchPaletteActions(catalog, '/pl').first.id, 'agent-plan');
      });
    },
  );

  group('turnStateOf', () {
    SessionView view(SessionStatusView status, {bool pending = false}) =>
        SessionView(
          revision: 1,
          status: status,
          pendingApprovals: [
            if (pending)
              const PendingApprovalView(
                approvalId: ApprovalRequestId('permission-1'),
                sessionId: SessionId('s'),
                risk: ApprovalRiskLevel.shell,
                options: [_allowOnce],
                focused: true,
              ),
          ],
        );

    test('a busy session gets a chip, a free one none', () {
      expect(
        turnStateOf(view(SessionStatusView.running)),
        CodeLabTurnState.running,
      );
      expect(
        turnStateOf(view(SessionStatusView.running, pending: true)),
        CodeLabTurnState.awaitingApproval,
      );
      expect(
        turnStateOf(view(SessionStatusView.cancelling)),
        CodeLabTurnState.cancelling,
      );
      expect(turnStateOf(view(SessionStatusView.idle)), isNull);
      expect(turnStateOf(view(SessionStatusView.detached)), isNull);
      expect(turnStateOf(null), isNull);
    });
  });

  // Q23 (require-project-folder): один агент обслуживает сессии разных
  // папок, поэтому открытые сессии раскладываются по группам с тем же путём.
  group('sidebarProjectsOf (Q23)', () {
    CodeLabSessionListItem item(String id, String cwd) =>
        CodeLabSessionListItem(
          id: id,
          title: id,
          status: CodeLabSessionStatus.running,
          subtitle: cwd,
        );

    test('a session of /work/a stays in the group a after the move to '
        '/work/b; a session without a group is under the selected project', () {
      final groups = sidebarProjectsOf(
        selectedProjectPath: '/work/b',
        sessionFolders: const {
          'sa': '/work/a',
          'sb': '/work/b',
          'sx': '/elsewhere',
        },
        sessions: [
          item('sa', '/work/a'),
          item('sb', '/work/b'),
          item('sx', '/elsewhere'),
        ],
        recentProjects: const [
          CodeLabRecentProject(path: '/work/b'),
          CodeLabRecentProject(path: '/work/a'),
        ],
        l10n: AppLocalizationsEn(),
      );

      final selected = groups.first;
      expect(selected.path, '/work/b');
      expect([for (final s in selected.sessions) s.id], ['sb', 'sx']);
      final other = groups.singleWhere((g) => g.path == '/work/a');
      expect([for (final s in other.sessions) s.id], ['sa']);
      // Идущая сессия раскрывает свою группу (Q23).
      expect(other.expanded, isTrue);
    });
  });

  // Красные тесты задачи 5.3 change `show-terminal-output-in-tool-call`
  // (design.md D9): деление текста терминала на строки — в маппере, без
  // хвостовой пустой строки; текст уже очищен `terminalDisplayText` в kit.
  group('terminal text lines (show-terminal-output-in-tool-call, 5.3)', () {
    List<String> linesOf(String text) {
      final rows = transcriptRowsOf(
        [
          TranscriptItem.toolCall(
            id: 't1/tool-call-1',
            toolCallId: const ToolCallId('call-1'),
            title: 'exec',
            details: ToolCallView(
              kind: ToolKind.execute,
              status: ToolCallStatusView.running,
              terminals: [
                TerminalOutputView.available(
                  terminalId: 'term-1',
                  text: text,
                  truncated: false,
                  status: const TerminalStatusView.running(),
                ),
              ],
            ),
          ),
        ],
        cwd: '/work',
        approvalsEnabled: true,
        onApprovalSelected: (_, _) {},
        l10n: AppLocalizationsEn(),
      );
      return (rows.single as CodeLabToolCallRow).terminals.single.lines;
    }

    test('splits on newlines and drops the trailing empty line', () {
      expect(linesOf('one\ntwo\n'), ['one', 'two']);
      expect(linesOf('one\ntwo'), ['one', 'two']);
    });

    test('keeps empty lines inside the text', () {
      expect(linesOf('one\n\ntwo\n'), ['one', '', 'two']);
    });

    test('empty text gives no lines', () {
      expect(linesOf(''), isEmpty);
    });

    test('a text of a single newline gives one empty line, not two', () {
      expect(linesOf('\n'), ['']);
    });
  });
}

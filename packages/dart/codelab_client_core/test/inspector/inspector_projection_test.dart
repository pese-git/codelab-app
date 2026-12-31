// Тесты проекции инспектора (tasks 6.1; design D9): перенос
// `_inspectorEntriesFor*` из `CodeLabShellCubit`.

import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:test/test.dart';

import '../support/kit_agent.dart';

void main() {
  late KitAgent agent;
  const inspector = InspectorProjection();

  setUp(() async {
    agent = KitAgent();
    await agent.start();
  });
  tearDown(() => agent.dispose());

  AcpSession session(String id) =>
      agent.application.sessionById(SessionId(id))!;

  test('a session without turns shows one session entry', () async {
    await agent.newSession('s-1');

    final entries = inspector.project(session('s-1'));

    expect(entries.single.category, InspectorCategory.protocol);
    expect(entries.single.title, 'Session s-1');
    expect(
      entries.single.details,
      contains(const InspectorDetail(label: 'CWD', value: '/work')),
    );
  });

  test('the last turn shows approvals, tool calls, updates and the turn '
      'itself, in that order', () async {
    final handle = await agent.newSession('s-1');
    final turn = await agent.prompt(handle, 'go');
    agent.update('s-1', {
      'sessionUpdate': 'tool_call',
      'toolCallId': 'call-1',
      'title': 'Run tests',
      'kind': 'execute',
      'status': 'in_progress',
      'locations': [
        {'path': '/work/a.dart', 'line': 3},
      ],
    });
    agent.requestPermission(
      id: 1,
      sessionId: 's-1',
      toolCallId: 'call-1',
      rawInput: const {'command': 'dart test', 'api_key': 'sk-123'},
    );

    final entries = inspector.project(session('s-1'));

    expect(entries.map((entry) => entry.category), [
      InspectorCategory.approval,
      InspectorCategory.toolCall,
      InspectorCategory.protocol,
      InspectorCategory.protocol,
    ]);
    final approval = entries.first;
    expect(approval.title, 'Approval permission-1-n-1');
    expect(approval.status, 'pending');
    expect(
      approval.details,
      contains(
        const InspectorDetail(
          label: 'Options',
          value: 'Allow once (allow_once), Reject (reject_once)',
        ),
      ),
    );
    expect(approval.rawInput, contains('dart test'));
    expect(approval.rawInput, isNot(contains('sk-123')));

    final toolCall = entries[1];
    expect(toolCall.title, 'Run tests');
    expect(
      toolCall.details,
      contains(
        const InspectorDetail(label: 'Location', value: '/work/a.dart:3'),
      ),
    );
    expect(entries[2].title, 'session/update tool_call');
    expect(entries.last.title, 'Prompt turn turn-1');
    expect(entries.last.status, 'awaitingApproval');

    await handle.respond(
      handle.current.pendingApprovals.single.approvalId,
      const PermissionOptionId('allow-once'),
    );
    agent.respond(turn.request, const {'stopReason': 'end_turn'});
    await turn.done;

    final finished = inspector.project(session('s-1'));
    expect(finished.last.status, 'end_turn');
    expect(
      finished.last.details,
      contains(const InspectorDetail(label: 'Stop reason', value: 'end_turn')),
    );
  });

  // Неизвестный уровень риска (design D27, Q32; spec acp-client-kit
  // «Неизвестный уровень риска вызова»): вызов вида `other` или без вида
  // инспектор показывает как `unknown`, а не как «только чтение».
  test('a tool call of kind other shows risk unknown', () async {
    final handle = await agent.newSession('s-1');
    await agent.prompt(handle, 'go');
    agent.update('s-1', {
      'sessionUpdate': 'tool_call',
      'toolCallId': 'call-1',
      'title': 'Lookup',
      'kind': 'other',
      'status': 'in_progress',
    });

    final toolCall = inspector
        .project(session('s-1'))
        .firstWhere((entry) => entry.category == InspectorCategory.toolCall);

    expect(toolCall.risk, 'unknown');
  });

  test('a tool call without kind shows risk unknown', () async {
    final handle = await agent.newSession('s-1');
    await agent.prompt(handle, 'go');
    agent.update('s-1', {
      'sessionUpdate': 'tool_call',
      'toolCallId': 'call-1',
      'title': 'Lookup',
      'status': 'in_progress',
    });

    final toolCall = inspector
        .project(session('s-1'))
        .firstWhere((entry) => entry.category == InspectorCategory.toolCall);

    expect(toolCall.risk, 'unknown');
  });

  test('a read tool call still shows risk readOnly', () async {
    final handle = await agent.newSession('s-1');
    await agent.prompt(handle, 'go');
    agent.update('s-1', {
      'sessionUpdate': 'tool_call',
      'toolCallId': 'call-1',
      'title': 'Read',
      'kind': 'read',
      'status': 'in_progress',
    });

    final toolCall = inspector
        .project(session('s-1'))
        .firstWhere((entry) => entry.category == InspectorCategory.toolCall);

    expect(toolCall.risk, 'readOnly');
  });
}

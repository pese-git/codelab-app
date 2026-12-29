// Организация и действия над сессиями в рабочем месте (задачи 2.1, 2.3, 2.5,
// 8.1, 8.3, 8.4 change `add-session-management-actions`; spec
// agent-workbench-ui «Контекстное меню сессии», «Закрепление сессий»,
// «Архивные сессии», «Непрочитанные фоновые сессии», «Переименование сессии в
// сайдбаре», «Удаление сессии из сайдбара»; design.md D4, D9, D14, D21).
//
// Через настоящий граф app с `FakeAcpTransport`: рабочее пространство kit
// ведёт организацию и исполняет операции, а Cubit только отображает и
// переводит исход в `SessionActionOutcome`. Порядок кадров агента задаёт тест.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_core/codelab_client_core.dart'
    show InMemorySessionOrganizationStore;
import 'package:codelab_desktop/features/workbench/application/sessions_cubit.dart'
    show SessionActionOutcome;
import 'package:codelab_ui/codelab_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/start_agent.dart';
import 'shell_cubit_characterization/harness.dart';

const _withActions = AgentCapabilities(
  loadSession: true,
  sessionCapabilities: SessionCapabilities(list: SessionListCapabilities()),
  meta: {
    'codelab': {
      'sessionActions': {'version': 1},
    },
  },
);

const _withoutActions = AgentCapabilities(
  loadSession: true,
  sessionCapabilities: SessionCapabilities(list: SessionListCapabilities()),
);

const _page = ListSessionsResponse(
  sessions: [
    SessionInfo(sessionId: SessionId('s-old'), cwd: '/work', title: 'Old'),
  ],
);

FakeAcpTransport _agent(AgentCapabilities capabilities) =>
    FakeAcpTransport()..initializeAgentCapabilities = capabilities;

/// Подключается, отвечая на `session/list` страницей [_page].
Future<void> _connect(ShellHarness h) async {
  final list = h.nextSent(sessionListMethod);
  final connecting = h.cubit.startWith();
  final request = await list as JsonRpcRequest;
  h.agent.emitInbound(
    JsonRpcMessage.response(id: request.id, result: _page.toJson()),
  );
  await connecting;
}

CodeLabSessionListItem _row(ShellHarness h, String id) =>
    h.cubit.state.sessions.firstWhere((row) => row.id == id);

bool _hasRow(ShellHarness h, String id) =>
    h.cubit.state.sessions.any((row) => row.id == id);

Iterable<String> _sentMethods(ShellHarness h) => h.agent.sentMessages
    .whereType<JsonRpcRequest>()
    .map((request) => request.method);

/// Ждёт и возвращает последний исходящий запрос [method].
Future<JsonRpcRequest> _sent(ShellHarness h, String method) async {
  await pumpEventQueue();
  return h.agent.sentMessages.whereType<JsonRpcRequest>().lastWhere(
    (request) => request.method == method,
  );
}

void _ok(ShellHarness h, JsonRpcRequest request) => h.agent.emitInbound(
  JsonRpcMessage.response(id: request.id, result: const <String, Object?>{}),
);

void main() {
  setUp(setUpCharacterization);

  group('row flags (D21): the menu reads the row, not the host', () {
    test('an agent with sessionActions: every row can rename, archive and '
        'delete', () async {
      final h = ShellHarness(agent: _agent(_withActions));
      await _connect(h);
      await h.createSession('s-new');

      for (final id in ['s-new', 's-old']) {
        final row = _row(h, id);
        expect(
          (id, row.canRename, row.canArchive, row.canDelete),
          (id, true, true, true),
        );
      }
    });

    test('without sessionActions Rename and Delete are off, Archive stays '
        'client-local', () async {
      final h = ShellHarness(agent: _agent(_withoutActions));
      await _connect(h);
      await h.createSession('s-new');

      for (final id in ['s-new', 's-old']) {
        final row = _row(h, id);
        expect(
          (id, row.canRename, row.canArchive, row.canDelete),
          (id, false, true, false),
        );
      }
    });

    test('a running session cannot be deleted from the menu', () async {
      final h = ShellHarness(agent: _agent(_withActions));
      await _connect(h);
      await h.createSession('s-new');
      final turn = await h.startTurn('work');

      expect(_row(h, 's-new').canDelete, isFalse);
      expect(_row(h, 's-new').canRename, isTrue);

      h.endTurn(turn.request);
      await turn.done;
    });
  });

  group('pin (2.1, 2.2)', () {
    test(
      'pinning marks a loaded and a not-loaded row and is persisted',
      () async {
        final store = InMemorySessionOrganizationStore();
        final h = ShellHarness(
          agent: _agent(_withActions),
          sessionOrganizationStore: store,
        );
        await _connect(h);
        await h.createSession('s-new');

        await h.cubit.setSessionPinned('s-new', true);
        await h.cubit.setSessionPinned('s-old', true);
        await h.settle();

        expect(_row(h, 's-new').pinned, isTrue);
        expect(_row(h, 's-old').pinned, isTrue);
        expect(_row(h, 's-old').status, CodeLabSessionStatus.notLoaded);
        // Закрепление не меняет активную сессию и не загружает её.
        expect(h.cubit.state.activeSessionId, 's-new');
        expect(_sentMethods(h), isNot(contains(sessionLoadMethod)));

        await h.cubit.setSessionPinned('s-new', false);
        await h.settle();
        expect(_row(h, 's-new').pinned, isFalse);
      },
    );
  });

  group('archive (2.3, 2.4)', () {
    test('with sessionActions Archive goes to the agent by id, without a '
        'load, and the row turns archived', () async {
      final h = ShellHarness(agent: _agent(_withActions));
      await _connect(h);
      await h.createSession('s-new');

      final done = h.cubit.setSessionArchived('s-old', true);
      final request = await _sent(h, '_codelab/session/archive');
      expect(request.params, {
        'sessionId': 's-old',
        'cwd': '/work',
        'archived': true,
      });
      _ok(h, request);
      await done;
      await h.settle();

      expect(_row(h, 's-old').archived, isTrue);
      expect(h.cubit.state.activeSessionId, 's-new');
      expect(_sentMethods(h), isNot(contains(sessionLoadMethod)));
    });

    test('without sessionActions Archive is client-local: no request, the '
        'row turns archived', () async {
      final h = ShellHarness(agent: _agent(_withoutActions));
      await _connect(h);
      await h.createSession('s-new');

      await h.cubit.setSessionArchived('s-old', true);
      await h.settle();

      expect(_row(h, 's-old').archived, isTrue);
      expect(_sentMethods(h), isNot(contains('_codelab/session/archive')));
    });

    test('Unarchive returns the row to the main list', () async {
      final h = ShellHarness(agent: _agent(_withoutActions));
      await _connect(h);

      await h.cubit.setSessionArchived('s-old', true);
      await h.cubit.setSessionArchived('s-old', false);
      await h.settle();

      expect(_row(h, 's-old').archived, isFalse);
    });

    test('archiving the active session shows the start screen', () async {
      final h = ShellHarness(agent: _agent(_withoutActions));
      await _connect(h);
      await h.createSession('s-new');
      expect(h.cubit.state.activeSessionId, 's-new');

      await h.cubit.setSessionArchived('s-new', true);
      await h.settle();

      expect(h.cubit.state.activeSessionId, isNull);
      expect(h.cubit.state.transcriptRows, isEmpty);
      expect(_row(h, 's-new').archived, isTrue);

      // Поздний ход архивной сессии не делает её активной снова.
      h.agentText('s-new', 'late');
      await h.settle();
      expect(h.cubit.state.activeSessionId, isNull);
    });

    test('an archived session with a running turn stays visible by its '
        'live status', () async {
      final h = ShellHarness(agent: _agent(_withoutActions));
      await _connect(h);
      await h.createSession('s-new');
      final turn = await h.startTurn('work');

      await h.cubit.setSessionArchived('s-new', true);
      await h.settle();

      expect(_row(h, 's-new').archived, isTrue);
      expect(_row(h, 's-new').status, CodeLabSessionStatus.running);

      h.endTurn(turn.request);
      await turn.done;
    });
  });

  group('unread (2.5, 2.6)', () {
    test('a finished background turn marks the row unread; selecting it '
        'clears the mark', () async {
      final h = ShellHarness(agent: _agent(_withActions));
      await _connect(h);
      await h.createSession('s-1');
      final turn = await h.startTurn('work');
      await h.createSession('s-2');
      expect(h.cubit.state.activeSessionId, 's-2');

      h.endTurn(turn.request);
      await turn.done;
      await h.settle();

      expect(_row(h, 's-1').unread, isTrue);
      expect(_row(h, 's-2').unread, isFalse);

      h.cubit.selectSession('s-1');
      await h.settle();

      expect(_row(h, 's-1').unread, isFalse);
    });
  });

  group('rename (8.1, 8.2)', () {
    test('a not-loaded session is renamed by id: no load, no activation, '
        'the sidebar shows the new title', () async {
      final h = ShellHarness(agent: _agent(_withActions));
      await _connect(h);
      await h.createSession('s-new');

      final done = h.cubit.renameSession('s-old', 'Release prep');
      final request = await _sent(h, '_codelab/session/rename');
      expect(request.params, {
        'sessionId': 's-old',
        'cwd': '/work',
        'title': 'Release prep',
      });
      _ok(h, request);
      expect(await done, SessionActionOutcome.done);
      await h.settle();

      expect(_row(h, 's-old').title, 'Release prep');
      expect(h.cubit.state.activeSessionId, 's-new');
      expect(_sentMethods(h), isNot(contains(sessionLoadMethod)));
    });

    test('an empty title is not sent', () async {
      final h = ShellHarness(agent: _agent(_withActions));
      await _connect(h);

      expect(
        await h.cubit.renameSession('s-old', '   '),
        SessionActionOutcome.failed,
      );
      expect(_sentMethods(h), isNot(contains('_codelab/session/rename')));
    });

    test('an agent error is a failed outcome and the title stays', () async {
      final h = ShellHarness(agent: _agent(_withActions));
      await _connect(h);

      final done = h.cubit.renameSession('s-old', 'Nope');
      final request = await _sent(h, '_codelab/session/rename');
      h.agent.emitInbound(
        JsonRpcMessage.response(
          id: request.id,
          error: const JsonRpcError(code: -32603, message: 'boom /secret/path'),
        ),
      );

      expect(await done, SessionActionOutcome.failed);
      expect(_row(h, 's-old').title, 'Old');
    });

    test('an agent without sessionActions: failed, no request', () async {
      final h = ShellHarness(agent: _agent(_withoutActions));
      await _connect(h);

      expect(
        await h.cubit.renameSession('s-old', 'X'),
        SessionActionOutcome.failed,
      );
      expect(_sentMethods(h), isNot(contains('_codelab/session/rename')));
    });
  });

  group('delete (8.3, 8.4)', () {
    test(
      'deleting a not-loaded session removes the row without a load',
      () async {
        final h = ShellHarness(agent: _agent(_withActions));
        await _connect(h);
        await h.createSession('s-new');

        final done = h.cubit.deleteSession('s-old');
        final request = await _sent(h, '_codelab/session/delete');
        expect(request.params, {'sessionId': 's-old', 'cwd': '/work'});
        _ok(h, request);
        expect(await done, SessionActionOutcome.done);
        await h.settle();

        expect(_hasRow(h, 's-old'), isFalse);
        expect(h.cubit.state.activeSessionId, 's-new');
        expect(_sentMethods(h), isNot(contains(sessionLoadMethod)));
      },
    );

    test('deleting the active session shows the start screen and the late '
        'event does not bring it back', () async {
      final h = ShellHarness(agent: _agent(_withActions));
      await _connect(h);
      await h.createSession('s-new');

      final done = h.cubit.deleteSession('s-new');
      final request = await _sent(h, '_codelab/session/delete');
      _ok(h, request);
      expect(await done, SessionActionOutcome.done);
      await h.settle();

      expect(_hasRow(h, 's-new'), isFalse);
      expect(h.cubit.state.activeSessionId, isNull);
      expect(h.cubit.state.transcriptRows, isEmpty);

      h.agentText('s-new', 'late');
      await h.settle();
      expect(_hasRow(h, 's-new'), isFalse);
      expect(h.cubit.state.activeSessionId, isNull);
    });

    test('a busy session: the agent refuses with sessionBusy, the outcome is '
        'busy and the row stays', () async {
      final h = ShellHarness(agent: _agent(_withActions));
      await _connect(h);
      await h.createSession('s-new');
      final turn = await h.startTurn('work');

      final done = h.cubit.deleteSession('s-new');
      final request = await _sent(h, '_codelab/session/delete');
      h.agent.emitInbound(
        JsonRpcMessage.response(
          id: request.id,
          error: const JsonRpcError(
            code: -32602,
            message: 'busy',
            data: {
              'codelab': {'reason': 'sessionBusy'},
            },
          ),
        ),
      );

      expect(await done, SessionActionOutcome.busy);
      expect(_hasRow(h, 's-new'), isTrue);

      h.endTurn(turn.request);
      await turn.done;
    });

    test('another agent error is a failed outcome', () async {
      final h = ShellHarness(agent: _agent(_withActions));
      await _connect(h);

      final done = h.cubit.deleteSession('s-old');
      final request = await _sent(h, '_codelab/session/delete');
      h.agent.emitInbound(
        JsonRpcMessage.response(
          id: request.id,
          error: const JsonRpcError(code: -32603, message: 'disk /x'),
        ),
      );

      expect(await done, SessionActionOutcome.failed);
      expect(_hasRow(h, 's-old'), isTrue);
    });
  });
}

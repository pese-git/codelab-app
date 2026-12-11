// Тест `ClientWorkspace` (tasks 3.7 change `show-terminal-output-in-tool-call`):
// изменение только снимков терминалов неактивной сессии без идущего хода
// публикует новую ревизию `SessionView`, но не меняет `status`, `isUnread` и
// не пишет снимок восстановления. Spec acp-client-kit «Вывод фоновой сессии
// не делает её непрочитанной», design.md D7.
//
// Может оказаться зелёным сразу: правило `isUnread` выводится из перехода
// хода и одобрений (`_unread.add` в `client_workspace.dart`), а не из любого
// изменения сессии. Тогда тест — страж от регрессии при 3.2/3.4. Порядок
// событий задаёт тест; вывод процесса — `FakeTerminalProcessHandle`, окно
// склейки нулевое, время не ждётся.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

/// Хранилище снимка восстановления, считающее записи.
final class _CountingStore implements WorkspaceSnapshotStore {
  var writes = 0;

  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String snapshot) async => writes++;

  @override
  Future<void> clear() async {}
}

void main() {
  late FakeAcpTransport transport;
  late FakeTerminalProcessRunner runner;
  late AcpClientApplication application;
  late ClientWorkspace workspace;
  late _CountingStore store;

  Future<JsonRpcRequest> next(String method) async =>
      await transport.sent.firstWhere(
            (message) => message is JsonRpcRequest && message.method == method,
          )
          as JsonRpcRequest;

  Future<SessionHandle> newSession(String id) async {
    final request = next(sessionNewMethod);
    final handle = workspace.newSession();
    transport.emitInbound(
      JsonRpcMessage.response(
        id: (await request).id,
        result: {'sessionId': id},
      ),
    );
    return handle;
  }

  setUp(() async {
    transport = FakeAcpTransport();
    runner = FakeTerminalProcessRunner();
    store = _CountingStore();
    // Нулевое окно склейки: публикация вывода не ждёт времени (D5).
    application = AcpClientApplication(
      transport: FakeAcpTransport(),
      terminalProcessRunner: runner,
      terminalOutputInterval: Duration.zero,
    );
    workspace = ClientWorkspace(
      backend: AcpClientBackend(application),
      resolvers: [ConfigTransportResolver(stdio: (_) => transport)],
      snapshots: store,
    );
    await workspace.restoreProject();
    await workspace.connect(
      const StdioProfile(id: 'agent', label: 'Agent', command: 'agent'),
      projectDirectory: '/work',
    );
  });
  tearDown(() async {
    await workspace.dispose();
    await application.dispose();
  });

  /// Сессия `s-1` с завершённым ходом и работающим терминалом, встроенным в
  /// `call_1`; затем активной становится `s-2`, и `s-1` остаётся без хода в
  /// фоне.
  Future<SessionHandle> backgroundSessionWithTerminal() async {
    final background = await newSession('s-1');
    final promptSent = next(sessionPromptMethod);
    final done = background.send('go');
    final prompt = await promptSent;

    transport.emitInbound(
      JsonRpcMessage.request(
        id: const JsonRpcId.integer(77),
        method: terminalCreateMethod,
        params: const CreateTerminalRequest(
          sessionId: SessionId('s-1'),
          command: 'cmd',
        ).toJson(),
      ),
    );
    await pumpEventQueue();
    transport.emitInbound(
      JsonRpcMessage.notification(
        method: sessionUpdateMethod,
        params: SessionNotification(
          sessionId: const SessionId('s-1'),
          update: SessionUpdate.toolCall(
            toolCall: ToolCall(
              toolCallId: const ToolCallId('call_1'),
              title: 'exec',
              kind: ToolKind.execute,
              status: ToolCallStatus.inProgress,
              content: [ToolCallContent.terminal(terminalId: 'term-77')],
            ),
          ),
        ).toJson(),
      ),
    );
    transport.emitInbound(
      JsonRpcMessage.response(
        id: prompt.id,
        result: const PromptResponse(stopReason: StopReason.endTurn).toJson(),
      ),
    );
    await done;
    await newSession('s-2');
    await pumpEventQueue();
    await workspace.flushSnapshot();
    return background;
  }

  test('a terminal-only change of a background session bumps revision but '
      'not status or isUnread', () async {
    final background = await backgroundSessionWithTerminal();
    final before = background.current;
    expect(before.isUnread, isFalse, reason: 'precondition');
    expect(runner.handles, hasLength(1), reason: 'precondition');

    runner.handles.single.appendOutput('building…\n');
    await pumpEventQueue();

    expect(background.current.revision, before.revision + 1);
    expect(background.current.status, before.status);
    expect(background.current.isUnread, isFalse);
    expect(
      workspace.current.sessions
          .firstWhere((s) => s.id == const SessionId('s-1'))
          .isUnread,
      isFalse,
    );
  });

  test('a terminal-only change does not write the restore snapshot', () async {
    final background = await backgroundSessionWithTerminal();
    final writesBefore = store.writes;
    final revisionBefore = background.current.revision;

    runner.handles.single.appendOutput('building…\n');
    await pumpEventQueue();
    await workspace.flushSnapshot();

    expect(
      background.current.revision,
      greaterThan(revisionBefore),
      reason: 'the change must reach the view, otherwise the check is vacuous',
    );
    expect(store.writes, writesBefore);
  });

  test('the process exit of a background session is also a terminal-only '
      'change', () async {
    final background = await backgroundSessionWithTerminal();
    final before = background.current;

    runner.handles.single.exit(exitCode: 0);
    await pumpEventQueue();

    expect(background.current.revision, greaterThan(before.revision));
    expect(background.current.status, before.status);
    expect(background.current.isUnread, isFalse);
  });
}

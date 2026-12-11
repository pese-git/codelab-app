// Красные тесты задачи 5.5 change `show-terminal-output-in-tool-call`: spec
// agent-workbench-ui «Вывод терминала в строке вызова», сценарии «Живой вывод
// команды», «Код выхода после release», «Фоновая команда после завершения
// вызова», «Терминал загруженной сессии»; design.md D9, D10.
//
// Почему через `ShellHarness`: проверяется проводка целиком — настоящий
// `AcpClientApplication` из графа app на `FakeAcpTransport` и
// `FakeTerminalProcessRunner` вместо процессов ОС, затем `SessionView` ядра,
// маппер и строки ленты `state.transcriptRows`. Виджет кита уже проверен
// отдельно (`codelab_tool_call_terminal_test.dart`), здесь важно, что в
// ленте одна строка вызова, её `terminals` меняются, а тег статуса — нет.
//
// Живые снимки публикуются не чаще раза в 100 мс на сессию (D5): таймер
// склейки живёт в fake-async зоне `testWidgets`, и тест продвигает его
// `tester.pump(Duration)`, без реального времени (`testing.md`, «Future.delayed
// для синхронизации»). Шаги протокола идут через `driveInFakeZone`.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_ui/codelab_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/start_agent.dart';
import 'shell_cubit_characterization/harness.dart';

/// Продвигает fake-время за окно склейки публикаций снимка (100 мс, D5).
Future<void> _afterPublish(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 150));
  await tester.pump();
}

List<CodeLabToolCallRow> _calls(ShellHarness h) =>
    h.cubit.state.transcriptRows.whereType<CodeLabToolCallRow>().toList();

/// Статус вызова `exec` в ленте — то, что рисует тег строки.
CodeLabToolCallStatus _status(ShellHarness h) => _calls(h).single.status;

/// Строка из блока терминала: заголовок и текст одной строкой для сравнения.
List<String> _terminalLines(CodeLabToolCallRow row) => [
  for (final t in row.terminals) ...t.lines,
];

/// Сцена: сессия, ход, `terminal/create` и вызов `exec` со встроенным
/// терминалом. Возвращает handle процесса и id терминала.
Future<({FakeTerminalProcessHandle process, String terminalId})> _scene(
  ShellHarness h,
  FakeTerminalProcessRunner runner, {
  String status = 'in_progress',
}) async {
  // Без `h.connect()`: он вызывает `expect`, а внутри `driveInFakeZone` это
  // конфликтует с охраняемым `pump`.
  await h.projectReady();
  await h.cubit.startOnLaunch();
  await h.createSession('s-1');
  await h.startTurn('run the build');

  final response = h.nextResponse();
  h.agent.emitInbound(
    JsonRpcMessage.request(
      id: const JsonRpcId.integer(900),
      method: terminalCreateMethod,
      params: const CreateTerminalRequest(
        sessionId: SessionId('s-1'),
        command: 'make',
      ).toJson(),
    ),
  );
  final created = await response;
  final terminalId =
      (created.result! as Map<String, Object?>)['terminalId']! as String;
  h.sessionUpdate('s-1', {
    'sessionUpdate': 'tool_call',
    'toolCallId': 'call_1',
    'title': 'make',
    'kind': 'execute',
    'status': status,
    'content': [
      {'type': 'terminal', 'terminalId': terminalId},
    ],
  });
  await h.settle();
  return (process: runner.handles.single, terminalId: terminalId);
}

void main() {
  setUp(setUpCharacterization);

  ShellHarness harness(FakeTerminalProcessRunner runner) =>
      ShellHarness(terminalProcessRunner: runner);

  testWidgets('live output updates the same row: no new rows, the tag stays '
      '(«Живой вывод команды»)', (tester) async {
    final runner = FakeTerminalProcessRunner();
    final h = harness(runner);
    final scene = await driveInFakeZone(tester, () => _scene(h, runner));
    await _afterPublish(tester);

    final rowsBefore = h.cubit.state.transcriptRows.length;
    expect(_calls(h), hasLength(1));
    expect(_status(h), CodeLabToolCallStatus.running);
    expect(_calls(h).single.terminals, hasLength(1));
    expect(_calls(h).single.terminals.single.running, isTrue);

    scene.process.appendOutput('step 1\n');
    await _afterPublish(tester);
    expect(_terminalLines(_calls(h).single), ['step 1']);

    scene.process.appendOutput('step 2\nstep 3\n');
    await _afterPublish(tester);
    expect(_terminalLines(_calls(h).single), ['step 1', 'step 2', 'step 3']);

    expect(h.cubit.state.transcriptRows, hasLength(rowsBefore));
    expect(_calls(h), hasLength(1));
    expect(_status(h), CodeLabToolCallStatus.running);
    expect(_calls(h).single.terminals.single.title, 'Running');
  });

  testWidgets('exit code stays in the row after release while the block is in '
      'content («Код выхода после release»)', (tester) async {
    final runner = FakeTerminalProcessRunner();
    final h = harness(runner);
    final scene = await driveInFakeZone(tester, () => _scene(h, runner));

    scene.process
      ..appendOutput('boom\n')
      ..exit(exitCode: 2);
    final release = h.nextResponse();
    h.agent.emitInbound(
      JsonRpcMessage.request(
        id: const JsonRpcId.integer(901),
        method: terminalReleaseMethod,
        params: {'sessionId': 's-1', 'terminalId': scene.terminalId},
      ),
    );
    await driveInFakeZone(tester, () => release);
    await _afterPublish(tester);

    final terminal = _calls(h).single.terminals.single;
    expect(terminal.title, 'Exited with code 2');
    expect(terminal.running, isFalse);
    expect(terminal.lines, ['boom']);
    // Публикация после `release` ставит ещё одно окно склейки; тест не
    // должен оставлять таймер зоны.
    await _afterPublish(tester);
  });

  testWidgets(
    'a completed call with a running terminal is one «Done» row with a '
    '«Running» block («Фоновая команда после завершения вызова»)',
    (tester) async {
      final runner = FakeTerminalProcessRunner();
      final h = harness(runner);
      final scene = await driveInFakeZone(tester, () => _scene(h, runner));
      scene.process.appendOutput('tick 1\n');

      // Финальный кадр фонового `exec`: статус `completed`, блок терминала
      // повторён (D10, `add-background-jobs` D15.5).
      h.sessionUpdate('s-1', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'call_1',
        'status': 'completed',
        'content': [
          {'type': 'terminal', 'terminalId': scene.terminalId},
          {
            'type': 'content',
            'content': {'type': 'text', 'text': 'started job'},
          },
        ],
      });
      await _afterPublish(tester);

      expect(_calls(h), hasLength(1));
      expect(_status(h), CodeLabToolCallStatus.succeeded);
      expect(_calls(h).single.terminals.single.title, 'Running');
      expect(_terminalLines(_calls(h).single), ['tick 1']);

      scene.process.appendOutput('tick 2\n');
      await _afterPublish(tester);

      expect(_calls(h), hasLength(1));
      expect(_status(h), CodeLabToolCallStatus.succeeded);
      expect(_terminalLines(_calls(h).single), ['tick 1', 'tick 2']);
    },
  );

  testWidgets(
    'a replayed call with a terminal block shows «Output unavailable» '
    '(«Терминал загруженной сессии»)',
    (tester) async {
      const capabilities = AgentCapabilities(
        loadSession: true,
        sessionCapabilities: SessionCapabilities(
          list: SessionListCapabilities(),
        ),
      );
      final h = ShellHarness(
        agent: FakeAcpTransport()..initializeAgentCapabilities = capabilities,
      );
      final request = await driveInFakeZone(tester, () async {
        final list = h.nextSent(sessionListMethod);
        final connecting = h.cubit.startWith();
        final listRequest = await list as JsonRpcRequest;
        h.agent.emitInbound(
          JsonRpcMessage.response(
            id: listRequest.id,
            result: const ListSessionsResponse(
              sessions: [
                SessionInfo(sessionId: SessionId('s-old'), cwd: '/work'),
              ],
            ).toJson(),
          ),
        );
        await connecting;

        final load = h.nextSent(sessionLoadMethod);
        h.cubit.selectSession('s-old');
        return await load as JsonRpcRequest;
      });
      h.sessionUpdate('s-old', {
        'sessionUpdate': 'tool_call',
        'toolCallId': 'call_1',
        'title': 'make',
        'kind': 'execute',
        'status': 'completed',
        'content': [
          {'type': 'terminal', 'terminalId': 'term-gone'},
        ],
      });
      h.agent.emitInbound(
        JsonRpcMessage.response(
          id: request.id,
          result: const <String, Object?>{},
        ),
      );
      await driveInFakeZone(tester, () async {
        await h.settle();
        await h.settle();
      });

      final terminal = _calls(h).single.terminals.single;
      expect(terminal.title, 'Output unavailable');
      expect(terminal.running, isFalse);
      expect(terminal.lines, isEmpty);
    },
  );
}

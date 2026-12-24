// Красные тесты задачи 1.17 change `stream-background-job-output`: spec
// agent-workbench-ui «Вывод фоновой задачи агента и остановка в строке
// вызова» — сценарии «Живой вывод задачи на машине агента», «Остановка
// пользователем», «Остановка задачи терминала клиента», «Терминал без метки
// фоновой задачи», «Задача из журнала»; design.md D21.
//
// Почему через `ShellHarness`: проверяется проводка целиком — настоящее ядро
// клиента из графа app на `FakeAcpTransport` (расширение `background`
// объявляет флаг хоста composition root, а не тест), затем `SessionView`,
// маппер и строки ленты. Виджет кнопки проверен в `codelab_ui`
// (`codelab_tool_call_stop_test.dart`); здесь — что строка получает блок вывода
// и действие остановки из `ToolCallView`, а не вычисляет их сама.
//
// Время: окно публикации вывода — 100 мс, продвигается `tester.pump`.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_ui/codelab_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/start_agent.dart';
import 'shell_cubit_characterization/harness.dart';

const _capabilities = AgentCapabilities(
  loadSession: true,
  meta: {
    'codelab': {
      'background': {'version': 1},
    },
  },
);

Future<void> _afterPublish(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 150));
  await tester.pump();
}

List<CodeLabToolCallRow> _calls(ShellHarness h) =>
    h.cubit.state.transcriptRows.whereType<CodeLabToolCallRow>().toList();

CodeLabToolCallRow _call(ShellHarness h) => _calls(h).single;

List<String> _lines(CodeLabToolCallRow row) => [
  for (final t in row.terminals) ...t.lines,
];

Map<String, Object?> _execCall(String id, {Object? content, Object? meta}) => {
  'sessionUpdate': 'tool_call',
  'toolCallId': id,
  'title': 'Run npm start',
  'kind': 'execute',
  'status': 'in_progress',
  'rawInput': {'command': 'npm start', 'background': true},
  'content': ?content,
  '_meta': ?meta,
};

Map<String, Object?> _label(String jobId, String kind, {String? state}) => {
  'codelab': {
    'background': {'jobId': jobId, 'kind': kind, 'state': ?state},
  },
};

void _output(ShellHarness h, String text, {int offset = 0}) =>
    h.agent.emitInbound(
      JsonRpcMessage.notification(
        method: '_codelab/background/output',
        params: {
          'sessionId': 's-1',
          'toolCallId': 'call_1',
          'jobId': 'job_1',
          'offset': offset,
          'text': text,
        },
      ),
    );

void _exit(ShellHarness h, {String state = 'killed', String? signal}) =>
    h.agent.emitInbound(
      JsonRpcMessage.notification(
        method: '_codelab/background/exit',
        params: {
          'sessionId': 's-1',
          'toolCallId': 'call_1',
          'jobId': 'job_1',
          'state': state,
          'exitCode': signal == null ? 0 : null,
          'signal': ?signal,
          'outputBytes': 0,
        },
      ),
    );

/// Сессия `s-1`, вызов `exec` локальной задачи `job_1`, ход завершён.
Future<void> _scene(ShellHarness h) async {
  await h.projectReady();
  await h.cubit.startOnLaunch();
  await h.createSession('s-1');
  final turn = await h.startTurn('run the server');
  h.sessionUpdate('s-1', _execCall('call_1'));
  h.sessionUpdate('s-1', {
    'sessionUpdate': 'tool_call_update',
    'toolCallId': 'call_1',
    'status': 'completed',
    '_meta': _label('job_1', 'local'),
  });
  h.endTurn(turn.request);
  await turn.done;
  await h.settle();
}

void main() {
  setUp(setUpCharacterization);

  ShellHarness harness({FakeTerminalProcessRunner? runner}) => ShellHarness(
    agent: FakeAcpTransport()..initializeAgentCapabilities = _capabilities,
    terminalProcessRunner: runner,
  );

  testWidgets('the app declares the background extension to the agent '
      '(host flag in the composition root)', (tester) async {
    final h = harness();
    await driveInFakeZone(tester, () async {
      await h.projectReady();
      await h.cubit.startOnLaunch();
    });

    final initialize = h.agent.sentMessages
        .whereType<JsonRpcRequest>()
        .firstWhere((r) => r.method == initializeMethod);
    final capabilities =
        (initialize.params! as Map<String, Object?>)['clientCapabilities']!
            as Map<String, Object?>;
    final codelab =
        (capabilities['_meta']! as Map<String, Object?>)['codelab']!
            as Map<String, Object?>;
    expect(codelab, contains('background'));
  });

  testWidgets('live output: one «Done» row with a «Running» block and Stop '
      '(«Живой вывод задачи на машине агента»)', (tester) async {
    final h = harness();
    await driveInFakeZone(tester, () => _scene(h));
    final rowsBefore = h.cubit.state.transcriptRows.length;

    _output(h, 'tick 1\n');
    await _afterPublish(tester);
    _output(h, 'tick 2\n', offset: 7);
    await _afterPublish(tester);

    final row = _call(h);
    expect(row.status, CodeLabToolCallStatus.succeeded);
    expect(row.terminals, hasLength(1));
    expect(row.terminals.single.title, 'Running');
    expect(row.terminals.single.running, isTrue);
    expect(_lines(row), ['tick 1', 'tick 2']);
    expect(row.stopLabel, 'Stop');
    expect(row.onStop, isNotNull);
    expect(row.stopping, isFalse);
    expect(h.cubit.state.transcriptRows, hasLength(rowsBefore));
  });

  testWidgets('Stop sends the kill, is disabled until the answer and the exit '
      'removes it («Остановка пользователем»)', (tester) async {
    final h = harness();
    await driveInFakeZone(tester, () => _scene(h));
    _output(h, 'tick 1\n');
    await _afterPublish(tester);

    final kill = h.nextSent('_codelab/background/kill');
    _call(h).onStop!();
    final request = await driveInFakeZone(
      tester,
      () async => await kill as JsonRpcRequest,
    );
    await tester.pump();

    expect(request.params, {'sessionId': 's-1', 'jobId': 'job_1'});
    expect(_call(h).stopping, isTrue);
    expect(_call(h).stopLabel, 'Stop');

    h.agent.emitInbound(
      JsonRpcMessage.response(id: request.id, result: {'state': 'killed'}),
    );
    await driveInFakeZone(tester, () => h.settle());
    await _afterPublish(tester);
    // Между ответом на kill и `exit` кнопка остаётся неактивной.
    expect(_call(h).stopping, isTrue);
    expect(_call(h).onStop, isNotNull);

    _exit(h, signal: 'SIGTERM');
    await _afterPublish(tester);

    final row = _call(h);
    expect(row.terminals.single.title, 'Terminated by SIGTERM');
    expect(row.terminals.single.running, isFalse);
    expect(_lines(row), ['tick 1']);
    expect(row.stopLabel, isNull);
    expect(row.onStop, isNull);
  });

  testWidgets('unchanged output does not rebuild the rows, a changed one '
      'does', (tester) async {
    final h = harness();
    await driveInFakeZone(tester, () => _scene(h));
    _output(h, 'tick 1\n');
    await _afterPublish(tester);

    var rebuilds = 0;
    final sub = h.cubit.stream.listen((s) {
      if (s.transcriptRows.isNotEmpty) rebuilds++;
    });
    addTearDown(sub.cancel);
    final before = h.cubit.state.transcriptRows;

    // Повтор того же куска не меняет вывод: ленту не пересобираем.
    _output(h, 'tick 1\n');
    await _afterPublish(tester);
    expect(identical(h.cubit.state.transcriptRows, before), isTrue);

    _output(h, 'tick 2\n', offset: 7);
    await _afterPublish(tester);
    expect(identical(h.cubit.state.transcriptRows, before), isFalse);
    expect(_lines(_call(h)), ['tick 1', 'tick 2']);
    expect(rebuilds, greaterThan(0));
  });

  testWidgets('a failed stop keeps the row, re-enables the button and is '
      'logged', (tester) async {
    final h = harness();
    await driveInFakeZone(tester, () => _scene(h));
    _output(h, 'tick 1\n');
    await _afterPublish(tester);

    final kill = h.nextSent('_codelab/background/kill');
    _call(h).onStop!();
    final request = await driveInFakeZone(
      tester,
      () async => await kill as JsonRpcRequest,
    );
    h.agent.emitInbound(
      JsonRpcMessage.response(
        id: request.id,
        error: const JsonRpcError(code: -32602, message: 'unknownJob'),
      ),
    );
    await driveInFakeZone(tester, () => h.settle());
    await _afterPublish(tester);

    final row = _call(h);
    expect(row.stopping, isFalse);
    expect(row.onStop, isNotNull);
    expect(row.terminals.single.running, isTrue);
    expect(
      h.logEvents.where((e) => e.contains('Failed to stop the background job')),
      isNotEmpty,
    );
  });

  testWidgets('a client-terminal job with the label shows one terminal block '
      'and Stop («Остановка задачи терминала клиента»)', (tester) async {
    final runner = FakeTerminalProcessRunner();
    final h = harness(runner: runner);
    await driveInFakeZone(tester, () async {
      await h.projectReady();
      await h.cubit.startOnLaunch();
      await h.createSession('s-1');
      await h.startTurn('run the server');
    });
    final response = h.nextResponse();
    h.agent.emitInbound(
      JsonRpcMessage.request(
        id: const JsonRpcId.integer(900),
        method: terminalCreateMethod,
        params: const CreateTerminalRequest(
          sessionId: SessionId('s-1'),
          command: 'npm',
        ).toJson(),
      ),
    );
    final created = await driveInFakeZone(tester, () => response);
    final terminalId =
        (created.result! as Map<String, Object?>)['terminalId']! as String;
    h.sessionUpdate(
      's-1',
      _execCall(
        'call_1',
        content: [
          {'type': 'terminal', 'terminalId': terminalId},
        ],
        meta: _label('job_2', 'terminal'),
      ),
    );
    await _afterPublish(tester);
    runner.handles.single.appendOutput('hello\n');
    await _afterPublish(tester);

    final row = _call(h);
    expect(row.terminals, hasLength(1));
    expect(_lines(row), ['hello']);
    expect(row.stopLabel, 'Stop');
    expect(row.onStop, isNotNull);
  });

  testWidgets('a terminal without the background label has no Stop '
      '(«Терминал без метки фоновой задачи»)', (tester) async {
    final runner = FakeTerminalProcessRunner();
    final h = harness(runner: runner);
    await driveInFakeZone(tester, () async {
      await h.projectReady();
      await h.cubit.startOnLaunch();
      await h.createSession('s-1');
      await h.startTurn('run the build');
    });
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
    final created = await driveInFakeZone(tester, () => response);
    final terminalId =
        (created.result! as Map<String, Object?>)['terminalId']! as String;
    h.sessionUpdate(
      's-1',
      _execCall(
        'call_1',
        content: [
          {'type': 'terminal', 'terminalId': terminalId},
        ],
      ),
    );
    await _afterPublish(tester);

    final row = _call(h);
    expect(row.terminals, hasLength(1));
    expect(row.stopLabel, isNull);
    expect(row.onStop, isNull);
  });

  testWidgets('a replayed finished job shows «Output unavailable» and no Stop '
      '(«Задача из журнала»)', (tester) async {
    final h = ShellHarness(
      agent: FakeAcpTransport()
        ..initializeAgentCapabilities = const AgentCapabilities(
          loadSession: true,
          sessionCapabilities: SessionCapabilities(
            list: SessionListCapabilities(),
          ),
          meta: {
            'codelab': {
              'background': {'version': 1},
            },
          },
        ),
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
    h.sessionUpdate(
      's-old',
      _execCall('call_1', meta: _label('job_1', 'local', state: 'exited')),
    );
    h.sessionUpdate(
      's-old',
      _execCall('call_2', meta: _label('job_2', 'terminal', state: 'lost')),
    );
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

    final row = _calls(h).first;
    expect(row.terminals.single.title, 'Output unavailable');
    expect(row.terminals.single.running, isFalse);
    expect(row.onStop, isNull);
    expect(row.stopLabel, isNull);
    final lost = _calls(h).last;
    expect(lost.detail, contains('Connection lost'));
    expect(lost.onStop, isNull);
    expect(lost.stopLabel, isNull);
  });
}

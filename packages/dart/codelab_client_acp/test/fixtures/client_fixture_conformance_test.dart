import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:test/test.dart';

/// Client conformance of `AcpClientApplication` on the golden ACP fixture
/// corpus (`14-golden-fixtures.md` §14.10; stage 0, task 0.8).
///
/// The fixture fixes the frames; this test performs the user actions that
/// produce `c2a` frames and checks the resulting session state.
void main() {
  for (final fixture in loadFixtureCorpus()) {
    test(fixture.id, () async {
      late ClientFixtureUser user;
      final result = await runClientFixture<AcpClientApplication>(fixture, (
        env,
      ) {
        user = ClientFixtureUser(env);
        // Поток уведомлений usage — broadcast без повтора: подписка нужна до
        // первого кадра фикстуры, иначе снимки не увидеть (D21 Т2, Т7).
        final delivered = <Object>[];
        _usageDelivered[user] = delivered;
        final subscription = user.app.usageNotifications.listen(delivered.add);
        addTearDown(subscription.cancel);
        final background = <BackgroundNotification>[];
        _backgroundDelivered[user] = background;
        final backgroundSubscription = user.app.backgroundNotifications.listen(
          background.add,
        );
        addTearDown(backgroundSubscription.cancel);
        return user.app;
      }, onBeforeExpect: (step) => user.act(step));
      if (result.skipped) {
        markTestSkipped(result.skipReason!);
        return;
      }
      addTearDown(user.app.dispose);

      final check = _stateChecks[fixture.id];
      expect(check, isNotNull, reason: 'add a state check for ${fixture.id}');
      check!(user, result);
    });
  }
}

/// Уведомления `_codelab/session/usage`, доставленные ядром клиента за
/// прогон фикстуры (задача 2.7a; D21 Т7). Элемент — запись потока
/// `AcpClientApplication.usageNotifications` с `sessionId`, `params` и
/// `generation` (D21 Т2).
final _usageDelivered = Expando<List<Object>>('usage notifications');

List<({Map<String, Object?> params, int generation})> _usageOf(
  ClientFixtureUser user,
) => [
  for (final item in _usageDelivered[user]!)
    (
      params: (item as dynamic).params as Map<String, Object?>,
      generation: (item as dynamic).generation as int,
    ),
];

/// Уведомления `_codelab/background/*`, доставленные ядром клиента за прогон
/// фикстуры (change `stream-background-job-output`, 1.15).
final _backgroundDelivered = Expando<List<BackgroundNotification>>(
  'background notifications',
);

typedef _StateCheck =
    void Function(
      ClientFixtureUser user,
      ClientFixtureResult<AcpClientApplication> result,
    );

/// `_meta.codelab.task.id` пункта плана.
String? _taskId(PlanEntry entry) {
  final codelab = entry.meta?['codelab'];
  final task = codelab is Map ? codelab['task'] : null;
  return task is Map ? task['id'] as String? : null;
}

/// `_meta.codelab.subagent` кадра вызова (D24, D28).
Map<Object?, Object?>? _subagentMeta(Map<String, Object?>? meta) {
  final codelab = meta?['codelab'];
  final subagent = codelab is Map ? codelab['subagent'] : null;
  return subagent is Map ? subagent : null;
}

PromptTurn _lastTurn(ClientFixtureUser user) =>
    user.app.sessions.single.turns.last;

ToolCallRecord _toolCall(ClientFixtureUser user, String id) =>
    _lastTurn(user).toolCalls[ToolCallId(id)]!;

/// Родитель каждого вызова с цепочкой `toolCallId` — цепочка без последнего
/// звена; вызовы корня родителя не имеют; дерево непусто (D8, D21).
void _expectParentChain(AcpSession session) {
  var nested = 0;
  for (final turn in session.turns) {
    for (final record in turn.toolCalls.values) {
      final id = record.id.value;
      final slash = id.lastIndexOf('/');
      if (slash < 0) {
        expect(record.parentToolCallId, isNull, reason: id);
        continue;
      }
      nested++;
      expect(record.parentToolCallId, id.substring(0, slash), reason: id);
    }
  }
  expect(nested, greaterThan(0), reason: 'the tree has nested calls');
}

final _stateChecks = <String, _StateCheck>{
  'acp/initialize-capabilities': (user, _) {
    final ready = user.app.connectionState as ClientConnectionReady;
    expect(ready.protocolVersion, const ProtocolVersion(1));
    expect(ready.capabilities.loadSession, isTrue);
    expect(user.app.sessions, isEmpty);
  },
  'acp/session-new-modes-config': (user, _) {
    final session = user.app.sessions.single;
    expect(session.modes?.currentModeId, const SessionModeId('standard'));
    expect(session.modes?.availableModes, hasLength(5));
    expect(session.configOptions?.map((o) => o.id.value), ['mode', 'model']);
  },
  'acp/prompt-text-end-turn': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
  },
  'acp/prompt-cancel-mid-tool': (user, result) {
    expect(_lastTurn(user).status, PromptTurnStatus.cancelled);
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.failed);
    expect(result.environment!.terminal.started.single.command, '/bin/sh');
  },
  'acp/prompt-tool-permission-allow': (user, _) {
    final turn = _lastTurn(user);
    expect(turn.status, PromptTurnStatus.completed);
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.completed);
    expect(turn.approvals.values.single.status, ApprovalStatus.selected);
  },
  'acp/prompt-tool-permission-reject-continues': (user, _) {
    final turn = _lastTurn(user);
    expect(turn.status, PromptTurnStatus.completed);
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.failed);
    expect(turn.approvals.values.single.status, ApprovalStatus.selected);
  },
  'acp/tool-status-lifecycle': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.completed);
  },
  'acp/tool-read-range': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
    expect(_toolCall(user, 'call_1').locations.single.line, 10);
  },
  'acp/tool-exec-terminal-embed': (user, result) {
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.completed);
    expect(result.environment!.terminal.started.single.args, ['-c', 'echo hi']);
    // Тест-страж (change `show-terminal-output-in-tool-call`, 2.7):
    // снимок терминала остаётся после `terminal/release` и привязан к `call_1`.
    final snapshot = user.app.sessions.single.terminals.values.single;
    expect(snapshot.text, 'hi\n');
    expect(snapshot.state, const TerminalProcessState.exited(exitCode: 0));
    expect(snapshot.released, isTrue);
    expect(snapshot.shownIn.keys, {const ToolCallId('call_1')});
  },
  // Фоновый запуск во встроенном режиме (change `add-background-jobs`, 1.23):
  // клиент не запускает терминал, вызов завершён, пока процесс работает.
  'acp/tool-exec-background-local': (user, result) {
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.completed);
    expect(result.environment!.terminal.started, isEmpty);
  },
  // Поток вывода фоновой задачи (change `stream-background-job-output`, 1.15;
  // D14, D17): клиент объявил `background`, принял метку вызова и два
  // уведомления `output`, остановил задачу запросом `kill` и принял `exit`.
  'acp/tool-exec-background-local-stream': (user, result) {
    final session = user.app.sessions.single;
    expect(session.turns, hasLength(2));
    expect(
      session.turns.every((t) => t.status == PromptTurnStatus.completed),
      isTrue,
    );
    // Вызов `call_1` — в первом ходе, второй ход его не повторяет.
    final record = session.turns.first.toolCalls[const ToolCallId('call_1')]!;
    expect(record.backgroundMeta?['kind'], 'local');
    expect(record.backgroundMeta?['jobId'], isA<String>());
    expect(result.environment!.terminal.started, isEmpty);
    final delivered = _backgroundDelivered[user]!;
    expect(delivered.map((n) => n.method), [
      '_codelab/background/output',
      '_codelab/background/output',
      '_codelab/background/exit',
    ]);
    expect(delivered.map((n) => n.params['jobId']).toSet(), {
      record.backgroundMeta!['jobId'],
    });
    expect(delivered.map((n) => n.generation).toSet(), hasLength(1));
    expect(user.backgroundKillResults, hasLength(1));
    final reply = user.backgroundKillResults.single as BackgroundKillReply;
    expect(reply.state, 'killed');
    expect(delivered.last.params['killedBy'], 'user');
  },
  // Фоновый запуск через терминал клиента (change `add-background-jobs`, 3.1):
  // клиент запускает один терминал и держит процесс до `terminal/kill`.
  'acp/tool-exec-background-terminal': (user, result) {
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.completed);
    expect(result.environment!.terminal.started.single.args, [
      '-c',
      'sleep 600',
    ]);
    // Вывод остаётся виден после завершения вызова (change
    // `show-terminal-output-in-tool-call`, 3.9; D10): финальный кадр `call_1`
    // несёт `[terminal, text]`, снимок привязан к `call_1`, а после
    // `job_kill` (`terminal/kill` → `terminal/release`) — `released` со
    // статусом выхода фейка.
    expect(_toolCall(user, 'call_1').content, [
      isA<ToolCallTerminal>(),
      isA<ToolCallContentBlock>(),
    ]);
    final snapshot = user.app.sessions.single.terminals.values.single;
    expect(snapshot.shownIn.keys, {const ToolCallId('call_1')});
    expect(snapshot.text, 'ready\n');
    expect(snapshot.released, isTrue);
    expect(
      snapshot.state,
      const TerminalProcessState.exited(signal: 'SIGTERM'),
    );
  },
  // Поток вывода фоновой задачи через терминал клиента (change
  // `stream-background-job-output`, 2.13; D4): состояние клиента то же, что у
  // запасного пути с опросом; сами уведомления `_codelab/terminal/*` и их
  // порядок относительно ответов проверяет прогон кадров фикстуры.
  'acp/tool-exec-background-terminal-stream': (user, result) {
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.completed);
    expect(result.environment!.terminal.started.single.args, [
      '-c',
      'sleep 600',
    ]);
    final snapshot = user.app.sessions.single.terminals.values.single;
    expect(snapshot.shownIn.keys, {const ToolCallId('call_1')});
    expect(snapshot.text, 'ready\n');
    expect(snapshot.released, isTrue);
    expect(
      snapshot.state,
      const TerminalProcessState.exited(signal: 'SIGTERM'),
    );
  },
  'acp/prompt-update-plan': (user, _) {
    final turn = _lastTurn(user);
    expect(turn.status, PromptTurnStatus.completed);
    final plans = turn.updates.whereType<PlanUpdate>().toList();
    // План стороннего агента (роль `client`): дважды заменяется целиком
    // тремя пунктами без `_meta` — id задач нет (acp-client-kit «Метаданные
    // пунктов плана», «План стороннего агента»).
    expect(plans, hasLength(2));
    for (final plan in plans) {
      expect(plan.entries, hasLength(3));
      expect(plan.entries.every((e) => e.meta == null), isTrue);
    }
    expect(plans.last.entries.map((e) => e.status), [
      PlanEntryStatus.completed,
      PlanEntryStatus.pending,
      PlanEntryStatus.pending,
    ]);
  },
  'acp/prompt-task-plan': (user, _) {
    final turn = _lastTurn(user);
    expect(turn.status, PromptTurnStatus.completed);
    // Четыре `plan` — по числу операций со списком; каждый несёт весь список
    // и `_meta.codelab.task` у каждого пункта (D15); после `task_list`
    // нового `plan` нет.
    final plans = turn.updates.whereType<PlanUpdate>().toList();
    expect(plans, hasLength(4));
    expect(
      [
        for (final plan in plans) [for (final e in plan.entries) _taskId(e)],
      ],
      [
        ['1'],
        ['1', '2'],
        ['1', '2', '3'],
        ['1', '2', '3'],
      ],
    );
    expect(plans.last.entries.first.status, PlanEntryStatus.completed);
  },
  'acp/initialize-codelab-extensions': (user, _) {
    final ready = user.app.connectionState as ClientConnectionReady;
    // Согласованные расширения разобраны из `agentCapabilities._meta.codelab`
    // (spec acp-protocol-client «Объявление расширений CodeLab»). Состав
    // блока по итерациям ведёт фикстура протокольного исполнителя; `tasks`
    // есть в любой редакции.
    expect(ready.codelabExtensions.tasks, isTrue);
    // Фикстура объявляет `usage: {version: 1}` в ответе агента (D3, D21 Т7).
    expect(ready.codelabExtensions.usage, isTrue);
  },
  // Расширение usage (change `add-usage-extension`, задача 2.7a; spec
  // acp-golden-fixtures «Фикстуры расширения usage»; D2, D7, D21 Т7): ход
  // завершён, ядро клиента доставило три снимка `seq` 1…3, последний —
  // `trigger: turn`; уведомления не меняют автомат хода.
  'acp/prompt-usage-steps': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
    final usage = _usageOf(user);
    expect(usage.map((u) => u.params['seq']), [1, 2, 3]);
    expect(usage.last.params['trigger'], 'turn');
    expect(usage.map((u) => u.generation).toSet(), hasLength(1));
  },
  // Бюджет хода (change `add-desktop-usage-pane`, задача 3.1a; spec
  // acp-golden-fixtures «Клиентский прогон», D7): как у `prompt-usage-steps`,
  // но каждый снимок `step`/`turn` несёт `budget` в сырых `params`. Разбор
  // `SessionView.usage.budget` проверяет `codelab_client_core`
  // (`usage_fixture_test.dart`); здесь — только доставка ядром клиента.
  'acp/prompt-usage-budget': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
    final usage = _usageOf(user);
    expect(usage.map((u) => u.params['seq']), [1, 2, 3]);
    expect(usage.last.params['trigger'], 'turn');
    expect(usage.map((u) => u.params['budget']), everyElement(isA<Map>()));
    expect(usage.map((u) => u.generation).toSet(), hasLength(1));
  },
  // Запрос журнала usage (change `add-usage-ledger`, задача 3.5; spec
  // acp-golden-fixtures «Клиентский прогон журнала»; design.md D7, D9):
  // клиент после хода отправил `_codelab/session/usage/ledger` с теми же
  // параметрами, что в фикстуре (драйвер сверяет кадр), и получил сырой
  // результат: один ход, два шага.
  'acp/usage-ledger-request': (user, _) {
    expect(user.usageLedgerErrors, isEmpty);
    final reply = user.usageLedgerResults.single;
    // Результат — пара «сырой объект и поколение» (D9); читаем объект.
    final result = reply.result;
    expect(result['seq'], 3);
    expect((result['total'] as Map)['steps'], 2);
    expect(result['turns'], hasLength(1));
    expect(
      (((result['turns'] as List).single as Map)['steps'] as List),
      hasLength(2),
    );
    expect(reply.generation, isA<int>());
    // Запрос не меняет автомат хода.
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
    expect(_usageOf(user).map((u) => u.params['seq']), [1, 2, 3]);
  },
  // Вызов `agent` (change `add-subagents-and-tasks`, задача 2.1; spec
  // acp-golden-fixtures, acp-client-kit «Итог и хвост субагента»): клиент
  // видит ровно один вызов `think`, опознанный с первого кадра по
  // `_meta.codelab.subagent {id, type}` (D28); финальное обновление несёт
  // `summary` (D24). Вызовов ребёнка (`call_1/…`) у клиента без
  // `subagentToolCalls` нет.
  'acp/prompt-subagent-tool-call': (user, _) {
    final turn = _lastTurn(user);
    expect(turn.status, PromptTurnStatus.completed);

    final call = _toolCall(user, 'call_1');
    expect(call.kind, ToolKind.think);
    expect(call.status, ToolCallStatus.completed);
    expect(call.title, 'Subagent explore: Find auth code');
    expect(turn.toolCalls, hasLength(1));

    final first = turn.updates.whereType<ToolCallSessionUpdate>().first;
    expect(_subagentMeta(first.toolCall.meta), {
      'id': isA<String>(),
      'type': 'explore',
    });
    final last = turn.updates.whereType<ToolCallUpdateSessionUpdate>().last;
    final summary = _subagentMeta(last.toolCallUpdate.meta)?['summary'] as Map?;
    expect(summary?['toolCalls'], 3);
    expect(summary?['tokens'], {'input': 6000, 'output': 400});
  },
  // Дерево вызовов потомков (задача 5.1 `[client]`, spec acp-client-kit
  // «Дерево вызовов потомков»; design.md, D21, D47 Т8–Т9). Фикстуры ведёт
  // протокольный исполнитель (задача 5.1 `[protocol]`) и задаёт
  // `setup.clientCapabilities` с `subagentToolCalls`; проверка не зависит от
  // точного состава кадров: у каждого вызова с цепочкой `toolCallId` родитель
  // на проводе — цепочка без последнего звена (D8), а вызовы корня родителя
  // не имеют.
  'acp/prompt-subagent-tool-tree': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
    _expectParentChain(user.app.sessions.single);
  },
  // Реплей дерева в том же соединении (`session/load` после живого хода,
  // D47 Т7): дерево после загрузки тем же, без смены родителей.
  'acp/session-load-subagent-tool-tree': (user, _) {
    _expectParentChain(user.app.sessions.single);
  },
  // Запрос ребёнка (change `add-subagents-and-tasks`, задача 3.1 `[client]`;
  // spec acp-client-kit «Запрос одобрения от субагента», сценарий «Запрос
  // ребёнка не делает вызов вызовом agent»; design.md, D43 п. 1): клиент видит
  // один вызов `agent` `call_1`; запрос к `call_1/call_1` хранит сведения о
  // потомке у `ApprovalRequest`, а не в `subagentMeta` записи вызова, и не
  // меняет `subagentMeta` вызова `agent`. Красный до задачи 3.4: поля
  // `ApprovalRequest.subagentRequester` ещё нет; чтение через `dynamic`,
  // чтобы не ломать компиляцию остальных проверок корпуса в этом файле.
  'acp/prompt-subagent-permission': (user, _) {
    final turn = _lastTurn(user);
    expect(turn.status, PromptTurnStatus.completed);

    final agentCall = _toolCall(user, 'call_1');
    expect(agentCall.kind, ToolKind.think);
    expect(agentCall.status, ToolCallStatus.completed);
    // Метаданные вызова `agent` — id и тип ребёнка корня, итог; сведений
    // спрашивающего (`depth`, `parentToolCallId`) в них нет.
    expect(agentCall.subagentMeta?['type'], 'review');
    expect(agentCall.subagentMeta, isNot(contains('parentToolCallId')));
    expect(agentCall.subagentMeta, isNot(contains('depth')));

    final approval = turn.approvals.values.single;
    expect(approval.status, ApprovalStatus.selected);
    expect(approval.toolCall.id, const ToolCallId('call_1/call_1'));
    expect(approval.toolCall.subagentMeta, isNull);
    // ignore: avoid_dynamic_calls
    expect((approval as dynamic).subagentRequester, {
      'id': isA<String>(),
      'type': 'review',
      'description': 'Check the diff',
      'depth': 1,
      'path': isEmpty,
      'parentToolCallId': 'call_1',
    });
  },
  'acp/set-config-option-model': (user, _) {
    final model = user.app.sessions.single.configOptions!.singleWhere(
      (o) => o.id.value == 'model',
    );
    expect(model.currentValue.value, 'scripted/m2');
    expect(user.configResults, [isNull, isNotNull]);
  },
  // Корпус этапа 4 (design.md change `add-dart-agent-acp-server`, D8).
  'acp/prompt-streaming-text': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
  },
  'acp/prompt-thought-chunk': (user, _) {
    final turn = _lastTurn(user);
    expect(turn.status, PromptTurnStatus.completed);
    expect(turn.updates.whereType<AgentThoughtChunk>(), isNotEmpty);
  },
  // Причина остановки по бюджету (D10, D21 Т3, Т7): `_meta.codelab.
  // budgetExceeded` ответа попадает в итог хода.
  'acp/prompt-max-turn-requests': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.maxed);
    expect(_lastTurn(user).budgetExceeded, 'steps');
  },
  'acp/prompt-turn-budget-exceeded': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.maxed);
    expect(_lastTurn(user).budgetExceeded, 'tokens');
  },
  'acp/prompt-failed-provider-auth': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.failed);
    expect(user.promptErrors, hasLength(1));
  },
  'acp/prompt-provider-error': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.failed);
    expect(user.promptErrors, hasLength(1));
  },
  'acp/prompt-network-drop': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.failed);
    expect(user.promptErrors, hasLength(1));
  },
  'acp/prompt-cancel-mid-stream': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.cancelled);
  },
  'acp/prompt-parallel-tool-calls': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.completed);
    expect(_toolCall(user, 'call_2').status, ToolCallStatus.completed);
  },
  'acp/prompt-anthropic-tool-call': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.completed);
  },
  'acp/prompt-cancel-during-terminal': (user, result) {
    expect(_lastTurn(user).status, PromptTurnStatus.cancelled);
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.failed);
    expect(result.environment!.terminal.started.single.args, [
      '-c',
      'sleep 30',
    ]);
  },
  'acp/tool-write-permission-diff': (user, result) {
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
    expect(result.environment!.fileSystem.files['NOTES.md'], '# Notes\n');
  },
  'acp/tool-edit-exact-replace': (user, result) {
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.completed);
    expect(result.environment!.fileSystem.files['README.md'], '# bar\nbaz\n');
  },
  'acp/tool-edit-ambiguous-match-error': (user, result) {
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.failed);
    expect(result.environment!.fileSystem.files['README.md'], 'foo\nfoo\n');
  },
  'acp/tool-list-dir': (user, _) {
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.completed);
  },
  'acp/tool-search-content': (user, _) {
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.completed);
  },
  'acp/tool-invalid-args-error': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.failed);
  },
  'acp/tool-exec-terminal-env-array': (user, result) {
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.completed);
    expect(result.environment!.terminal.started.single.command, '/bin/sh');
  },
  'acp/permission-options-all-four': (user, _) {
    final turn = _lastTurn(user);
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.failed);
    expect(turn.approvals.values.single.status, ApprovalStatus.selected);
  },
  'acp/permission-outcome-cancelled': (user, _) {
    final turn = _lastTurn(user);
    expect(turn.status, PromptTurnStatus.completed);
    expect(turn.approvals.values.single.status, ApprovalStatus.cancelled);
  },
  'acp/permission-critical-pattern-in-bypass': (user, _) {
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.failed);
  },
  'acp/permission-agent-config-edit-critical': (user, _) {
    final turn = _lastTurn(user);
    expect(turn.approvals.values.single.critical, isTrue);
    expect(_toolCall(user, 'call_1').status, ToolCallStatus.failed);
    expect(turn.status, PromptTurnStatus.completed);
  },
  'acp/permission-allow-always-scoped': (user, result) {
    final turn = _lastTurn(user);
    expect(turn.approvals, hasLength(2));
    expect(result.environment!.fileSystem.files['README.md'], '# baz\n');
  },
  // Действия над сессией через расширение `sessionActions` (change
  // `add-session-management-actions`, задача 9.1): драйвер пишет коды отказов
  // агента в `sessionActionResults` (`null` — успех) и страницы `session/list`
  // в `sessionListPages`.
  'acp/session-rename': (user, _) {
    // id3 пустой title → -32602; id4 несуществующая → -32002; id5 успех (D5).
    expect(user.sessionActionResults.map((e) => e?.code), [
      -32602,
      -32002,
      null,
    ]);
    // Два `session/list`: до переименования и после (source user, SESM-6).
    expect(user.sessionListPages.map((p) => p.sessions.single.title), [
      'Почини тест парсера',
      'Release prep',
    ]);
  },
  'acp/session-archive': (user, _) {
    // id3 несуществующая → -32002; id4 archive true; id6 archive false (D5).
    expect(user.sessionActionResults.map((e) => e?.code), [-32002, null, null]);
    // Три `session/list`: признак агента latest-wins (false → true → false).
    expect(user.sessionListPages.map((p) => p.sessions.single.archived), [
      false,
      true,
      false,
    ]);
  },
  'acp/session-delete': (user, _) {
    final results = user.sessionActionResults;
    // id2 успех; id5 повтор идемпотентен; id6 не ULID → -32602; id9 занятая
    // сессия → -32602 с reason sessionBusy (D5).
    expect(results.map((e) => e?.code), [null, null, -32602, -32602]);
    expect(results[2]!.isBusy, isFalse);
    expect(results[3]!.isBusy, isTrue);
    // Единственный `session/list` после удаления пуст; `session/load`
    // удалённой сессии дал ошибку — tombstone её не воскрешает (D14).
    expect(user.sessionListPages.single.sessions, isEmpty);
    expect(user.sessionLoadErrors, hasLength(1));
  },
  'acp/session-info-title': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
    expect(
      _lastTurn(user).updates.whereType<SessionInfoUpdate>().single.title,
      'Почини тест в a_test.dart',
    );
  },
  'acp/compaction-long-session-continues': (user, _) {
    final turns = user.app.sessions.single.turns;
    expect(turns, hasLength(3));
    expect(turns.every((t) => t.status == PromptTurnStatus.completed), isTrue);
  },
  // Реплей `session/load` (change `add-client-session-load-replay`): история
  // заменяет прежние ходы и не выглядит выполняющейся (session-lifecycle §51).
  'acp/session-load-replay': (user, _) {
    final session = user.app.sessions.single;
    expect(session.status, SessionLifecycleStatus.active);
    expect(session.activeTurn, isNull);
    expect(session.title, 'Fixture');
    expect(session.modes?.currentModeId, const SessionModeId('standard'));
    final turn = session.turns.single;
    expect(turn.status, PromptTurnStatus.completed);
    expect(turn.prompt, const [ContentBlock.text(text: 'Что в README.md?')]);
    expect(
      turn.toolCalls[const ToolCallId('call_1')]?.status,
      ToolCallStatus.completed,
    );
    expect(
      turn.updates.whereType<AgentMessageChunk>().single.content,
      const ContentBlock.text(text: 'Один заголовок.'),
    );
  },
  'acp/session-load-interrupted-turn': (user, _) {
    final session = user.app.sessions.single;
    expect(session.id, const SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C'));
    expect(session.activeTurn, isNull);
    final turn = session.turns.single;
    expect(turn.prompt, const [ContentBlock.text(text: 'Прочитай a.txt')]);
    expect(
      turn.toolCalls[const ToolCallId('call_9')]?.status,
      ToolCallStatus.failed,
    );
  },
  'acp/config-effort-option': (user, _) {
    expect(user.configResults, [isNull, isNull, isNull]);
    final options = user.app.sessions.single.configOptions!;
    expect(
      options.singleWhere((o) => o.id.value == 'model').currentValue.value,
      'scripted/scripted-1',
    );
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
  },
  'acp/errors-unknown-session-update-tolerated': (user, _) {
    expect(_lastTurn(user).status, PromptTurnStatus.completed);
    expect(
      user.app.diagnostics.where((d) => d.severity == DiagnosticSeverity.error),
      isEmpty,
    );
  },
  // Незнакомый вид вызова и `switch_mode` (change `tolerate-unknown-tool-kind`,
  // D8; acp-golden-fixtures «Состояние после прогона»).
  'acp/tool-kind-unknown-tolerated': (user, _) {
    final turn = _lastTurn(user);
    expect(turn.status, PromptTurnStatus.completed);

    final future = _toolCall(user, 'call_future');
    expect(future.kind, ToolKind.other);
    expect(future.status, ToolCallStatus.completed);
    expect(future.riskLevel, ApprovalRiskLevel.unknown);

    final mode = _toolCall(user, 'call_switch_mode_001');
    expect(mode.kind, ToolKind.switchMode);
    expect(mode.riskLevel, ApprovalRiskLevel.unknown);

    // Хук выбирает `reject`, а не `cancelled`: запрос дошёл до пользователя.
    expect(turn.approvals.values.single.status, ApprovalStatus.selected);
    expect(
      user.app.diagnostics.where((d) => d.severity == DiagnosticSeverity.error),
      isEmpty,
    );
  },
};

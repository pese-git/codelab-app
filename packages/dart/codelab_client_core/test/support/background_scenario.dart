// Каркас сценариев вывода фоновых задач (задача 1.12a change
// `stream-background-job-output`, design.md D17): сессия `s1` на агенте с
// ручным временем, поиск `ToolCallView` вызова в ленте и вспомогательные
// кадры вызовов. Тест описывает сценарий телом [scenario]; каркас создаёт и
// освобождает рабочее пространство внутри зоны `ManualTimers`.

import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

import 'background_agent.dart';
import 'manual_timers.dart';

/// Контекст одного сценария.
final class Scenario {
  Scenario._(this.agent, this.timers, this.session, this._prompt);

  final BackgroundAgent agent;
  final ManualTimers timers;
  final SessionHandle session;
  final JsonRpcRequest _prompt;

  ClientWorkspace get workspace => agent.workspace;

  /// `ToolCallView` вызова [id] в ленте сессии `s1`; `null` — вызова нет.
  ToolCallView? call([String id = 'call_5']) {
    for (final item in session.current.transcript) {
      if (item is ToolCallItem && item.toolCallId == ToolCallId(id)) {
        return item.details;
      }
    }
    return null;
  }

  /// `backgroundOutput` вызова [id].
  BackgroundJobOutputView? output([String id = 'call_5']) =>
      call(id)?.backgroundOutput;

  /// Текст доступного вывода вызова [id]; провал теста, если вывод
  /// недоступен или его нет.
  String text([String id = 'call_5']) {
    final view = output(id);
    if (view is! BackgroundJobOutputViewAvailable) {
      fail('backgroundOutput вызова $id — $view, ожидался available');
    }
    return view.text;
  }

  /// Вызов `exec`, запустивший локальную задачу (`kind: local`).
  void startLocalJob({String id = 'call_5', String jobId = 'job_1'}) {
    agent.update('s1', execCall(id));
    agent.update('s1', execDone(id, jobId: jobId));
  }

  /// Завершает идущий ход ответом `end_turn`.
  Future<void> finishTurn() async {
    agent.transport.emitInbound(
      JsonRpcMessage.response(
        id: _prompt.id,
        result: const PromptResponse(stopReason: StopReason.endTurn).toJson(),
      ),
    );
    await pumpEventQueue();
  }

  /// Публикации сессии с момента вызова; подписка снимается [stop].
  ViewLog watch() => ViewLog._(session.view.toList_());

  /// Время вперёд на окно публикации и доставка отложенного.
  Future<void> settle() => agent.settle();
}

/// Даёт дойти микрозадачам доставки без сдвига времени ([Scenario.settle]
/// сдвигает окно, а этой функцией тест держит окно открытым).
Future<void> pumpMicrotasks() => pumpEventQueue();

/// Журнал публикаций `SessionHandle.view`.
final class ViewLog {
  ViewLog._(this._views);

  final List<SessionView> _views;

  List<SessionView> get views => List.unmodifiable(_views);
  int get count => _views.length;
}

extension on Stream<SessionView> {
  /// Накапливает события в список (синхронный broadcast `view`).
  List<SessionView> toList_() {
    final result = <SessionView>[];
    listen(result.add);
    return result;
  }
}

/// Вызов `exec` с блоком `terminal` и меткой фоновой задачи терминала
/// клиента (`kind: terminal`, модель A; показ — STO). [state] — метка
/// реплея `session/load`.
Map<String, Object?> terminalCall(
  String id, {
  required String terminalId,
  String? jobId,
  String? state,
}) => {
  ...execCall(id),
  'content': [
    {'type': 'terminal', 'terminalId': terminalId},
  ],
  if (jobId != null)
    '_meta': {
      'codelab': {
        'background': {'jobId': jobId, 'kind': 'terminal', 'state': ?state},
      },
    },
};

/// Тело сценария.
typedef ScenarioBody = Future<void> Function(Scenario s);

/// Описывает тест: агент с ручным временем, сессия `s1` с идущим ходом;
/// [body] получает [Scenario]. Освобождение — в любом случае.
void scenario(
  String name,
  ScenarioBody body, {
  AgentCapabilities capabilities = backgroundCapabilities,
  bool host = true,
  bool lateTransports = false,
  bool withSnapshots = false,
  bool withTerminalRunner = false,
}) {
  test(name, () async {
    final timers = ManualTimers();
    await timers.run(() async {
      final agent = BackgroundAgent(
        timers: timers,
        capabilities: capabilities,
        host: host,
        lateTransports: lateTransports,
        snapshots: withSnapshots ? CountingSnapshotStore() : null,
        terminalRunner: withTerminalRunner ? FakeTerminalProcessRunner() : null,
      );
      try {
        await agent.start();
        final session = await agent.newSession('s1');
        final promptSent = agent.next(sessionPromptMethod);
        unawaited(
          session.send('go').then<void>((_) {}, onError: (Object _) {}),
        );
        final prompt = await promptSent;
        await body(Scenario._(agent, timers, session, prompt));
      } finally {
        await agent.dispose();
      }
    });
  });
}

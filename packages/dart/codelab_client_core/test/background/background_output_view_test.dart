// Красные тесты 1.12a change `stream-background-job-output` (редакция
// 2026-12-14, замена тестов 1.12): вывод фоновых задач модели B в
// `ToolCallView.backgroundOutput` и `canStopBackground`; spec acp-client-kit
// «Вывод фоновых задач в клиенте» — сценарии «Вывод локальной задачи»,
// «Дубль, перекрытие и пропуск», «Догон после переподключения», «Поздний и
// чужой вывод», «Задача терминала клиента», «Агент без background», «Задача
// из журнала после session/load»; design.md D17, D20; `streaming.md` §8–§14.
//
// Красные до 1.13a: проектор не заполняет `ToolCallView.backgroundOutput`
// (заглушка поля в `transcript_item.dart`) — проверки падают по значению, а не
// по компиляции. Допущения по API (spec имён не задаёт):
//   * тип вывода — `BackgroundJobOutputView.available(text, truncated, status)`
//     | `.unavailable()` (рабочее имя; `BackgroundOutputView` занят прежней
//     формой WIP-коммита, которую 1.13a убирает);
//   * `ClientWorkspace.stopBackgroundJob(sessionId, toolCallId)` — заглушка
//     расширением в `support/background_agent.dart`;
//   * события журнала по отброшенным уведомлениям содержат в имени
//     `background`, без текста вывода.
//
// Порядок кадров задан прямыми `emitInbound`; время — `ManualTimers`.

import 'dart:async';
import 'dart:convert';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

import '../support/background_agent.dart';
import '../support/background_scenario.dart';

const _s1 = SessionId('s1');
const _call = ToolCallId('call_5');

const _running = TerminalStatusView.running();

BackgroundJobOutputView _available(
  String text, {
  bool truncated = false,
  TerminalStatusView status = _running,
}) => BackgroundJobOutputView.available(
  text: text,
  truncated: truncated,
  status: status,
);

/// Диагностика по `background` есть и не содержит [secret].
void _expectBackgroundDiagnosticWithout(Scenario s, String secret) {
  final entries = s.agent.logger.entries.where(
    (e) => (e.event ?? '').contains('background'),
  );
  expect(entries, isNotEmpty, reason: 'отброс обязан оставить диагностику');
  for (final entry in s.agent.logger.entries.where((e) => e.level != 'trace')) {
    expect('${entry.event}${entry.context}', isNot(contains(secret)));
  }
}

void main() {
  group('Вывод локальной задачи', () {
    scenario('output по offset и exit дают текст и статус exited с кодом 0; '
        'остановка после выхода недоступна; terminals пуст '
        '(фикстура acp/tool-exec-background-local-stream)', (s) async {
      s.startLocalJob();

      s.agent.output(offset: 0, text: 'hello\n');
      s.agent.output(offset: 6, text: 'world\n');
      await s.settle();

      expect(s.output(), _available('hello\nworld\n'));
      expect(
        s.call()!.canStopBackground,
        isTrue,
        reason: 'background согласован',
      );
      expect(s.call()!.terminals, isEmpty);

      s.agent.exit(state: 'exited', exitCode: 0, outputBytes: 12);
      await s.settle();

      expect(
        s.output(),
        _available(
          'hello\nworld\n',
          status: const TerminalStatusView.exited(exitCode: 0),
        ),
      );
      expect(s.call()!.canStopBackground, isFalse);
    });

    scenario(
      'вызов без метки и без блока terminal: вывода нет, остановки нет',
      (s) async {
        s.agent.update('s1', execCall('call_5'));
        s.agent.update('s1', execDone('call_5'));
        await s.settle();

        expect(s.call()!.backgroundOutput, isNull);
        expect(s.call()!.canStopBackground, isFalse);
      },
    );

    scenario('два вызова ведут два независимых представления по jobId', (
      s,
    ) async {
      s.startLocalJob();
      s.startLocalJob(id: 'call_6', jobId: 'job_2');

      s.agent.output(offset: 0, text: 'one\n');
      s.agent.output(
        toolCallId: 'call_6',
        jobId: 'job_2',
        offset: 0,
        text: 'two\n',
      );
      await s.settle();

      expect(s.text(), 'one\n');
      expect(s.text('call_6'), 'two\n');
    });

    scenario('exit с killed несёт сигнал в статус; незнакомое state — тоже '
        'завершено (forward compatibility, D18)', (s) async {
      s.startLocalJob();
      s.startLocalJob(id: 'call_6', jobId: 'job_2');
      s.agent.output(offset: 0, text: 'x\n');

      s.agent.exit(state: 'killed', exitCode: null, signal: 'SIGTERM');
      s.agent.exit(
        toolCallId: 'call_6',
        jobId: 'job_2',
        state: 'someFutureState',
        exitCode: null,
      );
      await s.settle();

      expect(
        s.output(),
        _available(
          'x\n',
          status: const TerminalStatusView.exited(signal: 'SIGTERM'),
        ),
      );
      final future = s.output('call_6');
      expect(future, isA<BackgroundJobOutputViewAvailable>());
      expect(
        (future! as BackgroundJobOutputViewAvailable).status,
        isA<TerminalStatusViewExited>(),
      );
      expect(s.call()!.canStopBackground, isFalse);
      expect(s.call('call_6')!.canStopBackground, isFalse);
    });

    scenario('остановка локальной задачи: kill с sessionId и jobId, после exit '
        'с сигналом остановка недоступна и вывод сохранён', (s) async {
      s.startLocalJob();
      s.agent.output(offset: 0, text: 'x\n');
      await s.settle();

      final kill = s.agent.next('_codelab/background/kill');
      final stopping = s.workspace.stopBackgroundJob(_s1, _call);
      final request = await kill;

      expect(request.params, {'sessionId': 's1', 'jobId': 'job_1'});
      s.agent.respond(request, const {'state': 'killed'});
      await stopping;
      s.agent.exit(state: 'killed', exitCode: null, signal: 'SIGTERM');
      await s.settle();

      expect(
        s.output(),
        _available(
          'x\n',
          status: const TerminalStatusView.exited(signal: 'SIGTERM'),
        ),
      );
      expect(s.call()!.canStopBackground, isFalse);
    });

    scenario('stopBackgroundJob при canStopBackground == false запроса не '
        'отправляет: завершённая задача, чужая и неизвестная сессия', (
      s,
    ) async {
      s.startLocalJob();
      s.agent.output(offset: 0, text: 'x\n');
      s.agent.exit();
      await s.settle();
      s.agent.transport.drainSentMessages();

      // Итог (ошибка или результат) spec не оговаривает; запроса быть
      // не должно.
      for (final (session, call) in [
        (_s1, _call),
        (const SessionId('other'), _call),
        (_s1, const ToolCallId('no-such-call')),
      ]) {
        await s.workspace
            .stopBackgroundJob(session, call)
            .then<void>((_) {}, onError: (Object _) {});
      }

      expect(
        s.agent.transport.sentMessages.whereType<JsonRpcRequest>().where(
          (r) => r.method == '_codelab/background/kill',
        ),
        isEmpty,
      );
    });

    scenario('ToolCallView — единственный путь вывода: публичного '
        'SessionView.backgroundOutputs нет (D17)', (s) async {
      s.startLocalJob();
      s.agent.output(offset: 0, text: 'x\n');
      await s.settle();

      // Поле убирает 1.13a; проверка не обращается к нему как к члену,
      // чтобы тест компилировался и до, и после.
      expect(
        s.session.current.toString(),
        isNot(contains('backgroundOutputs')),
      );
    });
  });

  group('Дубль, перекрытие и пропуск', () {
    Future<void> prepared(Scenario s) async {
      s.startLocalJob();
      // 12 принятых байт: `hello\nworld\n`.
      s.agent.output(offset: 0, text: 'hello\nworld\n');
      await s.settle();
    }

    scenario('перекрытие: принимается только новый хвост; точный повтор не '
        'меняет текст и не создаёт ревизию', (s) async {
      await prepared(s);

      s.agent.output(offset: 6, text: 'world\nagain\n');
      await s.settle();
      expect(s.text(), 'hello\nworld\nagain\n');

      final revision = s.session.current.revision;
      s.agent.output(offset: 6, text: 'world\nagain\n');
      await s.settle();

      expect(s.text(), 'hello\nworld\nagain\n');
      expect(
        s.session.current.revision,
        revision,
        reason: 'отброшенное уведомление состояние не меняет (§9)',
      );
    });

    scenario('пропуск: принятый текст отбрасывается, truncated: true; '
        'следующий подряд offset пропуска не даёт и флаг остаётся', (s) async {
      await prepared(s);
      s.agent.output(offset: 6, text: 'world\nagain\n'); // принято 18 байт
      s.agent.output(offset: 6, text: 'world\nagain\n'); // повтор
      s.agent.output(offset: 40, text: 'tail\n');
      await s.settle();

      expect(s.output(), _available('tail\n', truncated: true));

      // `tail\n` занимает байты 40..44, следующее — с 45.
      s.agent.output(offset: 45, text: 'more\n');
      await s.settle();

      expect(s.output(), _available('tail\nmore\n', truncated: true));
    });

    scenario('offset считается в байтах UTF-8, а не в символах', (s) async {
      s.startLocalJob(id: 'call_7', jobId: 'job_7');
      s.agent.output(
        toolCallId: 'call_7',
        jobId: 'job_7',
        offset: 0,
        text: 'ёж\n',
      );
      s.agent.output(
        toolCallId: 'call_7',
        jobId: 'job_7',
        offset: utf8.encode('ёж\n').length,
        text: 'ok\n',
      );
      await s.settle();

      expect(s.output('call_7'), _available('ёж\nok\n'));
    });

    scenario('exit применяется один раз; output после exit отбрасывается', (
      s,
    ) async {
      await prepared(s);
      s.agent.exit(state: 'exited', exitCode: 0, outputBytes: 12);
      await s.settle();
      final revision = s.session.current.revision;

      s.agent.exit(state: 'killed', exitCode: 137);
      s.agent.output(offset: 12, text: 'late\n');
      await s.settle();

      expect(
        s.output(),
        _available(
          'hello\nworld\n',
          status: const TerminalStatusView.exited(exitCode: 0),
        ),
      );
      expect(s.session.current.revision, revision);
    });

    for (final (name, params) in <(String, Map<String, Object?>)>[
      ('offset отрицательный', {'offset': -1}),
      ('offset не целое число', {'offset': '12'}),
      ('offset дробный', {'offset': 12.5}),
      ('нет offset', {'offset': null}),
      ('text не строка', {'text': 5}),
      ('нет jobId', {'jobId': null}),
    ]) {
      scenario('уведомление неверной формы ($name) игнорируется с диагностикой '
          'без текста', (s) async {
        await prepared(s);
        final revision = s.session.current.revision;
        s.agent.logger.entries.clear();

        s.agent.output(offset: 12, text: secretLine, params: params);
        await s.settle();

        expect(s.text(), 'hello\nworld\n');
        expect(s.session.current.revision, revision);
        _expectBackgroundDiagnosticWithout(s, secretLine);
      });
    }

    scenario(
      'text больше 64 КиБ игнорируется целиком, диагностика без текста',
      (s) async {
        await prepared(s);
        final revision = s.session.current.revision;
        s.agent.logger.entries.clear();

        s.agent.output(offset: 12, text: 'x' * (64 * 1024 + 1));
        await s.settle();

        expect(s.text(), 'hello\nworld\n');
        expect(s.session.current.revision, revision);
        _expectBackgroundDiagnosticWithout(s, 'x' * 100);
      },
    );

    scenario('text ровно 64 КиБ принимается', (s) async {
      await prepared(s);

      s.agent.output(offset: 12, text: 'y' * (64 * 1024));
      await s.settle();

      // Уведомление принято целиком, а показ ограничен хвостом 65 536
      // символов (D17): «hello\nworld\n» вытеснены, хвост — по границе
      // строки (символ перед ним `\n`), `truncated: true`.
      expect(s.output(), _available('y' * (64 * 1024), truncated: true));
    });
  });

  group('Догон после переподключения', () {
    scenario(
      'reconnect и session/load: агент шлёт вывод с начала кольца — '
      'текст без повтора и без truncated',
      (s) async {
        s.startLocalJob();
        s.agent.output(offset: 0, text: 'hello\n');
        await s.settle();

        s.agent.restartAgent();
        final load = s.agent.next(sessionLoadMethod);
        final reconnecting = s.workspace.reconnect();
        final request = await load;
        // Реплей `session/load`: вызов с меткой и состоянием задачи.
        s.agent.update('s1', replayCall('call_5', jobId: 'job_1'));
        s.agent.respond(request, const <String, Object?>{});
        await reconnecting;

        // Догон: вывод с начала кольца, после ответа на `session/load`.
        s.agent.output(offset: 0, text: 'hello\nworld\n');
        await s.settle();

        expect(s.output(), _available('hello\nworld\n'));
        expect(s.call()!.canStopBackground, isTrue);
      },
      capabilities: backgroundLoadCapabilities,
      lateTransports: true,
    );

    scenario('session/load открытой сессии: принятое переживает реплей, догон '
        'сливается без удвоения', (s) async {
      s.startLocalJob();
      s.agent.output(offset: 0, text: 'hello\n');
      await s.settle();

      final load = s.agent.next(sessionLoadMethod);
      final loading = s.workspace.loadSession(_s1, cwd: '/work');
      final request = await load;
      s.agent.update('s1', replayCall('call_5', jobId: 'job_1'));
      s.agent.respond(request, const <String, Object?>{});
      await loading;
      await s.settle();
      expect(s.text(), 'hello\n');

      s.agent.output(offset: 0, text: 'hello\nworld\n');
      s.agent.exit(state: 'exited', exitCode: 0, outputBytes: 12);
      await s.settle();

      expect(
        s.output(),
        _available(
          'hello\nworld\n',
          status: const TerminalStatusView.exited(exitCode: 0),
        ),
      );
    }, capabilities: backgroundLoadCapabilities);

    scenario(
      'уведомление прежнего соединения после замены транспорта не меняет '
      'представление (§9)',
      (s) async {
        s.startLocalJob();
        s.agent.output(offset: 0, text: 'hello\n');
        await s.settle();
        final previous = s.agent.opened.single;

        s.agent.restartAgent();
        final load = s.agent.next(sessionLoadMethod);
        final reconnecting = s.workspace.reconnect();
        final request = await load;
        // Реплей истории: без него вызова нет в транскрипте, а
        // `ToolCallView` — единственный путь вывода (D17).
        s.agent.update('s1', replayCall('call_5', jobId: 'job_1'));
        s.agent.respond(request, const <String, Object?>{});
        await reconnecting;
        await s.settle();
        final revision = s.session.current.revision;

        previous.emitInbound(
          JsonRpcMessage.notification(
            method: '_codelab/background/output',
            params: {
              'sessionId': 's1',
              'toolCallId': 'call_5',
              'jobId': 'job_1',
              'offset': 6,
              'text': 'old agent\n',
            },
          ),
        );
        await s.settle();

        expect(s.text(), 'hello\n');
        expect(s.session.current.revision, revision);
      },
      capabilities: backgroundLoadCapabilities,
      lateTransports: true,
    );
  });

  group('Поздний и чужой вывод', () {
    scenario('output после exit той же задачи представление не меняет', (
      s,
    ) async {
      s.startLocalJob();
      s.agent.output(offset: 0, text: 'done\n');
      s.agent.exit(state: 'exited', exitCode: 0, outputBytes: 5);
      await s.settle();
      final revision = s.session.current.revision;

      s.agent.output(offset: 5, text: 'late\n');
      await s.settle();

      expect(s.text(), 'done\n');
      expect(s.session.current.revision, revision);
    });

    scenario(
      'output сессии, которой нет в клиенте: игнорируется с диагностикой '
      'без текста',
      (s) async {
        s.startLocalJob();
        s.agent.output(offset: 0, text: 'mine\n');
        await s.settle();
        final revision = s.session.current.revision;
        s.agent.logger.entries.clear();

        s.agent.output(
          sessionId: 'unknown-session',
          offset: 0,
          text: secretLine,
        );
        s.agent.exit(sessionId: 'unknown-session');
        await s.settle();

        expect(s.output(), _available('mine\n'));
        expect(s.session.current.revision, revision);
        _expectBackgroundDiagnosticWithout(s, secretLine);
      },
    );

    scenario('output закрытой в клиенте сессии: не воскрешает состояние', (
      s,
    ) async {
      s.startLocalJob();
      s.agent.output(offset: 0, text: 'mine\n');
      await s.settle();

      final delete = s.agent.next('_codelab/session/delete');
      final deleting = s.workspace.deleteSession(_s1);
      s.agent.respond(await delete, const <String, Object?>{});
      await deleting;
      s.agent.logger.entries.clear();

      s.agent.output(offset: 5, text: secretLine);
      s.agent.exit();
      await s.settle();

      expect(s.workspace.current.sessions.where((x) => x.id == _s1), isEmpty);
      _expectBackgroundDiagnosticWithout(s, secretLine);
    }, capabilities: backgroundDeletableCapabilities);

    scenario('output известной сессии, но с jobId, которого нет в метках '
        'вызовов, игнорируется', (s) async {
      s.startLocalJob();
      s.agent.output(offset: 0, text: 'mine\n');
      await s.settle();
      final revision = s.session.current.revision;

      s.agent.output(
        jobId: 'job_404',
        toolCallId: 'call_404',
        offset: 0,
        text: 'x',
      );
      await s.settle();

      expect(s.output(), _available('mine\n'));
      expect(s.call('call_404'), isNull);
      expect(s.session.current.revision, revision);
    });

    scenario(
      'состояние на пару (sessionId, jobId): тот же jobId в другой сессии '
      'не смешивается',
      (s) async {
        s.startLocalJob();
        final other = await s.agent.newSession('s2');
        // Вызовы принимает только идущий ход.
        final prompt = s.agent.next(sessionPromptMethod);
        unawaited(other.send('go').then<void>((_) {}, onError: (Object _) {}));
        await prompt;
        s.agent.update('s2', execCall('call_5'));
        s.agent.update('s2', execDone('call_5', jobId: 'job_1'));

        s.agent.output(sessionId: 's2', offset: 0, text: 'second\n');
        s.agent.output(offset: 0, text: 'first\n');
        await s.settle();

        expect(s.output(), _available('first\n'));
        expect(
          other.current.transcript
              .whereType<ToolCallItem>()
              .single
              .details!
              .backgroundOutput,
          _available('second\n'),
        );
      },
    );
  });

  group('Задача терминала клиента (модель A, показ — STO)', () {
    Future<void> openTerminal(Scenario s, {String jobId = 'job_2'}) async {
      s.agent.transport.emitInbound(
        JsonRpcMessage.request(
          id: const JsonRpcId.integer(77),
          method: terminalCreateMethod,
          params: const CreateTerminalRequest(
            sessionId: _s1,
            command: 'cmd',
          ).toJson(),
        ),
      );
      await s.settle();
      expect(
        s.agent.terminalRunner!.handles,
        hasLength(1),
        reason: 'предусловие',
      );
      s.agent.update(
        's1',
        terminalCall('call_5', terminalId: 'term-77', jobId: jobId),
      );
      await s.settle();
    }

    scenario('блок terminal и kind terminal: terminals — снимок STO, '
        'backgroundOutput null, canStopBackground true; после выхода '
        'процесса — false', (s) async {
      await openTerminal(s);
      s.agent.terminalRunner!.handles.single.appendOutput('building…\n');
      await s.settle();

      var view = s.call()!;
      expect(view.terminals, [
        const TerminalOutputView.available(
          terminalId: 'term-77',
          text: 'building…\n',
          truncated: false,
          status: TerminalStatusView.running(),
        ),
      ]);
      expect(view.backgroundOutput, isNull);
      expect(view.canStopBackground, isTrue);

      s.agent.terminalRunner!.handles.single.exit(exitCode: 0);
      await s.settle();

      view = s.call()!;
      expect(
        (view.terminals.single as TerminalOutputViewAvailable).status,
        const TerminalStatusView.exited(exitCode: 0),
      );
      expect(view.backgroundOutput, isNull);
      expect(view.canStopBackground, isFalse);
    }, withTerminalRunner: true);

    scenario('stopBackgroundJob вызова kind terminal отправляет '
        '_codelab/background/kill с jobId метки', (s) async {
      await openTerminal(s);

      final kill = s.agent.next('_codelab/background/kill');
      final stopping = s.workspace.stopBackgroundJob(_s1, _call);
      final request = await kill;

      expect(request.params, {'sessionId': 's1', 'jobId': 'job_2'});
      s.agent.respond(request, const {'state': 'killed'});
      await stopping;
    }, withTerminalRunner: true);

    scenario('случайный output по jobId терминала клиента не создаёт вывода '
        'модели B: поток для kind terminal не ожидается', (s) async {
      await openTerminal(s);
      s.agent.logger.entries.clear();

      s.agent.output(jobId: 'job_2', offset: 0, text: secretLine);
      await s.settle();

      expect(s.call()!.backgroundOutput, isNull);
      expect(s.call()!.terminals, hasLength(1));
      _expectBackgroundDiagnosticWithout(s, secretLine);
    }, withTerminalRunner: true);

    scenario('реплей без снимка: canStopBackground по state метки — running '
        'останавливается, exited — нет; terminals unavailable', (s) async {
      for (final (state, canStop) in [
        ('running', true),
        ('exited', false),
        ('lost', false),
      ]) {
        final load = s.agent.next(sessionLoadMethod);
        final loading = s.workspace.loadSession(_s1, cwd: '/work');
        final request = await load;
        s.agent.update(
          's1',
          terminalCall(
            'call_5',
            terminalId: 't9',
            jobId: 'job_2',
            state: state,
          ),
        );
        s.agent.respond(request, const <String, Object?>{});
        await loading;
        await s.settle();

        expect(s.call()!.terminals, [
          const TerminalOutputView.unavailable(terminalId: 't9'),
        ], reason: 'STO не привязывает снимки реплея (D4 STO)');
        expect(s.call()!.backgroundOutput, isNull);
        expect(s.call()!.backgroundLost, state == 'lost');
        expect(s.call()!.canStopBackground, canStop, reason: 'state $state');
      }
    }, capabilities: backgroundLoadCapabilities);
  });

  group('Агент без background', () {
    scenario('только блок terminal: terminals — снимок, backgroundOutput null, '
        'canStopBackground false, stopBackgroundJob kill не отправляет', (
      s,
    ) async {
      s.agent.update('s1', execCall('call_5'));
      s.agent.update('s1', execDone('call_5', terminalId: 't1'));
      await s.settle();

      expect(s.call()!.terminals, hasLength(1));
      expect(s.call()!.backgroundOutput, isNull);
      expect(s.call()!.canStopBackground, isFalse);

      s.agent.transport.drainSentMessages();
      // Итог (ошибка или результат) spec не оговаривает; запроса быть не
      // должно.
      await s.workspace
          .stopBackgroundJob(_s1, _call)
          .then<void>((_) {}, onError: (Object _) {});
      expect(
        s.agent.transport.sentMessages.whereType<JsonRpcRequest>().where(
          (r) => r.method == '_codelab/background/kill',
        ),
        isEmpty,
      );
    }, capabilities: const AgentCapabilities());

    scenario(
      'агент не согласовал background, но прислал output: не принимается, '
      'диагностика без текста',
      (s) async {
        s.agent.update('s1', execCall('call_5'));
        s.agent.update('s1', execDone('call_5', terminalId: 't1'));
        s.agent.logger.entries.clear();

        s.agent.output(offset: 0, text: secretLine);
        await s.settle();

        expect(s.call()!.backgroundOutput, isNull);
        for (final entry in s.agent.logger.entries) {
          expect('${entry.event}${entry.context}', isNot(contains(secretLine)));
        }
      },
      capabilities: const AgentCapabilities(),
    );

    scenario(
      'хост не включил показ (CLI): ключ не объявлен, вывода и остановки '
      'нет',
      (s) async {
        s.startLocalJob();

        s.agent.output(offset: 0, text: 'x\n');
        await s.settle();

        expect(s.call()!.backgroundOutput, isNull);
        expect(s.call()!.canStopBackground, isFalse);
      },
      host: false,
    );
  });

  group('Задача из журнала после session/load', () {
    scenario('метка со state interrupted без output и exit: backgroundOutput '
        'unavailable, canStopBackground false', (s) async {
      final load = s.agent.next(sessionLoadMethod);
      final loading = s.workspace.loadSession(_s1, cwd: '/work');
      final request = await load;
      s.agent.update(
        's1',
        replayCall('call_3', jobId: 'job_3', state: 'interrupted'),
      );
      s.agent.respond(request, const <String, Object?>{});
      await loading;
      await s.settle();

      expect(
        s.call('call_3')!.backgroundOutput,
        const BackgroundJobOutputView.unavailable(),
      );
      expect(s.call('call_3')!.canStopBackground, isFalse);
    }, capabilities: backgroundLoadCapabilities);

    scenario('state running в реплее: вывод ещё не пришёл — не unavailable, '
        'остановка доступна; приход догона даёт available', (s) async {
      final load = s.agent.next(sessionLoadMethod);
      final loading = s.workspace.loadSession(_s1, cwd: '/work');
      final request = await load;
      s.agent.update('s1', replayCall('call_3', jobId: 'job_3'));
      s.agent.respond(request, const <String, Object?>{});
      await loading;
      await s.settle();

      expect(
        s.call('call_3')!.backgroundOutput,
        isNot(const BackgroundJobOutputView.unavailable()),
      );
      expect(s.call('call_3')!.canStopBackground, isTrue);

      s.agent.output(
        toolCallId: 'call_3',
        jobId: 'job_3',
        offset: 0,
        text: 'again\n',
      );
      await s.settle();

      expect(s.output('call_3'), _available('again\n'));
    }, capabilities: backgroundLoadCapabilities);
  });
}

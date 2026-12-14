// Представление вывода фоновых задач в клиентском ядре (задача 1.12 change
// `stream-background-job-output`; spec acp-client-kit «Вывод фоновых задач в
// клиенте»: «Вывод локальной задачи», «Дубль, перекрытие и пропуск», «Догон
// после переподключения», «Поздний и чужой вывод», «Терминал клиента», «Агент
// без background», «Управляющие символы и секреты без маскирования»;
// design.md D14, D17, D18; `streaming.md` §8–§14).
//
// Красные тесты: файл не компилируется, пока нет задач 1.11 и 1.13. Допущения
// по API (spec имён не задаёт; выбраны по образцу `SessionView.usage`,
// `SubagentCallView` и `SessionOperationsProvider`):
//   * `AcpClientApplication(showBackgroundOutput:)` — флаг хоста (см. тест
//     `codelab_client_acp`);
//   * `SessionView.backgroundOutputs` — `Map<ToolCallId, BackgroundOutputView>`
//     по вызову `exec`, запустившему задачу: UI находит представление по
//     `toolCallId` своей карточки, `_meta` не разбирает (D17). Вызова без
//     источника вывода в карте нет;
//   * `BackgroundOutputView`: `source` (закрытая иерархия
//     `AgentStreamSource(jobId)` | `ClientTerminalSource(terminalId)`),
//     `segments` (`BackgroundTextSegment(text)` | `BackgroundGapSegment()` —
//     типизированный элемент «вывод пропущен», текст локализует UI), `text`
//     (склейка текстовых сегментов), `exit` (`BackgroundExitView?` с
//     `state`, `exitCode`, `signal`; `null` — работает), `isFinished`,
//     `canStop`;
//   * `SessionHandle.stopBackgroundJob(ToolCallId)` — действие остановки;
//     при `canStop == false` бросает `ClientWorkspaceException` без запроса;
//   * события журнала по отброшенным уведомлениям содержат в имени
//     `background` (например `background.dropped`), уровень debug или
//     warning, без текста вывода.
//
// Порядок кадров задан прямыми `emitInbound`, без таймеров.

import 'dart:async';
import 'dart:convert';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

import '../support/background_agent.dart';

const _call = ToolCallId('call_5');

/// Разделитель «вывод пропущен» в плоском виде сегментов.
const _gap = #gap;

/// Сегменты в плоском виде: соседние текстовые сливаются (разбиение на
/// куски по уведомлениям — деталь реализации), пропуск — [_gap].
List<Object> _flat(BackgroundOutputView view) {
  final result = <Object>[];
  final buffer = StringBuffer();
  void flush() {
    if (buffer.isNotEmpty) {
      result.add(buffer.toString());
      buffer.clear();
    }
  }

  for (final segment in view.segments) {
    switch (segment) {
      case BackgroundTextSegment(:final text):
        buffer.write(text);
      case BackgroundGapSegment():
        flush();
        result.add(_gap);
    }
  }
  flush();
  return result;
}

/// Символы C0 и C1, кроме `\n` и `\t` (D18).
final _forbidden = RegExp(r'[\u0000-\u0008\u000B-\u001F\u007F-\u009F]');

void main() {
  late BackgroundAgent agent;
  late SessionHandle session;

  tearDown(() => agent.dispose());

  /// Подключает агента, открывает сессию `s1` и ход (кадры вызова приходят
  /// внутри хода, как у живого агента).
  Future<void> open({
    AgentCapabilities capabilities = backgroundCapabilities,
    bool host = true,
    bool lateTransports = false,
  }) async {
    agent = BackgroundAgent(
      capabilities: capabilities,
      host: host,
      lateTransports: lateTransports,
    );
    await agent.start();
    session = await agent.newSession('s1');
    final prompt = agent.next(sessionPromptMethod);
    unawaited(session.send('go').then<void>((_) {}, onError: (Object _) {}));
    await prompt;
  }

  /// Вызов `exec` с меткой локальной задачи `job_1`.
  void startLocalJob({String id = 'call_5', String jobId = 'job_1'}) {
    agent.update('s1', execCall(id));
    agent.update('s1', execDone(id, jobId: jobId));
  }

  BackgroundOutputView? view([ToolCallId id = _call]) =>
      session.current.backgroundOutputs[id];

  void expectNoTextInLogs(String text) {
    for (final entry in agent.logger.entries.where((e) => e.level != 'trace')) {
      expect('${entry.event}${entry.context}', isNot(contains(text)));
    }
  }

  group('Вывод локальной задачи', () {
    setUp(open);

    test('output по offset и exit дают текст, источник «поток агента» и '
        'состояние «завершено, код 0»; остановка после выхода недоступна '
        '(фикстура acp/tool-exec-background-local-stream)', () {
      startLocalJob();

      agent.output(offset: 0, text: 'hello\n');
      agent.output(offset: 6, text: 'world\n');

      var current = view()!;
      expect(current.source, isA<AgentStreamSource>());
      expect((current.source as AgentStreamSource).jobId, 'job_1');
      expect(current.text, 'hello\nworld\n');
      expect(current.exit, isNull);
      expect(current.isFinished, isFalse);
      expect(current.canStop, isTrue, reason: 'background согласован');

      agent.exit(state: 'exited', exitCode: 0, outputBytes: 12);

      current = view()!;
      expect(current.text, 'hello\nworld\n');
      expect(current.isFinished, isTrue);
      expect(current.exit?.state, 'exited');
      expect(current.exit?.exitCode, 0);
      expect(current.canStop, isFalse);
    });

    test('вызов без метки и без блока terminal: живого вывода нет', () {
      agent.update('s1', execCall('call_5'));
      agent.update('s1', execDone('call_5'));

      expect(view(), isNull);
      expect(session.current.backgroundOutputs, isEmpty);
    });

    test('два вызова ведут два независимых представления по jobId', () {
      startLocalJob();
      startLocalJob(id: 'call_6', jobId: 'job_2');

      agent.output(offset: 0, text: 'one\n');
      agent.output(
        toolCallId: 'call_6',
        jobId: 'job_2',
        offset: 0,
        text: 'two\n',
      );

      expect(view()!.text, 'one\n');
      expect(view(const ToolCallId('call_6'))!.text, 'two\n');
    });

    test('exit с state killed и новое незнакомое state показываются как '
        'завершено (forward compatibility, D18)', () {
      startLocalJob();
      agent.output(offset: 0, text: 'x\n');

      agent.exit(state: 'someFutureState', exitCode: null);

      expect(view()!.isFinished, isTrue);
      expect(view()!.canStop, isFalse);
    });

    test('остановка: уходит _codelab/background/kill с sessionId и jobId, '
        'после exit действие недоступно', () async {
      startLocalJob();
      agent.output(offset: 0, text: 'x\n');

      final kill = agent.next('_codelab/background/kill');
      final stopping = session.stopBackgroundJob(_call);
      final request = await kill;

      expect(request.params, {'sessionId': 's1', 'jobId': 'job_1'});
      agent.respond(request, const {'state': 'killed'});
      await stopping;
      agent.exit(state: 'killed', exitCode: null);

      expect(view()!.isFinished, isTrue);
      expect(view()!.exit?.state, 'killed');
      expect(view()!.canStop, isFalse);
    });
  });

  group('Дубль, перекрытие и пропуск', () {
    setUp(() async {
      await open();
      startLocalJob();
      // 12 принятых байт: `hello\nworld\n`.
      agent.output(offset: 0, text: 'hello\nworld\n');
    });

    test('перекрытие: принимается только новый хвост; точный повтор не '
        'меняет текст и не создаёт ревизию', () {
      agent.output(offset: 6, text: 'world\nagain\n');

      expect(view()!.text, 'hello\nworld\nagain\n');

      final revision = session.current.revision;
      agent.output(offset: 6, text: 'world\nagain\n');

      expect(view()!.text, 'hello\nworld\nagain\n');
      expect(
        session.current.revision,
        revision,
        reason: 'отброшенное уведомление состояние не меняет (§9)',
      );
    });

    test('пропуск: offset больше принятого даёт элемент «вывод пропущен» '
        'перед текстом; следующий подряд offset пропуска не даёт', () {
      agent.output(offset: 6, text: 'world\nagain\n'); // принято 18 байт
      agent.output(offset: 6, text: 'world\nagain\n'); // повтор

      agent.output(offset: 40, text: 'tail\n');

      expect(_flat(view()!), ['hello\nworld\nagain\n', _gap, 'tail\n']);

      // `tail\n` занимает байты 40..44, следующее — с 45.
      agent.output(offset: 45, text: 'more\n');

      expect(_flat(view()!), ['hello\nworld\nagain\n', _gap, 'tail\nmore\n']);
    });

    test('offset считается в байтах UTF-8, а не в символах', () {
      startLocalJob(id: 'call_7', jobId: 'job_7');
      // `ёж\n` — 5 байт.
      agent.output(
        toolCallId: 'call_7',
        jobId: 'job_7',
        offset: 0,
        text: 'ёж\n',
      );
      agent.output(
        toolCallId: 'call_7',
        jobId: 'job_7',
        offset: utf8.encode('ёж\n').length,
        text: 'ok\n',
      );

      expect(_flat(view(const ToolCallId('call_7'))!), ['ёж\nok\n']);
    });

    test('exit применяется один раз; output после exit отбрасывается', () {
      agent.exit(state: 'exited', exitCode: 0, outputBytes: 12);
      final revision = session.current.revision;

      agent.exit(state: 'killed', exitCode: 137);
      agent.output(offset: 12, text: 'late\n');

      expect(view()!.exit?.state, 'exited');
      expect(view()!.exit?.exitCode, 0);
      expect(view()!.text, 'hello\nworld\n');
      expect(session.current.revision, revision);
    });

    for (final (name, params) in <(String, Map<String, Object?>)>[
      ('offset отрицательный', {'offset': -1}),
      ('offset не целое число', {'offset': '12'}),
      ('offset дробный', {'offset': 12.5}),
      ('нет offset', {'offset': null}),
      ('text не строка', {'text': 5}),
    ]) {
      test('уведомление неверной формы ($name) игнорируется с диагностикой '
          'без текста', () {
        final revision = session.current.revision;
        agent.logger.entries.clear();

        agent.output(
          offset: 12,
          text: secretLine,
          // Параметры перекрывают значения по умолчанию; `null` удаляет поле.
          params: params,
        );

        expect(view()!.text, 'hello\nworld\n');
        expect(session.current.revision, revision);
        expect(
          agent.logger.entries.where(
            (e) => (e.event ?? '').contains('background'),
          ),
          isNotEmpty,
        );
        expectNoTextInLogs(secretLine);
      });
    }

    test('нет jobId — игнорируется с диагностикой без текста', () {
      final revision = session.current.revision;
      agent.logger.entries.clear();

      agent.output(offset: 12, text: secretLine, params: const {'jobId': null});

      expect(view()!.text, 'hello\nworld\n');
      expect(session.current.revision, revision);
      expectNoTextInLogs(secretLine);
      expect(
        agent.logger.entries.where(
          (e) => (e.event ?? '').contains('background'),
        ),
        isNotEmpty,
      );
    });

    test('text больше 64 КиБ игнорируется целиком, диагностика без '
        'текста', () {
      final revision = session.current.revision;
      agent.logger.entries.clear();

      agent.output(offset: 12, text: 'x' * (64 * 1024 + 1));

      expect(view()!.text, 'hello\nworld\n');
      expect(session.current.revision, revision);
      expectNoTextInLogs('x' * 100);
      expect(
        agent.logger.entries.where(
          (e) => (e.event ?? '').contains('background'),
        ),
        isNotEmpty,
      );
    });

    test('text ровно 64 КиБ принимается', () {
      agent.output(offset: 12, text: 'y' * (64 * 1024));

      expect(view()!.text.length, 12 + 64 * 1024);
    });
  });

  group('Догон после переподключения', () {
    setUp(() async {
      await open(
        capabilities: backgroundLoadCapabilities,
        lateTransports: true,
      );
      startLocalJob();
      // Клиент принял 6 байт вывода `job_1`.
      agent.output(offset: 0, text: 'hello\n');
    });

    test('reconnect и session/load: агент шлёт вывод с начала кольца — '
        'текст без повтора, без пропуска', () async {
      agent.restartAgent();
      final load = agent.next(sessionLoadMethod);
      final reconnecting = agent.workspace.reconnect();
      final request = await load;
      // Реплей `session/load`: вызов с меткой и состоянием задачи.
      agent.update('s1', replayCall('call_5', jobId: 'job_1'));
      agent.respond(request, const <String, Object?>{});
      await reconnecting;

      // Догон: вывод с начала кольца, после ответа на `session/load`.
      agent.output(offset: 0, text: 'hello\nworld\n');

      expect(view()!.text, 'hello\nworld\n');
      expect(_flat(view()!), ['hello\nworld\n']);
    });

    test('session/load открытой сессии: то же слияние без удвоения', () async {
      final load = agent.next(sessionLoadMethod);
      final loading = agent.workspace.loadSession(
        const SessionId('s1'),
        cwd: '/work',
      );
      final request = await load;
      agent.update('s1', replayCall('call_5', jobId: 'job_1'));
      agent.respond(request, const <String, Object?>{});
      await loading;

      agent.output(offset: 0, text: 'hello\nworld\n');
      agent.exit(state: 'exited', exitCode: 0, outputBytes: 12);

      expect(view()!.text, 'hello\nworld\n');
      expect(view()!.isFinished, isTrue);
    });

    test('уведомление прежнего соединения после замены транспорта не '
        'меняет представление (§9)', () async {
      final previous = agent.opened.single;
      agent.restartAgent();
      final load = agent.next(sessionLoadMethod);
      final reconnecting = agent.workspace.reconnect();
      agent.respond(await load, const <String, Object?>{});
      await reconnecting;
      final revision = session.current.revision;

      agent.output(offset: 6, text: 'stale\n');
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

      expect(view()!.text, isNot(contains('old agent')));
      expect(revision, session.current.revision);
    });
  });

  group('Поздний и чужой вывод', () {
    test('output после exit той же задачи представление не меняет', () async {
      await open();
      startLocalJob();
      agent.output(offset: 0, text: 'done\n');
      agent.exit(state: 'exited', exitCode: 0, outputBytes: 5);
      final revision = session.current.revision;

      agent.output(offset: 5, text: 'late\n');

      expect(view()!.text, 'done\n');
      expect(session.current.revision, revision);
    });

    test('output сессии, которой нет в клиенте: игнорируется с '
        'диагностикой без текста', () async {
      await open();
      startLocalJob();
      agent.output(offset: 0, text: 'mine\n');
      final revision = session.current.revision;
      agent.logger.entries.clear();

      agent.output(
        sessionId: 'unknown-session',
        offset: 0,
        text: secretLine,
        toolCallId: 'call_5',
      );
      agent.exit(sessionId: 'unknown-session');

      expect(view()!.text, 'mine\n');
      expect(view()!.isFinished, isFalse);
      expect(session.current.revision, revision);
      expect(
        agent.logger.entries.where(
          (e) => (e.event ?? '').contains('background'),
        ),
        isNotEmpty,
      );
      expectNoTextInLogs(secretLine);
    });

    test('output закрытой в клиенте сессии: не воскрешает состояние', () async {
      await open(capabilities: backgroundDeletableCapabilities);
      startLocalJob();
      agent.output(offset: 0, text: 'mine\n');

      final delete = agent.next('_codelab/session/delete');
      final deleting = agent.workspace.deleteSession(const SessionId('s1'));
      agent.respond(await delete, const <String, Object?>{});
      await deleting;
      agent.logger.entries.clear();

      agent.output(offset: 5, text: secretLine);
      agent.exit();

      expect(
        agent.workspace.current.sessions.where((s) => s.id.value == 's1'),
        isEmpty,
      );
      expect(
        agent.logger.entries.where(
          (e) => (e.event ?? '').contains('background'),
        ),
        isNotEmpty,
      );
      expectNoTextInLogs(secretLine);
    });

    test('output известной сессии, но чужого jobId (вызова нет): '
        'игнорируется', () async {
      await open();
      startLocalJob();
      agent.output(offset: 0, text: 'mine\n');

      agent.output(
        jobId: 'job_404',
        toolCallId: 'call_404',
        offset: 0,
        text: 'x',
      );

      expect(session.current.backgroundOutputs.keys, [_call]);
      expect(view()!.text, 'mine\n');
    });
  });

  group('Терминал клиента', () {
    setUp(open);

    test('блок terminal и kind terminal: источник — свой терминал t1; '
        'поток агента для вызова не ожидается, остановка через kill', () async {
      agent.update('s1', execCall('call_5'));
      agent.update(
        's1',
        execDone('call_5', jobId: 'job_2', kind: 'terminal', terminalId: 't1'),
      );

      final current = view()!;
      expect(current.source, isA<ClientTerminalSource>());
      expect((current.source as ClientTerminalSource).terminalId, 't1');
      expect(current.canStop, isTrue);

      // Агент для kind: terminal уведомлений не шлёт; случайное — не
      // принимается как вывод этого источника.
      agent.output(jobId: 'job_2', offset: 0, text: 'not expected\n');
      expect(view()!.text, isEmpty);

      final kill = agent.next('_codelab/background/kill');
      final stopping = session.stopBackgroundJob(_call);
      final request = await kill;
      expect(request.params, {'sessionId': 's1', 'jobId': 'job_2'});
      agent.respond(request, const {'state': 'killed'});
      await stopping;
    });
  });

  group('Агент без background', () {
    test('только блок terminal: источник — свой терминал, остановка '
        'недоступна и kill не отправляется', () async {
      await open(capabilities: const AgentCapabilities());
      agent.update('s1', execCall('call_5'));
      agent.update('s1', execDone('call_5', terminalId: 't1'));

      final current = view()!;
      expect(current.source, isA<ClientTerminalSource>());
      expect((current.source as ClientTerminalSource).terminalId, 't1');
      expect(current.canStop, isFalse);

      agent.transport.drainSentMessages();
      await expectLater(
        session.stopBackgroundJob(_call),
        throwsA(isA<ClientWorkspaceException>()),
      );
      expect(
        agent.transport.sentMessages.whereType<JsonRpcRequest>().where(
          (r) => r.method == '_codelab/background/kill',
        ),
        isEmpty,
      );
    });

    test('агент не согласовал background, но прислал output: не принимается '
        'с диагностикой без текста', () async {
      await open(capabilities: const AgentCapabilities());
      agent.update('s1', execCall('call_5'));
      agent.update('s1', execDone('call_5', terminalId: 't1'));
      agent.logger.entries.clear();

      agent.output(offset: 0, text: secretLine);

      expect(view()!.text, isEmpty);
      expectNoTextInLogs(secretLine);
    });

    test('хост не включил показ (CLI): ключ не объявлен, представления '
        'потока агента нет, остановка недоступна', () async {
      await open(host: false);
      startLocalJob();

      agent.output(offset: 0, text: 'x\n');

      final current = view();
      expect(current?.text ?? '', isEmpty);
      expect(current?.canStop ?? false, isFalse);
    });
  });

  group('Управляющие символы и секреты без маскирования', () {
    setUp(() async {
      await open();
      startLocalJob();
    });

    test('строка с токеном доходит до UI как есть; OSC 52 не передаётся '
        'как исполняемая; offset следующего уведомления принимается без '
        'пропуска; диагностика без текста', () {
      // OSC 52 записи в буфер обмена: ESC ] 52 ; c ; <base64> BEL.
      const osc52 = '\u001b]52;c;SGVsbG8=\u0007';
      const raw = '$secretLine\n$osc52';

      agent.output(offset: 0, text: raw);
      // Смещения считаются по исходным байтам, а не по очищенному тексту.
      agent.output(offset: utf8.encode(raw).length, text: 'next\n');

      final current = view()!;
      expect(current.text, contains(secretLine));
      expect(current.text, isNot(contains('\u001b')));
      expect(current.text, isNot(contains('\u0007')));
      expect(current.text, contains('next\n'));
      expect(current.text.contains(_forbidden), isFalse);
      expect(
        current.segments.whereType<BackgroundGapSegment>(),
        isEmpty,
        reason: 'очистка не сдвигает offset',
      );
      expectNoTextInLogs('abc123');
    });

    test('токен не маскируется: SecretRedactor к выводу не применяется', () {
      agent.output(offset: 0, text: 'token=sk-live-0123456789abcdef\n');

      expect(view()!.text, 'token=sk-live-0123456789abcdef\n');
    });

    test('цвета SGR не показываются: текст простой, без escape '
        '(Q9a, D18)', () {
      agent.output(offset: 0, text: '\u001b[31mred\u001b[0m ok\n');

      expect(view()!.text, 'red ok\n');
    });

    test('C0 и C1, кроме перевода строки и табуляции, не доходят до UI; '
        '\\n и \\t сохраняются', () {
      agent.output(
        offset: 0,
        text: 'a\u0000b\u0007c\u0008d\u007fe\u009bf\tg\nh',
      );

      final text = view()!.text;
      expect(text.contains(_forbidden), isFalse);
      expect(text, contains('\t'));
      expect(text, contains('\n'));
      for (final letter in ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h']) {
        expect(text, contains(letter));
      }
    });

    test('OSC 8 (ссылка) и движение курсора не передаются исполняемыми', () {
      agent.output(
        offset: 0,
        text:
            '\u001b]8;;http://evil.example\u001b\\click\u001b]8;;\u001b\\'
            '\u001b[2J\u001b[H done\n',
      );

      final text = view()!.text;
      expect(text, isNot(contains('\u001b')));
      expect(text, contains('click'));
      expect(text, contains('done'));
    });
  });
}

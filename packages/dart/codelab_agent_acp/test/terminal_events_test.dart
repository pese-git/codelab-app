import 'dart:async';
import 'dart:convert';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show JsonRpcRequest;
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/background_support.dart';
import 'support/server_harness.dart';

/// Расширение `terminalEvents` на стороне агента: поток вывода и выхода
/// фоновой задачи на терминале клиента (change `stream-background-job-output`,
/// итерация 2, задача 2.9; agent-acp-server «Расширение terminalEvents на
/// стороне агента»; design.md D4, D5, D6, D9).
///
/// Почему отдельный файл: `background_terminal_test.dart` закрепляет запасной
/// путь с опросом `terminal/output`, `background_extension_test.dart` — поток
/// `background` задач `kind: local`. Здесь — согласование ключа, подписка
/// `_meta.codelab.terminalEvents.stream` в `terminal/create`, приём
/// `_codelab/terminal/output|exit` с проверкой `offset` и их судьба при
/// остановке и разрыве.
///
/// Как устроены тесты: сервер без `localEnv`, клиент с `terminal` и
/// `terminalEvents`, модель — сценарий. Всё наблюдаемое берётся с провода
/// (кадры клиента), из журнала сессии, логгера и результата `job_output`
/// (вывод задачи видит модель). Классов реализации (реестр потоков,
/// `_AcpTerminalProcess`) тест не называет, поэтому красный прогон —
/// отсутствие поведения, а не ошибка компиляции.
///
/// Известные допущения: уведомления клиента обрабатываются сервером после
/// `pumpEventQueue()` (синхронизация без `Future.delayed`, `testing.md` §20);
/// формат слов `job_output` проверяется подстроками. Сценарий «Shell через
/// клиента с потоком» (2.10c) ждёт SEEO и здесь не покрыт.
void main() {
  late ServerHarness h;

  tearDown(() => h.dispose());

  const outputMethod = '_codelab/terminal/output';
  const exitMethod = '_codelab/terminal/exit';
  const gapNote =
      '[Note: some output was dropped by the client terminal before this '
      'point.]';

  /// Клиент с `terminal` и `_meta.codelab.terminalEvents: {version: 1}`.
  Map<String, Object?> capsWithTerminalEvents(Object? terminalEvents) => {
    'fs': {'readTextFile': true, 'writeTextFile': true},
    'terminal': true,
    '_meta': {
      'codelab': {'terminalEvents': terminalEvents},
    },
  };
  final terminalEventsCaps = capsWithTerminalEvents({'version': 1});

  /// Принято клиентом по `output`: `outputBytes` его `exit` (D6).
  var acceptedBytes = 0;

  /// Терминал клиента: `term_1`; опрос `terminal/output` отвечает пусто, чтобы
  /// нарушение пути потока (запрос) не подвешивало тест, а ловилось по кадрам.
  ///
  /// `terminal/kill` ведёт себя как клиент CodeLab: отвечает, а `exit`
  /// (`SIGTERM`, `outputBytes` — принятое) шлёт ПОСЛЕ ответа (D6, «Ответ
  /// `terminal/kill` — не выход»); так `h.dispose()` с работающей задачей не
  /// висит на `FakeClock`. [exitOnKill] `false` — молчащий клиент (тест сам
  /// двигает часы); [onKill] заменяет поведение по умолчанию и работает до
  /// ответа.
  void serveTerminals(
    TestClient client, {
    FutureOr<void> Function()? onKill,
    bool exitOnKill = true,
  }) {
    acceptedBytes = 0;
    client.handlers['terminal/create'] = (_) => {'terminalId': 'term_1'};
    client.handlers['terminal/output'] = (_) => {
      'output': '',
      'truncated': false,
    };
    client.handlers['terminal/wait_for_exit'] = (_) => {'exitCode': 0};
    client.handlers['terminal/kill'] = (request) async {
      await onKill?.call();
      if (onKill == null && exitOnKill) {
        final sessionId = (request.params! as Map)['sessionId'];
        final stream = _streamOfCreate(
          client.received.whereType<JsonRpcRequest>().lastWhere(
            (r) => r.method == 'terminal/create',
          ),
        );
        // Событие очереди, а не микрозадача: уходит после ответа на kill.
        unawaited(
          Future<void>(
            () => client.notify(exitMethod, {
              'sessionId': sessionId,
              'terminalId': 'term_1',
              'stream': stream,
              'outputBytes': acceptedBytes,
              'exitStatus': {'signal': 'SIGTERM'},
            }),
          ),
        );
      }
      return <String, Object?>{};
    };
    client.handlers['terminal/release'] = (_) => <String, Object?>{};
  }

  /// Методы `terminal/*` в запросах агента клиенту, по порядку.
  List<String> terminalRequests(TestClient client) => [
    for (final frame in client.received)
      if (frame is JsonRpcRequest && frame.method.startsWith('terminal/'))
        frame.method,
  ];

  /// `_meta.codelab.terminalEvents` последнего `terminal/create` или `null`.
  Map<String, Object?>? subscriptionOf(TestClient client) {
    final create = client.received.whereType<JsonRpcRequest>().lastWhere(
      (r) => r.method == 'terminal/create',
    );
    final meta = (create.params! as Map)['_meta'];
    if (meta is! Map) return null;
    final codelab = meta['codelab'];
    if (codelab is! Map) return null;
    final events = codelab['terminalEvents'];
    return events is Map ? events.cast<String, Object?>() : null;
  }

  /// `stream` подписки последнего `terminal/create`; без неё — `missing`
  /// (тест при этом краснеет понятной проверкой, а не исключением обработчика).
  String streamOf(TestClient client) =>
      (subscriptionOf(client)?['stream'] as String?) ?? 'missing';

  Future<void> sendOutput(
    TestClient client, {
    required String sessionId,
    required String stream,
    required int offset,
    required String text,
    String terminalId = 'term_1',
  }) async {
    acceptedBytes = offset + utf8.encode(text).length;
    await client.notify(outputMethod, {
      'sessionId': sessionId,
      'terminalId': terminalId,
      'stream': stream,
      'offset': offset,
      'text': text,
    });
    await pumpEventQueue();
  }

  Future<void> sendExit(
    TestClient client, {
    required String sessionId,
    required String stream,
    required int outputBytes,
    Map<String, Object?> exitStatus = const {'exitCode': 0},
    String terminalId = 'term_1',
  }) async {
    await client.notify(exitMethod, {
      'sessionId': sessionId,
      'terminalId': terminalId,
      'stream': stream,
      'outputBytes': outputBytes,
      'exitStatus': exitStatus,
    });
    await pumpEventQueue();
  }

  /// Состояние теста: id задачи видна модели только после запуска, поэтому
  /// шаги чтения строятся в момент вызова (`stagedModel`).
  late String jobId;
  final contexts = <LlmContext>[];
  var reads = 0;

  Map<String, Object?> readStep() =>
      toolStep('read_$reads', 'job_output', {'id': jobId});

  /// Модель: запуск, затем до пяти пар «чтение — ответ» и остановка.
  StreamFunction Function(Clock, Logger) model({bool withKill = false}) =>
      stagedModel([
        () => startStep(),
        () => textStep('Started.'),
        for (var i = 0; i < 5; i++) ...[
          () => withKill
              ? toolStep('kill_$i', 'job_kill', {'id': jobId})
              : readStep(),
          () => textStep('Noted.'),
        ],
      ], contexts: contexts);

  setUp(() {
    contexts.clear();
    reads = 0;
  });

  /// Запускает фоновую задачу на терминале клиента; возвращает клиента,
  /// `sessionId` и `stream` из `terminal/create`.
  Future<(TestClient, String, String)> startJob({
    bool withKill = false,
    bool exitOnKill = true,
    FutureOr<void> Function(String stream, String sessionId)? onKill,
  }) async {
    h = await ServerHarness.start(
      detachGrace: Duration.zero,
      provider: model(withKill: withKill),
    );
    await h.initialize(clientCapabilities: terminalEventsCaps);
    final sessionId = await h.newSession();
    await h.client.request('session/set_mode', {
      'sessionId': sessionId,
      'modeId': 'bypass',
    });
    serveTerminals(
      h.client,
      exitOnKill: exitOnKill,
      onKill: onKill == null
          ? null
          : () => onKill(streamOf(h.client), sessionId),
    );
    jobId = await startJobOn(h.client, sessionId);
    expect(
      subscriptionOf(h.client),
      isNotNull,
      reason:
          'terminal/create фоновой задачи должен нести '
          '_meta.codelab.terminalEvents.stream',
    );
    return (h.client, sessionId, streamOf(h.client));
  }

  /// Один ход «чтение вывода задачи»; возвращает текст результата.
  Future<String> readOutput(TestClient client, String sessionId) async {
    reads++;
    final response = await promptOn(client, sessionId, 'What is there?');
    expect(response.resultMap, {'stopReason': 'end_turn'});
    return jsonEncode(finalUpdateOf(client.received, 'read_$reads')['content']);
  }

  /// Текст вывода в JSON-кодировке результата (`\n` экранирован). Хвостовой
  /// перевод строки отрезан: `job_output` показывает вывод без него.
  String escaped(String text) =>
      jsonEncode(text.trimRight()).replaceAll('"', '');

  group('согласование', () {
    test('ответ initialize несёт terminalEvents {version: 1}, только если '
        'клиент объявил целое 1 и terminal: true', () async {
      h = await ServerHarness.start();

      final agreed = await h.initialize(clientCapabilities: terminalEventsCaps);

      expect(codelabCapabilities(agreed)['terminalEvents'], {'version': 1});
    });

    final disagreed = <String, Object?>{
      'version 1.0': capsWithTerminalEvents({'version': 1.0}),
      'version "1"': capsWithTerminalEvents({'version': '1'}),
      'terminal: false': {
        'fs': {'readTextFile': true, 'writeTextFile': true},
        'terminal': false,
        '_meta': {
          'codelab': {
            'terminalEvents': {'version': 1},
          },
        },
      },
      'terminal нет': {
        'fs': {'readTextFile': true, 'writeTextFile': true},
        '_meta': {
          'codelab': {
            'terminalEvents': {'version': 1},
          },
        },
      },
      'ключа нет': plainCaps,
    };
    for (final MapEntry(key: name, value: caps) in disagreed.entries) {
      test('ключа в ответе нет: $name', () async {
        h = await ServerHarness.start();

        final response = await h.initialize(clientCapabilities: caps);

        expect(
          codelabCapabilities(response),
          isNot(contains('terminalEvents')),
        );
      });
    }
  });

  group('фоновая задача с потоком', () {
    test('terminal/create несёт stream; output и exit дают вывод и exited '
        'сразу после exit; ни одного terminal/output, один release', () async {
      final (client, sessionId, stream) = await startJob();
      expect(stream, isNotEmpty);

      await sendOutput(
        client,
        sessionId: sessionId,
        stream: stream,
        offset: 0,
        text: 'hello\n',
      );
      await sendOutput(
        client,
        sessionId: sessionId,
        stream: stream,
        offset: 6,
        text: 'world\n',
      );
      await sendExit(
        client,
        sessionId: sessionId,
        stream: stream,
        outputBytes: 12,
      );

      // Состояние сразу после exit: без таймера опроса и без часов.
      final journal = await h.store.open(SessionId(sessionId));
      final finals = journal.records
          .whereType<JobRecord>()
          .where((r) => r.status == 'exited')
          .toList();
      expect(finals, hasLength(1));
      expect(finals.single.exitCode, 0);
      final text = await readOutput(client, sessionId);
      expect(text, contains(escaped('hello\nworld\n')));
      expect(text, isNot(contains('Note:')));
      expect(terminalRequests(client), ['terminal/create', 'terminal/release']);
    });

    test('pid из ответа terminal/create не используется: запись job без pid '
        'и procStart, kind terminal', () async {
      h = await ServerHarness.start(provider: model());
      await h.initialize(clientCapabilities: terminalEventsCaps);
      final sessionId = await h.newSession();
      await h.client.request('session/set_mode', {
        'sessionId': sessionId,
        'modeId': 'bypass',
      });
      serveTerminals(h.client);
      h.client.handlers['terminal/create'] = (_) => {
        'terminalId': 'term_1',
        '_meta': {
          'codelab': {
            'terminalEvents': {'pid': 4242},
          },
        },
      };

      jobId = await startJobOn(h.client, sessionId);

      final journal = await h.store.open(SessionId(sessionId));
      final records = journal.records.whereType<JobRecord>().toList();
      expect(records, isNotEmpty);
      for (final record in records) {
        expect(record.kind, 'terminal');
        expect(record.pid, isNull);
        expect(record.procStart, isNull);
      }
      // Поток подписан: без `stream` проверка выше прошла бы и на опросе.
      expect(subscriptionOf(h.client)?['stream'], isA<String>());
    });
  });

  group('приём: смещения и дубли', () {
    test('дубль и перекрытие: после 12 принятых байт output с offset 6 и '
        'world/again даёт только again один раз, повтор ничего не меняет, '
        'заметки о потере нет', () async {
      final (client, sessionId, stream) = await startJob();
      await sendOutput(
        client,
        sessionId: sessionId,
        stream: stream,
        offset: 0,
        text: 'hello\nworld\n',
      );

      for (var i = 0; i < 2; i++) {
        await sendOutput(
          client,
          sessionId: sessionId,
          stream: stream,
          offset: 6,
          text: 'world\nagain\n',
        );
      }

      final text = await readOutput(client, sessionId);
      expect(text, contains(escaped('hello\nworld\nagain\n')));
      expect(text, isNot(contains('Note:')));
      expect(h.logger.eventsOf('acp.terminal.stream_gap'), isEmpty);
    });

    test('текст с символом замены: a\u{FFFD}b (6 байт) и c с offset 6, exit '
        'с outputBytes 8 — вывод без строки о потере и без stream_gap '
        '(сценарий «Текст с символом замены»)', () async {
      final (client, sessionId, stream) = await startJob();
      await sendOutput(
        client,
        sessionId: sessionId,
        stream: stream,
        offset: 0,
        text: 'a\u{FFFD}b\n',
      );
      await sendOutput(
        client,
        sessionId: sessionId,
        stream: stream,
        offset: 6,
        text: 'c\n',
      );
      await sendExit(
        client,
        sessionId: sessionId,
        stream: stream,
        outputBytes: 8,
      );

      final text = await readOutput(client, sessionId);
      expect(text, contains(escaped('a\u{FFFD}b\nc\n')));
      expect(text, isNot(contains(gapNote)));
      expect(h.logger.eventsOf('acp.terminal.stream_gap'), isEmpty);
    });

    test('пропуск: output с offset 20 после 12 байт добавляет строку о '
        'потере и текст; лог acp.terminal.stream_gap без текста', () async {
      final (client, sessionId, stream) = await startJob();
      await sendOutput(
        client,
        sessionId: sessionId,
        stream: stream,
        offset: 0,
        text: 'hello\nworld\n',
      );

      await sendOutput(
        client,
        sessionId: sessionId,
        stream: stream,
        offset: 20,
        text: 'later\n',
      );

      final text = await readOutput(client, sessionId);
      expect(text, contains(escaped('hello\nworld\n')));
      expect(text, contains(gapNote));
      expect(text, contains(escaped('later\n')));
      final gaps = h.logger.eventsOf('acp.terminal.stream_gap');
      expect(gaps, hasLength(1));
      expect(gaps.single.level, LogLevel.warning);
      expect('${gaps.single.fields}', isNot(contains('later')));
    });

    test('exit с outputBytes больше принятого: перед выходом строка о '
        'потере', () async {
      final (client, sessionId, stream) = await startJob();
      await sendOutput(
        client,
        sessionId: sessionId,
        stream: stream,
        offset: 0,
        text: 'hello\n',
      );

      await sendExit(
        client,
        sessionId: sessionId,
        stream: stream,
        outputBytes: 100,
      );

      final text = await readOutput(client, sessionId);
      expect(text, contains(escaped('hello\n')));
      expect(text, contains(gapNote));
    });
  });

  group('поздние и чужие уведомления', () {
    test('output и второй exit после exit, output с неизвестным stream и '
        'чужим sessionId не меняют состояние; лог event_dropped', () async {
      final (client, sessionId, stream) = await startJob();
      await sendOutput(
        client,
        sessionId: sessionId,
        stream: stream,
        offset: 0,
        text: 'hello\n',
      );
      await sendExit(
        client,
        sessionId: sessionId,
        stream: stream,
        outputBytes: 6,
      );
      final recordsBefore = (await h.store.open(
        SessionId(sessionId),
      )).records.whereType<JobRecord>().length;

      await sendOutput(
        client,
        sessionId: sessionId,
        stream: stream,
        offset: 6,
        text: 'late\n',
      );
      await sendExit(
        client,
        sessionId: sessionId,
        stream: stream,
        outputBytes: 6,
        exitStatus: const {'exitCode': 9},
      );
      await sendOutput(
        client,
        sessionId: sessionId,
        stream: 'no-such-stream',
        offset: 0,
        text: 'alien\n',
      );
      await sendOutput(
        client,
        sessionId: 'other-session',
        stream: stream,
        offset: 6,
        text: 'foreign\n',
      );

      final text = await readOutput(client, sessionId);
      expect(text, contains(escaped('hello\n')));
      for (final stray in ['late', 'alien', 'foreign']) {
        expect(text, isNot(contains(stray)));
      }
      final journal = await h.store.open(SessionId(sessionId));
      final records = journal.records.whereType<JobRecord>().toList();
      expect(records, hasLength(recordsBefore));
      expect(records.last.exitCode, 0);
      final dropped = h.logger.eventsOf('acp.terminal.event_dropped');
      expect(dropped, isNotEmpty);
      for (final event in dropped) {
        expect(event.fields['reason'], isNotNull);
        expect('${event.fields}', isNot(contains('alien')));
      }
      // `unknown_stream` не несёт значения `stream`: это строка клиента
      // произвольной длины (design.md D4, «Приём у агента»;
      // `observability.md` §35).
      final unknown = dropped.where(
        (e) => e.fields['reason'] == 'unknown_stream',
      );
      expect(unknown, isNotEmpty);
      for (final event in unknown) {
        expect(event.fields.containsKey('stream'), isFalse);
      }
    });

    test('неверная форма (offset отрицательный, text больше 64 КиБ, '
        'terminalId не от terminal/create) игнорируется', () async {
      final (client, sessionId, stream) = await startJob();

      await sendOutput(
        client,
        sessionId: sessionId,
        stream: stream,
        offset: -1,
        text: 'negative\n',
      );
      await sendOutput(
        client,
        sessionId: sessionId,
        stream: stream,
        offset: 0,
        text: 'x' * (64 * 1024 + 1),
      );
      await sendOutput(
        client,
        sessionId: sessionId,
        stream: stream,
        offset: 0,
        text: 'wrong terminal\n',
        terminalId: 'term_other',
      );

      final text = await readOutput(client, sessionId);
      expect(text, isNot(contains('negative')));
      expect(text, isNot(contains('wrong terminal')));
      expect(text, isNot(contains('xxxx')));
      expect(h.logger.eventsOf('acp.terminal.event_dropped'), hasLength(3));
    });

    test('уведомление сразу за ответом terminal/create принято: stream '
        'зарегистрирован до отправки запроса', () async {
      h = await ServerHarness.start(provider: model());
      await h.initialize(clientCapabilities: terminalEventsCaps);
      final sessionId = await h.newSession();
      await h.client.request('session/set_mode', {
        'sessionId': sessionId,
        'modeId': 'bypass',
      });
      serveTerminals(h.client);
      // Ответ на create — вручную, чтобы отправить уведомление вплотную к нему.
      h.client.handlers.remove('terminal/create');

      final prompting = promptOn(h.client, sessionId, 'Start it');
      JsonRpcRequest? create;
      while (create == null) {
        final frame = await h.client.next();
        if (frame is JsonRpcRequest && frame.method == 'terminal/create') {
          create = frame;
        }
      }
      final stream = _streamOfCreate(create);
      await h.client.respond(create, {'terminalId': 'term_1'});
      await h.client.notify(outputMethod, {
        'sessionId': sessionId,
        'terminalId': 'term_1',
        'stream': stream,
        'offset': 0,
        'text': 'early\n',
      });
      expect((await prompting).resultMap, {'stopReason': 'end_turn'});
      jobId = jobIdOfResult(finalUpdateOf(h.client.received, 'call_1'));
      await pumpEventQueue();

      final text = await readOutput(h.client, sessionId);
      expect(text, contains(escaped('early\n')));
    });
  });

  group('остановка и разрыв', () {
    test('job_kill: terminal/kill, после exit ровно один terminal/release, '
        'ни одного terminal/output', () async {
      final (client, sessionId, _) = await startJob(
        withKill: true,
        onKill: (stream, sessionId) => h.client.notify(exitMethod, {
          'sessionId': sessionId,
          'terminalId': 'term_1',
          'stream': stream,
          'outputBytes': 0,
          'exitStatus': {'signal': 'SIGTERM'},
        }),
      );

      final response = await promptOn(client, sessionId, 'Stop it');

      expect(response.resultMap, {'stopReason': 'end_turn'});
      expect(
        '${finalUpdateOf(client.received, 'kill_0')['content']}',
        isNot(contains('is not running')),
      );
      expect(terminalRequests(client), [
        'terminal/create',
        'terminal/kill',
        'terminal/release',
      ]);
    });

    test('хвост после ответа на terminal/kill: output и exit приняты, часы не '
        'двигаются, release после exit, запись job с signal SIGTERM и всем '
        'выводом', () async {
      final (client, sessionId, stream) = await startJob(
        withKill: true,
        exitOnKill: false,
      );
      await sendOutput(
        client,
        sessionId: sessionId,
        stream: stream,
        offset: 0,
        text: 'hello\n',
      );

      final prompting = promptOn(client, sessionId, 'Stop it');
      await pumpEventQueue();
      // Клиент ответил на kill (обработчик вернулся), хвост и exit — после.
      expect(terminalRequests(client), ['terminal/create', 'terminal/kill']);
      await sendOutput(
        client,
        sessionId: sessionId,
        stream: stream,
        offset: 6,
        text: 'bye\n',
      );
      await sendExit(
        client,
        sessionId: sessionId,
        stream: stream,
        outputBytes: 10,
        exitStatus: {'signal': 'SIGTERM'},
      );
      expect((await prompting).resultMap, {'stopReason': 'end_turn'});

      expect(terminalRequests(client), [
        'terminal/create',
        'terminal/kill',
        'terminal/release',
      ]);
      final journal = await h.store.open(SessionId(sessionId));
      final settled = journal.records
          .whereType<JobRecord>()
          .where((r) => r.status == 'killed')
          .single;
      expect(settled.signal, 'SIGTERM');
      expect(h.logger.eventsOf('acp.terminal.event_dropped'), isEmpty);
      expect(h.logger.eventsOf('job.kill_timeout'), isEmpty);
    });

    test('клиент не прислал exit после kill: до killTimeout нет release и '
        'ответа job_kill, после — один release и job.kill_timeout; поздние '
        'output и exit отброшены', () async {
      final (client, sessionId, stream) = await startJob(
        withKill: true,
        exitOnKill: false,
      );

      final prompting = promptOn(client, sessionId, 'Stop it');
      var answered = false;
      unawaited(prompting.whenComplete(() => answered = true));
      await pumpEventQueue();
      await h.clock.elapse(const Duration(seconds: 4));
      await pumpEventQueue();
      expect(answered, isFalse);
      expect(terminalRequests(client), isNot(contains('terminal/release')));

      await h.clock.elapse(const Duration(seconds: 1));
      await pumpEventQueue();
      expect((await prompting).resultMap, {'stopReason': 'end_turn'});

      expect(
        terminalRequests(client).where((m) => m == 'terminal/release'),
        hasLength(1),
      );
      expect(h.logger.eventsOf('job.kill_timeout'), hasLength(1));
      await sendOutput(
        client,
        sessionId: sessionId,
        stream: stream,
        offset: 0,
        text: 'late\n',
      );
      await sendExit(
        client,
        sessionId: sessionId,
        stream: stream,
        outputBytes: 5,
      );
      expect(h.logger.eventsOf('acp.terminal.event_dropped'), hasLength(2));
    });

    test('разрыв соединения: задача lost, потоки соединения очищены '
        '(уведомление старого stream в новом соединении отброшено), '
        'запросов terminal/* по задаче больше нет', () async {
      final (client, sessionId, stream) = await startJob();
      await sendOutput(
        client,
        sessionId: sessionId,
        stream: stream,
        offset: 0,
        text: 'a\n',
      );
      final launched = terminalRequests(client).length;

      await client.transport.close();
      await pumpEventQueue();

      final other = await h.connect(clientCapabilities: terminalEventsCaps);
      serveTerminals(other);
      expect(
        (await other.request('session/load', {
          'sessionId': sessionId,
          'cwd': '/work/demo',
          'mcpServers': <Object?>[],
        })).error,
        isNull,
      );
      await sendOutput(
        other,
        sessionId: sessionId,
        stream: stream,
        offset: 2,
        text: 'stale\n',
      );
      final text = await readOutput(other, sessionId);

      expect(text, contains('lost'));
      expect(text, isNot(contains('stale')));
      expect(terminalRequests(client).length, launched);
      expect(terminalRequests(other), isEmpty);
      expect(h.logger.eventsOf('acp.terminal.event_dropped'), isNotEmpty);
      await h.server.shutdown(grace: Duration.zero);
      expect(terminalRequests(other), isEmpty);
    });
  });

  group('клиент без расширения', () {
    test('terminal без terminalEvents: terminal/create без подписки, вывод '
        'и выход — опросом terminal/output', () async {
      h = await ServerHarness.start(provider: model());
      await h.initialize(clientCapabilities: plainCaps);
      final sessionId = await h.newSession();
      await h.client.request('session/set_mode', {
        'sessionId': sessionId,
        'modeId': 'bypass',
      });
      // Без подписки нет stream. При закрытии тестовой сессии клиент
      // не должен планировать exit для уже закрытого соединения.
      serveTerminals(h.client, exitOnKill: false);
      h.client.handlers['terminal/output'] = (_) => {
        'output': 'polled\n',
        'truncated': false,
      };
      jobId = await startJobOn(h.client, sessionId);

      final text = await readOutput(h.client, sessionId);

      expect(subscriptionOf(h.client), isNull);
      expect(text, contains(escaped('polled\n')));
      expect(terminalRequests(h.client), contains('terminal/output'));
    });
  });
}

/// `stream` из `_meta.codelab.terminalEvents` запроса `terminal/create`;
/// `missing`, если подписки нет.
String _streamOfCreate(JsonRpcRequest create) {
  final meta = (create.params! as Map)['_meta'];
  final codelab = meta is Map ? meta['codelab'] : null;
  final events = codelab is Map ? codelab['terminalEvents'] : null;
  final stream = events is Map ? events['stream'] : null;
  return stream is String ? stream : 'missing';
}

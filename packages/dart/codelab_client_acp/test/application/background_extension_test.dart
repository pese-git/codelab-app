// Расширение `background` на стороне протокольного клиента (задача 1.10
// change `stream-background-job-output`; spec acp-protocol-client «Расширение
// background на стороне клиента»: «Объявление по флагу хоста»,
// «Уведомления без согласования», «Остановка задачи»; design.md, D14, D17,
// D18).
//
// Красные тесты: файл не компилируется, пока нет задачи 1.11. Допущения по
// API (spec имён не задаёт, имена выбраны по образцу `sessionActions` и
// `usage`):
//   * флаг хоста — именованный параметр `showBackgroundOutput` (по
//     умолчанию `false`) конструктора `AcpClientApplication`; константа
//     `codelabClientExtensionsMeta` ключа `background` НЕ получает (её
//     используют хосты, которые вывод не показывают, например CLI, Q10);
//   * `CodelabExtensions.background` — согласие агента (`version == 1`);
//   * `AcpClientApplication.backgroundNotifications` — broadcast-поток
//     `BackgroundNotification(method, params, generation)`; `params` сырые,
//     форму проверяет `codelab_client_core`, поэтому `sessionId` в записи
//     нет; `method` — `backgroundOutputNotificationMethod` или
//     `backgroundExitNotificationMethod`;
//   * `requestKillBackgroundJob({sessionId, jobId})` возвращает
//     `BackgroundKillReply(state, generation)`; ошибка агента —
//     `BackgroundKillException(code, reason)`; без согласования кадр не
//     уходит и бросается `AcpClientApplicationException`.
//
// Порядок кадров задан прямыми `emitInbound`, без таймеров.

import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

const _session = SessionId('s1');

/// Маркер утечки текста вывода в журнал: журнал не должен нести payload
/// (design.md D18, `AGENTS.md` §16).
const _leak = 'Authorization: Bearer abc123';

AgentCapabilities _agent([Object? background = const {'version': 1}]) =>
    AgentCapabilities(
      meta: {
        'codelab': {'background': ?background},
      },
    );

JsonRpcMessage _output({
  String sessionId = 's1',
  String jobId = 'job_1',
  int offset = 0,
  String text = 'hello\n',
}) => JsonRpcMessage.notification(
  method: '_codelab/background/output',
  params: {
    'sessionId': sessionId,
    'toolCallId': 'call_5',
    'jobId': jobId,
    'offset': offset,
    'text': text,
    // Неизвестные поля клиент не отбрасывает: forward compatibility (D18).
    'futureField': 1,
  },
);

JsonRpcMessage _exit({String jobId = 'job_1'}) => JsonRpcMessage.notification(
  method: '_codelab/background/exit',
  params: {
    'sessionId': 's1',
    'toolCallId': 'call_5',
    'jobId': jobId,
    'state': 'exited',
    'exitCode': 0,
    'signal': null,
    'outputBytes': 6,
  },
);

/// Транспорт «прежнего соединения»: подписка на `inbound` не снимается при
/// замене, поэтому кадр доходит до ядра позже замены — модель позднего
/// события (`streaming.md` §9). Тот же приём, что в
/// `usage_notification_test.dart`; `FakeAcpTransport` — `final class`,
/// поэтому обёртка, а не наследник.
final class _LateTransport implements AcpTransport {
  final inner = FakeAcpTransport();

  @override
  Stream<JsonRpcMessage> get inbound => _NoCancelStream(inner.inbound);

  @override
  Stream<AcpTransportEvent> get events => inner.events;

  @override
  AcpTransportState get state => inner.state;

  @override
  Future<void> start() => inner.start();

  @override
  Future<void> send(JsonRpcMessage message) => inner.send(message);

  @override
  Future<void> close({Duration? timeout}) async {}

  void emitInbound(JsonRpcMessage message) => inner.emitInbound(message);
}

final class _NoCancelStream extends Stream<JsonRpcMessage> {
  _NoCancelStream(this._source);

  final Stream<JsonRpcMessage> _source;

  @override
  StreamSubscription<JsonRpcMessage> listen(
    void Function(JsonRpcMessage event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _NoCancelSubscription(
    _source.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    ),
  );
}

final class _NoCancelSubscription
    implements StreamSubscription<JsonRpcMessage> {
  _NoCancelSubscription(this._inner);

  final StreamSubscription<JsonRpcMessage> _inner;

  @override
  Future<void> cancel() => Future<void>.value();

  @override
  void onData(void Function(JsonRpcMessage data)? handleData) =>
      _inner.onData(handleData);

  @override
  void onError(Function? handleError) => _inner.onError(handleError);

  @override
  void onDone(void Function()? handleDone) => _inner.onDone(handleDone);

  @override
  void pause([Future<void>? resumeSignal]) => _inner.pause(resumeSignal);

  @override
  void resume() => _inner.resume();

  @override
  bool get isPaused => _inner.isPaused;

  @override
  Future<E> asFuture<E>([E? futureValue]) => _inner.asFuture(futureValue);
}

typedef _Entry = ({String level, String? event, Map<String, Object?> context});

/// Журнал, копящий записи всех дочерних логгеров в общий список.
final class _RecordingLogger implements Logger {
  _RecordingLogger([List<_Entry>? entries, Map<String, Object?>? context])
    : entries = entries ?? <_Entry>[],
      _context = context ?? const {};

  final List<_Entry> entries;
  final Map<String, Object?> _context;

  @override
  Logger bind(Map<String, Object?> context) =>
      _RecordingLogger(entries, {..._context, ...context});

  @override
  Logger withCorrelation({
    String? sessionId,
    String? requestId,
    int? connectionGeneration,
    String? toolCallId,
    String? messageId,
    String? operationId,
  }) => _RecordingLogger(entries, {
    ..._context,
    'session_id': ?sessionId,
    'request_id': ?requestId,
    'connection_generation': ?connectionGeneration,
    'tool_call_id': ?toolCallId,
    'message_id': ?messageId,
    'operation_id': ?operationId,
  });

  void _add(String level, String? event, Map<String, Object?>? context) =>
      entries.add((
        level: level,
        event: event,
        context: {..._context, ...?context},
      ));

  @override
  void trace(String? event, {Map<String, Object?>? context}) =>
      _add('trace', event, context);

  @override
  void debug(String? event, {Map<String, Object?>? context}) =>
      _add('debug', event, context);

  @override
  void info(String? event, {Map<String, Object?>? context}) =>
      _add('info', event, context);

  @override
  void warning(String? event, {Map<String, Object?>? context}) =>
      _add('warning', event, context);

  @override
  void error(String? event, {Map<String, Object?>? context}) =>
      _add('error', event, context);

  @override
  void critical(String? event, {Map<String, Object?>? context}) =>
      _add('critical', event, context);
}

void main() {
  late FakeAcpTransport transport;
  late AcpClientApplication client;
  late _RecordingLogger logger;
  late List<BackgroundNotification> delivered;

  /// Подключает клиента; [host] — флаг хоста `showBackgroundOutput`,
  /// [capabilities] — что агент объявит в ответе `initialize`.
  Future<ClientConnectionReady> connect({
    required bool host,
    AgentCapabilities capabilities = const AgentCapabilities(),
    AcpTransport? connectWith,
    FakeAcpTransport? agentTransport,
  }) async {
    transport = (agentTransport ?? FakeAcpTransport())
      ..initializeAgentCapabilities = capabilities;
    logger = _RecordingLogger();
    client = AcpClientApplication(
      transport: FakeAcpTransport(),
      showBackgroundOutput: host,
      logger: logger,
    );
    addTearDown(client.dispose);
    delivered = <BackgroundNotification>[];
    final subscription = client.backgroundNotifications.listen(delivered.add);
    addTearDown(subscription.cancel);
    await client.connect(connectWith ?? transport);
    return client.connectionState as ClientConnectionReady;
  }

  Map<String, Object?> sentCodelabMeta() {
    final init = transport.sentMessages.whereType<JsonRpcRequest>().firstWhere(
      (m) => m.method == initializeMethod,
    );
    final capabilities =
        (init.params! as Map)['clientCapabilities']! as Map<String, Object?>;
    return ((capabilities['_meta']! as Map)['codelab']!
        as Map<String, Object?>);
  }

  void expectNoPayloadInLogs() {
    for (final e in logger.entries.where((e) => e.level != 'trace')) {
      expect('${e.event}${e.context}', isNot(contains(_leak)));
    }
  }

  group('Объявление по флагу хоста', () {
    test('хост включил показ: initialize несёт background version 1 вместе '
        'с прежними ключами, корневых полей не прибавляется', () async {
      await connect(host: true);

      final codelab = sentCodelabMeta();
      expect(codelab['background'], {'version': 1});
      final previous =
          (codelabClientExtensionsMeta['codelab']! as Map<String, Object?>);
      for (final entry in previous.entries) {
        expect(codelab[entry.key], entry.value, reason: entry.key);
      }
      final init = transport.sentMessages
          .whereType<JsonRpcRequest>()
          .firstWhere((m) => m.method == initializeMethod);
      final capabilities =
          (init.params! as Map)['clientCapabilities']! as Map<String, Object?>;
      expect(capabilities.keys.toSet(), {'fs', 'terminal', '_meta'});
    });

    test('без флага хоста ключа background нет', () async {
      await connect(host: false);

      expect(sentCodelabMeta(), isNot(contains('background')));
    });

    test('общая константа codelabClientExtensionsMeta ключа background не '
        'содержит: терминальный клиент его не объявляет (Q10)', () {
      final codelab =
          codelabClientExtensionsMeta['codelab']! as Map<String, Object?>;

      expect(codelab, isNot(contains('background')));
    });

    test('объявление не зависит от terminal: клиент без исполнителя '
        'terminal/* с флагом тоже объявляет ключ', () async {
      await connect(host: true);

      final init = transport.sentMessages
          .whereType<JsonRpcRequest>()
          .firstWhere((m) => m.method == initializeMethod);
      final capabilities =
          (init.params! as Map)['clientCapabilities']! as Map<String, Object?>;
      expect(capabilities['terminal'], isFalse);
      expect(sentCodelabMeta()['background'], {'version': 1});
    });

    for (final (name, value, expected) in <(String, Object?, bool)>[
      ('целая версия 1', {'version': 1}, true),
      ('версия 2', {'version': 2}, false),
      ('строковая версия', {'version': '1'}, false),
      ('без версии', <String, Object?>{}, false),
      ('не объект', true, false),
    ]) {
      test('ответ агента с $name: согласование $expected, initialize '
          'успешен', () async {
        final ready = await connect(host: true, capabilities: _agent(value));

        expect(client.connectionState, isA<ClientConnectionReady>());
        expect(ready.codelabExtensions.background, expected);
      });
    }

    test('агент без ключа background: не согласовано', () async {
      final ready = await connect(host: true, capabilities: _agent(null));

      expect(ready.codelabExtensions.background, isFalse);
    });

    // `1.0 is int` истинно на web, поэтому только VM (как у остальных ключей).
    test('нецелая версия 1.0 не принимается', () async {
      final ready = await connect(
        host: true,
        capabilities: _agent({'version': 1.0}),
      );

      expect(ready.codelabExtensions.background, isFalse);
    }, testOn: 'vm');
  });

  group('Уведомления без согласования', () {
    test('агент не ответил ключом: output и exit не попадают в ядро '
        'клиента, в диагностике событие без текста вывода', () async {
      await connect(host: true);

      transport.emitInbound(_output(text: _leak));
      transport.emitInbound(_exit());

      expect(delivered, isEmpty);
      expect(
        logger.entries.where(
          (e) => e.level == 'debug' && (e.event ?? '').contains('background'),
        ),
        hasLength(2),
        reason: 'на каждое отброшенное уведомление — запись DEBUG',
      );
      expectNoPayloadInLogs();
    });

    test('клиент не объявлял ключ (флага хоста нет), агент всё равно '
        'прислал output: не доставляется', () async {
      await connect(host: false, capabilities: _agent());

      transport.emitInbound(_output(text: _leak));

      expect(delivered, isEmpty);
      expectNoPayloadInLogs();
    });

    test('клиент ничего не отвечает на уведомление', () async {
      await connect(host: true);
      transport.drainSentMessages();

      transport.emitInbound(_output());

      expect(transport.sentMessages, isEmpty);
    });
  });

  group('Уведомления при согласовании', () {
    test('output и exit доставляются сырыми params с методом и поколением '
        'соединения', () async {
      await connect(host: true, capabilities: _agent());
      final generation = client.generation;

      transport.emitInbound(_output(offset: 6, text: 'world\n'));
      transport.emitInbound(_exit());

      expect(delivered, hasLength(2));
      expect(delivered[0].method, backgroundOutputNotificationMethod);
      expect(delivered[0].method, '_codelab/background/output');
      expect(delivered[0].params['offset'], 6);
      expect(delivered[0].params['text'], 'world\n');
      expect(delivered[0].params['futureField'], 1);
      expect(delivered[0].generation, generation);
      expect(delivered[1].method, backgroundExitNotificationMethod);
      expect(delivered[1].method, '_codelab/background/exit');
      expect(delivered[1].params['state'], 'exited');
    });

    test('кадр прежнего поколения отсеивается, кадр нового несёт новое '
        'поколение', () async {
      final previous = _LateTransport();
      await connect(
        host: true,
        capabilities: _agent(),
        agentTransport: previous.inner,
        connectWith: previous,
      );
      final before = client.generation;

      final replacement = FakeAcpTransport()
        ..initializeAgentCapabilities = _agent();
      addTearDown(replacement.close);
      await client.reconnect(
        ReconnectCommand(transportFactory: () => replacement),
      );
      expect(client.generation, before + 1);
      logger.entries.clear();

      previous.emitInbound(_output(text: _leak));

      expect(delivered, isEmpty);
      expect(
        logger.entries.where(
          (e) =>
              e.event == 'event_ignored' &&
              e.context['reason'] == 'stale_generation',
        ),
        hasLength(1),
      );
      expectNoPayloadInLogs();

      replacement.emitInbound(_output());

      expect(delivered, hasLength(1));
      expect(delivered.single.generation, client.generation);
    });
  });

  group('Остановка задачи', () {
    Future<JsonRpcRequest> sentRequest() async {
      await pumpEventQueue();
      return transport.sentMessages.whereType<JsonRpcRequest>().single;
    }

    test('согласовано: уходит _codelab/background/kill с sessionId и jobId; '
        'ответ killed возвращается как killed', () async {
      await connect(host: true, capabilities: _agent());
      transport.drainSentMessages();
      final sentOn = client.generation;

      final reply = client.requestKillBackgroundJob(
        sessionId: _session,
        jobId: 'job_1',
      );
      final request = await sentRequest();

      expect(request.method, '_codelab/background/kill');
      expect(request.params, {'sessionId': 's1', 'jobId': 'job_1'});
      transport.emitInbound(
        JsonRpcMessage.response(
          id: request.id,
          result: const {'state': 'killed'},
        ),
      );

      final result = await reply;
      expect(result.state, 'killed');
      expect(result.generation, sentOn);
    });

    test('задача уже завершена: состояние из ответа возвращается как '
        'есть (идемпотентность агента, D14)', () async {
      await connect(host: true, capabilities: _agent());
      transport.drainSentMessages();

      final reply = client.requestKillBackgroundJob(
        sessionId: _session,
        jobId: 'job_1',
      );
      final request = await sentRequest();
      transport.emitInbound(
        JsonRpcMessage.response(
          id: request.id,
          result: const {'state': 'exited'},
        ),
      );

      expect((await reply).state, 'exited');
    });

    test('-32602 unknownJob — типизированная ошибка с кодом и причиной, '
        'клиент остаётся подключённым', () async {
      await connect(host: true, capabilities: _agent());
      transport.drainSentMessages();

      final reply = client.requestKillBackgroundJob(
        sessionId: _session,
        jobId: 'job_9',
      );
      final request = await sentRequest();
      transport.emitInbound(
        JsonRpcMessage.response(
          id: request.id,
          error: const JsonRpcError(
            code: -32602,
            message: 'unknown job',
            data: {
              'codelab': {'reason': 'unknownJob'},
            },
          ),
        ),
      );

      await expectLater(
        reply,
        throwsA(
          isA<BackgroundKillException>()
              .having((e) => e.code, 'code', -32602)
              .having((e) => e.reason, 'reason', 'unknownJob'),
        ),
      );
      expect(client.connectionState, isA<ClientConnectionReady>());
    });

    test('-32602 без причины: код сохраняется, reason пуст', () async {
      await connect(host: true, capabilities: _agent());
      transport.drainSentMessages();

      final reply = client.requestKillBackgroundJob(
        sessionId: _session,
        jobId: '',
      );
      final request = await sentRequest();
      transport.emitInbound(
        JsonRpcMessage.response(
          id: request.id,
          error: const JsonRpcError(code: -32602, message: 'bad params'),
        ),
      );

      await expectLater(
        reply,
        throwsA(
          isA<BackgroundKillException>()
              .having((e) => e.code, 'code', -32602)
              .having((e) => e.reason, 'reason', isNull),
        ),
      );
    });

    test('сессия не привязана к соединению (-32002): типизированная '
        'ошибка', () async {
      await connect(host: true, capabilities: _agent());
      transport.drainSentMessages();

      final reply = client.requestKillBackgroundJob(
        sessionId: _session,
        jobId: 'job_1',
      );
      final request = await sentRequest();
      transport.emitInbound(
        JsonRpcMessage.response(
          id: request.id,
          error: const JsonRpcError(code: -32002, message: 'not bound'),
        ),
      );

      await expectLater(
        reply,
        throwsA(
          isA<BackgroundKillException>().having((e) => e.code, 'code', -32002),
        ),
      );
    });

    test('агент не согласовал background: кадр не уходит', () async {
      await connect(host: true);
      transport.drainSentMessages();

      await expectLater(
        client.requestKillBackgroundJob(sessionId: _session, jobId: 'job_1'),
        throwsA(isA<AcpClientApplicationException>()),
      );
      expect(transport.sentMessages, isEmpty);
    });

    test('клиент не объявлял background (флага хоста нет): кадр не '
        'уходит, даже если агент ответил ключом', () async {
      await connect(host: false, capabilities: _agent());
      transport.drainSentMessages();

      await expectLater(
        client.requestKillBackgroundJob(sessionId: _session, jobId: 'job_1'),
        throwsA(isA<AcpClientApplicationException>()),
      );
      expect(transport.sentMessages, isEmpty);
    });
  });
}

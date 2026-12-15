// Раннер терминалов на соединение (change `show-embedded-exec-output`, задача
// 2.1; spec `acp-terminal-client` «Раннер терминалов на соединение»,
// design.md D6).
//
// Почему: встроенный агент должен исполнять `terminal/create` раннером моста,
// а не раннером приложения с окружением приложения (ENV-6). Раннер выбирается
// при `connect`/`reconnect` и живёт ровно поколение соединения.
//
// Форма выбора — `TerminalRunnerChoice` (задачи 2.7–2.8, D6 «Форма выбора —
// закрытая иерархия»). Порядок событий задаётся
// `Completer`-ами и ожиданием ответов транспорта, без `Future.delayed`.

import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

const _session = SessionId('session-1');

void main() {
  test('раннер соединения заменяет раннер конструктора: terminal/create '
      'исполняет B, A не вызывается', () async {
    final runnerA = FakeTerminalProcessRunner();
    final runnerB = FakeTerminalProcessRunner();
    final initial = FakeAcpTransport();
    final next = FakeAcpTransport();
    final client = AcpClientApplication(
      transport: initial,
      terminalProcessRunner: runnerA,
    );
    addTearDown(client.dispose);

    await client.connect(next, terminal: ConnectionTerminalRunner(runnerB));
    expect(_initializeTerminalCapability(next), isTrue);
    next.drainSentMessages();
    await _createSession(client, next);
    next.drainSentMessages();

    final response = _nextResponse(next);
    next.emitInbound(_createRequest(id: 1));
    final sent = await response;

    expect(sent.error, isNull);
    expect(runnerB.started, hasLength(1));
    expect(runnerA.started, isEmpty);
  });

  test(
    'явно без терминалов: NoTerminalRunner при раннере конструктора — '
    'terminal: false, terminal/create — ошибка, раннер A не вызван',
    () async {
      final runnerA = FakeTerminalProcessRunner();
      final initial = FakeAcpTransport();
      final next = FakeAcpTransport();
      final client = AcpClientApplication(
        transport: initial,
        terminalProcessRunner: runnerA,
      );
      addTearDown(client.dispose);

      await client.connect(next, terminal: const NoTerminalRunner());
      expect(_initializeTerminalCapability(next), isFalse);
      next.drainSentMessages();
      await _createSession(client, next);
      next.drainSentMessages();

      final response = _nextResponse(next);
      next.emitInbound(_createRequest(id: 1));
      final sent = await response;

      expect(sent.error, isNotNull);
      expect(runnerA.started, isEmpty);
    },
  );

  test(
    'по умолчанию (ApplicationTerminalRunner) — раннер конструктора',
    () async {
      final runnerA = FakeTerminalProcessRunner();
      final next = FakeAcpTransport();
      final client = AcpClientApplication(
        transport: FakeAcpTransport(),
        terminalProcessRunner: runnerA,
      );
      addTearDown(client.dispose);

      await client.connect(next);

      expect(_initializeTerminalCapability(next), isTrue);
    },
  );

  test(
    'соединение без раннера: у клиента нет раннера конструктора и connect '
    'connect с выбором по умолчанию — initialize шлёт terminal: false',
    () async {
      final initial = FakeAcpTransport();
      final next = FakeAcpTransport();
      final client = AcpClientApplication(transport: initial);
      addTearDown(client.dispose);

      await client.connect(next);

      expect(_initializeTerminalCapability(next), isFalse);
    },
  );

  test('поздний terminal/create прежнего поколения отбрасывается до раннера: '
      'после reconnect с другим раннером процесс не стартует', () async {
    final runnerA = FakeTerminalProcessRunner();
    final runnerB = FakeTerminalProcessRunner();
    final first = _LateInboundTransport();
    final second = FakeAcpTransport();
    final client = AcpClientApplication(transport: FakeAcpTransport());
    addTearDown(client.dispose);

    await client.connect(first, terminal: ConnectionTerminalRunner(runnerA));
    first.inner.drainSentMessages();
    await _createSession(client, first.inner);
    first.inner.drainSentMessages();

    await client.reconnect(
      ReconnectCommand(
        transportFactory: () async => second,
        terminal: ConnectionTerminalRunner(runnerB),
      ),
    );
    // Запрос приходит по транспорту прежнего поколения уже после замены.
    first.injectLate(_createRequest(id: 7));
    // Барьер: ответ нового поколения на собственный запрос приходит после
    // того, как цикл событий обработал прежний запрос.
    second.drainSentMessages();
    await _createSession(client, second);

    expect(runnerA.started, isEmpty);
    expect(runnerB.started, isEmpty);
    expect(
      first.inner.sentMessages.whereType<JsonRpcResponse>(),
      isEmpty,
      reason: 'ответ на запрос прежнего поколения не отправляется',
    );
  });
}

bool _initializeTerminalCapability(FakeAcpTransport transport) {
  final request = transport.sentMessages.whereType<JsonRpcRequest>().firstWhere(
    (r) => r.method == initializeMethod,
  );
  return InitializeRequest.fromJson(request.params).clientCapabilities.terminal;
}

/// Ждёт следующий ответ клиента; подписка до отправки запроса.
Future<JsonRpcResponse> _nextResponse(FakeAcpTransport transport) => transport
    .sent
    .where((m) => m is JsonRpcResponse)
    .cast<JsonRpcResponse>()
    .first;

JsonRpcRequest _createRequest({required int id}) =>
    JsonRpcMessage.request(
          id: JsonRpcId.integer(id),
          method: terminalCreateMethod,
          params: const CreateTerminalRequest(
            sessionId: _session,
            command: 'npm',
          ).toJson(),
        )
        as JsonRpcRequest;

/// Создаёт сессию `session-1`, отвечая на `session/new` по ожидаемому запросу
/// транспорта (без пауз: ответ выдаётся, когда запрос уже отправлен).
Future<void> _createSession(
  AcpClientApplication client,
  FakeAcpTransport transport,
) async {
  final requestSent = transport.sent
      .where((m) => m is JsonRpcRequest && m.method == sessionNewMethod)
      .cast<JsonRpcRequest>()
      .first;
  final future = CreateSession(client)(
    const CreateSessionCommand(cwd: '/workspace'),
  ).run();
  final request = await requestSent;
  transport.emitInbound(
    JsonRpcMessage.response(
      id: request.id,
      result: const NewSessionResponse(sessionId: _session).toJson(),
    ),
  );
  await future;
}

/// Транспорт, чей входящий поток не закрывается вместе с `close`.
///
/// Почему: `FakeAcpTransport` после `close` бросает на `emitInbound`, а
/// запрос прежнего поколения в бою может быть уже в очереди доставки в момент
/// замены. [injectLate] имитирует такую доставку (AGENTS.md §9).
final class _LateInboundTransport implements AcpTransport {
  _LateInboundTransport();

  final inner = FakeAcpTransport();
  final _late = StreamController<JsonRpcMessage>.broadcast(sync: true);

  void injectLate(JsonRpcMessage message) => _late.add(message);

  @override
  Stream<JsonRpcMessage> get inbound => _mergedInbound ??= _merge();
  Stream<JsonRpcMessage>? _mergedInbound;

  Stream<JsonRpcMessage> _merge() {
    final out = StreamController<JsonRpcMessage>.broadcast(sync: true);
    inner.inbound.listen(out.add);
    _late.stream.listen(out.add);
    return out.stream;
  }

  @override
  Stream<AcpTransportEvent> get events => inner.events;

  @override
  AcpTransportState get state => inner.state;

  @override
  Future<void> start() => inner.start();

  @override
  Future<void> send(JsonRpcMessage message) => inner.send(message);

  @override
  Future<void> close({Duration? timeout}) => inner.close(timeout: timeout);
}

// Поздний результат `terminal/create` после самопроизвольного обрыва
// соединения (§9 AGENTS.md; acp-terminal-client: процессы завершаются при
// disconnect). Поколение при обрыве не растёт, поэтому одной проверки
// `generation != _generation` мало: процесс, чей `runner.start` вернулся уже
// после Failed/Disconnected, обязан быть завершён, не зарегистрирован, без
// ответа агенту, без потока `_codelab/terminal/*` и без error-диагностики.
// Порядок событий задают `Completer`-ы, `Future.delayed` не используется.

import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

import 'terminal_output_harness.dart';

/// Runner, чей `start` завершается по команде теста.
final class _GatedStartRunner implements TerminalProcessRunner {
  final startGate = Completer<TerminalProcessHandle>();
  var startCalls = 0;

  @override
  Future<TerminalProcessHandle> start({
    required String command,
    required List<String> args,
    required Map<String, String> env,
    required String cwd,
    int? outputByteLimit,
  }) {
    startCalls++;
    return startGate.future;
  }
}

const _negotiated = AgentCapabilities(
  meta: {
    'codelab': {
      'terminalEvents': {'version': 1},
    },
  },
);

void main() {
  late TerminalHarness h;
  late _GatedStartRunner runner;
  late ManualTimers timers;
  late ManualTerminalHandle process;

  setUp(() async {
    timers = ManualTimers();
    runner = _GatedStartRunner();
    process = ManualTerminalHandle();
    h = await TerminalHarness.start(
      runner: runner,
      agentCapabilities: _negotiated,
      terminalStreamTimer: timers.create,
    );
    await h.startTurn();
    h.fake.drainSentMessages();
    // `terminal/create` с запросом потока: `runner.start` повисает на gate.
    await h.createTerminal(1, stream: 's1');
  });

  tearDown(() => h.app.dispose());

  void expectLateCreateIgnored() {
    expect(process.killCalls, 1, reason: 'опоздавший процесс убит один раз');
    expect(h.responseTo(1), isNull, reason: 'ответа в мёртвый транспорт нет');
    expect(
      h.fake.sentMessages.whereType<JsonRpcNotification>().where(
        (n) => n.method.startsWith('_codelab/terminal/'),
      ),
      isEmpty,
    );
    expect(
      h.app.diagnostics.where(
        (d) =>
            d.severity == DiagnosticSeverity.error &&
            d.source == 'application.terminal',
      ),
      isEmpty,
    );
    expect(
      h.app.diagnostics.where(
        (d) => d.message.startsWith('Started terminal process'),
      ),
      isEmpty,
    );
  }

  void expectIgnoredOnce(int id, String kind) {
    final ignored = h.logs('event_ignored').single;
    expect(ignored.context['kind'], kind);
    expect(ignored.context['reason'], 'connection_lost');
    expect(ignored.context['method'], terminalCreateMethod);
    expect(ignored.context['request_id'], '$id');
  }

  Future<void> finishStartAndCheck() async {
    runner.startGate.complete(process);
    await timers.settle();
    expectLateCreateIgnored();
    expectIgnoredOnce(1, 'terminal_create_result');
    // Не зарегистрирован: dispose не находит его в реестре и не убивает снова,
    // и не зависает на `TerminalRequestHandler._pendingStarts`.
    await h.app.dispose();
    expect(process.killCalls, 1);
  }

  test(
    'fake.fail во время runner.start: процесс убит, не зарегистрирован',
    () async {
      h.fake.fail(
        AcpTransportException(
          code: AcpTransportErrorCode.disconnected,
          message: 'обрыв',
        ),
      );
      await timers.settle();
      expect(h.app.connectionState, isA<ClientConnectionFailed>());

      await finishStartAndCheck();
    },
  );

  test('событие failure при открытом транспорте во время runner.start: '
      'процесс убит, не зарегистрирован', () async {
    h.fake.emitEvent(
      AcpTransportEvent.failure(
        AcpTransportException(
          code: AcpTransportErrorCode.protocolViolation,
          message: 'нарушение',
        ),
      ),
    );
    await timers.settle();
    expect(h.app.connectionState, isA<ClientConnectionFailed>());
    expect(h.fake.state, AcpTransportState.connected);

    await finishStartAndCheck();
  });

  test('обрыв и повторное подключение (снова Ready) до возврата '
      'runner.start: процесс убит, не зарегистрирован', () async {
    h.fake.fail(
      AcpTransportException(
        code: AcpTransportErrorCode.disconnected,
        message: 'обрыв',
      ),
    );
    await timers.settle();
    final replacement = FakeAcpTransport();
    addTearDown(replacement.close);
    await h.app.reconnect(
      ReconnectCommand(transportFactory: () => replacement),
    );
    expect(h.app.connectionState, isA<ClientConnectionReady>());
    replacement.drainSentMessages();

    runner.startGate.complete(process);
    await timers.settle();

    expect(process.killCalls, 1);
    expect(
      replacement.sentMessages.whereType<JsonRpcResponse>(),
      isEmpty,
      reason: 'ответ старого соединения не уходит в новое',
    );
    await h.app.dispose();
    expect(process.killCalls, 1);
  });

  test('connect поверх живого соединения во время runner.start: процесс '
      'убит, не зарегистрирован', () async {
    final replacement = FakeAcpTransport();
    addTearDown(replacement.close);
    await h.app.connect(replacement);
    replacement.drainSentMessages();

    runner.startGate.complete(process);
    await timers.settle();

    expect(process.killCalls, 1);
    expect(replacement.sentMessages.whereType<JsonRpcResponse>(), isEmpty);
    await h.app.dispose();
    expect(process.killCalls, 1);
  });

  group('runner.start завершился ошибкой', () {
    final errors = <String, Object>{
      'TerminalStartFailure': const TerminalStartFailure('нет команды'),
      'неожиданная ошибка': StateError('сбой адаптера'),
    };
    for (final MapEntry(key: name, value: error) in errors.entries) {
      test('$name после обрыва: ошибка агенту не отправляется', () async {
        h.fake.fail(
          AcpTransportException(
            code: AcpTransportErrorCode.disconnected,
            message: 'обрыв',
          ),
        );
        await timers.settle();
        expect(h.app.connectionState, isA<ClientConnectionFailed>());

        runner.startGate.completeError(error);
        await timers.settle();

        expect(h.responseTo(1), isNull);
        expect(
          h.app.diagnostics.where((d) => d.source == 'application.protocol'),
          isEmpty,
          reason: 'в мёртвый транспорт ничего не отправлялось',
        );
        expectIgnoredOnce(1, 'terminal_response');
      });

      test('контроль: $name без обрыва уходит агенту', () async {
        runner.startGate.completeError(error);
        await timers.settle();

        expect(h.responseTo(1)?.error, isNotNull);
        expect(h.logs('event_ignored'), isEmpty);
      });
    }
  });

  group('кадр terminal/create, дождавшийся в очереди после обрыва', () {
    Future<void> emitCreate() async {
      h.fake.emitInbound(
        JsonRpcMessage.request(
          id: const JsonRpcId.integer(2),
          method: terminalCreateMethod,
          params: const CreateTerminalRequest(
            sessionId: harnessSession,
            command: 'cmd',
          ).toJson(),
        ),
      );
      await timers.settle();
    }

    void expectRejectedBeforeStart() {
      expect(runner.startCalls, 1, reason: 'второй запрос не стартовал');
      expect(h.responseTo(2), isNull);
    }

    test('Failed: процесс не стартует, ответа нет', () async {
      h.fake.emitEvent(
        AcpTransportEvent.failure(
          AcpTransportException(
            code: AcpTransportErrorCode.protocolViolation,
            message: 'нарушение',
          ),
        ),
      );
      await timers.settle();
      expect(h.app.connectionState, isA<ClientConnectionFailed>());

      await emitCreate();
      expectIgnoredOnce(2, 'terminal_create_request');
      runner.startGate.complete(process);
      await timers.settle();

      expectRejectedBeforeStart();
    });
  });
}

// Ответ на `terminal/output`, `terminal/wait_for_exit`, `terminal/kill` и
// `terminal/release` после самопроизвольного обрыва соединения
// (§9 AGENTS.md; acp-terminal-client «Ответ на terminal-запрос только в соединение запроса»). Поколение при
// обрыве без переподключения не растёт, поэтому одной сверки поколения мало:
// обработчик, дождавшийся процесса уже после Failed/Disconnected, не должен
// слать ответ в мёртвый транспорт (ложная диагностика отправки) — вместо этого
// пишется `event_ignored`. Порядок событий задают `Completer`-ы,
// `Future.delayed` не используется.

import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

import 'terminal_output_harness.dart';

/// Процесс, чей `kill` завершается по команде теста: запрос `kill`/`release`
/// «висит» в обработчике, пока тест не отпустит затвор.
///
/// Затвор [killGate] общий для всех вызовов `kill`: его же ждёт и
/// `TerminalRequestHandler._killAll` при обрыве, поэтому `kill`/`release`-тесты
/// отпускают его только после обрыва, а `tearDown` — если тест не отпустил.
/// [waitGate] управляет `waitForExit` (ошибка ожидания — тест ветки ошибки).
final class _GatedKillHandle extends ManualTerminalHandle {
  final killGate = Completer<void>();
  final waitGate = Completer<TerminalProcessState>();

  /// Вызывается при чтении `output`: тест рвёт соединение, пока обработчик
  /// строит ответ.
  void Function()? onOutput;

  @override
  String get output {
    onOutput?.call();
    return super.output;
  }

  @override
  Future<TerminalProcessState> waitForExit() =>
      waitGate.isCompleted ? super.waitForExit() : _either();

  Future<TerminalProcessState> _either() =>
      Future.any([waitGate.future, super.waitForExit()]);

  @override
  Future<void> kill() {
    killCalls++;
    return killGate.future;
  }
}

void main() {
  late TerminalHarness h;
  late ManualTimers timers;
  late _GatedKillHandle process;

  setUp(() async {
    timers = ManualTimers();
    process = _GatedKillHandle();
    h = await TerminalHarness.start(
      runner: QueueTerminalRunner([process]),
      terminalStreamTimer: timers.create,
    );
    await h.startTurn();
    h.fake.drainSentMessages();
    await h.createTerminal(1);
    await timers.settle();
    expect(h.responseTo(1), isNotNull, reason: 'терминал создан');
  });

  tearDown(() async {
    if (!process.killGate.isCompleted) {
      process.killGate.complete();
    }
    await h.app.dispose();
  });

  Future<void> sendRequest(
    int id,
    String method,
    Map<String, Object?> params,
  ) async {
    h.fake.emitInbound(
      JsonRpcMessage.request(
        id: JsonRpcId.integer(id),
        method: method,
        params: params,
      ),
    );
    await timers.settle();
  }

  const terminalId = TerminalId('term-1');
  final waitParams = const WaitForTerminalExitRequest(
    sessionId: harnessSession,
    terminalId: terminalId,
  ).toJson();
  final outputParams = const TerminalOutputRequest(
    sessionId: harnessSession,
    terminalId: terminalId,
  ).toJson();
  final killParams = const KillTerminalCommandRequest(
    sessionId: harnessSession,
    terminalId: terminalId,
  ).toJson();
  final releaseParams = const ReleaseTerminalRequest(
    sessionId: harnessSession,
    terminalId: terminalId,
  ).toJson();

  Future<void> dropConnection() async {
    h.fake.fail(
      AcpTransportException(
        code: AcpTransportErrorCode.disconnected,
        message: 'обрыв',
      ),
    );
    await timers.settle();
    expect(h.app.connectionState, isA<ClientConnectionFailed>());
  }

  void expectResponseSuppressed(int id, String method) {
    expect(h.responseTo(id), isNull, reason: 'ответа в мёртвый транспорт нет');
    expect(
      h.app.diagnostics.where(
        (d) =>
            d.severity == DiagnosticSeverity.error &&
            (d.source == 'application.terminal' ||
                d.source == 'application.protocol'),
      ),
      isEmpty,
      reason: 'нет диагностики об ошибке отправки',
    );
    final ignored = h
        .logs('event_ignored')
        .where(
          (r) =>
              r.context['kind'] == 'terminal_response' &&
              r.context['method'] == method &&
              r.context['request_id'] == '$id',
        );
    expect(ignored, hasLength(1));
    expect(ignored.single.context['reason'], 'connection_lost');
  }

  group('terminal/wait_for_exit', () {
    test('обрыв, затем выход процесса: ответ не отправляется', () async {
      await sendRequest(2, terminalWaitForExitMethod, waitParams);
      expect(h.responseTo(2), isNull, reason: 'обработчик ждёт процесс');
      await dropConnection();
      process.exit(exitCode: 0);
      await timers.settle();

      expectResponseSuppressed(2, terminalWaitForExitMethod);
    });

    test('обрыв, затем ошибка ожидания: ошибка не отправляется', () async {
      await sendRequest(2, terminalWaitForExitMethod, waitParams);
      expect(h.responseTo(2), isNull);
      await dropConnection();
      process.waitGate.completeError(StateError('сбой ожидания'));
      await timers.settle();

      expect(h.responseTo(2), isNull);
      expect(
        h.app.diagnostics.where((d) => d.source == 'application.protocol'),
        isEmpty,
        reason: 'в мёртвый транспорт ничего не отправлялось',
      );
      expect(
        h.logs('event_ignored').where((r) => r.context['request_id'] == '2'),
        hasLength(1),
      );
    });

    test('кадр, дождавшийся в очереди после обрыва: отбрасывается', () async {
      // Событие failure при открытом транспорте: кадр ещё можно доставить,
      // как будто он дожидался в очереди inbound (так же в late-create тесте).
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
      await sendRequest(3, terminalWaitForExitMethod, waitParams);

      expectResponseSuppressed(3, terminalWaitForExitMethod);
    });

    test('контроль: без обрыва ответ уходит', () async {
      await sendRequest(2, terminalWaitForExitMethod, waitParams);
      process.exit(exitCode: 0);
      await timers.settle();

      expect(h.responseTo(2), isNotNull);
      expect(h.logs('event_ignored'), isEmpty);
    });
  });

  group('terminal/output', () {
    test('кадр, дождавшийся в очереди после обрыва: отбрасывается', () async {
      // Транспорт открыт, соединение уже Failed (как у wait_for_exit выше).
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
      final readsBefore = process.outputReads;
      await sendRequest(3, terminalOutputMethod, outputParams);

      expectResponseSuppressed(3, terminalOutputMethod);
      expect(process.outputReads, readsBefore, reason: 'процесс не читали');
    });

    test('обрыв, пока строится ответ: ответ не отправляется', () async {
      process.onOutput = () {
        process.onOutput = null;
        h.fake.fail(
          AcpTransportException(
            code: AcpTransportErrorCode.disconnected,
            message: 'обрыв',
          ),
        );
      };
      await sendRequest(2, terminalOutputMethod, outputParams);

      expect(h.app.connectionState, isA<ClientConnectionFailed>());
      expectResponseSuppressed(2, terminalOutputMethod);
    });

    test('после обрыва и переподключения запрос получает ответ', () async {
      await dropConnection();
      final replacement = FakeAcpTransport();
      addTearDown(replacement.close);
      // Завершения процессов прежнего соединения переподключение не ждёт.
      await h.app.reconnect(
        ReconnectCommand(transportFactory: () => replacement),
      );
      replacement.drainSentMessages();
      replacement.emitInbound(
        JsonRpcMessage.request(
          id: const JsonRpcId.integer(9),
          method: terminalOutputMethod,
          params: outputParams,
        ),
      );
      await timers.settle();

      // Терминал прежнего соединения завершён, поэтому ответ — ошибка
      // «Unknown terminal»; важно, что он ушёл в новое соединение.
      final response = replacement.sentMessages
          .whereType<JsonRpcResponse>()
          .single;
      expect(response.id, const JsonRpcId.integer(9));
      expect(response.error, isNotNull);
      expect(h.logs('event_ignored'), isEmpty);
    });

    test('контроль: без обрыва ответ уходит', () async {
      await sendRequest(2, terminalOutputMethod, outputParams);

      expect(h.responseTo(2), isNotNull);
      expect(h.logs('event_ignored'), isEmpty);
    });
  });

  group('terminal/kill', () {
    test('обрыв во время kill: ответ не отправляется', () async {
      await sendRequest(2, terminalKillMethod, killParams);
      expect(process.killCalls, 1, reason: 'обработчик ждёт kill');
      await dropConnection();
      process.killGate.complete();
      await timers.settle();

      expectResponseSuppressed(2, terminalKillMethod);
      expect(process.killCalls, 2, reason: 'ещё один kill — при обрыве');
    });

    test('контроль: без обрыва ответ уходит', () async {
      await sendRequest(2, terminalKillMethod, killParams);
      process.killGate.complete();
      await timers.settle();

      expect(h.responseTo(2), isNotNull);
      expect(h.logs('event_ignored'), isEmpty);
    });
  });

  group('terminal/release', () {
    test('обрыв во время kill: ответ не отправляется', () async {
      await sendRequest(2, terminalReleaseMethod, releaseParams);
      expect(process.killCalls, 1, reason: 'обработчик ждёт kill');
      await dropConnection();
      process.killGate.complete();
      await timers.settle();

      expectResponseSuppressed(2, terminalReleaseMethod);
      expect(process.killCalls, 2, reason: 'ещё один kill — при обрыве');
    });

    test('контроль: без обрыва ответ уходит', () async {
      await sendRequest(2, terminalReleaseMethod, releaseParams);
      process.killGate.complete();
      await timers.settle();

      expect(h.responseTo(2), isNotNull);
      expect(h.logs('event_ignored'), isEmpty);
    });
  });
}

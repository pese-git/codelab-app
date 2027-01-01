@TestOn('!windows')
library;

import 'dart:async';
import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_transports/codelab_acp_transports.dart';
import 'package:codelab_acp_transports/io.dart';
import 'package:test/test.dart';

/// Очередь записи stdio-транспорта (agent-transports «Очередь записи
/// клиентского stdio-транспорта»; design.md change
/// `serialize-client-sends-and-permission-answers`, D1–D3).
///
/// Почему реальный процесс: занятость stdin, полный буфер канала и
/// `Broken pipe` создаёт только ОС. Тест POSIX-only: опирается на `sh`.
void main() {
  late Directory tmp;
  late List<Object> unhandled;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('stdio_send_test_');
    unhandled = [];
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  /// Выполняет [body] в зоне, где видны необработанные ошибки `Future`.
  Future<void> guarded(Future<void> Function() body) async {
    final done = Completer<void>();
    runZonedGuarded(
      // Ошибка тела передаётся вручную: сама она границу зоны не проходит.
      () => body().then(done.complete, onError: done.completeError),
      (error, _) => unhandled.add(error),
    );
    await done.future;
    await pumpEventQueue();
    expect(unhandled, isEmpty);
  }

  /// Запускает `sh -c` [script] и ждёт `ready` в stderr.
  Future<(StdioAcpTransport, List<AcpTransportEvent>)> startAgent(
    String script,
  ) async {
    final transport = StdioAcpTransport(
      StdioAcpTransportConfig(command: 'sh', args: ['-c', script]),
    );
    // Упавший тест не должен оставить процесс без владельца.
    addTearDown(
      () => transport.close(timeout: const Duration(milliseconds: 200)),
    );
    final events = <AcpTransportEvent>[];
    final ready = Completer<void>();
    transport.events.listen((event) {
      events.add(event);
      if (event is AcpTransportDiagnostic &&
          event.message == 'ready' &&
          !ready.isCompleted) {
        ready.complete();
      }
    });
    await transport.start();
    await ready.future.timeout(const Duration(seconds: 5));
    return (transport, events);
  }

  test('отправки одного такта доходят целиком и по порядку', () async {
    await guarded(() async {
      final transport = StdioAcpTransport(
        const StdioAcpTransportConfig(command: 'cat'),
      );
      final received = <String>[];
      final all = Completer<void>();
      transport.inbound.listen((message) {
        received.add((message as JsonRpcNotification).method);
        if (received.length == 1000) all.complete();
      });
      await transport.start();

      await Future.wait([
        for (var i = 0; i < 1000; i++) transport.send(_message('m$i')),
      ]);
      await all.future.timeout(const Duration(seconds: 10));

      expect(received, [for (var i = 0; i < 1000; i++) 'm$i']);
      await transport.close();
    });
  });

  test('ошибка кодирования касается только своего сообщения', () async {
    await guarded(() async {
      final transport = StdioAcpTransport(
        const StdioAcpTransportConfig(command: 'cat'),
      );
      final received = <String>[];
      final both = Completer<void>();
      transport.inbound.listen((message) {
        received.add((message as JsonRpcNotification).method);
        if (received.length == 2) both.complete();
      });
      await transport.start();

      final outcomes = await Future.wait([
        _outcome(transport.send(_message('first'))),
        _outcome(
          transport.send(
            JsonRpcMessage.notification(
              method: 'bad',
              params: {'value': Object()},
            ),
          ),
        ),
        _outcome(transport.send(_message('third'))),
      ]);
      await both.future.timeout(const Duration(seconds: 5));

      expect(outcomes, [null, AcpTransportErrorCode.sendFailed, null]);
      expect(received, ['first', 'third']);
      await transport.close();
    });
  });

  // Внук наследует stdin: канал остаётся открытым и после выхода агента,
  // поэтому сам `flush` никогда не завершится.
  for (final (name, grandchild) in [
    ('агент', ''),
    ('агент, чей stdin держит внук,', 'sleep 4 <&0 >/dev/null 2>&1 & '),
  ]) {
    test('$name вышел посреди очереди: все отправки завершаются', () async {
      await guarded(() async {
        final exit = File('${tmp.path}/exit');
        final (transport, events) = await startAgent(
          '${grandchild}echo ready >&2; '
          "while [ ! -e '${exit.path}' ]; do sleep 0.05; done; exit 3",
        );
        final order = <String>[];
        transport.events.listen((event) {
          if (event is! AcpTransportFailure) return;
          order.add('failure');
          // `close` из подписчика не меняет код ошибки отправок.
          transport.close(timeout: const Duration(milliseconds: 200)).ignore();
        });

        final outcomes = [
          for (var i = 0; i < 3; i++)
            _outcome(transport.send(_message('m$i', size: _large))).then((o) {
              order.add('send');
              return o;
            }),
        ];
        exit.createSync();

        expect(
          await Future.wait(outcomes).timeout(const Duration(seconds: 3)),
          everyElement(AcpTransportErrorCode.sendFailed),
        );
        expect(
          events.whereType<AcpTransportFailure>().single.error.code,
          AcpTransportErrorCode.disconnected,
        );
        if (grandchild.isNotEmpty) {
          expect(order, ['failure', 'send', 'send', 'send']);
        }
        await transport.close(timeout: const Duration(milliseconds: 200));
      });
    });
  }

  test('агент закрыл stdin: ошибку получает каждая отправка', () async {
    await guarded(() async {
      final (transport, events) = await startAgent(
        'exec 0<&-; echo ready >&2; while :; do sleep 1; done',
      );

      expect(
        await _outcome(transport.send(_message('first'))),
        AcpTransportErrorCode.sendFailed,
      );
      expect(
        await _outcome(transport.send(_message('second'))),
        AcpTransportErrorCode.sendFailed,
      );
      expect(events.whereType<AcpTransportFailure>(), isEmpty);
      expect(transport.state, AcpTransportState.connected);
      await transport.close(timeout: const Duration(milliseconds: 200));
    });
  });

  test('close дописывает начатое, отклоняет остальное, агент получает EOF, '
      'а не SIGTERM', () async {
    await guarded(() async {
      final output = File('${tmp.path}/out');
      final finished = File('${tmp.path}/eof');
      final termed = File('${tmp.path}/term');
      final (transport, _) = await startAgent(
        "trap 'touch \"${termed.path}\"' TERM; echo ready >&2; "
        "cat > '${output.path}'; touch '${finished.path}'",
      );

      final outcomes = [
        for (final name in ['first', 'second', 'third'])
          _outcome(transport.send(_message(name, size: _large))),
      ];
      await transport.close();

      expect(await Future.wait(outcomes), [
        null,
        AcpTransportErrorCode.closed,
        AcpTransportErrorCode.closed,
      ]);
      final lines = output.readAsLinesSync();
      expect(lines, hasLength(1));
      expect(
        (decodeJsonRpcMessage(lines.single) as JsonRpcNotification).method,
        'first',
      );
      expect(finished.existsSync(), isTrue);
      expect(termed.existsSync(), isFalse);
    });
  });

  test('агент не читает stdin: close завершает отправки в свой срок', () async {
    await guarded(() async {
      final (transport, _) = await startAgent(_ignoringAgent);
      final clock = Stopwatch()..start();
      final finishedAt = <Duration>[];
      final outcomes = [
        for (var i = 0; i < 3; i++)
          _outcome(transport.send(_message('m$i', size: _large))).then((o) {
            finishedAt.add(clock.elapsed);
            return o;
          }),
      ];
      clock.reset();
      await transport.close(timeout: const Duration(milliseconds: 200));

      expect(clock.elapsed, lessThan(const Duration(milliseconds: 3200)));
      expect(
        await Future.wait(outcomes),
        everyElement(AcpTransportErrorCode.closed),
      );
      expect(finishedAt[1], lessThan(const Duration(milliseconds: 150)));
      expect(finishedAt[2], greaterThan(const Duration(milliseconds: 150)));
      expect(finishedAt[2], lessThan(const Duration(seconds: 1)));
    });
  });

  test('повторный close сокращает ожидание начатой записи', () async {
    await guarded(() async {
      final (transport, _) = await startAgent(_ignoringAgent);
      final outcome = _outcome(transport.send(_message('m', size: _large)));
      final clock = Stopwatch()..start();
      final first = transport.close(timeout: const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final second = transport.close(
        timeout: const Duration(milliseconds: 200),
      );

      expect(
        await outcome.timeout(const Duration(seconds: 2)),
        AcpTransportErrorCode.closed,
      );
      await Future.wait([first, second]);
      expect(clock.elapsed, lessThan(const Duration(milliseconds: 3200)));
    });
  });
}

/// Больше буфера канала: запись не закончится, пока агент не читает.
const _large = 1 << 20;

const _ignoringAgent =
    "trap '' TERM; echo ready >&2; while :; do sleep 1; done";

JsonRpcMessage _message(String method, {int size = 1}) =>
    JsonRpcMessage.notification(method: method, params: {'x': 'y' * size});

/// Код ошибки отправки или `null` при успехе.
Future<AcpTransportErrorCode?> _outcome(Future<void> send) => send.then(
  (_) => null,
  onError: (Object error) => (error as AcpTransportException).code,
);

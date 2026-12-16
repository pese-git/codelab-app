// Поток вывода и выхода терминала по запросу агента (задача 2.3 change
// `stream-background-job-output`; spec acp-terminal-client «Поток вывода и
// выхода терминала по запросу агента»: «Терминал с потоком», «Многобайтный
// символ на границе чанков», «Отставание больше буфера», «Терминал без
// запроса потока», «Поток не согласован», «Release до выхода»; design.md D4).
//
// Красные тесты: отправитель `_codelab/terminal/*` появится в задаче 2.4.
// Источник вывода — `changes` и `outputSince` фейкового процесса
// (`ManualTerminalHandle`, `terminal_output_harness.dart`), а не поток байт.
// Время окна объединения (50 мс) задают «часы теста» `ManualTimers`: порядок
// событий детерминирован, `Future.delayed` не используется.
//
// Допущение по API (spec имён не задаёт): конструктор `AcpClientApplication`
// принимает фабрику таймера `terminalStreamTimer` окна объединения.
//
// Тесты не фиксируют, идёт ли первый кусок сразу или в конце окна: спек
// требует лишь «не чаще одного `output` в 50 мс», смещений без повторов и
// порядка «ответ → output → exit».

import 'dart:convert';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

import 'terminal_output_harness.dart';

const _outputMethod = '_codelab/terminal/output';
const _exitMethod = '_codelab/terminal/exit';

/// Ответ агента на `initialize`, согласующий `terminalEvents`.
const _negotiated = AgentCapabilities(
  meta: {
    'codelab': {
      'terminalEvents': {'version': 1},
    },
  },
);

/// Уведомления `_codelab/terminal/*` в порядке отправки.
List<JsonRpcNotification> _stream(FakeAcpTransport fake) => fake.sentMessages
    .whereType<JsonRpcNotification>()
    .where((n) => n.method.startsWith('_codelab/terminal/'))
    .toList();

List<Map<String, Object?>> _outputs(
  FakeAcpTransport fake, {
  String? terminal,
}) => [
  for (final n in _stream(fake))
    if (n.method == _outputMethod &&
        (terminal == null || (n.params! as Map)['terminalId'] == terminal))
      (n.params! as Map).cast<String, Object?>(),
];

List<Map<String, Object?>> _exits(FakeAcpTransport fake, {String? terminal}) =>
    [
      for (final n in _stream(fake))
        if (n.method == _exitMethod &&
            (terminal == null || (n.params! as Map)['terminalId'] == terminal))
          (n.params! as Map).cast<String, Object?>(),
    ];

int _bytes(String text) => utf8.encode(text).length;

/// Проверяет «без повторов»: каждое `offset` не меньше конца предыдущего
/// куска; возвращает смещение конца последнего.
int _expectNoRepeats(List<Map<String, Object?>> outputs) {
  var end = 0;
  for (final o in outputs) {
    final offset = o['offset']! as int;
    expect(offset, greaterThanOrEqualTo(end), reason: 'повтор смещения');
    end = offset + _bytes(o['text']! as String);
  }
  return end;
}

void main() {
  late TerminalHarness h;
  late ManualTimers timers;

  setUp(() => timers = ManualTimers());
  tearDown(() => h.dispose());

  Future<TerminalHarness> start(
    TerminalProcessHandle handle, {
    AgentCapabilities? agent = _negotiated,
  }) => TerminalHarness.start(
    runner: QueueTerminalRunner([handle]),
    agentCapabilities: agent,
    terminalStreamTimer: timers.create,
  );

  group('Терминал с потоком', () {
    test('ответ — только terminalId и раньше уведомлений; output без '
        'пропусков и повторов; один exit после output', () async {
      final process = ManualTerminalHandle()..append('early');
      h = await start(process);
      await h.startTurn();

      await h.createTerminal(1, stream: 's1');
      process
        ..append('hello')
        ..append('world')
        ..exit(exitCode: 0);
      await timers.settle();

      final response = h.responseTo(1)!;
      expect(response, isA<JsonRpcResponse>());
      expect((response.result! as Map).keys, ['terminalId']);
      final all = h.fake.sentMessages;
      final responseIndex = all.indexOf(response);
      final firstStream = all.indexWhere(
        (m) => m is JsonRpcNotification && m.method.startsWith('_codelab/'),
      );
      expect(firstStream, greaterThan(responseIndex));

      final outputs = _outputs(h.fake);
      expect(outputs, isNotEmpty);
      expect(outputs.every((o) => o['stream'] == 's1'), isTrue);
      expect(outputs.every((o) => o['sessionId'] == 'session-1'), isTrue);
      expect(outputs.every((o) => o['terminalId'] == 'term-1'), isTrue);
      expect(outputs.first['offset'], 0);
      expect(outputs.map((o) => o['text']).join(), 'earlyhelloworld');
      expect(_expectNoRepeats(outputs), 15);
      // Смещения идут встык: пропусков нет.
      var expected = 0;
      for (final o in outputs) {
        expect(o['offset'], expected);
        expected += _bytes(o['text']! as String);
      }

      final exits = _exits(h.fake);
      expect(exits, hasLength(1));
      expect(exits.single['stream'], 's1');
      expect(exits.single['sessionId'], 'session-1');
      expect(exits.single['terminalId'], 'term-1');
      expect(exits.single['outputBytes'], 15);
      expect((exits.single['exitStatus']! as Map)['exitCode'], 0);
      // Порядок: ответ → output → exit.
      expect(_stream(h.fake).last.method, _exitMethod);
    });

    test('выход процесса до create: после ответа уходят весь вывод и exit, '
        'ответ первым', () async {
      final process = ManualTerminalHandle()
        ..append('done\n')
        ..exit(exitCode: 3);
      h = await start(process);
      await h.startTurn();

      await h.createTerminal(1, stream: 's1');
      await timers.settle();

      final response = h.responseTo(1)!;
      final all = h.fake.sentMessages;
      expect(
        all.indexWhere(
          (m) => m is JsonRpcNotification && m.method == _outputMethod,
        ),
        greaterThan(all.indexOf(response)),
      );
      expect(_outputs(h.fake).map((o) => o['text']).join(), 'done\n');
      expect(_exits(h.fake).single['outputBytes'], 5);
      expect((_exits(h.fake).single['exitStatus']! as Map)['exitCode'], 3);
    });

    test('exit по сигналу: exitCode пуст, signal — имя', () async {
      final process = ManualTerminalHandle();
      h = await start(process);
      await h.startTurn();
      await h.createTerminal(1, stream: 's1');

      process.exit(signal: 'SIGTERM');
      await timers.settle();

      final status = _exits(h.fake).single['exitStatus']! as Map;
      expect(status['exitCode'], isNull);
      expect(status['signal'], 'SIGTERM');
    });

    test(
      'сигнал без новых байт не даёт уведомления: пустых output нет',
      () async {
        final process = ManualTerminalHandle();
        h = await start(process);
        await h.startTurn();
        await h.createTerminal(1, stream: 's1');

        process
          ..append('')
          ..append('x')
          ..append('');
        await timers.settle();

        expect(_outputs(h.fake).map((o) => o['text']).join(), 'x');
        expect(
          _outputs(h.fake).every((o) => (o['text']! as String).isNotEmpty),
          isTrue,
        );
      },
    );

    test('чтение идёт с курсора через outputSince, полный output не '
        'читается, maxBytes не больше 64 КиБ', () async {
      final process = ManualTerminalHandle();
      h = await start(process);
      await h.startTurn();
      await h.createTerminal(1, stream: 's1');

      process.append('abc');
      await timers.settle();
      process.append('def');
      await timers.settle();

      expect(process.sinceCalls, isNotEmpty);
      expect(process.sinceCalls.every((c) => c.maxBytes <= 65536), isTrue);
      expect(process.sinceCalls.map((c) => c.offset), contains(3));
      expect(process.outputReads, 0);
    });

    test('два терминала с потоком: у каждого свои stream и смещения', () async {
      final a = ManualTerminalHandle();
      final b = ManualTerminalHandle();
      h = await TerminalHarness.start(
        runner: QueueTerminalRunner([a, b]),
        agentCapabilities: _negotiated,
        terminalStreamTimer: timers.create,
      );
      await h.startTurn();
      await h.createTerminal(1, stream: 'sa');
      await h.createTerminal(2, stream: 'sb');

      a.append('AAAA');
      b.append('bb');
      a.append('A');
      await timers.settle();

      final fromA = _outputs(h.fake, terminal: 'term-1');
      final fromB = _outputs(h.fake, terminal: 'term-2');
      expect(fromA.every((o) => o['stream'] == 'sa'), isTrue);
      expect(fromB.every((o) => o['stream'] == 'sb'), isTrue);
      expect(fromA.map((o) => o['text']).join(), 'AAAAA');
      expect(fromB.map((o) => o['text']).join(), 'bb');
      expect(fromB.first['offset'], 0);
    });
  });

  group('Объединение (D4)', () {
    test('окно потока — 50 мс; в одном окне не больше одного output, '
        'остальное уходит одним куском в конце окна', () async {
      final process = ManualTerminalHandle();
      h = await start(process);
      await h.startTurn();
      await h.createTerminal(1, stream: 's1');

      for (final piece in ['a', 'b', 'c', 'd', 'e']) {
        process.append(piece);
      }
      await pump();

      // До срабатывания таймера окна: не больше одного уведомления.
      expect(_outputs(h.fake).length, lessThanOrEqualTo(1));
      await timers.settle();

      final outputs = _outputs(h.fake);
      expect(outputs.map((o) => o['text']).join(), 'abcde');
      expect(outputs.length, lessThanOrEqualTo(2));
      expect(timers.requested, isNotEmpty);
      expect(
        timers.requested.every((d) => d == const Duration(milliseconds: 50)),
        isTrue,
      );
      _expectNoRepeats(outputs);
    });

    test('text одного уведомления не больше 64 КиБ: 200 КиБ уходят '
        'несколькими уведомлениями встык', () async {
      final process = ManualTerminalHandle();
      h = await start(process);
      await h.startTurn();
      await h.createTerminal(1, stream: 's1');
      final payload = 'x' * (200 * 1024);

      process
        ..append(payload)
        ..exit(exitCode: 0);
      await timers.settle();

      final outputs = _outputs(h.fake);
      expect(outputs.length, greaterThanOrEqualTo(4));
      expect(
        outputs.every((o) => _bytes(o['text']! as String) <= 65536),
        isTrue,
      );
      expect(outputs.map((o) => o['text']).join(), payload);
      expect(_expectNoRepeats(outputs), payload.length);
      expect(_exits(h.fake).single['outputBytes'], payload.length);
    });
  });

  group('Многобайтный символ на границе чанков', () {
    test('половина символа не уходит; offset следующего уведомления '
        'учитывает оба байта', () async {
      final process = ManualTerminalHandle();
      h = await start(process);
      await h.startTurn();
      await h.createTerminal(1, stream: 's1');

      process.append('a');
      await timers.settle();
      process.appendBytes([0xD1]); // первый байт `ё`
      await timers.settle();
      expect(
        _outputs(h.fake).map((o) => o['text']).join(),
        isNot(contains('�')),
      );
      process
        ..appendBytes([0x91]) // второй байт `ё`
        ..append('z')
        ..exit(exitCode: 0);
      await timers.settle();

      final outputs = _outputs(h.fake);
      expect(outputs.map((o) => o['text']).join(), 'aёz');
      expect(outputs.any((o) => (o['text']! as String).contains('�')), isFalse);
      var expected = 0;
      for (final o in outputs) {
        expect(o['offset'], expected);
        expected += _bytes(o['text']! as String);
      }
      expect(expected, 4);
      expect(_exits(h.fake).single['outputBytes'], 4);
    });
  });

  group('Неверные байты в потоке (2.10e)', () {
    test('нормализованные позиции: offset 0 и 6 (или один output) без '
        'пропусков, exit — outputBytes 8', () async {
      // Фейк из `codelab_acp_testing` нормализует сырые байты как адаптер
      // (`appendBytes`); `ManualTerminalHandle` сырые байты не нормализует.
      final process = FakeTerminalProcessHandle();
      h = await start(process);
      await h.startTurn();
      await h.createTerminal(1, stream: 's1');

      process.appendBytes([0x61, 0xFF, 0x62, 0x0A]); // a, неверный байт, b
      await timers.settle();
      process
        ..appendBytes([0x63, 0x0A])
        ..exit(exitCode: 0);
      await timers.settle();

      final outputs = _outputs(h.fake);
      expect(outputs.map((o) => o['text']).join(), 'a\u{FFFD}b\nc\n');
      var expected = 0;
      for (final o in outputs) {
        expect(o['offset'], expected, reason: 'пропуск или повтор смещения');
        expected += _bytes(o['text']! as String);
      }
      expect(expected, 8);
      expect(_exits(h.fake).single['outputBytes'], 8);
    });
  });

  group('Отставание больше буфера', () {
    test('вытеснение даёт пропуск offset; последнее output кончается '
        'позицией 4096; exit — outputBytes 4096', () async {
      final process = ManualTerminalHandle(byteLimit: 1024);
      h = await start(process);
      await h.startTurn();
      await h.createTerminal(1, stream: 's1', outputByteLimit: 1024);

      // Внутри одного окна: 4096 байт, буфер хранит лишь последние 1024.
      process
        ..append('y' * 4096)
        ..exit(exitCode: 0);
      await timers.settle();

      final outputs = _outputs(h.fake);
      expect(outputs, isNotEmpty);
      var sent = 0;
      var gap = false;
      for (final o in outputs) {
        final offset = o['offset']! as int;
        if (offset > sent) {
          gap = true;
          expect(offset, greaterThanOrEqualTo(3072));
        }
        sent = offset + _bytes(o['text']! as String);
      }
      expect(gap, isTrue, reason: 'пропуск должен быть виден по offset');
      expect(sent, 4096);
      expect(_exits(h.fake).single['outputBytes'], 4096);
    });
  });

  group('Терминал без запроса потока', () {
    test('согласовано, но terminal/create без _meta: уведомлений нет, '
        'терминал работает как прежде', () async {
      final process = ManualTerminalHandle();
      h = await start(process);
      await h.startTurn();
      await h.createTerminal(1);

      process
        ..append('hello')
        ..exit(exitCode: 0);
      await timers.settle();
      await h.terminalRequest(2, terminalOutputMethod, 'term-1');

      expect(_stream(h.fake), isEmpty);
      final output = h.responseTo(2)!.result! as Map;
      expect(output['output'], 'hello');
    });
  });

  group('Поток не согласован', () {
    test('агент не ответил ключом, но terminal/create с stream: терминал '
        'ведётся без потока', () async {
      final process = ManualTerminalHandle();
      h = await start(process, agent: null);
      await h.startTurn();
      await h.createTerminal(1, stream: 's1');

      process
        ..append('hello')
        ..exit(exitCode: 0);
      await timers.settle();
      await h.terminalRequest(2, terminalOutputMethod, 'term-1');

      expect(_stream(h.fake), isEmpty);
      expect(h.responseTo(1), isNotNull);
      expect((h.responseTo(2)!.result! as Map)['output'], 'hello');
    });

    test('агент ответил terminalEvents другой версии: поток не идёт', () async {
      final process = ManualTerminalHandle();
      h = await start(
        process,
        agent: const AgentCapabilities(
          meta: {
            'codelab': {
              'terminalEvents': {'version': 2},
            },
          },
        ),
      );
      await h.startTurn();
      await h.createTerminal(1, stream: 's1');

      process
        ..append('x')
        ..exit(exitCode: 0);
      await timers.settle();

      expect(_stream(h.fake), isEmpty);
    });
  });

  group('Release до выхода', () {
    test('после ответа на terminal/release уведомлений нет; поздний '
        'вывод и выход процесса отбрасываются', () async {
      final process = ManualTerminalHandle();
      h = await start(process);
      await h.startTurn();
      await h.createTerminal(1, stream: 's1');
      process.append('before');
      await timers.settle();

      await h.terminalRequest(2, terminalReleaseMethod, 'term-1');
      final releaseResponse = h.responseTo(2)!;
      final cut = h.fake.sentMessages.indexOf(releaseResponse);
      process
        ..append('late')
        ..exit(exitCode: 0);
      await timers.settle();

      expect(process.killCalls, 1);
      final after = h.fake.sentMessages
          .skip(cut + 1)
          .whereType<JsonRpcNotification>()
          .where((n) => n.method.startsWith('_codelab/terminal/'));
      expect(after, isEmpty);
      expect(_exits(h.fake), isEmpty);
    });

    test('сигнал, ждавший окна, при release не отправляется', () async {
      final process = ManualTerminalHandle();
      h = await start(process);
      await h.startTurn();
      await h.createTerminal(1, stream: 's1');
      process.append('first');
      await pump();
      process.append('pending'); // ждёт конца окна

      await h.terminalRequest(2, terminalReleaseMethod, 'term-1');
      final cut = h.fake.sentMessages.indexOf(h.responseTo(2)!);
      await timers.settle();

      final after = h.fake.sentMessages
          .skip(cut + 1)
          .whereType<JsonRpcNotification>()
          .where((n) => n.method.startsWith('_codelab/terminal/'));
      expect(after, isEmpty);
    });
  });

  group('Поколение соединения и dispose', () {
    test('поздний сигнал процесса прежнего поколения не отправляется ни в '
        'старый, ни в новый транспорт', () async {
      final process = ManualTerminalHandle();
      h = await start(process);
      await h.startTurn();
      await h.createTerminal(1, stream: 's1');
      process.append('old');
      await timers.settle();
      final before = _stream(h.fake).length;

      final replacement = FakeAcpTransport()
        ..initializeAgentCapabilities = _negotiated;
      addTearDown(replacement.close);
      await h.app.reconnect(
        ReconnectCommand(transportFactory: () => replacement),
      );
      process
        ..append('late')
        ..exit(exitCode: 0);
      await timers.settle();

      expect(_stream(h.fake).length, before);
      expect(_stream(replacement), isEmpty);
    });

    test('самопроизвольный обрыв соединения закрывает поток: после выхода '
        'процесса нет ни уведомлений, ни диагностики сбоя отправки (§9, '
        'acp-terminal-client)', () async {
      final process = ManualTerminalHandle();
      h = await start(process);
      await h.startTurn();
      await h.createTerminal(1, stream: 's1');
      process.append('a');
      await timers.settle();
      final before = _stream(h.fake).length;

      h.fake.fail(
        AcpTransportException(
          code: AcpTransportErrorCode.disconnected,
          message: 'обрыв',
        ),
      );
      await timers.settle();
      process
        ..append('late')
        ..exit(exitCode: 0);
      await timers.settle();

      expect(h.app.connectionState, isA<ClientConnectionFailed>());
      expect(_stream(h.fake).length, before);
      expect(
        h.app.diagnostics.where(
          (d) =>
              d.severity == DiagnosticSeverity.error &&
              d.source == 'application.terminal',
        ),
        isEmpty,
      );
    });

    test('Failed при ещё открытом транспорте: output/exit процесса не '
        'уходят агенту, нет error-диагностики application.terminal', () async {
      final process = ManualTerminalHandle();
      h = await start(process);
      await h.startTurn();
      await h.createTerminal(1, stream: 's1');
      process.append('a');
      await timers.settle();
      final before = _stream(h.fake).length;

      // Событие failure без смены состояния fake: транспорт остаётся
      // connected, так что отправка физически возможна.
      h.fake.emitEvent(
        AcpTransportEvent.failure(
          AcpTransportException(
            code: AcpTransportErrorCode.protocolViolation,
            message: 'нарушение',
          ),
        ),
      );
      await timers.settle();
      process
        ..append('late')
        ..exit(exitCode: 0);
      await timers.settle();

      expect(h.app.connectionState, isA<ClientConnectionFailed>());
      expect(h.fake.state, AcpTransportState.connected);
      expect(_stream(h.fake).length, before);
      expect(
        h.app.diagnostics.where(
          (d) =>
              d.severity == DiagnosticSeverity.error &&
              d.source == 'application.terminal',
        ),
        isEmpty,
      );
    });

    test('dispose отменяет отправитель: сигналы после dispose ничего не '
        'отправляют', () async {
      final process = ManualTerminalHandle();
      h = await start(process);
      await h.startTurn();
      await h.createTerminal(1, stream: 's1');
      process.append('a');
      await timers.settle();
      final before = _stream(h.fake).length;

      await h.app.dispose();
      process
        ..append('b')
        ..exit(exitCode: 0);
      await timers.settle();

      expect(_stream(h.fake).length, before);
    });
  });
}

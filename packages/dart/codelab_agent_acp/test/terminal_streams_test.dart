import 'dart:convert';

import 'package:codelab_agent_acp/src/terminal_events.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

/// Реестр потоков `terminalEvents` и приёмник потока без сервера: форма и
/// пределы, очередь до `bind`, скачок смещения, журнал пропусков, символ
/// замены (change `stream-background-job-output`, задача 2.10e; design.md D4
/// «Форма и размер», «Скачок смещения», «Очередь до привязки», «Журнал
/// пропусков», «Снятие с реестра»; agent-acp-server, одноимённые сценарии).
///
/// Почему отдельно от `terminal_events_test.dart`: гонку «уведомление раньше
/// ответа `terminal/create`» и пределы очереди через сервер не воспроизвести
/// детерминированно, а прямой вызов [TerminalStreams.deliver] до
/// [TerminalStreams.bind] — это ровно та ветка. Красные тесты падают по
/// отсутствию поведения (API не меняется, компиляция проходит).
///
/// Как устроены тесты: логгер — `RecordingLogger`, вывод задачи — подписчик
/// [TerminalOutputStream.chunks]; синхронизация — `pumpEventQueue()`.
void main() {
  late RecordingLogger logger;
  late TerminalStreams streams;
  late TerminalOutputStream sink;
  late String stream;
  late List<String> chunks;

  const session = 'sess_1';
  // Текст строки о потере — константа ядра (`terminalGapNote`), как у
  // `TerminalMirror`; в ней есть хвостовой перевод строки.
  const gapNote = terminalGapNote;
  const maxSafe = 9007199254740991; // 2^53 − 1.

  setUp(() {
    logger = RecordingLogger();
    streams = TerminalStreams(logger: logger);
    sink = TerminalOutputStream(logger: logger, sessionId: session);
    stream = streams.register(session, sink);
    chunks = [];
    sink.chunks.listen(chunks.add);
  });

  Map<String, Object?> output(
    int offset,
    String text, {
    String? streamName,
    String terminalId = 'term_1',
    Map<String, Object?> extra = const {},
  }) => {
    'sessionId': session,
    'terminalId': terminalId,
    'stream': streamName ?? stream,
    'offset': offset,
    'text': text,
    ...extra,
  };

  Map<String, Object?> exit(
    int outputBytes, {
    Object? status = const {'exitCode': 0},
    String terminalId = 'term_1',
  }) => {
    'sessionId': session,
    'terminalId': terminalId,
    'stream': stream,
    'outputBytes': outputBytes,
    'exitStatus': status,
  };

  List<String> reasons() => [
    for (final r in logger.eventsOf('acp.terminal.event_dropped'))
      '${r.fields['reason']}',
  ];

  Future<void> settle() => pumpEventQueue();

  group('форма и пределы', () {
    final bad = <String, Map<String, Object?> Function()>{
      'stream длиннее 64': () => output(0, 'a', streamName: 's' * 65),
      'sessionId длиннее 256': () => {
        ...output(0, 'a'),
        'sessionId': 's' * 257,
      },
      'terminalId длиннее 256': () => output(0, 'a', terminalId: 't' * 257),
      'offset 2^53': () => output(maxSafe + 1, 'a'),
      'offset дробный': () => {...output(0, 'a'), 'offset': 1.5},
      'offset отрицательный': () => output(-1, 'a'),
      'text не строка': () => {...output(0, 'a'), 'text': 5},
      'text больше 64 КиБ': () => output(0, 'x' * (64 * 1024 + 1)),
      'text больше 64 КиБ в байтах': () => output(0, 'é' * (32 * 1024 + 1)),
    };

    for (final MapEntry(:key, :value) in bad.entries) {
      test('output: $key — malformed до очереди и реестра', () async {
        // Поток ещё не привязан: неверная форма не должна попасть в очередь.
        streams.deliver(value(), isExit: false);
        expect(reasons(), ['malformed']);

        streams.bind(stream, 'term_1');
        await settle();

        expect(chunks, isEmpty);
        // При bind очередь пуста: второй записи о сбросе нет.
        expect(reasons(), ['malformed']);
        for (final r in logger.eventsOf('acp.terminal.event_dropped')) {
          expect('${r.fields}', isNot(contains('s' * 65)));
        }
      });
    }

    test('exit: signal длиннее 32, outputBytes 2^53 и не целое — malformed, '
        'exit не применён', () async {
      streams.bind(stream, 'term_1');
      streams.deliver(exit(0, status: {'signal': 'S' * 33}), isExit: true);
      streams.deliver(exit(maxSafe + 1), isExit: true);
      streams.deliver({...exit(0), 'outputBytes': 1.5}, isExit: true);
      streams.deliver(exit(0, status: {'exitCode': 'zero'}), isExit: true);
      await settle();

      expect(reasons(), List.filled(4, 'malformed'));
      expect(sink.isDone, isFalse);
    });

    test('границы допустимы: stream 64 (неизвестный — unknown_stream без '
        'значения), text ровно 64 КиБ, signal 32, outputBytes 2^53 − 1; '
        'неизвестные поля игнорируются', () async {
      streams.bind(stream, 'term_1');
      streams.deliver(output(0, 'a', streamName: 's' * 64), isExit: false);
      expect(reasons(), ['unknown_stream']);
      expect(logger.eventsOf('acp.terminal.event_dropped').single.fields, {
        'reason': 'unknown_stream',
      });

      streams.deliver(
        output(0, 'x' * (64 * 1024), extra: {'future': 1, 'x': <Object?>[]}),
        isExit: false,
      );
      streams.deliver(
        exit(maxSafe, status: {'exitCode': null, 'signal': 'S' * 32, 'k': 1}),
        isExit: true,
      );
      await settle();

      expect(reasons(), ['unknown_stream']);
      expect(chunks.first, 'x' * (64 * 1024));
      expect(sink.isDone, isTrue);
    });

    test('event_dropped при unknown_stream и malformed не несёт ключа '
        'stream; при найденном потоке (terminal_mismatch) — несёт', () {
      streams.bind(stream, 'term_1');
      streams.deliver(output(0, 'a', streamName: 'alien'), isExit: false);
      streams.deliver({'sessionId': session, 'stream': 5}, isExit: false);
      streams.deliver('not a map', isExit: false);
      streams.deliver(output(0, 'a', terminalId: 'other'), isExit: false);

      final events = logger.eventsOf('acp.terminal.event_dropped');
      expect(
        [for (final e in events) e.fields['reason']],
        ['unknown_stream', 'malformed', 'malformed', 'terminal_mismatch'],
      );
      expect(events[0].fields.containsKey('stream'), isFalse);
      expect(events[1].fields.containsKey('stream'), isFalse);
      expect(events[2].fields.containsKey('stream'), isFalse);
      expect(events[3].fields['stream'], stream);
    });
  });

  group('очередь до привязки', () {
    test('уведомление раньше ответа: output и exit до bind применяются при '
        'bind по порядку, exit внутри очереди закрывает поток', () async {
      streams.deliver(output(0, 'early\n'), isExit: false);
      streams.deliver(exit(6), isExit: true);
      expect(chunks, isEmpty);
      expect(sink.isDone, isFalse);

      streams.bind(stream, 'term_1');
      final exitStatus = await sink.exited;
      await settle();

      expect(chunks, ['early\n']);
      expect(exitStatus.exitCode, 0);
      expect(streams.length, 0);
      expect(reasons(), isEmpty);
    });

    test('предел по числу: 257-е уведомление — backlog_full', () async {
      for (var i = 0; i < 257; i++) {
        streams.deliver(output(i, 'a'), isExit: false);
      }
      expect(reasons(), ['backlog_full']);

      streams.bind(stream, 'term_1');
      await settle();

      expect(chunks, hasLength(256));
    });

    test('предел по цене: пять output по 64 КиБ — в очередь три (цена '
        'text + 512, не больше 256 КиБ), два — backlog_full', () async {
      final big = 'x' * (64 * 1024);
      for (var i = 0; i < 5; i++) {
        streams.deliver(output(i * big.length, big), isExit: false);
      }
      expect(reasons(), ['backlog_full', 'backlog_full']);

      streams.bind(stream, 'term_1');
      await settle();

      expect(chunks, [big, big, big]);
    });

    test('exit стоит 512: когда output занял очередь почти целиком, exit '
        'не влезает — backlog_full, поток не завершён', () async {
      final big = 'x' * (64 * 1024);
      for (var i = 0; i < 3; i++) {
        streams.deliver(output(i * big.length, big), isExit: false);
      }
      // 3 * (65536 + 512) + (63000 + 512) = 261656 <= 262144; exit (+512)
      // дал бы 262168 > 262144.
      streams.deliver(output(3 * big.length, 'y' * 63000), isExit: false);
      expect(reasons(), isEmpty);
      streams.deliver(exit(0), isExit: true);

      streams.bind(stream, 'term_1');
      await settle();

      expect(reasons(), ['backlog_full']);
      expect(sink.isDone, isFalse);
    });

    test('terminalId очереди сверяется при bind: чужой — terminal_mismatch, '
        'остальные применены, недостающий вывод — строка о потере', () async {
      final big = 'x' * (64 * 1024);
      streams.deliver(output(0, big), isExit: false);
      streams.deliver(
        output(big.length, big, terminalId: 'term_other'),
        isExit: false,
      );
      streams.deliver(output(2 * big.length, big), isExit: false);
      expect(reasons(), isEmpty, reason: 'до bind terminalId сверить не с чем');

      streams.bind(stream, 'term_1');
      await settle();

      expect(reasons(), ['terminal_mismatch']);
      expect(chunks, [big, gapNote, big]);
    });

    test('неверная форма до очереди не занимает место: 3 по 64 КиБ после '
        'мусора принимаются все', () async {
      final big = 'x' * (64 * 1024);
      for (var i = 0; i < 50; i++) {
        streams.deliver(output(0, 'x' * (64 * 1024 + 1)), isExit: false);
      }
      for (var i = 0; i < 3; i++) {
        streams.deliver(output(i * big.length, big), isExit: false);
      }
      streams.bind(stream, 'term_1');
      await settle();

      expect(chunks, [big, big, big]);
      expect(reasons().where((r) => r == 'backlog_full'), isEmpty);
    });
  });

  group('скачок смещения', () {
    test('offset > received + 2^32 — offset_jump, received не меняется, '
        'следующий честный output принят', () async {
      streams.bind(stream, 'term_1');
      streams.deliver(output(0, 'hello\nworld\n'), isExit: false);
      streams.deliver(output(12 + 4294967296 + 1, 'far\n'), isExit: false);
      streams.deliver(output(12, 'next\n'), isExit: false);
      await settle();

      expect(reasons(), ['offset_jump']);
      expect(chunks, ['hello\nworld\n', 'next\n']);
      expect(logger.eventsOf('acp.terminal.stream_gap'), isEmpty);
    });

    test('ровно received + 2^32 — обычный пропуск, не скачок', () async {
      streams.bind(stream, 'term_1');
      streams.deliver(output(0, 'a'), isExit: false);
      streams.deliver(output(1 + 4294967296, 'b'), isExit: false);
      await settle();

      expect(reasons(), isEmpty);
      expect(chunks, ['a', gapNote, 'b']);
    });

    test('у exit скачок не проверяется: outputBytes огромный — потеря и '
        'выход', () async {
      streams.bind(stream, 'term_1');
      streams.deliver(exit(1 << 40), isExit: true);
      await settle();

      expect(reasons(), isEmpty);
      expect(chunks, [gapNote]);
      expect(sink.isDone, isTrue);
    });
  });

  group('журнал пропусков', () {
    Future<void> threeGaps() async {
      streams.bind(stream, 'term_1');
      // received: 0 → 101 → 202 → 303; пропуски по 100 байт.
      streams.deliver(output(100, 'a'), isExit: false);
      streams.deliver(output(201, 'b'), isExit: false);
      streams.deliver(output(302, 'c'), isExit: false);
      await settle();
    }

    test('три пропуска и exit: три строки о потере, один stream_gap '
        'и один stream_gaps (gaps 3, dropped_bytes 300) при exit', () async {
      await threeGaps();
      expect(logger.eventsOf('acp.terminal.stream_gaps'), isEmpty);

      streams.deliver(exit(303), isExit: true);
      await settle();

      expect(chunks.where((c) => c == gapNote), hasLength(3));
      final first = logger.eventsOf('acp.terminal.stream_gap');
      expect(first, hasLength(1));
      expect(first.single.level, LogLevel.warning);
      expect(first.single.fields, {
        'session_id': session,
        'stream': stream,
        'expected': 0,
        'got': 100,
      });
      final total = logger.eventsOf('acp.terminal.stream_gaps');
      expect(total, hasLength(1));
      expect(total.single.level, LogLevel.warning);
      expect(total.single.fields, {
        'session_id': session,
        'stream': stream,
        'gaps': 3,
        'dropped_bytes': 300,
      });
    });

    test('один пропуск — stream_gaps не пишется', () async {
      streams.bind(stream, 'term_1');
      streams.deliver(output(100, 'a'), isExit: false);
      streams.deliver(exit(101), isExit: true);
      await settle();

      expect(logger.eventsOf('acp.terminal.stream_gap'), hasLength(1));
      expect(logger.eventsOf('acp.terminal.stream_gaps'), isEmpty);
    });

    test('итог пишется и при release, разрыве, снятии с реестра — один '
        'раз на поток', () async {
      await threeGaps();
      sink.closeOnRelease();
      streams.unregister(stream);
      sink.markLost();
      await settle();
      expect(logger.eventsOf('acp.terminal.stream_gaps'), hasLength(1));

      // Разрыв соединения.
      final lostSink = TerminalOutputStream(logger: logger, sessionId: session);
      final lostStream = streams.register(session, lostSink);
      streams.bind(lostStream, 'term_2');
      streams.deliver(
        output(10, 'a', streamName: lostStream, terminalId: 'term_2'),
        isExit: false,
      );
      streams.deliver(
        output(30, 'b', streamName: lostStream, terminalId: 'term_2'),
        isExit: false,
      );
      lostSink.markLost();
      await settle();
      final totals = logger.eventsOf('acp.terminal.stream_gaps');
      expect(totals, hasLength(2));
      expect(totals.last.fields['gaps'], 2);
      // 10 до первого 'a' (received → 11), затем 30 − 11 = 19.
      expect(totals.last.fields['dropped_bytes'], 10 + 19);
    });

    test('снятие с реестра без выхода закрывает поток и пишет итог', () async {
      await threeGaps();

      streams.unregister(stream);
      await settle();

      expect(sink.isDone, isTrue);
      expect(logger.eventsOf('acp.terminal.stream_gaps'), hasLength(1));
    });

    test('ни одна запись acp.terminal.* не содержит текста вывода', () async {
      streams.bind(stream, 'term_1');
      streams.deliver(output(100, 'SECRET-TEXT'), isExit: false);
      streams.deliver(output(400, 'SECRET-TEXT'), isExit: false);
      streams.deliver(
        output(0, 'SECRET-TEXT', streamName: 'zz'),
        isExit: false,
      );
      streams.deliver(exit(0), isExit: true);
      await settle();

      final dump = [
        for (final r in logger.records)
          if (r.event.startsWith('acp.terminal.')) '${r.event} ${r.fields}',
      ].join('\n');
      expect(dump, isNot(contains('SECRET')));
      expect(logger.eventsOf('acp.terminal.stream_gaps'), isNotEmpty);
    });
  });

  group('текст с символом замены', () {
    test('a\u{FFFD}b\\n (6 байт), затем c\\n с offset 6 и exit 8: вывод без '
        'строки о потере и без stream_gap', () async {
      final text = 'a\u{FFFD}b\n';
      expect(utf8.encode(text), hasLength(6));
      streams.bind(stream, 'term_1');
      streams.deliver(output(0, text), isExit: false);
      streams.deliver(output(6, 'c\n'), isExit: false);
      streams.deliver(exit(8), isExit: true);
      await settle();

      expect(chunks, ['a\u{FFFD}b\n', 'c\n']);
      expect(logger.eventsOf('acp.terminal.stream_gap'), isEmpty);
      expect(logger.eventsOf('acp.terminal.stream_gaps'), isEmpty);
      expect(reasons(), isEmpty);
    });
  });
}

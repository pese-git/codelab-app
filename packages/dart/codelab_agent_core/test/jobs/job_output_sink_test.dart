import 'dart:convert';
import 'dart:typed_data';

// Приёмник внутренний и в барель не экспортируется (D4).
import 'package:codelab_agent_core/src/jobs/job_output_sink.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

/// Приёмник вывода фоновой задачи (design.md change `add-background-jobs`,
/// D7, D9; `17-9-background-commands.md` §17.9.4 без журнала вывода;
/// задача 1.9, красный тест до 1.10).
///
/// Закрепляет API: `JobOutputSink({required Clock clock, int bufferBytes})`;
/// `add(String chunk)`; `finish()` (сброс остатка, дальше чанки
/// отбрасываются); `total` — байты UTF-8 уже сброшенного в кольцо потока;
/// `availableFrom` — первая позиция, которая ещё есть в кольце;
/// `read(int from)` и `tail(int lines)` дают `JobOutputSlice(text, from, to,
/// total, gaps)`, где `gaps` — недоступные диапазоны `[(a, b)]` внутри
/// запрошенного. Строка без `\n` ждёт в остатке и в `total` не входит.
void main() {
  late FakeClock clock;

  JobOutputSink sink0({int bufferBytes = 1 << 20}) =>
      JobOutputSink(clock: clock, bufferBytes: bufferBytes);

  setUp(() => clock = FakeClock());

  group('сборка строк', () {
    test('a line split across chunks is emitted once, when complete', () {
      final sink = sink0();

      sink.add('ab');
      sink.add('c');
      expect(sink.total, 0);
      sink.add('\n');

      expect(sink.total, 4);
      expect(sink.read(0).text, 'abc\n');
    });

    test('a chunk with several lines emits whole lines and keeps the rest', () {
      final sink = sink0();

      sink.add('a\nb\nc');

      expect(sink.total, 4);
      expect(sink.read(0).text, 'a\nb\n');
    });

    test('finish flushes the unfinished line without waiting', () {
      final sink = sink0();
      sink.add('prompt> ');

      sink.finish();

      expect(sink.read(0).text, 'prompt> ');
      expect(sink.total, 8);
    });

    test('chunks after finish are dropped (AGENTS.md §9)', () {
      final sink = sink0();
      sink.add('one\n');
      sink.finish();

      sink.add('late\n');

      expect(sink.total, 4);
      expect(sink.read(0).text, 'one\n');
    });

    test('finish cancels the idle timer', () {
      final sink = sink0();
      sink.add('no newline');
      expect(clock.pendingTimers, 1);

      sink.finish();

      expect(clock.pendingTimers, 0);
    });
  });

  group('сброс строки без перевода', () {
    test('4095 bytes are held, 4096 are flushed', () {
      final sink = sink0();

      sink.add('x' * 4095);
      expect(sink.total, 0);
      sink.add('y');

      expect(sink.total, 4096);
    });

    test('the threshold counts UTF-8 bytes, not characters', () {
      final sink = sink0();

      // 'я' — два байта: 2047 символов — 4094 байта, 2048 — ровно 4096.
      sink.add('я' * 2047);
      expect(sink.total, 0);
      sink.add('я');

      expect(sink.total, 4096);
    });

    test('250 ms is an idle timer that every chunk restarts', () async {
      final sink = sink0();

      sink.add('a'); // t = 0
      await clock.elapse(const Duration(milliseconds: 200));
      sink.add('b'); // t = 200: срок сдвинулся на t = 450
      await clock.elapse(const Duration(milliseconds: 200)); // t = 400
      expect(sink.total, 0, reason: 'no flush at t=400');
      await clock.elapse(const Duration(milliseconds: 49)); // t = 449
      expect(sink.total, 0);
      await clock.elapse(const Duration(milliseconds: 1)); // t = 450

      expect(sink.total, 2);
      expect(sink.read(0).text, 'ab');
    });

    test('a completed line cancels the wait for the remainder', () async {
      final sink = sink0();

      sink.add('abc\n');

      expect(clock.pendingTimers, 0);
      await clock.elapse(const Duration(seconds: 1));
      expect(sink.total, 4);
    });
  });

  group('вывод без маскирования (D9)', () {
    test('a secret-looking line is stored as is; positions are bytes', () {
      final sink = sink0();

      sink.add('token=sk-test0000\n');

      final slice = sink.read(0);
      expect(slice.text, 'token=sk-test0000\n');
      expect(slice.to, 18);
      expect(slice.total, 18);
    });
  });

  group('байтовые позиции исходного потока', () {
    test('positions count UTF-8 bytes of the source stream', () {
      final sink = sink0();

      sink.add('привет\n'); // 12 байт + перевод строки
      sink.add('ok\n');

      expect(sink.total, 16);
      final slice = sink.read(13);
      expect(slice.text, 'ok\n');
      expect(slice.from, 13);
      expect(slice.to, 16);
    });

    test('a position at or after the total reads as empty', () {
      final sink = sink0();
      sink.add('a\n');

      final slice = sink.read(2);

      expect(slice.text, isEmpty);
      expect(slice.from, 2);
      expect(slice.to, 2);
      expect(slice.gaps, isEmpty);
    });

    test('tail returns the last lines with their start position', () {
      final sink = sink0();
      sink.add('one\ntwo\nthree\nfour\n');

      final slice = sink.tail(2);

      expect(slice.text, 'three\nfour\n');
      expect(slice.from, 8);
      expect(slice.to, 19);
      expect(slice.total, 19);
    });

    test('tail with more lines than exist returns everything', () {
      final sink = sink0();
      sink.add('one\ntwo\n');

      expect(sink.tail(50).text, 'one\ntwo\n');
    });
  });

  group('кольцо', () {
    // Строки по 10 байт и лимит 100: 15 строк — 150 байт, в кольце не больше
    // 100. Обычные куски вытесняются только целиком (D7, политика
    // вытеснения), а длина строки кратна лимиту, поэтому ожидаемые границы
    // совпадают с побайтовым счётом; подрезка с головы — только для хвоста
    // строки длиннее кольца (группа ниже).
    String line(int i) => 'line-${i.toString().padLeft(4, '0')}\n';

    test('eviction keeps at most bufferBytes of the newest output', () {
      final sink = sink0(bufferBytes: 100);

      for (var i = 0; i < 15; i++) {
        sink.add(line(i));
      }

      expect(sink.total, 150, reason: 'positions never restart');
      expect(sink.availableFrom, 50);
      final slice = sink.read(sink.availableFrom);
      expect(slice.text, [for (var i = 5; i < 15; i++) line(i)].join());
      expect(slice.gaps, isEmpty);
    });

    test('reading an evicted position reports the gap', () {
      final sink = sink0(bufferBytes: 100);
      for (var i = 0; i < 15; i++) {
        sink.add(line(i));
      }

      final slice = sink.read(0);

      expect(slice.gaps, [(0, 50)]);
      expect(slice.from, 0);
      expect(slice.to, 150);
      expect(slice.text, [for (var i = 5; i < 15; i++) line(i)].join());
    });

    test('nothing is evicted below the limit', () {
      final sink = sink0(bufferBytes: 100);

      for (var i = 0; i < 10; i++) {
        sink.add(line(i));
      }

      expect(sink.availableFrom, 0);
      expect(sink.read(0).gaps, isEmpty);
    });

    test('the default ring is 1 MiB', () {
      final sink = sink0();
      final block = '${'z' * 1023}\n'; // 1 КиБ

      for (var i = 0; i < 1024; i++) {
        sink.add(block);
      }
      expect(sink.availableFrom, 0, reason: 'exactly 1 MiB still fits');
      sink.add(block);

      expect(sink.total, 1025 * 1024);
      expect(sink.availableFrom, 1024);
    });
  });

  group(
    'строка длиннее кольца (D7, agent-runtime «Строка длиннее кольца»)',
    () {
      const ring = 65536;

      test('an ASCII line of 100000 bytes keeps the last 65536', () {
        final sink = sink0(bufferBytes: ring);

        sink.add('${'a' * 99999}\n');

        expect(sink.total, 100000);
        expect(sink.availableFrom, 34464);
        final slice = sink.read(0);
        expect(slice.gaps, [(0, 34464)]);
        expect(slice.from, 0);
        expect(slice.to, 100000);
        expect(slice.total, 100000);
        expect(utf8.encode(slice.text).length, ring);
        expect(slice.text, '${'a' * 65535}\n');
      });

      test('a Cyrillic line starts at a UTF-8 character boundary', () {
        final sink = sink0(bufferBytes: ring);

        // 50000 символов по 2 байта и перевод строки: 100001 байт. Сырой
        // старт хвоста 34465 попадает внутрь символа и сдвигается на 34466.
        sink.add('${'я' * 50000}\n');

        expect(sink.total, 100001);
        expect(sink.availableFrom, 34466);
        final slice = sink.read(0);
        expect(slice.gaps, [(0, 34466)]);
        expect(slice.text, '${'я' * 32767}\n');
        expect(utf8.encode(slice.text).length, lessThanOrEqualTo(ring));
      });

      test('tail counts the stored tail of such a line as one line', () {
        final sink = sink0(bufferBytes: ring);
        sink.add('ab\n');
        sink.add('${'a' * 99999}\n');

        final one = sink.tail(1);
        final several = sink.tail(5);

        expect(sink.total, 100003);
        expect(one.text, '${'a' * 65535}\n');
        expect(one.from, sink.availableFrom);
        expect(one.total, 100003);
        expect(
          several.text,
          one.text,
          reason: 'старые куски вытеснены целиком',
        );
      });

      test('an earlier short line is evicted whole, positions keep going', () {
        final sink = sink0(bufferBytes: ring);
        sink.add('ab\n');

        sink.add('${'a' * 99999}\n');
        sink.add('next\n');

        expect(sink.total, 100008);
        expect(sink.read(sink.availableFrom).text, endsWith('a\nnext\n'));
        expect(sink.read(100003).text, 'next\n');
      });
    },
  );

  group('offset внутри многобайтного символа (D7)', () {
    test('is moved forward to the next character boundary', () {
      final sink = sink0();
      sink.add('привет\n');

      final slice = sink.read(1); // середина 'п' (байты 0-1)

      expect(slice.from, 2);
      expect(slice.text, 'ривет\n');
      expect(slice.to, 13);
      expect(slice.gaps, isEmpty);
    });

    test('a position on a boundary is kept', () {
      final sink = sink0();
      sink.add('привет\n');

      final slice = sink.read(2);

      expect(slice.from, 2);
      expect(slice.text, 'ривет\n');
    });

    test('a position beyond total is clamped to total', () {
      final sink = sink0();
      sink.add('a\n');

      final slice = sink.read(99);

      expect(slice.from, 2);
      expect(slice.to, 2);
      expect(slice.text, isEmpty);
    });

    test('срез в середине кольца: из нужных кусков, граница UTF-8 цела', () {
      final sink = sink0();
      // Строки разной длины: «щ» — два байта, чтобы граница среза попала
      // внутрь символа.
      final lines = [for (var i = 0; i < 40; i++) 'щ$i-line\n'];
      lines.forEach(sink.add);
      final all = utf8.encode(lines.join());

      // Читаем по 7 байт подряд: склейка срезов должна дать исходный вывод.
      final out = BytesBuilder();
      var pos = 0;
      while (pos < sink.total) {
        final slice = sink.slice(pos, maxBytes: 7);
        expect(slice.from, pos);
        expect(slice.to, greaterThan(pos));
        expect(utf8.encode(slice.text).length, slice.to - slice.from);
        out.add(utf8.encode(slice.text));
        pos = slice.to;
      }
      expect(out.takeBytes(), all);

      // Срез строго из середины: позиция внутри «щ» сдвигается вперёд.
      final mid = sink.slice(all.indexOf(0xD1, 50) + 1, maxBytes: 5);
      expect(mid.text, isNot(contains('\uFFFD')));
    });
  });
}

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

  // Задача 1.2 change `bound-background-job-memory` (design.md, D2, D9):
  // кольцо — сплошные байты, учёт — `retainedBytes`, а не RSS.
  group('кольцо — сплошные байты (bound-background-job-memory, D2)', () {
    test('short lines do not bloat the ring: retainedBytes stays near '
        'bufferBytes', () {
      // Сценарий «Короткие строки не раздувают кольцо»: 4 МиБ строк `y\n` в
      // кольцо 1 МиБ. Объект на строку стоил бы ~80 байт кучи на 2 байта
      // вывода; сплошное кольцо — не больше `bufferBytes` + постоянная.
      final sink = sink0();
      final chunk = 'y\n' * (64 << 9);

      for (var i = 0; i < 64; i++) {
        sink.add(chunk);
      }

      expect(sink.total, 4 << 20);
      expect(sink.availableFrom, (4 << 20) - (1 << 20));
      expect(
        sink.retainedBytes,
        lessThanOrEqualTo((1 << 20) + JobOutputSink.overheadBytes),
      );
      expect(sink.read(sink.availableFrom).text.length, 1 << 20);
    });

    test('the storage grows by doubling from 4 KiB', () {
      final sink = sink0();

      sink.add('a\n');
      expect(
        sink.retainedBytes,
        lessThanOrEqualTo(4096 + JobOutputSink.overheadBytes),
      );
      sink.add('${'b' * 9000}\n');

      expect(sink.retainedBytes, lessThan(64 << 10));
      expect(sink.read(0).text, 'a\n${'b' * 9000}\n');
    });

    test('a line longer than 4096 bytes but shorter than the ring is trimmed '
        'from the head', () {
      // «Длинная строка короче кольца подрезается»: кольцо 20000, первая
      // строка 10000 байт, вторая 15000: нужно вытеснить 5000 байт, начало
      // следующей строки в 5000 байтах от точки (больше порога 4096), поэтому
      // голова первой строки подрезается ровно на нехватку.
      final sink = sink0(bufferBytes: 20000);
      sink.add('${'x' * 9999}\n');

      sink.add('${'b' * 14999}\n');

      expect(sink.total, 25000);
      expect(sink.availableFrom, 5000);
      final slice = sink.read(0);
      expect(slice.gaps, [(0, 5000)]);
      expect(utf8.encode(slice.text).length, 20000);
      expect(slice.text, startsWith('xxxx'));
      expect(
        sink.retainedBytes,
        lessThanOrEqualTo(20000 + JobOutputSink.overheadBytes),
      );
    });

    test('the threshold: a line start 4096 bytes away evicts the line whole, '
        '4097 trims', () {
      // Первая строка 8192 байта, затем строка так, чтобы нужная точка `c`
      // отстояла от начала второй строки ровно на 4096 и на 4097 байт.
      final whole = sink0(bufferBytes: 20000);
      whole.add('${'a' * 8191}\n');
      whole.add('${'b' * 15903}\n'); // конец 24096, c = 4096, e - c = 4096
      expect(whole.availableFrom, 8192);

      final trimmed = sink0(bufferBytes: 20000);
      trimmed.add('${'a' * 8191}\n');
      trimmed.add('${'b' * 15902}\n'); // конец 24095, c = 4095, e - c = 4097
      expect(trimmed.availableFrom, 4095);
    });

    test('a short line is evicted whole (unchanged)', () {
      final sink = sink0(bufferBytes: 10000);

      for (var i = 0; i < 4; i++) {
        sink.add('${'s' * 2999}\n');
      }

      expect(sink.total, 12000);
      expect(sink.availableFrom, 3000);
      expect(sink.read(3000).text, '${'s' * 2999}\n' * 3);
    });

    test('a trimmed head starts at a UTF-8 character boundary', () {
      final sink = sink0(bufferBytes: 20000);
      sink.add('${'я' * 9000}\n'); // 18001 байт

      sink.add('${'b' * 4999}\n'); // конец 23001, c = 3001 внутри символа

      expect(sink.availableFrom, 3002);
      final text = sink.read(sink.availableFrom).text;
      expect(text, startsWith('я'));
      expect(text, isNot(contains('�')));
    });

    test('a chunk longer than the ring keeps its tail by the same rule', () {
      final sink = sink0(bufferBytes: 1000);

      sink.add('${'k' * 2999}\n');

      expect(sink.total, 3000);
      expect(sink.availableFrom, 2000);
      expect(sink.read(2000).text, '${'k' * 999}\n');
      expect(sink.retainedBytes, lessThanOrEqualTo(1000 + 256));
    });

    test('a newline only at the very end of the data does not empty the ring: '
        'the ring is trimmed from the head at a UTF-8 boundary (D2)', () {
      final sink = sink0(bufferBytes: 1000);
      sink.add('a' * 900);

      // Точка подрезки 201; единственный `\n` — последний байт данных, в
      // пределах 4096 байт от неё: `lineStart == newEnd`, строки после него нет.
      sink.add('${'b' * 300}\n');

      expect(sink.total, 1201);
      expect(sink.availableFrom, 201);
      final text = sink.read(sink.availableFrom).text;
      expect(utf8.encode(text), hasLength(1000));
      expect(text, endsWith('b\n'));
    });

    test('the newline search is amortised: a 1 MiB head line without a '
        'newline does not make every eviction rescan it', () {
      // Амортизация O(1) (D2, D9): без кэша позиции каждое вытеснение
      // просматривало бы до 4096 байт одной и той же головной строки заново.
      // 200 тысяч вызовов хватает для предела `scannedBytes ≤ 2·total`.
      final sink = sink0();
      sink.add('z' * (1 << 20)); // ≥ 4096 байт без `\n`: сброс куском

      for (var i = 0; i < 200000; i++) {
        sink.add('y\n');
      }

      expect(sink.total, (1 << 20) + 400000);
      expect(sink.scannedBytes, greaterThan(0));
      expect(sink.scannedBytes, lessThanOrEqualTo(2 * sink.total));
    });

    test(
      'tail searches from the end and counts a trimmed head as one line',
      () {
        final sink = sink0(bufferBytes: 20000);
        sink.add('${'x' * 9999}\n');
        sink.add('${'b' * 14999}\n');

        expect(sink.tail(1).text, '${'b' * 14999}\n');
        expect(sink.tail(2).from, sink.availableFrom);
        expect(sink.tail(0).text, isEmpty);
      },
    );
  });

  group('compact и release (D3, D6)', () {
    JobOutputSink filled() {
      final sink = sink0();
      final line = '${'c' * 99}\n';
      for (var i = 0; i < 20000; i++) {
        sink.add(line);
      }
      return sink;
    }

    test('compact of a single long last line keeps its tail, not an empty '
        'ring (D2: lineStart == end of data)', () {
      final sink = sink0();
      sink.add('${'l' * 2999}\n'); // 3000 байт, `\n` — последний

      sink.compact(2000);

      expect(sink.total, 3000);
      expect(sink.availableFrom, 1000);
      final text = sink.read(1000).text;
      expect(utf8.encode(text), hasLength(2000));
      expect(text, endsWith('l\n'));
    });

    test('compact keeps the tail by the eviction rule, with a gap note', () {
      final sink = filled(); // 2 000 000 байт, кольцо держит последний 1 МиБ

      sink.compact(16384);

      expect(sink.total, 2000000);
      // c = 2000000 - 16384 = 1983616; ближайшая строка начинается в 1983700.
      expect(sink.availableFrom, 1983700);
      final slice = sink.read(0);
      expect(slice.gaps, [(0, 1983700)]);
      expect(utf8.encode(slice.text).length, 16300);
      expect(
        sink.retainedBytes,
        lessThanOrEqualTo(16384 + JobOutputSink.overheadBytes),
      );
      expect(sink.tail(2).text, '${'c' * 99}\n' * 2);
    });

    test('compact drops later chunks (the sink is finished)', () {
      final sink = filled();

      sink.compact(16384);
      sink.add('late\n');

      expect(sink.total, 2000000);
    });

    test('compact flushes the unfinished line first', () {
      final sink = sink0();
      sink.add('prompt> ');

      sink.compact(16384);

      expect(sink.read(0).text, 'prompt> ');
      expect(sink.retainedBytes, lessThanOrEqualTo(8 + 256));
    });

    test('compact below the data size changes nothing in the content', () {
      final sink = sink0();
      sink.add('one\ntwo\n');

      sink.compact(16384);

      expect(sink.read(0).text, 'one\ntwo\n');
      expect(sink.read(0).gaps, isEmpty);
    });

    test('release keeps total and leaves only the gap', () {
      final sink = filled();

      sink.release();

      expect(sink.total, 2000000);
      expect(sink.availableFrom, 2000000);
      final slice = sink.read(0);
      expect(slice.text, isEmpty);
      expect(slice.gaps, [(0, 2000000)]);
      expect(slice.total, 2000000);
      expect(sink.tail(5).text, isEmpty);
      expect(sink.slice(0, maxBytes: 100).text, isEmpty);
      expect(
        sink.retainedBytes,
        lessThanOrEqualTo(JobOutputSink.overheadBytes),
      );
    });
  });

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

  group('большое число мелких кусков (задача 2.16 change '
      'stream-background-job-output)', () {
    test('вытеснение с головы не растёт с числом кусков в кольце', () {
      // Строки по 2 байта (`y\n`, как `yes`): кольцо 256 КиБ держит ~131 тыс.
      // кусков, кольцо 16 КиБ - ~8 тыс. При одном и том же числе строк N
      // вытеснение `removeAt(0)` стоит O(кусков в кольце), то есть время
      // растёт примерно в 16 раз; `ListQueue` даёт O(1) и отношение ~1.
      // Сравниваем отношение времён (минимум из нескольких прогонов), а не
      // абсолютное время: тест не зависит от скорости машины.
      const measured = 40000;
      final batch = 'y\n' * 8;

      int run(int bufferBytes) {
        final sink = sink0(bufferBytes: bufferBytes);
        // Сначала заполняем кольцо (без замера): в замер должны попасть
        // только вытеснения при полном кольце, одинаковые по числу в обоих
        // прогонах.
        final fill = bufferBytes ~/ 2 ~/ 8 + 1;
        for (var i = 0; i < fill; i++) {
          sink.add(batch);
        }
        final before = sink.total;
        final watch = Stopwatch()..start();
        for (var i = 0; i < measured ~/ 8; i++) {
          sink.add(batch);
        }
        watch.stop();
        expect(sink.total - before, measured * 2);
        return watch.elapsedMicroseconds;
      }

      int best(int bufferBytes, int repeats) {
        var min = run(bufferBytes);
        for (var i = 1; i < repeats; i++) {
          final t = run(bufferBytes);
          if (t < min) min = t;
        }
        return min;
      }

      final small = best(16 << 10, 3);
      final large = best(256 << 10, 2);

      expect(
        large / small,
        lessThan(4),
        reason:
            'вытеснение с головы должно быть O(1) на кусок: '
            '16 КиБ=$small мкс, 256 КиБ=$large мкс',
      );
    });

    test('границы и содержимое кольца после массового вытеснения', () {
      final sink = sink0(bufferBytes: 330);
      for (var i = 0; i < 1000; i++) {
        sink.add('${i.toString().padLeft(8, '0')}xxxxxxxxxxxxxxxxxxxxxxxx\n');
      }

      // Строка по 33 байта: в 330 байт помещается 10 целых строк.
      expect(sink.total, 33000);
      expect(sink.availableFrom, 33000 - 10 * 33);
      final all = sink.read(0);
      expect(all.gaps, [(0, 33000 - 10 * 33)]);
      expect(all.text.split('\n').where((l) => l.isNotEmpty).length, 10);
      expect(all.text, startsWith('00000990'));
      expect(sink.tail(2).text, startsWith('00000998'));
    });
  });
}

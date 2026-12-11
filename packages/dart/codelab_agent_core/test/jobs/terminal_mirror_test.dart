import 'package:codelab_agent_core/codelab_agent_core.dart';
// Внутренние типы: в барель не экспортируются (D15.2), тест видит их по пути.
import 'package:codelab_agent_core/src/jobs/terminal_mirror.dart';
import 'package:test/test.dart';

/// Приращение зеркала терминала (design.md change
/// `add-background-jobs`, D15.3, D15.4; задача 3.4). Сценарии менеджера —
/// `job_manager_terminal_test.dart`; здесь то, что на ASCII не видно:
/// многобайтный вывод и предел якоря в байтах.
void main() {
  /// Причина потери из шага зеркала (задача 3.6, D15.3, «Якорь»): `null` —
  /// якорь однозначен, `'anchor_missing'` / `'anchor_ambiguous'` — как в поле
  /// `cause` лога `job.output_gap`.
  ///
  /// Тип причины в `lib/` ещё не выбран (задача 3.11): обращение через
  /// `dynamic` держит файл компилируемым, а прежние тесты — зелёными, пока
  /// поля `cause` нет; тесты 3.6 красные с `NoSuchMethodError`. Исполнитель
  /// 3.11 заменяет помощника прямым `step.cause` (и сравнением с выбранным
  /// типом, если это не строка).
  Object? causeOf(Object step) => (step as dynamic).cause as Object?;

  TerminalSnapshot snap(String output, {bool truncated = false}) =>
      TerminalSnapshot(output: output, truncated: truncated);

  test('без усечения приращение — хвост после уже переданного', () {
    final mirror = TerminalMirror();

    expect(mirror.advance(snap('ab\n')).delta, 'ab\n');
    final step = mirror.advance(snap('ab\ncd\n'));

    expect(step.delta, 'cd\n');
    expect(step.gap, isFalse);
  });

  test('усечение при пустом якоре (ничего не передано) — потеря вывода', () {
    final step = TerminalMirror().advance(snap('tail\n', truncated: true));

    expect(step.gap, isTrue);
    expect(step.delta, 'tail\n');
  });

  test('многобайтный вывод: якорь ≤ 4096 байт, приращение не разрезает '
      'символы и суррогатные пары', () {
    final mirror = TerminalMirror();
    // 3000 русских букв — 6000 байт: якорь короче вывода по символам.
    final head = 'ж' * 3000;
    mirror.advance(snap('$head\n'));

    // Клиент отбросил 100 символов с головы; якорь (≤ 4096 байт = ≤ 2048
    // букв) остался целиком.
    final step = mirror.advance(
      snap('${head.substring(100)}\n😀tail\n', truncated: true),
    );

    expect(step.gap, isFalse);
    expect(step.delta, '😀tail\n');
  });

  test('усечение с потерей якоря: весь ответ и gap', () {
    final mirror = TerminalMirror();
    mirror.advance(snap('first\n'));

    final step = mirror.advance(snap('second\n', truncated: true));

    expect(step.gap, isTrue);
    expect(step.delta, 'second\n');
  });

  group('неоднозначный якорь и худший случай (3.6, D15.3 «Якорь»)', () {
    // Периодический вывод на пределе `outputByteLimit`: каждый ответ — та же
    // строка той же длины. 1000 × 5 = 5000 символов > 4096, поэтому якорь
    // (последние 4096 байт) короче вывода и входит в него много раз.
    final ticks = 'tick\n' * 1000;

    test('(а) повтор tick\\n на пределе: приращение пустое, причина — '
        'anchor_ambiguous, повтора уже переданного нет', () {
      final mirror = TerminalMirror();
      mirror.advance(snap(ticks));

      final first = mirror.advance(snap(ticks, truncated: true));
      final second = mirror.advance(snap(ticks, truncated: true));

      expect(first.delta, isEmpty);
      expect(causeOf(first), 'anchor_ambiguous');
      expect(second.delta, isEmpty);
      expect(causeOf(second), 'anchor_ambiguous');
    });

    test('(б) повтор и новые строки между ответами: приращение — только '
        'новое (не длиннее нового текста плюс строки периода)', () {
      final mirror = TerminalMirror();
      mirror.advance(snap(ticks));

      const added = 'n1\nn2\nn3\n';
      final step = mirror.advance(
        snap('${'tick\n' * 990}$added', truncated: true),
      );

      expect(step.delta, contains(added));
      expect(
        step.delta.length,
        lessThanOrEqualTo(added.length + 'tick\n'.length),
      );
      expect(causeOf(step), 'anchor_ambiguous');
    });

    test('(в) вхождение якоря в новом выводе (правее seen) якорем не '
        'считается: приращение — после вхождения в старой части, без '
        'заметки', () {
      final mirror = TerminalMirror();
      final first = [for (var i = 0; i < 1000; i++) 'line-$i\n'].join();
      mirror.advance(snap(first));
      // Якорь прежнего ответа — его последние 4096 байт (ASCII).
      final anchor = first.substring(first.length - 4096);

      // Клиент отбросил 300 символов с головы, а новый вывод повторяет
      // якорь целиком: его вхождение кончается правее `first.length`.
      final step = mirror.advance(
        snap('${first.substring(300)}tail\n$anchor', truncated: true),
      );

      expect(step.delta, 'tail\n$anchor');
      expect(causeOf(step), isNull);
    });

    test('(г) якоря нет: причина anchor_missing, весь ответ', () {
      final mirror = TerminalMirror();
      mirror.advance(snap('old1\nold2\n'));

      final step = mirror.advance(snap('new1\n', truncated: true));

      expect(step.delta, 'new1\n');
      expect(causeOf(step), 'anchor_missing');
    });

    test('(д) уникальный якорь: причины нет', () {
      final mirror = TerminalMirror();
      final first = [for (var i = 0; i < 1000; i++) 'line-$i\n'].join();
      mirror.advance(snap(first));

      final step = mirror.advance(
        snap('${first.substring(300)}tail\n', truncated: true),
      );

      expect(step.delta, 'tail\n');
      expect(causeOf(step), isNull);
    });

    // Худший случай поиска. Способ: один вызов `advance` на ответе 16 МиБ
    // (`jobs.buffer_bytes` до 16 МиБ) из `a` и якоре `a…ab` (4096 байт), `b`
    // в ответе нет. Наивный `indexOf` — порядка 16·2^20 × 4096 ≈ 7·10^10
    // сравнений (минуты и часы), линейный KMP — доли секунды. Порог — 10 с
    // (`Stopwatch` и `Timeout` теста): на порядки выше линейного времени
    // даже на медленном CI и на порядки ниже наивного, поэтому не хрупок.
    test('(е) 16 МиБ из a и якорь a…ab, которого в ответе нет: advance '
        'завершается в пределах 10 с', () {
      const size = 16 * 1024 * 1024;
      final mirror = TerminalMirror();
      mirror.advance(snap('${'a' * (size - 1)}b'));

      final step = mirror.advance(snap('a' * size, truncated: true));

      expect(causeOf(step), 'anchor_missing');
      expect(step.delta.length, size);
    }, timeout: const Timeout(Duration(seconds: 10)));
  });
}

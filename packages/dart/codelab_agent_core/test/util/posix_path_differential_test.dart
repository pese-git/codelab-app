// Дифференциальная проверка `normalizePath` против `package:path`
// (spec agent-execution-env, сценарий «Дифференциальная проверка нормализации
// ядра»; design.md change `unify-host-paths`, D5).
//
// Почему: `normalizePath`/`isInside` в `posix_path.dart` не переводятся на
// `p.posix` (семантика `isWithin` и `normalize` другая, а это примитив
// containment), поэтому расхождение с эталоном ловит тест, а не замена кода.
// Характеризационный тест: код `posix_path.dart` не меняется, тест зелёный
// сразу; красный означает найденное расхождение — его разбирает человек, а
// `normalizePath` молча не правится.
//
// Для чего: если кто-то изменит `posix_path.dart`, поведение на всех
// сгенерированных путях сверяется с `p.posix.normalize(p.posix.join(...))`.
//
// Исключение: `~` и `~/…` — ядро не раскрывает домашний каталог и отдаёт
// `null`, у `p.posix` такого правила нет (D5).
import 'package:codelab_agent_core/src/util/posix_path.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Все пути длиной 0–4 сегмента из алфавита `a`, `.`, `..`, `''`, без ведущего
/// `/` и с ним. Генерация детерминирована, случайных чисел нет.
Iterable<String> _generated() sync* {
  const alphabet = ['a', 'b', '.', '..', ''];
  Iterable<List<String>> sequences(int length) sync* {
    if (length == 0) {
      yield const [];
      return;
    }
    for (final head in alphabet) {
      for (final tail in sequences(length - 1)) {
        yield [head, ...tail];
      }
    }
  }

  for (var length = 0; length <= 4; length++) {
    for (final segments in sequences(length)) {
      final joined = segments.join('/');
      yield joined;
      yield '/$joined';
    }
  }
}

bool _isHome(String path) => path == '~' || path.startsWith('~/');

void main() {
  const base = '/r';

  test('the table of fixed cases matches p.posix', () {
    const table = [
      '',
      '.',
      '..',
      'a',
      'a/b',
      'a//b',
      './a/./b',
      'a/..',
      'a/../..',
      '../../..',
      'a/b/../../..',
      '/',
      '/a',
      '/a/../b',
      '/..',
      '/../a',
      'a/',
      'a/.//',
      '/r',
      '/r/../r2',
      'a/~',
      '~a',
    ];

    for (final x in table) {
      expect(
        normalizePath(base, x),
        p.posix.normalize(p.posix.join(base, x)),
        reason: 'input: "$x"',
      );
    }
  });

  test('generated paths match p.posix', () {
    var checked = 0;
    for (final x in _generated()) {
      expect(
        normalizePath(base, x),
        p.posix.normalize(p.posix.join(base, x)),
        reason: 'input: "$x"',
      );
      checked++;
    }
    // Защита от пустого перебора: 2 * (1 + 5 + 25 + 125 + 625) путей.
    expect(checked, 1562);
  });

  test('another base gives the same agreement', () {
    for (final x in _generated().take(400)) {
      expect(
        normalizePath('/c/proj', x),
        p.posix.normalize(p.posix.join('/c/proj', x)),
        reason: 'input: "$x"',
      );
    }
  });

  test('home paths are excluded: the core returns null', () {
    for (final x in ['~', '~/', '~/a', '~/../a']) {
      expect(_isHome(x), isTrue);
      expect(normalizePath(base, x), isNull, reason: 'input: "$x"');
    }
  });
}

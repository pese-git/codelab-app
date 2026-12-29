// Тесты `HostPaths` (spec agent-execution-env «Перевод путей хоста и ядра»;
// design.md change `unify-host-paths`, D1–D3, D9).
//
// Почему: перевод пути хоста в путь ядра — граница безопасности (containment
// сравнивает только строки ядра), а `HostPaths` — чистые функции без IO.
// Поэтому тест идёт на любой ОС: стиль задаёт вариант `HostPaths`, а не ОС
// процесса.
//
// Для чего: гоняет таблицу `host_paths_cases.dart` и проверяет свойство круга
// на всех строках, где `toCore` вернул `Ok`.
//
// Красный до задачи 1.4: `HostPaths` ещё нет, файл не компилируется.
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'host_paths_cases.dart';

void main() {
  group('table', () {
    for (final c in hostPathCases) {
      test(c.title, () {
        switch (c.method) {
          case HostMethod.toCore:
            _expectResult(c, c.paths.toCore(c.input));
          case HostMethod.toCoreResolved:
            _expectResult(c, c.paths.toCoreResolved(c.input));
          case HostMethod.toHost:
            expect(c.paths.toHost(c.input), c.ok);
        }
      });
    }
  });

  group('every reserved device name is rejected in both directions', () {
    for (final name in reservedNames) {
      test(name, () {
        for (final segment in reservedSegments(name)) {
          final error = HostPaths.windows.toCore('C:\\proj\\$segment');
          expect(
            error,
            isA<Err<String, HostPathError>>().having(
              (e) => e.error.reason,
              'reason',
              HostPathRejection.invalidSegment,
            ),
            reason: 'toCore: $segment',
          );
          expect(
            HostPaths.windows.toHost('/c/proj/$segment'),
            isNull,
            reason: 'toHost: $segment',
          );
        }
      });
    }
  });

  // Свойство круга (design.md, D3): для каждого `h` с `toCore(h) == Ok(c)`
  // верно `toHost(c) != null` и `toCore(toHost(c)!) == Ok(c)`. Строка
  // `invalidSegment` в таблице нужна и для него: иначе `C:\proj\x.` давал бы
  // `/c/proj/x.`, а `toHost` — `null`.
  group('round trip', () {
    final okRows = [
      for (final c in hostPathCases)
        if (c.method != HostMethod.toHost && c.ok != null) c,
    ];

    test('the table has Ok rows for both styles', () {
      expect(okRows.where((c) => c.windows), isNotEmpty);
      expect(okRows.where((c) => !c.windows), isNotEmpty);
    });

    for (final c in okRows) {
      test(c.title, () {
        final core = c.ok!;

        final host = c.paths.toHost(core);

        expect(host, isNotNull, reason: 'toHost($core)');
        expect(c.paths.toCore(host!), Ok<String, HostPathError>(core));
      });
    }
  });

  test('HostPathError keeps the original string', () {
    final result = HostPaths.windows.toCore(r'\\server\share\x');

    expect(
      result,
      isA<Err<String, HostPathError>>()
          .having((e) => e.error.reason, 'reason', HostPathRejection.unc)
          .having((e) => e.error.path, 'path', r'\\server\share\x'),
    );
  });

  // Тексты причин (spec agent-execution-env «Тексты причин отказа»; D6).
  group('hostPathRejectionText', () {
    const expected = {
      HostPathRejection.unc: 'UNC and device paths',
      HostPathRejection.device: 'UNC and device paths',
      HostPathRejection.invalidSegment: 'invalid Windows path segment',
      HostPathRejection.empty: 'not an absolute path',
      HostPathRejection.nul: 'not an absolute path',
      HostPathRejection.notAbsolute: 'not an absolute path',
      HostPathRejection.driveRelative: 'not an absolute path',
      HostPathRejection.rootRelative: 'not an absolute path',
    };

    test('the table covers every rejection', () {
      expect(expected.keys.toSet(), HostPathRejection.values.toSet());
    });

    for (final entry in expected.entries) {
      test(entry.key.name, () {
        final text = hostPathRejectionText(entry.key);

        expect(text, entry.value);
        expect(text, isNot(contains(r'\')));
        expect(text, isNot(contains('/')));
      });
    }
  });

  test('isWindows tells the variants apart', () {
    expect(HostPaths.windows.isWindows, isTrue);
    expect(HostPaths.posix.isWindows, isFalse);
  });
}

void _expectResult(HostPathCase c, Result<String, HostPathError> actual) {
  if (c.rejection != null) {
    expect(
      actual,
      isA<Err<String, HostPathError>>()
          .having((e) => e.error.reason, 'reason', c.rejection)
          .having((e) => e.error.path, 'path', c.input),
    );
  } else {
    expect(actual, Ok<String, HostPathError>(c.ok!));
  }
}

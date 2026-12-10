import 'dart:io';

import 'package:codelab_agent_io/src/env/process_probe.dart'
    show LocalProcessProbe, parseLstart;
import 'package:test/test.dart';

/// Внутренние швы `LocalProcessProbe` (agent-execution-env «Проба процессов
/// ОС»; design.md change `add-background-jobs`, D13.9, меры 2 и 3; задача 2.8).
///
/// Почему отдельный файл: тесты ниже нуждаются в API `src/`, которого до
/// задачи 2.9 нет, и файл не компилируется. Остальные тесты пробы
/// (`process_probe_test.dart`) от этого не зависят.
///
/// ШВЫ, которые должна дать реализация 2.9 (имена — предложение; при другом
/// имени поправить здесь, а не придумывать второй механизм):
///  * функция `parseLstart(String output)` → `DateTime?` — верхнеуровневая функция в
///    `lib/src/env/process_probe.dart` (сегодня это приватный
///    `LocalProcessProbe._parseLstart`); в барель `codelab_agent_io.dart` НЕ
///    экспортируется;
///  * `@visibleForTesting LocalProcessProbe.withToolPaths` с обязательными
///    именованными списками строк `psPaths` и `killPaths` — тот же класс с подменённым списком абсолютных путей `ps` и `kill`; публичный
///    `LocalProcessProbe()` остаётся без аргументов и использует
///    `/bin/ps`, `/usr/bin/ps`, `/bin/kill`, `/usr/bin/kill`.
void main() {
  final skip = Platform.isWindows
      ? 'Q6: на Windows проба времени старта не реализуется'
      : null;

  group('Нет ps и kill из списка', () {
    Future<Process> sleeper() async {
      final process = await Process.start('sleep', ['100']);
      addTearDown(() => process.kill(ProcessSignal.sigkill));
      return process;
    }

    test('isAlive — true даже для мёртвого pid (проверить нечем, '
        'безопасная сторона), startTime — null', () async {
      final probe = LocalProcessProbe.withToolPaths(
        psPaths: const ['/nonexistent/ps'],
        killPaths: const ['/nonexistent/kill'],
      );
      final dead = await Process.start('sh', ['-c', 'exit 0']);
      await dead.exitCode;

      expect(await probe.isAlive(dead.pid), isTrue);
      expect(await probe.startTime(dead.pid), isNull);
    }, skip: skip);

    test('terminateTree завершается ошибкой и не шлёт сигналов: живой '
        'процесс остаётся жить', () async {
      final probe = LocalProcessProbe.withToolPaths(
        psPaths: const ['/nonexistent/ps'],
        killPaths: const ['/nonexistent/kill'],
      );
      final target = await sleeper();

      await expectLater(probe.terminateTree(target.pid), throwsA(anything));

      expect(
        Process.killPid(target.pid, ProcessSignal.sigcont),
        isTrue,
        reason:
            'процесс должен остаться жив (SIGCONT безвреден: проверка жизни)',
      );
    }, skip: skip);
  });

  group('Разбор lstart', () {
    // `ps -o lstart=` печатает местное время: ожидание строится тем же
    // способом, а не литералом UTC.
    final expected = DateTime(2026, 10, 7, 8, 2, 0).toUtc();

    test('день с ведущим пробелом', () {
      expect(parseLstart('Tue Oct  7 08:02:00 2026'), expected);
    });

    test('двузначный день', () {
      expect(
        parseLstart('Wed Oct 21 08:02:00 2026'),
        DateTime(2026, 10, 21, 8, 2, 0).toUtc(),
      );
    });

    test('лишние пробелы и перевод строки', () {
      expect(parseLstart('  Tue   Oct   7  08:02:00   2026  \n'), expected);
    });

    test('незнакомый месяц — null', () {
      expect(parseLstart('Tue Okt  7 08:02:00 2026'), isNull);
    });

    test('неполная строка — null', () {
      expect(parseLstart('Tue Oct  7'), isNull);
      expect(parseLstart(''), isNull);
    });
  });
}

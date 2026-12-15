import 'dart:async';
import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart'
    show TreeTermination;
import 'package:codelab_agent_io/src/env/process_probe.dart'
    show LocalProcessProbe, parseLstart;
import 'package:codelab_agent_io/src/env/process_tree.dart'
    show killSearchPaths, processParents, terminatePids;
import 'package:test/test.dart';

import '../support/tool_scripts.dart';

/// Внутренние швы `LocalProcessProbe` и дерева процессов (agent-execution-env
/// «Проба процессов ОС»; design.md change `add-background-jobs`, D13.9,
/// меры 2, 3, 7 и 9).
///
/// Почему отдельный файл: тесты нуждаются в API `src/`, которого нет в
/// публичном баррели, и подменяют внешние программы: `LocalProcessProbe
/// .withToolPaths` принимает списки путей `ps` и `kill`, а `processParents`,
/// и `terminatePids` — путь `ps`. Так «нет `ps`», «`ps` с
/// ненулевым кодом» и «зависший `ps`» воспроизводятся без `PATH` и без
/// глобального состояния; публичный `LocalProcessProbe()` остаётся без
/// аргументов.
///
/// Для чего: закрепляет fail-closed снимка таблицы процессов (пустой или
/// неполный снимок — ошибка без единого сигнала), срок 2 с на каждый запуск
/// `ps` и `kill` и разбор `lstart` (`parseLstart` — верхнеуровневая функция
/// `lib/src/env/process_probe.dart`, в барель не экспортируется).
///
/// Как использовать: целями сигналов бывают только процессы, порождённые
/// самим тестом; `addTearDown` добивает их `SIGKILL`. Проверки на Windows
/// пропускаются.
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

  group('Снимок таблицы неполон или не получен (D13.9, мера 7)', () {
    late Directory tmp;

    setUp(() => tmp = Directory.systemTemp.createTempSync('probe_snapshot_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    Future<Process> sleeper() async {
      final process = await Process.start('sleep', ['100']);
      addTearDown(() => process.kill(ProcessSignal.sigkill));
      return process;
    }

    /// Процесс не получил ни одного сигнала: не вышел и отзывается на
    /// `SIGCONT` (он безвреден: это проверка жизни).
    Future<void> expectUntouched(Process process, Future<void> Function() act) {
      var exited = false;
      unawaited(process.exitCode.then((_) => exited = true));
      return act().then((_) async {
        await pumpEventQueue();
        expect(exited, isFalse, reason: 'процесс получил сигнал и вышел');
        expect(Process.killPid(process.pid, ProcessSignal.sigcont), isTrue);
      });
    }

    // `ps`, который перечисляет цель (как будто снимок полон), но не
    // называет pid самого теста: цепочку предков по нему не построить.
    String table(int target, {required int exitCode}) =>
        'case "\$*" in *ppid*) echo "$target 1";; *) echo $target;; esac\n'
        'exit $exitCode';

    final cases = <String, String Function(int target)>{
      'пустой вывод с кодом 0': (target) => 'exit 0',
      'ненулевой код выхода ps': (target) => table(target, exitCode: 3),
      'в снимке нет pid самого агента': (target) => table(target, exitCode: 0),
    };
    for (final entry in cases.entries) {
      test('terminateTree живого процесса, ps дал «${entry.key}»: сигналов '
          'нет, процесс жив, вызов завершается ошибкой', () async {
        final target = await sleeper();
        final probe = LocalProcessProbe.withToolPaths(
          psPaths: [writeScript(tmp, 'ps', entry.value(target.pid))],
          killPaths: killSearchPaths,
        );

        await expectUntouched(target, () async {
          await expectLater(probe.terminateTree(target.pid), throwsA(anything));
        });
      }, skip: skip);
    }

    test('processParents с ps, выходящим с ненулевым кодом, бросает '
        'ProcessException, а не отдаёт частичную таблицу', () async {
      final ps = writeScript(tmp, 'ps', 'echo "1 0"\nexit 1');

      await expectLater(
        processParents(ps: ps),
        throwsA(isA<ProcessException>()),
      );
    }, skip: skip);

    test('проверка присутствия в terminatePids с таким ps — ошибка, а не '
        '«все мертвы»: сигналов нет', () async {
      final target = await sleeper();
      final ps = writeScript(tmp, 'ps', 'exit 1');

      await expectUntouched(target, () async {
        await expectLater(
          terminatePids(
            [target.pid],
            grace: const Duration(milliseconds: 300),
            ps: ps,
          ),
          throwsA(isA<ProcessException>()),
        );
      });
    }, skip: skip);
  });

  group('Зависший ps и kill: срок 2 с на запуск (D13.9, мера 9)', () {
    late Directory tmp;
    late File pidFile;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('probe_hang_');
      pidFile = File('${tmp.path}/pids');
    });
    tearDown(() {
      // Зависший процесс обязан быть завершён пробой; страховка на случай
      // сбоя теста, чтобы `sleep 30` не пережил прогон.
      if (pidFile.existsSync()) {
        for (final line in pidFile.readAsLinesSync()) {
          final hung = int.tryParse(line);
          if (hung != null) Process.killPid(hung, ProcessSignal.sigkill);
        }
      }
      tmp.deleteSync(recursive: true);
    });

    /// Инструмент, который записывает свой pid и не завершается.
    String hanging(String name) =>
        writeScript(tmp, name, 'echo \$\$ >> "${pidFile.path}"\nexec sleep 30');

    Future<void> expectHungToolStopped() async {
      final hung = pidFile.readAsLinesSync().map(int.parse).toList();
      expect(hung, isNotEmpty, reason: 'инструмент не запускался');
      for (final pid in hung) {
        expect(await waitUntilGone(pid), isTrue, reason: 'pid $pid жив');
      }
    }

    // Предел ожидания теста: настоящее время нужно только здесь (процесс ОС
    // не подчиняется часам теста); срок пробы — 2 с.
    const wait = Duration(seconds: 6);
    const bound = Duration(seconds: 4);

    test(
      'startTime с зависшим ps: null через ~2 с, процесс ps завершён',
      () async {
        final probe = LocalProcessProbe.withToolPaths(
          psPaths: [hanging('ps')],
          killPaths: killSearchPaths,
        );
        final watch = Stopwatch()..start();

        final start = await probe.startTime(pid).timeout(wait);

        expect(start, isNull);
        expect(watch.elapsed, lessThan(bound));
        await expectHungToolStopped();
      },
      skip: skip,
    );

    test('isAlive с зависшим kill: true (безопасная сторона) даже для '
        'мёртвого pid, процесс kill завершён', () async {
      final dead = await Process.start('sh', ['-c', 'exit 0']);
      await dead.exitCode;
      expect(await waitUntilGone(dead.pid), isTrue);
      final probe = LocalProcessProbe.withToolPaths(
        psPaths: const ['/nonexistent/ps'],
        killPaths: [hanging('kill')],
      );
      final watch = Stopwatch()..start();

      final alive = await probe.isAlive(dead.pid).timeout(wait);

      expect(alive, isTrue);
      expect(watch.elapsed, lessThan(bound));
      await expectHungToolStopped();
    }, skip: skip);

    test('снимок таблицы с зависшим ps: ProcessException через ~2 с, '
        'процесс ps завершён', () async {
      final ps = hanging('ps');
      final watch = Stopwatch()..start();

      await expectLater(
        processParents(ps: ps).timeout(wait),
        throwsA(isA<ProcessException>()),
      );

      expect(watch.elapsed, lessThan(bound));
      await expectHungToolStopped();
    }, skip: skip);

    test('terminateTree по pid из журнала с зависшим ps: ошибка через ~2 с '
        'без сигналов', () async {
      final target = await Process.start('sleep', ['100']);
      addTearDown(() => target.kill(ProcessSignal.sigkill));
      var exited = false;
      unawaited(target.exitCode.then((_) => exited = true));
      final probe = LocalProcessProbe.withToolPaths(
        psPaths: [hanging('ps')],
        killPaths: killSearchPaths,
      );
      final watch = Stopwatch()..start();

      await expectLater(
        probe.terminateTree(target.pid).timeout(wait),
        throwsA(isA<ProcessException>()),
      );

      expect(watch.elapsed, lessThan(bound));
      await pumpEventQueue();
      expect(exited, isFalse);
      await expectHungToolStopped();
    }, skip: skip);
  });

  // agent-execution-env «Проба процессов ОС», сценарий «taskkill пробы по
  // абсолютному пути» (design.md change `add-client-process-tree-termination`,
  // D6, задача 5.4). Шов платформы и окружения — внутренний API `src/`;
  // публичный `LocalProcessProbe()` остаётся без аргументов. Идёт и на
  // Windows-хосте, и на POSIX: платформа задаётся швом.
  group('taskkill пробы на Windows (шов платформы)', () {
    LocalProcessProbe probe(
      Map<String, String> environment,
      List<(String, List<String>)> launched, {
      bool exists = true,
    }) => LocalProcessProbe.withPlatform(
      isWindows: true,
      environment: environment,
      fileExists: (_) => exists,
      runTaskkill: (executable, arguments) async {
        launched.add((executable, arguments));
        return ProcessResult(0, 0, '', '');
      },
    );

    test('SystemRoot = C:\\Windows: запускается '
        'C:\\Windows\\System32\\taskkill.exe', () async {
      final launched = <(String, List<String>)>[];

      final result = await probe({
        'SystemRoot': r'C:\Windows',
      }, launched).terminateTree(4242);

      expect(result, TreeTermination.attempted);
      expect(launched, hasLength(1));
      expect(launched.single.$1, r'C:\Windows\System32\taskkill.exe');
      expect(launched.single.$2, ['/T', '/F', '/PID', '4242']);
    });

    for (final entry in <String, Map<String, String>>{
      'пустой SystemRoot': {'SystemRoot': ''},
      'SystemRoot не задан': {},
      'относительный SystemRoot': {'SystemRoot': r'Windows'},
      'SystemRoot с ..': {'SystemRoot': r'C:\Windows\..\evil'},
    }.entries) {
      test('${entry.key}: ничего не запускается, вызов завершается '
          'ошибкой', () async {
        final launched = <(String, List<String>)>[];

        await expectLater(
          probe(entry.value, launched).terminateTree(4242),
          throwsA(anything),
        );

        expect(launched, isEmpty);
      });
    }

    test('файла taskkill.exe нет: ничего не запускается, ошибка', () async {
      final launched = <(String, List<String>)>[];

      await expectLater(
        probe(
          {'SystemRoot': r'C:\Windows'},
          launched,
          exists: false,
        ).terminateTree(4242),
        throwsA(anything),
      );

      expect(launched, isEmpty);
    });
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

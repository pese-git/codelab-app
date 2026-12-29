import 'dart:async';
import 'dart:io';

import 'package:codelab_process/codelab_process.dart';
import 'package:test/test.dart';

import 'support/fake_process.dart';

/// Модульные тесты `ProcessTree` через шов конструктора (design.md change
/// `add-client-process-tree-termination`, D11): отказ `ps`, чужой pid, цикл,
/// защищённые pid, бюджет и Windows на настоящей таблице не воспроизвести.

/// Нормализованное время старта (пять полей через один пробел).
const t1 = 'Mon Jan 2 15:04:05 2026';
const t2 = 'Tue Jan  3 10:00:00 2026';

/// Свой pid процесса в таблицах тестов; его родитель — [parentPid].
const ownPid = 500;
const parentPid = 400;
const rootPid = 100;

/// Строка таблицы `ps -A -o pid=,ppid=,lstart=`.
String row(int pid, int ppid, [String start = t1]) =>
    '${'$pid'.padLeft(6)} ${'$ppid'.padLeft(6)} $start';

/// Таблица с рядами процесса тестов и его предка; [rows] — остальное.
String table(List<String> rows) =>
    [row(1, 0), row(parentPid, 1), row(ownPid, parentPid), ...rows].join('\n');

typedef Responder = FutureOr<String> Function(Duration limit);

/// Чтение таблицы по очереди ответов: последний повторяется.
final class FakeTable {
  FakeTable(this.responders);

  final List<Responder> responders;
  final List<Duration> limits = [];

  int get calls => limits.length;

  Future<String> read(Duration limit) async {
    final index = limits.length < responders.length
        ? limits.length
        : responders.length - 1;
    limits.add(limit);
    return responders[index](limit);
  }
}

Responder fixed(String text) =>
    (_) => text;

/// Чтение, которое «зависает» до своего срока и падает по нему (контракт шва:
/// вызов укладывается в `limit` или бросает `TimeoutException`).
Future<String> hang(Duration limit) async {
  await Future<void>.delayed(limit);
  throw TimeoutException('ps did not finish', limit);
}

/// Записанные сигналы потомкам.
final class Sent {
  final List<(int, ProcessSignal)> all = [];

  bool signal(int pid, ProcessSignal signal) {
    all.add((pid, signal));
    return true;
  }

  Set<int> to(ProcessSignal signal) => {
    for (final (pid, s) in all)
      if (s == signal) pid,
  };
}

ProcessTree treeOf(FakeTable fake, Sent sent) => ProcessTree.withSeams(
  readTable: fake.read,
  killPid: sent.signal,
  ownPid: ownPid,
  isWindows: false,
);

void main() {
  group('snapshot: разбор и обход', () {
    test(
      'строки разбираются, мусорные отбрасываются, обход в ширину',
      () async {
        final fake = FakeTable([
          fixed(
            [
              row(1, 0),
              row(parentPid, 1),
              row(ownPid, parentPid),
              row(rootPid, ownPid),
              // `ps` дополняет день месяца пробелом: разбор нормализует.
              '   101    $rootPid Mon Jan  2 15:04:05 2026',
              row(110, 101),
              '    102    $rootPid Mon Foo  2 15:04:05 2026',
              '    -5    $rootPid $t1',
              '    103    -1 $t1',
              '    abc    def $t1',
              '    104    $rootPid',
              '    105    $rootPid $t1 extra',
              '',
              '   garbage',
            ].join('\n'),
          ),
        ]);
        final tree = treeOf(fake, Sent());

        final snapshot = await tree.snapshot(FakeProcess(rootPid));

        expect(snapshot.status, ProcessTreeStatus.ok);
        expect(snapshot.rootPid, rootPid);
        expect(snapshot.descendants, [
          const ProcessIdentity(101, t1),
          const ProcessIdentity(110, t1),
        ]);
      },
    );

    test(
      'цикл в таблице: обход конечен, без повторов, корень не потомок',
      () async {
        final fake = FakeTable([
          fixed(table([row(rootPid, 102), row(101, rootPid), row(102, 101)])),
        ]);

        final snapshot = await treeOf(
          fake,
          Sent(),
        ).snapshot(FakeProcess(rootPid));

        expect(snapshot.status, ProcessTreeStatus.ok);
        expect(snapshot.descendants.map((m) => m.pid), [101, 102]);
      },
    );

    test('чтение без pid корня или без своего pid — failed', () async {
      final noRoot = FakeTable([
        fixed(table([row(101, 1)])),
      ]);
      final noOwn = FakeTable([
        fixed([row(1, 0), row(rootPid, 1), row(101, rootPid)].join('\n')),
      ]);

      final a = await treeOf(noRoot, Sent()).snapshot(FakeProcess(rootPid));
      final b = await treeOf(noOwn, Sent()).snapshot(FakeProcess(rootPid));

      expect(a.status, ProcessTreeStatus.failed);
      expect(a.descendants, isEmpty);
      expect(b.status, ProcessTreeStatus.failed);
      expect(b.descendants, isEmpty);
    });

    test('пустой и мусорный вывод — failed', () async {
      for (final text in ['', 'no table here\n']) {
        final snapshot = await treeOf(
          FakeTable([fixed(text)]),
          Sent(),
        ).snapshot(FakeProcess(rootPid));
        expect(snapshot.status, ProcessTreeStatus.failed);
      }
    });

    test('отказ чтения (исключение, срок) — failed, без исключения', () async {
      for (final error in <Object>[
        const ProcessException('ps', [], 'boom'),
        TimeoutException('slow'),
      ]) {
        final fake = FakeTable([(_) => throw error]);
        final snapshot = await treeOf(
          fake,
          Sent(),
        ).snapshot(FakeProcess(rootPid));
        expect(snapshot.status, ProcessTreeStatus.failed);
      }
    });

    test('limit больше 500 мс усекается до 500 мс (D4)', () async {
      final fake = FakeTable([
        fixed(table([row(rootPid, ownPid)])),
      ]);

      await treeOf(
        fake,
        Sent(),
      ).snapshot(FakeProcess(rootPid), limit: const Duration(seconds: 30));

      expect(fake.limits.single, const Duration(milliseconds: 500));
    });

    test('корень уже вышел: ps не вызван, ok без потомков', () async {
      // pid вышедшего корня в таблице мог достаться чужому процессу с детьми.
      final fake = FakeTable([
        fixed(table([row(rootPid, 1, t2), row(101, rootPid, t2)])),
      ]);
      final root = FakeProcess(rootPid)..exit();

      final snapshot = await treeOf(fake, Sent()).snapshot(root);

      expect(fake.calls, 0);
      expect(snapshot.status, ProcessTreeStatus.ok);
      expect(snapshot.rootPid, rootPid);
      expect(snapshot.descendants, isEmpty);
    });

    test('корень вышел за время чтения: чужой процесс под его pid не даёт '
        'потомков, сигналов нет', () async {
      final root = FakeProcess(rootPid);
      final fake = FakeTable([
        (_) {
          root.exit();
          return table([row(rootPid, 1, t2), row(101, rootPid, t2)]);
        },
        fixed(table([row(rootPid, 1, t2), row(101, rootPid, t2)])),
      ]);
      final sent = Sent();
      final tree = treeOf(fake, sent);

      final snapshot = await tree.snapshot(root);
      await tree.terminate(root, snapshot: snapshot);

      expect(snapshot.status, ProcessTreeStatus.ok);
      expect(snapshot.descendants, isEmpty);
      expect(sent.all, isEmpty);
      expect(root.signals, isEmpty);
    });

    test('срок чтения limit передаётся шву', () async {
      final fake = FakeTable([
        fixed(table([row(rootPid, ownPid)])),
      ]);

      await treeOf(fake, Sent()).snapshot(
        FakeProcess(rootPid),
        limit: const Duration(milliseconds: 120),
      );

      expect(fake.limits.single, const Duration(milliseconds: 120));
    });

    test('Windows: unsupported без потомков и без чтения таблицы', () async {
      final fake = FakeTable([fixed('')]);
      final tree = ProcessTree.withSeams(readTable: fake.read, isWindows: true);

      final snapshot = await tree.snapshot(FakeProcess(rootPid));

      expect(snapshot.status, ProcessTreeStatus.unsupported);
      expect(snapshot.descendants, isEmpty);
      expect(fake.calls, 0);
    });
  });

  group('terminate: состав и защита', () {
    test(
      'потомки получают SIGTERM одним проходом, дерево вышло — без SIGKILL',
      () async {
        final fake = FakeTable([
          fixed(
            table([row(rootPid, ownPid), row(101, rootPid), row(110, 101)]),
          ),
          // Корень и потомки вышли: следующее чтение без них.
          fixed(table([])),
        ]);
        final sent = Sent();
        final root = FakeProcess(rootPid, exitOn: {ProcessSignal.sigterm});

        final result = await treeOf(
          fake,
          sent,
        ).terminate(root, grace: const Duration(seconds: 1));

        expect(sent.to(ProcessSignal.sigterm), {101, 110});
        expect(sent.to(ProcessSignal.sigkill), isEmpty);
        expect(root.signals, [ProcessSignal.sigterm]);
        expect(result.descendants, 2);
        expect(result.killed, 0);
        expect(result.snapshot, ProcessTreeStatus.ok);
      },
    );

    test('защищённые pid (1, свой, предок) сигналов не получают', () async {
      // Корень — предок процесса тестов: свой pid и его родитель оказались
      // потомками корня.
      final fake = FakeTable([
        fixed(
          [
            row(1, rootPid),
            row(rootPid, 700),
            row(700, 1),
            row(parentPid, rootPid),
            row(ownPid, parentPid),
            row(200, rootPid),
          ].join('\n'),
        ),
        fixed([row(parentPid, 1), row(ownPid, parentPid)].join('\n')),
      ]);
      final sent = Sent();
      final root = FakeProcess(rootPid, exitOn: {ProcessSignal.sigterm});

      await treeOf(
        fake,
        sent,
      ).terminate(root, grace: const Duration(seconds: 1));

      expect(sent.to(ProcessSignal.sigterm), {200});
    });

    test('вышедший корень без снимка: ни сигналов, ни вызовов ps', () async {
      final fake = FakeTable([fixed(table([]))]);
      final sent = Sent();
      final root = FakeProcess(rootPid)..exit();

      final result = await treeOf(fake, sent).terminate(root);

      expect(fake.calls, 0);
      expect(sent.all, isEmpty);
      expect(root.signals, isEmpty);
      expect(result.descendants, 0);
    });

    test('снимок другого корня — ArgumentError', () async {
      final fake = FakeTable([fixed(table([]))]);
      final root = FakeProcess(rootPid);
      const other = ProcessTreeSnapshot(
        rootPid: 999,
        status: ProcessTreeStatus.ok,
      );

      await expectLater(
        treeOf(fake, Sent()).terminate(root, snapshot: other),
        throwsArgumentError,
      );
      expect(fake.calls, 0);
    });
  });

  group('terminate: переданный снимок', () {
    test(
      'failed: ps не вызывается, корень получает SIGTERM и SIGKILL',
      () async {
        final fake = FakeTable([fixed(table([]))]);
        final sent = Sent();
        final root = FakeProcess(rootPid);
        const failed = ProcessTreeSnapshot(
          rootPid: rootPid,
          status: ProcessTreeStatus.failed,
        );

        final result = await treeOf(fake, sent).terminate(
          root,
          snapshot: failed,
          grace: const Duration(milliseconds: 200),
        );

        expect(fake.calls, 0);
        expect(sent.all, isEmpty);
        expect(root.signals, [ProcessSignal.sigterm, ProcessSignal.sigkill]);
        expect(result.snapshot, ProcessTreeStatus.failed);
        expect(result.descendants, 0);
        expect(result.killed, 1);
      },
    );

    test(
      'ok при живом корне: перечитывает таблицу, берёт новых детей',
      () async {
        final fake = FakeTable([
          fixed(
            table([row(rootPid, ownPid), row(101, rootPid), row(102, rootPid)]),
          ),
          fixed(table([])),
        ]);
        final sent = Sent();
        final root = FakeProcess(rootPid, exitOn: {ProcessSignal.sigterm});
        const taken = ProcessTreeSnapshot(
          rootPid: rootPid,
          status: ProcessTreeStatus.ok,
          descendants: [ProcessIdentity(101, t1)],
        );

        await treeOf(
          fake,
          sent,
        ).terminate(root, snapshot: taken, grace: const Duration(seconds: 1));

        expect(sent.to(ProcessSignal.sigterm), {101, 102});
        expect(root.signals, [ProcessSignal.sigterm]);
      },
    );

    test('ok при вышедшем корне: корню сигналов нет, потомки — есть', () async {
      final fake = FakeTable([
        // Потомок отдан init, у него есть свой ребёнок; корня в таблице нет.
        fixed(table([row(101, 1), row(102, 101), row(103, 1)])),
        fixed(table([])),
      ]);
      final sent = Sent();
      final root = FakeProcess(rootPid)..exit();
      const taken = ProcessTreeSnapshot(
        rootPid: rootPid,
        status: ProcessTreeStatus.ok,
        // 104 уже вышел: его в таблице нет.
        descendants: [ProcessIdentity(101, t1), ProcessIdentity(104, t1)],
      );

      final result = await treeOf(
        fake,
        sent,
      ).terminate(root, snapshot: taken, grace: const Duration(seconds: 1));

      expect(sent.to(ProcessSignal.sigterm), {101, 102});
      expect(root.signals, isEmpty);
      expect(result.descendants, 2);
    });

    test(
      'ok при вышедшем корне, членов нет в таблице: одно чтение, без сигналов',
      () async {
        final fake = FakeTable([fixed(table([]))]);
        final sent = Sent();
        final root = FakeProcess(rootPid)..exit();
        const taken = ProcessTreeSnapshot(
          rootPid: rootPid,
          status: ProcessTreeStatus.ok,
          descendants: [ProcessIdentity(101, t1)],
        );

        final result = await treeOf(
          fake,
          sent,
        ).terminate(root, snapshot: taken);

        expect(fake.calls, 1);
        expect(sent.all, isEmpty);
        expect(result.snapshot, ProcessTreeStatus.ok);
        expect(result.killed, 0);
      },
    );
  });

  group('terminate: чужой pid (D7)', () {
    test(
      'пара изменилась перед SIGTERM: ни сигнала, ни детей чужого pid',
      () async {
        final fake = FakeTable([
          // 101 теперь чужой процесс (T2, родитель 999), у него есть ребёнок 110.
          fixed(
            table([
              row(rootPid, ownPid),
              row(999, 1),
              row(101, 999, t2),
              row(110, 101),
            ]),
          ),
          fixed(table([])),
        ]);
        final sent = Sent();
        final root = FakeProcess(rootPid, exitOn: {ProcessSignal.sigterm});
        const taken = ProcessTreeSnapshot(
          rootPid: rootPid,
          status: ProcessTreeStatus.ok,
          descendants: [ProcessIdentity(101, t1)],
        );

        await treeOf(
          fake,
          sent,
        ).terminate(root, snapshot: taken, grace: const Duration(seconds: 1));

        expect(sent.all, isEmpty);
        expect(root.signals, [ProcessSignal.sigterm]);
      },
    );

    test('пара изменилась только перед SIGKILL: SIGKILL потомку нет', () async {
      final fake = FakeTable([
        fixed(table([row(rootPid, ownPid), row(101, rootPid)])),
        // По сроку: pid 101 уже чужой, у него ребёнок 110.
        fixed(
          table([
            row(rootPid, ownPid),
            row(999, 1),
            row(101, 999, t2),
            row(110, 101),
          ]),
        ),
      ]);
      final sent = Sent();
      final root = FakeProcess(rootPid); // игнорирует SIGTERM
      final result = await treeOf(
        fake,
        sent,
      ).terminate(root, grace: const Duration(milliseconds: 200));

      expect(sent.to(ProcessSignal.sigterm), {101});
      expect(sent.to(ProcessSignal.sigkill), isEmpty);
      expect(root.signals, [ProcessSignal.sigterm, ProcessSignal.sigkill]);
      expect(result.snapshot, ProcessTreeStatus.ok);
      expect(result.killed, 1);
    });
  });

  group('terminate: неполная таблица', () {
    test('нет своего pid в таблице: failed, потомки без сигналов', () async {
      final fake = FakeTable([
        fixed([row(1, 0), row(rootPid, 1), row(101, rootPid)].join('\n')),
      ]);
      final sent = Sent();
      final root = FakeProcess(rootPid, exitOn: {ProcessSignal.sigterm});

      final result = await treeOf(fake, sent).terminate(root);

      expect(result.snapshot, ProcessTreeStatus.failed);
      expect(sent.all, isEmpty);
      expect(root.signals, [ProcessSignal.sigterm]);
    });
  });

  group('terminate: срок и опрос', () {
    test(
      'потомок, переживший срок, получает SIGKILL вместе с новым ребёнком',
      () async {
        final fake = FakeTable([
          fixed(table([row(rootPid, ownPid)])),
          // Обработчик SIGTERM корня породил ребёнка 150.
          fixed(table([row(rootPid, ownPid), row(150, rootPid, t2)])),
        ]);
        final sent = Sent();
        final root = FakeProcess(rootPid);

        final result = await treeOf(
          fake,
          sent,
        ).terminate(root, grace: const Duration(milliseconds: 200));

        expect(sent.to(ProcessSignal.sigterm), isEmpty);
        expect(sent.to(ProcessSignal.sigkill), {150});
        expect(root.signals, [ProcessSignal.sigterm, ProcessSignal.sigkill]);
        expect(result.killed, 2);
      },
    );

    test(
      'опрос ждёт потомка до срока, затем SIGKILL; вызовы не выходят за срок',
      () async {
        final fake = FakeTable([
          fixed(table([row(rootPid, ownPid), row(101, rootPid)])),
          // Корень вышел, потомок держится (зомби или игнорирует SIGTERM).
          fixed(table([row(101, 1)])),
        ]);
        final sent = Sent();
        final root = FakeProcess(rootPid, exitOn: {ProcessSignal.sigterm});
        final watch = Stopwatch()..start();

        final result = await treeOf(
          fake,
          sent,
        ).terminate(root, grace: const Duration(milliseconds: 350));

        // Только верхняя граница от бюджета (grace + 500 мс чтений + запас на
        // планировщик): нижние границы по реальному времени нестабильны.
        expect(watch.elapsed, lessThan(const Duration(milliseconds: 1500)));
        expect(sent.to(ProcessSignal.sigkill), {101});
        expect(root.signals, [ProcessSignal.sigterm]);
        expect(result.killed, 1);
        // Опрос не выходит за срок: срок вызова не больше остатка grace.
        for (final limit in fake.limits.skip(1).take(fake.calls - 2)) {
          expect(limit, lessThanOrEqualTo(const Duration(milliseconds: 350)));
        }
      },
    );

    test(
      'вызов опроса, прерванный по остатку срока, отказом не считается',
      () async {
        final fake = FakeTable([
          fixed(table([row(rootPid, ownPid), row(101, rootPid)])),
          hang, // опрос упёрся в остаток срока
          fixed(table([row(101, 1)])), // повторный снимок
        ]);
        final sent = Sent();
        final root = FakeProcess(rootPid, exitOn: {ProcessSignal.sigterm});

        final result = await treeOf(
          fake,
          sent,
        ).terminate(root, grace: const Duration(milliseconds: 250));

        expect(result.snapshot, ProcessTreeStatus.ok);
        expect(sent.to(ProcessSignal.sigkill), {101});
      },
    );

    test(
      'отказ опроса: ps больше не вызывается, потомок SIGKILL не получает',
      () async {
        final fake = FakeTable([
          fixed(table([row(rootPid, ownPid), row(101, rootPid)])),
          (_) => throw const ProcessException('ps', [], 'boom'),
        ]);
        final sent = Sent();
        final root = FakeProcess(rootPid, exitOn: {ProcessSignal.sigterm});

        final result = await treeOf(
          fake,
          sent,
        ).terminate(root, grace: const Duration(milliseconds: 300));

        expect(fake.calls, 2);
        expect(result.snapshot, ProcessTreeStatus.failed);
        expect(sent.to(ProcessSignal.sigkill), isEmpty);
      },
    );
  });

  group('terminate: отказ ps (D5)', () {
    final failures = <String, Responder>{
      'исключение запуска': (_) => throw const ProcessException('ps', [], 'x'),
      'превышение срока': (_) => throw TimeoutException('slow'),
      'пустой вывод': fixed(''),
      'мусор': fixed('not a table'),
      'нет pid корня': fixed(table([row(101, 1)])),
    };
    for (final entry in failures.entries) {
      test(
        '${entry.key}: корень SIGTERM и SIGKILL, ps один раз, без исключения',
        () async {
          final fake = FakeTable([entry.value]);
          final sent = Sent();
          final root = FakeProcess(rootPid);

          final result = await treeOf(
            fake,
            sent,
          ).terminate(root, grace: const Duration(milliseconds: 200));

          expect(result.snapshot, ProcessTreeStatus.failed);
          expect(result.descendants, 0);
          expect(sent.all, isEmpty);
          expect(root.signals, [ProcessSignal.sigterm, ProcessSignal.sigkill]);
          expect(fake.calls, 1);
        },
      );
    }

    test('отказ при вышедшем корне со снимком: сигналов нет вовсе', () async {
      final fake = FakeTable([fixed('')]);
      final sent = Sent();
      final root = FakeProcess(rootPid)..exit();
      const taken = ProcessTreeSnapshot(
        rootPid: rootPid,
        status: ProcessTreeStatus.ok,
        descendants: [ProcessIdentity(101, t1)],
      );

      final result = await treeOf(fake, sent).terminate(root, snapshot: taken);

      expect(result.snapshot, ProcessTreeStatus.failed);
      expect(sent.all, isEmpty);
      expect(root.signals, isEmpty);
    });
  });

  group('terminate: бюджет чтений (D4)', () {
    test(
      'чтение до SIGTERM зависло: срок 500 мс, повторного снимка нет',
      () async {
        final fake = FakeTable([hang]);
        final root = FakeProcess(rootPid);
        final watch = Stopwatch()..start();

        final result = await treeOf(
          fake,
          Sent(),
        ).terminate(root, grace: const Duration(milliseconds: 300));

        expect(fake.limits.single, const Duration(milliseconds: 500));
        expect(fake.calls, 1);
        expect(result.snapshot, ProcessTreeStatus.failed);
        // grace + 500 мс (чтение) плюс запас на планировщик.
        expect(watch.elapsed, lessThan(const Duration(milliseconds: 1300)));
      },
    );

    test(
      'чтение 300 мс и зависший повторный снимок: его срок — остаток 200 мс',
      () async {
        final fake = FakeTable([
          (_) async {
            await Future<void>.delayed(const Duration(milliseconds: 300));
            return table([row(rootPid, ownPid), row(101, rootPid)]);
          },
          hang,
        ]);
        final sent = Sent();
        final root = FakeProcess(rootPid); // игнорирует SIGTERM

        final result = await treeOf(
          fake,
          sent,
        ).terminate(root, grace: const Duration(milliseconds: 300));

        expect(fake.calls, 2);
        // Чтение заняло не меньше 300 мс из 500, значит остаток не больше
        // 200 мс; нижней границы нет: она зависела бы от планировщика.
        expect(
          fake.limits[1],
          lessThanOrEqualTo(const Duration(milliseconds: 200)),
        );
        expect(result.snapshot, ProcessTreeStatus.failed);
        // SIGKILL получает только корень.
        expect(sent.to(ProcessSignal.sigkill), isEmpty);
        expect(root.signals, [ProcessSignal.sigterm, ProcessSignal.sigkill]);
      },
    );

    test('бюджет исчерпан чтением до SIGTERM: повторного снимка нет', () async {
      final fake = FakeTable([
        (_) async {
          await Future<void>.delayed(const Duration(milliseconds: 520));
          return table([row(rootPid, ownPid), row(101, rootPid)]);
        },
        fixed(table([row(rootPid, ownPid), row(101, rootPid)])),
      ]);
      final sent = Sent();
      final root = FakeProcess(rootPid);

      final result = await treeOf(
        fake,
        sent,
      ).terminate(root, grace: const Duration(milliseconds: 200));

      expect(fake.calls, 1);
      expect(result.snapshot, ProcessTreeStatus.failed);
      expect(sent.to(ProcessSignal.sigkill), isEmpty);
    });
  });

  group('terminate: Windows (D6)', () {
    const taskkill = r'C:\Windows\System32\taskkill.exe';

    ProcessTree windows({
      required List<(String, List<String>, Duration)> calls,
      Map<String, String>? env,
      bool exists = true,
      FutureOr<int> Function()? run,
      FakeTable? fake,
    }) => ProcessTree.withSeams(
      isWindows: true,
      environment: env ?? {'SystemRoot': r'C:\Windows'},
      fileExists: (path) => exists && path == taskkill,
      readTable: fake?.read,
      runTaskkill: (exe, args, limit) async {
        calls.add((exe, args, limit));
        return run == null ? 0 : await run();
      },
    );

    test(
      'живой корень: taskkill /T /F /PID по абсолютному пути, срок 2 с',
      () async {
        final calls = <(String, List<String>, Duration)>[];
        final fake = FakeTable([fixed('')]);
        final root = FakeProcess(rootPid);

        final result = await windows(calls: calls, fake: fake).terminate(root);

        expect(calls.single.$1, taskkill);
        expect(calls.single.$2, ['/T', '/F', '/PID', '$rootPid']);
        expect(calls.single.$3, const Duration(seconds: 2));
        expect(result.snapshot, ProcessTreeStatus.unsupported);
        expect(result.descendants, 0);
        expect(result.killed, 0);
        expect(root.signals, isEmpty);
        expect(fake.calls, 0);
      },
    );

    for (final env in <Map<String, String>>[
      {},
      {'SystemRoot': ''},
      {'SystemRoot': 'Windows'},
      {'SystemRoot': r'\Windows'},
      {'SystemRoot': r'C:\Windows\..\Other'},
    ]) {
      test(
        'недопустимый SystemRoot $env: без запуска, root.kill, failed',
        () async {
          final calls = <(String, List<String>, Duration)>[];
          final root = FakeProcess(rootPid);

          final result = await windows(calls: calls, env: env).terminate(root);

          expect(calls, isEmpty);
          expect(root.signals, isNotEmpty);
          expect(result.snapshot, ProcessTreeStatus.failed);
        },
      );
    }

    test('файла taskkill нет: без запуска, root.kill, failed', () async {
      final calls = <(String, List<String>, Duration)>[];
      final root = FakeProcess(rootPid);

      final result = await windows(calls: calls, exists: false).terminate(root);

      expect(calls, isEmpty);
      expect(root.signals, isNotEmpty);
      expect(result.snapshot, ProcessTreeStatus.failed);
    });

    test('ненулевой код при живом корне: root.kill, failed', () async {
      final calls = <(String, List<String>, Duration)>[];
      final root = FakeProcess(rootPid);

      final result = await windows(calls: calls, run: () => 1).terminate(root);

      expect(root.signals, isNotEmpty);
      expect(result.snapshot, ProcessTreeStatus.failed);
    });

    test('отказ запуска и срок taskkill: root.kill, failed', () async {
      for (final error in <Object>[
        const ProcessException('taskkill', [], 'x'),
        TimeoutException('slow'),
      ]) {
        final calls = <(String, List<String>, Duration)>[];
        final root = FakeProcess(rootPid);

        final result = await windows(
          calls: calls,
          run: () => throw error,
        ).terminate(root);

        expect(root.signals, isNotEmpty);
        expect(result.snapshot, ProcessTreeStatus.failed);
      }
    });

    test('ненулевой код при вышедшем корне — не отказ', () async {
      final calls = <(String, List<String>, Duration)>[];
      final root = FakeProcess(rootPid);

      final result = await windows(
        calls: calls,
        run: () {
          root.exit(1);
          return 128;
        },
      ).terminate(root);

      expect(root.signals, isEmpty);
      expect(result.snapshot, ProcessTreeStatus.unsupported);
    });

    test('вышедший корень: taskkill не запускается', () async {
      final calls = <(String, List<String>, Duration)>[];
      final root = FakeProcess(rootPid)..exit();

      final result = await windows(calls: calls).terminate(root);

      expect(calls, isEmpty);
      expect(result.snapshot, ProcessTreeStatus.unsupported);
    });
  });
}

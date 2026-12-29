@TestOn('!windows')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:codelab_process/codelab_process.dart';
import 'package:test/test.dart';

/// Тесты `ProcessTree` на реальных процессах `/bin/sh` (design.md change
/// `add-client-process-tree-termination`, D11): настоящая таблица `ps`,
/// настоящие сигналы. Pid внука пишется в файл во временной папке; «процесс
/// мёртв» — отсутствие pid в `ps -A -o pid=`: внук не ребёнок теста, его
/// `exitCode` не дождаться.

late Directory dir;
final started = <Process>[];

/// Скрипты лежат файлами: вложенные кавычки `sh -c` нечитаемы.
const _ignoringChild = '''
trap '' TERM
echo ready > "\$1/ready"
while :; do sleep 1; done
''';

const _rootWithChild = '''
sh "\$1/\$2" "\$1" &
echo \$! > "\$1/pid"
wait
''';

const _handlingChild = '''
trap 'sleep 1; echo done > "\$1/done"; exit 0' TERM
echo ready > "\$1/ready"
while :; do sleep 0.1; done
''';

const _spawnOnTermRoot = '''
trap 'sh "\$1/child.sh" "\$1" & echo \$! > "\$1/newpid"' TERM
echo ready > "\$1/rootready"
while :; do sleep 0.2; done
''';

const _ignoringRoot = '''
trap '' TERM
echo ready > "\$1/ready"
while :; do sleep 1; done
''';

const _plainRoot = '''
sleep 30 &
echo \$! > "\$1/pid"
echo ready > "\$1/ready"
wait
''';

void writeScript(String name, String body) =>
    File('${dir.path}/$name').writeAsStringSync(body);

Future<Process> start(String script) async {
  final process = await Process.start('/bin/sh', [
    '${dir.path}/$script',
    dir.path,
  ]);
  started.add(process);
  unawaited(process.stdout.drain<void>());
  unawaited(process.stderr.drain<void>());
  return process;
}

Future<void> waitFor(String file) async {
  final path = File('${dir.path}/$file');
  final watch = Stopwatch()..start();
  while (!(path.existsSync() && path.readAsStringSync().trim().isNotEmpty)) {
    if (watch.elapsed > const Duration(seconds: 10)) {
      fail('файл $file не появился');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

Future<int> readPid(String file) async {
  await waitFor(file);
  return int.parse(File('${dir.path}/$file').readAsStringSync().trim());
}

Future<Set<int>> table() async {
  final result = await Process.run('/bin/ps', ['-A', '-o', 'pid=']);
  return {
    for (final line in '${result.stdout}'.split('\n'))
      ?int.tryParse(line.trim()),
  };
}

Future<bool> alive(int pid) async => (await table()).contains(pid);

/// Путь к настоящему `dart` для запуска зонда.
///
/// Почему не `Platform.resolvedExecutable`: под `flutter test` (так тесты идут
/// на CI) он указывает на `flutter_tester`, который не запускает скрипт и
/// зависает с «Could not prepare isolate» — это и был таймаут в CI на Linux.
/// Как работает: в `dart test` берём сам исполняемый файл, иначе ищем `dart` в
/// `PATH` родителя (до подмены `PATH` для зонда).
String _dartExecutable() {
  final self = Platform.resolvedExecutable;
  if (self.split(Platform.pathSeparator).last == 'dart') {
    return self;
  }
  for (final dir in (Platform.environment['PATH'] ?? '').split(':')) {
    final candidate = '$dir/dart';
    if (dir.isNotEmpty && File(candidate).existsSync()) {
      return candidate;
    }
  }
  return 'dart';
}

void main() {
  setUp(() {
    dir = Directory.systemTemp.createTempSync('process_tree_real_');
    writeScript('child.sh', _ignoringChild);
    writeScript('rootA.sh', _rootWithChild.replaceAll(r'$2', 'child.sh'));
    writeScript('handler.sh', _handlingChild);
    writeScript('rootH.sh', _rootWithChild.replaceAll(r'$2', 'handler.sh'));
  });

  tearDown(() async {
    // Страховка: ни один процесс теста не должен пережить его.
    for (final p in started) {
      p.kill(ProcessSignal.sigkill);
    }
    started.clear();
    for (final name in ['pid', 'newpid']) {
      final file = File('${dir.path}/$name');
      final pid = file.existsSync()
          ? int.tryParse(file.readAsStringSync().trim())
          : null;
      if (pid != null) Process.killPid(pid, ProcessSignal.sigkill);
    }
    dir.deleteSync(recursive: true);
  });

  test('внук с trap "" TERM получает SIGKILL через ~2 с', () async {
    writeScript('root.sh', _rootWithChild.replaceAll(r'$2', 'child.sh'));
    final root = await start('root.sh');
    await waitFor('ready');
    final grandchild = await readPid('pid');
    final watch = Stopwatch()..start();

    final result = await const ProcessTree().terminate(root);

    expect(watch.elapsed, greaterThan(const Duration(milliseconds: 1800)));
    expect(watch.elapsed, lessThan(const Duration(milliseconds: 3500)));
    expect(result.descendants, greaterThanOrEqualTo(1));
    expect(result.killed, greaterThanOrEqualTo(1));
    expect(result.snapshot, ProcessTreeStatus.ok);
    expect(await alive(grandchild), isFalse);
  });

  test('корень и потомок выходят по SIGTERM: раньше срока, killed 0', () async {
    writeScript('root.sh', _plainRoot);
    final root = await start('root.sh');
    await waitFor('ready');
    final child = await readPid('pid');
    final watch = Stopwatch()..start();

    final result = await const ProcessTree().terminate(root);

    expect(watch.elapsed, lessThan(const Duration(milliseconds: 1500)));
    expect(result.killed, 0);
    expect(result.descendants, greaterThanOrEqualTo(1));
    expect(await alive(child), isFalse);
  });

  test(
    'потомку не сокращают срок: обработчик SIGTERM 1 с при вышедшем корне',
    () async {
      final root = await start('rootH.sh');
      await waitFor('ready');
      final watch = Stopwatch()..start();

      final result = await const ProcessTree().terminate(root);

      // Потомок досидел обработчик сам: SIGKILL до `echo done` не дошёл бы.
      expect(File('${dir.path}/done').existsSync(), isTrue);
      expect(result.killed, 0);
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 2000)));
      expect(watch.elapsed, greaterThan(const Duration(milliseconds: 800)));
    },
  );

  test(
    'ребёнок, рождённый обработчиком SIGTERM корня, получает SIGKILL',
    () async {
      writeScript('root.sh', _spawnOnTermRoot);
      final root = await start('root.sh');
      await waitFor('rootready');

      final result = await const ProcessTree().terminate(
        root,
        grace: const Duration(seconds: 1),
      );

      final born = await readPid('newpid');
      expect(result.killed, greaterThanOrEqualTo(2));
      expect(await alive(born), isFalse);
      expect(await alive(root.pid), isFalse);
    },
  );

  test('снимок взят до выхода корня: сигналы живому потомку', () async {
    writeScript('root.sh', _rootWithChild.replaceAll(r'$2', 'child.sh'));
    final root = await start('root.sh');
    await waitFor('ready');
    final grandchild = await readPid('pid');
    const tree = ProcessTree();
    final snapshot = await tree.snapshot(root);
    expect(snapshot.status, ProcessTreeStatus.ok);
    expect(snapshot.descendants.map((m) => m.pid), contains(grandchild));
    root.kill(ProcessSignal.sigkill);
    await root.exitCode;

    final result = await tree.terminate(
      root,
      snapshot: snapshot,
      grace: const Duration(seconds: 1),
    );

    expect(result.killed, greaterThanOrEqualTo(1));
    expect(await alive(grandchild), isFalse);
  });

  test('срок задаёт вызывающий: grace 5 с', () async {
    writeScript('root.sh', _ignoringRoot);
    final root = await start('root.sh');
    await waitFor('ready');
    final watch = Stopwatch()..start();

    final result = await const ProcessTree().terminate(
      root,
      grace: const Duration(seconds: 5),
    );

    expect(watch.elapsed, greaterThan(const Duration(milliseconds: 4800)));
    expect(watch.elapsed, lessThan(const Duration(milliseconds: 6500)));
    expect(result.killed, greaterThanOrEqualTo(1));
    expect(await alive(root.pid), isFalse);
  });

  group('утилита снимка', () {
    for (final entry in {
      'нет ни одного пути': ['/nonexistent/ps'],
      'ненулевой код': ['/usr/bin/false', '/bin/false'],
    }.entries) {
      test('${entry.key}: без исключения, корень SIGTERM, failed', () async {
        writeScript('root.sh', _plainRoot);
        final root = await start('root.sh');
        await waitFor('ready');
        final tree = ProcessTree.withSeams(psPaths: entry.value);

        final result = await tree.terminate(root);

        expect(result.snapshot, ProcessTreeStatus.failed);
        expect(result.descendants, 0);
        expect(await root.exitCode, isNonZero);
      });
    }

    test('ps запускается с LC_ALL=C', () async {
      final mark = File('${dir.path}/lc');
      final real = [
        '/bin/ps',
        '/usr/bin/ps',
      ].firstWhere((p) => File(p).existsSync());
      final wrapper = File('${dir.path}/ps-wrapper')
        ..writeAsStringSync(
          '#!/bin/sh\necho "\$LC_ALL" > "${mark.path}"\nexec $real "\$@"\n',
        );
      await Process.run('chmod', ['+x', wrapper.path]);
      // Прогрев: первый запуск свежего скрипта на macOS проверяется системой
      // и может не уложиться в 500 мс срока `ps`.
      await Process.run(wrapper.path, ['-p', '$pid']);
      mark.deleteSync();
      final root = await Process.start('/bin/sleep', ['30']);
      addTearDown(() => root.kill(ProcessSignal.sigkill));

      final snapshot = await ProcessTree.withSeams(
        psPaths: [wrapper.path],
      ).snapshot(root);

      expect(snapshot.status, ProcessTreeStatus.ok);
      expect(mark.readAsStringSync().trim(), 'C');
    });

    test('ps, положенный первым в PATH, не запускается', () async {
      final bin = Directory('${dir.path}/bin')..createSync();
      final mark = File('${dir.path}/mark');
      final real = [
        '/bin/ps',
        '/usr/bin/ps',
      ].firstWhere((p) => File(p).existsSync());
      final fake = File('${bin.path}/ps')
        ..writeAsStringSync(
          '#!/bin/sh\necho ran > "${mark.path}"\nexec $real "\$@"\n',
        );
      await Process.run('chmod', ['+x', fake.path]);

      // Зонд — отдельный `dart`-процесс: холодный запуск на занятом раннере CI
      // дольше локального (0,5 с), поэтому срок щедрый, а при зависании тест
      // падает с выводом зонда, а не немым таймаутом (в CI на Linux был
      // таймаут 30 с без диагностики).
      final probe = await Process.start(
        _dartExecutable(),
        ['test/support/snapshot_probe.dart'],
        environment: {'PATH': '${bin.path}:${Platform.environment['PATH']}'},
      );
      final out = StringBuffer();
      final err = StringBuffer();
      final drained = Future.wait([
        probe.stdout.transform(utf8.decoder).forEach(out.write),
        probe.stderr.transform(utf8.decoder).forEach(err.write),
      ]);
      final exitCode = await probe.exitCode.timeout(
        const Duration(seconds: 90),
        onTimeout: () {
          probe.kill(ProcessSignal.sigkill);
          fail('зонд не завершился за 90 с; stdout: $out; stderr: $err');
        },
      );
      await drained;

      expect(exitCode, 0, reason: 'stdout: $out; stderr: $err');
      expect('$out', contains('status=ok'), reason: '$err');
      expect(mark.existsSync(), isFalse);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}

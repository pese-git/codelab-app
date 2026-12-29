import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:async/async.dart' show StreamQueue;
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:test/test.dart';

import '../support/dart_executable.dart';

/// `LocalProcessProbe`: проверка и завершение процесса ОС при восстановлении
/// фоновых задач (agent-execution-env «Проба процессов ОС», agent-sessions
/// «Восстановление фоновых задач после сбоя»; design.md change
/// `add-background-jobs`, D13, Q6).
///
/// Почему: после сбоя агента пробу просят опознать и завершить процесс по
/// записи журнала. Запись недоверенная (D13.9), поэтому проба обязана
/// отвечать безопасно: не трогать свой процесс и его предков, не запускать
/// подложенные `ps` и `kill` из `PATH`.
///
/// Для чего: закрепляет порт `ProcessProbe` на настоящих процессах:
/// `host` — имя машины (D13.1), `isAlive(pid)` — `Future<bool>`,
/// `startTime(pid)` — `Future<DateTime?>` (`null` у не живого процесса),
/// `terminateTree(pid)` — завершение любого pid, не только дочернего, и ответ
/// `TreeTermination`: `protectedTarget` для агента и его предков (сигналов
/// нет), `attempted` для остальных.
///
/// Как использовать: настоящие процессы на Dart VM (`AGENTS.md` §21). На
/// Windows пробы времени старта нет (Q6: там процесс при восстановлении не
/// трогается), поэтому весь файл пропускается. Опасные сценарии идут в
/// дочернем процессе-помощнике (`test/support/probe_helper.dart`,
/// `probe_result_helper.dart`), чтобы сигнал не достался раннеру тестов.
void main() {
  final skip = Platform.isWindows
      ? 'Q6: на Windows проба времени старта не реализуется'
      : null;

  late LocalProcessProbe probe;

  setUp(() => probe = LocalProcessProbe());

  bool alive(int pid) => Process.runSync('kill', ['-0', '$pid']).exitCode == 0;

  // Завершение процесса ядро ОС обрабатывает асинхронно (зомби до wait
  // родителя), поэтому «не жив» ждём коротким опросом, а не паузой.
  Future<void> expectDead(int pid) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (alive(pid) && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(alive(pid), isFalse, reason: 'pid $pid must be gone');
  }

  Future<Process> start(String script) async {
    final process = await Process.start('sh', ['-c', script]);
    addTearDown(() => process.kill(ProcessSignal.sigkill));
    return process;
  }

  test('живой процесс: isAlive, время старта около момента запуска и '
      'стабильное между вызовами', () async {
    final before = DateTime.now();
    final process = await start('sleep 60');

    expect(await probe.isAlive(process.pid), isTrue);
    final first = await probe.startTime(process.pid);
    final second = await probe.startTime(process.pid);

    expect(first, isNotNull);
    expect(first!.isUtc, isTrue, reason: 'D13.1: время старта в UTC');
    // `ps -o lstart=` даёт секунды: допуск покрывает округление и запуск.
    expect(
      first.difference(before).abs(),
      lessThan(const Duration(seconds: 3)),
    );
    expect(second, first);
  }, skip: skip);

  test('host: непустое имя этой машины', () {
    expect(probe.host, isNotEmpty);
  });

  test('мёртвый pid: isAlive false, времени старта нет', () async {
    final process = await Process.start('sh', ['-c', 'exit 0']);
    await process.exitCode;
    await expectDead(process.pid);

    expect(await probe.isAlive(process.pid), isFalse);
    expect(await probe.startTime(process.pid), isNull);
  }, skip: skip);

  test('terminateTree(pid) завершает процесс и его внука, в том числе не '
      'дочерний для probe', () async {
    final process = await start('sleep 100 & echo \$!; wait');
    final line = await process.stdout
        .transform(const SystemEncoding().decoder)
        .first
        .timeout(const Duration(seconds: 5));
    final grandchild = int.parse(line.trim());
    // Внук — не дочерний процесс теста: если проверка ниже упадёт, `sleep 100`
    // не должен пережить тест (раньше он оставался сиротой на 100 с).
    addTearDown(() => Process.killPid(grandchild, ProcessSignal.sigkill));
    expect(alive(grandchild), isTrue);

    await probe.terminateTree(process.pid);

    await expectDead(process.pid);
    await expectDead(grandchild);
  }, skip: skip);

  test('terminateTree мёртвого pid не бросает', () async {
    final process = await Process.start('sh', ['-c', 'exit 0']);
    await process.exitCode;
    await expectDead(process.pid);

    await probe.terminateTree(process.pid);
  }, skip: skip);

  // Решение Q10 (D13.1, D13.8): `pid` нужен для `ownerPid` записей `job`.
  test('Pid своего процесса: pid этого процесса агента на macOS и Linux, '
      'null на Windows (там isAlive не проверяет, и записанный ownerPid '
      'считался бы живым навсегда)', () {
    expect(probe.pid, Platform.isWindows ? isNull : pid);
  });

  // Недоверенный pid (D13.9, меры 2 и 3). Проба запускается отдельным
  // процессом (`test/support/probe_helper.dart`): целью сигналов могут быть
  // только процессы, порождённые самим тестом, — не раннер и не его предки.
  group('Недоверенный pid (D13.9)', () {
    final dart = dartExecutable();
    final helper = File('test/support/probe_helper.dart').absolute.path;

    // Строки stdout процесса по мере поступления.
    StreamQueue<String> lines(Process process) => StreamQueue(
      process.stdout
          .transform(const SystemEncoding().decoder)
          .transform(const LineSplitter()),
    );

    Future<String> next(StreamQueue<String> queue) async {
      try {
        return await queue.next.timeout(const Duration(seconds: 60));
      } on StateError {
        // Процесс пробы получил сигнал и не дошёл до `done`.
        fail('процесс пробы завершился, не напечатав строку: получил сигнал');
      }
    }

    test('Предок не завершается: terminateTree(pid посредника), который '
        'запустил пробу дочерним процессом, сигналов не шлёт — посредник и '
        'его другие потомки живы', () async {
      // Посредник печатает свой pid и pid соседнего `sleep`, запускает пробу
      // дочерним процессом, нацеленную на pid посредника, и ждёт.
      final mediator = await Process.start('sh', [
        '-c',
        r'sleep 100 & echo "$$ $!"; '
            "'$dart' '$helper' terminate \$\$; wait",
      ]);
      addTearDown(() => mediator.kill(ProcessSignal.sigkill));
      final output = lines(mediator);
      addTearDown(output.cancel);
      final [mediatorPid, neighbour] = (await next(
        output,
      )).split(' ').map(int.parse).toList();
      addTearDown(() => Process.killPid(neighbour, ProcessSignal.sigkill));

      expect(await next(output), 'done');

      expect(alive(mediatorPid), isTrue, reason: 'предок проба не завершает');
      expect(alive(neighbour), isTrue, reason: 'сосед предка не завершается');
    }, skip: skip);

    test('Предок не завершается: terminateTree(свой pid) сигналов не шлёт — '
        'процесс пробы доживает до конца', () async {
      final process = await Process.start(dart, [helper, 'terminate-self']);
      addTearDown(() => process.kill(ProcessSignal.sigkill));
      final output = lines(process);
      addTearDown(output.cancel);

      expect(await next(output), 'done');
      expect(await process.exitCode, 0);
    }, skip: skip);

    final resultHelper = File(
      'test/support/probe_result_helper.dart',
    ).absolute.path;

    test('Предок не завершается: ответ terminateTree(pid посредника) — '
        'protectedTarget, посредник и его сосед живы', () async {
      final mediator = await Process.start('sh', [
        '-c',
        r'sleep 100 & echo "$$ $!"; '
            "'$dart' '$resultHelper' terminate-result \$\$; wait",
      ]);
      addTearDown(() => mediator.kill(ProcessSignal.sigkill));
      final output = lines(mediator);
      addTearDown(output.cancel);
      final [mediatorPid, neighbour] = (await next(
        output,
      )).split(' ').map(int.parse).toList();
      addTearDown(() => Process.killPid(neighbour, ProcessSignal.sigkill));

      expect(await next(output), 'result=TreeTermination.protectedTarget');
      expect(await next(output), 'done');

      expect(alive(mediatorPid), isTrue);
      expect(alive(neighbour), isTrue);
    }, skip: skip);

    test('Предок не завершается: ответ terminateTree(свой pid) — '
        'protectedTarget', () async {
      final process = await Process.start(dart, [
        resultHelper,
        'terminate-self-result',
      ]);
      addTearDown(() => process.kill(ProcessSignal.sigkill));
      final output = lines(process);
      addTearDown(output.cancel);

      expect(await next(output), 'result=TreeTermination.protectedTarget');
      expect(await next(output), 'done');
      expect(await process.exitCode, 0);
    }, skip: skip);

    test('Обычная сирота: ответ terminateTree — attempted, процесс '
        'завершён', () async {
      final target = await start('sleep 100');
      final process = await Process.start(dart, [
        resultHelper,
        'terminate-result',
        '${target.pid}',
      ]);
      addTearDown(() => process.kill(ProcessSignal.sigkill));
      final output = lines(process);
      addTearDown(output.cancel);

      expect(await next(output), 'result=TreeTermination.attempted');
      expect(await next(output), 'done');
      await expectDead(target.pid);
    }, skip: skip);

    test('ps и kill по абсолютному пути: подложенные первыми в PATH `ps` и '
        '`kill` не запускаются, ответы прежние', () async {
      final dir = await Directory.systemTemp.createTemp('probe_path_');
      addTearDown(() => dir.delete(recursive: true));
      final marker = File('${dir.path}/marker');
      final bin = Directory('${dir.path}/bin')..createSync();
      for (final name in ['ps', 'kill']) {
        final fake = File('${bin.path}/$name')
          ..writeAsStringSync(
            '#!/bin/sh\necho "$name \$@" >> "${marker.path}"\nexit 1\n',
          );
        Process.runSync('chmod', ['+x', fake.path]);
      }
      final target = await start('sleep 100');

      final process = await Process.start(
        dart,
        [helper, 'probe-all', '${target.pid}'],
        environment: {'PATH': '${bin.path}:${Platform.environment['PATH']}'},
      );
      addTearDown(() => process.kill(ProcessSignal.sigkill));
      final output = await process.stdout
          .transform(const SystemEncoding().decoder)
          .transform(const LineSplitter())
          .toList()
          .timeout(const Duration(seconds: 60));

      // Метка — главное доказательство: настоящие `ps` и `kill` её не пишут.
      expect(
        marker.existsSync() ? marker.readAsStringSync() : '',
        isEmpty,
        reason: 'ps/kill из PATH не должны запускаться',
      );
      expect(output.first, 'alive-before=true');
      expect(output[1], startsWith('start=2'), reason: 'время старта есть');
      expect(output.last, 'done');
      await expectDead(target.pid);
    }, skip: skip);
  });
}

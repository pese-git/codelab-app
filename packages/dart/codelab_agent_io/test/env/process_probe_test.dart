import 'dart:async';
import 'dart:io';

import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:test/test.dart';

/// `LocalProcessProbe`: проверка процесса ОС для восстановления фоновых
/// задач (agent-execution-env, agent-sessions «Восстановление фоновых задач
/// после сбоя»; design.md change `add-background-jobs`, D13, Q6; задача 2.5,
/// красный тест до 2.6).
///
/// Настоящие процессы на Dart VM (`AGENTS.md` §21). На Windows пробы времени
/// старта нет (Q6: там процесс при восстановлении не трогается), поэтому
/// весь файл пропускается.
///
/// Закрепляет за реализацией: `LocalProcessProbe()` реализует порт ядра
/// `ProcessProbe`: `host` → `String` (имя машины, D13.1), `isAlive(pid)` → `Future<bool>`, `startTime(pid)` →
/// `Future<DateTime?>` (`null` у не живого процесса), `terminateTree(pid)` →
/// `Future<void>` для любого pid, не только дочернего процесса.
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

  // Задача 2.4a (решение Q10, D13.1, D13.8). Красный до реализации: у
  // `LocalProcessProbe` нет `pid` — файл не компилируется, поэтому тесты 2.5
  // выше до реализации тоже «красные» (по ошибке компиляции).
  test('Pid своего процесса: pid этого процесса агента на macOS и Linux, '
      'null на Windows (там isAlive не проверяет, и записанный ownerPid '
      'считался бы живым навсегда)', () {
    expect(probe.pid, Platform.isWindows ? isNull : pid);
  });
}

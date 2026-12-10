import 'dart:async';
import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:test/test.dart';

/// agent-execution-env «Фоновый запуск в LocalExecutionEnv» (design.md change
/// `add-background-jobs`, D3; задача 1.7, красный тест до 1.8).
///
/// Настоящие процессы на Dart VM (`AGENTS.md` §21). Команды используют `sh`,
/// поэтому тесты пропускаются на Windows: там оболочка другая, а поведение
/// дерева процессов проверяет отдельный набор `terminateTree`.
///
/// Закрепляет за реализацией: `LocalExecutionEnv implements BackgroundShell`;
/// `spawn(String, BackgroundExecOptions)` возвращает `Ok(BackgroundProcess)`;
/// `BackgroundProcess.pid` не `null` у локального процесса, `chunks` — поток
/// `String`, `exited` — `ExecExit(exitCode, signal)`, `kill()` и `release()`
/// идемпотентны.
void main() {
  late Directory tmp;
  late BackgroundShell shell;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('local_bg_');
    final env = LocalExecutionEnv(cwd: tmp.resolveSymbolicLinksSync());
    expect(env, isA<BackgroundShell>());
    shell = env as BackgroundShell;
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  Future<BackgroundProcess> spawnOk(String command, {String? cwd}) async {
    final result = await shell.spawn(
      command,
      BackgroundExecOptions(cwd: cwd ?? tmp.resolveSymbolicLinksSync()),
    );
    final process = switch (result) {
      Ok(:final value) => value,
      Err(:final error) => fail('spawn failed: ${error.code} ${error.message}'),
    };
    // Упавший тест не должен оставлять живой процесс (повторный kill
    // безвреден: ждёт ту же остановку).
    addTearDown(process.kill);
    return process;
  }

  bool alive(int pid) => Process.runSync('kill', ['-0', '$pid']).exitCode == 0;

  // Завершение процесса ядро ОС обрабатывает асинхронно (зомби до wait
  // родителя), поэтому «не жив» ждём коротким опросом, а не фиксированной
  // паузой.
  Future<void> expectDead(int pid) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (alive(pid) && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(alive(pid), isFalse, reason: 'pid $pid must be gone');
  }

  final skip = Platform.isWindows ? 'sh is required' : null;

  test('scenario "spawn возвращается до выхода": returns fast, chunks give the '
      'output, exited stays pending', () async {
    final stopwatch = Stopwatch()..start();
    final process = await spawnOk("echo ready; sleep 30");
    stopwatch.stop();

    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
    expect(process.pid, isNotNull);
    final out = StringBuffer();
    final ready = Completer<void>();
    final sub = process.chunks.listen((chunk) {
      out.write(chunk);
      if (out.toString().contains('ready\n') && !ready.isCompleted) {
        ready.complete();
      }
    });
    await ready.future.timeout(const Duration(seconds: 5));
    var exited = false;
    unawaited(process.exited.then((_) => exited = true));
    await Future<void>.delayed(Duration.zero);
    expect(exited, isFalse);

    await process.kill();
    await process.release();
    await sub.cancel();
  }, skip: skip);

  test('scenario "kill завершает внука": nothing is alive, the second kill is '
      'harmless, exited carries a signal or a code', () async {
    final process = await spawnOk('sleep 100 & echo \$!; wait');
    final first = Completer<String>();
    final buffer = StringBuffer();
    final sub = process.chunks.listen((chunk) {
      buffer.write(chunk);
      if (buffer.toString().contains('\n') && !first.isCompleted) {
        first.complete(buffer.toString().trim());
      }
    });
    final grandchild = int.parse(
      await first.future.timeout(const Duration(seconds: 5)),
    );
    final root = process.pid!;
    expect(alive(grandchild), isTrue);

    await process.kill();
    await expectDead(root);
    await expectDead(grandchild);
    // Повторный kill ждёт ту же остановку и не бросает.
    await process.kill();

    final exit = await process.exited.timeout(const Duration(seconds: 5));
    expect(exit.exitCode != null || exit.signal != null, isTrue);
    await process.release();
    await sub.cancel();
  }, skip: skip);

  test('scenario "stdin закрыт": cat gets EOF and exits with 0', () async {
    final process = await spawnOk('cat');
    final sub = process.chunks.listen((_) {});

    final exit = await process.exited.timeout(const Duration(seconds: 5));

    expect(exit.exitCode, 0);
    await process.release();
    await sub.cancel();
  }, skip: skip);

  test(
    'a missing cwd gives spawnFailed without a process (as exec does)',
    () async {
      final result = await shell.spawn(
        'echo hi',
        BackgroundExecOptions(cwd: '${tmp.resolveSymbolicLinksSync()}/missing'),
      );

      expect(
        result,
        isA<Err<BackgroundProcess, ExecError>>().having(
          (r) => r.error.code,
          'code',
          ExecErrorCode.spawnFailed,
        ),
      );
    },
    skip: skip,
  );

  test('exited and release do not hang without a chunks listener (spawn vs '
      'close race, D4)', () async {
    final process = await spawnOk('true');

    final exit = await process.exited.timeout(const Duration(seconds: 5));
    await process.release().timeout(const Duration(seconds: 5));
    await process.kill();

    expect(exit.exitCode, 0);
  }, skip: skip);
}

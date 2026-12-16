import 'dart:async';
import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:test/test.dart';

/// Общий срок потомков при остановке `exec` и фоновой задачи (agent-execution-env
/// «LocalExecutionEnv пакета codelab_agent_io», сценарий «Потомок получает
/// остаток срока»; «Фоновый запуск в LocalExecutionEnv», сценарий «Потомок
/// фоновой задачи получает остаток срока»; design.md change
/// `add-client-process-tree-termination`, D2, D9).
///
/// Почему: прежний `terminateTree` слал `SIGKILL` потомку, как только выходил
/// корень; `ProcessTree.terminate` даёт всему дереву общий срок от `SIGTERM`.
/// Потомок, которому нужна секунда на обработчик `SIGTERM`, успевает его
/// выполнить, пока корень вышел сразу.
///
/// Как работает проверка: потомок по `SIGTERM` спит секунду и пишет файл-метку;
/// `SIGKILL` метку бы не оставил. Настоящие процессы на Dart VM, на Windows
/// пропуск (`sh`).
void main() {
  final skip = Platform.isWindows ? 'sh is required' : null;

  late Directory tmp;
  late String cwd;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('tree_budget_');
    cwd = tmp.resolveSymbolicLinksSync();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  /// Корень выходит сразу по `SIGTERM` (`wait` прерывается), потомок отвечает
  /// на него секундой работы.
  String command(String mark) =>
      'sh -c \'trap "sleep 1; echo done > $mark; exit 0" TERM; '
      'echo > $mark.ready; while :; do sleep 0.1; done\' '
      '>/dev/null 2>&1 & wait';

  Future<bool> appears(String path, Duration within) async {
    final watch = Stopwatch()..start();
    while (!File(path).existsSync() && watch.elapsed < within) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return File(path).existsSync();
  }

  test('exec по таймауту: потомок при вышедшем корне получает остаток срока и '
      'успевает обработать SIGTERM; возврат в пределах ENV-5', () async {
    final mark = '$cwd/exec_mark';
    final env = LocalExecutionEnv(cwd: cwd);
    final watch = Stopwatch()..start();

    final result = await env.exec(
      command(mark),
      ExecOptions(cwd: cwd, timeout: const Duration(seconds: 2)),
    );
    watch.stop();

    final error = switch (result) {
      Err(:final error) => error,
      Ok() => fail('ожидался таймаут'),
    };
    expect(error.code, ExecErrorCode.timeout);
    // 2 с таймаута + не больше 5 с после него (ENV-5).
    expect(watch.elapsed, lessThan(const Duration(seconds: 7)));
    expect(
      await appears(mark, const Duration(seconds: 4)),
      isTrue,
      reason: 'потомок не должен получить SIGKILL, пока идёт общий срок',
    );
  }, skip: skip);

  test('kill() фоновой задачи: потомок при вышедшем корне не получает SIGKILL, '
      'kill() не дольше 5 с', () async {
    final mark = '$cwd/bg_mark';
    final env = LocalExecutionEnv(cwd: cwd);
    final spawned = await env.spawn(
      command(mark),
      BackgroundExecOptions(cwd: cwd),
    );
    final process = switch (spawned) {
      Ok(:final value) => value,
      Err(:final error) => fail('spawn failed: ${error.code}'),
    };
    final sub = process.chunks.listen((_) {});
    // Потомок готов, когда обработчик `SIGTERM` уже установлен.
    expect(await appears('$mark.ready', const Duration(seconds: 5)), isTrue);
    final watch = Stopwatch()..start();

    await process.kill();
    watch.stop();

    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    expect(await appears(mark, const Duration(seconds: 4)), isTrue);
    await process.exited.timeout(const Duration(seconds: 5));
    await process.release();
    await sub.cancel();
  }, skip: skip);
}

import 'dart:async';
import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:codelab_agent_io/src/env/tree_walk_failed.dart';
import 'package:codelab_process/codelab_process.dart';
import 'package:test/test.dart';

import '../support/tool_scripts.dart';

/// Фоновая задача `LocalExecutionEnv` без `ps` (agent-execution-env
/// «Остановка своего процесса без обхода дерева», сценарий «Фоновая задача
/// без ps»; design.md change `add-background-jobs`, D13.9, мера 3).
///
/// Почему: решение Q12 принимает потерю обхода потомков на системах, где `ps`
/// лежит вне `/bin` и `/usr/bin`, но не потерю остановки самой задачи. Корень
/// фоновой задачи — свой ребёнок, поэтому `kill()` останавливает его по handle
/// процесса (`SIGTERM`, пауза, `SIGKILL`), а затем сообщает ошибкой снимка,
/// что потомки не обойдены: менеджер пишет `job.kill_failed`, а слот держится
/// до выхода процесса, который после `SIGKILL` приходит сразу.
///
/// Как использовать: `ps` подменяется швом `ProcessTree.withSeams(psPaths:)`,
/// который передаётся `@visibleForTesting` параметром
/// `LocalExecutionEnv(processTree: …)`;
/// публичный конструктор по умолчанию не меняется. Отдельный файл, а не
/// `local_background_shell_test.dart`: остальные тесты фонового запуска не
/// зависят от шва. Настоящие процессы на Dart VM, на Windows пропускаются.
void main() {
  final skip = Platform.isWindows ? 'sh is required' : null;

  late Directory tmp;
  late BackgroundShell shell;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('local_bg_no_ps_');
    shell = LocalExecutionEnv(
      cwd: tmp.resolveSymbolicLinksSync(),
      processTree: ProcessTree.withSeams(psPaths: const ['/nonexistent/ps']),
    );
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  Future<BackgroundProcess> spawnOk(String command) async {
    final result = await shell.spawn(
      command,
      BackgroundExecOptions(cwd: tmp.resolveSymbolicLinksSync()),
    );
    final process = switch (result) {
      Ok(:final value) => value,
      Err(:final error) => fail('spawn failed: ${error.code} ${error.message}'),
    };
    final pid = process.pid!;
    // Упавший тест не оставляет процесс, игнорирующий `SIGTERM`.
    addTearDown(() => Process.killPid(pid, ProcessSignal.sigkill));
    return process;
  }

  test('kill() без ps: корень, игнорирующий SIGTERM, остановлен, exited '
      'завершается, kill() завершается ошибкой', () async {
    final process = await spawnOk('trap "" TERM; exec sleep 30');
    final sub = process.chunks.listen((_) {});
    final root = process.pid!;
    expect(isProcessAlive(root), isTrue);

    await expectLater(process.kill(), throwsA(isA<TreeWalkFailed>()));

    final exit = await process.exited.timeout(const Duration(seconds: 5));
    expect(exit.exitCode, isNull, reason: 'завершён сигналом');
    expect(exit.signal, isNotNull);
    expect(await waitUntilGone(root), isTrue);
    await process.release();
    await sub.cancel();
  }, skip: skip);

  // Windows (шов платформы `ProcessTree`; agent-execution-env «Фоновая задача
  // на Windows при отказе taskkill», design.md change
  // `add-client-process-tree-termination`, D6, D9). Процесс настоящий, платформа
  // подменена: на POSIX `taskkill` не нужен, а отказ его запуска имитирует шов.
  test('Windows: taskkill отказал при живом корне — корень завершён, kill() '
      'бросает TreeWalkFailed, записан exec.tree_walk_failed', () async {
    final logger = RecordingLogger();
    final env = LocalExecutionEnv(
      cwd: tmp.resolveSymbolicLinksSync(),
      logger: logger,
      processTree: ProcessTree.withSeams(
        isWindows: true,
        environment: const {'SystemRoot': r'C:\Windows'},
        fileExists: (_) => true,
        runTaskkill: (executable, arguments, limit) async => 1,
      ),
    );
    final spawned = await env.spawn(
      'exec sleep 30',
      BackgroundExecOptions(cwd: tmp.resolveSymbolicLinksSync()),
    );
    final process = switch (spawned) {
      Ok(:final value) => value,
      Err(:final error) => fail('spawn failed: ${error.code}'),
    };
    final root = process.pid!;
    addTearDown(() => Process.killPid(root, ProcessSignal.sigkill));
    final sub = process.chunks.listen((_) {});

    await expectLater(process.kill(), throwsA(isA<TreeWalkFailed>()));

    await process.exited.timeout(const Duration(seconds: 5));
    expect(await waitUntilGone(root), isTrue);
    final events = logger.eventsOf('exec.tree_walk_failed');
    expect(events, hasLength(1));
    expect(events.single.fields, isEmpty);
    await process.release();
    await sub.cancel();
  }, skip: skip);
}

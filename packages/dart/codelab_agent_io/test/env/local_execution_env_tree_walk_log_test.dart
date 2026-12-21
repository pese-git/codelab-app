import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:codelab_agent_io/src/env/tree_walk_failed.dart';
import 'package:codelab_process/codelab_process.dart';
import 'package:test/test.dart';

import '../support/tool_scripts.dart';

/// Лог ошибки снимка дерева процессов у `LocalExecutionEnv` (agent-execution-env
/// «Остановка своего процесса без обхода дерева»; design.md change
/// `add-background-jobs`, D13.9, меры 3 и 6, задача 2.14).
///
/// Почему отдельный файл: тесты зависят от нового необязательного именованного
/// параметра `LocalExecutionEnv(logger:)`, и без него не компилируется весь
/// файл. Остальные файлы окружения параметра не используют.
///
/// Что проверяется: без `ps` (`@visibleForTesting` параметр `processTree`) остановка
/// корня по handle по-прежнему работает, а ошибка снимка не теряется
/// молча — пишется предупреждение `exec.tree_walk_failed` без полей и без
/// текста ошибки (в нём мог бы оказаться путь `ps` или текст ОС). Случай «без
/// логгера, исключения нет» уже проверяет `process_tree_test.dart`
/// («exec по таймауту без ps»).
///
/// Как использовать: настоящие процессы на Dart VM, на Windows тесты
/// пропускаются (там дерево снимает `taskkill /T`).
void main() {
  final skip = Platform.isWindows ? 'sh и ps недоступны на Windows' : null;

  late Directory tmp;
  late String cwd;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('local_env_walk_log_');
    cwd = tmp.resolveSymbolicLinksSync();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  /// Запись лога без полей, ошибки и стека: единственная допустимая форма.
  void expectBareWarning(RecordingLogger logger) {
    final events = logger.eventsOf('exec.tree_walk_failed');
    expect(events, isNotEmpty);
    for (final event in events) {
      expect(event.level, LogLevel.warning);
      expect(event.fields, isEmpty);
      expect(event.error, isNull);
      expect(event.stack, isNull);
      expect('$event', isNot(contains('nonexistent')));
    }
  }

  test('exec по таймауту без ps: ExecError(timeout) и лог '
      'exec.tree_walk_failed без полей и текста ошибки', () async {
    final logger = RecordingLogger();
    final env = LocalExecutionEnv(
      cwd: cwd,
      processTree: ProcessTree.withSeams(psPaths: const ['/nonexistent/ps']),
      logger: logger,
    );

    final result = await env.exec(
      'echo \$\$; exec sleep 30',
      ExecOptions(cwd: cwd, timeout: const Duration(seconds: 1)),
    );

    final error = switch (result) {
      Err(:final error) => error,
      Ok() => fail('ожидался таймаут, команда завершилась'),
    };
    expect(error.code, ExecErrorCode.timeout);
    final root = int.parse(error.outputTail.trim());
    addTearDown(() => Process.killPid(root, ProcessSignal.sigkill));
    expect(await waitUntilGone(root), isTrue, reason: 'корень остановлен');
    expectBareWarning(logger);
  }, skip: skip);

  test('kill() фоновой задачи без ps: корень остановлен, kill() бросает '
      'ошибку снимка, лог exec.tree_walk_failed без полей', () async {
    final logger = RecordingLogger();
    final env = LocalExecutionEnv(
      cwd: cwd,
      processTree: ProcessTree.withSeams(psPaths: const ['/nonexistent/ps']),
      logger: logger,
    );
    final spawned = await env.spawn(
      'trap "" TERM; exec sleep 30',
      BackgroundExecOptions(cwd: cwd),
    );
    final process = switch (spawned) {
      Ok(:final value) => value,
      Err(:final error) => fail('spawn failed: ${error.code}'),
    };
    final pid = process.pid!;
    addTearDown(() => Process.killPid(pid, ProcessSignal.sigkill));
    final sub = process.chunks.listen((_) {});

    await expectLater(process.kill(), throwsA(isA<TreeWalkFailed>()));

    await process.exited.timeout(const Duration(seconds: 5));
    expectBareWarning(logger);
    await process.release();
    await sub.cancel();
  }, skip: skip);
}

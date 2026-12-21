import 'dart:async';
import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:codelab_agent_io/src/env/process_tree.dart' show terminatePids;
import 'package:codelab_process/codelab_process.dart';
import 'package:test/test.dart';

import '../support/tool_scripts.dart';

/// Остановка своего процесса без обхода дерева и крайний срок сигналов
/// (agent-execution-env «Остановка своего процесса без обхода дерева»;
/// design.md change `add-background-jobs`, D13.9, меры 3, 7 и 9).
///
/// Почему: снимок таблицы процессов (`ps`) может не получиться — `ps` нет в
/// списке абсолютных путей (NixOS), он вышел с ненулевым кодом или завис.
/// Корень процесса, запущенного самим агентом, при этом обязан остановиться:
/// его завершает handle `Process`, а не pid из таблицы. Не обойдены только
/// потомки, и об этом вызывающему сообщает ошибка снимка.
///
/// Что проверяется:
///  * `LocalExecutionEnv(processTree:)` (`@visibleForTesting`, шов
///    `ProcessTree.withSeams`) — `exec` по таймауту без `ps` отдаёт обычный
///    `ExecError(timeout)`, а не исключение. Сценарии `terminateTree(Process)`
///    перенесены в тесты пакета `codelab_process` (change
///    `add-client-process-tree-termination`, D9, задачи 1.2–1.3);
///  * `terminatePids(deadline:)` — после крайнего срока `SIGKILL` не
///    отправляется, вызов завершается ошибкой; без срока — прежнее поведение.
///
/// Как использовать: настоящие процессы на Dart VM, на Windows тесты
/// пропускаются (там дерево снимает `taskkill /T`).
void main() {
  final skip = Platform.isWindows ? 'sh и ps недоступны на Windows' : null;

  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('process_tree_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  /// Процесс с игнорированием `SIGTERM`: остановить его может только
  /// `SIGKILL`. Печатает pid корня и затем остаётся жить.
  Future<Process> stubborn(String command) async {
    final process = await Process.start('sh', [
      '-c',
      'trap "" TERM; echo \$\$; $command',
    ]);
    addTearDown(() => process.kill(ProcessSignal.sigkill));
    return process;
  }

  group('exec по таймауту без ps', () {
    test('ExecError(timeout), а не исключение; процесс shell не жив', () async {
      final cwd = tmp.resolveSymbolicLinksSync();
      final env = LocalExecutionEnv(
        cwd: cwd,
        processTree: const ProcessTree.withSeams(psPaths: ['/nonexistent/ps']),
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
    }, skip: skip);
  });

  group('terminatePids: крайний срок', () {
    test('срок истёк раньше конца паузы: SIGKILL не отправлен, процесс '
        'жив, вызов завершается ошибкой', () async {
      final target = await stubborn('while :; do sleep 1; done');
      var exited = false;
      unawaited(target.exitCode.then((_) => exited = true));

      await expectLater(
        terminatePids(
          [target.pid],
          grace: const Duration(seconds: 5),
          deadline: const Duration(milliseconds: 500),
        ),
        throwsA(anything),
      );

      await pumpEventQueue();
      expect(exited, isFalse, reason: 'после срока SIGKILL не шлётся');
      expect(Process.killPid(target.pid, ProcessSignal.sigcont), isTrue);
    }, skip: skip);

    test('без срока — прежнее поведение: SIGTERM, пауза, SIGKILL', () async {
      final target = await stubborn('while :; do sleep 1; done');

      await terminatePids([
        target.pid,
      ], grace: const Duration(milliseconds: 300));

      expect(await target.exitCode.timeout(const Duration(seconds: 5)), -9);
    }, skip: skip);
  });
}

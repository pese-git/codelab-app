import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:codelab_agent_io/src/env/process_tree.dart'
    show psExecutable, terminatePids, terminateTree;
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
///  * `terminateTree(Process, ps:)` — шов с путём `ps` (как у
///    `processParents`): без снимка корень получает `SIGTERM`, затем
///    `SIGKILL`, и вызов завершается `ProcessException` уже после остановки;
///    ошибка второго снимка (после паузы) — `SIGKILL` по первому;
///  * `LocalExecutionEnv(ps:)` (`@visibleForTesting`) — `exec` по таймауту без
///    `ps` отдаёт обычный `ExecError(timeout)`, а не исключение;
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

  group('terminateTree(Process) без снимка таблицы', () {
    test('ps по несуществующему пути: корень остановлен (SIGKILL), вызов '
        'завершается ProcessException после остановки', () async {
      final process = await stubborn('exec sleep 30');

      await expectLater(
        terminateTree(
          process,
          ps: '/nonexistent/ps',
          grace: const Duration(milliseconds: 300),
        ),
        throwsA(isA<ProcessException>()),
      );

      expect(
        await process.exitCode.timeout(const Duration(seconds: 5)),
        -9,
        reason: 'корень убит SIGKILL, а не оставлен',
      );
    }, skip: skip);

    test(
      'ps вышел с ненулевым кодом: корень остановлен, ProcessException',
      () async {
        final process = await stubborn('exec sleep 30');
        final ps = writeScript(tmp, 'ps', 'exit 1');

        await expectLater(
          terminateTree(
            process,
            ps: ps,
            grace: const Duration(milliseconds: 300),
          ),
          throwsA(isA<ProcessException>()),
        );

        expect(await process.exitCode.timeout(const Duration(seconds: 5)), -9);
      },
      skip: skip,
    );

    test('ошибка второго снимка: SIGKILL по первому снимку — корень и его '
        'потомок не живы, вызов завершается ProcessException', () async {
      final real = psExecutable;
      expect(real, isNotNull, reason: 'на хосте тестов нужен ps');
      // Первый запуск — настоящий `ps`, дальше — ошибка (второй снимок после
      // паузы).
      final ps = writeScript(
        tmp,
        'ps',
        'n=\$(cat "${tmp.path}/count" 2>/dev/null || echo 0)\n'
            'n=\$((n+1)); echo \$n > "${tmp.path}/count"\n'
            'if [ \$n -eq 1 ]; then exec "$real" "\$@"; fi\n'
            'exit 1',
      );
      // Корень с потомком `sleep`, оба игнорируют `SIGTERM`.
      final process = await stubborn('sleep 600 & echo \$!; wait');
      final lines = StreamIterator(
        process.stdout
            .transform(const SystemEncoding().decoder)
            .transform(const LineSplitter()),
      );
      addTearDown(lines.cancel);
      expect(await lines.moveNext(), isTrue);
      expect(await lines.moveNext(), isTrue);
      final child = int.parse(lines.current);
      addTearDown(() => Process.killPid(child, ProcessSignal.sigkill));
      expect(isProcessAlive(child), isTrue);

      await expectLater(
        terminateTree(
          process,
          ps: ps,
          grace: const Duration(milliseconds: 300),
        ),
        throwsA(isA<ProcessException>()),
      );

      expect(await process.exitCode.timeout(const Duration(seconds: 5)), -9);
      expect(await waitUntilGone(child), isTrue, reason: 'потомок жив');
    }, skip: skip);
  });

  group('exec по таймауту без ps', () {
    test('ExecError(timeout), а не исключение; процесс shell не жив', () async {
      final cwd = tmp.resolveSymbolicLinksSync();
      final env = LocalExecutionEnv(cwd: cwd, ps: '/nonexistent/ps');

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
          deadline: DateTime.now().add(const Duration(milliseconds: 500)),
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

// Принудительное завершение terminal-процесса и статус выхода (change
// `add-client-process-shutdown-on-exit`, D4, D14; acp-terminal-client
// «Принудительное завершение terminal-процесса»): SIGTERM, через 2 s SIGKILL;
// при выходе по сигналу `exitCode` — `null` (в схеме ACP он не отрицателен),
// `signal` выводится из кода выхода ОС, а не из отправленного сигнала.
@TestOn('!windows')
library;

import 'dart:async';
import 'dart:io';

import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_io/codelab_client_io.dart';
import 'package:codelab_process/codelab_process.dart';
import 'package:test/test.dart';

import '../support/recording_logger.dart';

Future<TerminalProcessHandle> _start(String script) =>
    const IoTerminalProcessRunner().start(
      command: 'sh',
      args: ['-c', script],
      env: const {},
      cwd: '.',
    );

/// Ждёт строку в выводе процесса с дедлайном (5 s), затем падает с `fail`.
///
/// Нужно, чтобы `trap` в оболочке был установлен до сигнала: иначе `SIGTERM`
/// убил бы обычный `sh`. Без дедлайна сбой запуска повесил бы весь прогон.
Future<void> _waitForOutput(
  TerminalProcessHandle handle,
  String text, {
  Duration deadline = const Duration(seconds: 5),
}) async {
  final stopwatch = Stopwatch()..start();
  while (!handle.output.contains(text)) {
    if (stopwatch.elapsed > deadline) {
      fail('Process did not print "$text" within $deadline.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

TerminalProcessExited _exited(TerminalProcessState state) {
  expect(state, isA<TerminalProcessExited>());
  final exited = state as TerminalProcessExited;
  // Инвариант D14: ни один статус выхода не содержит отрицательного кода.
  expect(exited.exitCode ?? 0, greaterThanOrEqualTo(0));
  return exited;
}

/// pid живых процессов по `ps -A -o pid=`: внук не ребёнок теста, поэтому
/// «мёртв» проверяется отсутствием pid в таблице (D11 change
/// `add-client-process-tree-termination`).
Future<bool> _alive(int pid) async {
  final result = await Process.run('/bin/ps', ['-A', '-o', 'pid=']);
  return (result.stdout as String)
      .split('\n')
      .map((line) => line.trim())
      .contains('$pid');
}

/// Ждёт появления файла с pid внука (с дедлайном), возвращает pid.
Future<int> _readPid(File file) async {
  final stopwatch = Stopwatch()..start();
  while (true) {
    if (file.existsSync()) {
      final text = file.readAsStringSync().trim();
      if (text.isNotEmpty) return int.parse(text);
    }
    if (stopwatch.elapsed > const Duration(seconds: 5)) {
      fail('Grandchild pid file did not appear');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// Команда с внуком, игнорирующим SIGTERM; pid внука пишется в [pidFile].
String _grandchildScript(File pidFile, {String trap = "trap '' TERM"}) =>
    "($trap; while :; do sleep 1; done) & echo \$! > '${pidFile.path}'; "
    'echo ready; wait';

/// Страховочная очистка внука, игнорирующего SIGTERM: если тест упал до
/// остановки дерева, `sleep`/`sh` не должны остаться сиротами у init.
/// Читает pid из [pidFile], если он успел записаться; уже мёртвый pid — no-op.
void _killGrandchildAfterTest(File pidFile) {
  addTearDown(() {
    if (!pidFile.existsSync()) return;
    final text = pidFile.readAsStringSync().trim();
    final pid = int.tryParse(text);
    if (pid != null) Process.killPid(pid, ProcessSignal.sigkill);
  });
}

void main() {
  late Directory tmp;
  late File pidFile;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('terminal_kill_');
    pidFile = File('${tmp.path}/pid');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  group('process tree (change add-client-process-tree-termination)', () {
    test('grandchild ignoring SIGTERM is dead after kill within 3 s, root '
        'reports SIGTERM', () async {
      final handle = await _start(_grandchildScript(pidFile));
      await _waitForOutput(handle, 'ready');
      final pid = await _readPid(pidFile);

      await handle.kill().timeout(const Duration(seconds: 3));
      final exited = _exited(
        await handle.waitForExit().timeout(const Duration(seconds: 5)),
      );

      expect(exited.signal, 'SIGTERM');
      expect(exited.exitCode, isNull);
      expect(await _alive(pid), isFalse);
    });

    test('tree exiting on SIGTERM finishes kill well before the grace '
        'period', () async {
      final handle = await _start(_grandchildScript(pidFile, trap: 'true'));
      await _waitForOutput(handle, 'ready');
      final pid = await _readPid(pidFile);
      final stopwatch = Stopwatch()..start();

      await handle.kill().timeout(const Duration(seconds: 3));

      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
      expect(await _alive(pid), isFalse);
    });

    test('parallel kills share one Future and one tree walk', () async {
      _killGrandchildAfterTest(pidFile);
      final logger = RecordingLogger();
      final handle = await IoTerminalProcessRunner(logger: logger).start(
        command: 'sh',
        args: ['-c', _grandchildScript(pidFile)],
        env: const {},
        cwd: '.',
      );
      await _waitForOutput(handle, 'ready');

      final first = handle.kill();
      final second = handle.kill();
      expect(identical(first, second), isTrue);
      await first.timeout(const Duration(seconds: 3));

      expect(
        logger.entries.where(
          (e) => e.event == 'terminal_process_tree_terminated',
        ),
        hasLength(1),
      );
    });

    test(
      'repeated kill after exit sends no signals and takes no snapshot',
      () async {
        _killGrandchildAfterTest(pidFile);
        final logger = RecordingLogger();
        final handle = await IoTerminalProcessRunner(logger: logger).start(
          command: 'sh',
          args: ['-c', _grandchildScript(pidFile)],
          env: const {},
          cwd: '.',
        );
        await _waitForOutput(handle, 'ready');
        await handle.kill();
        final first = await handle.waitForExit();
        final before = logger.entries.length;

        await handle.kill();

        expect(handle.state, first);
        expect(logger.entries, hasLength(before));
      },
    );
  });

  group('terminal_process_tree_terminated event (D8)', () {
    test('has counts and snapshot ok, no pid, command, args or cwd', () async {
      final logger = RecordingLogger();
      final handle = await IoTerminalProcessRunner(logger: logger).start(
        command: 'sh',
        args: ['-c', _grandchildScript(pidFile)],
        env: const {},
        cwd: '.',
      );
      await _waitForOutput(handle, 'ready');
      await handle.kill();

      final entry = logger.entries.singleWhere(
        (e) => e.event == 'terminal_process_tree_terminated',
      );
      expect(entry.level, 'info');
      expect(entry.context['component'], 'client');
      expect(entry.context['snapshot'], 'ok');
      expect(entry.context['descendants'], greaterThanOrEqualTo(1));
      expect(entry.context.keys.toSet(), {
        'component',
        'descendants',
        'killed',
        'snapshot',
      });
    });

    test('no descendants and nothing killed: no event is written', () async {
      // Спецификация: событие — о завершении, отправившем сигналы потомкам;
      // корень без потомков и без SIGKILL (в т.ч. вышедший между проверкой и
      // чтением) записи не даёт. `snapshot: failed` пишется всегда.
      final logger = RecordingLogger();
      final handle = await IoTerminalProcessRunner(logger: logger).start(
        command: 'sh',
        args: ['-c', 'exec sleep 30'],
        env: const {},
        cwd: '.',
      );

      await handle.kill().timeout(const Duration(seconds: 3));
      await handle.waitForExit();

      expect(
        logger.entries.where(
          (e) => e.event == 'terminal_process_tree_terminated',
        ),
        isEmpty,
      );
    });

    test(
      'failed snapshot: root stops, kill does not throw, level warning',
      () async {
        final logger = RecordingLogger();
        final handle =
            await IoTerminalProcessRunner(
              logger: logger,
              processTree: ProcessTree.withSeams(
                readTable: (_) async => throw StateError('no ps'),
              ),
            ).start(
              command: 'sh',
              args: ['-c', 'exec sleep 30'],
              env: const {},
              cwd: '.',
            );

        await handle.kill().timeout(const Duration(seconds: 3));
        final exited = _exited(await handle.waitForExit());

        expect(exited.signal, 'SIGTERM');
        final entry = logger.entries.singleWhere(
          (e) => e.event == 'terminal_process_tree_terminated',
        );
        expect(entry.level, 'warning');
        expect(entry.context['snapshot'], 'failed');
      },
    );

    test('no logger: silent and same behavior', () async {
      _killGrandchildAfterTest(pidFile);
      final handle = await _start(_grandchildScript(pidFile));
      await _waitForOutput(handle, 'ready');
      await handle.kill().timeout(const Duration(seconds: 3));
      expect(await handle.waitForExit(), isA<TerminalProcessExited>());
    });

    test('throwing logger does not break kill', () async {
      _killGrandchildAfterTest(pidFile);
      final handle = await IoTerminalProcessRunner(logger: ThrowingLogger())
          .start(
            command: 'sh',
            args: ['-c', _grandchildScript(pidFile)],
            env: const {},
            cwd: '.',
          );
      await _waitForOutput(handle, 'ready');
      final pid = await _readPid(pidFile);

      await handle.kill().timeout(const Duration(seconds: 3));

      expect(await _alive(pid), isFalse);
    });
  });

  test('process ignoring SIGTERM is dead after kill within 3 s, signal '
      'SIGKILL and exitCode null', () async {
    final handle = await _start(
      "trap '' TERM; echo ready; while :; do sleep 1; done",
    );
    await _waitForOutput(handle, 'ready');

    await handle.kill().timeout(const Duration(seconds: 3));
    final state = await handle.waitForExit().timeout(
      const Duration(seconds: 5),
    );

    final exited = _exited(state);
    expect(exited.signal, 'SIGKILL');
    expect(exited.exitCode, isNull);
    expect(handle.state, state);
  });

  test('process exiting on SIGTERM reports SIGTERM with exitCode null and '
      'kill returns promptly', () async {
    final handle = await _start('exec sleep 30');
    final stopwatch = Stopwatch()..start();

    await handle.kill().timeout(const Duration(seconds: 3));

    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)));
    final exited = _exited(await handle.waitForExit());
    expect(exited.signal, 'SIGTERM');
    expect(exited.exitCode, isNull);
  });

  test('process handling SIGTERM and exiting with code 0 reports the code, '
      'not a signal', () async {
    final handle = await _start(
      "trap 'exit 0' TERM; echo ready; while :; do sleep 1; done",
    );
    await _waitForOutput(handle, 'ready');

    await handle.kill().timeout(const Duration(seconds: 3));
    final exited = _exited(await handle.waitForExit());

    expect(exited.exitCode, 0);
    expect(exited.signal, isNull);
  });

  test('process killed externally reports SIGKILL derived from the exit '
      'code', () async {
    // pid читается из вывода процесса: публичный API адаптера pid не даёт.
    final handle = await _start('echo \$\$; exec sleep 30');
    await _waitForOutput(handle, '\n');
    final pid = int.parse(handle.output.trim());

    expect(Process.killPid(pid, ProcessSignal.sigkill), isTrue);
    final exited = _exited(
      await handle.waitForExit().timeout(const Duration(seconds: 5)),
    );

    expect(exited.signal, 'SIGKILL');
    expect(exited.exitCode, isNull);
  });

  test('natural exit keeps the exit code and has no signal', () async {
    final handle = await _start('exit 3');

    final exited = _exited(await handle.waitForExit());

    expect(exited.exitCode, 3);
    expect(exited.signal, isNull);
  });

  test('a non-portable signal is reported as SIG<n>', () async {
    // SIGUSR1 имеет разные номера на Linux (10) и macOS (30), поэтому имя по
    // номеру не угадывается (D14); sh без trap завершается от этого сигнала.
    final handle = await _start('echo \$\$; exec sleep 30');
    await _waitForOutput(handle, '\n');
    final pid = int.parse(handle.output.trim());

    expect(Process.killPid(pid, ProcessSignal.sigusr1), isTrue);
    final exited = _exited(
      await handle.waitForExit().timeout(const Duration(seconds: 5)),
    );

    expect(exited.exitCode, isNull);
    expect(exited.signal, matches(RegExp(r'^SIG\d+$')));
  });

  test('repeated kill returns immediately and does not change the recorded '
      'status', () async {
    final handle = await _start('exec sleep 30');
    await handle.kill();
    final first = await handle.waitForExit();

    final stopwatch = Stopwatch()..start();
    await handle.kill();

    expect(stopwatch.elapsed, lessThan(const Duration(milliseconds: 100)));
    expect(handle.state, first);
  });
}

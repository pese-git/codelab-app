@TestOn('!windows')
library;

import 'dart:async';
import 'dart:io';

import 'package:codelab_acp_transports/codelab_acp_transports.dart';
import 'package:codelab_acp_transports/io.dart';
import 'package:codelab_process/codelab_process.dart';
import 'package:test/test.dart';

/// Закрытие stdio-транспорта ограничено по времени (agent-transports
/// «Stdio transport», сценарии «Агент выходит по закрытию stdin» и «Агент
/// игнорирует EOF и SIGTERM»; design.md change
/// `add-client-process-shutdown-on-exit`, D3).
///
/// Почему реальный процесс: эскалацию `SIGTERM` -> `SIGKILL` нельзя проверить
/// фейком. Тест POSIX-only: опирается на `sh`, `trap` и `kill -0`.
void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('stdio_close_test_');
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  /// Ждёт появления файла-маркера: процесс записал его после установки `trap`.
  Future<String> readWhenAppears(File file) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(deadline)) {
      if (file.existsSync()) {
        final text = file.readAsStringSync().trim();
        if (text.isNotEmpty) return text;
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    fail('Маркер ${file.path} не появился');
  }

  bool isAlive(String pid) =>
      Process.runSync('kill', ['-0', pid]).exitCode == 0;

  test(
    'агент, игнорирующий EOF и SIGTERM, убивается SIGKILL, close не виснет',
    () async {
      final pidFile = File('${tmp.path}/pid');
      final transport = StdioAcpTransport(
        StdioAcpTransportConfig(
          command: 'sh',
          args: [
            '-c',
            "trap '' TERM; echo \$\$ > '${pidFile.path}'; "
                'while :; do sleep 1; done',
          ],
        ),
      );
      final events = <AcpTransportEvent>[];
      final subscription = transport.events.listen(events.add);
      addTearDown(subscription.cancel);

      await transport.start();
      final pid = await readWhenAppears(pidFile);
      expect(isAlive(pid), isTrue);

      final stopwatch = Stopwatch()..start();
      await transport
          .close(timeout: const Duration(milliseconds: 200))
          .timeout(const Duration(seconds: 3));
      stopwatch.stop();

      // 200 мс на EOF + 2 с после SIGTERM + накладные расходы.
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 3)));
      expect(transport.state, AcpTransportState.closed);
      expect(
        events.whereType<AcpTransportFailure>(),
        isEmpty,
        reason: 'закрытие не сбой транспорта',
      );

      // Процесс завершён к моменту возврата close (SIGKILL доставляется
      // ядром асинхронно, поэтому короткий опрос, а не одна проверка).
      final deadline = DateTime.now().add(const Duration(seconds: 1));
      while (isAlive(pid) && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(isAlive(pid), isFalse);
    },
  );

  test(
    'агент, выходящий по EOF, не получает сигналов; повторный close - no-op',
    () async {
      final signalFile = File('${tmp.path}/got_term');
      final readyFile = File('${tmp.path}/ready');
      final transport = StdioAcpTransport(
        StdioAcpTransportConfig(
          command: 'sh',
          args: [
            '-c',
            "trap 'touch \"${signalFile.path}\"' TERM; "
                "echo ok > '${readyFile.path}'; cat > /dev/null",
          ],
        ),
      );
      final events = <AcpTransportEvent>[];
      final subscription = transport.events.listen(events.add);
      addTearDown(subscription.cancel);

      await transport.start();
      await readWhenAppears(readyFile);

      await transport.close(timeout: const Duration(seconds: 2));
      await transport.close(); // повторный вызов ничего не делает

      expect(signalFile.existsSync(), isFalse);
      expect(transport.state, AcpTransportState.closed);
      expect(events.whereType<AcpTransportFailure>(), isEmpty);
    },
  );

  // --- Исправления по ревью, D13 (задача 5.1) ---

  /// Агент, игнорирующий EOF и SIGTERM; `ready` в stderr сообщает, что `trap`
  /// уже установлен (иначе SIGTERM мог бы прийти до него).
  StdioAcpTransport ignoringAgent() => StdioAcpTransport(
    StdioAcpTransportConfig(
      command: 'sh',
      args: ['-c', "trap '' TERM; echo ready >&2; while :; do sleep 1; done"],
    ),
  );

  /// Запускает транспорт и ждёт `ready` в событиях stderr с дедлайном.
  Future<void> startAndWaitReady(StdioAcpTransport transport) async {
    final ready = Completer<void>();
    final subscription = transport.events.listen((event) {
      if (event is AcpTransportDiagnostic &&
          event.message == 'ready' &&
          !ready.isCompleted) {
        ready.complete();
      }
    });
    addTearDown(subscription.cancel);
    await transport.start();
    await ready.future.timeout(const Duration(seconds: 5));
  }

  test('повторный close с меньшим пределом сокращает ожидание EOF и ждёт '
      'идущее закрытие', () async {
    final transport = ignoringAgent();
    await startAndWaitReady(transport);

    final stopwatch = Stopwatch()..start();
    final completions = <String>[];
    final first = transport
        .close(timeout: const Duration(seconds: 5))
        .then((_) => completions.add('first'));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final second = transport
        .close(timeout: const Duration(milliseconds: 200))
        .then((_) => completions.add('second'));

    await Future.wait([first, second]).timeout(const Duration(seconds: 6));
    stopwatch.stop();

    // 300 мс до SIGTERM + 2 с до SIGKILL, а не 5 + 2 с.
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 3)));
    // Второй вызов не возвращается раньше первого (мемоизация).
    expect(completions.first, 'first');
    expect(transport.state, AcpTransportState.closed);

    // Повторный вызов после завершения возвращается сразу.
    final again = Stopwatch()..start();
    await transport.close(timeout: const Duration(seconds: 5));
    expect(again.elapsed, lessThan(const Duration(milliseconds: 200)));
  });

  test('более поздний предел не продлевает идущее закрытие', () async {
    final transport = ignoringAgent();
    await startAndWaitReady(transport);

    final stopwatch = Stopwatch()..start();
    final first = transport.close(timeout: const Duration(milliseconds: 200));
    final second = transport.close(timeout: const Duration(seconds: 10));
    await Future.wait([first, second]).timeout(const Duration(seconds: 4));
    stopwatch.stop();

    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 3)));
    expect(transport.state, AcpTransportState.closed);
  });

  test('close во время start дожидается запуска, процесс завершён, '
      'start бросает closed', () async {
    final pidFile = File('${tmp.path}/pid');
    // Страховка от сирот, если реализация не закроет запущенный процесс.
    addTearDown(() {
      if (pidFile.existsSync()) {
        Process.runSync('kill', ['-9', pidFile.readAsStringSync().trim()]);
      }
    });
    final transport = StdioAcpTransport(
      StdioAcpTransportConfig(
        command: 'sh',
        args: [
          '-c',
          "echo \$\$ > '${pidFile.path}'; trap '' TERM; "
              'while :; do sleep 1; done',
        ],
      ),
    );
    final events = <AcpTransportEvent>[];
    final subscription = transport.events.listen(events.add);
    addTearDown(subscription.cancel);

    // start без await: Process.start в полёте, когда приходит close.
    final started = transport.start();
    final startOutcome = expectLater(
      started,
      throwsA(
        isA<AcpTransportException>().having(
          (e) => e.code,
          'code',
          AcpTransportErrorCode.closed,
        ),
      ),
    );
    await transport
        .close(timeout: const Duration(milliseconds: 200))
        .timeout(const Duration(seconds: 5));
    await startOutcome;

    final pid = await readWhenAppears(pidFile);
    final deadline = DateTime.now().add(const Duration(seconds: 1));
    while (isAlive(pid) && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(isAlive(pid), isFalse);
    expect(
      events.whereType<AcpTransportStateChanged>().map((e) => e.state),
      isNot(contains(AcpTransportState.connected)),
    );
  });

  // --- Завершение дерева агента (change add-client-process-tree-termination,
  // задача 3.1; D3, D5, D8) ---

  /// Pid из таблицы процессов: внук агента не ребёнок теста, `kill -0` на
  /// зомби не годится, поэтому смотрим `ps -A -o pid=` (D11).
  bool inTable(String pid) {
    final out = Process.runSync('ps', ['-A', '-o', 'pid=']).stdout as String;
    return out.split('\n').map((l) => l.trim()).contains(pid);
  }

  /// Ждёт исчезновения pid из таблицы: SIGKILL доставляется асинхронно.
  Future<void> expectDead(String pid) async {
    final deadline = DateTime.now().add(const Duration(seconds: 1));
    while (inTable(pid) && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(inTable(pid), isFalse, reason: 'pid $pid ещё в таблице процессов');
  }

  /// Страховка от сирот: если реализация упадёт, внук не должен пережить тест.
  void killOnTearDown(File pidFile) => addTearDown(() {
    if (pidFile.existsSync()) {
      Process.runSync('kill', ['-9', pidFile.readAsStringSync().trim()]);
    }
  });

  test(
    'внук агента, игнорирующий SIGTERM, завершается вместе с агентом',
    () async {
      final agentPid = File('${tmp.path}/agent_pid');
      final childPid = File('${tmp.path}/child_pid');
      killOnTearDown(agentPid);
      killOnTearDown(childPid);
      final termination = <ProcessTreeTermination>[];
      final transport = StdioAcpTransport(
        StdioAcpTransportConfig(
          command: 'sh',
          args: [
            '-c',
            "trap '' TERM; "
                "sh -c \"trap '' TERM; echo \\\$\\\$ > '${childPid.path}'; "
                'while :; do sleep 1; done" & '
                "echo \$\$ > '${agentPid.path}'; wait",
          ],
        ),
        onTreeTerminated: termination.add,
      );
      await transport.start();
      final agent = await readWhenAppears(agentPid);
      final child = await readWhenAppears(childPid);

      final stopwatch = Stopwatch()..start();
      await transport
          .close(timeout: const Duration(milliseconds: 200))
          .timeout(const Duration(seconds: 4));
      stopwatch.stop();

      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 3)));
      await expectDead(agent);
      await expectDead(child);
      expect(transport.state, AcpTransportState.closed);
      expect(termination, hasLength(1));
      expect(termination.single.descendants, greaterThanOrEqualTo(1));
      expect(termination.single.snapshot, ProcessTreeStatus.ok);
    },
  );

  test('потомок, переживший выход агента по EOF, завершается '
      '(агент сигналов не получает)', () async {
    final childPid = File('${tmp.path}/child_pid');
    final readyFile = File('${tmp.path}/ready');
    killOnTearDown(childPid);
    final termination = <ProcessTreeTermination>[];
    final transport = StdioAcpTransport(
      StdioAcpTransportConfig(
        command: 'sh',
        args: [
          '-c',
          "sh -c \"trap '' TERM; echo \\\$\\\$ > '${childPid.path}'; "
              'while :; do sleep 1; done" >/dev/null 2>&1 & '
              "echo ok > '${readyFile.path}'; cat > /dev/null",
        ],
      ),
      onTreeTerminated: termination.add,
    );
    await transport.start();
    await readWhenAppears(readyFile);
    final child = await readWhenAppears(childPid);

    final stopwatch = Stopwatch()..start();
    await transport
        .close(timeout: const Duration(milliseconds: 500))
        .timeout(const Duration(seconds: 6));
    stopwatch.stop();

    // timeout + 2 с до SIGKILL + бюджет повторного снимка 500 мс.
    expect(stopwatch.elapsed, lessThan(const Duration(milliseconds: 3500)));
    await expectDead(child);
    expect(transport.state, AcpTransportState.closed);
    expect(termination, hasLength(1));
    expect(termination.single.descendants, greaterThanOrEqualTo(1));
    expect(termination.single.killed, greaterThanOrEqualTo(1));
  });

  test(
    'агент без потомков, вышедший по EOF, не вызывает onTreeTerminated',
    () async {
      final termination = <ProcessTreeTermination>[];
      final transport = StdioAcpTransport(
        StdioAcpTransportConfig(
          command: 'sh',
          // exec: у агента нет потомков (иначе `cat` был бы ребёнком sh).
          args: ['-c', 'echo ready >&2; exec cat > /dev/null'],
        ),
        onTreeTerminated: termination.add,
      );
      await startAndWaitReady(transport);

      await transport.close(timeout: const Duration(seconds: 2));

      expect(termination, isEmpty);
      expect(transport.state, AcpTransportState.closed);
    },
  );

  test('снимок до EOF не получен: ps один раз, сигналы агенту, '
      'итог snapshot: failed', () async {
    final agentPid = File('${tmp.path}/agent_pid');
    killOnTearDown(agentPid);
    var psCalls = 0;
    final termination = <ProcessTreeTermination>[];
    final transport = StdioAcpTransport(
      StdioAcpTransportConfig(
        command: 'sh',
        args: [
          '-c',
          "trap '' TERM; echo \$\$ > '${agentPid.path}'; "
              'while :; do sleep 1; done',
        ],
      ),
      onTreeTerminated: termination.add,
      processTree: ProcessTree.withSeams(
        readTable: (limit) async {
          psCalls++;
          throw const ProcessException('ps', [], 'отказ', 1);
        },
      ),
    );
    await transport.start();
    final agent = await readWhenAppears(agentPid);

    final stopwatch = Stopwatch()..start();
    await transport
        .close(timeout: const Duration(milliseconds: 200))
        .timeout(const Duration(seconds: 4));
    stopwatch.stop();

    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 3)));
    expect(psCalls, 1);
    await expectDead(agent);
    expect(termination, hasLength(1));
    expect(termination.single.snapshot, ProcessTreeStatus.failed);
    expect(transport.state, AcpTransportState.closed);
  });

  test('агент вышел сам до close: ps не вызывается, сигналов нет, '
      'отчёта нет (3.2а)', () async {
    var psCalls = 0;
    final signals = <int>[];
    final termination = <ProcessTreeTermination>[];
    final transport = StdioAcpTransport(
      StdioAcpTransportConfig(
        command: 'sh',
        args: ['-c', 'echo ready >&2; exit 0'],
      ),
      onTreeTerminated: termination.add,
      processTree: ProcessTree.withSeams(
        readTable: (limit) async {
          psCalls++;
          throw const ProcessException('ps', [], 'не должен вызываться', 1);
        },
        killPid: (pid, signal) {
          signals.add(pid);
          return true;
        },
      ),
    );
    await transport.start();
    // Даём агенту выйти до закрытия.
    await Future<void>.delayed(const Duration(milliseconds: 500));

    await transport.close(timeout: const Duration(seconds: 2));

    expect(psCalls, 0);
    expect(signals, isEmpty);
    expect(termination, isEmpty);
    expect(transport.state, AcpTransportState.closed);
  });

  test('малый остаток дедлайна: снимок не берётся, terminate читает дерево '
      'сам в бюджете 500 мс', () async {
    final agentPid = File('${tmp.path}/agent_pid');
    killOnTearDown(agentPid);
    final limits = <Duration>[];
    final transport = StdioAcpTransport(
      StdioAcpTransportConfig(
        command: 'sh',
        args: [
          '-c',
          "trap '' TERM; echo \$\$ > '${agentPid.path}'; "
              'while :; do sleep 1; done',
        ],
      ),
      processTree: ProcessTree.withSeams(
        readTable: (limit) async {
          limits.add(limit);
          throw const ProcessException('ps', [], 'отказ', 1);
        },
      ),
    );
    await transport.start();
    final agent = await readWhenAppears(agentPid);

    await transport
        .close(timeout: const Duration(milliseconds: 20))
        .timeout(const Duration(seconds: 4));

    await expectDead(agent);
    expect(limits, isNotEmpty);
    expect(
      limits.every((limit) => limit >= const Duration(milliseconds: 50)),
      isTrue,
      reason: 'снимок с остатком меньше минимума бесполезен: $limits',
    );
  });

  test('исключение onTreeTerminated не мешает закрытию', () async {
    final agentPid = File('${tmp.path}/agent_pid');
    killOnTearDown(agentPid);
    final transport = StdioAcpTransport(
      StdioAcpTransportConfig(
        command: 'sh',
        args: [
          '-c',
          "trap '' TERM; echo \$\$ > '${agentPid.path}'; "
              'while :; do sleep 1; done',
        ],
      ),
      onTreeTerminated: (_) => throw StateError('сбой журнала'),
    );
    final events = <AcpTransportEvent>[];
    final subscription = transport.events.listen(events.add);
    addTearDown(subscription.cancel);
    await transport.start();
    final agent = await readWhenAppears(agentPid);

    await transport
        .close(timeout: const Duration(milliseconds: 200))
        .timeout(const Duration(seconds: 4));

    await expectDead(agent);
    expect(transport.state, AcpTransportState.closed);
    expect(events.whereType<AcpTransportFailure>(), isEmpty);
  });
}

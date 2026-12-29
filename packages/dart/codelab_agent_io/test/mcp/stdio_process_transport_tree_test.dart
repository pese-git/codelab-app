import 'dart:async';
import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:codelab_agent_io/src/mcp/stdio_process_transport.dart'
    show StdioProcessTransport;
import 'package:codelab_process/codelab_process.dart';
import 'package:test/test.dart';

/// Шов `ProcessTree` у stdio-транспорта MCP (agent-mcp-client «stdio-транспорт
/// MCP», сценарий «Сервер не выходит по EOF»; design.md change
/// `add-client-process-tree-termination`, D4, D9).
///
/// Почему: снимок потомков берётся до `stdin.close()`, а завершение дерева
/// получает его как есть. Зависший `ps` не должен выводить закрытие за 10 с, а
/// снимок `failed` не должен вызывать второе чтение таблицы.
///
/// Как использовать: настоящие процессы `/bin/sh` на Dart VM; на Windows
/// пропуск.
void main() {
  final skip = Platform.isWindows ? '/bin/sh недоступен на Windows' : null;

  late Directory tmp;
  late RecordingLogger logger;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('stdio_tree_');
    logger = RecordingLogger();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<StdioProcessTransport> open(ProcessTree tree) async {
    final transport = await StdioProcessTransport.start(
      McpStdioServerConfig(
        name: 'sh',
        command: '/bin/sh',
        args: const ['-c', 'trap "" TERM; while :; do sleep 1; done'],
      ),
      cwd: tmp.resolveSymbolicLinksSync(),
      hostEnvironment: Platform.environment,
      logger: logger,
      processTree: tree,
    );
    addTearDown(() => transport.close().catchError((Object _) {}));
    return transport;
  }

  test(
    'сервер игнорирует EOF и SIGTERM, ps зависает: close() не позже 10 с, '
    'корень убит SIGKILL',
    () async {
      final transport = await open(
        ProcessTree.withSeams(
          readTable: (limit) => Completer<String>().future.timeout(limit),
        ),
      );
      final watch = Stopwatch()..start();

      await transport.close();
      final closed = await transport.done;

      expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
      expect(closed.exitCode, -9);
      expect(logger.eventsOf('mcp.server.tree_walk_failed'), hasLength(1));
    },
    skip: skip,
    timeout: const Timeout(Duration(seconds: 40)),
  );

  test(
    'снимок до EOF failed передаётся в завершение: ps вызван один раз',
    () async {
      var reads = 0;
      final transport = await open(
        ProcessTree.withSeams(
          readTable: (limit) async {
            reads++;
            throw const ProcessException('ps', [], 'unavailable');
          },
        ),
      );

      await transport.close();
      await transport.done;

      expect(reads, 1, reason: 'terminate со снимком failed ps не читает');
      expect(logger.eventsOf('mcp.server.tree_walk_failed'), hasLength(1));
    },
    skip: skip,
    timeout: const Timeout(Duration(seconds: 40)),
  );

  test(
    'корень вышел раньше close(), его pid занят чужим процессом с детьми: '
    'сигналов нет, tree_walk_failed не пишется (задача 5.2а, D7)',
    () async {
      final pidFile = File('${tmp.path}/pid');
      final signals = <(int, ProcessSignal)>[];
      var reads = 0;
      late int rootPid;
      String row(int pid, int ppid) =>
          '${'$pid'.padLeft(8)} ${'$ppid'.padLeft(8)} Mon Jan  2 15:04:05 2026';
      final transport = await StdioProcessTransport.start(
        McpStdioServerConfig(
          name: 'sh',
          command: '/bin/sh',
          args: ['-c', 'echo \$\$ > "${pidFile.path}"; exit 0'],
        ),
        cwd: tmp.resolveSymbolicLinksSync(),
        hostEnvironment: Platform.environment,
        logger: logger,
        processTree: ProcessTree.withSeams(
          // Таблица: pid корня теперь у чужого процесса с двумя детьми.
          readTable: (limit) async {
            reads++;
            return [
              row(1, 0),
              row(rootPid, 1),
              row(rootPid + 1, rootPid),
              row(rootPid + 2, rootPid),
            ].join('\n');
          },
          killPid: (pid, signal) {
            signals.add((pid, signal));
            return true;
          },
          ownPid: 1,
          isWindows: false,
        ),
      );
      addTearDown(() => transport.close().catchError((Object _) {}));
      // Корень вышел сам: ждём конец потока, до close().
      await transport.done;
      rootPid = int.parse(pidFile.readAsStringSync().trim());

      await transport.close();

      expect(signals, isEmpty);
      expect(reads, 0, reason: 'корень вышел: ps не читается');
      expect(logger.eventsOf('mcp.server.tree_walk_failed'), isEmpty);
    },
    skip: skip,
    timeout: const Timeout(Duration(seconds: 40)),
  );
}

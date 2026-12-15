import 'dart:async';
import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:codelab_agent_io/src/mcp/stdio_process_transport.dart'
    show StdioProcessTransport;
import 'package:codelab_process/codelab_process.dart';
import 'package:test/test.dart';

/// stdio-транспорт MCP без `ps` (agent-execution-env «Остановка своего
/// процесса без обхода дерева», сценарий «MCP-сервер без ps»; design.md change
/// `add-background-jobs`, D13.9, мера 3, и D9 `add-agent-mcp-client`).
///
/// Почему: без `ps` из списка абсолютных путей (NixOS) снимок потомков не
/// строится, но закрытие сервера этим не отменяется: сервер обязан получить
/// EOF на stdin, а игнорирующий EOF — `SIGTERM` и `SIGKILL` корню; `close()`
/// не бросает исключение и доходит до `done`.
///
/// Как использовать: путь `ps` подменяется `@visibleForTesting` параметром
/// `StdioProcessTransport.start(processTree: …)`; публичная фабрика и её `open` не
/// меняются. Отдельный файл, а не `stdio_process_transport_test.dart`: тот
/// не зависит от шва. Процессы — настоящие, оболочка `/bin/sh`; на Windows
/// тесты пропускаются.
void main() {
  final skip = Platform.isWindows ? '/bin/sh недоступен на Windows' : null;

  late Directory tmp;
  late RecordingLogger logger;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('stdio_no_ps_');
    logger = RecordingLogger();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<StdioProcessTransport> open(String script) async {
    final transport = await StdioProcessTransport.start(
      McpStdioServerConfig(
        name: 'sh',
        command: '/bin/sh',
        args: ['-c', script],
      ),
      cwd: tmp.resolveSymbolicLinksSync(),
      hostEnvironment: Platform.environment,
      logger: logger,
      processTree: ProcessTree.withSeams(psPaths: const ['/nonexistent/ps']),
    );
    // Страховка: транспорт закрывается и после упавшего теста.
    addTearDown(() => transport.close().catchError((Object _) {}));
    return transport;
  }

  test('сервер читает stdin до EOF и выходит сам: close() без исключения, '
      'код выхода 0 (EOF получен, сигналов не было)', () async {
    final transport = await open('read line; exit 0');
    final watch = Stopwatch()..start();

    await transport.close();
    final closed = await transport.done;

    expect(closed.exitCode, 0);
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
  }, skip: skip);

  test(
    'сервер игнорирует EOF и не игнорирует SIGTERM: корень получает '
    'SIGTERM, close() без исключения',
    () async {
      final transport = await open('while :; do sleep 1; done');
      // `sleep 1` держит оболочку не дольше секунды: её убивает SIGTERM.

      await transport.close();
      final closed = await transport.done;

      expect(closed.exitCode, -15, reason: 'завершён SIGTERM');
    },
    skip: skip,
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test(
    'сервер игнорирует EOF и SIGTERM: корень получает SIGKILL, close() '
    'без исключения и не позже 10 с',
    () async {
      final transport = await open('trap "" TERM; while :; do sleep 1; done');
      final watch = Stopwatch()..start();

      await transport.close();
      final closed = await transport.done;

      expect(closed.exitCode, -9, reason: 'завершён SIGKILL');
      expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
    },
    skip: skip,
    timeout: const Timeout(Duration(seconds: 40)),
  );

  // Лог ошибки снимка дерева (agent-execution-env «MCP-сервер без ps»,
  // D13.9, меры 3 и 6): один раз на закрытие, с именем сервера и без текста
  // ошибки (в нём мог бы оказаться путь `ps`).
  test(
    'сервер игнорирует EOF и SIGTERM: ровно один '
    'mcp.server.tree_walk_failed с server, без текста ошибки',
    () async {
      final transport = await open('trap "" TERM; while :; do sleep 1; done');

      await transport.close();
      await transport.done;

      final events = logger.eventsOf('mcp.server.tree_walk_failed');
      expect(events, hasLength(1), reason: 'три шага закрытия — один лог');
      expect(events.single.level, LogLevel.warning);
      expect(events.single.fields, {'server': 'sh'});
      expect(events.single.error, isNull);
      expect(events.single.stack, isNull);
      expect('${events.single}', isNot(contains('nonexistent')));
    },
    skip: skip,
    timeout: const Timeout(Duration(seconds: 40)),
  );
}

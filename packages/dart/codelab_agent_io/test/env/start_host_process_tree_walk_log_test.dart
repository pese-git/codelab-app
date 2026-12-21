import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:codelab_process/codelab_process.dart';
import 'package:test/test.dart';

import '../support/tool_scripts.dart';

/// Лог ошибки снимка дерева у `HostProcess.kill` (change
/// `show-embedded-exec-output`, D14 и «Риски»; блокер включения флага).
///
/// Почему: без `ps` остановка корня по handle работает, но потомки не
/// обойдены. Раньше событие откладывалось; теперь раннер хоста пишет то же
/// `exec.tree_walk_failed`, что `LocalExecutionEnv`: без полей, текста ошибки
/// и стека (там мог бы оказаться путь `ps`).
///
/// Как использовать: настоящий процесс на Dart VM; на Windows пропуск
/// (дерево снимает `taskkill /T`).
void main() {
  final skip = Platform.isWindows ? 'sh и ps недоступны на Windows' : null;

  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('host_walk_log_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('kill() без ps: корень остановлен, kill не бросает, лог '
      'exec.tree_walk_failed без полей и текста ошибки', () async {
    final logger = RecordingLogger();
    final process = await startHostProcess(
      command: 'sh',
      args: const ['-c', 'trap "" TERM; exec sleep 30'],
      cwd: tmp.path,
      hostPaths: localHostPaths,
      environment: Platform.environment,
      logger: logger,
      processTree: ProcessTree.withSeams(psPaths: const ['/nonexistent/ps']),
    );
    final pid = process.pid;
    addTearDown(() => Process.killPid(pid, ProcessSignal.sigkill));
    process.stdout.listen((_) {});
    process.stderr.listen((_) {});

    await process.kill();

    expect(await waitUntilGone(pid), isTrue, reason: 'корень остановлен');
    final events = logger.eventsOf('exec.tree_walk_failed');
    expect(events, hasLength(1));
    expect(events.single.level, LogLevel.warning);
    expect(events.single.fields, isEmpty);
    expect(events.single.error, isNull);
    expect(events.single.stack, isNull);
    expect('${events.single}', isNot(contains('nonexistent')));
  }, skip: skip);

  test('повторный kill() не пишет событие второй раз', () async {
    final logger = RecordingLogger();
    final process = await startHostProcess(
      command: 'sleep',
      args: const ['30'],
      cwd: tmp.path,
      hostPaths: localHostPaths,
      environment: Platform.environment,
      logger: logger,
      processTree: ProcessTree.withSeams(psPaths: const ['/nonexistent/ps']),
    );
    process.stdout.listen((_) {});
    process.stderr.listen((_) {});
    await process.kill();
    await process.kill();
    expect(logger.eventsOf('exec.tree_walk_failed'), hasLength(1));
  }, skip: skip);
}

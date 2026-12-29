import 'package:codelab_agent_core/codelab_agent_core.dart'
    show HostPaths, Logger;
import 'package:codelab_agent_io/codelab_agent_io.dart';

import '../embedded_process_launcher.dart';

/// Запуск процессов хоста по правилам агента (design.md change
/// `show-embedded-exec-output`, D4, D5).
///
/// Почему: клиентский раннер терминалов не может сам запускать процесс —
/// он унаследовал бы окружение приложения (ENV-6) и не остановил бы дерево
/// (ENV-5). Запуск делает `startHostProcess` из `codelab_agent_io` — общий код
/// с `LocalExecutionEnv`.
///
/// Стиль путей: [hostPaths] необязателен, по умолчанию — `localHostPaths`
/// (`hostPaths ?? localHostPaths`), как у `localEmbeddedAgentOpener`. Почему:
/// на хосте один стиль путей (`unify-host-paths` D7), его выбирает мост, а
/// клиент не видит `codelab_setup/io.dart` и не должен угадывать ОС
/// (`show-embedded-exec-output` D4 «`hostPaths` по умолчанию»). Рабочий код
/// стиль не задаёт; параметр — шов тестов.
///
/// Как использовать: composition root клиента берёт те же [environment], что
/// передал `localEmbeddedAgentOpener`, и адаптирует результат к своему раннеру.
/// [logger] — логгер хоста: при остановке дерева без `ps` пишется
/// `exec.tree_walk_failed` (без полей); `null` — событие не пишется, поэтому
/// composition root СЛЕДУЕТ передавать тот же логгер, что открывателю агента.
/// Импорт `io.dart` разрешён только composition root и тестам.
EmbeddedProcessLauncher hostProcessLauncher({
  required Map<String, String> environment,
  HostPaths? hostPaths,
  Logger? logger,
}) => _HostProcessLauncher(environment, hostPaths ?? localHostPaths, logger);

final class _HostProcessLauncher implements EmbeddedProcessLauncher {
  _HostProcessLauncher(this._environment, this._hostPaths, this._logger);

  final Logger? _logger;
  final Map<String, String> _environment;
  final HostPaths _hostPaths;

  @override
  Future<EmbeddedProcess> start({
    required String command,
    List<String> args = const [],
    Map<String, String> env = const {},
    required String cwd,
  }) async => _Process(
    await startHostProcess(
      command: command,
      args: args,
      env: env,
      cwd: cwd,
      hostPaths: _hostPaths,
      environment: _environment,
      logger: _logger,
    ),
  );
}

final class _Process implements EmbeddedProcess {
  _Process(this._process);

  final HostProcess _process;

  @override
  int get pid => _process.pid;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Stream<List<int>> get stderr => _process.stderr;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  Future<void> kill() => _process.kill();
}

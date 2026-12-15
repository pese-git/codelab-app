import 'package:codelab_agent_core/codelab_agent_core.dart' show HostPaths;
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
/// Как использовать: composition root клиента берёт те же [environment] и
/// [hostPaths], что передал `localEmbeddedAgentOpener` (один стиль путей на
/// хост, `unify-host-paths` D7), и адаптирует результат к своему раннеру.
/// Импорт `io.dart` разрешён только composition root и тестам.
EmbeddedProcessLauncher hostProcessLauncher({
  required Map<String, String> environment,
  required HostPaths hostPaths,
}) => _HostProcessLauncher(environment, hostPaths);

final class _HostProcessLauncher implements EmbeddedProcessLauncher {
  _HostProcessLauncher(this._environment, this._hostPaths);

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

import 'dart:async';
import 'dart:io' as io;

import 'package:codelab_agent_core/codelab_agent_core.dart'
    show Err, HostPaths, LogLevel, Logger, Ok;
import 'package:codelab_process/codelab_process.dart';
import 'package:meta/meta.dart';

import 'child_process.dart';

/// Процесс, запущенный хостом по запросу клиента (`terminal/create`).
///
/// Почему: встроенный агент отдаёт клиенту запуск команд, но правила
/// окружения (ENV-6) и остановки дерева (ENV-5) принадлежат стороне агента.
/// Тип — тонкая обёртка над `dart:io` `Process`, пригодная для передачи через
/// мост `codelab_embedded` (design.md change `show-embedded-exec-output`, D4).
///
/// Как использовать: читать [stdout] и [stderr] (однократно, одноподписочные
/// потоки), ждать [exitCode]; [kill] останавливает дерево и идемпотентен.
final class HostProcess {
  HostProcess._(this._process, this._logger, this._tree);

  final io.Process _process;
  final Logger? _logger;

  /// Завершение дерева (`codelab_process`); шов тестов «без ps» — как у
  /// `LocalExecutionEnv`.
  final ProcessTree _tree;
  Future<void>? _killing;

  /// Стандартный вывод процесса.
  Stream<List<int>> get stdout => _process.stdout;

  /// Поток ошибок процесса.
  Stream<List<int>> get stderr => _process.stderr;

  /// Сырой код выхода `Process.exitCode` без перевода (D4, «Форма выхода»).
  ///
  /// Почему сырой: единое правило толкования кода — у клиента
  /// (`terminalStateFromExitCode`); второе правило здесь расходилось бы с ним
  /// в именах сигналов и на Windows, где отрицательный код — NTSTATUS, а не
  /// сигнал. Как использовать: толкует код только клиент; агент его не
  /// интерпретирует.
  Future<int> get exitCode => _process.exitCode;

  /// Идентификатор процесса ОС.
  int get pid => _process.pid;

  /// Останавливает дерево процессов: SIGTERM, общий срок 2 с, затем SIGKILL
  /// (ENV-5; design.md change `add-client-process-tree-termination`, D9).
  ///
  /// Ошибка снимка дерева (нет `ps`, предел 500 мс) не пробрасывается: корень
  /// остановлен по handle, а вызывающему (раннеру клиента) нечем её
  /// обработать; она пишется в логгер хоста событием `exec.tree_walk_failed`
  /// без полей и текста ошибки (в них мог бы оказаться путь `ps`) — как у
  /// `LocalExecutionEnv` (D9 add-background-jobs; show-embedded-exec-output,
  /// D14). Время — не больше ~2,5 с.
  Future<void> kill() => _killing ??= () async {
    final termination = await _tree.terminate(_process);
    if (termination.snapshot == ProcessTreeStatus.failed) {
      _logger?.log(LogLevel.warning, 'exec.tree_walk_failed');
    }
  }();
}

/// Запускает процесс по форме `terminal/create`: [command] и [args] без
/// оболочки сверху, окружение — allowlist [environment] плюс [env] (ENV-6),
/// закрытый `stdin`.
///
/// Почему: код окружения и остановки дерева общий с `LocalExecutionEnv`
/// (`child_process.dart`, `ProcessTree.terminate`); запуск через `spawn` обернул бы
/// команду в оболочку второй раз и изменил бы экранирование (D4).
///
/// Для чего: основа `hostProcessLauncher` моста `codelab_embedded`. Своей
/// проверки containment нет: [cwd] уже проверил клиент, а до него —
/// `BoundedEnv` ядра.
///
/// Как использовать: [cwd] — путь ОС в проводной форме `terminal/create`
/// (`C:\proj`, не путь ядра `/c/proj`), см. [hostWorkingDirectory];
/// [environment] — окружение процесса агента (хост передаёт то же, что
/// `LocalExecutionEnv`). Ошибки запуска (каталога нет, команда не найдена) —
/// `ProcessException`.
///
/// [logger] — логгер хоста для `exec.tree_walk_failed` при остановке без
/// снимка дерева; `null` — событие не пишется. [processTree] — шов тестов.
Future<HostProcess> startHostProcess({
  required String command,
  List<String> args = const [],
  Map<String, String> env = const {},
  required String cwd,
  required HostPaths hostPaths,
  required Map<String, String> environment,
  Logger? logger,
  @visibleForTesting ProcessTree processTree = const ProcessTree(),
}) async {
  final dir = hostWorkingDirectory(cwd, hostPaths);
  if (dir == null || !await io.Directory(dir).exists()) {
    throw io.ProcessException(
      command,
      args,
      'working directory is not available',
    );
  }
  final process = await startChildProcess(
    command,
    args,
    dir: dir,
    environment: childEnvironment(environment, env),
  );
  return HostProcess._(process, logger, processTree);
}

/// Каталог запуска по `cwd` запроса `terminal/create` или `null`, если путь
/// непредставим (fail-closed).
///
/// Почему: `cwd` в `terminal/create` — путь ОС (`C:\proj`), который сервер
/// получил из пути ядра, а клиент проверил на containment. Прежняя редакция
/// переводила его только `toHost`, то есть ждала путь ядра, и на Windows
/// отклоняла бы любой `cwd` клиента (design.md change
/// `show-embedded-exec-output`, D4, D13).
///
/// Для чего: проверка формы, не containment: `hostPaths.toCore` отказывает на
/// относительном пути, UNC, устройстве и недопустимом сегменте, `toHost`
/// возвращает нормализованный каталог. На POSIX обе формы совпадают.
///
/// Как использовать: [startHostProcess] бросает `ProcessException` на `null`
/// до запуска процесса.
String? hostWorkingDirectory(String cwd, HostPaths hostPaths) {
  return switch (hostPaths.toCore(cwd)) {
    Ok(:final value) => hostPaths.toHost(value),
    Err() => null,
  };
}

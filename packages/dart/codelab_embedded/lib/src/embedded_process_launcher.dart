/// Запуск процессов хоста для клиента встроенного агента (design.md change
/// `show-embedded-exec-output`, D4, D5).
///
/// Почему интерфейс в основном бареле: клиентам запрещено импортировать
/// `package:codelab_agent_*`, а правила окружения (ENV-6) и остановки дерева
/// (ENV-5) принадлежат стороне агента. Мост отдаёт клиенту только чистый
/// интерфейс без `dart:io` (барель web-безопасен); реализация —
/// `hostProcessLauncher` в `io.dart`.
///
/// Для чего: composition root клиента адаптирует [EmbeddedProcess] к своему
/// раннеру терминалов, и `terminal/create` встроенного агента запускает
/// процесс по правилам агента.
///
/// Как использовать: `start` — форма `terminal/create` (`command` + `args`,
/// без оболочки сверху); [cwd] — путь ОС в проводной форме `terminal/create`, уже проверенный
/// клиентом на containment (D4).
abstract interface class EmbeddedProcessLauncher {
  /// Запускает [command] с [args] в [cwd]; [env] — явные переменные запроса.
  /// Окружение процесса агента не наследуется (ENV-6). Ошибка запуска —
  /// исключение (раннер клиента переводит его в ошибку `terminal/create`).
  Future<EmbeddedProcess> start({
    required String command,
    List<String> args = const [],
    Map<String, String> env = const {},
    required String cwd,
  });
}

/// Запущенный процесс хоста.
///
/// Почему: клиенту нужен процесс без типов `dart:io` (основной барель
/// web-безопасен) и без второго правила толкования кода выхода.
///
/// Для чего: адаптер composition root превращает его в `TerminalProcessIo`
/// раннера клиента (`exit => process.exitCode`).
///
/// Как использовать: читать [stdout] и [stderr] один раз, ждать [exitCode];
/// [kill] останавливает дерево (SIGTERM, затем SIGKILL, ENV-5) и идемпотентен.
abstract interface class EmbeddedProcess {
  /// Идентификатор процесса ОС.
  int get pid;

  /// Стандартный вывод процесса (одноподписочный поток).
  Stream<List<int>> get stdout;

  /// Поток ошибок процесса (одноподписочный поток).
  Stream<List<int>> get stderr;

  /// Сырой код выхода `Process.exitCode` без перевода (design.md D4, «Форма
  /// выхода»): на POSIX отрицательный — номер сигнала, на Windows — NTSTATUS.
  /// Толкует его только клиент (`terminalStateFromExitCode`): агент и клиент —
  /// один процесс, ОС одна.
  Future<int> get exitCode;

  /// Останавливает дерево процессов (ENV-5); срок `Future` — D14.
  Future<void> kill();
}

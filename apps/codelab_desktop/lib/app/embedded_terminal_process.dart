import 'package:codelab_client_io/codelab_client_io.dart'
    show TerminalProcessIo;
import 'package:codelab_embedded/codelab_embedded.dart' show EmbeddedProcess;

/// Адаптирует процесс хоста моста к процессу раннера терминалов клиента.
///
/// Почему отдельный адаптер: `IoTerminalProcessRunner` (буфер вывода, обрезка
/// по границе UTF-8, толкование кода выхода) принимает `TerminalProcessIo`, а
/// мост отдаёт `EmbeddedProcess` без типов `dart:io` (design.md change
/// `show-embedded-exec-output`, D4, D7). Раннер приложения не меняется.
///
/// Для чего: единственное место перевода одного интерфейса в другой.
/// `exit => process.exitCode` — сырой код без перевода: правило «код выхода →
/// `exitCode`/`signal` ACP» одно, `terminalStateFromExitCode` в раннере
/// клиента (D4, «Форма выхода»). Второе толкование здесь расходилось бы с ним.
///
/// Как использовать: `EmbeddedTransportResolver` передаёт результат раннеру
/// `IoTerminalProcessRunner(start: …)` на каждый запуск процесса.
TerminalProcessIo embeddedTerminalProcessIo(EmbeddedProcess process) =>
    _EmbeddedTerminalProcessIo(process);

final class _EmbeddedTerminalProcessIo implements TerminalProcessIo {
  _EmbeddedTerminalProcessIo(this._process);

  final EmbeddedProcess _process;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Stream<List<int>> get stderr => _process.stderr;

  @override
  Future<int> get exit => _process.exitCode;

  /// Остановку дерева (SIGTERM, затем SIGKILL, ENV-5) делает хост моста;
  /// срок — D14.
  @override
  Future<void> kill() => _process.kill();
}

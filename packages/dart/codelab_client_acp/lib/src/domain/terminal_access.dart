import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

part 'terminal_access.freezed.dart';

/// Конечный автомат жизненного цикла terminal-процесса.
///
/// Намеренно два состояния, а не независимые булевы `killed`/`released`
/// (`AGENTS.md` §8): `kill()` переводит `running` в `exited` (с тем же видом
/// статуса, что и естественный выход); `released` — не состояние: после
/// release [TerminalId] вообще удаляется из реестра сессии, и держать флаг
/// «released» не в чем (`add-acp-terminal-client-support/design.md`, Decision 3).
@freezed
sealed class TerminalProcessState with _$TerminalProcessState {
  const factory TerminalProcessState.running() = TerminalProcessRunning;

  /// Процесс вышел.
  ///
  /// Почему поля такие: в схеме ACP `TerminalExitStatus.exitCode` — `null`
  /// либо число `>= 0`. При выходе по сигналу [exitCode] — `null` (не
  /// отрицательный номер сигнала ОС), а [signal] содержит имя (`SIGTERM`) или
  /// `SIG<n>` для непортируемых номеров; при обычном выходе [signal] — `null`.
  /// Адаптер обязан выдерживать этот инвариант (D14 change
  /// `add-client-process-shutdown-on-exit`): ядро клиента поля не правит.
  const factory TerminalProcessState.exited({int? exitCode, String? signal}) =
      TerminalProcessExited;
}

/// Client-side port for starting and controlling a non-interactive process,
/// backing ACP `terminal/*`. Implemented by an infrastructure adapter
/// (`apps/codelab_desktop/lib/core/platform/`) — this package stays free of
/// `dart:io`, same reasoning as `TextFileReader`/`TextFileWriter` in
/// `fs_access.dart`.
abstract interface class TerminalProcessRunner {
  Future<TerminalProcessHandle> start({
    required String command,
    required List<String> args,
    required Map<String, String> env,
    required String cwd,
    int? outputByteLimit,
  });
}

/// A single process started via [TerminalProcessRunner.start] — the
/// application layer holds one of these per [TerminalId] in its
/// session-scoped registry until `terminal/release`.
abstract interface class TerminalProcessHandle {
  /// Currently accumulated combined stdout+stderr, already truncated to
  /// `outputByteLimit` (if any) by the adapter (design.md, Decision 4).
  String get output;

  /// Whether [output] has been truncated to fit `outputByteLimit`.
  bool get truncated;

  /// Последние не более [maxBytes] байт текущего буфера вывода, декодированные
  /// в текст, и признак того, что начало буфера в результат не вошло.
  ///
  /// Почему: снимок вывода для отображения читается на каждое окно склейки
  /// (D5 change `show-terminal-output-in-tool-call`); при агенте без
  /// `outputByteLimit` (ACP это допускает) и непрерывном выводе чтение полного
  /// [output] — копия и декодирование всего буфера, O(N) в изоляте UI каждые
  /// 100 мс (замечание ревью, пересмотр Q4, D3).
  ///
  /// Для чего: ядро клиента строит снимок из хвоста ограниченного размера
  /// (`terminalOutputReadLimit`), а полный [output] остаётся для
  /// `terminal/output`. `cut` — «начало текущего буфера не вошло в [text]»;
  /// это не [truncated] (тот говорит об обрезке по `outputByteLimit`).
  ///
  /// Как использовать: [maxBytes] — предел в байтах UTF-8, `maxBytes < 1`
  /// даёт [ArgumentError]. Начало хвоста выровнено вперёд до границы символа
  /// UTF-8, поэтому [text] не длиннее [maxBytes] байт и не начинается с
  /// U+FFFD; буфер не длиннее [maxBytes] даёт тот же текст, что [output], и
  /// `cut: false`. Метод не меняет буфер, [output] и [truncated]. Реализация
  /// читает хвост за время, пропорциональное [maxBytes], а не размеру буфера.
  ({String text, bool cut}) outputTail(int maxBytes);

  /// Вывод процесса с байтовой позиции [offset]: не больше [maxBytes] байт
  /// целых символов, позиции начала и конца чтения и полный объём вывода.
  ///
  /// Почему: поток `_codelab/terminal/output` (change
  /// `stream-background-job-output`, D4) читает приращения вывода с курсора,
  /// а не держит вторую копию вывода рядом с буфером адаптера.
  ///
  /// Контракт (spec `acp-terminal-client` «Чтение вывода terminal-процесса с
  /// позиции»): все позиции — байты UTF-8 **нормализованного** вывода
  /// (требование «Нормализация вывода terminal-процесса в UTF-8», D4
  /// «Позиции — байты нормализованного вывода»). `total` — полный объём
  /// вывода без учёта усечения `outputByteLimit`; `from` — [offset], если
  /// байт ещё в буфере, иначе позиция начала буфера, выровненная вперёд до
  /// границы символа; `text` — целые символы с `from`, не больше [maxBytes]
  /// байт; `to` — позиция конца прочитанного: `to == from +
  /// utf8.encode(text).length` и `to <= total`. Метод не меняет буфер,
  /// [output], [outputTail] и [truncated]; `offset < 0` или `maxBytes < 1` —
  /// [ArgumentError]. Реализация читает за время, пропорциональное
  /// [maxBytes].
  ({int from, int to, String text, int total}) outputSince(
    int offset,
    int maxBytes,
  );

  /// The process's current state — `running`, or `exited` with whatever
  /// exit code/signal the OS reported (including after a [kill]).
  TerminalProcessState get state;

  /// Resolves once the process exits — immediately if it already has.
  Future<TerminalProcessState> waitForExit();

  /// Сигнал «вывод дописан или процесс вышел» — без данных.
  ///
  /// Почему: ядру клиента нужно показывать вывод терминала вживую, а опрос
  /// `output` по таймеру тратит ресурсы и запаздывает; адаптер знает момент
  /// изменения точнее (D3 change `show-terminal-output-in-tool-call`).
  ///
  /// Для чего: подписчик по сигналу читает [outputTail], [truncated] и [state]
  /// того же объекта (полный [output] — только для `terminal/output`, D3),
  /// поэтому логика обрезки остаётся у адаптера, а у ядра один источник
  /// правды. Склейку частых сигналов делает ядро (D5), не адаптер.
  ///
  /// Как использовать: поток broadcast. Сигнал даётся на каждую порцию
  /// stdout/stderr и на выход процесса. Поток закрывается только после выхода
  /// и дочитывания вывода: к последнему сигналу [state] уже `exited`, а
  /// подписка после закрытия сразу получает `done` без сигналов.
  Stream<void> get changes;

  /// Завершает процесс: `SIGTERM`, а если он не вышел — принудительно
  /// (`SIGKILL`).
  ///
  /// Срок `Future` задаёт запуск (D14 change `show-embedded-exec-output`):
  /// запуск по умолчанию (`Process.start`) — не позже ~2 с после вызова, только
  /// корень (D4 change `add-client-process-shutdown-on-exit`); раннер хоста
  /// моста останавливает дерево процессов агента — обычно ~2 с, при зависшей
  /// утилите снимка дерева до ~6 с. Change
  /// `add-client-process-tree-termination` сводит оба срока к «не позже ~3 с».
  /// Срок не обрезается по таймеру: обрезка оставила бы остановку дерева без
  /// владельца (§12). Требование — spec `acp-terminal-client` «Принудительное
  /// завершение terminal-процесса».
  ///
  /// Почему так: процесс, игнорирующий `SIGTERM`, иначе пережил бы и
  /// `terminal/kill`, и выход из приложения. Для вышедшего процесса — no-op:
  /// это атомарность, нужная `terminal/kill` при естественном завершении
  /// (design.md, Risks). Параллельные вызовы делят одно завершение. Ядро
  /// клиента вызывает `kill` из `terminal/kill`, `terminal/release`, разрыва
  /// соединения и `dispose`; сбой адаптера изолируется вызывающим.
  Future<void> kill();
}

sealed class TerminalAccessFailure implements Exception {
  const TerminalAccessFailure();
}

/// The requested `terminalId` does not exist in the session's registry —
/// never created, or already released via `terminal/release`. Both cases
/// produce the same "unknown terminal" outcome: release makes the id
/// invalid for all later `terminal/*` calls exactly as if it never existed.
final class UnknownTerminalFailure extends TerminalAccessFailure {
  const UnknownTerminalFailure(this.terminalId);

  final TerminalId terminalId;

  @override
  String toString() => 'Unknown terminal "${terminalId.value}".';
}

/// The OS failed to start the requested command (not found, not
/// executable, ...) — surfaced by a [TerminalProcessRunner] implementation.
final class TerminalStartFailure extends TerminalAccessFailure {
  const TerminalStartFailure(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

/// Чей раннер исполняет `terminal/*` соединения.
///
/// Почему закрытая иерархия, а не пара «`TerminalProcessRunner?` + `bool`»:
/// пара допускала невозможное состояние «раннер задан и терминалов нет»
/// (`AGENTS.md` §8), а одного `null` мало — «раннер приложения» и «без
/// терминалов» разные решения (D6 change `show-embedded-exec-output`).
///
/// Для чего: единственный параметр `terminal` в `connect` и `ReconnectCommand`;
/// выбор действует на время одного поколения соединения. `clientCapabilities.
/// terminal` в `initialize` равно «у выбора есть раннер».
///
/// Как использовать: хост или `ClientWorkspace` передаёт выбор в `connect` /
/// `ReconnectCommand`; по умолчанию — [ApplicationTerminalRunner]. Разбор —
/// только исчерпывающим `switch`.
sealed class TerminalRunnerChoice {
  const TerminalRunnerChoice();
}

/// Раннер конструктора `AcpClientApplication` (по умолчанию, как до change
/// `show-embedded-exec-output`); если его нет, терминалов у соединения нет.
final class ApplicationTerminalRunner extends TerminalRunnerChoice {
  const ApplicationTerminalRunner();
}

/// Свой раннер соединения: заменяет раннер конструктора на поколение (D6).
///
/// Для чего: встроенный агент исполняет `terminal/create` раннером моста с
/// окружением агента, а не раннером приложения (ENV-6).
final class ConnectionTerminalRunner extends TerminalRunnerChoice {
  const ConnectionTerminalRunner(this.runner);

  /// Раннер, живущий ровно поколение соединения.
  final TerminalProcessRunner runner;
}

/// Соединение без терминалов: `clientCapabilities.terminal: false`, даже если
/// раннер конструктора есть (встроенный профиль без раннера моста, D6).
final class NoTerminalRunner extends TerminalRunnerChoice {
  const NoTerminalRunner();
}

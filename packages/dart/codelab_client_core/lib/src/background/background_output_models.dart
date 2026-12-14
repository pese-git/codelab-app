/// Откуда клиент берёт вывод фоновой задачи вызова `exec`.
///
/// Почему: у вывода два владельца процесса (design.md change
/// `stream-background-job-output`, D13, D17): агент стримит вывод своего
/// процесса (модель B), а терминал клиента показывает свой вывод сам
/// (модель A). UI не должен угадывать это по кадрам, поэтому выбор делает
/// ядро клиента.
///
/// Для чего: поле `BackgroundOutputView.source`; закрытая иерархия вместо
/// строки-тега (`AGENTS.md` §8).
sealed class BackgroundOutputSource {
  const BackgroundOutputSource();
}

/// Поток агента `_codelab/background/output|exit` по [jobId] (`kind: local`).
final class AgentStreamSource extends BackgroundOutputSource {
  const AgentStreamSource(this.jobId);

  final String jobId;

  @override
  bool operator ==(Object other) =>
      other is AgentStreamSource && other.jobId == jobId;

  @override
  int get hashCode => Object.hash(AgentStreamSource, jobId);

  @override
  String toString() => 'AgentStreamSource($jobId)';
}

/// Свой терминал клиента `terminalId` (блок `terminal` в `content` вызова).
///
/// Вывод этого источника читает порт терминала клиента (итерация 2 change,
/// модель A); до неё текст представления пуст.
final class ClientTerminalSource extends BackgroundOutputSource {
  const ClientTerminalSource(this.terminalId);

  final String terminalId;

  @override
  bool operator ==(Object other) =>
      other is ClientTerminalSource && other.terminalId == terminalId;

  @override
  int get hashCode => Object.hash(ClientTerminalSource, terminalId);

  @override
  String toString() => 'ClientTerminalSource($terminalId)';
}

/// Элемент представления вывода: текст или пропуск.
///
/// Почему закрытая иерархия: пометку «вывод пропущен» локализует UI, поэтому
/// ядро отдаёт типизированный элемент, а не готовую строку (D17).
sealed class BackgroundOutputSegment {
  const BackgroundOutputSegment();
}

/// Простой текст вывода, уже очищенный от управляющих символов (D18).
final class BackgroundTextSegment extends BackgroundOutputSegment {
  const BackgroundTextSegment(this.text);

  final String text;

  @override
  bool operator ==(Object other) =>
      other is BackgroundTextSegment && other.text == text;

  @override
  int get hashCode => Object.hash(BackgroundTextSegment, text);
}

/// Вывод в этом месте пропущен: агент вытеснил его из кольца, уведомление
/// потеряно либо буфер клиента отрезал начало (D17).
final class BackgroundGapSegment extends BackgroundOutputSegment {
  const BackgroundGapSegment();

  @override
  bool operator ==(Object other) => other is BackgroundGapSegment;

  @override
  int get hashCode => (BackgroundGapSegment).hashCode;
}

/// Итог фоновой задачи.
///
/// [state] — строка агента как есть (`exited`, `killed`, `timed_out`, ...);
/// неизвестное значение UI показывает как «завершено» (forward
/// compatibility, D18).
final class BackgroundExitView {
  const BackgroundExitView({
    required this.state,
    this.exitCode,
    this.signal,
    this.killedBy,
  });

  final String state;
  final int? exitCode;
  final String? signal;

  /// Кто остановил задачу (`user`, `model`, ...), если агент сообщил.
  final String? killedBy;

  @override
  bool operator ==(Object other) =>
      other is BackgroundExitView &&
      other.state == state &&
      other.exitCode == exitCode &&
      other.signal == signal &&
      other.killedBy == killedBy;

  @override
  int get hashCode => Object.hash(state, exitCode, signal, killedBy);

  @override
  String toString() => 'BackgroundExitView($state, code: $exitCode)';
}

/// Представление вывода фоновой задачи вызова `exec` для UI.
///
/// Почему: UI и CLI показывают вывод одинаково и не разбирают кадры
/// расширения (`AGENTS.md` §7, D17); буфер, идемпотентность по `offset` и
/// очистка текста — в ядре клиента.
///
/// Для чего: значение в `SessionView.backgroundOutputs` по `toolCallId`
/// вызова, запустившего задачу. Карточка вызова показывает [segments]
/// (или [text]), [exit] и кнопку «Остановить» при [canStop].
///
/// Как использовать: читать, не изменять. Вывод показывается без
/// маскирования секретов (решение Q13), как в обычном терминале; в [text]
/// нет управляющих символов, кроме `\n` и `\t` (D18).
final class BackgroundOutputView {
  BackgroundOutputView({
    required this.source,
    required List<BackgroundOutputSegment> segments,
    this.exit,
    this.canStop = false,
  }) : segments = List.unmodifiable(segments);

  /// Откуда приходит вывод.
  final BackgroundOutputSource source;

  /// Текст и пропуски по порядку; соседние текстовые сегменты — деталь
  /// разбиения по уведомлениям.
  final List<BackgroundOutputSegment> segments;

  /// Итог; `null` — задача работает.
  final BackgroundExitView? exit;

  /// Доступна ли остановка через `SessionHandle.stopBackgroundJob`: вызов
  /// несёт метку `_meta.codelab.background`, расширение согласовано,
  /// задача не завершена (D13, D17).
  final bool canStop;

  /// Склейка текстовых сегментов (без отметок о пропусках).
  late final String text = segments
      .whereType<BackgroundTextSegment>()
      .map((segment) => segment.text)
      .join();

  /// Задача завершена.
  bool get isFinished => exit != null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BackgroundOutputView &&
          other.source == source &&
          other.exit == exit &&
          other.canStop == canStop &&
          _sameSegments(other.segments, segments);

  @override
  int get hashCode =>
      Object.hash(source, exit, canStop, Object.hashAll(segments));

  static bool _sameSegments(
    List<BackgroundOutputSegment> a,
    List<BackgroundOutputSegment> b,
  ) {
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }
}

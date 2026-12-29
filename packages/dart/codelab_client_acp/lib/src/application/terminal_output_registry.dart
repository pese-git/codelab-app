import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';

import '../domain/domain_models.dart';
import '../domain/logger.dart';
import '../domain/terminal_access.dart';
import '../domain/terminal_output.dart';
import '../infrastructure/structured_log_logger.dart';

/// Снимки вывода терминалов и потоки `_codelab/terminal/output|exit`.
///
/// Почему: у вывода своё состояние — записи, окна склейки, курсоры и таймеры
/// потоков, — и свои правила жизни: снимок переживает `terminal/release`, а
/// поток закрывается вместе с соединением (changes
/// `show-terminal-output-in-tool-call`, D1–D6, и
/// `stream-background-job-output`, D4). Внутри `AcpClientApplication` эти
/// правила терялись среди обработчиков протокола.
///
/// Для чего: единственный владелец снимков и подписок на
/// [TerminalProcessHandle.changes]. Снимки и поток живут в одном классе,
/// потому что у них общий сигнал процесса и общая проверка владельца.
/// Процессы реестр не запускает и не завершает, транспорта и сессий не знает:
/// публикация и отправка приходят функциями.
///
/// Как использовать: создаёт и держит `AcpClientApplication`. Порядок для
/// терминала — [register], затем [startStream] после передачи ответа
/// `terminal/create` транспорту, [bind] на живой кадр, [markReleased] на
/// `terminal/release`. При обрыве — [stopStreams]; при новом соединении,
/// отключении рабочего пространства и `dispose` — [reset]. Класс внутренний,
/// баррель пакета его не экспортирует.
final class TerminalOutputRegistry {
  TerminalOutputRegistry({
    required Logger logger,
    required int Function() generation,
    required bool Function() isDisposed,
    required void Function(SessionId sessionId) publishSession,
    required void Function(String method, Map<String, Object?> params)
    sendNotification,
    required Duration publishInterval,
    required Timer Function(Duration interval, void Function() callback)
    streamTimer,
  }) : _logger = logger,
       _generation = generation,
       _isDisposed = isDisposed,
       _publishSession = publishSession,
       _sendNotification = sendNotification,
       _publishInterval = publishInterval,
       _streamTimer = streamTimer;

  /// Окно объединения уведомлений `_codelab/terminal/output` одного терминала
  /// (D4 change `stream-background-job-output`).
  static const streamInterval = Duration(milliseconds: 50);

  /// Предел `text` одного уведомления потока и одного чтения `outputSince`:
  /// 64 КиБ (D4).
  static const streamMaxBytes = 65536;

  /// Предел снимков освобождённых терминалов на сессию (D6).
  static const maxReleased = 32;

  final Logger _logger;

  /// Текущее поколение соединения: поток прежнего поколения молчит, а записи
  /// журнала несут номер на момент события.
  final int Function() _generation;

  /// Ядро клиента закрыто: поздние сигналы процессов отбрасываются.
  final bool Function() _isDisposed;

  /// Публикует сессию; владелец сессий берёт снимки из [snapshotsOf].
  final void Function(SessionId sessionId) _publishSession;

  /// Отправляет уведомление агенту. Сбой отправки обрабатывает владелец
  /// транспорта: исключение сюда не приходит.
  final void Function(String method, Map<String, Object?> params)
  _sendNotification;

  /// Окно склейки публикаций на сессию (D5).
  final Duration _publishInterval;

  /// Фабрика таймера окна потока (D4); тесты подставляют ручной таймер.
  final Timer Function(Duration interval, void Function() callback)
  _streamTimer;

  final _entries = <SessionId, Map<TerminalId, TerminalOutputEntry>>{};

  /// Таймеры окна склейки (D5): по одному на сессию; ключ есть, пока окно
  /// открыто.
  final _windows = <SessionId, Timer>{};
  var _releaseSeq = 0;

  /// Снимки сессии для `AcpSession.terminals`; пусто, если терминалов не было.
  Map<TerminalId, TerminalOutput> snapshotsOf(SessionId sessionId) => {
    for (final MapEntry(:key, :value)
        in _entries[sessionId]?.entries ??
            const <MapEntry<TerminalId, TerminalOutputEntry>>[])
      key: value.snapshot,
  };

  // --- Снимки вывода терминалов (change `show-terminal-output-in-tool-call`)

  /// Создаёт снимок при регистрации процесса и подписывается на его
  /// [TerminalProcessHandle.changes] (D1, D5). Владелец подписки —
  /// реестр: она живёт до закрытия потока, удаления снимка или `dispose`
  /// (`AGENTS.md` §9). Создание публикуется сразу и окно склейки не открывает.
  TerminalOutputEntry register(
    SessionId sessionId,
    TerminalId terminalId,
    TerminalProcessHandle handle,
  ) {
    final entry = TerminalOutputEntry(
      handle,
      TerminalOutput(terminalId: terminalId),
    );
    _refresh(entry);
    final entries = _entries[sessionId] ??= {};
    unawaited(entries[terminalId]?.subscription?.cancel());
    entries[terminalId] = entry;
    void onSignal([Object? _]) => _onSignal(sessionId, entry);
    entry.subscription = handle.changes.listen(onSignal, onDone: onSignal);
    _publishSession(sessionId);
    return entry;
  }

  /// Владелец снимка (D5): запись в реестре сессии — именно этот объект.
  /// Событие процесса прежнего соединения или удалённого снимка не проходит:
  /// после нового `connect` реестр очищен, а снимок с тем же `terminalId`
  /// принадлежит другому процессу (`AGENTS.md` §9).
  bool _owns(SessionId sessionId, TerminalOutputEntry entry) =>
      !_isDisposed() &&
      identical(_entries[sessionId]?[entry.snapshot.terminalId], entry);

  void _onSignal(SessionId sessionId, TerminalOutputEntry entry) {
    if (!_owns(sessionId, entry)) {
      return;
    }
    // Поток терминала (D4) живёт на том же сигнале и владельце, что и снимок:
    // отдельной подписки на `changes` нет, поэтому reconnect и `dispose`
    // отменяют обе вместе (`AGENTS.md` §9).
    _onStreamSignal(sessionId, entry);
    entry.dirty = true;
    final exited =
        entry.handle.state is TerminalProcessExited &&
        entry.snapshot.state is! TerminalProcessExited;
    if (exited) {
      // Выход — редкое событие, статус важен: без ожидания окна (D5).
      _flush(sessionId);
      return;
    }
    if (_windows.containsKey(sessionId)) {
      return; // внутри окна: опубликует таймер в конце окна
    }
    _flush(sessionId);
    _openWindow(sessionId);
  }

  void _openWindow(SessionId sessionId) {
    _windows[sessionId] = Timer(_publishInterval, () {
      _windows.remove(sessionId);
      if (_isDisposed()) {
        return;
      }
      final dirty = _entries[sessionId]?.values.any((e) => e.dirty) ?? false;
      if (dirty) {
        _flush(sessionId);
        // Публикация сама открывает следующее окно: не чаще раза за окно.
        _openWindow(sessionId);
      }
    });
  }

  /// Обновляет снимки всех «грязных» терминалов сессии из их процессов и
  /// публикует сессию одним разом; в публикацию попадает последнее состояние.
  void _flush(SessionId sessionId) {
    var changed = false;
    final entries = _entries[sessionId]?.values;
    for (final entry in entries ?? const <TerminalOutputEntry>[]) {
      if (entry.dirty) {
        changed = _refresh(entry) || changed;
      }
    }
    if (changed) {
      _publishSession(sessionId);
    }
  }

  /// Перечитывает снимок из процесса; объект заменяется, только если что-то
  /// изменилось (идентичность — признак для инкрементальной проекции, D2).
  bool _refresh(TerminalOutputEntry entry) {
    entry.dirty = false;
    // Снимок строится из ограниченного хвоста, а не из полного `output`: при
    // агенте без `outputByteLimit` чтение всего буфера на каждое окно — O(N)
    // (design.md D5, D6, раздел 9). `cut` порта и `cut` выравнивания по строке
    // оба означают «начало вывода не показано».
    final read = entry.handle.outputTail(terminalOutputReadLimit);
    final tail = terminalOutputTail(read.text);
    final next = entry.snapshot.copyWith(
      text: tail.text,
      truncated: entry.handle.truncated || read.cut || tail.cut,
      state: entry.handle.state,
    );
    if (next == entry.snapshot) {
      return false;
    }
    entry.snapshot = next;
    return true;
  }

  /// D4: блок `terminal` живого кадра привязывает снимок к вызову; блок с
  /// неизвестным `terminalId` снимка не создаёт и пишется как
  /// `terminal.output.unbound` без `terminalId` (D12).
  ///
  /// [turnId] — ход живого кадра: привязка хранит пару (вызов, ход), чтобы
  /// повтор `toolCallId` и `terminalId` после reconnect и реплея не показал
  /// вывод нового процесса в строке реплея. Без активного хода кадр
  /// состояние не меняет, и привязывать нечего.
  void bind(SessionId sessionId, SessionUpdate update, PromptTurnId? turnId) {
    if (turnId == null) {
      return;
    }
    final (
      ToolCallId toolCallId,
      List<ToolCallContent>? content,
    ) = switch (update) {
      ToolCallSessionUpdate(:final toolCall) => (
        toolCall.toolCallId,
        toolCall.content,
      ),
      ToolCallUpdateSessionUpdate(:final toolCallUpdate) => (
        toolCallUpdate.toolCallId,
        toolCallUpdate.content,
      ),
      _ => (const ToolCallId(''), null),
    };
    if (content == null) {
      return;
    }
    for (final block in content.whereType<ToolCallTerminal>()) {
      final entry = _entries[sessionId]?[TerminalId(block.terminalId)];
      if (entry == null) {
        _logger
            .bind({logComponentKey: clientComponent})
            .withCorrelation(
              connectionGeneration: _generation(),
              sessionId: sessionId.value,
              toolCallId: toolCallId.value,
            )
            .debug('terminal.output.unbound');
        continue;
      }
      if (entry.snapshot.shownIn[toolCallId] != turnId) {
        entry.snapshot = entry.snapshot.copyWith(
          shownIn: {...entry.snapshot.shownIn, toolCallId: turnId},
        );
      }
    }
  }

  /// `terminal/release`: снимок остаётся с последним выводом и `released`;
  /// сверх 32 освобождённых удаляется самый ранний (D6). Если процесс ещё не
  /// вышел, подписка живёт дальше и статус выхода придёт следующей публикацией
  /// (D5: снимок не застревает в `running`).
  void markReleased(
    SessionId sessionId,
    TerminalId terminalId,
    TerminalProcessHandle handle,
  ) {
    final entries = _entries[sessionId];
    final entry = entries?[terminalId];
    if (entries == null || entry == null || !identical(entry.handle, handle)) {
      return; // снимок уже удалён или принадлежит другому процессу
    }
    if (_isDisposed()) {
      return;
    }
    // После release уведомлений нет (D4): поток закрывается до ответа.
    _stopStream(entry);
    _refresh(entry);
    entry.snapshot = entry.snapshot.copyWith(released: true);
    entry.releaseSeq = _releaseSeq++;

    final released =
        entries.entries.where((e) => e.value.releaseSeq != null).toList()
          ..sort((a, b) => a.value.releaseSeq!.compareTo(b.value.releaseSeq!));
    final overflow = released.length - maxReleased;
    if (overflow > 0) {
      for (final victim in released.take(overflow)) {
        _stopStream(victim.value);
        unawaited(victim.value.subscription?.cancel());
        entries.remove(victim.key);
      }
      _logDropped(count: overflow, reason: 'limit', sessionId: sessionId);
    }
    _publishSession(sessionId);
  }

  /// `session/load` (D6): транскрипт заменён реплеем, а реплей не привязывает
  /// снимки, поэтому освобождённые удаляются, у живых снимается привязка.
  void applySessionLoad(SessionId sessionId) {
    final entries = _entries[sessionId];
    if (entries == null) {
      return;
    }
    var dropped = 0;
    for (final key in entries.keys.toList()) {
      final entry = entries[key]!;
      if (entry.releaseSeq != null) {
        _stopStream(entry);
        unawaited(entry.subscription?.cancel());
        entries.remove(key);
        dropped++;
      } else if (entry.snapshot.shownIn.isNotEmpty) {
        entry.snapshot = entry.snapshot.copyWith(shownIn: const {});
      }
    }
    if (dropped > 0) {
      _logDropped(count: dropped, reason: 'session_load', sessionId: sessionId);
    }
  }

  /// Удаление сессии (D6): снимки, их подписки и таймер окна удаляются без
  /// публикации и без записи журнала (D12 причины для удаления не задаёт).
  /// `false` — снимков у сессии не было.
  bool dropSession(SessionId sessionId) {
    _windows.remove(sessionId)?.cancel();
    final entries = _entries.remove(sessionId);
    if (entries == null || entries.isEmpty) {
      return false;
    }
    for (final entry in entries.values) {
      _stopStream(entry);
      unawaited(entry.subscription?.cancel());
    }
    return true;
  }

  /// Удаляет все снимки, подписки и таймеры окон: новое соединение (D6),
  /// отключение рабочего пространства и `dispose`.
  ///
  /// [publish] — публиковать ли затронутые сессии. Нужно только новому
  /// соединению: в остальных случаях сессии сразу удаляются или ядро закрыто.
  void reset({required String reason, bool publish = true, bool log = true}) {
    for (final timer in _windows.values) {
      timer.cancel();
    }
    _windows.clear();
    var count = 0;
    final affected = <SessionId>[];
    for (final MapEntry(key: sessionId, value: entries) in _entries.entries) {
      if (entries.isEmpty) {
        continue;
      }
      affected.add(sessionId);
      for (final entry in entries.values) {
        _stopStream(entry);
        unawaited(entry.subscription?.cancel());
        count++;
      }
    }
    _entries.clear();
    if (count == 0) {
      return;
    }
    if (log) {
      _logDropped(count: count, reason: reason);
    }
    if (publish) {
      affected.forEach(_publishSession);
    }
  }

  // --- Поток `_codelab/terminal/output|exit` (change
  // `stream-background-job-output`, D4, spec acp-terminal-client «Поток вывода
  // и выхода терминала по запросу агента»)

  /// Включает поток для терминала [entry] и сразу дочитывает вывод, который
  /// процесс успел записать до ответа на `terminal/create`.
  void startStream(
    SessionId sessionId,
    TerminalOutputEntry entry,
    String stream,
    int generation,
  ) {
    entry
      ..stream = stream
      ..streamGeneration = generation
      ..streamSessionId = sessionId;
    _logStream('terminal.stream.started', sessionId, entry);
    _onStreamSignal(sessionId, entry);
  }

  /// Поток активен: не закрыт (exit, release, сессия удалена), ядро живо и
  /// поколение соединения то же, что при создании терминала. Поздний сигнал
  /// прежнего поколения или закрытого ядра отбрасывается (`AGENTS.md` §9).
  bool _streamActive(TerminalOutputEntry entry) =>
      entry.stream != null &&
      !entry.streamClosed &&
      !_isDisposed() &&
      entry.streamGeneration == _generation();

  /// Реакция потока на сигнал `changes` процесса. Внутри окна объединения
  /// ничего не отправляет: таймер конца окна перечитает вывод сам, так что
  /// уведомлений не больше одного за [streamInterval].
  void _onStreamSignal(SessionId sessionId, TerminalOutputEntry entry) {
    if (!_streamActive(entry) || entry.streamTimer != null) {
      return;
    }
    _streamStep(sessionId, entry);
  }

  /// Один шаг потока: читает не больше [streamMaxBytes] с курсора и
  /// отправляет один `output`; после выхода процесса и дочитывания вывода
  /// отправляет `exit` и закрывает поток.
  ///
  /// Если отправлен кусок, а вывод ещё не дочитан или процесс работает,
  /// открывает окно: следующий шаг — по таймеру. Курсор `sent` — единственное
  /// состояние отправителя, копии вывода он не держит (D4). Пропуск `offset`
  /// возникает только когда буфер `outputByteLimit` вытеснил неотправленное
  /// (`outputSince` выравнивает `from` вперёд).
  void _streamStep(SessionId sessionId, TerminalOutputEntry entry) {
    entry.streamTimer = null;
    if (!_streamActive(entry) || !_owns(sessionId, entry)) {
      return;
    }
    final read = entry.handle.outputSince(entry.sent, streamMaxBytes);
    final exited = entry.handle.state is TerminalProcessExited;
    var sentChunk = false;
    if (read.text.isNotEmpty) {
      _sendNotification(_outputStreamMethod, {
        'sessionId': sessionId.value,
        'terminalId': entry.snapshot.terminalId.value,
        'stream': entry.stream,
        'offset': read.from,
        'text': read.text,
      });
      // Курсор — `to` порта: позиции в байтах нормализованного вывода (D4).
      entry.sent = read.to;
      sentChunk = true;
    }
    // Дочитано до конца: либо курсор достиг полного объёма, либо читать
    // нечего (курсор уже на total).
    final drained = !sentChunk || entry.sent >= read.total;
    if (exited && drained) {
      entry.streamClosed = true;
      _logStream('terminal.stream.closed', sessionId, entry, 'exit');
      _sendNotification(_exitStreamMethod, {
        'sessionId': sessionId.value,
        'terminalId': entry.snapshot.terminalId.value,
        'stream': entry.stream,
        'outputBytes': read.total,
        'exitStatus': terminalExitStatusOf(entry.handle.state)?.toJson(),
      });
      return;
    }
    if (sentChunk) {
      entry.streamTimer = _streamTimer(
        streamInterval,
        () => _streamStep(sessionId, entry),
      );
    }
  }

  /// Закрывает потоки всех терминалов, оставляя снимки: обрыв соединения.
  void stopStreams() {
    for (final entries in _entries.values) {
      entries.values.forEach(_stopStream);
    }
  }

  /// Закрывает поток терминала и снимает таймер окна: release, удаление
  /// снимка, обрыв соединения (Disconnected/Failed), смена соединения и
  /// `dispose`. Повторный вызов безопасен.
  void _stopStream(TerminalOutputEntry entry) {
    final sessionId = entry.streamSessionId;
    if (entry.stream != null && !entry.streamClosed && sessionId != null) {
      _logStream('terminal.stream.closed', sessionId, entry, 'stopped');
    }
    entry.streamClosed = true;
    entry.streamTimer?.cancel();
    entry.streamTimer = null;
  }

  /// События жизни потока терминала (debug): запуск и закрытие. Поля —
  /// `session_id` (корреляция), `terminal_id`, у закрытия ещё `reason`
  /// (`exit` — дочитан и отправлен `exit`; `stopped` — release, удаление,
  /// обрыв соединения (Disconnected/Failed), смена соединения, `dispose`).
  /// Текст вывода и имя `stream` не пишутся
  /// (§16: диагностика потока без данных; design.md «Журнал»).
  void _logStream(
    String event,
    SessionId sessionId,
    TerminalOutputEntry entry, [
    String? reason,
  ]) {
    _logger
        .bind({logComponentKey: clientComponent})
        .withCorrelation(
          connectionGeneration: _generation(),
          sessionId: sessionId.value,
        )
        .debug(
          event,
          context: {
            'terminal_id': entry.snapshot.terminalId.value,
            'reason': ?reason,
          },
        );
  }

  /// `terminal.output.dropped` (debug, D12): число снимков и причина, без
  /// `terminalId` и текста; `session_id` — кроме смены соединения.
  void _logDropped({
    required int count,
    required String reason,
    SessionId? sessionId,
  }) {
    _logger
        .bind({logComponentKey: clientComponent})
        .withCorrelation(
          connectionGeneration: _generation(),
          sessionId: sessionId?.value,
        )
        .debug(
          'terminal.output.dropped',
          context: {'count': count, 'reason': reason},
        );
  }
}

/// `_meta.codelab.terminalEvents.stream` запроса `terminal/create`: строка —
/// просьба агента о потоке; любая другая форма — «потока не просят»
/// (forward compatibility `_meta`).
String? requestedTerminalStream(Map<String, Object?>? meta) {
  final codelab = meta?['codelab'];
  final events = codelab is Map ? codelab['terminalEvents'] : null;
  final stream = events is Map ? events['stream'] : null;
  // Длина ограничена: имя потока уходит обратно агенту в каждом
  // уведомлении, а агент принимает `stream` не длиннее
  // [_streamNameMaxLength] (design.md D4 «Форма и размер»); более
  // длинное имя — «потока не просят».
  return stream is String &&
          stream.isNotEmpty &&
          stream.length <= _streamNameMaxLength
      ? stream
      : null;
}

/// Статус выхода процесса в форме ACP; `null`, пока процесс работает.
///
/// Общая для ответа `terminal/output` и уведомления `_codelab/terminal/exit`,
/// чтобы агент видел один и тот же статус в обоих местах.
TerminalExitStatus? terminalExitStatusOf(TerminalProcessState state) {
  return switch (state) {
    TerminalProcessRunning() => null,
    TerminalProcessExited(:final exitCode, :final signal) => TerminalExitStatus(
      exitCode: exitCode,
      signal: signal,
    ),
  };
}

/// Наибольшая длина имени `stream` из `_meta.codelab.terminalEvents`, которое
/// клиент принимает; та же граница у агента (D4 «Форма и размер»).
const _streamNameMaxLength = 64;

/// Методы потока терминала (расширение `terminalEvents`, D4).
const _outputStreamMethod = '_codelab/terminal/output';
const _exitStreamMethod = '_codelab/terminal/exit';

/// Запись реестра снимков: процесс-владелец, текущий снимок и подписка.
///
/// [releaseSeq] — порядок освобождения (вытеснение самого раннего, D6);
/// `null` у неосвобождённых. [dirty] — вывод изменился после последней
/// публикации (склейка, D5).
///
/// Как использовать: создаёт только [TerminalOutputRegistry.register];
/// `AcpClientApplication` лишь передаёт запись в
/// [TerminalOutputRegistry.startStream] и поля не меняет.
final class TerminalOutputEntry {
  TerminalOutputEntry(this.handle, this.snapshot);

  final TerminalProcessHandle handle;
  TerminalOutput snapshot;
  StreamSubscription<void>? subscription;
  int? releaseSeq;
  var dirty = false;

  /// Сессия потока: нужна журналу закрытия из [_stopStream].
  SessionId? streamSessionId;

  /// Поток `_codelab/terminal/*` (D4): имя `stream` от агента; `null` —
  /// потока нет. Остальные поля осмысленны только при `stream != null`.
  String? stream;

  /// Поколение соединения, в котором создан терминал: поток прежнего
  /// поколения молчит.
  int streamGeneration = 0;

  /// Курсор: абсолютная позиция первого ещё не отправленного байта.
  int sent = 0;

  /// Таймер окна объединения; `null` — окно не открыто.
  Timer? streamTimer;

  /// Поток закрыт (exit отправлен, release, удаление): уведомлений больше нет.
  bool streamClosed = false;
}

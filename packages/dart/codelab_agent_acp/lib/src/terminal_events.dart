import 'dart:async';
import 'dart:convert';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' as acp;
import 'package:codelab_agent_core/codelab_agent_core.dart';

import 'usage_accounting.dart' show codelabKeyAgreed;

/// Расширение CodeLab `terminalEvents`: поток вывода и выхода фоновой задачи
/// на терминале клиента (design.md change `stream-background-job-output`, D4;
/// `agent-core/13-acp-adapter.md` §13.12.1; `15-Extensibility.md`).
///
/// Почему отдельный файл: имена, согласие, реестр потоков соединения и
/// приёмник одного потока нужны `ClientRequests`, диспетчеру соединения и
/// env клиента, а типизированных моделей в `codelab_acp_protocol` расширение
/// не вводит (D4): `params` идут сырым `Map`, как у `_codelab/background/*`.

/// Ключ согласования в `_meta.codelab` обеих сторон (D4).
const terminalEventsKey = 'terminalEvents';

/// Уведомление клиент → агент: приращение вывода терминала (D4).
const terminalOutputMethod = '_codelab/terminal/output';

/// Уведомление клиент → агент: выход процесса терминала (D4).
const terminalExitMethod = '_codelab/terminal/exit';

/// Больше стольких байт `text` в одном `output` — уведомление неверной формы
/// (D4, «Размер»): данные клиента — недоверенный ввод.
const terminalEventMaxBytes = 64 * 1024;

/// Сколько уведомлений ждёт ответа `terminal/create`, пока `terminalId` ещё
/// неизвестен (гонка «уведомление раньше продолжения ответа», D4). Больше —
/// отбрасывается: память под недоверенный ввод ограничена.
const _maxPendingEvents = 256;

/// Согласие клиента на расширение: `clientCapabilities.terminal: true` и
/// `_meta.codelab.terminalEvents` — объект с целым `version: 1` (D4).
///
/// Для чего: агент отвечает ключом в `initialize` и просит поток в
/// `terminal/create` только при согласии. Читается из
/// `ClientLink.capabilities` в момент запроса: после переподключения
/// объявление может смениться. Правило версии общее — [codelabKeyAgreed].
bool terminalEventsConsent(acp.ClientCapabilities capabilities) =>
    capabilities.terminal &&
    codelabKeyAgreed(capabilities.meta, terminalEventsKey);

/// Приёмник одного потока терминала: проверка `offset`, дубли, перекрытие,
/// пропуск и выход (D4, «Приём у агента»).
///
/// Почему отдельный класс: чистая логика без запросов — процесс фоновой
/// задачи (`_AcpTerminalProcess`) только отдаёт [chunks] и [exited] менеджеру
/// задач, а идемпотентность приёма (`AGENTS.md` §9) тестируется здесь.
///
/// Как использовать: env создаёт приёмник до `terminal/create`, регистрирует
/// его в [TerminalStreams.register] и отдаёт процессу. Реестр вызывает
/// [acceptOutput] и [acceptExit] с уже проверенными по форме данными;
/// разрыв соединения — [markLost].
final class TerminalOutputStream {
  TerminalOutputStream({required Logger logger, required String sessionId})
    : _logger = logger,
      _sessionId = sessionId;

  final Logger _logger;
  final String _sessionId;
  final _chunks = StreamController<String>();
  final _exited = Completer<ExecExit>();

  /// Сколько байт вывода уже принято (позиция в байтах UTF-8, D4).
  var _received = 0;

  /// Имя потока в реестре; ставит [TerminalStreams.register] — для логов.
  String stream = '';

  /// Вывод задачи в порядке приёма; закрывается перед [exited].
  Stream<String> get chunks => _chunks.stream;

  /// Выход процесса или [ExecExit.lost] при разрыве соединения.
  Future<ExecExit> get exited => _exited.future;

  /// Завершён ли поток (выход или разрыв).
  bool get isDone => _exited.isCompleted;

  /// Принимает `output`: дубль отбрасывается, перекрытие — только хвост,
  /// пропуск — заметка о потере и приём дальше (D4).
  void acceptOutput(int offset, String text) {
    if (isDone) {
      return;
    }
    final bytes = utf8.encode(text);
    final end = offset + bytes.length;
    if (end <= _received) {
      return;
    }
    final String accepted;
    if (offset < _received) {
      // `allowMalformed`: клиент мог разрезать вывод не на границе символа;
      // принятое раньше уже ушло менеджеру, портить его заменой нечем.
      accepted = utf8.decode(
        bytes.sublist(_received - offset),
        allowMalformed: true,
      );
    } else {
      if (offset > _received) {
        _gap(offset);
      }
      accepted = text;
    }
    _received = end;
    _chunks.add(accepted);
  }

  /// Принимает `exit`: один раз; если клиент сообщил больше вывода, чем
  /// принято, перед выходом идёт заметка о потере (D4).
  void acceptExit(int outputBytes, ExecExit exit) {
    if (isDone) {
      return;
    }
    if (outputBytes > _received) {
      _gap(outputBytes);
      _received = outputBytes;
    }
    // Порядок как у локального процесса: сначала конец вывода, потом выход
    // (менеджер дочитывает `chunks` после `exited`, D6).
    unawaited(_chunks.close());
    _exited.complete(exit);
  }

  /// Соединение закрыто: поток кончился, процесс потерян (D4,
  /// «Переподключение»). После выхода ничего не меняет.
  void markLost() {
    if (isDone) {
      return;
    }
    unawaited(_chunks.close());
    _exited.complete(const ExecExit.lost());
  }

  /// Агент отправил `terminal/release`: поток кончился, `exit` ждать нечем.
  /// Закрывает [chunks] и завершает [exited] без кода и сигнала, если `exit`
  /// ещё не приходил.
  ///
  /// Почему: после `release` клиент уведомлений не шлёт, а ожидание
  /// `process.exited` у менеджера не должно висеть (design.md
  /// `stream-background-job-output`, D6, «После `release()`»). Ответ на
  /// `terminal/kill` поток НЕ закрывает: хвост вывода и `exit` приходят после
  /// него, конец потока дают только `exit`, разрыв и `release`.
  void closeOnRelease() {
    if (isDone) {
      return;
    }
    unawaited(_chunks.close());
    _exited.complete(const ExecExit());
  }

  void _gap(int got) {
    _chunks.add(terminalGapNote);
    _logger.log(
      LogLevel.warning,
      'acp.terminal.stream_gap',
      // Без текста вывода: данные клиента не попадают в журнал (§16).
      fields: {
        'session_id': _sessionId,
        'stream': stream,
        'expected': _received,
        'got': got,
      },
    );
  }
}

/// Реестр потоков `terminalEvents` одного соединения: `stream` → приёмник.
///
/// Почему у соединения: терминал и его поток принадлежат соединению, которое
/// его создало; новое соединение потоки не наследует (D4, «Переподключение»).
/// Реестр лежит в `ClientRequests`, там же, где сигнал разрыва.
///
/// Для чего: диспетчер соединения передаёт сюда `_codelab/terminal/output` и
/// `_codelab/terminal/exit`; реестр проверяет `stream`, `sessionId`,
/// `terminalId` и форму, остальное решает [TerminalOutputStream]. Любое
/// отброшенное уведомление — лог `acp.terminal.event_dropped` (debug,
/// `reason`, без текста).
///
/// Как использовать: [register] до отправки `terminal/create` (иначе
/// уведомление, обработанное раньше продолжения `await` ответа, потеряется),
/// [bind] после ответа, [unregister] после `release` или ошибки создания;
/// [clear] — при закрытии соединения.
final class TerminalStreams {
  TerminalStreams({Logger? logger}) : _logger = logger;

  final Logger? _logger;
  final _entries = <String, _Entry>{};
  var _next = 0;

  /// Число живых потоков (для проверки очистки реестра).
  int get length => _entries.length;

  /// Регистрирует [sink] сессии [sessionId] и возвращает выданный `stream`.
  ///
  /// Имя — счётчик соединения: оно уникально внутри реестра, а подделка не
  /// даёт ничего, кроме вывода собственного терминала клиента; вместе с
  /// `sessionId` и `terminalId` этого достаточно (решение вне design.md D4:
  /// `IdGenerator` в `AcpAgentServer` не доступен без смены его конструктора).
  String register(String sessionId, TerminalOutputStream sink) {
    final stream = 'ts-${++_next}';
    sink.stream = stream;
    _entries[stream] = _Entry(sessionId, sink);
    return stream;
  }

  /// Привязывает [stream] к `terminalId` из ответа `terminal/create` и
  /// применяет уведомления, пришедшие раньше ответа.
  void bind(String stream, String terminalId) {
    final entry = _entries[stream];
    if (entry == null) {
      return;
    }
    entry.terminalId = terminalId;
    final waiting = entry.waiting;
    entry.waiting = [];
    for (final event in waiting) {
      _apply(stream, entry, event.isExit, event.params);
    }
  }

  /// Снимает поток: после выхода, `release` или ошибки создания терминала.
  void unregister(String stream) {
    _entries.remove(stream);
  }

  /// Закрытие соединения: потоки не переживают его (D4).
  void clear() => _entries.clear();

  /// Разбирает `_codelab/terminal/output` ([isExit] `false`) или
  /// `_codelab/terminal/exit`. Никогда не бросает: плохой ввод — лог.
  void deliver(Object? params, {required bool isExit}) {
    final stream = params is Map ? params['stream'] : null;
    if (stream is! String) {
      _drop('malformed', null);
      return;
    }
    final entry = _entries[stream];
    if (entry == null) {
      _drop('unknown_stream', stream);
      return;
    }
    if (params is Map && params['sessionId'] != entry.sessionId) {
      _drop('foreign_session', stream);
      return;
    }
    if (entry.terminalId == null) {
      // Ответ `terminal/create` ещё не обработан: `terminalId` проверить не
      // с чем (D4, «Уведомление раньше продолжения ответа»).
      if (entry.waiting.length < _maxPendingEvents) {
        entry.waiting.add(_Event(isExit, params! as Map));
      } else {
        _drop('backlog_full', stream);
      }
      return;
    }
    _apply(stream, entry, isExit, params! as Map);
  }

  void _apply(String stream, _Entry entry, bool isExit, Map params) {
    if (params['terminalId'] != entry.terminalId) {
      _drop('terminal_mismatch', stream);
      return;
    }
    if (isExit) {
      final outputBytes = params['outputBytes'];
      final status = params['exitStatus'];
      if (outputBytes is! int || outputBytes < 0 || status is! Map) {
        _drop('malformed', stream);
        return;
      }
      final exitCode = status['exitCode'];
      final signal = status['signal'];
      if ((exitCode != null && exitCode is! int) ||
          (signal != null && signal is! String)) {
        _drop('malformed', stream);
        return;
      }
      // Поток кончается после `exit`: поздние уведомления — неизвестный stream.
      _entries.remove(stream);
      entry.sink.acceptExit(
        outputBytes,
        ExecExit(exitCode: exitCode as int?, signal: signal as String?),
      );
      return;
    }
    final offset = params['offset'];
    final text = params['text'];
    if (offset is! int ||
        offset < 0 ||
        text is! String ||
        // Дешёвая отсечка до кодирования: символ — не меньше одного байта.
        text.length > terminalEventMaxBytes ||
        utf8.encode(text).length > terminalEventMaxBytes) {
      _drop('malformed', stream);
      return;
    }
    entry.sink.acceptOutput(offset, text);
  }

  void _drop(String reason, String? stream) {
    _logger?.log(
      LogLevel.debug,
      'acp.terminal.event_dropped',
      fields: {'reason': reason, 'stream': ?stream},
    );
  }
}

final class _Entry {
  _Entry(this.sessionId, this.sink);

  final String sessionId;
  final TerminalOutputStream sink;
  String? terminalId;
  var waiting = <_Event>[];
}

final class _Event {
  const _Event(this.isExit, this.params);

  final bool isExit;
  final Map params;
}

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
/// неизвестен (гонка «уведомление раньше продолжения ответа», D4, «Очередь до
/// привязки»). Больше — `backlog_full`: память под недоверенный ввод ограничена.
const _maxPendingEvents = 256;

/// Предел суммарной цены очереди до `bind`: 256 КиБ (D4). Без него 256
/// уведомлений по 64 КиБ дали бы 16 МиБ на поток.
const _maxPendingCost = 256 * 1024;

/// Накладная цена одного уведомления в очереди (как у очереди клиента D17):
/// цена `output` — байты `text` плюс это число, цена `exit` — оно само.
const _eventOverhead = 512;

/// Пределы длин строк уведомления (D4, «Форма и размер»): значения клиента
/// не доверенные, а `sessionId`/`terminalId` попадают в сравнения и журнал.
const _maxStreamLength = 64;
const _maxIdLength = 256;
const _maxSignalLength = 32;

/// Наибольшее безопасное целое (2^53 − 1): так JSON-число точно представимо
/// и на web (D4, «Форма и размер»).
const _maxSafeInt = 9007199254740991;

/// Скачок смещения: `offset` дальше `received + 2^32` (4 ГиБ) — ошибка
/// клиента, а не пропуск (D4, «Скачок смещения»).
const _maxOffsetJump = 4294967296;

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

  /// Имя потока в реестре — для логов; ставит [TerminalStreams.register]
  /// (D4, «Журнал пропусков»). Снаружи библиотеки не меняется.
  String _stream = '';

  /// Сколько пропусков принято и сколько байт в них потеряно (итог при
  /// закрытии потока, D4, «Журнал пропусков»).
  var _gaps = 0;
  var _droppedBytes = 0;

  /// Сколько байт вывода уже принято: реестр сверяет с ним скачок смещения.
  int get received => _received;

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
    _logGapsTotal();
    _exited.complete(exit);
  }

  /// Соединение закрыто: поток кончился, процесс потерян (D4,
  /// «Переподключение»). После выхода ничего не меняет.
  void markLost() {
    if (isDone) {
      return;
    }
    unawaited(_chunks.close());
    _logGapsTotal();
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
    _logGapsTotal();
    _exited.complete(const ExecExit());
  }

  /// Пропуск вывода: строка о потере в поток задачи — на каждый (это данные
  /// для модели), в журнал — только первый (D4, «Журнал пропусков»): отстающий
  /// клиент даёт пропуск почти на каждом окне, warning на каждый засорил бы лог.
  void _gap(int got) {
    _chunks.add(terminalGapNote);
    _gaps++;
    _droppedBytes += got - _received;
    if (_gaps > 1) {
      return;
    }
    _logger.log(
      LogLevel.warning,
      'acp.terminal.stream_gap',
      // Без текста вывода: данные клиента не попадают в журнал (§16).
      fields: {
        'session_id': _sessionId,
        'stream': _stream,
        'expected': _received,
        'got': got,
      },
    );
  }

  /// Итог при закрытии потока: одна запись, если пропусков было больше одного.
  void _logGapsTotal() {
    if (_gaps <= 1) {
      return;
    }
    _logger.log(
      LogLevel.warning,
      'acp.terminal.stream_gaps',
      fields: {
        'session_id': _sessionId,
        'stream': _stream,
        'gaps': _gaps,
        'dropped_bytes': _droppedBytes,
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
  /// `sessionId` и `terminalId` этого достаточно (D4, «Приём у агента»).
  /// Имя также записывается в [sink] для журнала.
  String register(String sessionId, TerminalOutputStream sink) {
    final stream = 'ts-${++_next}';
    sink._stream = stream;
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
    entry.waitingCost = 0;
    // `terminalId` каждого уведомления очереди сверяется здесь, в `_apply`
    // (D4, «Очередь до привязки»); `exit` внутри очереди снимает запись.
    for (final event in waiting) {
      _apply(stream, entry, event.isExit, event.params);
    }
  }

  /// Снимает поток: после `release` или неуспеха создания терминала. Если
  /// поток ещё не закрыт, закрывает его как потерянный и пишет итог пропусков
  /// (D4, «Журнал пропусков», «Снятие с реестра»).
  void unregister(String stream) {
    _entries.remove(stream)?.sink.markLost();
  }

  /// Закрытие соединения: потоки не переживают его (D4).
  void clear() {
    final entries = _entries.values.toList();
    _entries.clear();
    for (final entry in entries) {
      entry.sink.markLost();
    }
  }

  /// Разбирает `_codelab/terminal/output` ([isExit] `false`) или
  /// `_codelab/terminal/exit`. Никогда не бросает: плохой ввод — лог.
  ///
  /// Порядок (D4): форма и размер целиком — до реестра и очереди; затем поиск
  /// потока, сессия, очередь до `bind` или применение.
  void deliver(Object? params, {required bool isExit}) {
    if (!_wellFormed(params, isExit: isExit)) {
      _drop('malformed', null);
      return;
    }
    final map = params! as Map;
    final stream = map['stream']! as String;
    final entry = _entries[stream];
    if (entry == null) {
      // Значение `stream` — строка клиента, в журнал не пишется (D4).
      _drop('unknown_stream', null);
      return;
    }
    if (map['sessionId'] != entry.sessionId) {
      _drop('foreign_session', stream);
      return;
    }
    if (entry.terminalId == null) {
      // Ответ `terminal/create` ещё не обработан: `terminalId` проверить не
      // с чем (D4, «Уведомление раньше продолжения ответа»).
      final cost =
          _eventOverhead +
          (isExit ? 0 : utf8.encode(map['text']! as String).length);
      if (entry.waiting.length < _maxPendingEvents &&
          entry.waitingCost + cost <= _maxPendingCost) {
        entry.waiting.add(_Event(isExit, map));
        entry.waitingCost += cost;
      } else {
        _drop('backlog_full', stream);
      }
      return;
    }
    _apply(stream, entry, isExit, map);
  }

  /// Проверка формы и размера всего уведомления (D4, «Форма и размер»);
  /// неизвестные поля игнорируются.
  bool _wellFormed(Object? params, {required bool isExit}) {
    if (params is! Map) {
      return false;
    }
    if (!_string(params['stream'], _maxStreamLength) ||
        !_string(params['sessionId'], _maxIdLength) ||
        !_string(params['terminalId'], _maxIdLength)) {
      return false;
    }
    if (isExit) {
      final outputBytes = params['outputBytes'];
      final status = params['exitStatus'];
      if (!_safeInt(outputBytes) || status is! Map) {
        return false;
      }
      final exitCode = status['exitCode'];
      final signal = status['signal'];
      return (exitCode == null || exitCode is int) &&
          (signal == null || _string(signal, _maxSignalLength));
    }
    final text = params['text'];
    return _safeInt(params['offset']) &&
        text is String &&
        // Дешёвая отсечка до кодирования: символ — не меньше одного байта.
        text.length <= terminalEventMaxBytes &&
        utf8.encode(text).length <= terminalEventMaxBytes;
  }

  static bool _string(Object? value, int maxLength) =>
      value is String && value.length <= maxLength;

  static bool _safeInt(Object? value) =>
      value is int && value >= 0 && value <= _maxSafeInt;

  void _apply(String stream, _Entry entry, bool isExit, Map params) {
    if (params['terminalId'] != entry.terminalId) {
      _drop('terminal_mismatch', stream);
      return;
    }
    if (isExit) {
      final status = params['exitStatus']! as Map;
      // Поток кончается после `exit`: поздние уведомления — неизвестный stream.
      _entries.remove(stream);
      entry.sink.acceptExit(
        params['outputBytes']! as int,
        ExecExit(
          exitCode: status['exitCode'] as int?,
          signal: status['signal'] as String?,
        ),
      );
      return;
    }
    final offset = params['offset']! as int;
    if (offset > entry.sink.received + _maxOffsetJump) {
      // `received` не трогаем: иначе весь честный вывод дальше сошёл бы за
      // дубль (D4, «Скачок смещения»).
      _drop('offset_jump', stream);
      return;
    }
    entry.sink.acceptOutput(offset, params['text']! as String);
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

  /// Суммарная цена [waiting] (D4, «Очередь до привязки»).
  var waitingCost = 0;
}

final class _Event {
  const _Event(this.isExit, this.params);

  final bool isExit;
  final Map params;
}

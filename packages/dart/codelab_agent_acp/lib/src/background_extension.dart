import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' as acp;
import 'package:codelab_agent_core/codelab_agent_core.dart';

import 'usage_accounting.dart';

/// Расширение CodeLab `background`: вывод и выход фоновых задач на машине
/// агента клиенту и остановка задачи пользователем (design.md change
/// `stream-background-job-output`, D13, D14; `agent-core/13-acp-adapter.md`
/// §13.12.1; `15-Extensibility.md`).
///
/// Почему отдельный файл: имена, согласие, метка вызова и отправитель потока
/// нужны мосту сессии, соединению и проекции, а типизированных моделей в
/// `codelab_acp_protocol` расширение не вводит (D11): `params` идут сырым
/// `Map`, как у `_codelab/session/usage`.

/// Ключ согласования в `_meta.codelab` обеих сторон (D14).
const backgroundKey = 'background';

/// Уведомление агент → клиент: кусок вывода задачи `kind: local`.
const backgroundOutputMethod = '_codelab/background/output';

/// Уведомление агент → клиент: итог задачи `kind: local`.
const backgroundExitMethod = '_codelab/background/exit';

/// Запрос клиент → агент: остановка задачи пользователем (обе модели).
const backgroundKillMethod = '_codelab/background/kill';

/// Не чаще одного `output` на задачу и соединение за этот срок (D14).
///
/// Константа версии 1, а не ключ конфигурации: проектный слой недоверенной
/// папки на неё влиять не должен (D18).
const backgroundOutputInterval = Duration(milliseconds: 50);

/// Не больше стольких байт `text` в одном `output` (D14, D18).
const backgroundOutputMaxBytes = 64 * 1024;

/// Согласие клиента на расширение `background`:
/// `clientCapabilities._meta.codelab.background` — объект с целым
/// `version: 1` (D14).
///
/// Для чего: мост читает согласие из `ClientLink.capabilities` в момент
/// события, а не при `initialize` — после переподключения объявление может
/// смениться. Правило версии общее — [codelabKeyAgreed].
bool backgroundConsent(acp.ClientCapabilities capabilities) =>
    codelabKeyAgreed(capabilities.meta, backgroundKey);

/// Привязка вызова `exec` к задаче: `{jobId, kind, state?}` (D14).
///
/// Живой финальный `tool_call_update` идёт без [state], `tool_call` реплея —
/// со статусом последней записи `job`.
Map<String, Object?> backgroundLabel({
  required String jobId,
  required String kind,
  String? state,
}) => {'jobId': jobId, 'kind': kind, 'state': ?state};

/// Добавляет [background] в `_meta.codelab` кадра вызова, не трогая прочие
/// ключи расширений (`outcome`, `subagent`). `null` — метки нет, [meta]
/// возвращается как есть.
Map<String, Object?>? withBackgroundMeta(
  Map<String, Object?>? meta,
  Map<String, Object?>? background,
) {
  if (background == null) {
    return meta;
  }
  final codelab = meta?['codelab'];
  return {
    ...?meta,
    'codelab': {
      if (codelab is Map<String, Object?>) ...codelab,
      'background': background,
    },
  };
}

/// Отправитель потока вывода и выхода фоновых задач одной сессии (D14).
///
/// Почему курсор, а не очередь данных: медленное соединение не должно копить
/// память агента сверх кольца `jobs.buffer_bytes`. Отправитель держит только
/// позицию `cursor` на задачу и по сигналу `outputChanged` читает срез из
/// кольца `JobManager` (`SessionBackgroundJobs.slice`); вытесненная позиция
/// даёт срез с начала кольца, и клиент видит пропуск по `offset`.
///
/// Для чего: единственное место, где вывод превращается в уведомления
/// `_codelab/background/output` и `_codelab/background/exit`. Объединение —
/// не чаще одного `output` в [backgroundOutputInterval] по `Clock` агента и не
/// больше [backgroundOutputMaxBytes] текста (D14, D18). `exit` не
/// отбрасывается никогда (`streaming.md` §14) и уходит после последнего
/// `output` задачи и после `JobSettled`; ровно один раз на сброс курсоров.
///
/// Как использовать: мост создаёт отправитель при первой фоновой задаче (или
/// на догоне) и сообщает ему события: [started] по `JobStarted`, [arm] после
/// отправки кадра с меткой вызова, [settled] по `JobSettled`, [catchUp] после
/// ответа на `session/load`, [reset] при `detach` и `reattach`, [dispose] при
/// закрытии сессии. [send] ставит кадр в очередь соединения-владельца,
/// [isActive] — сессия привязана к соединению с согласием `background`.
/// Задачи `kind: terminal` отправитель не ведёт: вывод их терминала клиент
/// берёт у себя (D13).
final class BackgroundOutputSender {
  BackgroundOutputSender({
    required SessionBackgroundJobs jobs,
    required Clock clock,
    required String sessionId,
    required void Function(acp.JsonRpcMessage frame) send,
    required bool Function() isActive,
  }) : _jobs = jobs,
       _clock = clock,
       _sessionId = sessionId,
       _send = send,
       _isActive = isActive;

  final SessionBackgroundJobs _jobs;
  final Clock _clock;
  final String _sessionId;
  final void Function(acp.JsonRpcMessage frame) _send;
  final bool Function() _isActive;

  final _streams = <JobId, _JobStream>{};
  StreamSubscription<JobId>? _subscription;
  var _disposed = false;

  /// Подписка на сигнал вывода ставится лениво: у сессий без фоновых задач и у
  /// тестовых двойников сессии `backgroundJobs` не читается.
  void _ensureSubscribed() {
    _subscription ??= _jobs.outputChanged.listen((id) {
      final stream = _streams[id];
      if (stream != null) {
        _pump(stream);
      }
    });
  }

  /// Запущена задача [job] (`JobStarted`): вести имеет смысл только `local`.
  /// Поток не стартует, пока не вызван [arm].
  void started(JobSnapshot job) {
    if (_disposed || job.kind != BackgroundEnvKind.local) {
      return;
    }
    _streams.putIfAbsent(job.id, () => _JobStream(job.id, job.toolCallId));
    _ensureSubscribed();
  }

  var _exitHolds = 0;

  /// Удерживает `_codelab/background/exit` до [releaseExit]: ответ на
  /// `_codelab/background/kill` должен уйти раньше `exit` остановленной им
  /// задачи (agent-acp-server «Остановка»: «ответ ... затем exit»). `output`
  /// удержание не касается.
  void holdExit() => _exitHolds++;

  /// Снимает одно удержание [holdExit]; когда оно последнее, отложенные `exit`
  /// уходят.
  void releaseExit() {
    if (_exitHolds > 0) {
      _exitHolds--;
    }
    if (_exitHolds > 0 || _disposed) {
      return;
    }
    for (final stream in _streams.values.toList()) {
      _pump(stream);
    }
  }

  /// Кадр с меткой вызова задачи [jobId] уже в очереди: вывод может идти
  /// (порядок «метка → output» держит одна очередь соединения, ACP-3).
  void arm(JobId jobId) {
    final stream = _streams[jobId];
    if (_disposed || stream == null) {
      return;
    }
    stream
      ..labeled = true
      ..armed = true;
    _pump(stream);
  }

  /// Задача [job] перешла в терминальное состояние (`JobSettled`): `exit`
  /// уходит после того, как отправлено всё, что есть в кольце.
  void settled(JobSnapshot job) {
    final stream = _streams[job.id];
    if (_disposed || stream == null) {
      return;
    }
    stream.settled = job;
    _pump(stream);
  }

  /// Догон после ответа на `session/load` (D14): курсоры строятся заново, весь
  /// вывод задач `local`, которые держит `JobManager`, уходит с начала кольца
  /// кусками, затем `exit` завершённых. Клиент сливает догон с уже принятым
  /// по `offset`. Задачи, чей кадр с меткой ещё не уходил, ждут своего [arm].
  ///
  /// [replayedCalls] — `toolCallId` вызовов, метку которых реплей этого
  /// соединения уже поставил в очередь. Такая задача разрешена, даже если на
  /// прежнем соединении метка не уходила (клиент без согласия): новый клиент
  /// метку получил, поэтому порядок «метка → output» (ACP-3) соблюдён, а без
  /// этого её `output` и `exit` не пришли бы никогда (agent-acp-server,
  /// «Догон после session/load»). Возвращает число задач, взятых в догон.
  int catchUp({Set<String> replayedCalls = const {}}) {
    var count = 0;
    if (_disposed) {
      return 0;
    }
    _ensureSubscribed();
    for (final job in _jobs.list()) {
      if (job.kind != BackgroundEnvKind.local) {
        continue;
      }
      // Задача, о запуске которой отправитель не слышал (мост открыт
      // `session/load`): метка пришла реплеем, поэтому поток разрешён.
      final stream = _streams.putIfAbsent(
        job.id,
        () => _JobStream(job.id, job.toolCallId)..labeled = true,
      );
      if (replayedCalls.contains(stream.toolCallId)) {
        stream.labeled = true;
      }
      if (!stream.labeled) {
        continue;
      }
      count++;
      stream
        ..cancelTimer()
        ..cursor = 0
        ..lastSent = null
        ..exitSent = false
        ..armed = true;
      _pump(stream);
    }
    return count;
  }

  /// Соединение закрыто или сессию забрало другое: курсоры выбрасываются,
  /// таймеры отменяются. Задачу это не трогает — поток только наблюдение.
  void reset() {
    for (final stream in _streams.values) {
      stream
        ..cancelTimer()
        ..armed = false
        ..cursor = 0
        ..lastSent = null
        ..exitSent = false;
    }
  }

  /// Сессия закрывается: ничего больше не отправляется.
  void dispose() {
    _disposed = true;
    for (final stream in _streams.values) {
      stream.cancelTimer();
    }
    _streams.clear();
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) {
      unawaited(subscription.cancel());
    }
  }

  void _pump(_JobStream stream) {
    if (_disposed ||
        !stream.armed ||
        stream.exitSent ||
        stream.timerActive ||
        !_isActive()) {
      return;
    }
    final slice = _jobs.slice(
      stream.jobId,
      from: stream.cursor,
      maxBytes: backgroundOutputMaxBytes,
    );
    if (slice.text.isNotEmpty) {
      final now = _clock.now();
      final last = stream.lastSent;
      if (last != null) {
        final wait = backgroundOutputInterval - now.difference(last);
        if (wait > Duration.zero) {
          // Объединение: кусок читается заново, когда срок выйдет, и
          // захватывает всё накопленное (≤ 64 КиБ).
          _later(stream, wait);
          return;
        }
      }
      stream
        ..lastSent = now
        ..cursor = slice.to;
      _send(
        acp.JsonRpcMessage.notification(
          method: backgroundOutputMethod,
          params: {
            'sessionId': _sessionId,
            'toolCallId': stream.toolCallId,
            'jobId': stream.jobId,
            'offset': slice.from,
            'text': slice.text,
          },
        ),
      );
      if (slice.to < slice.total) {
        _later(stream, backgroundOutputInterval);
        return;
      }
    }
    final done = stream.settled;
    if (done != null && stream.cursor >= slice.total && _exitHolds == 0) {
      stream.exitSent = true;
      _send(
        acp.JsonRpcMessage.notification(
          method: backgroundExitMethod,
          params: {
            'sessionId': _sessionId,
            'toolCallId': stream.toolCallId,
            'jobId': stream.jobId,
            'state': done.state.wire,
            if (done.state == JobState.killed && done.killedBy != null)
              'killedBy': done.killedBy!.wire,
            'exitCode': done.exitCode,
            'signal': done.signal,
            'outputBytes': done.outputBytes,
          },
        ),
      );
    }
  }

  void _later(_JobStream stream, Duration after) {
    stream.timer = _clock.timer(after, () {
      stream.timer = null;
      _pump(stream);
    });
  }
}

/// Состояние потока одной задачи `local` на соединении.
final class _JobStream {
  _JobStream(this.jobId, this.toolCallId);

  final JobId jobId;
  final String toolCallId;

  /// Позиция (байты UTF-8) следующего неотправленного байта.
  int cursor = 0;
  DateTime? lastSent;
  ClockTimer? timer;

  /// Кадр с меткой вызова уходил (на этом или прежнем соединении): реплей
  /// нового соединения принесёт метку, и догон разрешён.
  bool labeled = false;

  /// Вывод разрешён на текущем соединении.
  bool armed = false;
  bool exitSent = false;

  /// Итоговый снимок из `JobSettled`; хранится и после [BackgroundOutputSender.reset]:
  /// догон нового соединения отправит `exit` по нему.
  JobSnapshot? settled;

  bool get timerActive => timer?.isActive ?? false;

  void cancelTimer() {
    timer?.cancel();
    timer = null;
  }
}

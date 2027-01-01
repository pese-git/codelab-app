import 'dart:async';

import '../jobs/job_manager.dart';
import '../jobs/job_notice_text.dart';
import '../jobs/job_types.dart' show JobId, JobNotice;
import '../llm/messages.dart';
import '../loop/agent.dart';
import '../loop/agent_events.dart';
import '../util/clock.dart';

/// Доставляет модели уведомления о завершении фоновых задач сессии
/// (design.md change `add-background-jobs`, D8).
///
/// Почему отдельно от `RootSession`: учёт «передано, но ещё не записано» нужен
/// только доставке и держится на трёх шагах — передать, подтвердить, вернуть.
/// Вместе они видны как одно правило «без потерь и без дублей».
///
/// Для чего: очередь уведомлений ведёт [JobManager], а этот класс решает, каким
/// путём сообщение попадёт в ход: `steer` идущего хода или место перед словами
/// пользователя в следующем. Сам ход не начинает (SUB-13).
///
/// Как использовать: сессия создаёт его один раз, если у неё есть менеджер
/// задач. Перед ходом зовёт [takeLeading], после него — [releaseUndelivered] с
/// тем же списком, на каждое событие агента — [acknowledge] после записи
/// журнала, при закрытии — [stop] до остановки задач.
final class SessionJobNotices {
  /// Подписывается на очередь [jobs] сразу; подписку снимает [stop].
  SessionJobNotices({
    required JobManager jobs,
    required Agent agent,
    required Clock clock,
    required bool Function() isClosed,
  }) : _jobs = jobs,
       _agent = agent,
       _clock = clock,
       _isClosed = isClosed {
    _subscription = jobs.noticesChanged.listen((_) => _steerPending());
  }

  final JobManager _jobs;
  final Agent _agent;
  final Clock _clock;
  final bool Function() _isClosed;

  /// Подписка на `JobManager.noticesChanged`; снимается в [stop].
  late final StreamSubscription<void> _subscription;

  /// Уведомления, уже переданные агенту и ещё не подтверждённые записью (D8,
  /// «без дублей»): очередь steering переживает конец хода и отдаёт их первым
  /// опросом следующего, поэтому [takeLeading] второй раз их не берёт.
  final _handedOver = <JobId>{};

  /// Сообщение уведомления → задача: подтверждение по записи сообщения.
  final _messages = Expando<JobId>('job notice');

  /// Уведомления, которые встают перед словами пользователя: ожидающие и ещё
  /// не переданные в `steer` (D8). Считаются переданными с этого вызова.
  List<(Message, MessageOrigin)> takeLeading() {
    final taken = [
      for (final notice in _jobs.pendingNotices)
        if (!_handedOver.contains(notice.id)) notice,
    ];
    final leading = [
      for (final notice in taken)
        (_messageOf(notice), JobNoticeOrigin(notice.id)),
    ];
    // Отметка — после сборки всех сообщений: сбой сборки не должен оставить
    // уведомление «переданным», хотя ход его не получил.
    _handedOver.addAll(taken.map((notice) => notice.id));
    return leading;
  }

  /// Возвращает в ожидание то из [leading], что ход не записал (оборвался
  /// раньше): в steering оно не передавалось, и его возьмёт следующий
  /// [takeLeading] (D8).
  void releaseUndelivered(List<(Message, MessageOrigin)> leading) {
    final pending = {for (final notice in _jobs.pendingNotices) notice.id};
    for (final (_, origin) in leading) {
      final id = (origin as JobNoticeOrigin).jobId;
      if (pending.contains(id)) {
        _handedOver.remove(id);
      }
    }
  }

  /// Подтверждает уведомление в менеджере, когда его сообщение попало в
  /// транскрипт (`MessageEnded`, D8): до этого оно остаётся в очереди и не
  /// теряется при обрыве хода.
  ///
  /// Сбой записи журнала подтверждение не отменяет: сообщение уже в памяти
  /// агента и попадёт в контекст модели, а сам сбой отдельно доходит до
  /// клиента как `AgentError(storage)`. Иначе steer-путь оставлял бы
  /// уведомление в [_handedOver] навсегда, а leading-путь вставлял бы его в
  /// следующий ход второй раз (D8).
  void acknowledge(AgentEvent event) {
    switch (event) {
      case MessageStarted(:final message, origin: final JobNoticeOrigin origin):
        _messages[message] = origin.jobId;
      case MessageEnded(:final message):
        final jobId = _messages[message];
        if (jobId == null) {
          return;
        }
        _handedOver.remove(jobId);
        _jobs.acknowledgeNotice(jobId);
      default:
    }
  }

  /// Снимает подписку: после закрытия сессии доставлять некому.
  Future<void> stop() => _subscription.cancel();

  /// Передаёт ожидающие уведомления в `steer`, если идёт ход; вне хода они
  /// ждут [takeLeading] (D8, SUB-13: агент ход сам не начинает). Уже
  /// переданные не повторяются.
  void _steerPending() {
    if (_isClosed() || !_agent.isRunning) {
      return;
    }
    for (final notice in _jobs.pendingNotices) {
      if (_handedOver.add(notice.id)) {
        _agent.steer(_messageOf(notice), origin: JobNoticeOrigin(notice.id));
      }
    }
  }

  UserMessage _messageOf(JobNotice notice) => UserMessage([
    TextContent(formatJobNotice(notice)),
  ], timestamp: _clock.now());
}

import 'dart:async';

import 'job_manager.dart';
import 'job_output_sink.dart' show JobOutputSlice;
import 'job_types.dart';

/// Доступ хоста к фоновым задачам сессии: список, срез вывода, сигнал вывода
/// и остановка пользователем.
///
/// Почему обёртка, а не сам `JobManager`: у менеджера есть `start`,
/// `restoreFromJournal`, `acknowledgeNotice` — это владение задачами, а не
/// наблюдение; хосту (адаптеру ACP) нужны только пять связанных операций
/// (design.md change `stream-background-job-output`, D15; `agent-core/17-9`
/// §17.9.2.2).
///
/// Для чего: единственная публичная точка, через которую хост видит задачи
/// сессии. Курсор модели ([JobManager.advanceCursor]) здесь не двигается
/// никогда: ни [slice], ни [stopByUser].
///
/// Как использовать: хост берёт `AgentSession.backgroundJobs` (`null` при
/// `jobs.enabled: false`), по сигналу [outputChanged] читает [slice] со своей
/// позиции, завершение задачи узнаёт из `JobSettled` в потоке событий.
final class SessionBackgroundJobs {
  /// Создаёт ядро сессии; хост получает экземпляр у `AgentSession`.
  SessionBackgroundJobs(JobManager jobs) : _jobs = jobs;

  final JobManager _jobs;

  /// Снимки задач сессии в порядке запуска, включая завершённые в памяти;
  /// забытые менеджером задач в списке нет (design.md change
  /// `bound-background-job-memory`, D3).
  List<JobSnapshot> list() => _jobs.list();

  /// Снимок задачи [id] или `null`, если менеджер её не держит: забыта
  /// (завершённых в памяти не больше 32), сессия закрыта или такого `id` не
  /// было (D5).
  ///
  /// Почему: [slice] неизвестного `id` — `StateError` (ошибка вызывающего), а
  /// хост узнаёт о забывании по таймеру окна, уже после того как менеджер
  /// задачу отпустил. Хост проверяет [lookup] перед [slice]: `null` — задача
  /// забыта, срез не запрашивается. Проверка и срез синхронны, между ними
  /// менеджер задачу забыть не успеет.
  JobSnapshot? lookup(JobId id) => _jobs.lookup(id);

  /// Срез вывода задачи [id] с позиции [from] (байты UTF-8), не больше
  /// [maxBytes] целыми символами; см. [JobManager.slice]. Вытесненная из
  /// кольца позиция даёт срез с его начала (`from` больше запрошенного), без
  /// заметки о потере. Неизвестный [id] — `StateError`.
  JobOutputSlice slice(JobId id, {required int from, required int maxBytes}) =>
      _jobs.slice(id, from: from, maxBytes: maxBytes);

  /// Сигнал «у задачи появился вывод»: только [JobId], без данных; данные
  /// берутся [slice].
  Stream<JobId> get outputChanged => _jobs.outputChanged;

  /// Останавливает задачу [id] по просьбе пользователя
  /// (`JobKillReason.user`): модель получит уведомление, журнал — запись
  /// `killedBy: "user"`. Повтор и уже завершённая задача — тот же снимок без
  /// действий. Неизвестный [id] — `StateError`.
  Future<JobSnapshot> stopByUser(JobId id) =>
      _jobs.kill(id, JobKillReason.user);
}

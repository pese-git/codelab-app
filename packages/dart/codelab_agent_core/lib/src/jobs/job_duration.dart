import 'job_types.dart';

/// Длительность задачи для текстов модели: секунды с одним знаком и суффиксом
/// ` s` (design.md change `add-background-jobs`, D6, D8).
///
/// Почему в `jobs/`: её используют и инструменты `job_*`, и текст уведомления
/// менеджерного слоя; зависимость слоя менеджера от слоя инструментов
/// недопустима.
String formatJobDuration(Duration d) =>
    '${(d.inMilliseconds / 1000).toStringAsFixed(1)} s';

/// Сколько задача работает или проработала: у терминальной — до `endedAt`.
Duration jobElapsed(JobSnapshot job, DateTime now) =>
    (job.endedAt ?? now).difference(job.startedAt);

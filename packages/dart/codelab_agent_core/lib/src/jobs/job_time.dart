/// Время для записей `job`: целые секунды UTC (design.md change
/// `add-background-jobs`, D13.4).
///
/// Почему отдельный файл: `JobManager` усекает время старта от пробы, а
/// восстановление сравнивает его с записанным; обе стороны обязаны считать
/// «до секунды» одним правилом.
library;

/// [time] в UTC, усечённое до целых секунд.
DateTime wholeSecondsUtc(DateTime time) => DateTime.fromMillisecondsSinceEpoch(
  time.toUtc().millisecondsSinceEpoch ~/ 1000 * 1000,
  isUtc: true,
);

/// Совпадают ли [a] и [b] с точностью до секунды (равенство целых секунд
/// UTC, D13.4).
bool sameWholeSecond(DateTime a, DateTime b) =>
    a.toUtc().millisecondsSinceEpoch ~/ 1000 ==
    b.toUtc().millisecondsSinceEpoch ~/ 1000;

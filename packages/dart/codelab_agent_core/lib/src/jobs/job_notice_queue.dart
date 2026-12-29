import 'dart:async';
import 'dart:convert';

import 'job_output_sink.dart';
import 'job_types.dart';
import 'managed_job.dart';

/// Очередь уведомлений о завершённых фоновых задачах.
///
/// Почему: уведомление живёт дольше остановки задачи — от итога до записи в
/// транскрипт хода — и приходит из двух мест: от завершившейся задачи и из
/// журнала (design.md change `add-background-jobs`, D8, D13.7). Порядок и
/// подтверждение не зависят от процессов.
///
/// Для чего: хранит уведомления по порядку `settledAt`, собирает хвост вывода
/// и сообщает об изменениях. Нужно ли уведомление, решает `JobManager`.
///
/// Как использовать: создаёт и держит `JobManager`. [enqueue] — на итог
/// задачи, [restore] — один раз из журнала, [acknowledge] — когда сообщение
/// попало в транскрипт, [close] — при закрытии сессии. Ограничения размера нет
/// намеренно: запись держится только до подтверждения, а выдаёт её сама работа
/// модели (change `bound-background-job-memory`, D3).
final class JobNoticeQueue {
  static const _tailLines = 20;
  static const _tailBytes = 2048;

  final _notices = <JobNotice>[];
  final _changed = StreamController<void>.broadcast();

  /// Копия очереди: FIFO по `settledAt`, без удаления (D8).
  List<JobNotice> get pending => List.unmodifiable(_notices);

  /// Сколько уведомлений ждёт подтверждения.
  int get length => _notices.length;

  /// Срабатывает на постановку и на подтверждение; после [close] — `done`.
  Stream<void> get changed => _changed.stream;

  /// Ждёт ли подтверждения уведомление задачи [id].
  bool contains(JobId id) => _notices.any((n) => n.id == id);

  /// Ставит уведомления журнала [notices], сохраняя их порядок (D13.7).
  void restore(List<JobNotice> notices) {
    _notices.addAll(notices);
    _notifyChanged();
  }

  /// Ставит уведомление о завершённой задаче [job] на место по `settledAt`.
  ///
  /// Предусловие: `job.endedAt` задан, приёмник вывода завершён.
  void enqueue(ManagedJob job) {
    final notice = JobNotice(
      id: job.id,
      job: job.snapshot(),
      tail: _tail(job.sink),
      settledAt: job.endedAt!,
    );
    var index = _notices.length;
    while (index > 0 &&
        _notices[index - 1].settledAt.isAfter(notice.settledAt)) {
      index--;
    }
    _notices.insert(index, notice);
    _notifyChanged();
  }

  /// Удаляет уведомление задачи [id]; `false`, если его не было. Повтор и
  /// неизвестный id безвредны (D8).
  bool acknowledge(JobId id) {
    final before = _notices.length;
    _notices.removeWhere((n) => n.id == id);
    if (_notices.length == before) return false;
    _notifyChanged();
    return true;
  }

  /// Закрывает [changed]; сами уведомления остаются доступны.
  Future<void> close() => _changed.close();

  void _notifyChanged() {
    if (!_changed.isClosed) _changed.add(null);
  }

  /// Последние 20 строк, но не больше 2048 байт: целые строки, а единственная
  /// строка длиннее — её последние байты от границы символа (D7).
  String _tail(JobOutputSink sink) {
    final text = sink.tail(_tailLines).text;
    final bytes = utf8.encode(text);
    if (bytes.length <= _tailBytes) return text;
    final start = bytes.length - _tailBytes;
    final newline = bytes.indexOf(0x0A, start - 1);
    if (newline != -1 && newline + 1 < bytes.length) {
      return utf8.decode(bytes.sublist(newline + 1), allowMalformed: true);
    }
    var cut = start;
    while (cut < bytes.length && (bytes[cut] & 0xC0) == 0x80) {
      cut++;
    }
    return utf8.decode(bytes.sublist(cut), allowMalformed: true);
  }
}

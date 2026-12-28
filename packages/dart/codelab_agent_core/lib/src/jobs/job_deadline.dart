import 'dart:async';

import '../util/clock.dart';

/// Срок на `Clock`: одноразовый таймер и future его истечения.
///
/// Почему: остановка и опрос ждут ответа процесса «не дольше срока», а срок
/// обязан идти через `Clock` (PKG-6), иначе тесты зависят от часов системы.
///
/// Для чего: один срок на несколько ожиданий подряд — `kill()`, финальный
/// опрос и `release()` терминала делят один `killTimeout` (design.md
/// change `add-background-jobs`, D15.3).
///
/// Как использовать: создать перед ожиданием, ждать `Future.any` вместе с
/// [expired], в `finally` вызвать [cancel]. После [cancel] срок не истекает.
final class JobDeadline {
  JobDeadline(Clock clock, Duration duration) {
    _timer = clock.timer(duration, () {
      if (!_expired.isCompleted) _expired.complete();
    });
  }

  final _expired = Completer<void>();
  late final ClockTimer _timer;

  /// Завершается по истечении срока; ошибок не бывает.
  Future<void> get expired => _expired.future;

  /// Истёк ли срок.
  bool get isExpired => _expired.isCompleted;

  /// Снимает таймер; повторный вызов безвреден.
  void cancel() => _timer.cancel();
}

// Управляемое время для тестов окна публикации (change
// `stream-background-job-output`, задача 1.12a; spec acp-client-kit
// «Публикация», design.md D17; `testing.md` §20: без `Future.delayed`).
//
// Почему зона, а не параметр ядра: окно 100 мс (Q22) — деталь реализации
// `ClientWorkspace`, и новый параметр конструктора ради теста спецификация не
// вводит. Тест создаёт рабочее пространство внутри [ManualTimers.run]; все
// `Timer` с положительной длительностью, созданные в этой зоне, становятся
// «ручными» и срабатывают только по [ManualTimers.elapse]. Нулевые (STO,
// `terminalOutputInterval: Duration.zero`, `pumpEventQueue`) идут в реальный
// цикл событий.

import 'dart:async';

/// Ручные таймеры одной зоны теста.
///
/// Как использовать: `await timers.run(() async { ...тело теста... })`;
/// внутри — `timers.elapse(const Duration(milliseconds: 100))` сдвигает время
/// и синхронно запускает сработавшие таймеры по порядку; затем
/// `await pumpEventQueue()`, чтобы дошли микрозадачи.
final class ManualTimers {
  var _now = Duration.zero;
  var _seq = 0;
  final _active = <_ManualTimer>[];

  /// Сколько таймеров ещё ждёт срабатывания; `0` после отмены владельцем
  /// («Таймер окна SHALL отменяться при закрытии сессии и `dispose`»).
  int get pending => _active.length;

  /// Сколько ожидающих таймеров поставлено ровно на [duration]: отличает окно
  /// публикации от посторонних (например, срока запроса).
  int pendingFor(Duration duration) =>
      _active.where((timer) => timer.duration == duration).length;

  /// Выполняет [body] в зоне с ручными таймерами.
  T run<T>(T Function() body) => runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) {
        if (duration <= Duration.zero) {
          return parent.createTimer(zone, duration, callback);
        }
        final timer = _ManualTimer(
          this,
          duration,
          _now + duration,
          _seq++,
          () => zone.runGuarded(callback),
        );
        _active.add(timer);
        return timer;
      },
    ),
  );

  /// Сдвигает время на [duration]; таймеры, ставшие просроченными, в том числе
  /// созданные по ходу, срабатывают в порядке срока и создания.
  void elapse(Duration duration) {
    final target = _now + duration;
    while (true) {
      _ManualTimer? next;
      for (final timer in _active) {
        if (timer.due <= target &&
            (next == null ||
                timer.due < next.due ||
                (timer.due == next.due && timer.seq < next.seq))) {
          next = timer;
        }
      }
      if (next == null) {
        break;
      }
      _active.remove(next);
      _now = next.due;
      next.fire();
    }
    _now = target;
  }
}

final class _ManualTimer implements Timer {
  _ManualTimer(this._owner, this.duration, this.due, this.seq, this._callback);

  final ManualTimers _owner;
  final Duration duration;
  final Duration due;
  final int seq;
  final void Function() _callback;
  var _fired = false;
  var _cancelled = false;

  void fire() {
    _fired = true;
    _callback();
  }

  @override
  void cancel() {
    _cancelled = true;
    _owner._active.remove(this);
  }

  @override
  bool get isActive => !_fired && !_cancelled;

  @override
  int get tick => _fired ? 1 : 0;
}

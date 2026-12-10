import 'dart:async';

import '../util/clock.dart';

/// Срок одного вызова `isAlive` или `startTime` пробы процессов
/// (design.md change `add-background-jobs`, D13.9, мера 4).
const probeCallTimeout = Duration(seconds: 5);

/// Вызов [call] не дольше [timeout] по [clock] (PKG-6); при ошибке и
/// истечении срока результат — [onFailure].
///
/// Почему: у порта пробы нет отмены, а зависшая проба не должна держать
/// `loadSession` и результат `exec`. Результат вызова после срока
/// отбрасывается, его поздняя ошибка не теряется в зоне как необработанная.
///
/// Как использовать: `boundedCallOr(clock, timeout,
/// () => probe.terminateTree(pid))` — `null` значит «ошибка или срок»; для
/// вызовов с безопасным ответом — [boundedProbeCall].
Future<T?> boundedCallOr<T>(
  Clock clock,
  Duration timeout,
  Future<T> Function() call, {
  T? onFailure,
}) async {
  final done = Completer<T?>();
  final timer = clock.timer(timeout, () {
    if (!done.isCompleted) done.complete(onFailure);
  });
  // Синхронный бросок `call` тоже превращается в ошибку вызова.
  Future<T> run() async => call();
  unawaited(
    run().then(
      (value) {
        if (!done.isCompleted) done.complete(value);
      },
      onError: (Object _) {
        if (!done.isCompleted) done.complete(onFailure);
      },
    ),
  );
  try {
    return await done.future;
  } finally {
    timer.cancel();
  }
}

/// Вызов пробы не дольше [probeCallTimeout] по [clock]; ошибка и срок дают
/// безопасный исход [orElse] (`isAlive` → `true`, `startTime` → `null`).
///
/// Почему: у `isAlive` и `startTime` есть безопасный ответ на «не знаю», и
/// вызывающему не нужно различать ошибку и срок (D13.9, мера 4); возвращаемый
/// тип — [T], а не `T?`, чтобы не разбирать `null` у `isAlive`.
///
/// Как использовать: `boundedProbeCall(clock, () => probe.isAlive(pid),
/// orElse: true)`; для `terminateTree` — [boundedCallOr], где `null` значит
/// «ошибка или срок».
Future<T> boundedProbeCall<T>(
  Clock clock,
  Future<T> Function() call, {
  required T orElse,
}) async {
  final result = await boundedCallOr<T>(
    clock,
    probeCallTimeout,
    call,
    onFailure: orElse,
  );
  // `T` может допускать `null` (`startTime`): `orElse` тогда и есть `null`.
  return result as T;
}

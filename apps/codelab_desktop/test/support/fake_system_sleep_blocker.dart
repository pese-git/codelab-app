import 'package:codelab_desktop/core/platform/system_sleep_blocker.dart';

/// Двойник [SystemSleepBlocker] для тестов запрета сна (change
/// `add-session-management-actions`, D6).
///
/// Почему: настоящий wake lock — ресурс ОС; тест проверяет только порядок
/// `acquire`/`release` и поведение при сбое.
///
/// Как использовать: [calls] — журнал вызовов в порядке получения (`acquire`,
/// `release`); [failAcquire]/[failRelease] заставляют соответствующий вызов
/// бросать; [held] — сколько раз лок взят и ещё не отпущен.
final class FakeSystemSleepBlocker implements SystemSleepBlocker {
  FakeSystemSleepBlocker({this.isSupported = true});

  @override
  final bool isSupported;

  final calls = <String>[];
  bool failAcquire = false;
  bool failRelease = false;

  int get held =>
      calls.where((c) => c == 'acquire').length -
      calls.where((c) => c == 'release').length;

  @override
  Future<void> acquire() async {
    calls.add('acquire');
    if (failAcquire) {
      calls.removeLast();
      throw StateError('acquire failed /secret/path');
    }
  }

  @override
  Future<void> release() async {
    calls.add('release');
    if (failRelease) {
      throw StateError('release failed');
    }
  }
}

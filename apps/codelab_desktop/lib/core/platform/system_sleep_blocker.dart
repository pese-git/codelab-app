/// Порт запрета системного сна на время работы сессии.
///
/// Почему: пока в сессии идёт долгий ход, ОС не должна усыпить машину и
/// оборвать стриминг и UI (change `add-session-management-actions`, D6;
/// `platform-integration.md` §40а). Wake lock — ресурс ОС, поэтому он за
/// портом (§8): фича и тесты не знают о плагине, а `Platform.is*` и API
/// плагина живут только в настольном адаптере (§11).
///
/// Для чего: единственная абстракция возможности. Решение «когда держать»
/// принимает `KeepAwakeController`, порт только берёт и отпускает лок.
///
/// Как использовать: [isSupported] — платформа умеет держать лок; при `false`
/// `acquire`/`release` вызывать не нужно (настройка недоступна с пояснением).
/// [acquire] и [release] идемпотентны со стороны контроллера: он зовёт `acquire`
/// на переходе «нет активных сессий -> есть» и `release` на обратном. На
/// поддержанной платформе сбой может бросить любое исключение — контроллер
/// его логирует (`keepawake.acquire.failed`) и не роняет ход: запрет сна не
/// критичная операция (§40).
abstract interface class SystemSleepBlocker {
  bool get isSupported;

  Future<void> acquire();

  Future<void> release();
}

/// Порт для платформы без проверенного адаптера wake lock: `isSupported` —
/// `false`.
///
/// Почему отдельный класс, а не тихий no-op: возможность не поддержана явно,
/// и строка настройки «Keep the computer awake …» недоступна с пояснением
/// (spec app-settings «Запрет сна …», `isSupported == false`). Настольный
/// адаптер на плагине wake lock подменит эту привязку после проверки платформ
/// (tasks.md 3.2, `technology-stack.md` §20к; плагин в сборку пока не добавлен).
///
/// Как использовать: привязка по умолчанию в `CodeLabPlatformModule`;
/// [acquire]/[release] вызывать нельзя (контроллер проверяет [isSupported]).
final class UnsupportedSystemSleepBlocker implements SystemSleepBlocker {
  const UnsupportedSystemSleepBlocker();

  @override
  bool get isSupported => false;

  @override
  Future<void> acquire() =>
      Future<void>.error(UnsupportedError('Sleep blocking is not supported.'));

  @override
  Future<void> release() => Future<void>.value();
}

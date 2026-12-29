/// Переопределения порогов сжатия из конфигурации (`agent-core-architecture`
/// §9.4, ключи `compaction.*` §15; design.md change
/// `add-agent-core-sessions-and-compaction`, D8).
///
/// Почему переопределения, а не готовые числа: пороги зависят от окна
/// модели (`CompactionSettings.forWindow`), а модель сессии может меняться.
/// Заданное значение заменяет вычисленное и проходит те же ограничения
/// сверху `w/4` и `w/2`, поэтому настройка не делает порог отрицательным.
///
/// Как использовать: `null` в поле — значение из таблицы §9.4.
/// [contextWindowCap] ограничивает окно для порога, проверки перед запросом
/// и оценки в `ModelRequested` (CMP-6). `enabled: false` выключает
/// capability `compaction` при сборке ядра.
final class CompactionOverrides {
  const CompactionOverrides({
    this.reserveTokens,
    this.keepRecentTokens,
    this.keepRecentUserTurns,
    this.contextWindowCap,
    this.enabled = true,
  });

  final int? reserveTokens;
  final int? keepRecentTokens;
  final int? keepRecentUserTurns;
  final int? contextWindowCap;
  final bool enabled;
}

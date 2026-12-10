/// Настройки фоновых команд: раздел `jobs` конфигурации (design.md change
/// `add-background-jobs`, D12; `agent-core/17-9-background-commands.md`).
///
/// Почему отдельный тип: лимиты фиксируются при открытии сессии (D12) —
/// сессия берёт снимок один раз и строит по нему и схему `exec`, и
/// `JobManager`, поэтому `reloadConfig` открытые сессии не затрагивает.
///
/// Для чего: значения по умолчанию и диапазоны — в схеме (`schema.dart`) и
/// реестре настроек; здесь только применённые значения. Ключ
/// `jobs.log_max_bytes` читается, но не применяется (`applied: false`);
/// `jobs.poll_interval` — итерация 3 и в базе отсутствует (CFG-5).
///
/// Как использовать: `CoreConfig.jobs`; тесты создают значение напрямую
/// (`JobsConfig(maxRunning: 1)`).
final class JobsConfig {
  const JobsConfig({
    this.enabled = true,
    this.maxRunning = 4,
    this.maxDuration = const Duration(hours: 8),
    this.bufferBytes = 1048576,
  });

  /// `false` — ни `run_in_background`, ни `job_output`/`job_kill` у новых
  /// сессий (применяется после перезапуска агента, D12).
  final bool enabled;

  /// 1–16: одновременно работающих задач одной сессии.
  final int maxRunning;

  /// `1m`–`168h`: срок жизни задачи и предел `timeout` фоновой команды.
  final Duration maxDuration;

  /// 64 КиБ–16 МиБ: кольцо вывода одной задачи в памяти.
  final int bufferBytes;
}

/// Настройки фоновых команд: раздел `jobs` конфигурации (design.md change
/// `add-background-jobs`, D12; `agent-core/17-9-background-commands.md`).
///
/// Почему отдельный тип: лимиты фиксируются при открытии сессии (D12) —
/// сессия берёт снимок один раз и строит по нему и схему `exec`, и
/// `JobManager`, поэтому `reloadConfig` открытые сессии не затрагивает.
///
/// Для чего: значения по умолчанию и диапазоны — в схеме (`schema.dart`) и
/// реестре настроек; здесь только применённые значения. Ключ
/// `jobs.log_max_bytes` читается, но не применяется (`applied: false`).
///
/// Как использовать: `CoreConfig.jobs`; тесты создают значение напрямую
/// (`JobsConfig(maxRunning: 1)`).
final class JobsConfig {
  const JobsConfig({
    this.enabled = true,
    this.maxRunning = 4,
    this.maxDuration = const Duration(hours: 8),
    this.bufferBytes = 1048576,
    this.pollInterval = const Duration(seconds: 5),
  });

  /// `false` — ни `run_in_background`, ни `job_output`/`job_kill` у новых
  /// сессий (применяется после перезапуска агента, D12).
  final bool enabled;

  /// 1–16: одновременно работающих задач одной сессии.
  final int maxRunning;

  /// `1m`–`168h`: срок жизни задачи и предел `timeout` фоновой команды.
  final Duration maxDuration;

  /// 64 КиБ–16 МиБ: память кольца вывода одной задачи (байты хранилища вместе
  /// со служебными структурами, не число строк; ёмкость растёт по мере вывода).
  /// Полное кольцо держат работающие и недавно завершённые задачи — вместе не
  /// больше [maxRunning]; завершённая задача сверх этого хранит только хвост
  /// 16 КиБ, а завершённых задач в памяти не больше 32
  /// (`JobManager.finishedTailBytes`, `maxFinishedJobs`; design.md change
  /// `bound-background-job-memory`, D3, D8).
  final int bufferBytes;

  /// `1s`–`60s`: период опроса `terminal/output` задачи в терминале клиента
  /// (итерация 3, D15.3). Для локальных задач не используется.
  final Duration pollInterval;
}

## ADDED Requirements

### Requirement: Раздел jobs
Схема конфига SHALL содержать ключи фоновых команд (design.md change `add-background-jobs`, D12; §17.9.12):

| Ключ | Тип | По умолчанию | Диапазон | Итерация |
|---|---|---|---|---|
| `jobs.enabled` | bool | `true` | — | 1 |
| `jobs.max_running` | int | `4` | 1–16 | 1 |
| `jobs.max_duration` | duration | `8h` | 1m–7d | 1 |
| `jobs.buffer_bytes` | int | `1048576` | 65536–16777216 | 1 |
| `jobs.poll_interval` | duration | `5s` | 1s–60s | 3 |

`jobs.log_max_bytes` SHALL оставаться ключом с `applied: false` и давать `config.key.not_applied`. Раздел `jobs` SHALL перестать быть разделом «после MVP» целиком.

Правила:
- значение вне диапазона или неверного типа SHALL давать `ConfigIssue` с путём ключа, строкой и столбцом; ключ остаётся со значением по умолчанию;
- проектный слой SHALL только ужесточать: `enabled: false` и меньшие `max_running`, `max_duration`, `buffer_bytes`; смягчение и `poll_interval` из недоверенного проекта SHALL отбрасываться с логом `config.project.untrusted_key`;
- `jobs.enabled` применяется после перезапуска агента; прочие ключи — со следующего запуска фоновой команды; идущие задачи сохраняют свои срок и буфер.

`SettingsRegistry` SHALL содержать дескрипторы этих ключей: `jobs.enabled` — `scope: shared`, `restartRequired: true`; прочие — `fileOnly`; `min`/`max` совпадают со схемой.

#### Scenario: Умолчания
- **WHEN** конфиг пустой
- **THEN** `CoreConfig.jobs` — `enabled: true`, `max_running: 4`, `max_duration: 8h`, `buffer_bytes: 1048576`; проблем `config.key.not_applied` для этих ключей нет

#### Scenario: Диапазон
- **WHEN** глобальный слой задаёт `jobs.max_running: 0`, затем `17`, затем `2`
- **THEN** первые два значения дают `ConfigIssue` с путём `jobs.max_running` и итоговым значением 4; третье принимается

#### Scenario: Проект только ужесточает
- **WHEN** глобальный слой задаёт `jobs.max_running: 2`, а недоверенный проект — `jobs.max_running: 8` и `jobs.enabled: false`
- **THEN** итог — `max_running: 2` с логом `config.project.untrusted_key`, `enabled: false`

#### Scenario: Ключ журнала вывода не применяется
- **WHEN** глобальный слой задаёт `jobs.log_max_bytes: 2097152`
- **THEN** загрузка даёт `config.key.not_applied` для `jobs.log_max_bytes`, остальные ключи `jobs.*` применяются
